import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/data/use_cases/generate_payload_use_case.dart';

class _FailingBox implements Box<dynamic> {
  _FailingBox(this.delegate);

  final Box<dynamic> delegate;
  bool failNextPutAll = false;
  bool failNextDelete = false;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      delegate.get(key, defaultValue: defaultValue);

  @override
  Iterable<dynamic> get keys => delegate.keys;

  @override
  Future<void> put(dynamic key, dynamic value) => delegate.put(key, value);

  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) {
    if (failNextPutAll) {
      failNextPutAll = false;
      return Future.error(StateError('simulated putAll failure'));
    }
    return delegate.putAll(entries);
  }

  @override
  Future<void> delete(dynamic key) {
    if (failNextDelete) {
      failNextDelete = false;
      return Future.error(StateError('simulated delete failure'));
    }
    return delegate.delete(key);
  }

  @override
  Future<void> compact() => delegate.compact();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected Box call: $invocation');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temporaryDirectory;
  late Box<dynamic> saveBox;
  late ConfigService configService;

  setUp(() async {
    temporaryDirectory =
        await Directory.systemTemp.createTemp('casrand-config-service-test-');
    Hive.init(temporaryDirectory.path);
    saveBox = await Hive.openBox<dynamic>('savedBox');
    configService = ConfigService()
      ..saveBox = saveBox
      ..currentUuid = 'existing-config'
      ..configIndex = {
        'existing-config': SavedConfigInfo(
          title: 'Existing config',
          lastModified: DateTime(2026),
        ),
      };
    await saveBox.put(
      'savedConfig-existing-config',
      json.encode({'marker': 'must stay unchanged'}),
    );
    await saveBox.put('savedUuid', 'existing-config');
    await configService.saveConfigIndex();
  });

  tearDown(() async {
    await Hive.close();
    await temporaryDirectory.delete(recursive: true);
  });

  test('saving a new current config preserves every existing saved config',
      () async {
    final newUuid = await configService.saveNewConfig(
      {'marker': 'initial settings'},
      title: 'Initial settings',
      makeCurrent: true,
    );

    expect(newUuid, isNot('existing-config'));
    expect(
      json.decode(saveBox.get('savedConfig-existing-config') as String),
      {'marker': 'must stay unchanged'},
    );
    expect(
      json.decode(saveBox.get('savedConfig-$newUuid') as String),
      {'marker': 'initial settings'},
    );
    expect(configService.configIndex.keys,
        containsAll(['existing-config', newUuid]));
    expect(configService.configIndex[newUuid]!.title, 'Initial settings');
    expect(configService.currentUuid, newUuid);
    expect(saveBox.get('savedUuid'), newUuid);

    final persistedIndex = json.decode(saveBox.get('configIndex') as String)
        as Map<String, dynamic>;
    expect(persistedIndex.keys, containsAll(['existing-config', newUuid]));
  });

  test('saveConfig completes only after settings are written to Hive',
      () async {
    await configService.saveConfig({
      'settings': {'metadata_erase_enabled': false},
    });

    expect(saveBox.get('savedUuid'), 'existing-config');
    expect(
      json.decode(
        saveBox.get('savedConfig-existing-config') as String,
      ),
      {
        'settings': {'metadata_erase_enabled': false},
      },
    );
    expect(saveBox.get('configIndex'), isA<String>());
  });

  test('a save stays bound to the config selected when it was accepted',
      () async {
    final pendingSave = configService.saveConfig({'marker': 'edited A'});

    configService.currentUuid = 'config-b';
    await pendingSave;

    expect(
      json.decode(saveBox.get('savedConfig-existing-config') as String),
      {'marker': 'edited A'},
    );
    expect(saveBox.get('savedConfig-config-b'), isNull);
  });

  test('flush waits for every accepted save before returning', () async {
    configService.saveConfig({'marker': 'accepted before exit'});

    await configService.flush();

    expect(
      json.decode(saveBox.get('savedConfig-existing-config') as String),
      {'marker': 'accepted before exit'},
    );
  });

  test('accepted saves for one config finish in user action order', () async {
    configService.saveConfig({'marker': 'older'});
    configService.saveConfig({'marker': 'latest'});

    await configService.flush();

    expect(
      json.decode(saveBox.get('savedConfig-existing-config') as String),
      {'marker': 'latest'},
    );
  });

  test('a failed config transaction preserves the prior readable version',
      () async {
    final previousEntity = saveBox.get('savedConfig-existing-config');
    final previousIndex = saveBox.get('configIndex');
    final previousModified =
        configService.configIndex['existing-config']!.lastModified;
    final failingBox = _FailingBox(saveBox)..failNextPutAll = true;
    configService.saveBox = failingBox;

    await expectLater(
      configService.saveConfig({'marker': 'must not become visible'}),
      throwsA(isA<StateError>()),
    );
    await expectLater(configService.flush(), throwsA(isA<StateError>()));

    expect(saveBox.get('savedConfig-existing-config'), previousEntity);
    expect(saveBox.get('configIndex'), previousIndex);
    expect(
      configService.configIndex['existing-config']!.lastModified,
      previousModified,
    );
  });

  test('deleting a saved config persists both entity and index', () async {
    final deletedUuid = await configService.saveNewConfig(
      {'marker': 'delete me'},
      title: 'Delete me',
    );

    await configService.deleteConfigByUuid(deletedUuid);
    await configService.flush();

    expect(saveBox.get('savedConfig-$deletedUuid'), isNull);
    final persistedIndex = json.decode(saveBox.get('configIndex') as String)
        as Map<String, dynamic>;
    expect(persistedIndex, isNot(contains(deletedUuid)));
  });

  test('a failed config deletion restores both entity and index', () async {
    final deletedUuid = await configService.saveNewConfig(
      {'marker': 'keep me'},
      title: 'Keep me',
    );
    final previousEntity = saveBox.get('savedConfig-$deletedUuid');
    final previousIndex = saveBox.get('configIndex');
    configService.saveBox = _FailingBox(saveBox)..failNextDelete = true;

    await expectLater(
      configService.deleteConfigByUuid(deletedUuid),
      throwsA(isA<StateError>()),
    );
    await expectLater(configService.flush(), throwsA(isA<StateError>()));

    expect(saveBox.get('savedConfig-$deletedUuid'), previousEntity);
    expect(saveBox.get('configIndex'), previousIndex);
    expect(configService.configIndex, contains(deletedUuid));
  });

  test('selecting a saved config persists the next-launch selection', () async {
    final validConfig = json.decode(
      await rootBundle.loadString('assets/json/example.json'),
    ) as Map<String, dynamic>;
    validConfig['marker'] = 'selected';
    final selectedUuid = await configService.saveNewConfig(
      validConfig,
      title: 'Selected config',
    );

    final selected = await configService.selectConfig(selectedUuid);
    await configService.flush();

    expect(selected['marker'], 'selected');
    expect(configService.currentUuid, selectedUuid);
    expect(saveBox.get('savedUuid'), selectedUuid);
  });

  test('saved configs leave the proxy with the device', () async {
    final config = json.decode(
      await rootBundle.loadString('assets/json/example.json'),
    ) as Map<String, dynamic>;
    final current = json.decode(json.encode(config)) as Map<String, dynamic>;
    (current['settings'] as Map<String, dynamic>)['proxy'] = '127.0.0.1:7897';
    final fromOtherDevice =
        json.decode(json.encode(config)) as Map<String, dynamic>;
    (fromOtherDevice['settings'] as Map<String, dynamic>)['proxy'] =
        '10.0.0.2:1080';
    final outgoingUuid = configService.currentUuid;

    final importedUuid = await configService.saveImportedConfig(
      fromOtherDevice,
      title: 'Imported',
    );
    await configService.flush();
    Map<String, dynamic> stored(String uuid) =>
        (json.decode(saveBox.get('savedConfig-$uuid') as String)
            as Map<String, dynamic>)['settings'] as Map<String, dynamic>;
    expect(stored(importedUuid), isNot(contains('proxy')));

    final selected = await configService.selectConfig(
      importedUuid,
      currentConfig: current,
    );
    await configService.flush();

    expect((selected['settings'] as Map<String, dynamic>)['proxy'],
        '127.0.0.1:7897');
    expect(stored(importedUuid)['proxy'], '127.0.0.1:7897',
        reason:
            'The current entry must survive a restart before the next save');
    expect(stored(outgoingUuid), isNot(contains('proxy')));
  });

  test('startup bypasses a damaged current entry and keeps a healthy save',
      () async {
    final healthyConfig = json.decode(
      await rootBundle.loadString('assets/json/example.json'),
    ) as Map<String, dynamic>;
    await saveBox.putAll({
      'savedUuid': 'damaged-config',
      'savedConfig-damaged-config': json.encode({
        'prompt_config': <String, dynamic>{},
        'settings': <dynamic>[],
      }),
      'savedConfig-healthy-config': json.encode(healthyConfig),
      'configIndex': json.encode({
        'damaged-config': SavedConfigInfo(
          title: 'Damaged',
          lastModified: DateTime(2026, 1, 2),
        ).toJson(),
        'healthy-config': SavedConfigInfo(
          title: 'Healthy',
          lastModified: DateTime(2026, 1, 1),
        ).toJson(),
      }),
    });
    final restartingService = ConfigService();

    final restored = await restartingService.loadSavedConfigFromBox(saveBox);

    expect(restored['settings'], isA<Map<String, dynamic>>());
    expect(restartingService.currentUuid, 'healthy-config');
    expect(saveBox.get('savedUuid'), 'healthy-config');
    expect(restartingService.damagedConfigUuids, {'damaged-config'});
    expect(restartingService.configIndex.keys,
        containsAll(['damaged-config', 'healthy-config']));
  });

  test('startup recovers a healthy indexed save when current id is malformed',
      () async {
    final healthyConfig = json.decode(
      await rootBundle.loadString('assets/json/example.json'),
    ) as Map<String, dynamic>;
    healthyConfig['marker'] = 'healthy indexed config';
    await saveBox.putAll({
      'savedUuid': 17,
      'savedConfig-healthy-config': json.encode(healthyConfig),
      'configIndex': json.encode({
        'healthy-config': SavedConfigInfo(
          title: 'Healthy',
          lastModified: DateTime(2026, 1, 1),
        ).toJson(),
      }),
    });
    final restartingService = ConfigService();

    final restored = await restartingService.loadSavedConfigFromBox(saveBox);

    expect(restored['marker'], 'healthy indexed config');
    expect(restartingService.currentUuid, 'healthy-config');
    expect(saveBox.get('savedUuid'), 'healthy-config');
  });

  test('invalid import is rejected before any persistent mutation', () async {
    final beforeKeys = saveBox.keys.toSet();
    final beforeIndex = saveBox.get('configIndex');

    expect(
      () => configService.saveImportedConfig(
        {
          'prompt_config': <String, dynamic>{},
          'settings': <dynamic>[],
        },
        title: 'Invalid import',
      ),
      throwsA(isA<ConfigValidationException>()),
    );

    expect(saveBox.keys.toSet(), beforeKeys);
    expect(saveBox.get('configIndex'), beforeIndex);
    expect(configService.configIndex.keys, {'existing-config'});
  });

  test('startup creates a safe config when every indexed entry is damaged',
      () async {
    await saveBox.putAll({
      'savedUuid': 'damaged-config',
      'savedConfig-damaged-config': '{bad json',
      'configIndex': json.encode({
        'damaged-config': SavedConfigInfo(
          title: 'Keep damaged entry',
          lastModified: DateTime(2026),
        ).toJson(),
      }),
    });
    final restartingService = ConfigService();

    final restored = await restartingService.loadSavedConfigFromBox(saveBox);

    expect(restored['settings'], isA<Map<String, dynamic>>());
    expect(restartingService.currentUuid, isNot('damaged-config'));
    expect(restartingService.configIndex, contains('damaged-config'));
    expect(restartingService.damagedConfigUuids, {'damaged-config'});
    expect(
      saveBox.get('savedConfig-damaged-config'),
      '{bad json',
    );
  });

  test(
      'M-01: startup performs bounded local recovery with backup and survives cold Hive restart',
      () async {
    final baseConfig = json.decode(
      await rootBundle.loadString('assets/json/example.json'),
    ) as Map<String, dynamic>;
    final recoverable =
        json.decode(json.encode(baseConfig)) as Map<String, dynamic>;
    recoverable['current_prompt_scheme'] = 99;
    recoverable['use_imported_fixed'] = 'true';
    recoverable['prompt_schemes'] = [
      {'name': '  '},
      {
        'name': '方案 1',
        'prompt_config': recoverable['prompt_config'],
        'negative_prompt_config': recoverable['negative_prompt_config'],
        'character_config': <dynamic>[],
        'param_config': recoverable['param_config'],
      },
      {
        'name': '方案 1',
        'prompt_config': recoverable['prompt_config'],
        'negative_prompt_config': recoverable['negative_prompt_config'],
        'character_config': <dynamic>[],
        'param_config': recoverable['param_config'],
      },
    ];
    recoverable['imported_fixed_profile'] = {
      'prompt_config':
          PayloadConfig.fixedPromptConfig('RECOVERED_IMP').toJson(),
      'negative_prompt_config':
          PayloadConfig.fixedPromptConfig('NEG', negative: true).toJson(),
      'character_config': [42],
      'param_config': recoverable['param_config'],
    };
    final rawStored = json.encode(recoverable);

    await saveBox.putAll({
      'savedUuid': 'recoverable-config',
      'savedConfig-recoverable-config': rawStored,
      'configIndex': json.encode({
        'recoverable-config': SavedConfigInfo(
          title: 'Recoverable',
          lastModified: DateTime(2026, 2, 1),
        ).toJson(),
      }),
    });

    final restartingService = ConfigService();
    final restored = await restartingService.loadSavedConfigFromBox(saveBox);

    expect(restartingService.currentUuid, 'recoverable-config');
    expect(restartingService.damagedConfigUuids, isEmpty);
    expect(
      saveBox.get('savedConfigBackup-recoverable-config'),
      rawStored,
    );
    restartingService.validateConfigJson(restored);
    final parsed = PayloadConfig.fromJson(restored);
    expect(parsed.promptSchemes, hasLength(3));
    expect(parsed.promptSchemes.map((s) => s.name).toSet(), hasLength(3));
    expect(parsed.promptSchemes[1].name, '方案 1');
    expect(parsed.currentPromptSchemeIndex, 2);
    expect(parsed.fixedProfile.rootPromptConfig.strs, ['RECOVERED_IMP']);

    // Cold Hive restart: close Hive completely and reopen from disk.
    await Hive.close();
    Hive.init(temporaryDirectory.path);
    saveBox = await Hive.openBox<dynamic>('savedBox');
    final coldService = ConfigService();
    final coldRestored = await coldService.loadSavedConfigFromBox(saveBox);
    expect(coldService.currentUuid, 'recoverable-config');
    expect(coldService.damagedConfigUuids, isEmpty);
    final coldParsed = PayloadConfig.fromJson(coldRestored);
    expect(coldParsed.fixedProfile.rootPromptConfig.strs, ['RECOVERED_IMP']);
    expect(coldParsed.promptSchemes.map((s) => s.name),
        parsed.promptSchemes.map((s) => s.name));
  });

  test(
      'M-01: unrecoverable legacy savedConfig survives multiple restarts while recoverable legacy backs up before cleanup',
      () async {
    await saveBox.clear();
    const corruptLegacy = '{corrupted legacy';
    await saveBox.put('savedConfig', corruptLegacy);

    // Boot #1: falls back to default without deleting unmigrated savedConfig.
    final boot1Service = ConfigService();
    final boot1 = await boot1Service.loadSavedConfigFromBox(saveBox);
    expect(boot1['settings'], isA<Map<String, dynamic>>());
    expect(saveBox.get('savedConfig'), corruptLegacy);

    // Boot #2 after real Hive close/reopen: savedConfig MUST still exist!
    await Hive.close();
    Hive.init(temporaryDirectory.path);
    saveBox = await Hive.openBox<dynamic>('savedBox');
    final boot2Service = ConfigService();
    final boot2 = await boot2Service.loadSavedConfigFromBox(saveBox);
    expect(boot2['settings'], isA<Map<String, dynamic>>());
    expect(saveBox.get('savedConfig'), corruptLegacy);

    // Boot #3 after another Hive close/reopen: savedConfig STILL exists!
    await Hive.close();
    Hive.init(temporaryDirectory.path);
    saveBox = await Hive.openBox<dynamic>('savedBox');
    final boot3Service = ConfigService();
    await boot3Service.loadSavedConfigFromBox(saveBox);
    expect(saveBox.get('savedConfig'), corruptLegacy);

    // Recoverable damaged legacy savedConfig backs up raw JSON before cleanup.
    await saveBox.clear();
    final legacyBase = json.decode(
      await rootBundle.loadString('assets/json/example.json'),
    ) as Map<String, dynamic>;
    legacyBase.remove('prompt_schemes');
    legacyBase.remove('current_prompt_scheme');
    legacyBase.remove('use_imported_fixed');
    legacyBase.remove('imported_fixed_profile');
    legacyBase['prompt_mode'] = 'fixed';
    legacyBase['fixed_profile'] = {
      'prompt_config': PayloadConfig.fixedPromptConfig('LEGACY_IMP').toJson(),
      'negative_prompt_config':
          PayloadConfig.fixedPromptConfig('NEG', negative: true).toJson(),
      'character_config': <dynamic>[42],
      'param_config': legacyBase['param_config'],
    };
    final rawLegacy = json.encode(legacyBase);
    await saveBox.put('savedConfig', rawLegacy);

    final migratingService = ConfigService();
    final migrated = await migratingService.loadSavedConfigFromBox(saveBox);
    expect(saveBox.get('savedConfig'), isNull);
    expect(
      saveBox.get('savedConfigBackup-${migratingService.currentUuid}'),
      rawLegacy,
    );
    final parsed = PayloadConfig.fromJson(migrated);
    expect(parsed.generationTarget, GenerationTarget.importedFixed);
    expect(parsed.fixedProfile.rootPromptConfig.strs, ['LEGACY_IMP']);
  });

  test(
      'T18 E2E: full 5-target config survives real Hive cold restart and generates exact requests across all 5 targets',
      () async {
    await saveBox.clear();
    final tmpl = PromptConfig(
      comment: 'tmpl',
      selectionMethod: 'single_sequential',
      shuffled: false,
      strs: ['T_ONE'],
      prompts: [],
    );
    final aRandom = GenerationProfile(
      rootPromptConfig: PromptConfig(strs: ['A_R __tmpl__'], prompts: []),
      negativePromptConfig: PromptConfig(strs: ['A_R_NEG'], prompts: []),
      characterConfigList: [
        CharacterConfig.fromEmpty()
          ..enabled = true
          ..positivePromptConfig = PromptConfig(strs: ['A_R_C'], prompts: []),
      ],
      savedPromptConfigList: [tmpl],
      paramConfig: ParamConfig(
        model: 'nai-diffusion-5-full',
        steps: 11,
        randomSeed: false,
        seed: 101,
      ),
      generationCount: 3,
      generationIntervalSec: 1,
    );
    final aFixed = GenerationProfile(
      rootPromptConfig: PayloadConfig.fixedPromptConfig('A_F __tmpl__'),
      negativePromptConfig:
          PayloadConfig.fixedPromptConfig('A_F_NEG', negative: true),
      characterConfigList: [
        CharacterConfig.fromEmpty()
          ..enabled = true
          ..positivePromptConfig = PayloadConfig.fixedPromptConfig('A_F_C'),
      ],
      savedPromptConfigList: const [],
      paramConfig: ParamConfig(
        model: 'nai-diffusion-4-5-full',
        steps: 12,
        randomSeed: false,
        seed: 102,
      ),
      generationCount: 4,
      generationIntervalSec: 2,
    );
    final bRandom = GenerationProfile(
      rootPromptConfig: PromptConfig(strs: ['B_R __tmpl__'], prompts: []),
      negativePromptConfig: PromptConfig(strs: ['B_R_NEG'], prompts: []),
      characterConfigList: const [],
      savedPromptConfigList: [tmpl],
      paramConfig: ParamConfig(
        model: 'nai-diffusion-5-curated',
        steps: 21,
        randomSeed: false,
        seed: 201,
      ),
      generationCount: 5,
      generationIntervalSec: 4,
    );
    final bFixed = GenerationProfile(
      rootPromptConfig: PayloadConfig.fixedPromptConfig('B_F __tmpl__'),
      negativePromptConfig:
          PayloadConfig.fixedPromptConfig('B_F_NEG', negative: true),
      characterConfigList: const [],
      savedPromptConfigList: const [],
      paramConfig: ParamConfig(
        model: 'nai-diffusion-3',
        steps: 22,
        randomSeed: false,
        seed: 202,
      ),
      generationCount: 6,
      generationIntervalSec: 7,
    );
    final imported = GenerationProfile(
      rootPromptConfig: PayloadConfig.fixedPromptConfig('IMP __tmpl__'),
      negativePromptConfig:
          PayloadConfig.fixedPromptConfig('IMP_NEG', negative: true),
      characterConfigList: const [],
      savedPromptConfigList: [tmpl],
      paramConfig: ParamConfig(
        model: 'nai-diffusion-4-full',
        steps: 31,
        randomSeed: false,
        seed: 301,
      ),
      generationCount: 8,
      generationIntervalSec: 9,
    );

    final original = PayloadConfig(
      rootPromptConfig: aRandom.rootPromptConfig,
      negativePromptConfig: aRandom.negativePromptConfig,
      characterConfigList: aRandom.characterConfigList,
      savedPromptConfigList: aRandom.savedPromptConfigList,
      paramConfig: aRandom.paramConfig,
      settings: Settings.fromJson({}),
      overridePrompt: '',
      useOverridePrompt: false,
      useCharacterPromptWithOverride: false,
      promptSchemes: [
        PromptScheme(
          name: 'A',
          mode: PromptMode.random,
          profile: aRandom,
          fixedProfile: aFixed,
        ),
        PromptScheme(
          name: 'B',
          mode: PromptMode.fixed,
          profile: bRandom,
          fixedProfile: bFixed,
        ),
      ],
      currentPromptSchemeIndex: 1, // B_FIXED active at save time
      fixedProfile: imported,
      usingImportedFixedProfile: false,
    );

    final writerService = ConfigService()
      ..saveBox = saveBox
      ..currentUuid = 'five-target-uuid'
      ..configIndex = {
        'five-target-uuid': SavedConfigInfo(
          title: 'FiveTargets',
          lastModified: DateTime(2026, 3, 1),
        ),
      };
    await writerService.saveConfig(original.toJson());
    await saveBox.put('savedUuid', 'five-target-uuid');

    // Cold Hive restart on same temp directory.
    await Hive.close();
    Hive.init(temporaryDirectory.path);
    saveBox = await Hive.openBox<dynamic>('savedBox');

    final restartedService = ConfigService();
    final loadedMap = await restartedService.loadSavedConfigFromBox(saveBox);
    expect(restartedService.currentUuid, 'five-target-uuid');
    expect(restartedService.damagedConfigUuids, isEmpty);
    final cold = PayloadConfig.fromJson(loadedMap);

    // 1. Starts directly on B_FIXED.
    expect(cold.generationTarget, GenerationTarget.schemeFixed);
    final bFixedPayload = GeneratePayloadUseCase(payloadConfig: cold)().payload;
    expect(bFixedPayload['input'], 'B_F __tmpl__');
    expect(bFixedPayload['parameters']['steps'], 22);
    expect(cold.generationCount, 6);
    expect(cold.generationIntervalSec, 7);

    // 2. B_RANDOM expands template.
    cold.setPromptSchemeMode(1, PromptMode.random);
    final bRandomPayload =
        GeneratePayloadUseCase(payloadConfig: cold)().payload;
    expect(bRandomPayload['input'], 'B_R T_ONE');
    expect(bRandomPayload['parameters']['steps'], 21);
    expect(cold.generationCount, 5);

    // 3. A_RANDOM expands template and preserves characters.
    cold.selectPromptScheme(0);
    final aRandomPayload =
        GeneratePayloadUseCase(payloadConfig: cold)().payload;
    expect(aRandomPayload['input'], contains('A_R T_ONE'));
    expect(
        aRandomPayload['parameters']['characterPrompts'][0]['prompt'], 'A_R_C');
    expect(aRandomPayload['parameters']['steps'], 11);
    expect(cold.generationCount, 3);

    // 4. A_FIXED does not expand template and preserves characters.
    cold.setPromptSchemeMode(0, PromptMode.fixed);
    final aFixedPayload = GeneratePayloadUseCase(payloadConfig: cold)().payload;
    expect(aFixedPayload['input'], contains('A_F __tmpl__'));
    expect(
        aFixedPayload['parameters']['characterPrompts'][0]['prompt'], 'A_F_C');
    expect(aFixedPayload['parameters']['steps'], 12);
    expect(cold.generationCount, 4);

    // 5. IMPORTED preserves legacy saved list untouched & never expands templates.
    cold.activateImportedFixedProfile();
    final importedPayload =
        GeneratePayloadUseCase(payloadConfig: cold)().payload;
    expect(importedPayload['input'], 'IMP __tmpl__');
    expect(importedPayload['parameters']['steps'], 31);
    expect(cold.generationCount, 8);
    expect(cold.fixedProfile.savedPromptConfigList, hasLength(1));
  });

  test(
      'R3-M01: saveConfigIfFresh Zone guard is 1-shot and isolated per ConfigService instance',
      () async {
    final otherService = ConfigService()
      ..saveBox = saveBox
      ..currentUuid = 'other-uuid'
      ..configIndex = {
        'other-uuid': SavedConfigInfo(
          title: 'Other',
          lastModified: DateTime(2026),
        ),
      };

    var freshCalls = 0;
    Future<void>? siblingSave;
    Future<void>? otherInstanceSave;
    var freshResult = true;

    await expectLater(
      configService.saveConfigIfFresh(
        {'marker': 'guarded-stale'},
        isFresh: () {
          freshCalls++;
          // On the first pre-check inside saveConfigIfFresh, both a sibling save
          // on a second ConfigService instance and a second save inside the
          // Zone (Wait: after saveConfig already consumed the guard in
          // saveConfig, a sibling save in isFresh sees the Zone!).
          otherInstanceSave ??=
              otherService.saveConfig({'marker': 'sibling-2'});
          siblingSave ??= Future<void>.microtask(
            () => configService.saveConfig({'marker': 'sibling-same'}),
          );
          return freshResult;
        },
      ),
      completes,
    );
    await siblingSave;
    await otherInstanceSave;

    // Now test when isFresh transitions to false ONLY for the guarded call:
    // sibling save on otherService inside the same Zone must STILL succeed!
    freshResult = false;
    var secondFreshChecks = 0;
    late Future<void> guarded;
    late Future<void> unguardedSameService;
    late Future<void> unguardedOtherService;

    // Trigger inside a subclass/callback where isFresh runs inside the Zone:
    var allowCheck = true;
    guarded = configService.saveConfigIfFresh(
      {'marker': 'should-abort'},
      isFresh: () {
        secondFreshChecks++;
        if (secondFreshChecks == 1) {
          // Return true synchronously before saveConfig runs, then test sibling
          // call in Zone during _enqueue's delayed pre-write check.
          return true;
        }
        unguardedOtherService =
            otherService.saveConfig({'marker': 'other-unaffected'});
        unguardedSameService =
            configService.saveConfig({'marker': 'same-unaffected'});
        return allowCheck;
      },
    );
    allowCheck = false;

    await expectLater(guarded, throwsA(isA<ConfigSaveStaleException>()));
    await unguardedOtherService;
    await unguardedSameService;
    await configService.flush();
    await otherService.flush();

    expect(
      json.decode(saveBox.get('savedConfig-other-uuid') as String),
      {'marker': 'other-unaffected'},
    );
    expect(
      json.decode(saveBox.get('savedConfig-existing-config') as String),
      {'marker': 'same-unaffected'},
    );
    expect(freshCalls, greaterThanOrEqualTo(1));
  });

  test(
      'AC-07: local Hive recovery clamps out-of-range n_samples and repairs invalid types with backup',
      () async {
    final defaultJson = json.decode(await configService.loadDefaultConfig())
        as Map<String, dynamic>;
    final damaged = PayloadConfig.fromJson(defaultJson).toJson();
    (damaged['param_config'] as Map<String, dynamic>)['n_samples'] = 9;
    (damaged['imported_fixed_profile'] as Map<String, dynamic>)['param_config']
        ['n_samples'] = 'corrupted';
    final schemes = damaged['prompt_schemes'] as List<dynamic>;
    ((schemes.first as Map<String, dynamic>)['fixed_profile']
        as Map<String, dynamic>)['param_config']['n_samples'] = 0;

    final rawStored = json.encode(damaged);
    await saveBox.putAll({
      'savedUuid': 'bad-nsamples-uuid',
      'savedConfig-bad-nsamples-uuid': rawStored,
      'configIndex': json.encode({
        'bad-nsamples-uuid': SavedConfigInfo(
          title: 'Bad nSamples',
          lastModified: DateTime(2026, 3, 1),
        ).toJson(),
      }),
    });

    final restartingService = ConfigService();
    final restored = await restartingService.loadSavedConfigFromBox(saveBox);

    expect(restartingService.currentUuid, 'bad-nsamples-uuid');
    expect(restartingService.damagedConfigUuids, isEmpty);
    expect(saveBox.get('savedConfigBackup-bad-nsamples-uuid'), rawStored);
    restartingService.validateConfigJson(restored);
    final payload = PayloadConfig.fromJson(restored);
    expect(payload.randomProfile.paramConfig.nSamples, 8);
    expect(payload.fixedProfile.paramConfig.nSamples, 1);
    expect(payload.promptSchemes.first.fixedProfile.paramConfig.nSamples, 1);
  });
}
