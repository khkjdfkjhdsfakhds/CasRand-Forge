import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/core/constants/parameters.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/image_handoff_coordinator.dart';
import 'package:nai_casrand/data/models/metadata_import_options.dart';
import 'package:nai_casrand/data/models/navigation_request.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/prompt_token_snapshot.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/data/services/image_service.dart';
import 'package:nai_casrand/data/use_cases/generate_payload_use_case.dart';
import 'package:nai_casrand/ui/config_page/view_models/config_page_viewmodel.dart';
import 'package:nai_casrand/ui/config_page/widgets/config_page_view.dart';
import 'package:nai_casrand/ui/core/widgets/medium_effort_notice.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';
import 'package:nai_casrand/ui/navigation/view_models/metadata_drop_area_viewmodel.dart';
import 'package:nai_casrand/ui/navigation/widgets/image_import_dialog.dart';
import 'package:nai_casrand/ui/parameters_config/widgets/parameters_conifg_view.dart';
import 'package:nai_casrand/ui/prompt_config/widgets/prompt_config_view.dart';
import 'package:nai_casrand/ui/prompt_config/widgets/prompt_search_replace_bar.dart';
import 'package:nai_casrand/ui/prompt_tab/widgets/prompt_tab_view.dart';
import 'package:nai_casrand/ui/saved_config_list/widgets/saved_config_list_view.dart';

PromptConfig _prompt(String text, {String comment = 'root'}) => PromptConfig(
      comment: comment,
      shuffled: false,
      strs: [text],
      prompts: [],
    );

/// A configuration document written before prompt schemes existed.
Map<String, dynamic> _legacyJson() => {
      'prompt_config': _prompt('legacy positive').toJson(),
      'negative_prompt_config': _prompt('legacy negative').toJson(),
      'character_config': [CharacterConfig.fromEmpty().toJson()],
      'saved_config': [_prompt('saved', comment: 'shared').toJson()],
      'param_config': ParamConfig(steps: 17).toJson(),
      'settings': <String, dynamic>{},
      'generation_count': 7,
      'generation_interval': 3,
      'lock_to_all_combinations': true,
    };

PayloadConfig _twoSchemes() {
  final config = PayloadConfig.fromJson(_legacyJson());
  config.createPromptSchemeFromCurrent('测试用');
  config.rootPromptConfig = _prompt('test positive');
  config.negativePromptConfig = _prompt('test negative');
  config.characterConfigList = [];
  config.paramConfig.steps = 28;
  config.generationCount = 2;
  config.generationIntervalSec = 9;
  config.lockToAllCombinations = false;
  return config;
}

String _text(PromptConfig config) => config.strs.single;

PayloadConfig _fiveTargetConfig() {
  final aRandom = GenerationProfile(
    rootPromptConfig: _prompt('A_RANDOM'),
    negativePromptConfig: _prompt('A_RANDOM_NEG'),
    characterConfigList: [
      CharacterConfig.fromEmpty()
        ..positivePromptConfig = _prompt('A_RANDOM_CHAR'),
    ],
    savedPromptConfigList: [_prompt('tmpl_val', comment: 'tmpl')],
    paramConfig: ParamConfig(
      model: 'nai-diffusion-5-full',
      steps: 11,
      scale: 5.1,
      randomSeed: false,
      seed: 101,
      negativePrompt: 'A_RANDOM_PARAM_NEG',
    ),
    generationCount: 3,
    generationIntervalSec: 1,
    lockToAllCombinations: true,
  );
  final aFixed = GenerationProfile(
    rootPromptConfig: PayloadConfig.fixedPromptConfig('A_FIXED'),
    negativePromptConfig:
        PayloadConfig.fixedPromptConfig('A_FIXED_NEG', negative: true),
    characterConfigList: [
      CharacterConfig.fromEmpty()
        ..positivePromptConfig =
            PayloadConfig.fixedPromptConfig('A_FIXED_CHAR'),
    ],
    savedPromptConfigList: [],
    paramConfig: ParamConfig(
      model: 'nai-diffusion-4-5-full',
      steps: 12,
      scale: 5.2,
      randomSeed: false,
      seed: 102,
      negativePrompt: 'A_FIXED_NEG',
    ),
    generationCount: 4,
    generationIntervalSec: 2,
    lockToAllCombinations: false,
  );
  final bRandom = GenerationProfile(
    rootPromptConfig: _prompt('B_RANDOM'),
    negativePromptConfig: _prompt('B_RANDOM_NEG'),
    characterConfigList: [],
    savedPromptConfigList: aRandom.savedPromptConfigList,
    paramConfig: ParamConfig(
      model: 'nai-diffusion-5-curated',
      steps: 21,
      scale: 6.1,
      randomSeed: false,
      seed: 201,
      negativePrompt: 'B_RANDOM_PARAM_NEG',
    ),
    generationCount: 5,
    generationIntervalSec: 4,
    lockToAllCombinations: false,
  );
  final bFixed = GenerationProfile(
    rootPromptConfig: PayloadConfig.fixedPromptConfig('B_FIXED'),
    negativePromptConfig:
        PayloadConfig.fixedPromptConfig('B_FIXED_NEG', negative: true),
    characterConfigList: [
      CharacterConfig.fromEmpty()
        ..positivePromptConfig =
            PayloadConfig.fixedPromptConfig('B_FIXED_CHAR1'),
      CharacterConfig.fromEmpty()
        ..positivePromptConfig =
            PayloadConfig.fixedPromptConfig('B_FIXED_CHAR2'),
    ],
    savedPromptConfigList: [],
    paramConfig: ParamConfig(
      model: 'nai-diffusion-3',
      steps: 22,
      scale: 6.2,
      randomSeed: false,
      seed: 202,
      negativePrompt: 'B_FIXED_NEG',
    ),
    generationCount: 6,
    generationIntervalSec: 7,
    lockToAllCombinations: false,
  );
  final imported = GenerationProfile(
    rootPromptConfig: PayloadConfig.fixedPromptConfig('IMPORTED'),
    negativePromptConfig:
        PayloadConfig.fixedPromptConfig('IMPORTED_NEG', negative: true),
    characterConfigList: [
      CharacterConfig.fromEmpty()
        ..positivePromptConfig =
            PayloadConfig.fixedPromptConfig('IMPORTED_CHAR'),
    ],
    savedPromptConfigList: [],
    paramConfig: ParamConfig(
      model: 'nai-diffusion-4-full',
      steps: 31,
      scale: 7.3,
      randomSeed: false,
      seed: 301,
      negativePrompt: 'IMPORTED_NEG',
    ),
    generationCount: 8,
    generationIntervalSec: 9,
    lockToAllCombinations: false,
  );
  return PayloadConfig(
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
    currentPromptSchemeIndex: 0,
    fixedProfile: imported,
  );
}

class _TestAssetLoader extends AssetLoader {
  const _TestAssetLoader(this.translations);

  final Map<String, dynamic> translations;

  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async =>
      translations;
}

class _NoNetworkGenerationPageViewmodel extends GenerationPageViewmodel {
  @override
  void nextCommand() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('model', () {
    test('a legacy document becomes one scheme with its content intact', () {
      final config = PayloadConfig.fromJson(_legacyJson());

      expect(config.promptSchemes.map((s) => s.name), ['方案 1']);
      expect(config.currentPromptSchemeIndex, 0);
      expect(_text(config.rootPromptConfig), 'legacy positive');
      expect(_text(config.negativePromptConfig), 'legacy negative');
      expect(config.characterConfigList, hasLength(1));
      expect(config.paramConfig.steps, 17);
      expect(config.generationCount, 7);
      expect(config.generationIntervalSec, 3);
      expect(config.lockToAllCombinations, isTrue);
      expect(config.savedPromptConfigList.single.comment, 'shared');
    });

    test('loadJson also migrates a legacy document', () {
      final config = _twoSchemes()..loadJson(_legacyJson());

      expect(config.promptSchemes.map((s) => s.name), ['方案 1']);
      expect(_text(config.rootPromptConfig), 'legacy positive');
    });

    test('a new scheme is an independent copy appended to the list', () {
      final config = PayloadConfig.fromJson(_legacyJson());
      config.createPromptSchemeFromCurrent('方案 2');
      config.selectPromptScheme(0);
      config.createPromptSchemeFromCurrent('方案 3');

      expect(
        config.promptSchemes.map((s) => s.name),
        ['方案 1', '方案 2', '方案 3'],
      );
      expect(config.currentPromptSchemeIndex, 2);
      expect(_text(config.rootPromptConfig), 'legacy positive');
      expect(config.paramConfig.steps, 17);

      config.rootPromptConfig.strs = ['changed'];
      config.paramConfig.steps = 5;
      config.characterConfigList.clear();
      config.selectPromptScheme(0);
      expect(_text(config.rootPromptConfig), 'legacy positive');
      expect(config.paramConfig.steps, 17);
      expect(config.characterConfigList, hasLength(1));
    });

    test('a new scheme can stay inactive', () {
      final config = _twoSchemes();
      config.createPromptSchemeFromCurrent('三', activate: false);

      expect(config.promptSchemes.last.name, '三');
      expect(config.currentPromptScheme.name, '测试用');
      expect(
        _text(config.promptSchemes.last.profile.rootPromptConfig),
        'test positive',
      );
    });

    test('moving a scheme keeps the current scheme current', () {
      final config = _twoSchemes();
      config.createPromptSchemeFromCurrent('三', activate: false);

      config.movePromptScheme(2, 0);
      expect(config.promptSchemes.map((s) => s.name), ['三', '方案 1', '测试用']);
      expect(config.currentPromptScheme.name, '测试用');
      expect(config.currentPromptSchemeIndex, 2);

      config.movePromptScheme(2, 1);
      expect(config.promptSchemes.map((s) => s.name), ['三', '测试用', '方案 1']);
      expect(config.currentPromptSchemeIndex, 1);
      expect(() => config.movePromptScheme(0, 3), throwsRangeError);
    });

    test('switching changes every per-scheme field and nothing shared', () {
      final config = _twoSchemes();
      var notified = 0;
      config.addListener(() => notified++);
      final saved = config.savedPromptConfigList;
      final vibes = config.vibeConfigListV4;

      config.selectPromptScheme(0);

      expect(notified, 1);
      expect(_text(config.rootPromptConfig), 'legacy positive');
      expect(_text(config.negativePromptConfig), 'legacy negative');
      expect(config.characterConfigList, hasLength(1));
      expect(config.paramConfig.steps, 17);
      expect(config.generationCount, 7);
      expect(config.settings.generationCount, 7);
      expect(config.generationIntervalSec, 3);
      expect(config.lockToAllCombinations, isTrue);
      expect(identical(config.savedPromptConfigList, saved), isTrue);
      expect(identical(config.vibeConfigListV4, vibes), isTrue);

      config.selectPromptScheme(1);
      expect(_text(config.rootPromptConfig), 'test positive');
      expect(_text(config.negativePromptConfig), 'test negative');
      expect(config.characterConfigList, isEmpty);
      expect(config.generationCount, 2);
      expect(config.settings.lockToAllCombinations, isFalse);
    });

    test('the imported fixed profile is not affected by scheme changes', () {
      final config = _twoSchemes();
      config.activateImportedFixedProfile();
      expect(config.promptMode, PromptMode.fixed);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      final imported = config.activeProfile;
      expect(identical(imported, config.fixedProfile), isTrue);

      config.selectPromptScheme(0);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(identical(config.fixedProfile, imported), isTrue);

      config.switchPromptMode();
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(
          identical(config.activeProfile, config.promptSchemes[0].fixedProfile),
          isTrue);
      expect(identical(config.fixedProfile, imported), isTrue);

      final fixedSaved = config.fixedProfile.savedPromptConfigList;
      config.switchPromptMode();
      expect(
        identical(config.sharedSavedPromptConfigList, fixedSaved),
        isFalse,
      );
    });

    test('metadata import lands in fixed and leaves schemes untouched', () {
      final config = _twoSchemes();

      config.loadParamJson({'steps': 3, 'negative_prompt': 'from image'});

      expect(config.promptMode, PromptMode.fixed);
      expect(config.fixedProfile.paramConfig.steps, 3);
      expect(config.promptSchemes[0].profile.paramConfig.steps, 17);
      expect(config.promptSchemes[1].profile.paramConfig.steps, 28);
    });

    test('saved configs stay one shared list after every kind of change', () {
      final config = _twoSchemes();
      config.savedPromptConfigList.add(_prompt('later', comment: 'later'));
      config.selectPromptScheme(0);
      expect(config.savedPromptConfigList.map((c) => c.comment),
          ['shared', 'later']);

      final replacement = [_prompt('only', comment: 'only')];
      config.savedPromptConfigList = replacement;
      config.selectPromptScheme(1);
      expect(identical(config.savedPromptConfigList, replacement), isTrue);

      config.randomProfile = GenerationProfile.fromJson(_legacyJson());
      expect(identical(config.savedPromptConfigList, replacement), isTrue);
    });

    test('names are trimmed, required and unique', () {
      final config = _twoSchemes();

      expect(
          config.validatePromptSchemeName('  '), PromptSchemeNameError.empty);
      expect(config.validatePromptSchemeName(' 测试用 '),
          PromptSchemeNameError.duplicate);
      expect(config.validatePromptSchemeName('测试用', ignoreIndex: 1), isNull);
      expect(() => config.createPromptSchemeFromCurrent('测试用'),
          throwsArgumentError);
      expect(() => config.renamePromptScheme(0, ''), throwsArgumentError);

      config.renamePromptScheme(1, '  出图用 ');
      expect(config.promptSchemes[1].name, '出图用');
      expect(config.currentPromptSchemeIndex, 1);
    });

    test('the next default name skips names already taken', () {
      final config = PayloadConfig.fromJson(_legacyJson());
      config.createPromptSchemeFromCurrent('方案 2');
      config.renamePromptScheme(0, '方案 3');

      expect(config.nextPromptSchemeName(), '方案 4');
      expect(config.nextPromptSchemeName((n) => 'Scheme $n'), 'Scheme 3');
    });

    test('deleting keeps the right scheme selected and the last one stays', () {
      final config = _twoSchemes();
      config.createPromptSchemeFromCurrent('三');

      // Before the current one: the same scheme remains selected.
      config.deletePromptScheme(0);
      expect(config.currentPromptScheme.name, '三');

      // The selected last entry: the previous one becomes current.
      config.deletePromptScheme(1);
      expect(config.currentPromptScheme.name, '测试用');
      expect(config.settings.generationCount, 2);

      expect(() => config.deletePromptScheme(0), throwsStateError);
      expect(config.promptSchemes, hasLength(1));
    });

    test('every scheme resets its sequential state', () {
      final config = _twoSchemes();
      String next(GenerationProfile profile) =>
          profile.rootPromptConfig.getPrmpts(savedConfigs: const []).toPrompt();

      for (final scheme in config.promptSchemes) {
        scheme.profile.rootPromptConfig
          ..selectionMethod = 'single_sequential'
          ..strs = ['a', 'b', 'c'];
        expect(next(scheme.profile), 'a');
        expect(next(scheme.profile), 'b');
      }

      config.resetSequentialState();

      for (final scheme in config.promptSchemes) {
        expect(next(scheme.profile), 'a');
      }
    });

    test(
        'PromptScheme owns independent fixedProfile initialized without rolling random negative trees',
        () {
      final source = GenerationProfile(
        rootPromptConfig: _prompt('random root'),
        negativePromptConfig: PromptConfig(
          selectionMethod: 'single_sequential',
          shuffled: false,
          strs: ['neg-seq-1', 'neg-seq-2'],
          prompts: [],
        ),
        characterConfigList: [CharacterConfig.fromEmpty()],
        savedPromptConfigList: [_prompt('tmpl', comment: 'tmpl')],
        paramConfig: ParamConfig(
          model: 'nai-diffusion-4-5-full',
          steps: 33,
          negativePrompt: 'direct-param-neg',
        ),
        generationCount: 9,
        generationIntervalSec: 5,
        lockToAllCombinations: true,
      );

      final scheme = PromptScheme(name: 'A', profile: source);

      expect(scheme.mode, PromptMode.random);
      expect(scheme.activeProfile, same(source));
      expect(scheme.fixedProfile.rootPromptConfig.strs, isEmpty);
      expect(
          scheme.fixedProfile.negativePromptConfig.strs, ['direct-param-neg']);
      expect(scheme.fixedProfile.characterConfigList, isEmpty);
      expect(scheme.fixedProfile.savedPromptConfigList, isEmpty);
      expect(scheme.fixedProfile.paramConfig.steps, 33);
      expect(scheme.fixedProfile.paramConfig.model, 'nai-diffusion-4-5-full');
      expect(scheme.fixedProfile.generationCount, 1);
      expect(scheme.fixedProfile.generationIntervalSec, 5);
      expect(scheme.fixedProfile.lockToAllCombinations, isFalse);
      // Random negative sequence must not be advanced or consumed.
      expect(
        source.negativePromptConfig
            .getPrmpts(savedConfigs: const []).toPrompt(),
        'neg-seq-1',
      );

      scheme.fixedProfile.paramConfig.steps = 12;
      expect(source.paramConfig.steps, 33);

      scheme.mode = PromptMode.fixed;
      expect(scheme.activeProfile, same(scheme.fixedProfile));

      final emptyNegSource = GenerationProfile.fromJson(source.toJson())
        ..paramConfig.negativePrompt = '   ';
      final emptyNegScheme = PromptScheme(name: 'B', profile: emptyNegSource);
      expect(emptyNegScheme.fixedProfile.negativePromptConfig.strs, isEmpty);

      final currentJson = scheme.toJson(current: true);
      expect(currentJson['name'], 'A');
      expect(currentJson['mode'], 'fixed');
      expect(currentJson.containsKey('prompt_config'), isFalse);
      expect(currentJson['fixed_profile'], isA<Map<String, dynamic>>());
      expect(
        (currentJson['fixed_profile'] as Map).containsKey('saved_config'),
        isFalse,
      );
      expect(currentJson['fixed_profile']['param_config']['steps'], 12);

      final nonCurrentJson = scheme.toJson(current: false);
      expect(nonCurrentJson['name'], 'A');
      expect(nonCurrentJson['mode'], 'fixed');
      expect(nonCurrentJson['prompt_config']['strs'], ['random root']);
      expect(nonCurrentJson.containsKey('saved_config'), isFalse);
      expect(nonCurrentJson['fixed_profile']['param_config']['steps'], 12);
    });

    test(
        'three generation targets transition cleanly across all mutators without corrupting inactive states',
        () {
      final config = _fiveTargetConfig();
      var notified = 0;
      config.addListener(() => notified++);

      // Initial state: scheme A random (A_RANDOM).
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(config.promptMode, PromptMode.random);
      expect(config.usingImportedFixedProfile, isFalse);
      expect(_text(config.rootPromptConfig), 'A_RANDOM');
      expect(config.settings.generationCount, 3);
      expect(config.settings.generationIntervalSec, 1);
      expect(config.settings.lockToAllCombinations, isTrue);

      // Toggling inactive scheme B's mode does not switch target or alter settings.
      config.setPromptSchemeMode(1, PromptMode.random);
      expect(notified, 1);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(config.currentPromptSchemeIndex, 0);
      expect(config.promptSchemes[1].mode, PromptMode.random);
      expect(config.settings.generationCount, 3);
      expect(config.settings.lockToAllCombinations, isTrue);

      // Restore B to fixed, then activate scheme A's fixed side (A_FIXED).
      config.setPromptSchemeMode(1, PromptMode.fixed);
      notified = 0;
      config.setPromptSchemeMode(0, PromptMode.fixed);
      expect(notified, 1);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.promptMode, PromptMode.fixed);
      expect(_text(config.rootPromptConfig), 'A_FIXED');
      expect(config.paramConfig.steps, 12);
      expect(config.settings.generationCount, 4);
      expect(config.settings.generationIntervalSec, 2);
      expect(config.settings.lockToAllCombinations, isFalse);

      // Switching from scheme A (fixed) to scheme B (fixed) updates settings and notifies.
      notified = 0;
      config.selectPromptScheme(1);
      expect(notified, 1);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.promptMode, PromptMode.fixed);
      expect(_text(config.rootPromptConfig), 'B_FIXED');
      expect(config.paramConfig.steps, 22);
      expect(config.settings.generationCount, 6);
      expect(config.settings.generationIntervalSec, 7);

      // Activate imported fixed area (IMPORTED) while remembering scheme B.
      notified = 0;
      config.activateImportedFixedProfile();
      expect(notified, 1);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.usingImportedFixedProfile, isTrue);
      expect(config.promptMode, PromptMode.fixed);
      expect(config.currentPromptSchemeIndex, 1);
      expect(_text(config.rootPromptConfig), 'IMPORTED');
      expect(config.paramConfig.steps, 31);
      expect(config.settings.generationCount, 8);
      expect(config.settings.generationIntervalSec, 9);

      // Calling activateImportedFixedProfile again is a strict no-op.
      config.activateImportedFixedProfile();
      expect(notified, 1);

      // setPromptSchemeMode on importedFixed updates remembered scheme's mode only; stays importedFixed.
      config.setPromptSchemeMode(1, PromptMode.random);
      expect(notified, 2);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.promptSchemes[1].mode, PromptMode.random);
      expect(config.settings.generationCount, 8);

      // Restore B to fixed, then selectPromptScheme(1) (EVEN though index==1) leaves importedFixed -> B_FIXED!
      config.setPromptSchemeMode(1, PromptMode.fixed);
      notified = 0;
      config.selectPromptScheme(1);
      expect(notified, 1);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.usingImportedFixedProfile, isFalse);
      expect(_text(config.rootPromptConfig), 'B_FIXED');
      expect(config.settings.generationCount, 6);

      // switchPromptMode from schemeFixed -> schemeRandom on B; from schemeRandom -> schemeFixed on B.
      config.switchPromptMode();
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(_text(config.rootPromptConfig), 'B_RANDOM');
      expect(config.settings.generationCount, 5);
      config.switchPromptMode();
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(_text(config.rootPromptConfig), 'B_FIXED');

      // switchPromptMode from importedFixed returns to remembered scheme (B) in random mode without changing A's mode.
      config.setPromptSchemeMode(0, PromptMode.fixed);
      config.activateImportedFixedProfile();
      config.switchPromptMode();
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(config.currentPromptSchemeIndex, 1);
      expect(config.promptSchemes[1].mode, PromptMode.random);
      expect(config.promptSchemes[0].mode, PromptMode.fixed);
      expect(_text(config.rootPromptConfig), 'B_RANDOM');
      expect(config.settings.generationCount, 5);
    });

    test(
        'createPromptSchemeFromCurrent, saveImportedFixedAsScheme, deletePromptScheme, and resetSequentialState handle dual-mode profiles cleanly',
        () {
      final config = _fiveTargetConfig();
      // Make scheme B (index 1, mode: fixed) current, then create from current while on importedFixed.
      config.selectPromptScheme(1);
      config.activateImportedFixedProfile();
      config.createPromptSchemeFromCurrent('B_COPY', activate: false);

      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.promptSchemes.last.name, 'B_COPY');
      expect(config.promptSchemes.last.mode, PromptMode.fixed);
      expect(_text(config.promptSchemes.last.profile.rootPromptConfig),
          'B_RANDOM');
      expect(_text(config.promptSchemes.last.fixedProfile.rootPromptConfig),
          'B_FIXED');
      expect(config.promptSchemes.last.fixedProfile.paramConfig.steps, 22);
      expect(
        identical(
          config.promptSchemes.last.profile.savedPromptConfigList,
          config.sharedSavedPromptConfigList,
        ),
        isTrue,
      );
      expect(config.promptSchemes.last.fixedProfile.savedPromptConfigList,
          isEmpty);

      // Mutating copy (including nested character configs) does not mutate source scheme B.
      config.promptSchemes[1].fixedProfile.characterConfigList = [
        CharacterConfig.fromEmpty()
          ..enabled = true
          ..positivePromptConfig = PayloadConfig.fixedPromptConfig('B_CHAR')
          ..negativePromptConfig =
              PayloadConfig.fixedPromptConfig('B_CHAR_NEG', negative: true),
      ];
      config.createPromptSchemeFromCurrent('B_CHAR_COPY', activate: false);
      final charCopy = config.promptSchemes.last;
      charCopy.fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('MODIFIED');
      charCopy.fixedProfile.characterConfigList[0]
        ..enabled = false
        ..positivePromptConfig.strs[0] = 'MODIFIED_CHAR'
        ..negativePromptConfig.strs[0] = 'MODIFIED_CHAR_NEG';
      expect(_text(config.promptSchemes[1].fixedProfile.rootPromptConfig),
          'B_FIXED');
      expect(
          config.promptSchemes[1].fixedProfile.characterConfigList[0].enabled,
          isTrue);
      expect(
          _text(config.promptSchemes[1].fixedProfile.characterConfigList[0]
              .positivePromptConfig),
          'B_CHAR');
      expect(
          _text(config.promptSchemes[1].fixedProfile.characterConfigList[0]
              .negativePromptConfig),
          'B_CHAR_NEG');

      // saveImportedFixedAsScheme preserves imported fixed and creates clean random sharing templates.
      config.saveImportedFixedAsScheme('FROM_IMPORTED');
      expect(config.generationTarget, GenerationTarget.importedFixed);
      final savedScheme = config.promptSchemes.last;
      expect(savedScheme.name, 'FROM_IMPORTED');
      expect(savedScheme.mode, PromptMode.fixed);
      expect(_text(savedScheme.fixedProfile.rootPromptConfig), 'IMPORTED');
      expect(
          _text(savedScheme.fixedProfile.negativePromptConfig), 'IMPORTED_NEG');
      expect(savedScheme.fixedProfile.characterConfigList, hasLength(1));
      // Mutating saved scheme's nested character config must not mutate fixedProfile.
      savedScheme.fixedProfile.characterConfigList[0]
        ..enabled = false
        ..positivePromptConfig.strs[0] = 'MUTATED_SAVED_CHAR';
      expect(config.fixedProfile.characterConfigList[0].enabled, isTrue);
      expect(
        _text(config.fixedProfile.characterConfigList[0].positivePromptConfig),
        'IMPORTED_CHAR',
      );
      config.deletePromptScheme(config.promptSchemes.length - 1);
      config.saveImportedFixedAsScheme('FROM_IMPORTED');
      final savedScheme2 = config.promptSchemes.last;
      expect(savedScheme2.fixedProfile.paramConfig.steps, 31);
      expect(savedScheme2.fixedProfile.generationCount, 8);
      expect(savedScheme2.fixedProfile.generationIntervalSec, 9);
      expect(savedScheme2.profile.rootPromptConfig.strs, isEmpty);
      expect(savedScheme2.profile.negativePromptConfig.strs, ['IMPORTED_NEG']);
      expect(savedScheme2.profile.characterConfigList, isEmpty);
      expect(
        identical(
          savedScheme2.profile.savedPromptConfigList,
          config.sharedSavedPromptConfigList,
        ),
        isTrue,
      );
      expect(savedScheme2.profile.paramConfig.steps, 31);
      expect(savedScheme2.profile.generationCount, 8);
      expect(savedScheme2.profile.generationIntervalSec, 9);
      expect(savedScheme2.profile.lockToAllCombinations, isFalse);

      // Deleting non-active schemes while on importedFixed keeps importedFixed settings untouched.
      config.deletePromptScheme(4);
      config.deletePromptScheme(3);
      config.deletePromptScheme(2);
      config.deletePromptScheme(0);
      expect(config.promptSchemes.map((s) => s.name), ['B']);
      expect(config.currentPromptSchemeIndex, 0);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.settings.generationCount, 8);
      expect(() => config.deletePromptScheme(0), throwsStateError);

      // resetSequentialState resets random, per-scheme fixed, AND imported fixed.
      final resetConfig = _fiveTargetConfig();
      resetConfig.promptSchemes[0].profile.rootPromptConfig
        ..selectionMethod = 'single_sequential'
        ..strs = ['r1', 'r2'];
      resetConfig.promptSchemes[0].fixedProfile.rootPromptConfig
        ..selectionMethod = 'single_sequential'
        ..strs = ['sf1', 'sf2'];
      resetConfig.fixedProfile.rootPromptConfig
        ..selectionMethod = 'single_sequential'
        ..strs = ['if1', 'if2'];
      expect(
        resetConfig.promptSchemes[0].profile.rootPromptConfig
            .getPrmpts(savedConfigs: const []).toPrompt(),
        'r1',
      );
      expect(
        resetConfig.promptSchemes[0].fixedProfile.rootPromptConfig
            .getPrmpts(savedConfigs: const []).toPrompt(),
        'sf1',
      );
      expect(
        resetConfig.fixedProfile.rootPromptConfig
            .getPrmpts(savedConfigs: const []).toPrompt(),
        'if1',
      );
      resetConfig.resetSequentialState();
      expect(
        resetConfig.promptSchemes[0].profile.rootPromptConfig
            .getPrmpts(savedConfigs: const []).toPrompt(),
        'r1',
      );
      expect(
        resetConfig.promptSchemes[0].fixedProfile.rootPromptConfig
            .getPrmpts(savedConfigs: const []).toPrompt(),
        'sf1',
      );
      expect(
        resetConfig.fixedProfile.rootPromptConfig
            .getPrmpts(savedConfigs: const []).toPrompt(),
        'if1',
      );
    });

    test(
        'scheduling authority and fixed compat accessors follow activeProfile without leaking inactive edits',
        () {
      final config = _fiveTargetConfig();
      // Active is schemeRandom (A_RANDOM): count 3, interval 1, lock true.
      expect(config.lockToAllCombinations, isTrue);
      expect(config.settings.lockToAllCombinations, isTrue);

      // Shared templates remain accessible from all 3 targets.
      expect(config.sharedSavedPromptConfigList.single.comment, 'tmpl');

      // Mutating inactive scheme B (both random and fixed) or importedFixed never mutates settings.
      config.promptSchemes[1].profile.generationCount = 99;
      config.promptSchemes[1].fixedProfile.generationCount = 88;
      config.fixedProfile.generationCount = 77;
      expect(config.generationCount, 3);
      expect(config.settings.generationCount, 3);

      // Switch to schemeFixed (A_FIXED): lockToAllCombinations is always false in fixed mode,
      // even if settings had stale true or activeProfile had true.
      config.promptSchemes[0].fixedProfile.lockToAllCombinations = true;
      config.setPromptSchemeMode(0, PromptMode.fixed);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.lockToAllCombinations, isFalse);
      expect(config.settings.lockToAllCombinations, isFalse);
      config.lockToAllCombinations = true;
      expect(config.lockToAllCombinations, isFalse);
      expect(config.settings.lockToAllCombinations, isFalse);

      // setNegativePromptFromString, overridePrompt, and useCharacterPromptWithOverride operate on active schemeFixed!
      config.setNegativePromptFromString('A_FIXED_UPDATED_NEG');
      expect(config.promptSchemes[0].fixedProfile.negativePromptConfig.strs,
          ['A_FIXED_UPDATED_NEG']);
      expect(config.promptSchemes[0].fixedProfile.paramConfig.negativePrompt,
          'A_FIXED_UPDATED_NEG');
      expect(config.fixedProfile.negativePromptConfig.strs, ['IMPORTED_NEG']);

      config.overridePrompt = 'A_FIXED_OVERRIDE';
      expect(config.overridePrompt, 'A_FIXED_OVERRIDE');
      expect(config.promptSchemes[0].fixedProfile.rootPromptConfig.strs,
          ['A_FIXED_OVERRIDE']);
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);

      config.useCharacterPromptWithOverride = false;
      expect(config.useCharacterPromptWithOverride, isFalse);
      expect(
          config
              .promptSchemes[0].fixedProfile.characterConfigList.single.enabled,
          isFalse);
      expect(config.fixedProfile.characterConfigList.single.enabled, isTrue);

      // Shared templates still resolve to randomProfile's list.
      expect(config.sharedSavedPromptConfigList.single.comment, 'tmpl');

      // Now activate importedFixed and verify compat accessors target importedFixed.
      config.activateImportedFixedProfile();
      expect(config.overridePrompt, 'IMPORTED');
      config.setNegativePromptFromString('IMPORTED_UPDATED_NEG');
      expect(config.fixedProfile.negativePromptConfig.strs,
          ['IMPORTED_UPDATED_NEG']);
      expect(config.promptSchemes[0].fixedProfile.negativePromptConfig.strs,
          ['A_FIXED_UPDATED_NEG']);
      expect(config.sharedSavedPromptConfigList.single.comment, 'tmpl');
    });

    test(
        'fixed mode never expands __xxx__ templates across schemeFixed, importedFixed, characters, negative, or snapshots while keeping legacy saved lists',
        () {
      final config = _fiveTargetConfig();
      final sharedTmpl = PromptConfig(
        selectionMethod: 'single_sequential',
        shuffled: false,
        comment: 'tmpl',
        strs: ['exp1', 'exp2', 'exp3'],
        prompts: [],
      );
      config.sharedSavedPromptConfigList
        ..clear()
        ..add(sharedTmpl);
      final legacyFixedTmpl = PromptConfig(
        selectionMethod: 'single_sequential',
        shuffled: false,
        comment: 'legacy_tmpl',
        strs: ['leg1', 'leg2', 'leg3', 'leg4'],
        prompts: [],
      );

      // 1. schemeFixed (A_FIXED)
      config.setPromptSchemeMode(0, PromptMode.fixed);
      config.promptSchemes[0].fixedProfile
        ..rootPromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__')
        ..negativePromptConfig =
            PayloadConfig.fixedPromptConfig('__tmpl__', negative: true)
        ..characterConfigList = [
          CharacterConfig.fromEmpty()
            ..enabled = true
            ..positivePromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__')
            ..negativePromptConfig =
                PayloadConfig.fixedPromptConfig('__tmpl__', negative: true),
        ]
        ..savedPromptConfigList = [sharedTmpl];

      expect(config.totalCombinationCycle, BigInt.one);
      final schemeSnapshot = PromptTokenSnapshot.fixed(config)!;
      expect(schemeSnapshot.positive, ['__tmpl__', '__tmpl__']);
      expect(schemeSnapshot.negative, ['__tmpl__', '__tmpl__']);

      final schemePayload =
          GeneratePayloadUseCase(payloadConfig: config)().payload;
      expect(schemePayload['input'], '__tmpl__');
      expect(schemePayload['parameters']['negative_prompt'], '__tmpl__');
      expect(schemePayload['parameters']['characterPrompts'][0]['prompt'],
          '__tmpl__');
      expect(
          schemePayload['parameters']['characterPrompts'][0]['uc'], '__tmpl__');

      // 2. importedFixed with legacy savedPromptConfigList preserved untouched
      config.activateImportedFixedProfile();
      config.fixedProfile
        ..rootPromptConfig =
            PayloadConfig.fixedPromptConfig('__tmpl__ __legacy_tmpl__')
        ..negativePromptConfig =
            PayloadConfig.fixedPromptConfig('__legacy_tmpl__', negative: true)
        ..characterConfigList = [
          CharacterConfig.fromEmpty()
            ..enabled = true
            ..positivePromptConfig =
                PayloadConfig.fixedPromptConfig('__legacy_tmpl__')
            ..negativePromptConfig =
                PayloadConfig.fixedPromptConfig('__tmpl__', negative: true),
        ]
        ..savedPromptConfigList = [legacyFixedTmpl];

      expect(config.totalCombinationCycle, BigInt.one);
      final importedSnapshot = PromptTokenSnapshot.fixed(config)!;
      expect(importedSnapshot.positive,
          ['__tmpl__ __legacy_tmpl__', '__legacy_tmpl__']);
      expect(importedSnapshot.negative, ['__legacy_tmpl__', '__tmpl__']);

      final importedPayload =
          GeneratePayloadUseCase(payloadConfig: config)().payload;
      expect(importedPayload['input'], '__tmpl__ __legacy_tmpl__');
      expect(
          importedPayload['parameters']['negative_prompt'], '__legacy_tmpl__');
      expect(importedPayload['parameters']['characterPrompts'][0]['prompt'],
          '__legacy_tmpl__');
      expect(importedPayload['parameters']['characterPrompts'][0]['uc'],
          '__tmpl__');
      expect(
          config.fixedProfile.savedPromptConfigList, [same(legacyFixedTmpl)]);

      // 3. schemeRandom still expands shared templates normally.
      config.selectPromptScheme(0);
      config.setPromptSchemeMode(0, PromptMode.random);
      config.rootPromptConfig = _prompt('__tmpl__');
      expect(config.totalCombinationCycle, BigInt.from(3));
      expect(GeneratePayloadUseCase(payloadConfig: config)().payload['input'],
          'exp1');
    });

    test(
        'importedFixedRevision bumps on successful imports and treats zero-loaded imports as strict no-ops',
        () {
      final config = _fiveTargetConfig();
      expect(config.importedFixedRevision, 0);
      expect(config.toJson().containsKey('imported_fixed_revision'), isFalse);

      // Start from schemeFixed (A_FIXED).
      config.setPromptSchemeMode(0, PromptMode.fixed);
      expect(config.generationTarget, GenerationTarget.schemeFixed);

      var notified = 0;
      config.addListener(() => notified++);

      // Zero-loaded calls must not mutate, switch target, bump revision, or notify.
      expect(config.loadParamJson(const {'unknown_key': 123}), 0);
      expect(
        config.importMetadataSelectively(
          const {'steps': 28},
          options: const MetadataImportOptions(
            prompt: false,
            undesiredContent: false,
            characters: false,
            settings: false,
            seed: false,
          ),
        ),
        0,
      );
      expect(config.importMetadataToFixedProfile(const {}), 0);
      expect(config.importedFixedRevision, 0);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(notified, 0);
      expect(_text(config.fixedProfile.rootPromptConfig), 'IMPORTED');

      // loadParamJson with valid field switches to importedFixed and bumps revision.
      expect(config.loadParamJson(const {'steps': 19}), 1);
      expect(config.importedFixedRevision, 1);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.fixedProfile.paramConfig.steps, 19);
      expect(_text(config.promptSchemes[0].fixedProfile.rootPromptConfig),
          'A_FIXED');
      expect(notified, 1);

      // importMetadataSelectively switches back from schemeRandom and bumps revision.
      config.setPromptSchemeMode(0, PromptMode.random);
      config.selectPromptScheme(0);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(
        config.importMetadataSelectively(
          const {'uc': 'SEL_NEG'},
          prompt: 'SEL_PROMPT',
          options: const MetadataImportOptions(
            prompt: true,
            undesiredContent: true,
            characters: false,
            settings: false,
            seed: false,
          ),
        ),
        2,
      );
      expect(config.importedFixedRevision, 2);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(_text(config.fixedProfile.rootPromptConfig), 'SEL_PROMPT');

      // importMetadataToFixedProfile bumps revision again.
      expect(
        config.importMetadataToFixedProfile(
          const {'steps': 25},
          prompt: 'FULL_PROMPT',
        ),
        greaterThan(0),
      );
      expect(config.importedFixedRevision, 3);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(_text(config.fixedProfile.rootPromptConfig), 'FULL_PROMPT');
    });
  });

  group('persistence', () {
    test('the top level is the current scheme so older versions can read it',
        () {
      final config = _twoSchemes();
      final json = config.toJson();

      expect(json['current_prompt_scheme'], 1);
      expect(json['param_config']['steps'], 28);
      expect(json['prompt_config']['strs'], ['test positive']);
      expect(json['generation_count'], 2);
      final entries = json['prompt_schemes'] as List;
      expect(entries[1]['name'], '测试用');
      expect(entries[1]['mode'], 'random');
      expect((entries[1] as Map).containsKey('prompt_config'), isFalse);
      expect(entries[1]['fixed_profile'], isA<Map<String, dynamic>>());
      expect(
        (entries[1]['fixed_profile'] as Map).containsKey('saved_config'),
        isFalse,
      );
      expect(entries[0]['name'], '方案 1');
      expect(entries[0]['mode'], 'random');
      expect(entries[0]['prompt_config']['strs'], ['legacy positive']);
      expect(entries[0]['param_config']['steps'], 17);
      expect((entries[0] as Map).containsKey('saved_config'), isFalse);
      expect(entries[0]['fixed_profile'], isA<Map<String, dynamic>>());
      expect(json['saved_config'], hasLength(1));
      expect(json['use_imported_fixed'], isFalse);
      expect(json['imported_fixed_profile'], isA<Map<String, dynamic>>());
    });

    void expectBothSchemes(PayloadConfig config) {
      expect(config.promptSchemes.map((s) => s.name), ['方案 1', '测试用']);
      expect(config.currentPromptSchemeIndex, 1);
      expect(_text(config.rootPromptConfig), 'test positive');
      expect(config.paramConfig.steps, 28);
      expect(config.settings.generationCount, 2);
      config.selectPromptScheme(0);
      expect(_text(config.rootPromptConfig), 'legacy positive');
      expect(_text(config.negativePromptConfig), 'legacy negative');
      expect(config.characterConfigList, hasLength(1));
      expect(config.paramConfig.steps, 17);
      expect(config.generationCount, 7);
      expect(config.lockToAllCombinations, isTrue);
      final saved = config.savedPromptConfigList;
      config.selectPromptScheme(1);
      expect(identical(config.savedPromptConfigList, saved), isTrue);
    }

    test('schemes survive fromJson through real JSON text', () {
      final text = jsonEncode(_twoSchemes().toJson());
      expectBothSchemes(PayloadConfig.fromJson(jsonDecode(text)));
    });

    test('schemes survive loadJson through real JSON text', () {
      final text = jsonEncode(_twoSchemes().toJson());
      expectBothSchemes(
        PayloadConfig.fromJson(_legacyJson())..loadJson(jsonDecode(text)),
      );
    });

    test('schemes survive a shareable export and import', () {
      final text = jsonEncode(_twoSchemes().toShareableJson());
      final target = PayloadConfig.fromJson(_legacyJson())
        ..settings.updatePrimaryApiKey('pst-local');
      target.loadShareableJson(jsonDecode(text));
      expectBothSchemes(target);
      expect(target.settings.apiKey, 'pst-local');
    });

    test('a damaged index or nameless entry cannot prevent loading', () {
      final json = jsonDecode(jsonEncode(_twoSchemes().toJson()))
          as Map<String, dynamic>;
      json['current_prompt_scheme'] = 99;
      (json['prompt_schemes'] as List)[0]['name'] = '  ';

      final config = PayloadConfig.fromJson(json);

      expect(config.currentPromptSchemeIndex, 1);
      expect(config.promptSchemes[0].name, '方案 1');
    });

    test('import validation rejects inconsistent scheme documents', () {
      Map<String, dynamic> valid() =>
          jsonDecode(jsonEncode(_twoSchemes().toJson()));
      final service = ConfigService();

      service.validateConfigJson(valid());
      service.validateConfigJson(_legacyJson());

      for (final (label, mutate) in <(String, void Function(Map))>[
        ('not a list', (json) => json['prompt_schemes'] = 'x'),
        ('empty', (json) => json['prompt_schemes'] = []),
        ('entry type', (json) => json['prompt_schemes'][0] = 3),
        ('index type', (json) => json['current_prompt_scheme'] = 'a'),
        ('index range', (json) => json['current_prompt_scheme'] = 2),
        ('no content', (json) => json['prompt_schemes'][0] = {'name': 'a'}),
      ]) {
        final json = valid();
        mutate(json);
        expect(
          () => service.validateConfigJson(json),
          throwsA(isA<ConfigValidationException>()),
          reason: label,
        );
      }
    });

    void expectAllFiveProfiles(PayloadConfig config) {
      expect(config.promptSchemes.map((s) => s.name), ['A', 'B']);
      expect(
          _text(config.promptSchemes[0].profile.rootPromptConfig), 'A_RANDOM');
      expect(config.promptSchemes[0].profile.paramConfig.steps, 11);
      expect(config.promptSchemes[0].profile.generationCount, 3);
      expect(config.promptSchemes[0].profile.lockToAllCombinations, isTrue);
      expect(_text(config.promptSchemes[0].fixedProfile.rootPromptConfig),
          'A_FIXED');
      expect(_text(config.promptSchemes[0].fixedProfile.negativePromptConfig),
          'A_FIXED_NEG');
      expect(config.promptSchemes[0].fixedProfile.paramConfig.steps, 12);
      expect(config.promptSchemes[0].fixedProfile.generationCount, 4);
      expect(config.promptSchemes[0].fixedProfile.generationIntervalSec, 2);

      expect(
          _text(config.promptSchemes[1].profile.rootPromptConfig), 'B_RANDOM');
      expect(config.promptSchemes[1].profile.paramConfig.steps, 21);
      expect(config.promptSchemes[1].profile.generationCount, 5);
      expect(_text(config.promptSchemes[1].fixedProfile.rootPromptConfig),
          'B_FIXED');
      expect(config.promptSchemes[1].fixedProfile.characterConfigList,
          hasLength(2));
      expect(config.promptSchemes[1].fixedProfile.paramConfig.steps, 22);
      expect(config.promptSchemes[1].fixedProfile.generationCount, 6);
      expect(config.promptSchemes[1].fixedProfile.generationIntervalSec, 7);

      expect(_text(config.fixedProfile.rootPromptConfig), 'IMPORTED');
      expect(_text(config.fixedProfile.negativePromptConfig), 'IMPORTED_NEG');
      expect(config.fixedProfile.paramConfig.steps, 31);
      expect(config.fixedProfile.generationCount, 8);
      expect(config.fixedProfile.generationIntervalSec, 9);
    }

    test(
        'all 5 profiles and all 3 active targets round-trip across fromJson, loadJson, and loadShareableJson',
        () {
      for (final target in GenerationTarget.values) {
        final source = _fiveTargetConfig();
        switch (target) {
          case GenerationTarget.schemeRandom:
            break; // Scheme A random (index 0)
          case GenerationTarget.schemeFixed:
            source.setPromptSchemeMode(0, PromptMode.fixed); // A_FIXED
            break;
          case GenerationTarget.importedFixed:
            source
                .activateImportedFixedProfile(); // IMPORTED while A is random, B is fixed
            break;
        }
        final raw =
            jsonDecode(jsonEncode(source.toJson())) as Map<String, dynamic>;

        final fromJsonConfig = PayloadConfig.fromJson(raw);
        expectAllFiveProfiles(fromJsonConfig);
        expect(fromJsonConfig.generationTarget, target);
        expect(fromJsonConfig.currentPromptSchemeIndex, 0);
        expect(fromJsonConfig.promptSchemes[1].mode, PromptMode.fixed);

        final loadJsonConfig = PayloadConfig.fromJson(_legacyJson());
        final revBefore = loadJsonConfig.importedFixedRevision;
        loadJsonConfig.loadJson(raw);
        expectAllFiveProfiles(loadJsonConfig);
        expect(loadJsonConfig.generationTarget, target);
        expect(loadJsonConfig.importedFixedRevision, revBefore + 1);

        final shareableRaw = jsonDecode(jsonEncode(source.toShareableJson()))
            as Map<String, dynamic>;
        final shareTarget = PayloadConfig.fromJson(_legacyJson())
          ..settings.updatePrimaryApiKey('pst-keep-me')
          ..settings.proxy = '127.0.0.1:7897'
          ..settings.parallelApiEnabled = true;
        shareTarget.loadShareableJson(shareableRaw);
        expectAllFiveProfiles(shareTarget);
        expect(shareTarget.generationTarget, target);
        expect(shareTarget.settings.apiKey, 'pst-keep-me');
        expect(shareTarget.settings.proxy, '127.0.0.1:7897');
        expect(shareTarget.settings.parallelApiEnabled, isTrue);
      }
    });

    test(
        'fromJson and loadJson unify fixed-profile missing defaults and preserve explicit zero',
        () {
      Map<String, dynamic> docWithFixed({int? count, int? interval}) {
        final fixedMap = <String, dynamic>{
          'prompt_config': PayloadConfig.fixedPromptConfig('IMP').toJson(),
          'negative_prompt_config':
              PayloadConfig.fixedPromptConfig('NEG', negative: true).toJson(),
          'character_config': <dynamic>[],
          'param_config': ParamConfig().toJson(),
          if (count != null) 'generation_count': count,
          if (interval != null) 'generation_interval': interval,
        };
        final schemeFixedMap = <String, dynamic>{
          'prompt_config': PayloadConfig.fixedPromptConfig('SCH_F').toJson(),
          'negative_prompt_config':
              PayloadConfig.fixedPromptConfig('SCH_NEG', negative: true)
                  .toJson(),
          'character_config': <dynamic>[],
          'param_config': ParamConfig().toJson(),
          if (count != null) 'generation_count': count,
          if (interval != null) 'generation_interval': interval,
        };
        return {
          'prompt_config': _prompt('RAND').toJson(),
          'negative_prompt_config': _prompt('RAND_NEG').toJson(),
          'character_config': <dynamic>[],
          'saved_config': <dynamic>[],
          'param_config': ParamConfig().toJson(),
          'settings': {'generation_interval': 6},
          'use_imported_fixed': false,
          'current_prompt_scheme': 0,
          'prompt_schemes': [
            {
              'name': '方案 1',
              'mode': 'random',
              'fixed_profile': schemeFixedMap,
            },
          ],
          'imported_fixed_profile': fixedMap,
        };
      }

      // Missing fields -> count defaults to 1, interval defaults to settings.generationIntervalSec (6).
      final missingJson = docWithFixed();
      final missingFromJson = PayloadConfig.fromJson(missingJson);
      final missingLoadJson = PayloadConfig.fromJson(_legacyJson())
        ..loadJson(missingJson);
      final missingShareable = PayloadConfig.fromJson(_legacyJson())
        ..loadShareableJson(missingJson);
      for (final c in [missingFromJson, missingLoadJson, missingShareable]) {
        expect(c.fixedProfile.generationCount, 1);
        expect(c.fixedProfile.generationIntervalSec, 6);
        expect(c.fixedProfile.lockToAllCombinations, isFalse);
        expect(c.promptSchemes[0].fixedProfile.generationCount, 1);
        expect(c.promptSchemes[0].fixedProfile.generationIntervalSec, 6);
        expect(c.promptSchemes[0].fixedProfile.lockToAllCombinations, isFalse);
      }

      // Explicit 0 -> preserved identically in fromJson, loadJson, and loadShareableJson!
      final zeroJson = docWithFixed(count: 0, interval: 0);
      final zeroFromJson = PayloadConfig.fromJson(zeroJson);
      final zeroLoadJson = PayloadConfig.fromJson(_legacyJson())
        ..loadJson(zeroJson);
      final zeroShareable = PayloadConfig.fromJson(_legacyJson())
        ..loadShareableJson(zeroJson);
      for (final c in [zeroFromJson, zeroLoadJson, zeroShareable]) {
        expect(c.fixedProfile.generationCount, 0);
        expect(c.fixedProfile.generationIntervalSec, 0);
        expect(c.promptSchemes[0].fixedProfile.generationCount, 0);
        expect(c.promptSchemes[0].fixedProfile.generationIntervalSec, 0);
      }
    });

    test(
        'vNext deserialization honors use_imported_fixed and scheme mode while v1.06 migrates cleanly',
        () {
      // Conflicting legacy prompt_mode must not override authoritative vNext flags.
      final vNextDoc = jsonDecode(jsonEncode(_fiveTargetConfig().toJson()))
          as Map<String, dynamic>;
      vNextDoc['use_imported_fixed'] = false;
      (vNextDoc['prompt_schemes'] as List)[0]['mode'] = 'random';
      vNextDoc['prompt_mode'] = 'fixed';
      final loadedVNext = PayloadConfig.fromJson(vNextDoc);
      expect(loadedVNext.generationTarget, GenerationTarget.schemeRandom);

      // v1.06 document without imported_fixed_profile / use_imported_fixed migrates top-level fixed_profile.
      final v106Doc = {
        'prompt_config': _prompt('V106_R1').toJson(),
        'negative_prompt_config': _prompt('V106_R1_NEG').toJson(),
        'character_config': <dynamic>[],
        'saved_config': <dynamic>[],
        'param_config': ParamConfig(steps: 19).toJson(),
        'settings': {'generation_interval': 4},
        'prompt_mode': 'fixed',
        'use_override_prompt': true,
        'current_prompt_scheme': 0,
        'prompt_schemes': [
          {'name': '出图用'},
          {
            'name': '测试用',
            'prompt_config': _prompt('V106_R2').toJson(),
            'negative_prompt_config': _prompt('V106_R2_NEG').toJson(),
            'character_config': <dynamic>[],
            'param_config': ParamConfig(steps: 23).toJson(),
            'generation_count': 2,
            'generation_interval': 5,
            'lock_to_all_combinations': false,
          },
        ],
        'fixed_profile': {
          'prompt_config':
              PayloadConfig.fixedPromptConfig('V106_FIXED').toJson(),
          'negative_prompt_config':
              PayloadConfig.fixedPromptConfig('V106_FNEG', negative: true)
                  .toJson(),
          'character_config': <dynamic>[],
          'saved_config': <dynamic>[],
          'param_config': ParamConfig(steps: 44).toJson(),
          'generation_count': 3,
          'generation_interval': 8,
          'lock_to_all_combinations': false,
        },
      };
      final migrated = PayloadConfig.fromJson(v106Doc);
      expect(migrated.generationTarget, GenerationTarget.importedFixed);
      expect(_text(migrated.fixedProfile.rootPromptConfig), 'V106_FIXED');
      expect(migrated.fixedProfile.paramConfig.steps, 44);
      expect(migrated.promptSchemes.map((s) => s.name), ['出图用', '测试用']);
      expect(migrated.promptSchemes.every((s) => s.mode == PromptMode.random),
          isTrue);
      expect(
          _text(migrated.promptSchemes[1].profile.rootPromptConfig), 'V106_R2');
    });

    test(
        'frozen v1.06 compatibility parser reads accurate active prompt across all 3 exported states without matching v1.06 template expansion leak',
        () {
      // 1. Export while schemeRandom active (A_RANDOM)
      final c1 = _fiveTargetConfig();
      final d1 = jsonDecode(jsonEncode(c1.toJson())) as Map<String, dynamic>;
      final doc1 = _FrozenV106Document.parse(d1);
      final v1 = doc1.generate();
      expect(v1.mode, PromptMode.random);
      expect(v1.activePrompt, 'A_RANDOM');
      expect(v1.steps, 11);
      expect(v1.count, 3);
      expect(v1.interval, 1);
      expect(v1.charCount, 1);
      expect(doc1.generateSchemeRandom(0), 'A_RANDOM');
      expect(doc1.generateSchemeRandom(1), 'B_RANDOM');

      // 2. Export while schemeFixed active (B_FIXED) — v1.06 must see B_FIXED, not IMPORTED!
      final c2 = _fiveTargetConfig()..selectPromptScheme(1); // B_FIXED
      final d2 = jsonDecode(jsonEncode(c2.toJson())) as Map<String, dynamic>;
      final doc2 = _FrozenV106Document.parse(d2);
      final v2 = doc2.generate();
      expect(v2.mode, PromptMode.fixed);
      expect(v2.activePrompt, 'B_FIXED');
      expect(v2.activeNegative, 'B_FIXED_NEG');
      expect(v2.steps, 22);
      expect(v2.count, 6);
      expect(v2.interval, 7);
      expect(v2.charCount, 2);
      expect(doc2.generateSchemeRandom(0), 'A_RANDOM');
      expect(doc2.generateSchemeRandom(1), 'B_RANDOM');

      // 3. Export while importedFixed active (IMPORTED) even when legacy saved_config contains `__tmpl__`.
      final legacyTmpl = _prompt('SHOULD_NOT_EXPAND', comment: 'tmpl');
      final c3 = _fiveTargetConfig()..activateImportedFixedProfile();
      c3.fixedProfile
        ..rootPromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__')
        ..negativePromptConfig =
            PayloadConfig.fixedPromptConfig('__tmpl__', negative: true)
        ..characterConfigList = [
          CharacterConfig.fromEmpty()
            ..enabled = true
            ..positivePromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__')
            ..negativePromptConfig =
                PayloadConfig.fixedPromptConfig('__tmpl__', negative: true),
        ]
        ..savedPromptConfigList = [legacyTmpl];
      final d3 = jsonDecode(jsonEncode(c3.toJson())) as Map<String, dynamic>;
      // Compat top-level fixed_profile omits saved_config so v1.06 won't expand templates,
      // while authoritative imported_fixed_profile preserves the legacy saved_config intact.
      expect(
        (d3['fixed_profile'] as Map<String, dynamic>)['saved_config'],
        isNull,
      );
      expect(
        (d3['imported_fixed_profile'] as Map<String, dynamic>)['saved_config'],
        hasLength(1),
      );
      final v3 = _FrozenV106Document.parse(d3).generate();
      final vNextPayload = GeneratePayloadUseCase(payloadConfig: c3)().payload;
      expect(v3.mode, PromptMode.fixed);
      expect(v3.activePrompt, '__tmpl__');
      expect(v3.activeNegative, '__tmpl__');
      expect(v3.activeCharPrompts, ['__tmpl__']);
      expect(v3.activeCharUcs, ['__tmpl__']);
      expect(vNextPayload['input'], contains('__tmpl__'));
      expect(vNextPayload['parameters']['negative_prompt'], '__tmpl__');
      expect(vNextPayload['parameters']['characterPrompts'][0]['prompt'],
          '__tmpl__');
      expect(
          vNextPayload['parameters']['characterPrompts'][0]['uc'], '__tmpl__');
      expect(v3.steps, 31);
      expect(v3.count, 8);
      expect(v3.interval, 9);
      expect(v3.charCount, 1);

      // Stripping saved_config from fixed_profile is what prevents v1.06 from
      // expanding __tmpl__; restoring saved_config onto fixed_profile would leak it.
      final withLeakedSaved =
          jsonDecode(jsonEncode(d3)) as Map<String, dynamic>;
      (withLeakedSaved['fixed_profile']
              as Map<String, dynamic>)['saved_config'] =
          (withLeakedSaved['imported_fixed_profile']
              as Map<String, dynamic>)['saved_config'];
      expect(
        _FrozenV106Document.parse(withLeakedSaved).generate().activePrompt,
        'SHOULD_NOT_EXPAND',
      );

      // R3-m02: Parse the exported document ONCE into stateful _FrozenV106Profile /
      // _FrozenV106PromptNode instances and call generate() repeatedly so
      // per-instance single_sequential cursor state advances naturally.
      final seqExport =
          jsonDecode(jsonEncode(c1.toJson())) as Map<String, dynamic>;
      seqExport['prompt_config'] = PromptConfig(
        selectionMethod: 'single_sequential',
        shuffled: false,
        strs: ['# comment ignored', 'SEQ1', 'SEQ2'],
        prompts: [],
      ).toJson();
      final frozenSeq = _FrozenV106Document.parse(seqExport);
      expect(frozenSeq.generate().activePrompt, 'SEQ1');
      expect(frozenSeq.generate().activePrompt, 'SEQ2');
      expect(frozenSeq.generate().activePrompt, 'SEQ1');

      final missingNegFixed =
          jsonDecode(jsonEncode(d2)) as Map<String, dynamic>;
      (missingNegFixed['fixed_profile'] as Map<String, dynamic>)
        ..remove('negative_prompt_config')
        ..['param_config']['negative_prompt'] = 'SHOULD_NOT_FALLBACK';
      expect(
        _FrozenV106Document.parse(missingNegFixed).generate().activeNegative,
        '',
      );

      // 4. schemeFixed with legacy saved_config on scheme.fixedProfile also matches v1.06 fixed output.
      final c4 = _fiveTargetConfig()..setPromptSchemeMode(0, PromptMode.fixed);
      c4.promptSchemes[0].fixedProfile
        ..rootPromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__')
        ..negativePromptConfig =
            PayloadConfig.fixedPromptConfig('__tmpl__', negative: true)
        ..characterConfigList = [
          CharacterConfig.fromEmpty()
            ..enabled = true
            ..positivePromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__')
            ..negativePromptConfig =
                PayloadConfig.fixedPromptConfig('__tmpl__', negative: true),
        ]
        ..savedPromptConfigList = [legacyTmpl];
      final d4 = jsonDecode(jsonEncode(c4.toJson())) as Map<String, dynamic>;
      expect(
        (d4['fixed_profile'] as Map<String, dynamic>)['saved_config'],
        isNull,
      );
      final v4 = _FrozenV106Document.parse(d4).generate();
      final v4NextPayload = GeneratePayloadUseCase(payloadConfig: c4)().payload;
      expect(v4.activePrompt, '__tmpl__');
      expect(v4.activeNegative, '__tmpl__');
      expect(v4.activeCharPrompts, ['__tmpl__']);
      expect(v4.activeCharUcs, ['__tmpl__']);
      expect(v4NextPayload['input'], contains('__tmpl__'));
      expect(v4NextPayload['parameters']['negative_prompt'], '__tmpl__');
      expect(v4NextPayload['parameters']['characterPrompts'][0]['prompt'],
          '__tmpl__');
      expect(
          v4NextPayload['parameters']['characterPrompts'][0]['uc'], '__tmpl__');
    });

    test(
        'loadJson and loadShareableJson roll back transactionally with zero partial mutation on failure',
        () {
      final config = _fiveTargetConfig();
      config.settings
        ..updatePrimaryApiKey('pst-local-key')
        ..proxy = '127.0.0.1:7897'
        ..parallelApiEnabled = true;
      var navNotifications = 0;
      config.settings.navigation.addListener(() => navNotifications++);
      final snapshotBefore = jsonEncode(config.toJson());
      final revBefore = config.importedFixedRevision;

      final broken = jsonDecode(jsonEncode(_twoSchemes().toJson()))
          as Map<String, dynamic>;
      // Mutate settings.navigation earlier in parse order, then break i2i_request_size at the end.
      (broken['settings'] as Map<String, dynamic>)['navigation_destinations'] =
          [
        'generation_config',
        'image_generation',
        'image_to_image',
      ];
      broken['i2i_request_size'] = {'width': 'bad', 'height': 1024};

      expect(() => config.loadJson(broken), throwsA(anything));
      expect(jsonEncode(config.toJson()), snapshotBefore);
      expect(config.importedFixedRevision, revBefore);
      expect(navNotifications, 0);
      expect(config.settings.apiKey, 'pst-local-key');
      expect(config.settings.proxy, '127.0.0.1:7897');
      expect(config.settings.parallelApiEnabled, isTrue);

      expect(() => config.loadShareableJson(broken), throwsA(anything));
      expect(jsonEncode(config.toJson()), snapshotBefore);
      expect(config.importedFixedRevision, revBefore);
      expect(navNotifications, 0);
      expect(config.settings.apiKey, 'pst-local-key');
      expect(config.settings.proxy, '127.0.0.1:7897');
      expect(config.settings.parallelApiEnabled, isTrue);
    });

    test(
        'strict ConfigService.validateConfigJson rejects malformed vNext fields while tolerant fromJson recovers local data',
        () async {
      final service = ConfigService();
      Map<String, dynamic> valid() =>
          jsonDecode(jsonEncode(_fiveTargetConfig().toJson()))
              as Map<String, dynamic>;

      service.validateConfigJson(valid());
      service.validateConfigJson(
        jsonDecode(await rootBundle.loadString('assets/json/example.json'))
            as Map<String, dynamic>,
      );

      for (final (label, mutate)
          in <(String, void Function(Map<String, dynamic>))>[
        ('use_imported_fixed string', (j) => j['use_imported_fixed'] = 'true'),
        ('use_imported_fixed null', (j) => j['use_imported_fixed'] = null),
        (
          'imported_fixed_profile list',
          (j) => j['imported_fixed_profile'] = []
        ),
        (
          'imported_fixed_profile null',
          (j) => j['imported_fixed_profile'] = null
        ),
        ('fixed_profile null', (j) => j['fixed_profile'] = null),
        ('prompt_mode invalid', (j) => j['prompt_mode'] = 'hybrid'),
        (
          'scheme mode invalid',
          (j) => (j['prompt_schemes'] as List)[0]['mode'] = 'hybrid',
        ),
        (
          'scheme mode null',
          (j) => (j['prompt_schemes'] as List)[0]['mode'] = null,
        ),
        (
          'scheme fixed_profile non-map',
          (j) => (j['prompt_schemes'] as List)[0]['fixed_profile'] = [],
        ),
        (
          'scheme fixed_profile null',
          (j) => (j['prompt_schemes'] as List)[0]['fixed_profile'] = null,
        ),
        (
          'current scheme conflicting prompt_config',
          (j) => (j['prompt_schemes'] as List)[0]['prompt_config'] =
              _prompt('conflict').toJson(),
        ),
        (
          'current scheme conflicting param_config',
          (j) => (j['prompt_schemes'] as List)[0]['param_config'] =
              ParamConfig().toJson(),
        ),
        (
          'empty trimmed scheme name',
          (j) => (j['prompt_schemes'] as List)[1]['name'] = '   ',
        ),
        (
          'duplicate trimmed scheme name',
          (j) => (j['prompt_schemes'] as List)[1]['name'] = ' A ',
        ),
        (
          'invalid element in top-level character_config',
          (j) => j['character_config'] = [42],
        ),
        (
          'invalid element in top-level saved_config',
          (j) => j['saved_config'] = ['bad'],
        ),
        (
          'invalid element in imported_fixed_profile character_config',
          (j) => j['imported_fixed_profile']['character_config'] = [42],
        ),
        (
          'invalid element in imported_fixed_profile saved_config',
          (j) => j['imported_fixed_profile']['saved_config'] = ['bad'],
        ),
        (
          'invalid element in scheme fixed_profile character_config',
          (j) => (j['prompt_schemes'] as List)[0]['fixed_profile']
              ['character_config'] = [42],
        ),
        (
          'negative top-level generation_count',
          (j) => j['generation_count'] = -1,
        ),
        (
          'non-int top-level generation_interval',
          (j) => j['generation_interval'] = 1.5,
        ),
        (
          'negative settings generation_count',
          (j) => j['settings']['generation_count'] = -2,
        ),
        (
          'non-int imported_fixed_profile generation_count',
          (j) => j['imported_fixed_profile']['generation_count'] = '3',
        ),
        (
          'negative scheme fixed_profile generation_interval',
          (j) => (j['prompt_schemes'] as List)[0]['fixed_profile']
              ['generation_interval'] = -1,
        ),
        (
          'non-bool lock_to_all_combinations',
          (j) =>
              (j['prompt_schemes'] as List)[1]['lock_to_all_combinations'] = 1,
        ),
        for (final invalidNSamples in <dynamic>[
          0,
          9,
          -1,
          1.5,
          2.0,
          '2',
          null
        ]) ...[
          (
            'top-level param_config n_samples=$invalidNSamples',
            (Map<String, dynamic> j) =>
                j['param_config']['n_samples'] = invalidNSamples,
          ),
          (
            'imported_fixed_profile param_config n_samples=$invalidNSamples',
            (Map<String, dynamic> j) => j['imported_fixed_profile']
                ['param_config']['n_samples'] = invalidNSamples,
          ),
          (
            'fixed_profile param_config n_samples=$invalidNSamples',
            (Map<String, dynamic> j) => j['fixed_profile']['param_config']
                ['n_samples'] = invalidNSamples,
          ),
          (
            'inactive scheme param_config n_samples=$invalidNSamples',
            (Map<String, dynamic> j) => (j['prompt_schemes'] as List)[1]
                ['param_config']['n_samples'] = invalidNSamples,
          ),
          (
            'scheme fixed_profile param_config n_samples=$invalidNSamples',
            (Map<String, dynamic> j) => (j['prompt_schemes'] as List)[0]
                    ['fixed_profile']['param_config']['n_samples'] =
                invalidNSamples,
          ),
        ],
      ]) {
        final json = valid();
        mutate(json);
        expect(
          () => service.validateConfigJson(json),
          throwsA(isA<ConfigValidationException>()),
          reason: label,
        );
      }

      // Tolerant local PayloadConfig.fromJson recovery still works for damaged Hive data.
      final damaged = valid();
      damaged['current_prompt_scheme'] = 99;
      (damaged['prompt_schemes'] as List)[0]['name'] = '  ';
      damaged['imported_fixed_profile']['character_config'] = [42];
      final recovered = PayloadConfig.fromJson(damaged);
      expect(recovered.currentPromptSchemeIndex, 1);
      expect(recovered.promptSchemes[0].name, '方案 1');
      expect(recovered.fixedProfile.characterConfigList, isEmpty);
    });

    test(
        'AC-01: three profile targets preserve distinct nSamples and align v1.06 compat projection',
        () {
      final config = _fiveTargetConfig();
      config.promptSchemes[0].profile.paramConfig.nSamples = 2;
      config.promptSchemes[0].fixedProfile.paramConfig.nSamples = 5;
      config.fixedProfile.paramConfig.nSamples = 7;

      // 1. schemeRandom
      config.selectPromptScheme(0);
      config.setPromptSchemeMode(0, PromptMode.random);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(config.paramConfig.nSamples, 2);
      final randomJson = config.toJson();
      expect(randomJson['param_config']['n_samples'], 2);
      expect(randomJson['fixed_profile']['param_config']['n_samples'], 7);

      // 2. schemeFixed
      config.setPromptSchemeMode(0, PromptMode.fixed);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.paramConfig.nSamples, 5);
      final schemeFixedJson = config.toJson();
      expect(
        schemeFixedJson['fixed_profile']['param_config']['n_samples'],
        5,
      );

      // 3. importedFixed
      config.activateImportedFixedProfile();
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.paramConfig.nSamples, 7);
      final importedJson = config.toJson();
      expect(importedJson['fixed_profile']['param_config']['n_samples'], 7);
      expect(
        importedJson['imported_fixed_profile']['param_config']['n_samples'],
        7,
      );

      final reloaded = PayloadConfig.fromJson(importedJson);
      expect(reloaded.generationTarget, GenerationTarget.importedFixed);
      expect(reloaded.paramConfig.nSamples, 7);
      reloaded.selectPromptScheme(0);
      expect(reloaded.paramConfig.nSamples, 5);
      reloaded.setPromptSchemeMode(0, PromptMode.random);
      expect(reloaded.paramConfig.nSamples, 2);
    });
  });

  group('scheme cards', () {
    late Map<String, dynamic> translations;
    late Map<String, dynamic> zhTranslations;
    late PayloadConfig config;

    setUpAll(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/shared_preferences'),
        (call) async => call.method == 'getAll' ? <String, Object>{} : true,
      );
      await EasyLocalization.ensureInitialized();
      translations =
          jsonDecode(await rootBundle.loadString('assets/l10n/en.json'))
              as Map<String, dynamic>;
      zhTranslations =
          jsonDecode(await rootBundle.loadString('assets/l10n/zh-CN.json'))
              as Map<String, dynamic>;
    });

    setUp(() async {
      await GetIt.instance.reset();
      GetIt.instance.registerSingleton(CommandStatus());
      GetIt.instance.registerSingleton(NavigationRequest());
      // Current scheme: '测试用' (index 1); '方案 1' is inactive.
      config = _twoSchemes();
      GetIt.instance.registerSingleton(config);
      GetIt.instance.registerSingleton<GenerationPageViewmodel>(
        _NoNetworkGenerationPageViewmodel(),
      );
    });

    tearDown(() async => GetIt.instance.reset());

    Future<void> pumpPage(
      WidgetTester tester, {
      Size size = const Size(1200, 900),
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
    }) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final dict = locale.languageCode == 'zh' ? zhTranslations : translations;
      await tester.pumpWidget(EasyLocalization(
        key: UniqueKey(),
        supportedLocales: [locale],
        path: 'test',
        assetLoader: _TestAssetLoader(dict),
        fallbackLocale: locale,
        startLocale: locale,
        saveLocale: false,
        child: Builder(
          builder: (context) => MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              colorSchemeSeed: Colors.blue,
              brightness: brightness,
            ),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
              ),
              child: child!,
            ),
            home: ConfigPageView(viewmodel: ConfigPageViewmodel()),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Finder card(int index) => find.byKey(Key('prompt-scheme-card-$index'));
    Finder inCard(int index, Finder matching) =>
        find.descendant(of: card(index), matching: matching);
    Finder keyIn(int index, String key) => inCard(index, find.byKey(Key(key)));
    Finder rootText(int index, String text) =>
        inCard(index, find.textContaining(text));
    Switch activeSwitch(WidgetTester tester, int index) =>
        tester.widget<Switch>(keyIn(index, 'prompt-scheme-active-switch'));
    IconButton button(WidgetTester tester, int index, String key) =>
        tester.widget<IconButton>(keyIn(index, key));
    Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> expand(WidgetTester tester, int index) =>
        tapAndSettle(tester, keyIn(index, 'prompt-scheme-expand'));

    testWidgets('every scheme is listed and only the active one starts open',
        (tester) async {
      await pumpPage(tester);

      expect(card(0), findsOneWidget);
      expect(card(1), findsOneWidget);
      expect(rootText(1, 'test positive'), findsWidgets);
      // A collapsed card builds none of its content.
      expect(find.textContaining('legacy positive'), findsNothing);
      expect(find.byType(TabBar), findsOneWidget);
    });

    testWidgets('several schemes can be open at the same time', (tester) async {
      await pumpPage(tester);

      await expand(tester, 0);

      expect(rootText(0, 'legacy positive'), findsWidgets);
      expect(rootText(1, 'test positive'), findsWidgets);
      expect(find.byType(TabBar), findsNWidgets(2));
      expect(config.currentPromptSchemeIndex, 1);
    });

    testWidgets('tapping empty header space toggles the card', (tester) async {
      await pumpPage(tester);
      final header = keyIn(0, 'prompt-scheme-header');

      await tester.tapAt(tester.getCenter(header));
      await tester.pumpAndSettle();
      expect(rootText(0, 'legacy positive'), findsWidgets);

      await tester.tapAt(tester.getCenter(header));
      await tester.pumpAndSettle();
      expect(find.textContaining('legacy positive'), findsNothing);
    });

    testWidgets('an inactive card edits its own scheme only', (tester) async {
      await pumpPage(tester);
      await expand(tester, 0);
      final parameters = find.text('Generation Parameters');

      await tapAndSettle(tester, inCard(0, parameters));
      expect(rootText(0, ': 17'), findsWidgets);

      final varietyPlus =
          inCard(0, find.widgetWithText(CheckboxListTile, 'Variety+'));
      await tester.ensureVisible(varietyPlus);
      await tester.pumpAndSettle();
      final before = config.promptSchemes[0].profile.paramConfig.varietyPlus;
      final activeBefore = config.paramConfig.varietyPlus;
      await tapAndSettle(tester, varietyPlus);

      expect(
        config.promptSchemes[0].profile.paramConfig.varietyPlus,
        !before,
      );
      expect(config.paramConfig.varietyPlus, activeBefore);
      expect(config.currentPromptSchemeIndex, 1);
    });

    testWidgets('a tab shows on the first frame after the tap', (tester) async {
      await pumpPage(tester);
      final parameters = inCard(1, find.text('Generation Parameters'));
      final prompts = inCard(1, find.text('Prompt Config'));
      final stepsControl = inCard(
        1,
        find.byKey(const Key('sampling-steps-control')),
      );
      final base = inCard(1, find.byKey(const Key('base-prompt-section')));

      await tester.tap(parameters);
      await tester.pump(const Duration(milliseconds: 16));
      expect(stepsControl, findsOneWidget);
      expect(base, findsNothing);
      await tester.pumpAndSettle();

      await tester.tap(prompts);
      await tester.pump(const Duration(milliseconds: 16));
      expect(base, findsOneWidget);
      expect(stepsControl, findsNothing);
      await tester.pumpAndSettle();
    });

    testWidgets('switching tabs keeps the same elements mounted',
        (tester) async {
      await pumpPage(tester);
      final button = inCard(1, find.byType(PromptConfigSettingsButton)).first;
      final element = tester.element(button);

      await tapAndSettle(tester, inCard(1, find.text('Generation Parameters')));
      await tapAndSettle(tester, inCard(1, find.text('Prompt Config')));

      expect(tester.element(button), same(element));
    });

    testWidgets('changing the model refreshes the kept prompt tab',
        (tester) async {
      await pumpPage(tester);
      await tapAndSettle(
        tester,
        inCard(1, find.text('Generation Parameters')),
      );
      final view = tester.widget<ParametersConfigView>(
        inCard(1, find.byType(ParametersConfigView)),
      );

      view.viewmodel.setModel(v5FullMediumModel);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, inCard(1, find.text('Prompt Config')));

      expect(find.byType(MediumEffortNotice), findsWidgets);
    });

    testWidgets('each card manages its own characters', (tester) async {
      await pumpPage(tester);
      await expand(tester, 0);

      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-characters'));
      await tapAndSettle(
        tester,
        find.text(translations['add_character'] as String),
      );
      await tapAndSettle(tester, find.text('Confirm'));

      expect(config.promptSchemes[0].profile.characterConfigList, hasLength(2));
      expect(config.promptSchemes[1].profile.characterConfigList, isEmpty);
    });

    testWidgets('the switch activates one scheme and cannot turn it off',
        (tester) async {
      await pumpPage(tester);
      expect(activeSwitch(tester, 1).value, isTrue);
      expect(activeSwitch(tester, 0).value, isFalse);

      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-active-switch'));
      expect(config.currentPromptSchemeIndex, 0);
      expect(activeSwitch(tester, 0).value, isTrue);
      expect(activeSwitch(tester, 1).value, isFalse);

      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-active-switch'));
      expect(config.currentPromptSchemeIndex, 0);
      expect(activeSwitch(tester, 0).value, isTrue);
    });

    testWidgets('activating does not expand or collapse anything',
        (tester) async {
      await pumpPage(tester);

      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-active-switch'));

      expect(find.textContaining('legacy positive'), findsNothing);
      expect(rootText(1, 'test positive'), findsWidgets);
    });

    testWidgets('new scheme copies the active one, closed and inactive',
        (tester) async {
      await pumpPage(tester);

      await tapAndSettle(tester, find.byKey(const Key('prompt-scheme-add')));

      expect(config.promptSchemes.last.name, 'Scheme 3');
      expect(config.currentPromptSchemeIndex, 1);
      expect(
        _text(config.promptSchemes.last.profile.rootPromptConfig),
        'test positive',
      );
      expect(card(2), findsOneWidget);
      expect(find.byType(TabBar), findsOneWidget);
    });

    testWidgets('renaming happens in place and keeps the card open',
        (tester) async {
      await pumpPage(tester);
      final field = keyIn(1, 'prompt-scheme-name-field');

      await tester.enterText(field, ' 出图用 ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(config.promptSchemes[1].name, '出图用');
      expect(rootText(1, 'test positive'), findsWidgets);
    });

    testWidgets('a duplicate or empty name is refused and restored',
        (tester) async {
      await pumpPage(tester);
      final field = keyIn(1, 'prompt-scheme-name-field');

      for (final bad in ['方案 1', '   ']) {
        await tester.enterText(field, bad);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(config.promptSchemes[1].name, '测试用');
        expect(tester.widget<TextField>(field).controller!.text, '测试用');
      }
    });

    testWidgets('moving swaps cards and keeps the active scheme',
        (tester) async {
      await pumpPage(tester);
      expect(button(tester, 0, 'prompt-scheme-move-up').onPressed, isNull);
      expect(button(tester, 1, 'prompt-scheme-move-down').onPressed, isNull);

      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-move-up'));

      expect(config.promptSchemes.map((s) => s.name), ['测试用', '方案 1']);
      expect(config.currentPromptScheme.name, '测试用');
      expect(activeSwitch(tester, 0).value, isTrue);
      expect(rootText(0, 'test positive'), findsWidgets);
    });

    testWidgets('delete asks first and the last scheme cannot be deleted',
        (tester) async {
      await pumpPage(tester);

      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-delete'));
      expect(
        find.textContaining(
          translations['prompt_scheme_delete_active_note'] as String,
        ),
        findsOneWidget,
      );
      await tapAndSettle(tester, find.text('Cancel'));
      expect(config.promptSchemes, hasLength(2));

      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-delete'));
      await tapAndSettle(
        tester,
        find.byKey(const Key('prompt-scheme-delete-confirm')),
      );

      expect(config.promptSchemes.map((s) => s.name), ['方案 1']);
      expect(config.currentPromptSchemeIndex, 0);
      expect(button(tester, 0, 'prompt-scheme-delete').onPressed, isNull);
    });

    testWidgets(
        'open delete confirm dialog disables confirm and blocks deletion if generation starts',
        (tester) async {
      await pumpPage(tester);

      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-delete'));
      final confirmFinder =
          find.byKey(const Key('prompt-scheme-delete-confirm'));
      expect(tester.widget<FilledButton>(confirmFinder).onPressed, isNotNull);

      GetIt.I<CommandStatus>().isGenerationActive.value = true;
      await tester.pump();

      expect(tester.widget<FilledButton>(confirmFinder).onPressed, isNull);
      expect(
        find.text(translations['prompt_scheme_locked_generating'] as String),
        findsOneWidget,
      );

      await tester.tap(confirmFinder);
      await tester.pump();
      expect(config.promptSchemes, hasLength(2));
      expect(find.byType(AlertDialog), findsOneWidget);

      await tapAndSettle(tester, find.text('Cancel'));
      expect(config.promptSchemes, hasLength(2));
      GetIt.I<CommandStatus>().isGenerationActive.value = false;
    });

    testWidgets('generation locks scheme changes until it ends',
        (tester) async {
      await pumpPage(tester);
      final active = GetIt.I<CommandStatus>().isGenerationActive;
      final add = find.byKey(const Key('prompt-scheme-add'));
      OutlinedButton addButton() => tester.widget<OutlinedButton>(add);

      active.value = true;
      await tester.pump();
      expect(activeSwitch(tester, 0).onChanged, isNull);
      expect(addButton().onPressed, isNull);
      expect(button(tester, 0, 'prompt-scheme-delete').onPressed, isNull);
      expect(button(tester, 1, 'prompt-scheme-move-up').onPressed, isNull);
      expect(
        tester.widget<TextField>(keyIn(0, 'prompt-scheme-name-field')).readOnly,
        isTrue,
      );
      // Looking at another scheme is still allowed.
      expect(button(tester, 0, 'prompt-scheme-expand').onPressed, isNotNull);

      active.value = false;
      await tester.pump();
      expect(activeSwitch(tester, 0).onChanged, isNotNull);
      expect(addButton().onPressed, isNotNull);
    });

    testWidgets('stopping still counts as generating', (tester) async {
      await pumpPage(tester);

      GetIt.I<CommandStatus>().isStopping.value = true;
      await tester.pump();

      expect(activeSwitch(tester, 0).onChanged, isNull);
      GetIt.I<CommandStatus>().isStopping.value = false;
    });

    testWidgets(
        'scheme cards stay visible across schemeFixed and importedFixed modes',
        (tester) async {
      await pumpPage(tester);

      config.switchPromptMode();
      await tester.pumpAndSettle();

      expect(card(0), findsOneWidget);
      expect(card(1), findsOneWidget);
      expect(find.byKey(const Key('prompt-scheme-add')), findsOneWidget);
      expect(find.byType(PromptTabView), findsNothing);
      expect(inCard(1, find.byKey(const Key('fixed-positive-prompt'))),
          findsOneWidget);

      config.switchPromptMode();
      await tester.pumpAndSettle();
      expect(card(1), findsOneWidget);
      expect(rootText(1, 'test positive'), findsWidgets);
    });

    testWidgets(
        'header mode toggle switches in place on 16ms frame, keeps inactive edits isolated, and locks during generation',
        (tester) async {
      await pumpPage(tester);
      config.promptSchemes[0].fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('card0 fixed draft');
      config.promptSchemes[1].fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('card1 fixed draft');

      // Expand inactive card 0 in Random mode while card 1 stays active in Random mode.
      await expand(tester, 0);
      expect(rootText(0, 'legacy positive'), findsWidgets);

      // Switch inactive card 0 to Fixed mode -> renders on very first 16ms frame without activating card 0!
      await tester.tap(keyIn(0, 'prompt-scheme-mode-fixed'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        inCard(0, find.byKey(const Key('fixed-positive-prompt'))),
        findsOneWidget,
      );
      expect(rootText(0, 'card0 fixed draft'), findsWidgets);
      expect(config.promptSchemes[0].mode, PromptMode.fixed);
      expect(config.currentPromptSchemeIndex, 1);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      // Card 1 remains expanded in Random mode side-by-side!
      expect(rootText(1, 'test positive'), findsWidgets);
      await tester.pumpAndSettle();

      // Switch card 0 back to Random mode on 16ms frame -> preserved random editor!
      await tester.tap(keyIn(0, 'prompt-scheme-mode-random'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        inCard(0, find.byKey(const Key('base-prompt-section'))),
        findsOneWidget,
      );
      expect(rootText(0, 'legacy positive'), findsWidgets);
      await tester.pumpAndSettle();

      // Switch back to Fixed and verify fixed character management & model refresh!
      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-mode-fixed'));
      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-characters'));
      await tapAndSettle(
        tester,
        find.text(translations['add_character'] as String),
      );
      await tapAndSettle(tester, find.text('Confirm'));
      expect(config.promptSchemes[0].fixedProfile.characterConfigList,
          hasLength(1));
      expect(config.promptSchemes[0].profile.characterConfigList, hasLength(1));

      // Fixed model change refreshes fixed prompt tab (MediumEffortNotice).
      await tapAndSettle(
        tester,
        inCard(0, find.text('Generation Parameters')),
      );
      final fixedParams = tester.widget<ParametersConfigView>(
        inCard(0, find.byType(ParametersConfigView)),
      );
      fixedParams.viewmodel.setModel(v5FullMediumModel);
      await tester.pumpAndSettle();
      await tester.tap(inCard(0, find.text('Prompt Config')));
      await tester.pump(const Duration(milliseconds: 16));
      expect(inCard(0, find.byType(MediumEffortNotice)), findsWidgets);
      await tester.pumpAndSettle();

      // Generation lock blocks header mode toggle!
      GetIt.I<CommandStatus>().isGenerationActive.value = true;
      await tester.pump();
      await tester.tap(keyIn(0, 'prompt-scheme-mode-random'));
      await tester.pump();
      expect(config.promptSchemes[0].mode, PromptMode.fixed);
      GetIt.I<CommandStatus>().isGenerationActive.value = false;
    });

    testWidgets(
        'hidden (mode, tab) slots cannot receive keyboard focus or Ctrl+Arrow / Cmd+F shortcuts',
        (tester) async {
      await pumpPage(tester);
      config.promptSchemes[1].fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('alpha, beta');
      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-mode-fixed'));

      final fixedField = find.descendant(
        of: card(1),
        matching: find.byKey(
          const Key('fixed-positive-prompt'),
          skipOffstage: false,
        ),
        skipOffstage: false,
      );
      final visibleFixedField =
          inCard(1, find.byKey(const Key('fixed-positive-prompt')));
      final editableFinder = find.descendant(
        of: fixedField,
        matching: find.byType(EditableText, skipOffstage: false),
        skipOffstage: false,
      );
      final visibleEditableFinder = find.descendant(
        of: visibleFixedField,
        matching: find.byType(EditableText),
      );
      final searchBarFinder = find.descendant(
        of: card(1),
        matching: find.byType(PromptSearchReplaceBar, skipOffstage: false),
        skipOffstage: false,
      );
      await tester.tap(visibleEditableFinder);
      await tester.pump();
      final controller =
          tester.widget<EditableText>(visibleEditableFinder).controller;
      controller.selection = const TextSelection.collapsed(offset: 1);
      expect(
        tester.widget<EditableText>(visibleEditableFinder).focusNode.hasFocus,
        isTrue,
      );

      // First prove the exact same Control+ArrowUp & Cmd+F shortcuts work when visible!
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(
        config.promptSchemes[1].fixedProfile.rootPromptConfig.strs.single,
        isNot('alpha, beta'),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(
        searchBarFinder
            .evaluate()
            .where((e) => (e.widget as PromptSearchReplaceBar).visible),
        isNotEmpty,
      );

      // Reset prompt text and close search bar before hiding the slot.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(
        searchBarFinder
            .evaluate()
            .where((e) => (e.widget as PromptSearchReplaceBar).visible),
        isEmpty,
      );
      await tester.enterText(visibleFixedField, 'alpha, beta');
      await tester.pump();
      await tester.tap(visibleEditableFinder);
      await tester.pump();
      controller.selection = const TextSelection.collapsed(offset: 1);
      expect(
        tester.widget<EditableText>(visibleEditableFinder).focusNode.hasFocus,
        isTrue,
      );

      // Switch to Random mode (16ms frame): hidden fixed slot loses focus on that frame!
      await tester.tap(keyIn(1, 'prompt-scheme-mode-random'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        tester.widget<EditableText>(editableFinder).focusNode.hasFocus,
        isFalse,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();

      expect(
        config.promptSchemes[1].fixedProfile.rootPromptConfig.strs,
        ['alpha, beta'],
      );
      expect(
        searchBarFinder
            .evaluate()
            .where((e) => (e.widget as PromptSearchReplaceBar).visible),
        isEmpty,
      );

      // Switch back to Fixed and verify search bar did NOT open offstage!
      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-mode-fixed'));
      expect(
        searchBarFinder
            .evaluate()
            .where((e) => (e.widget as PromptSearchReplaceBar).visible),
        isEmpty,
      );

      // Focus fixed editor again, switch to Parameters tab (16ms), and verify hidden tab also drops focus & ignores shortcuts.
      await tester.tap(visibleEditableFinder);
      await tester.pump();
      controller.selection = const TextSelection.collapsed(offset: 1);
      expect(
        tester.widget<EditableText>(visibleEditableFinder).focusNode.hasFocus,
        isTrue,
      );

      await tester.tap(inCard(1, find.text('Generation Parameters')));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<EditableText>(editableFinder).focusNode.hasFocus,
          isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();

      expect(
        config.promptSchemes[1].fixedProfile.rootPromptConfig.strs,
        ['alpha, beta'],
      );
      expect(
        searchBarFinder
            .evaluate()
            .where((e) => (e.widget as PromptSearchReplaceBar).visible),
        isEmpty,
      );
      await tapAndSettle(tester, inCard(1, find.text('Prompt Config')));
      expect(
        searchBarFinder
            .evaluate()
            .where((e) => (e.widget as PromptSearchReplaceBar).visible),
        isEmpty,
      );
    });

    testWidgets(
        'page renders only the Saved Configs FAB and always opens shared templates',
        (tester) async {
      await pumpPage(tester);
      config.setPromptSchemeMode(1, PromptMode.fixed);
      await tester.pumpAndSettle();

      // Mode switch and image metadata import FABs are removed cleanly.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is FloatingActionButton &&
              (w.heroTag == 'config-fab-mode' ||
                  w.heroTag == 'config-fab-import'),
        ),
        findsNothing,
      );
      expect(find.byType(FloatingActionButton), findsOneWidget);

      // Saved Configs FAB opens sharedSavedPromptConfigList even while in fixed mode!
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is FloatingActionButton && w.heroTag == 'config-fab-saved',
        ),
      );
      await tester.pumpAndSettle();
      final savedView = tester.widget<SavedConfigListView>(
        find.byType(SavedConfigListView),
      );
      expect(
        savedView.viewmodel.configList,
        same(config.sharedSavedPromptConfigList),
      );
      expect(find.text('shared'), findsOneWidget);
    });

    testWidgets('open cards survive a configuration reload', (tester) async {
      await pumpPage(tester);
      await expand(tester, 0);

      config.loadJson(jsonDecode(jsonEncode(config.toJson())));
      config.notifyExternalChange();
      await tester.pumpAndSettle();

      expect(rootText(0, 'legacy positive'), findsWidgets);
      expect(rootText(1, 'test positive'), findsWidgets);
    });

    testWidgets('phone width folds the actions into a menu', (tester) async {
      config.renamePromptScheme(1, '很长的方案名称' * 30);
      await pumpPage(tester, size: const Size(360, 700));

      expect(tester.takeException(), isNull);
      expect(keyIn(1, 'prompt-scheme-delete'), findsNothing);
      expect(keyIn(1, 'prompt-scheme-more'), findsOneWidget);
      expect(keyIn(0, 'prompt-scheme-active-badge'), findsNothing);
      expect(keyIn(1, 'prompt-scheme-active-badge'), findsOneWidget);

      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-more'));
      await tapAndSettle(
          tester, find.byKey(const Key('prompt-scheme-move-up')));

      expect(config.currentPromptSchemeIndex, 0);
    });

    testWidgets(
        'the active badge appears only on the active card at full width',
        (tester) async {
      await pumpPage(tester);

      expect(keyIn(1, 'prompt-scheme-active-badge'), findsOneWidget);
      expect(keyIn(0, 'prompt-scheme-active-badge'), findsNothing);
    });

    testWidgets(
        'imported fixed card supports mutually-exclusive switch, save as scheme with toast, lazy 16ms tabs, model refresh, and character management',
        (tester) async {
      config.fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('IMPORTED_INIT');
      config.fixedProfile.negativePromptConfig =
          PayloadConfig.fixedPromptConfig('IMPORTED_NEG', negative: true);
      config.fixedProfile.paramConfig.steps = 37;
      await pumpPage(tester);

      final importedCard = find.byKey(const Key('imported-fixed-scheme-card'));
      expect(importedCard, findsOneWidget);
      expect(find.byKey(const Key('imported-fixed-header')), findsOneWidget);
      expect(find.byKey(const Key('imported-fixed-save-as-scheme')),
          findsOneWidget);
      expect(find.byKey(const Key('imported-fixed-active-switch')),
          findsOneWidget);
      expect(find.byKey(const Key('imported-fixed-expand')), findsOneWidget);

      // Initially collapsed when scheme 1 is active.
      expect(
        find.descendant(
          of: importedCard,
          matching: find.byKey(const Key('fixed-positive-prompt')),
        ),
        findsNothing,
      );

      // Switch imported fixed active -> user schemes deactivate, imported badge shows.
      await tapAndSettle(
          tester, find.byKey(const Key('imported-fixed-active-switch')));
      expect(config.usingImportedFixedProfile, isTrue);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(activeSwitch(tester, 0).value, isFalse);
      expect(activeSwitch(tester, 1).value, isFalse);
      expect(
        tester
            .widget<Switch>(
                find.byKey(const Key('imported-fixed-active-switch')))
            .value,
        isTrue,
      );
      expect(
        find.descendant(
          of: importedCard,
          matching: find.byKey(const Key('prompt-scheme-active-badge')),
        ),
        findsOneWidget,
      );

      // Turning off active imported switch directly is a no-op (must pick a scheme to leave).
      await tapAndSettle(
          tester, find.byKey(const Key('imported-fixed-active-switch')));
      expect(config.usingImportedFixedProfile, isTrue);

      // Expanding reveals muted hint, tabs, and imported text!
      await tapAndSettle(
          tester, find.byKey(const Key('imported-fixed-expand')));
      expect(
        find.descendant(
          of: importedCard,
          matching: find.text(
            translations['prompt_scheme_imported_fixed_hint'] as String,
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: importedCard,
          matching: find.text('IMPORTED_INIT'),
        ),
        findsWidgets,
      );

      // First-frame 16ms tab switch inside imported fixed card & model refresh!
      await tester.tap(
        find.descendant(
          of: importedCard,
          matching: find.text('Generation Parameters'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        find.descendant(
          of: importedCard,
          matching: find.byKey(const Key('sampling-steps-control')),
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle();
      final importedParams = tester.widget<ParametersConfigView>(
        find.descendant(
          of: importedCard,
          matching: find.byType(ParametersConfigView),
        ),
      );
      importedParams.viewmodel.setModel(v5FullMediumModel);
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: importedCard,
          matching: find.text('Prompt Config'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        find.descendant(
          of: importedCard,
          matching: find.byType(MediumEffortNotice),
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle();

      // Save as scheme copies imported fixed into collapsed inactive scheme + shows toast naming it!
      await tapAndSettle(
          tester, find.byKey(const Key('imported-fixed-save-as-scheme')));
      expect(config.promptSchemes.last.name, 'Scheme 3');
      expect(config.promptSchemes.last.mode, PromptMode.fixed);
      expect(
        config.promptSchemes.last.fixedProfile.rootPromptConfig.strs,
        ['IMPORTED_INIT'],
      );
      expect(config.usingImportedFixedProfile, isTrue);
      expect(find.text('Saved as new scheme “Scheme 3”'), findsOneWidget);
      // Newly created scheme starts collapsed.
      expect(
        inCard(2, find.byKey(const Key('fixed-positive-prompt'))),
        findsNothing,
      );

      // Activating user scheme 1 leaves imported fixed cleanly (even if index == remembered 1).
      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-active-switch'));
      expect(config.usingImportedFixedProfile, isFalse);
      expect(config.currentPromptSchemeIndex, 1);
      expect(activeSwitch(tester, 1).value, isTrue);
    });

    testWidgets(
        'imported fixed body resets stale controllers on repeat same-text import while preserving caret/selection on normal rebuilds',
        (tester) async {
      config.activateImportedFixedProfile();
      config.importMetadataToFixedProfile(
        const {'steps': 28, 'uc': 'NEG_A'},
        prompt: 'PROMPT_A',
        model: 'nai-diffusion-5-full',
      );
      await pumpPage(tester, size: const Size(1200, 1800));

      final importedCard = find.byKey(const Key('imported-fixed-scheme-card'));
      final posField = find.descendant(
        of: importedCard,
        matching: find.byKey(const Key('fixed-positive-prompt')),
      );
      final editableFinder =
          find.descendant(of: posField, matching: find.byType(EditableText));
      await tester.enterText(posField, 'USER_LOCAL_EDIT');
      await tester.pump();
      final controller = tester.widget<EditableText>(editableFinder).controller;
      controller.value = controller.value.copyWith(
        selection: const TextSelection(baseOffset: 0, extentOffset: 4),
      );
      final beforeNormalRebuild = controller.value;

      // Normal unrelated rebuild (expand card 0) must NOT reset caret or text!
      await expand(tester, 0);
      expect(
        tester.widget<EditableText>(editableFinder).controller.value,
        beforeNormalRebuild,
      );
      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-mode-fixed'));
      expect(
        tester.widget<EditableText>(editableFinder).controller.value,
        beforeNormalRebuild,
      );

      // Re-importing the exact same PROMPT_A overwrites local edit immediately!
      config.importMetadataToFixedProfile(
        const {'steps': 28, 'uc': 'NEG_A'},
        prompt: 'PROMPT_A',
        model: 'nai-diffusion-5-full',
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditableText>(editableFinder).controller.text,
        'PROMPT_A',
      );

      // Single-field prompt paste also increments revision and replaces stale text.
      await tester.enterText(posField, 'STALE_EDIT_2');
      await tester.pump();
      config.setImportedFixedPrompt('PROMPT_B');
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditableText>(editableFinder).controller.text,
        'PROMPT_B',
      );
    });

    testWidgets(
        'T02/T06 flow: A_FIXED -> import A -> edit -> re-import A -> import B -> generate B -> switch A -> generate intact A_FIXED',
        (tester) async {
      config.selectPromptScheme(0);
      config.setPromptSchemeMode(0, PromptMode.fixed);
      config.promptSchemes[0].fixedProfile
        ..rootPromptConfig = PayloadConfig.fixedPromptConfig('A_FIXED_INTACT')
        ..negativePromptConfig =
            PayloadConfig.fixedPromptConfig('A_FIXED_NEG', negative: true)
        ..paramConfig.model = 'nai-diffusion-5-full'
        ..paramConfig.steps = 17;
      await pumpPage(tester, size: const Size(1200, 1800));
      expect(config.generationTarget, GenerationTarget.schemeFixed);

      // 1. Metadata import A enters IMPORTED without altering A_FIXED.
      config.importMetadataToFixedProfile(
        const {'steps': 25, 'uc': 'NEG_A'},
        prompt: 'IMPORT_A',
        model: 'nai-diffusion-5-full',
      );
      await tester.pumpAndSettle();
      expect(config.generationTarget, GenerationTarget.importedFixed);

      final importedCard = find.byKey(const Key('imported-fixed-scheme-card'));
      final posField = find.descendant(
        of: importedCard,
        matching: find.byKey(const Key('fixed-positive-prompt')),
      );
      final editableFinder =
          find.descendant(of: posField, matching: find.byType(EditableText));
      expect(tester.widget<EditableText>(editableFinder).controller.text,
          'IMPORT_A');

      // 2. Edit text locally, then re-import identical A -> overwrites local edit.
      await tester.enterText(posField, 'EDITED_IMPORT_A');
      await tester.pump();
      config.importMetadataToFixedProfile(
        const {'steps': 25, 'uc': 'NEG_A'},
        prompt: 'IMPORT_A',
        model: 'nai-diffusion-5-full',
      );
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(editableFinder).controller.text,
          'IMPORT_A');

      // 3. Import B -> editor updates & generated payload carries B.
      config.importMetadataToFixedProfile(
        const {'steps': 33, 'uc': 'NEG_B'},
        prompt: 'IMPORT_B',
        model: 'nai-diffusion-4-5-full',
      );
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(editableFinder).controller.text,
          'IMPORT_B');

      // T06: Real UndoTextIntent on the focused editor must NEVER revert to
      // EDITED_IMPORT_A or IMPORT_A across the import boundary.
      await tester.tap(posField);
      await tester.pump();
      final focusContext = FocusManager.instance.primaryFocus?.context;
      expect(focusContext, isNotNull);
      Actions.invoke(
        focusContext!,
        const UndoTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(editableFinder).controller.text,
          'IMPORT_B');

      final payloadB = GeneratePayloadUseCase(payloadConfig: config)().payload;
      expect(payloadB['input'], 'IMPORT_B');
      expect(payloadB['model'], 'nai-diffusion-4-5-full');
      expect(payloadB['parameters']['steps'], 33);
      expect(payloadB['parameters']['negative_prompt'], 'NEG_B');

      // 4. Tap A's active switch -> returns to intact A_FIXED & generates A_FIXED payload!
      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-active-switch'));
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptSchemeIndex, 0);
      final payloadA = GeneratePayloadUseCase(payloadConfig: config)().payload;
      expect(payloadA['input'], 'A_FIXED_INTACT');
      expect(payloadA['model'], 'nai-diffusion-5-full');
      expect(payloadA['parameters']['steps'], 17);
      expect(payloadA['parameters']['negative_prompt'], 'A_FIXED_NEG');
    });

    testWidgets(
        'T02 E2E UI flow: A_FIXED -> confirm ImageImportDialog -> IMPORTED active -> tap scheme switch -> intact A_FIXED payload',
        (tester) async {
      config.selectPromptScheme(0);
      config.setPromptSchemeMode(0, PromptMode.fixed);
      config.promptSchemes[0].fixedProfile
        ..rootPromptConfig = PayloadConfig.fixedPromptConfig('A_FIXED_UI')
        ..negativePromptConfig =
            PayloadConfig.fixedPromptConfig('A_FIXED_UI_NEG', negative: true)
        ..paramConfig.model = 'nai-diffusion-5-full'
        ..paramConfig.steps = 19;
      await pumpPage(tester, size: const Size(1200, 1800));
      expect(config.generationTarget, GenerationTarget.schemeFixed);

      final nav = GetIt.I<NavigationRequest>();
      final dropVm = MetadataDropAreaViewmodel(
        payloadConfig: config,
        imageHandoff: ImageHandoffCoordinator(
          payloadConfig: config,
          navigation: nav,
        ),
        navigation: nav,
      );
      addTearDown(dropVm.dispose);
      final sourceImage = img.Image(width: 8, height: 8, numChannels: 4);
      img.fill(sourceImage, color: img.ColorRgba8(40, 80, 120, 255));
      sourceImage.addTextData({
        'Software': 'NovelAI',
        'Source': 'NovelAI Diffusion V4.5 4BDE2A90',
        'Description': 'DIALOG_IMPORTED',
        'Comment': jsonEncode({
          'prompt': 'DIALOG_IMPORTED',
          'steps': 36,
          'uc': 'DIALOG_UC',
          'sampler': 'k_euler_ancestral',
          'width': 832,
          'height': 1216,
        }),
      });
      final pngBytes = Uint8List.fromList(img.encodePng(sourceImage));
      final extracted = await tester.runAsync(
        () => ImageImportCandidate.fromImageBytes(
          bytes: pngBytes,
          fileName: 'ui_import.png',
          extractMetadata: ImageService().extractMetadataFromBytesInBackground,
        ),
      );
      expect(extracted, isNotNull);
      expect(extracted!.prompt, 'DIALOG_IMPORTED');
      expect(extracted.model, 'nai-diffusion-4-5-full');
      expect(extracted.metadata?['steps'], 36);
      expect(extracted.metadata?['uc'], 'DIALOG_UC');
      final hostContext = tester.element(find.byType(ConfigPageView));
      unawaited(
        showImageImportDialog(
          hostContext,
          candidate: extracted,
          viewmodel: dropVm,
        ),
      );
      await tester.pumpAndSettle();

      final confirmBtn = find.byKey(const Key('metadata-import-confirm'));
      await tester.ensureVisible(confirmBtn);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, confirmBtn);
      expect(confirmBtn, findsNothing);
      expect(config.generationTarget, GenerationTarget.importedFixed);

      final importedPayload =
          GeneratePayloadUseCase(payloadConfig: config)().payload;
      expect(importedPayload['input'], 'DIALOG_IMPORTED');
      expect(importedPayload['model'], 'nai-diffusion-4-5-full');
      expect(importedPayload['parameters']['steps'], 36);
      expect(importedPayload['parameters']['negative_prompt'], 'DIALOG_UC');

      // Tap Scheme A's switch widget in the list -> restores intact A_FIXED.
      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-active-switch'));
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptSchemeIndex, 0);
      final restoredPayload =
          GeneratePayloadUseCase(payloadConfig: config)().payload;
      expect(restoredPayload['input'], contains('A_FIXED_UI'));
      expect(restoredPayload['model'], 'nai-diffusion-5-full');
      expect(restoredPayload['parameters']['steps'], 19);
      expect(
          restoredPayload['parameters']['negative_prompt'], 'A_FIXED_UI_NEG');
    });

    testWidgets(
        'T08 long list: live metadata import auto-expands and scrolls imported fixed card into view once without stealing scroll later',
        (tester) async {
      for (var i = 3; i <= 25; i++) {
        config.createPromptSchemeFromCurrent('Long $i', activate: false);
      }
      config.selectPromptScheme(0);
      await pumpPage(tester, size: const Size(1100, 650));

      // Top of long list: imported card is far offscreen at bottom.
      expect(find.byKey(const Key('imported-fixed-scheme-card')), findsNothing);
      final scrollable = find.byType(Scrollable).first;
      final scrollState = tester.state<ScrollableState>(scrollable);
      expect(scrollState.position.pixels, 0);

      // Import metadata -> auto-expands & scrolls imported fixed card into view!
      config.importMetadataToFixedProfile(
        const {'steps': 30},
        prompt: 'LONG_LIST_IMPORTED',
        model: 'nai-diffusion-5-full',
      );
      await tester.pumpAndSettle();

      final importedCard = find.byKey(const Key('imported-fixed-scheme-card'));
      expect(importedCard, findsOneWidget);
      expect(
        find.descendant(
          of: importedCard,
          matching: find.text('LONG_LIST_IMPORTED'),
        ),
        findsWidgets,
      );
      final cardRect = tester.getRect(importedCard);
      expect(cardRect.top, lessThan(650));
      expect(cardRect.bottom, greaterThan(0));
      expect(
        tester.getRect(find.byKey(const Key('imported-fixed-header'))).top,
        greaterThanOrEqualTo(0),
      );
      expect(scrollState.position.pixels, greaterThan(0));

      // Scroll back to top and perform normal rebuilds -> must NOT steal scroll!
      scrollState.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(scrollState.position.pixels, 0);
      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-mode-fixed'));
      expect(scrollState.position.pixels, 0);

      // Re-importing even while already on importedFixed and manually collapsed re-expands and scrolls back!
      await tester.scrollUntilVisible(
        find.byKey(const Key('imported-fixed-expand')),
        400,
        scrollable: scrollable,
      );
      await tester
          .ensureVisible(find.byKey(const Key('imported-fixed-expand')));
      await tester.pumpAndSettle();
      await tapAndSettle(
          tester, find.byKey(const Key('imported-fixed-expand')));
      expect(
        find.descendant(
          of: importedCard,
          matching: find.byKey(const Key('fixed-positive-prompt')),
        ),
        findsNothing,
      );
      scrollState.position.jumpTo(0);
      await tester.pumpAndSettle();

      config.importMetadataToFixedProfile(
        const {'steps': 30},
        prompt: 'LONG_LIST_IMPORTED',
        model: 'nai-diffusion-5-full',
      );
      await tester.pumpAndSettle();
      expect(importedCard, findsOneWidget);
      expect(
        find.descendant(
          of: importedCard,
          matching: find.text('LONG_LIST_IMPORTED'),
        ),
        findsWidgets,
      );
      expect(scrollState.position.pixels, greaterThan(0));
    });

    testWidgets(
        'm-02: tall expanded list scrolls completely to imported card, cancels on user scroll or config switch, and handles rapid re-imports',
        (tester) async {
      final store = _RecordingConfigService()..currentUuid = 'uuid-a';
      GetIt.I.registerSingleton<ConfigService>(store);

      for (var i = 3; i <= 25; i++) {
        config.createPromptSchemeFromCurrent('Tall $i', activate: false);
      }
      config.selectPromptScheme(0);
      await pumpPage(tester, size: const Size(1100, 650));

      final vm =
          tester.widget<ConfigPageView>(find.byType(ConfigPageView)).viewmodel;
      // Leave top cards collapsed while expanding cards 3..last so initial
      // viewport scroll estimate starts tiny and grows over >8 layout frames.
      for (final (i, scheme) in config.promptSchemes.indexed) {
        final shouldExpand = i >= 3;
        if (vm.isPromptSchemeExpanded(scheme) != shouldExpand) {
          vm.togglePromptSchemeExpanded(scheme);
        }
      }
      await tester.pumpAndSettle();

      final scrollable = find.byType(Scrollable).first;
      final scrollState = tester.state<ScrollableState>(scrollable);
      scrollState.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(scrollState.position.pixels, 0);

      // 1. Tall multi-expanded list must scroll all the way to the imported card!
      config.importMetadataToFixedProfile(
        const {'steps': 30},
        prompt: 'TALL_LIST_IMPORTED',
        model: 'nai-diffusion-5-full',
      );
      await tester.pumpAndSettle();

      final importedCard = find.byKey(const Key('imported-fixed-scheme-card'));
      expect(importedCard, findsOneWidget);
      expect(
        tester.getRect(find.byKey(const Key('imported-fixed-header'))).top,
        inInclusiveRange(0, 650),
      );
      expect(
        find.descendant(
          of: importedCard,
          matching: find.text('TALL_LIST_IMPORTED'),
        ),
        findsWidgets,
      );

      // 2. Rapid consecutive import mid-flight supersedes the earlier reveal and shows the latest prompt.
      scrollState.position.jumpTo(0);
      await tester.pumpAndSettle();
      config.importMetadataToFixedProfile(
        const {'steps': 31},
        prompt: 'RAPID_1',
        model: 'nai-diffusion-5-full',
      );
      await tester.pump(const Duration(milliseconds: 16));
      config.importMetadataToFixedProfile(
        const {'steps': 32},
        prompt: 'RAPID_2',
        model: 'nai-diffusion-5-full',
      );
      await tester.pumpAndSettle();
      expect(importedCard, findsOneWidget);
      expect(
        find.descendant(of: importedCard, matching: find.text('RAPID_2')),
        findsWidgets,
      );

      // 3. User drag scroll while auto-reveal is mid-flight cancels remaining reveal frames.
      scrollState.position.jumpTo(0);
      await tester.pumpAndSettle();
      config.importMetadataToFixedProfile(
        const {'steps': 33},
        prompt: 'CANCEL_BY_USER_SCROLL',
        model: 'nai-diffusion-5-full',
      );
      await tester.pump(const Duration(milliseconds: 16));
      final offsetAfterStart = scrollState.position.pixels;
      await tester.drag(scrollable, const Offset(0, 300));
      await tester.pumpAndSettle();
      // User dragged back up; reveal must not steal scroll down to the bottom card!
      expect(scrollState.position.pixels, lessThanOrEqualTo(offsetAfterStart));
      expect(find.byKey(const Key('imported-fixed-scheme-card')), findsNothing);

      // 4. Switching saved ConfigService.currentUuid cancels in-flight reveal from the previous config.
      scrollState.position.jumpTo(0);
      await tester.pumpAndSettle();
      config.importMetadataToFixedProfile(
        const {'steps': 34},
        prompt: 'STALE_UUID_A',
        model: 'nai-diffusion-5-full',
      );
      await tester.pump(const Duration(milliseconds: 16));
      final otherConfig = _twoSchemes();
      for (var i = 3; i <= 150; i++) {
        otherConfig.createPromptSchemeFromCurrent('Other $i', activate: false);
      }
      otherConfig.selectPromptScheme(0);
      store.currentUuid = 'uuid-b';
      config.loadJson(jsonDecode(jsonEncode(otherConfig.toJson())));
      await tester.pump();
      final pixelsAfterSwitch = scrollState.position.pixels;
      await tester.pumpAndSettle();
      expect(scrollState.position.pixels, pixelsAfterSwitch);
      expect(find.byKey(const Key('imported-fixed-scheme-card')), findsNothing);
    });

    testWidgets(
        'findChildIndexCallback preserves imported fixed card state across adding & reordering schemes and generation locks imported controls',
        (tester) async {
      await pumpPage(tester);
      final importedCard = find.byKey(const Key('imported-fixed-scheme-card'));

      // Expand imported card and switch to tab 1 (Generation Parameters).
      await tapAndSettle(
          tester, find.byKey(const Key('imported-fixed-expand')));
      await tapAndSettle(
        tester,
        find.descendant(
          of: importedCard,
          matching: find.text('Generation Parameters'),
        ),
      );
      final stepsBefore = tester.element(
        find.descendant(
          of: importedCard,
          matching: find.byKey(const Key('sampling-steps-control')),
        ),
      );

      // Add a new scheme & move scheme 1 up -> imported card keeps tab 1 & same Element!
      await tapAndSettle(tester, find.byKey(const Key('prompt-scheme-add')));
      await tapAndSettle(tester, keyIn(1, 'prompt-scheme-move-up'));
      final stepsAfter = tester.element(
        find.descendant(
          of: importedCard,
          matching: find.byKey(const Key('sampling-steps-control')),
        ),
      );
      expect(stepsAfter, same(stepsBefore));

      // T15: Generation lock disables imported switch and save-as-scheme, while expand stays enabled.
      GetIt.I<CommandStatus>().isGenerationActive.value = true;
      await tester.pump();
      expect(
        tester
            .widget<Switch>(
                find.byKey(const Key('imported-fixed-active-switch')))
            .onChanged,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(
                find.byKey(const Key('imported-fixed-save-as-scheme')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('imported-fixed-expand')))
            .onPressed,
        isNotNull,
      );
      GetIt.I<CommandStatus>().isGenerationActive.value = false;
    });

    testWidgets(
        'stale scheme delete confirmation disables when target scheme moves or config changes underneath',
        (tester) async {
      final store = _RecordingConfigService()..currentUuid = 'uuid-a';
      GetIt.I.registerSingleton<ConfigService>(store);
      await pumpPage(tester);
      // Add a 3rd scheme so scheme 0 and scheme 1 can reorder/delete while >1 remain.
      config.createPromptSchemeFromCurrent('Scheme 3', activate: false);
      await tester.pumpAndSettle();
      final scheme0 = config.promptSchemes[0];

      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-delete'));
      expect(find.byKey(const Key('prompt-scheme-delete-confirm')),
          findsOneWidget);

      // Reorder schemes while dialog is open -> index 0 is now Scheme 1, NOT scheme0; confirm must follow scheme0, or disable when config UUID / deletion invalidates it!
      config.movePromptScheme(0, 1);
      await tester.pumpAndSettle();
      // Switching config UUID invalidates the pending delete dialog cleanly.
      store.currentUuid = 'uuid-b';
      config.loadJson(jsonDecode(jsonEncode(_twoSchemes().toJson())));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const Key('prompt-scheme-delete-confirm')))
            .onPressed,
        isNull,
      );
      await tapAndSettle(tester, find.text('Cancel'));
      expect(config.promptSchemes, hasLength(2));

      // Verify identity deletion when target only moved index (same UUID): deletes exact original scheme!
      store.currentUuid = 'uuid-a';
      final three = _twoSchemes()
        ..createPromptSchemeFromCurrent('Scheme 3', activate: false);
      config.loadJson(jsonDecode(jsonEncode(three.toJson())));
      await tester.pumpAndSettle();
      final target0 = config.promptSchemes[0];
      await tapAndSettle(tester, keyIn(0, 'prompt-scheme-delete'));
      config.movePromptScheme(0, 1); // target0 moved from 0 -> 1 while open!
      await tester.pumpAndSettle();
      await tapAndSettle(
          tester, find.byKey(const Key('prompt-scheme-delete-confirm')));
      expect(config.promptSchemes.contains(target0), isFalse);
      expect(config.promptSchemes, hasLength(2));
      expect(scheme0.name, isNotEmpty);
    });

    testWidgets(
        'm-04: responsive matrix renders readable non-truncated titles & badges across 360/390/519/520/535/536/1100, en/zh-CN, light/dark, and enlarged textScaler',
        (tester) async {
      // Breakpoint 520 applies to card inner width (screen width - 16px list padding):
      // 535px viewport => 519px card (compact), 536px viewport => 520px card (segmented).
      final cases = <({
        double width,
        Locale locale,
        Brightness brightness,
        double textScale,
        bool expectCompactHeader,
      })>[
        (
          width: 360,
          locale: const Locale('en'),
          brightness: Brightness.light,
          textScale: 1.35,
          expectCompactHeader: true,
        ),
        (
          width: 360,
          locale: const Locale('zh', 'CN'),
          brightness: Brightness.dark,
          textScale: 1.35,
          expectCompactHeader: true,
        ),
        (
          width: 390,
          locale: const Locale('en'),
          brightness: Brightness.dark,
          textScale: 1.2,
          expectCompactHeader: true,
        ),
        (
          width: 519,
          locale: const Locale('zh', 'CN'),
          brightness: Brightness.light,
          textScale: 1.2,
          expectCompactHeader: true,
        ),
        (
          width: 520,
          locale: const Locale('en'),
          brightness: Brightness.light,
          textScale: 1.2,
          expectCompactHeader: true,
        ),
        (
          width: 535, // card width == 519 (< 520 compact)
          locale: const Locale('zh', 'CN'),
          brightness: Brightness.light,
          textScale: 1.2,
          expectCompactHeader: true,
        ),
        (
          width: 536, // card width == 520 (breakpoint >= 520)
          locale: const Locale('en'),
          brightness: Brightness.light,
          textScale: 1.25,
          expectCompactHeader: false,
        ),
        (
          width: 536,
          locale: const Locale('zh', 'CN'),
          brightness: Brightness.dark,
          textScale: 1.25,
          expectCompactHeader: false,
        ),
        (
          width: 1100,
          locale: const Locale('en'),
          brightness: Brightness.dark,
          textScale: 1.25,
          expectCompactHeader: false,
        ),
      ];

      for (final c in cases) {
        final cfg = _twoSchemes()..renamePromptScheme(1, '很长的方案名称' * 6);
        GetIt.I.unregister<PayloadConfig>();
        GetIt.I.registerSingleton<PayloadConfig>(cfg);

        await pumpPage(
          tester,
          size: Size(c.width, 900),
          locale: c.locale,
          brightness: c.brightness,
          textScale: c.textScale,
        );
        expect(
          tester.takeException(),
          isNull,
          reason: 'Scheme header overflow at $c',
        );

        // Verify active scheme card header title width & unclipped Active badge alongside controls.
        final schemeBadgeFinder = find.descendant(
          of: keyIn(1, 'prompt-scheme-header'),
          matching: find.byKey(const Key('prompt-scheme-active-badge')),
        );
        expect(schemeBadgeFinder, findsOneWidget);
        final schemeBadgePara = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: schemeBadgeFinder,
            matching: find.byType(RichText),
          ),
        );
        expect(schemeBadgePara.didExceedMaxLines, isFalse,
            reason: 'Active badge clipped at $c');
        expect(
          tester.getSize(keyIn(1, 'prompt-scheme-name-field')).width,
          greaterThanOrEqualTo(60),
          reason: 'Active scheme title squeezed too narrow at $c',
        );

        // Verify scheme card mode toggle renders according to compact breakpoint & works.
        if (c.expectCompactHeader) {
          expect(keyIn(1, 'prompt-scheme-mode-toggle'), findsOneWidget);
          expect(keyIn(1, 'prompt-scheme-mode-random'), findsNothing);
          await tapAndSettle(tester, keyIn(1, 'prompt-scheme-mode-toggle'));
          expect(cfg.promptSchemes[1].mode, PromptMode.fixed);
        } else {
          expect(keyIn(1, 'prompt-scheme-mode-random'), findsOneWidget);
          expect(keyIn(1, 'prompt-scheme-mode-fixed'), findsOneWidget);
          await tapAndSettle(tester, keyIn(1, 'prompt-scheme-mode-fixed'));
          expect(cfg.promptSchemes[1].mode, PromptMode.fixed);
        }
        expect(tester.takeException(), isNull);

        // Scroll imported card clearly above the floating buttons, activate & expand it, and verify zero overflow + readable title + clickable controls!
        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.byKey(const Key('imported-fixed-header')),
          400,
          scrollable: scrollable,
        );
        final scrollPos = tester.state<ScrollableState>(scrollable).position;
        scrollPos.jumpTo(scrollPos.maxScrollExtent);
        await tester.pumpAndSettle();
        await tapAndSettle(
          tester,
          find.byKey(const Key('imported-fixed-active-switch')),
        );
        await tapAndSettle(
          tester,
          find.byKey(const Key('imported-fixed-expand')),
        );
        expect(cfg.usingImportedFixedProfile, isTrue);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Active expanded imported card overflow at $c',
        );

        await tester.ensureVisible(
          find.byKey(const Key('imported-fixed-header')),
        );
        await tester.pumpAndSettle();
        final dict =
            c.locale.languageCode == 'zh' ? zhTranslations : translations;
        final titleText = dict['prompt_scheme_imported_fixed_title'] as String;
        final titleFinder = find.descendant(
          of: find.byKey(const Key('imported-fixed-header')),
          matching: find.text(titleText),
        );
        expect(titleFinder, findsOneWidget);
        expect(tester.getSize(titleFinder).width, greaterThanOrEqualTo(96),
            reason: 'Imported title squeezed too narrow at $c');
        final importedTitlePara = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: titleFinder,
            matching: find.byType(RichText),
          ),
        );
        expect(importedTitlePara.didExceedMaxLines, isFalse,
            reason: 'Imported title truncated under text scaling at $c');
        final importedBadgeFinder = find.descendant(
          of: find.byKey(const Key('imported-fixed-header')),
          matching: find.byKey(const Key('prompt-scheme-active-badge')),
        );
        final importedBadgePara = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: importedBadgeFinder,
            matching: find.byType(RichText),
          ),
        );
        expect(importedBadgePara.didExceedMaxLines, isFalse,
            reason: 'Imported active badge clipped at $c');

        await tapAndSettle(
          tester,
          find.byKey(const Key('imported-fixed-save-as-scheme')),
        );
        expect(cfg.promptSchemes, hasLength(3));
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('ConfigPageViewmodel view-state hygiene & imported fixed state', () {
    setUp(() async {
      await GetIt.instance.reset();
      GetIt.instance.registerSingleton(CommandStatus());
      GetIt.instance.registerSingleton(NavigationRequest());
    });

    tearDown(() async => GetIt.instance.reset());

    test(
        'initial sync expands only imported fixed when active, otherwise only current scheme',
        () {
      final configRandom = _fiveTargetConfig();
      GetIt.instance.registerSingleton(configRandom);
      final vmRandom = ConfigPageViewmodel();
      vmRandom.syncPromptSchemeViewState();
      expect(vmRandom.isPromptSchemeExpanded(configRandom.promptSchemes[0]),
          isTrue);
      expect(vmRandom.isPromptSchemeExpanded(configRandom.promptSchemes[1]),
          isFalse);
      expect(vmRandom.isImportedFixedExpanded, isFalse);

      GetIt.instance.unregister<PayloadConfig>();
      final configImported = _fiveTargetConfig()
        ..activateImportedFixedProfile();
      GetIt.instance.registerSingleton(configImported);
      final vmImported = ConfigPageViewmodel();
      vmImported.syncPromptSchemeViewState();
      expect(vmImported.isPromptSchemeExpanded(configImported.promptSchemes[0]),
          isFalse);
      expect(vmImported.isPromptSchemeExpanded(configImported.promptSchemes[1]),
          isFalse);
      expect(vmImported.isImportedFixedExpanded, isTrue);
    });

    test(
        'switching ConfigService.currentUuid resets view state even with identical scheme names, while same-UUID reload & rename preserve open cards',
        () {
      final config = PayloadConfig.fromJson(_legacyJson()); // single '方案 1'
      final store = _RecordingConfigService()..currentUuid = 'uuid-a';
      GetIt.instance.registerSingleton<PayloadConfig>(config);
      GetIt.instance.registerSingleton<ConfigService>(store);

      final vm = ConfigPageViewmodel();
      vm.syncPromptSchemeViewState();
      expect(vm.isPromptSchemeExpanded(config.promptSchemes[0]), isTrue);
      vm.setSelectedTab(config.promptSchemes[0], 1);
      vm.toggleImportedFixedExpanded();
      vm.setSelectedImportedFixedTab(1);
      expect(vm.selectedTab(config.promptSchemes[0]), 1);
      expect(vm.isImportedFixedExpanded, isTrue);
      expect(vm.importedFixedTab, 1);

      // Same UUID reload (e.g. Agent update_config): preserves open cards & tabs!
      config.loadJson(jsonDecode(jsonEncode(config.toJson())));
      vm.syncPromptSchemeViewState();
      expect(vm.isPromptSchemeExpanded(config.promptSchemes[0]), isTrue);
      expect(vm.selectedTab(config.promptSchemes[0]), 1);
      expect(vm.isImportedFixedExpanded, isTrue);
      expect(vm.importedFixedTab, 1);

      // External single-scheme rename preserves expansion & tab by identity!
      config.renamePromptScheme(0, 'Renamed Externally');
      vm.syncPromptSchemeViewState();
      expect(vm.isPromptSchemeExpanded(config.promptSchemes[0]), isTrue);
      expect(vm.selectedTab(config.promptSchemes[0]), 1);

      // Switching to a different saved config with the exact same scheme name ('方案 1') resets view state!
      store.currentUuid = 'uuid-b';
      config.loadJson(_legacyJson());
      vm.syncPromptSchemeViewState();
      expect(vm.isPromptSchemeExpanded(config.promptSchemes[0]), isTrue);
      expect(vm.selectedTab(config.promptSchemes[0]), 0);
      expect(vm.isImportedFixedExpanded, isFalse);
      expect(vm.importedFixedTab, 0);
      expect(vm.consumePendingImportedFixedScroll(), isFalse);
    });

    test(
        'live importedFixedRevision bump expands and requests one-shot scroll even if manually collapsed on importedFixed, while random-mode loadJson does not',
        () {
      final config = _fiveTargetConfig();
      final store = _RecordingConfigService()..currentUuid = 'uuid-a';
      GetIt.instance.registerSingleton<PayloadConfig>(config);
      GetIt.instance.registerSingleton<ConfigService>(store);

      final vm = ConfigPageViewmodel();
      vm.syncPromptSchemeViewState();
      expect(vm.isImportedFixedExpanded, isFalse);
      expect(vm.consumePendingImportedFixedScroll(), isFalse);

      // Random-mode in-config loadJson bumps revision internally, must NOT expand/scroll imported card.
      config.loadJson(jsonDecode(jsonEncode(config.toJson())));
      vm.syncPromptSchemeViewState();
      expect(vm.isImportedFixedExpanded, isFalse);
      expect(vm.consumePendingImportedFixedScroll(), isFalse);

      // Metadata import sets usingImportedFixedProfile = true & bumps revision -> auto-expand + scroll.
      config.importMetadataToFixedProfile(
        const {'steps': 25},
        prompt: 'FIRST_IMPORT',
        model: 'nai-diffusion-5-full',
      );
      vm.syncPromptSchemeViewState();
      expect(vm.isImportedFixedExpanded, isTrue);
      expect(vm.consumePendingImportedFixedScroll(), isTrue);
      expect(vm.consumePendingImportedFixedScroll(), isFalse);

      // User manually collapses while still on importedFixed.
      vm.toggleImportedFixedExpanded();
      expect(vm.isImportedFixedExpanded, isFalse);

      // Repeat / same-text import re-expands and raises scroll request again!
      config.importMetadataToFixedProfile(
        const {'steps': 25},
        prompt: 'FIRST_IMPORT',
        model: 'nai-diffusion-5-full',
      );
      vm.syncPromptSchemeViewState();
      expect(vm.isImportedFixedExpanded, isTrue);
      expect(vm.consumePendingImportedFixedScroll(), isTrue);
      expect(vm.consumePendingImportedFixedScroll(), isFalse);
    });

    testWidgets(
        'view-only actions never save config, while mutating actions guard generation lock and save',
        (tester) async {
      final config = _fiveTargetConfig();
      final store = _RecordingConfigService()..currentUuid = 'uuid-a';
      GetIt.instance.registerSingleton<PayloadConfig>(config);
      GetIt.instance.registerSingleton<ConfigService>(store);

      final vm = ConfigPageViewmodel();
      vm.syncPromptSchemeViewState();

      // View-only actions must never trigger saveConfig.
      vm.togglePromptSchemeExpanded(config.promptSchemes[1]);
      vm.setSelectedTab(config.promptSchemes[1], 1);
      vm.toggleImportedFixedExpanded();
      vm.setSelectedImportedFixedTab(1);
      await tester.pump();
      await tester.pump();
      expect(store.saveCount, 0);

      // Mutating actions succeed and save when idle.
      expect(vm.setPromptSchemeMode(1, PromptMode.random), isTrue);
      await tester.pump();
      expect(config.promptSchemes[1].mode, PromptMode.random);
      expect(store.saveCount, 1);

      // Repeating no-op mode / activate / move / same-name rename must not re-save.
      expect(vm.setPromptSchemeMode(1, PromptMode.random), isFalse);
      expect(vm.activatePromptScheme(0), isFalse);
      expect(vm.movePromptScheme(0, 0), isFalse);
      expect(vm.renamePromptScheme(0, config.promptSchemes[0].name), isFalse);
      await tester.pump();
      expect(store.saveCount, 1);

      expect(vm.activateImportedFixedProfile(), isTrue);
      await tester.pump();
      expect(config.usingImportedFixedProfile, isTrue);
      expect(store.saveCount, 2);
      expect(vm.activateImportedFixedProfile(), isFalse);
      await tester.pump();
      expect(store.saveCount, 2);

      // Tapping an already-active scheme after leaving importedFixed changes target -> saves once, then no-ops.
      expect(vm.activatePromptScheme(0), isTrue);
      await tester.pump();
      expect(store.saveCount, 3);
      expect(vm.activateImportedFixedProfile(), isTrue);
      await tester.pump();
      expect(store.saveCount, 4);

      final created = vm.saveImportedFixedAsScheme('Saved From Imported');
      await tester.pump();
      expect(created, 'Saved From Imported');
      expect(config.promptSchemes.last.name, 'Saved From Imported');
      expect(config.promptSchemes.last.mode, PromptMode.fixed);
      expect(store.saveCount, 5);

      // Mutating actions are blocked during generation.
      GetIt.instance<CommandStatus>().isGenerationActive.value = true;
      expect(vm.setPromptSchemeMode(0, PromptMode.fixed), isFalse);
      expect(vm.activatePromptScheme(0), isFalse);
      final lockedSave = vm.saveImportedFixedAsScheme('Blocked');
      final lockedDelete = vm.deletePromptScheme(0);
      await tester.pump();
      expect(lockedSave, isNull);
      expect(lockedDelete, isFalse);
      expect(config.promptSchemes, hasLength(3));
      expect(config.promptSchemes[0].mode, PromptMode.random);
      expect(config.usingImportedFixedProfile, isTrue);
      expect(store.saveCount, 5);

      GetIt.instance<CommandStatus>().isGenerationActive.value = false;
      expect(vm.deletePromptScheme(2), isTrue);
      await tester.pump();
      expect(config.promptSchemes, hasLength(2));
      expect(store.saveCount, 6);
    });
  });
}

class _RecordingConfigService extends ConfigService {
  int saveCount = 0;

  @override
  Future<void> saveConfig(Map<String, dynamic> jsonData) async {
    saveCount++;
  }
}

/// Standalone stateful frozen v1.06 model copied from forge-main@f299595 without
/// calling any current PayloadConfig/GenerationProfile/PromptConfig classes.
class _FrozenV106PromptNode {
  _FrozenV106PromptNode.fromJson(Map<String, dynamic>? json)
      : enabled = json != null && json['enabled'] != false,
        comment = json?['comment'] as String? ?? '',
        type = json?['type'] as String? ?? 'str',
        selectionMethod = json?['selectionMethod'] as String? ?? 'all',
        shuffled = json?['shuffled'] == true,
        numLimit = max(1, (json?['num'] as num?)?.toInt() ?? 1),
        prob = (json?['prob'] as num?)?.toDouble() ?? 0.0,
        randomBracketsUpper =
            (json?['randomBracketsUpper'] as num?)?.toInt() ?? 0,
        randomBracketsLower =
            (json?['randomBracketsLower'] as num?)?.toInt() ?? 0,
        strs = List<String>.from(
          (json?['strs'] as List<dynamic>? ?? const []).whereType<String>(),
        ),
        prompts = [
          for (final child in (json?['prompts'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>())
            _FrozenV106PromptNode.fromJson(child),
        ];

  static final RegExp _refPattern = RegExp(
    r'__([\p{L}0-9_\-（）().\u4e00-\u9fff\uff00-\uffef]+?)__',
    unicode: true,
  );

  final bool enabled;
  final String comment;
  final String type;
  final String selectionMethod;
  final bool shuffled;
  final int numLimit;
  final double prob;
  final int randomBracketsUpper;
  final int randomBracketsLower;
  final List<String> strs;
  final List<_FrozenV106PromptNode> prompts;
  int _sequentialIndex = 0;
  int _sequentialRepeat = 0;

  static String? _entryText(String entry) {
    final promptLines = entry
        .split(RegExp(r'\r?\n'))
        .where((line) => !line.trimLeft().startsWith('#'))
        .toList(growable: false);
    if (!promptLines.any((line) => line.trim().isNotEmpty)) return null;
    return promptLines.join('\n');
  }

  String _addBrackets(String s, Random rng) {
    var n = randomBracketsLower +
        rng.nextInt(randomBracketsUpper - randomBracketsLower + 1);
    final left = n < 0 ? '[' : '{';
    final right = n < 0 ? ']' : '}';
    n = n.abs();
    return '${left * n}$s${right * n}';
  }

  String _expandRefs(
    String text,
    List<_FrozenV106PromptNode> savedTemplates,
    Random rng,
  ) {
    return text.replaceAllMapped(_refPattern, (m) {
      for (final template in savedTemplates) {
        if (template.comment == m[1]) {
          return template.generate(const [], rng: rng);
        }
      }
      return m[0]!;
    });
  }

  String generate(
    List<_FrozenV106PromptNode> savedTemplates, {
    Random? rng,
  }) {
    if (!enabled) return '';
    final random = rng ?? Random(0);
    final candidates = <dynamic>[
      if (type == 'str')
        for (final s in strs)
          if (_entryText(s) case final String usable)
            usable
          else if (type == 'config')
            for (final child in prompts)
              if (child.enabled) child,
    ];
    List<dynamic> chosen;
    switch (selectionMethod) {
      case 'single':
        chosen = candidates.isEmpty
            ? const []
            : [candidates[random.nextInt(candidates.length)]];
      case 'all':
        chosen = List<dynamic>.from(candidates);
      case 'multiple_prob':
        chosen = [
          for (final item in candidates)
            if (random.nextDouble() < prob) item,
        ];
      case 'multiple_num':
        chosen = List<dynamic>.from(candidates)..shuffle(random);
        chosen = chosen.take(numLimit).toList();
      case 'single_sequential':
        if (candidates.isEmpty) {
          chosen = const [];
          break;
        }
        if (_sequentialIndex >= candidates.length) {
          _sequentialIndex = 0;
          _sequentialRepeat = 0;
        }
        chosen = [candidates[_sequentialIndex]];
        _sequentialRepeat++;
        if (_sequentialRepeat >= numLimit) {
          _sequentialIndex = (_sequentialIndex + 1) % candidates.length;
          _sequentialRepeat = 0;
        }
      default:
        chosen = List<dynamic>.from(candidates);
    }
    if (shuffled) chosen.shuffle(random);
    if (type == 'str') {
      return chosen
          .map((entry) => _addBrackets(
                _expandRefs(entry as String, savedTemplates, random),
                random,
              ))
          .join(', ');
    }
    if (type == 'config') {
      return chosen
          .map((child) => (child as _FrozenV106PromptNode)
              .generate(savedTemplates, rng: random))
          .where((text) => text.isNotEmpty)
          .join(', ');
    }
    throw UnimplementedError('Unknown frozen prompt type: $type');
  }
}

class _FrozenV106Character {
  _FrozenV106Character.fromJson(Map<String, dynamic> json)
      : enabled = json['enabled'] != false,
        positive = _FrozenV106PromptNode.fromJson(
            json['positivePromptConfig'] as Map<String, dynamic>?),
        negative = _FrozenV106PromptNode.fromJson(
            json['negativePromptConfig'] as Map<String, dynamic>?);

  final bool enabled;
  final _FrozenV106PromptNode positive;
  final _FrozenV106PromptNode negative;
}

class _FrozenV106Profile {
  factory _FrozenV106Profile.fromJson(
    Map<String, dynamic> src, {
    required int fallbackCount,
    required int fallbackInterval,
    required bool fallbackLock,
    required bool fallbackNegativeFromParam,
    List<_FrozenV106PromptNode>? fallbackSaved,
  }) {
    final rawSaved = src['saved_config'] as List<dynamic>?;
    final saved = rawSaved == null
        ? (fallbackSaved ?? const <_FrozenV106PromptNode>[])
        : [
            for (final item in rawSaved.whereType<Map<String, dynamic>>())
              _FrozenV106PromptNode.fromJson(item),
          ];
    final paramMap = src['param_config'] as Map<String, dynamic>? ?? const {};
    final negMap = src['negative_prompt_config'] as Map<String, dynamic>?;
    final effectiveNegMap = negMap ??
        <String, dynamic>{
          'selectionMethod': 'all',
          'shuffled': false,
          'comment': '负面内容',
          'strs': [
            if (fallbackNegativeFromParam &&
                (paramMap['negative_prompt'] as String? ?? '')
                    .trim()
                    .isNotEmpty)
              paramMap['negative_prompt'] as String,
          ],
          'prompts': const <dynamic>[],
        };
    return _FrozenV106Profile._(
      prompt: _FrozenV106PromptNode.fromJson(
          src['prompt_config'] as Map<String, dynamic>?),
      negative: _FrozenV106PromptNode.fromJson(effectiveNegMap),
      characters: [
        for (final raw
            in (src['character_config'] as List<dynamic>? ?? const [])
                .whereType<Map<String, dynamic>>())
          _FrozenV106Character.fromJson(raw),
      ],
      saved: saved,
      steps: (paramMap['steps'] as num?)?.toInt() ?? 28,
      count: src['generation_count'] as int? ?? fallbackCount,
      interval: src['generation_interval'] as int? ?? fallbackInterval,
      lock: src['lock_to_all_combinations'] as bool? ?? fallbackLock,
    );
  }

  _FrozenV106Profile._({
    required this.prompt,
    required this.negative,
    required this.characters,
    required this.saved,
    required this.steps,
    required this.count,
    required this.interval,
    required this.lock,
  });

  final _FrozenV106PromptNode prompt;
  final _FrozenV106PromptNode negative;
  final List<_FrozenV106Character> characters;
  final List<_FrozenV106PromptNode> saved;
  final int steps;
  final int count;
  final int interval;
  final bool lock;

  ({
    String promptText,
    String negativeText,
    List<String> charPrompts,
    List<String> charUcs,
  }) generate() {
    final activeChars =
        characters.where((c) => c.enabled).toList(growable: false);
    return (
      promptText: prompt.generate(saved),
      negativeText: negative.generate(saved),
      charPrompts: [
        for (final c in activeChars) c.positive.generate(saved),
      ],
      charUcs: [
        for (final c in activeChars) c.negative.generate(saved),
      ],
    );
  }
}

class _FrozenV106Document {
  _FrozenV106Document._({
    required this.mode,
    required this.active,
    required this.schemes,
  });

  factory _FrozenV106Document.parse(Map<String, dynamic> jsonData) {
    for (final key in [
      'prompt_config',
      'negative_prompt_config',
      'param_config',
      'settings',
      'fixed_profile',
      'i2i_request_size',
    ]) {
      final v = jsonData[key];
      if (key == 'prompt_config' && v is! Map<String, dynamic>) {
        throw const FormatException('prompt_config');
      }
      if (v != null && v is! Map<String, dynamic>) {
        throw FormatException(key);
      }
    }
    final rawSchemes = jsonData['prompt_schemes'];
    if (rawSchemes is! List || rawSchemes.isEmpty) {
      throw const FormatException('prompt_schemes');
    }
    final curIdx = jsonData['current_prompt_scheme'] ?? 0;
    if (curIdx is! int || curIdx < 0 || curIdx >= rawSchemes.length) {
      throw const FormatException('current_prompt_scheme');
    }
    for (final (i, s) in rawSchemes.indexed) {
      if (s is! Map<String, dynamic>) throw const FormatException('scheme');
      if (i != curIdx && s['prompt_config'] is! Map) {
        throw const FormatException('non-current prompt_config');
      }
    }

    final settings = jsonData['settings'] as Map<String, dynamic>? ?? const {};
    final defaultCount = settings['generation_count'] as int? ?? 0;
    final defaultInterval = settings['generation_interval'] as int? ?? 2;
    final defaultLock = settings['lock_to_all_combinations'] as bool? ?? false;
    final topSaved = [
      for (final item
          in (jsonData['saved_config'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>())
        _FrozenV106PromptNode.fromJson(item),
    ];
    final schemes = [
      for (final (i, raw) in rawSchemes.indexed)
        _FrozenV106Profile.fromJson(
          i == curIdx ? jsonData : raw as Map<String, dynamic>,
          fallbackCount: defaultCount,
          fallbackInterval: defaultInterval,
          fallbackLock: defaultLock,
          fallbackNegativeFromParam: true,
          fallbackSaved: topSaved,
        ),
    ];
    final mode = jsonData['prompt_mode'] == 'fixed'
        ? PromptMode.fixed
        : (jsonData['prompt_mode'] == 'random'
            ? PromptMode.random
            : (jsonData['use_override_prompt'] == true
                ? PromptMode.fixed
                : PromptMode.random));
    final fixedRaw = jsonData['fixed_profile'] as Map<String, dynamic>?;
    final active = mode == PromptMode.fixed && fixedRaw != null
        ? _FrozenV106Profile.fromJson(
            fixedRaw,
            fallbackCount: 0,
            fallbackInterval: 2,
            fallbackLock: false,
            fallbackNegativeFromParam: false,
          )
        : schemes[curIdx];
    return _FrozenV106Document._(
      mode: mode,
      active: active,
      schemes: schemes,
    );
  }

  final PromptMode mode;
  final _FrozenV106Profile active;
  final List<_FrozenV106Profile> schemes;

  String generateSchemeRandom(int index) =>
      schemes[index].generate().promptText;

  ({
    PromptMode mode,
    String activePrompt,
    String activeNegative,
    List<String> activeCharPrompts,
    List<String> activeCharUcs,
    int steps,
    int count,
    int interval,
    int charCount,
  }) generate() {
    final activeOut = active.generate();
    return (
      mode: mode,
      activePrompt: activeOut.promptText,
      activeNegative: activeOut.negativeText,
      activeCharPrompts: activeOut.charPrompts,
      activeCharUcs: activeOut.charUcs,
      steps: active.steps,
      count: active.count,
      interval: active.interval,
      charCount: active.characters.length,
    );
  }
}
