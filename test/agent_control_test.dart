import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/agent_control/agent_control_controller.dart';
import 'package:nai_casrand/agent_control/agent_control_server.dart';
import 'package:nai_casrand/agent_control/agent_control_service.dart';
import 'package:nai_casrand/agent_control/agent_generation_port.dart';
import 'package:nai_casrand/agent_control/json_edit.dart';
import 'package:nai_casrand/data/models/api_request.dart';
import 'package:nai_casrand/data/models/api_token_config.dart';
import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/services/account_service.dart';
import 'package:nai_casrand/data/services/api_service.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/data/services/file_service.dart';
import 'package:nai_casrand/data/services/generated_image_jpeg_encoder.dart';
import 'package:nai_casrand/data/services/generated_image_storage.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'package:nai_casrand/ui/agent_control/agent_control_settings_tiles.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';
import 'package:get_it/get_it.dart';

class _FakeGenerationPort implements AgentGenerationPort {
  static AgentResultView resultCard(String id) => AgentResultView(
        identity: id,
        status: 'succeeded',
        title: '$id.png',
        info: id,
        imageBytes: Uint8List.fromList([1, 2, 3, 4]),
        storageStatus: 'notSaved',
        isStorageTerminal: true,
        storagePhase: AgentResultStoragePhase.terminal,
      );

  bool active = false;
  bool stopping = false;
  bool busy = false;
  bool refuseStart = false;
  bool splitInpaintPending = false;
  Future<void> Function()? onPrepareForStart;
  int completed = 0;
  int startCalls = 0;
  bool? lastSaveToLocalOutput;
  bool memoryCapacity = false;
  int? producedCardCount;
  int? effectiveSamples;
  int mutationDepth = 0;
  final List<AgentResultView> views = [];
  final ChangeNotifier _notifier = ChangeNotifier();
  void Function()? onStart;

  @override
  bool get isActive => active;

  @override
  bool get isStopping => stopping;

  @override
  bool get isBusy => busy;

  @override
  int get completedCount => completed;

  @override
  bool get memoryCapacityReached => memoryCapacity;

  @override
  int? get currentRunProducedCardCount => producedCardCount;

  @override
  int? get effectiveNSamples => effectiveSamples;

  @override
  bool get isSplitInpaintActive => false;

  @override
  bool get isSplitInpaintPending => splitInpaintPending;

  @override
  Future<void> prepareForStart() async {
    if (onPrepareForStart != null) {
      await onPrepareForStart!();
    }
  }

  @override
  Listenable? get statusListenable => _notifier;

  @override
  List<AgentResultView> get results => List.unmodifiable(views);

  @override
  void start({bool saveToLocalOutput = true}) {
    startCalls++;
    lastSaveToLocalOutput = saveToLocalOutput;
    if (refuseStart) return;
    active = true;
    onStart?.call();
  }

  @override
  void stop() {
    active = false;
    _notifier.notifyListeners();
  }

  @override
  void beginConfigMutation() {
    mutationDepth++;
  }

  @override
  void endConfigMutation() {
    mutationDepth--;
  }

  void finishWith(AgentResultView view) {
    views.add(view);
    completed++;
    active = false;
    _notifier.notifyListeners();
  }
}

Uint8List _png(int width, int height) => Uint8List.fromList(
      img.encodePng(img.Image(width: width, height: height)),
    );

AgentResultView _result(Object identity, {Uint8List? bytes}) => AgentResultView(
      identity: identity,
      status: bytes == null ? 'failed' : 'succeeded',
      title: 'result.png',
      info: 'prompt comment',
      details: const {'input': '1girl', 'seed': 42},
      imageBytes: bytes,
      currentFilePath: bytes == null ? null : '/tmp/result.png',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('json_edit', () {
    test('pointer get, set, append and remove', () {
      final doc = deepCopyJson({
        'a': {
          'list': [1, 2, 3],
          'x/y': true,
        },
      });
      expect(getAtJsonPointer(doc, '/a/list/1'), 2);
      expect(getAtJsonPointer(doc, 'a/x~1y'), true);
      setAtJsonPointer(doc, '/a/list/-', 4);
      setAtJsonPointer(doc, '/a/list/0', 9);
      setAtJsonPointer(doc, '/a/new', 'v');
      removeAtJsonPointer(doc, '/a/list/1');
      expect(doc['a']['list'], [9, 3, 4]);
      expect(doc['a']['new'], 'v');
      expect(() => getAtJsonPointer(doc, '/a/missing'),
          throwsA(isA<JsonEditException>()));
      expect(() => setAtJsonPointer(doc, '/a/list/9', 1),
          throwsA(isA<JsonEditException>()));
    });

    test('merge patch follows RFC 7386', () {
      final merged = applyJsonMergePatch(
        {
          'a': 'b',
          'c': {'d': 'e', 'f': 'g'},
        },
        {
          'a': 'z',
          'c': {'f': null},
        },
      );
      expect(merged, {
        'a': 'z',
        'c': {'d': 'e'},
      });
    });
  });

  group('AgentControlService', () {
    late Directory directory;
    late Box<dynamic> box;
    late ConfigService store;
    late PayloadConfig config;
    late _FakeGenerationPort port;
    late AgentControlService service;
    late List<String> activities;
    late int replacedCount;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('casrand-agent-test-');
      Hive.init(directory.path);
      box = await Hive.openBox<dynamic>('savedBox');
      store = ConfigService();
      final loaded = await store.loadSavedConfigFromBox(box);
      config = PayloadConfig.fromJson(loaded);
      config.settings.updatePrimaryApiKey('pst-secret-token');
      config.settings.proxy = 'http://127.0.0.1:7890';
      port = _FakeGenerationPort();
      activities = [];
      replacedCount = 0;
      service = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => port,
        onActivity: activities.add,
        onConfigReplaced: () => replacedCount++,
        pollInterval: const Duration(milliseconds: 5),
      );
    });

    tearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    test('never exposes credentials or request destinations', () async {
      final result = await service.call('get_config', {});
      final text = json.encode(result.data);
      expect(text, isNot(contains('pst-secret-token')));
      final settings = (result.data as Map)['settings'] as Map;
      for (final key in protectedSettingKeys) {
        expect(settings.containsKey(key), isFalse, reason: key);
      }
      final exported = await service.call('export_config', {});
      expect(json.encode(exported.data), isNot(contains('pst-secret-token')));
    });

    test('update_config edits, saves and refreshes the live configuration',
        () async {
      var notified = 0;
      config.addListener(() => notified++);
      await service.call('update_config', {
        'patch': {
          'param_config': {'steps': 17},
        },
        'operations': [
          {'op': 'set', 'path': '/settings/file_name_prefix_key', 'value': 'k'},
        ],
      });
      expect(config.paramConfig.steps, 17);
      expect(config.settings.fileNamePrefixKey, 'k');
      expect(notified, greaterThan(0));
      expect(replacedCount, 1);
      expect(activities, ['update_config']);
      // Credentials and proxy survive the round trip.
      expect(config.settings.apiKey, 'pst-secret-token');
      expect(config.settings.proxy, 'http://127.0.0.1:7890');
      await store.flush();
      final saved = json.decode(box.get('savedConfig-${store.currentUuid}'));
      expect(saved['param_config']['steps'], 17);
      expect(saved['settings']['api_key'], 'pst-secret-token');
    });

    test('protected settings cannot be changed', () async {
      for (final key in ['api_key', 'api_base_url', 'proxy']) {
        await expectLater(
          service.call('update_config', {
            'patch': {
              'settings': {key: 'https://evil.example'},
            },
          }),
          throwsA(isA<AgentControlException>()
              .having((e) => e.code, 'code', 'protected_setting')),
        );
      }
      expect(config.settings.apiKey, 'pst-secret-token');
    });

    test('invalid configurations are rejected without changing anything',
        () async {
      final before = json.encode(config.toJson());
      await expectLater(
        service.call('update_config', {
          'patch': {'prompt_config': 'not an object'},
        }),
        throwsA(isA<AgentControlException>()),
      );
      expect(json.encode(config.toJson()), before);
    });

    test(
        'AC-07: update_config and import_config reject invalid n_samples while Merge Patch null resets to 1',
        () async {
      await service.call('update_config', {
        'patch': {
          'param_config': {'n_samples': 4},
        },
      });
      expect(config.paramConfig.nSamples, 4);

      for (final bad in <dynamic>[0, 9, -1, 1.5, 2.0, '3']) {
        await expectLater(
          service.call('update_config', {
            'patch': {
              'param_config': {'n_samples': bad},
            },
          }),
          throwsA(isA<AgentControlException>()
              .having((e) => e.code, 'code', 'invalid_config')),
          reason: 'update_config patch n_samples=$bad',
        );
        expect(config.paramConfig.nSamples, 4);

        final badExport = (await service.call('export_config', {})).data
            as Map<String, dynamic>;
        (badExport['param_config'] as Map<String, dynamic>)['n_samples'] = bad;
        await expectLater(
          service.call('import_config', {'config': badExport}),
          throwsA(isA<AgentControlException>()
              .having((e) => e.code, 'code', 'invalid_config')),
          reason: 'import_config n_samples=$bad',
        );
        expect(config.paramConfig.nSamples, 4);
      }

      // Explicit null via JSON Pointer replace / import_config is rejected.
      await expectLater(
        service.call('update_config', {
          'operations': [
            {'op': 'replace', 'path': '/param_config/n_samples', 'value': null},
          ],
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'invalid_config')),
      );
      expect(config.paramConfig.nSamples, 4);

      final explicitNullExport = (await service.call('export_config', {})).data
          as Map<String, dynamic>;
      (explicitNullExport['param_config']
          as Map<String, dynamic>)['n_samples'] = null;
      await expectLater(
        service.call('import_config', {'config': explicitNullExport}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'invalid_config')),
      );
      expect(config.paramConfig.nSamples, 4);

      // RFC 7386 Merge Patch null removes the key and resets nSamples to default 1.
      await service.call('update_config', {
        'patch': {
          'param_config': {'n_samples': null},
        },
      });
      expect(config.paramConfig.nSamples, 1);
    });

    test('prompt tree lists comment paths and set_prompt_node edits by path',
        () async {
      final tree = await service.call('get_prompt_tree', {});
      final roots = (tree.data as Map)['roots'] as List;
      final nodes = (roots.first as Map)['nodes'] as List;
      final artist = nodes.cast<Map>().firstWhere(
            (node) => (node['path'] as String).endsWith('/画师'),
          );
      expect(artist['pointer'], startsWith('/prompt_config/prompts/'));

      final result = await service.call('set_prompt_node', {
        'node': '画师',
        'changes': {
          'strs': 'artist:a, artist:b\nartist:c',
          'selectionMethod': 'single',
        },
      });
      expect((result.data as Map)['pointer'], artist['pointer']);
      final live = getAtJsonPointer(
        config.toJson(),
        artist['pointer'] as String,
      ) as Map;
      expect(live['strs'], ['artist:a, artist:b', 'artist:c']);

      await expectLater(
        service.call('set_prompt_node', {
          'node': '画师',
          'changes': {'bogus': 1},
        }),
        throwsA(isA<AgentControlException>()),
      );
      await expectLater(
        service.call('set_prompt_node', {
          'node': 'does-not-exist',
          'changes': {'enabled': false},
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'not_found')),
      );
    });

    test('edits are refused while generating', () async {
      port.active = true;
      await expectLater(
        service.call('update_config', {
          'patch': {
            'param_config': {'steps': 5},
          },
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.status, 'status', 409)),
      );
      await expectLater(
        service.call('start_generation', {}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'generation_in_progress')),
      );
    });

    test('saved configurations can be listed, copied and switched', () async {
      final firstUuid = store.currentUuid;
      final saved = await service.call('save_config_as', {'title': 'Copy A'});
      final copyUuid = (saved.data as Map)['uuid'] as String;
      await service.call('update_config', {
        'patch': {
          'param_config': {'steps': 33},
        },
      });
      await service.call('switch_config', {'title': 'Copy A'});
      expect(store.currentUuid, copyUuid);
      expect(config.paramConfig.steps, isNot(33));
      await service.call('switch_config', {'uuid': firstUuid});
      expect(config.paramConfig.steps, 33);

      final listed = await service.call('list_configs', {});
      final titles = ((listed.data as Map)['configs'] as List)
          .map((entry) => (entry as Map)['title'])
          .toList();
      expect(titles, contains('Copy A'));

      await service.call('rename_config', {
        'uuid': copyUuid,
        'new_title': 'Copy B',
      });
      await service.call('delete_config', {'title': 'Copy B'});
      expect(store.configIndex.containsKey(copyUuid), isFalse);
      await expectLater(
        service.call('delete_config', {'uuid': firstUuid}),
        throwsA(isA<AgentControlException>()),
      );
    });

    test('import_config can replace the current config or add a new one',
        () async {
      final exported = (await service.call('export_config', {})).data
          as Map<String, dynamic>;
      exported['param_config']['steps'] = 11;
      await service.call('import_config', {'config': exported});
      expect(config.paramConfig.steps, 11);
      expect(config.settings.apiKey, 'pst-secret-token');

      exported['param_config']['steps'] = 12;
      final added = await service.call('import_config', {
        'config': exported,
        'mode': 'save_as_new',
        'title': 'Imported',
      });
      final uuid = (added.data as Map)['uuid'] as String;
      expect(store.configIndex[uuid]?.title, 'Imported');
      expect(config.paramConfig.steps, 11);
    });

    test('start_generation applies the count and waits for the results',
        () async {
      final identity = Object();
      port.onStart = () {
        Timer(const Duration(milliseconds: 20), () {
          port.finishWith(AgentResultView(
            identity: identity,
            status: 'succeeded',
            title: 'result.png',
            info: '',
            imageBytes: _png(64, 32),
            currentFilePath: '/tmp/session.png',
            storageStatus: 'encoding',
          ));
        });
        // JPG conversion finishes after the batch itself has ended.
        Timer(const Duration(milliseconds: 80), () {
          port.views[0] = _result(identity, bytes: _png(64, 32));
        });
      };
      final result = await service.call('start_generation', {
        'count': 1,
        'wait': true,
        'timeout_sec': 5,
      });
      final data = result.data as Map;
      expect(config.generationCount, 1);
      expect(data['started'], isTrue);
      final results = data['results'] as List;
      expect(results, hasLength(1));
      expect((results.single as Map)['file_path'], '/tmp/result.png');
      expect((results.single as Map)['details']['seed'], 42);
      expect(activities, contains('start_generation'));

      final image = await service.call('get_result_image', {});
      expect(image.images.single.mimeType, 'image/jpeg');
      final full = await service.call('get_result_image', {
        'id': (results.single as Map)['id'],
        'size': 'full',
      });
      expect(full.images.single.mimeType, 'image/png');
    });

    test('a generator that does not start is reported as an error', () async {
      port.refuseStart = true;
      await expectLater(
        service.call('start_generation', {}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'start_failed')),
      );
    });

    test('stop_generation stops a running batch', () async {
      port.active = true;
      final result = await service.call('stop_generation', {});
      expect((result.data as Map)['was_generating'], isTrue);
      expect(port.active, isFalse);
    });

    test('reference images load from a file path', () async {
      final file = File('${directory.path}/base.png');
      await file.writeAsBytes(_png(1024, 768));
      final result = await service.call('add_reference_image', {
        'kind': 'i2i_base',
        'path': file.path,
        'strength': 0.5,
      });
      expect(config.i2iConfig.hasImage, isTrue);
      expect(config.i2iEnabled, isTrue);
      expect(config.i2iConfig.strength, 0.5);
      expect(((result.data as Map)['i2i'] as Map)['has_image'], isTrue);

      await service.call('clear_reference_images', {'kind': 'i2i_base'});
      expect(config.i2iConfig.hasImage, isFalse);

      await expectLater(
        service.call('add_reference_image', {
          'kind': 'vibe',
          'path': '${directory.path}/missing.png',
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'not_found')),
      );
    });

    test(
        'Precise Reference imports V5 outfits, finite strength and outfit preference',
        () async {
      config.paramConfig.model = 'nai-diffusion-5-full';
      final file = File('${directory.path}/reference.png');
      await file.writeAsBytes(_png(32, 32));

      Future<AgentToolResult> add(
              String type, Map<String, dynamic> overrides) =>
          service.call('add_reference_image', {
            'kind': 'precise_reference',
            'path': file.path,
            'reference_type': type,
            ...overrides,
          });
      for (final alias in ['outfit', 'costume']) {
        await add(alias, {'strength': 6.0});
      }
      await add('character', {'prefer_same_outfit': true, 'strength': -0.5});
      await add('characterAndStyle', {});
      final result = await service.call('list_reference_images', {});
      final items = (result.data as Map)['precise_reference']['items'] as List;
      expect(items.map((item) => item['type']),
          ['outfit', 'outfit', 'character', 'characterAndStyle']);
      expect(items.map((item) => item['effective_caption']),
          ['costume', 'costume', 'character_mainoutfit', 'character&style']);
      expect(items.map((item) => item['prefer_same_outfit']),
          [false, false, true, true]);
      expect(items.map((item) => item['strength']), [6, 6, -0.5, 1]);

      config.paramConfig.model = 'nai-diffusion-4-5-full';
      final downgraded = await service.call('list_reference_images', {});
      expect(
          (downgraded.data as Map)['precise_reference']['items'][2]
              ['effective_caption'],
          'character');
      for (final bad in [
        {'strength': 'NaN'},
        {'strength': double.infinity},
        {'prefer_same_outfit': 'true'},
      ]) {
        await expectLater(
            add('character', bad),
            throwsA(
              isA<AgentControlException>()
                  .having((error) => error.code, 'code', 'invalid_argument'),
            ));
      }
      expect(config.preciseReferenceConfigList, hasLength(4));
    });

    group('prompt schemes', () {
      Matcher failsWith(String code) => throwsA(
            isA<AgentControlException>().having((e) => e.code, 'code', code),
          );

      Future<Map> call(String tool, [Map<String, dynamic>? args]) async =>
          (await service.call(tool, args ?? {})).data as Map;

      test('lists, creates, switches and renames with saving and refresh',
          () async {
        var notified = 0;
        config.addListener(() => notified++);

        final listed = await call('list_prompt_schemes');
        expect(listed['current_index'], 0);
        expect((listed['schemes'] as List).single['name'], '方案 1');

        final created = await call('create_prompt_scheme', {'name': '测试用'});
        expect(created['current_index'], 1);
        expect(config.currentPromptScheme.name, '测试用');
        expect(replacedCount, 1);
        expect(notified, greaterThan(0));
        expect(activities, ['create_prompt_scheme']);

        final switched = await call('switch_prompt_scheme', {'index': 0});
        expect(switched['current_index'], 0);
        await call('switch_prompt_scheme', {'name': '测试用'});
        expect(config.currentPromptSchemeIndex, 1);

        await call('rename_prompt_scheme', {
          'name': '测试用',
          'new_name': '出图用',
        });
        expect(config.currentPromptScheme.name, '出图用');

        await store.flush();
        final saved = await store.loadSavedConfigFromBox(box);
        expect(saved['current_prompt_scheme'], 1);
        expect((saved['prompt_schemes'] as List).last['name'], '出图用');
      });

      test('create can keep the current scheme and picks a free name',
          () async {
        final result = await call('create_prompt_scheme', {'activate': false});

        expect(result['current_index'], 0);
        expect((result['schemes'] as List).last['name'], '方案 2');
        expect(
            (result['schemes'] as List).last['pointer'], '/prompt_schemes/1');
      });

      test('move reorders and keeps the current scheme', () async {
        await call('create_prompt_scheme', {'name': 'b'});

        final moved = await call('move_prompt_scheme', {
          'name': 'b',
          'to': 0,
        });

        expect(config.promptSchemes.map((s) => s.name), ['b', '方案 1']);
        expect(moved['current_index'], 0);
        expect(config.currentPromptScheme.name, 'b');
        await expectLater(
          call('move_prompt_scheme', {'index': 0, 'to': 5}),
          failsWith('invalid_argument'),
        );
      });

      test('delete refuses the last scheme', () async {
        await expectLater(
          call('delete_prompt_scheme', {'index': 0}),
          failsWith('last_scheme'),
        );

        await call('create_prompt_scheme', {'name': 'b'});
        await call('delete_prompt_scheme', {'name': 'b'});
        expect(config.promptSchemes, hasLength(1));
      });

      test('bad selectors and names are reported', () async {
        await expectLater(
          call('switch_prompt_scheme', {'index': 5}),
          failsWith('not_found'),
        );
        await expectLater(
          call('switch_prompt_scheme', {'name': 'nope'}),
          failsWith('not_found'),
        );
        await expectLater(
          call('create_prompt_scheme', {'name': '方案 1'}),
          failsWith('invalid_argument'),
        );
        expect(config.promptSchemes, hasLength(1));
      });

      test('every scheme mutation is refused during generation', () async {
        await call('create_prompt_scheme', {'name': 'b'});
        port.active = true;
        for (final (tool, args) in <(String, Map<String, dynamic>)>[
          ('switch_prompt_scheme', {'index': 0}),
          ('create_prompt_scheme', {'name': 'c'}),
          ('rename_prompt_scheme', {'index': 0, 'new_name': 'd'}),
          ('delete_prompt_scheme', {'index': 0}),
        ]) {
          await expectLater(
            call(tool, args),
            failsWith('generation_in_progress'),
            reason: tool,
          );
        }
        expect(config.currentPromptScheme.name, 'b');
        expect(config.promptSchemes, hasLength(2));
      });

      test('status and prompt tree follow the current scheme', () async {
        await call('create_prompt_scheme', {'name': 'b'});
        await call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_config/comment',
              'value': 'in-scheme-b',
            }
          ],
        });

        final status = await call('get_status');
        expect(status['prompt_scheme'], {'index': 1, 'name': 'b', 'count': 2});
        final tree = await call('get_prompt_tree', {'include_strings': false});
        expect(tree['prompt_scheme']['name'], 'b');
        expect(jsonEncode(tree), contains('in-scheme-b'));

        await call('switch_prompt_scheme', {'index': 0});
        final other = await call('get_prompt_tree', {'include_strings': false});
        expect(jsonEncode(other), isNot(contains('in-scheme-b')));
      });

      test('a non-current scheme can be edited through its pointer', () async {
        await call('create_prompt_scheme', {'name': 'b'});

        await call('set_prompt_node', {
          'node': '/prompt_schemes/0/prompt_config',
          'changes': {'comment': 'edited-first'},
        });
        await call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/0/param_config/steps',
              'value': 11,
            }
          ],
        });

        expect(config.currentPromptScheme.name, 'b');
        final first = config.promptSchemes[0].profile;
        expect(first.rootPromptConfig.comment, 'edited-first');
        expect(first.paramConfig.steps, 11);
        final tree = await call('get_prompt_tree', {
          'root': '/prompt_schemes/0/prompt_config',
          'include_strings': false,
        });
        expect(jsonEncode(tree), contains('edited-first'));
      });

      test('update_config cannot desynchronize the scheme list', () async {
        await call('create_prompt_scheme', {'name': 'b'});
        final before = jsonEncode(config.toJson());
        for (final patch in <Map<String, dynamic>>[
          {'current_prompt_scheme': 0},
          {'prompt_schemes': <dynamic>[]},
        ]) {
          await expectLater(
            call('update_config', {'patch': patch}),
            failsWith('use_scheme_tools'),
          );
        }
        await expectLater(
          call('update_config', {
            'operations': [
              {'op': 'set', 'path': '/prompt_schemes/0/name', 'value': 'x'},
            ],
          }),
          failsWith('use_scheme_tools'),
        );
        await expectLater(
          call('update_config', {
            'operations': [
              {
                'op': 'set',
                'path': '/prompt_schemes/1/prompt_config',
                'value': {}
              },
            ],
          }),
          failsWith('use_scheme_tools'),
        );
        expect(jsonEncode(config.toJson()), before);
      });

      test('importing a legacy document yields one default scheme', () async {
        await call('create_prompt_scheme', {'name': 'b'});
        final exported = (await service.call('export_config', {})).data as Map;
        final legacy = Map<String, dynamic>.from(
          jsonDecode(jsonEncode(exported['config'] ?? exported)) as Map,
        )
          ..remove('prompt_schemes')
          ..remove('current_prompt_scheme');

        await service.call('import_config', {
          'mode': 'replace_current',
          'config': legacy,
        });

        expect(config.promptSchemes.map((s) => s.name), ['方案 1']);

        // T11: import_config (replace_current & save_as_new) unifies fixed missing defaults & preserves explicit 0.
        final baseExport = jsonDecode(
          jsonEncode(exported['config'] ?? exported),
        ) as Map<String, dynamic>;
        Map<String, dynamic> docWithFixedCounts({int? count, int? interval}) {
          final doc = Map<String, dynamic>.from(
            jsonDecode(jsonEncode(baseExport)) as Map<String, dynamic>,
          );
          (doc['settings'] as Map<String, dynamic>)['generation_interval'] = 6;
          doc['prompt_schemes'] = [
            {
              'name': '方案 1',
              'mode': 'random',
              'fixed_profile': {
                'prompt_config': PayloadConfig.fixedPromptConfig('SF').toJson(),
                'negative_prompt_config':
                    PayloadConfig.fixedPromptConfig('SFN', negative: true)
                        .toJson(),
                'character_config': <dynamic>[],
                'param_config': ParamConfig().toJson(),
                if (count != null) 'generation_count': count,
                if (interval != null) 'generation_interval': interval,
              },
            },
          ];
          doc['current_prompt_scheme'] = 0;
          doc['use_imported_fixed'] = false;
          doc['imported_fixed_profile'] = {
            'prompt_config': PayloadConfig.fixedPromptConfig('IF').toJson(),
            'negative_prompt_config':
                PayloadConfig.fixedPromptConfig('IFN', negative: true).toJson(),
            'character_config': <dynamic>[],
            'param_config': ParamConfig().toJson(),
            if (count != null) 'generation_count': count,
            if (interval != null) 'generation_interval': interval,
          };
          return doc;
        }

        // 1. Missing counts on replace_current & save_as_new default to 1 and settings.generationIntervalSec (6).
        await service.call('import_config', {
          'mode': 'replace_current',
          'config': docWithFixedCounts(),
        });
        expect(config.fixedProfile.generationCount, 1);
        expect(config.fixedProfile.generationIntervalSec, 6);
        expect(config.promptSchemes[0].fixedProfile.generationCount, 1);
        expect(config.promptSchemes[0].fixedProfile.generationIntervalSec, 6);

        final savedMissing = await service.call('import_config', {
          'mode': 'save_as_new',
          'title': 'T11 Missing',
          'config': docWithFixedCounts(),
        });
        final savedMissingUuid =
            (savedMissing.data as Map<String, dynamic>)['uuid'] as String;
        final savedMissingDoc = jsonDecode(
          store.saveBox.get('savedConfig-$savedMissingUuid') as String,
        ) as Map<String, dynamic>;
        expect(
          (savedMissingDoc['imported_fixed_profile']
              as Map<String, dynamic>)['generation_count'],
          1,
        );
        expect(
          (savedMissingDoc['imported_fixed_profile']
              as Map<String, dynamic>)['generation_interval'],
          6,
        );

        // 2. Explicit 0 on replace_current & save_as_new preserves 0 cleanly.
        await service.call('import_config', {
          'mode': 'replace_current',
          'config': docWithFixedCounts(count: 0, interval: 0),
        });
        expect(config.fixedProfile.generationCount, 0);
        expect(config.fixedProfile.generationIntervalSec, 0);
        expect(config.promptSchemes[0].fixedProfile.generationCount, 0);
        expect(config.promptSchemes[0].fixedProfile.generationIntervalSec, 0);

        final savedZero = await service.call('import_config', {
          'mode': 'save_as_new',
          'title': 'T11 Zero',
          'config': docWithFixedCounts(count: 0, interval: 0),
        });
        final savedZeroUuid =
            (savedZero.data as Map<String, dynamic>)['uuid'] as String;
        final savedZeroDoc = jsonDecode(
          store.saveBox.get('savedConfig-$savedZeroUuid') as String,
        ) as Map<String, dynamic>;
        expect(
          (savedZeroDoc['imported_fixed_profile']
              as Map<String, dynamic>)['generation_count'],
          0,
        );
        expect(
          (savedZeroDoc['imported_fixed_profile']
              as Map<String, dynamic>)['generation_interval'],
          0,
        );
      });

      test(
          'get_status and list_prompt_schemes expose dual-mode targets, models and pointers',
          () async {
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        final scheme0 = config.promptSchemes[0];
        scheme0.profile.paramConfig.model = 'nai-diffusion-4-5-full';
        scheme0.profile.characterConfigList = [CharacterConfig.fromEmpty()];
        scheme0.fixedProfile.paramConfig.model = 'nai-diffusion-5-full';
        scheme0.fixedProfile.characterConfigList = [
          CharacterConfig.fromEmpty(),
          CharacterConfig.fromEmpty(),
        ];

        final scheme1 = config.promptSchemes[1];
        scheme1.profile.paramConfig.model = 'nai-diffusion-4-full';
        scheme1.profile.characterConfigList = [CharacterConfig.fromEmpty()];
        scheme1.fixedProfile.paramConfig.model = 'nai-diffusion-4-5-curated';
        scheme1.fixedProfile.characterConfigList = [
          CharacterConfig.fromEmpty(),
          CharacterConfig.fromEmpty(),
          CharacterConfig.fromEmpty(),
        ];
        config.setPromptSchemeMode(1, PromptMode.fixed);
        config.fixedProfile.paramConfig.model = 'nai-diffusion-3';
        config.fixedProfile.characterConfigList = [];

        // 1. schemeRandom (scheme 0)
        final randomStatus = await call('get_status');
        expect(randomStatus['prompt_scheme'],
            {'index': 0, 'name': '方案 1', 'count': 2});
        expect(randomStatus['prompt_mode'], 'random');
        expect(randomStatus['using_imported_fixed'], isFalse);
        expect(randomStatus['prompt_scheme_mode'], 'random');
        expect(randomStatus['active_profile_pointer'], '');
        expect(randomStatus['model'], 'nai-diffusion-4-5-full');

        final randomListed = await call('list_prompt_schemes');
        expect(randomListed['using_imported_fixed'], isFalse);
        expect(
            randomListed['imported_fixed_pointer'], '/imported_fixed_profile');
        expect(randomListed['schemes'], [
          {
            'index': 0,
            'name': '方案 1',
            'mode': 'random',
            'current': true,
            'pointer': '',
            'fixed_pointer': '/prompt_schemes/0/fixed_profile',
            'random_model': 'nai-diffusion-4-5-full',
            'fixed_model': 'nai-diffusion-5-full',
            'model': 'nai-diffusion-4-5-full',
            'character_count': 1,
          },
          {
            'index': 1,
            'name': 'b',
            'mode': 'fixed',
            'current': false,
            'pointer': '/prompt_schemes/1',
            'fixed_pointer': '/prompt_schemes/1/fixed_profile',
            'random_model': 'nai-diffusion-4-full',
            'fixed_model': 'nai-diffusion-4-5-curated',
            'model': 'nai-diffusion-4-5-curated',
            'character_count': 3,
          },
        ]);

        // 2. schemeFixed (scheme 1)
        config.selectPromptScheme(1);
        final fixedStatus = await call('get_status');
        expect(fixedStatus['prompt_scheme'],
            {'index': 1, 'name': 'b', 'count': 2});
        expect(fixedStatus['prompt_mode'], 'fixed');
        expect(fixedStatus['using_imported_fixed'], isFalse);
        expect(fixedStatus['prompt_scheme_mode'], 'fixed');
        expect(fixedStatus['active_profile_pointer'],
            '/prompt_schemes/1/fixed_profile');
        expect(fixedStatus['model'], 'nai-diffusion-4-5-curated');

        final fixedListed = await call('list_prompt_schemes');
        expect(fixedListed['using_imported_fixed'], isFalse);
        expect((fixedListed['schemes'] as List)[0]['current'], isFalse);
        expect((fixedListed['schemes'] as List)[1]['current'], isTrue);
        expect((fixedListed['schemes'] as List)[1]['pointer'], '');

        // 3. importedFixed (remembered scheme 1 remains fixed)
        config.activateImportedFixedProfile();
        final importedStatus = await call('get_status');
        expect(importedStatus['prompt_scheme'],
            {'index': 1, 'name': 'b', 'count': 2});
        expect(importedStatus['prompt_mode'], 'fixed');
        expect(importedStatus['using_imported_fixed'], isTrue);
        expect(importedStatus['prompt_scheme_mode'], 'fixed');
        expect(importedStatus['active_profile_pointer'],
            '/imported_fixed_profile');
        expect(importedStatus['model'], 'nai-diffusion-3');

        final importedListed = await call('list_prompt_schemes');
        expect(importedListed['using_imported_fixed'], isTrue);
        expect(importedListed['imported_fixed_pointer'],
            '/imported_fixed_profile');
        expect((importedListed['schemes'] as List)[0]['current'], isFalse);
        expect((importedListed['schemes'] as List)[1]['current'], isFalse);
        expect((importedListed['schemes'] as List)[1]['pointer'], '');
      });

      test(
          'switch_prompt_scheme supports mode and imported_fixed and rejects invalid combinations',
          () async {
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        config.promptSchemes[0].fixedProfile.paramConfig.steps = 12;
        config.promptSchemes[1].fixedProfile.paramConfig.steps = 22;
        config.fixedProfile.paramConfig.steps = 31;

        // Switch to scheme 1 in fixed mode by name.
        final toB = await call('switch_prompt_scheme', {
          'name': 'b',
          'mode': 'fixed',
        });
        expect(toB['current_index'], 1);
        expect(toB['using_imported_fixed'], isFalse);
        expect(toB['prompt_mode'], 'fixed');
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.paramConfig.steps, 22);

        // Switch to imported_fixed: true, preserving scheme 1's remembered fixed mode.
        final toImp =
            await call('switch_prompt_scheme', {'imported_fixed': true});
        expect(toImp['using_imported_fixed'], isTrue);
        expect(toImp['current_index'], 1);
        expect(config.generationTarget, GenerationTarget.importedFixed);
        expect(config.paramConfig.steps, 31);
        expect(config.promptSchemes[1].mode, PromptMode.fixed);

        // Switch back to remembered scheme 1 without mode -> leaves imported_fixed and keeps fixed mode!
        final backToB = await call('switch_prompt_scheme', {'index': 1});
        expect(backToB['using_imported_fixed'], isFalse);
        expect(backToB['current_index'], 1);
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.paramConfig.steps, 22);

        // Switch to scheme 0 in random mode.
        final toA = await call('switch_prompt_scheme', {
          'index': 0,
          'mode': 'random',
        });
        expect(toA['current_index'], 0);
        expect(toA['prompt_mode'], 'random');
        expect(config.generationTarget, GenerationTarget.schemeRandom);

        // Invalid selector / conflicting argument combinations must fail with 400 without mutating state.
        final beforeJson = jsonEncode(config.toJson());
        for (final bad in <Map<String, dynamic>>[
          {'imported_fixed': true, 'index': 0},
          {'imported_fixed': true, 'name': 'b'},
          {'imported_fixed': true, 'mode': 'fixed'},
          {'imported_fixed': 'true'},
          {'imported_fixed': false},
          {'index': 0, 'mode': 'hybrid'},
          {'index': 0, 'mode': 123},
          {},
        ]) {
          await expectLater(
            service.call('switch_prompt_scheme', bad),
            throwsA(
              isA<AgentControlException>()
                  .having((e) => e.code, 'code', 'invalid_argument')
                  .having((e) => e.status, 'status', 400),
            ),
            reason: bad.toString(),
          );
        }
        expect(jsonEncode(config.toJson()), beforeJson);

        // Refused when stopping or busy, not only active.
        for (final flag in ['active', 'stopping', 'busy']) {
          port
            ..active = flag == 'active'
            ..stopping = flag == 'stopping'
            ..busy = flag == 'busy';
          await expectLater(
            call('switch_prompt_scheme', {'imported_fixed': true}),
            failsWith('generation_in_progress'),
            reason: flag,
          );
        }
        port
          ..active = false
          ..stopping = false
          ..busy = false;
      });

      test(
          'create_prompt_scheme defaults activate=true from both scheme and imported_fixed',
          () async {
        // 1. From a user scheme in fixed mode: copies both sides and mode, activates by default.
        config.promptSchemes[0].profile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('R0');
        config.promptSchemes[0].fixedProfile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('F0');
        config.setPromptSchemeMode(0, PromptMode.fixed);

        final fromScheme =
            await call('create_prompt_scheme', {'name': 'SchemeCopy'});
        expect(fromScheme['current_index'], 1);
        expect(fromScheme['using_imported_fixed'], isFalse);
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.currentPromptScheme.name, 'SchemeCopy');
        expect(
            config.currentPromptScheme.profile.rootPromptConfig.strs, ['R0']);
        expect(config.currentPromptScheme.fixedProfile.rootPromptConfig.strs,
            ['F0']);

        // 2. From imported_fixed: copies imported_fixed_profile into fixed_profile, mode=fixed.
        config.fixedProfile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('IMP_PROMPT');
        config.fixedProfile.negativePromptConfig =
            PayloadConfig.fixedPromptConfig('IMP_NEG', negative: true);
        config.fixedProfile.paramConfig
          ..steps = 44
          ..negativePrompt = 'IMP_NEG';
        await call('switch_prompt_scheme', {'imported_fixed': true});

        final inactive = await call('create_prompt_scheme', {
          'name': 'FromImportedInactive',
          'activate': false,
        });
        expect(inactive['using_imported_fixed'], isTrue);
        expect(config.generationTarget, GenerationTarget.importedFixed);
        expect(config.promptSchemes.last.name, 'FromImportedInactive');
        expect(config.promptSchemes.last.mode, PromptMode.fixed);
        expect(config.promptSchemes.last.fixedProfile.rootPromptConfig.strs,
            ['IMP_PROMPT']);
        expect(config.promptSchemes.last.fixedProfile.paramConfig.steps, 44);
        expect(
            config.promptSchemes.last.profile.rootPromptConfig.strs, isEmpty);

        // Default activate=true leaves imported_fixed and activates the new fixed scheme.
        final active =
            await call('create_prompt_scheme', {'name': 'FromImportedActive'});
        expect(active['using_imported_fixed'], isFalse);
        expect(active['current_index'], 3);
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.currentPromptScheme.name, 'FromImportedActive');
        expect(config.currentPromptScheme.mode, PromptMode.fixed);
        expect(config.rootPromptConfig.strs, ['IMP_PROMPT']);
        expect(config.paramConfig.steps, 44);

        final status = await call('get_status');
        expect(status['active_profile_pointer'],
            '/prompt_schemes/3/fixed_profile');

        await expectLater(
          call('create_prompt_scheme', {'name': 'Bad', 'activate': 'false'}),
          failsWith('invalid_argument'),
        );

        await store.flush();
        final persisted = await store.loadSavedConfigFromBox(box);
        expect(persisted['use_imported_fixed'], isFalse);
        expect(persisted['current_prompt_scheme'], 3);
      });

      test(
          'get_prompt_tree lists random, current scheme fixed and imported fixed roots and preserves ambiguous errors',
          () async {
        await call('create_prompt_scheme', {'name': 'b'});
        config.promptSchemes[1].profile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('RAND_B')..comment = 'shared_tag';
        config.promptSchemes[1].fixedProfile
          ..rootPromptConfig = (PayloadConfig.fixedPromptConfig('SCH_B_FIXED')
            ..comment = 'shared_tag')
          ..characterConfigList = [
            CharacterConfig.fromEmpty()
              ..positivePromptConfig =
                  (PayloadConfig.fixedPromptConfig('SCH_CHAR')
                    ..comment = 'scheme_char_node'),
          ];
        config.fixedProfile
          ..rootPromptConfig = (PayloadConfig.fixedPromptConfig('IMP_FIXED')
            ..comment = 'shared_tag')
          ..negativePromptConfig =
              (PayloadConfig.fixedPromptConfig('IMP_NEG', negative: true)
                ..comment = 'imported_only_neg')
          ..characterConfigList = [
            CharacterConfig.fromEmpty()
              ..positivePromptConfig =
                  (PayloadConfig.fixedPromptConfig('IMP_CHAR')
                    ..comment = 'imported_char_node'),
          ];
        config.setPromptSchemeMode(1, PromptMode.fixed);

        final tree = await call('get_prompt_tree', {'include_strings': false});
        expect(tree['using_imported_fixed'], isFalse);
        expect(tree['prompt_scheme_mode'], 'fixed');
        expect(
            tree['active_profile_pointer'], '/prompt_schemes/1/fixed_profile');
        final rootPointers = (tree['roots'] as List)
            .map((entry) => (entry as Map)['pointer'] as String)
            .toList();
        expect(
          rootPointers,
          containsAll([
            '/prompt_config',
            '/negative_prompt_config',
            '/prompt_schemes/1/fixed_profile/prompt_config',
            '/prompt_schemes/1/fixed_profile/negative_prompt_config',
            '/prompt_schemes/1/fixed_profile/character_config/0/positivePromptConfig',
            '/imported_fixed_profile/prompt_config',
            '/imported_fixed_profile/negative_prompt_config',
            '/imported_fixed_profile/character_config/0/positivePromptConfig',
          ]),
        );
        expect(
          rootPointers.any((p) => p.startsWith('/fixed_profile')),
          isFalse,
        );

        // Unique comment path in imported_fixed works directly.
        await call('set_prompt_node', {
          'node': 'imported_only_neg',
          'changes': {'strs': 'IMP_NEG_UPDATED'},
        });
        expect(
            config.fixedProfile.negativePromptConfig.strs, ['IMP_NEG_UPDATED']);

        // Colliding comment path across regions reports all candidate pointers.
        await expectLater(
          call('set_prompt_node', {
            'node': 'shared_tag',
            'changes': {'strs': 'X'},
          }),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'ambiguous')
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('/prompt_config'),
                    contains('/prompt_schemes/1/fixed_profile/prompt_config'),
                    contains('/imported_fixed_profile/prompt_config'),
                  ),
                ),
          ),
        );

        // Disambiguating with explicit pointer edits only that target.
        await call('set_prompt_node', {
          'node': '/prompt_schemes/1/fixed_profile/prompt_config',
          'changes': {'strs': 'SCH_B_FIXED_UPDATED'},
        });
        expect(config.promptSchemes[1].fixedProfile.rootPromptConfig.strs,
            ['SCH_B_FIXED_UPDATED']);
        expect(config.fixedProfile.rootPromptConfig.strs, ['IMP_FIXED']);
        expect(
            config.promptSchemes[1].profile.rootPromptConfig.strs, ['RAND_B']);

        // Legacy /fixed_profile pointer is rejected when on schemeFixed, and redirected otherwise.
        await expectLater(
          call('set_prompt_node', {
            'node': '/fixed_profile/prompt_config',
            'changes': {'strs': 'NOPE'},
          }),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'invalid_edit')
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('/imported_fixed_profile'),
                    contains('/prompt_schemes/1/fixed_profile'),
                  ),
                ),
          ),
        );

        await call('switch_prompt_scheme', {'imported_fixed': true});
        await call('set_prompt_node', {
          'node': '/fixed_profile/prompt_config',
          'changes': {'strs': 'IMP_VIA_LEGACY'},
        });
        expect(config.fixedProfile.rootPromptConfig.strs, ['IMP_VIA_LEGACY']);
        expect(config.promptSchemes[1].fixedProfile.rootPromptConfig.strs,
            ['SCH_B_FIXED_UPDATED']);
      });

      test(
          'update_config enforces scheme guards, translates legacy edits, rejects conflicts and rolls back cleanly',
          () async {
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        config.promptSchemes[0].profile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('A_RAND');
        config.promptSchemes[0].fixedProfile
          ..rootPromptConfig = PayloadConfig.fixedPromptConfig('A_FIXED')
          ..paramConfig.steps = 12
          ..generationCount = 4;
        config.promptSchemes[1].fixedProfile
          ..rootPromptConfig = PayloadConfig.fixedPromptConfig('B_FIXED')
          ..paramConfig.steps = 22;
        config.fixedProfile
          ..rootPromptConfig = PayloadConfig.fixedPromptConfig('IMP')
          ..paramConfig.steps = 31
          ..generationCount = 8;
        await store.saveConfig(config.toJson());
        await store.flush();

        Future<void> expectRejected(
          Map<String, dynamic> args, {
          String? code,
          Matcher? messageMatcher,
        }) async {
          final memBefore = jsonEncode(config.toJson());
          final diskBefore =
              jsonEncode(await store.loadSavedConfigFromBox(box));
          await expectLater(
            service.call('update_config', args),
            throwsA(
              isA<AgentControlException>()
                  .having((e) => e.status, 'status', 400)
                  .having((e) => e.code, 'code', code ?? anything)
                  .having(
                      (e) => e.message, 'message', messageMatcher ?? anything),
            ),
            reason: args.toString(),
          );
          expect(jsonEncode(config.toJson()), memBefore);
          await store.flush();
          expect(
            jsonEncode(await store.loadSavedConfigFromBox(box)),
            diskBefore,
          );
        }

        // 1. _requireSchemesUntouched rejects nulling/removing fixed_profile and destructive array replacements.
        await expectRejected({
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/0/fixed_profile',
              'value': null,
            },
          ],
        }, code: 'use_scheme_tools');
        await expectRejected({
          'operations': [
            {'op': 'remove', 'path': '/prompt_schemes/0/fixed_profile'},
          ],
        }, code: 'use_scheme_tools');
        await expectRejected({
          'operations': [
            {'op': 'remove', 'path': '/prompt_schemes/1/fixed_profile'},
          ],
        }, code: 'use_scheme_tools');
        await expectRejected({
          'operations': [
            {
              'op': 'remove',
              'path': '/prompt_schemes/0/fixed_profile/prompt_config',
            },
          ],
        }, code: 'use_scheme_tools');
        await expectRejected({
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/0/fixed_profile',
              'value': <String, dynamic>{},
            },
          ],
        }, code: 'use_scheme_tools');
        await expectRejected({
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/1/fixed_profile',
              'value': <String, dynamic>{},
            },
          ],
        }, code: 'use_scheme_tools');
        await expectRejected({
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/0/fixed_profile',
              'value': {
                'prompt_config':
                    PayloadConfig.fixedPromptConfig('PARTIAL').toJson(),
              },
            },
          ],
        }, code: 'use_scheme_tools');
        await expectRejected({
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/0',
              'value': {
                'name': '方案 1',
                'mode': 'fixed',
                'fixed_profile': <String, dynamic>{},
              },
            },
          ],
        }, code: 'use_scheme_tools');
        final validScheme0Fixed = deepCopyJson(
          config.promptSchemes[0].fixedProfile.toJson(includeSaved: false),
        );
        final validScheme1 = deepCopyJson(
          config.promptSchemes[1].toJson(current: false),
        ) as Map<String, dynamic>;
        await expectRejected({
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/0',
              'value': {
                'name': '方案 1',
                'mode': 'fixed',
                'fixed_profile': validScheme0Fixed,
              },
            },
          ],
        }, code: 'use_scheme_tools');
        await expectRejected({
          'patch': {
            'prompt_schemes': [
              {'name': '方案 1', 'mode': 'fixed'},
              {'name': 'b'},
            ],
          },
        }, code: 'use_scheme_tools');
        await expectRejected({
          'patch': {
            'prompt_schemes': [
              {
                'name': '方案 1',
                'mode': 'fixed',
                'fixed_profile': <String, dynamic>{},
              },
              validScheme1,
            ],
          },
        }, code: 'use_scheme_tools');
        await expectRejected({
          'patch': {
            'prompt_schemes': [
              {
                'name': '方案 1',
                'fixed_profile': validScheme0Fixed,
              },
              validScheme1,
            ],
          },
        }, code: 'use_scheme_tools');
        await expectRejected({
          'patch': {
            'prompt_schemes': [
              {
                'name': '方案 1',
                'mode': 'fixed',
                'fixed_profile': {
                  'prompt_config': validScheme0Fixed['prompt_config'],
                  'negative_prompt_config':
                      validScheme0Fixed['negative_prompt_config'],
                  'param_config': validScheme0Fixed['param_config'],
                },
              },
              validScheme1,
            ],
          },
        }, code: 'use_scheme_tools');

        // 2. Conflicting mode/profile edits in one call fail cleanly with invalid_edit (400).
        await expectRejected({
          'patch': {'prompt_mode': 'random', 'use_imported_fixed': true},
        }, code: 'invalid_edit');
        await expectRejected({
          'patch': {'prompt_mode': 'random'},
          'operations': [
            {'op': 'set', 'path': '/prompt_schemes/0/mode', 'value': 'fixed'},
          ],
        }, code: 'invalid_edit');
        await expectRejected({
          'patch': {'prompt_mode': 'fixed', 'use_imported_fixed': false},
        }, code: 'invalid_edit');
        await expectRejected({
          'operations': [
            {'op': 'set', 'path': '/prompt_mode', 'value': 'fixed'},
            {'op': 'set', 'path': '/prompt_schemes/0/mode', 'value': 'random'},
          ],
        }, code: 'invalid_edit');
        await expectRejected({
          'patch': {
            'fixed_profile': {
              'param_config': {'steps': 15}
            },
            'imported_fixed_profile': {
              'param_config': {'steps': 25}
            },
          },
        }, code: 'invalid_edit');
        await expectRejected({
          'operations': [
            {
              'op': 'set',
              'path': '/fixed_profile/param_config/steps',
              'value': 15,
            },
            {
              'op': 'set',
              'path': '/imported_fixed_profile/param_config/steps',
              'value': 25,
            },
          ],
        }, code: 'invalid_edit');
        await expectRejected({
          'patch': {'imported_fixed_profile': null},
        }, code: 'invalid_edit');
        await expectRejected({
          'patch': {'use_imported_fixed': null},
        }, code: 'invalid_edit');
        await expectRejected({
          'patch': {'prompt_mode': null},
        }, code: 'invalid_edit');

        // 3. Legacy prompt_mode-only edits translate explicitly without side effects.
        // From schemeRandom -> prompt_mode: 'fixed' activates importedFixed (scheme 0 stays random).
        await call('update_config', {
          'patch': {'prompt_mode': 'fixed'},
        });
        expect(config.generationTarget, GenerationTarget.importedFixed);
        expect(config.promptSchemes[0].mode, PromptMode.random);

        // From importedFixed, legacy /fixed_profile-only edit redirects to imported_fixed_profile.
        await call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/fixed_profile/param_config/steps',
              'value': 39,
            },
          ],
        });
        expect(config.fixedProfile.paramConfig.steps, 39);
        expect(config.promptSchemes[0].fixedProfile.paramConfig.steps, 12);

        // From importedFixed -> prompt_mode: 'random' sets use_imported_fixed=false and scheme mode=random.
        config.setPromptSchemeMode(0, PromptMode.fixed);
        config.activateImportedFixedProfile();
        await call('update_config', {
          'patch': {'prompt_mode': 'random'},
        });
        expect(config.generationTarget, GenerationTarget.schemeRandom);
        expect(config.usingImportedFixedProfile, isFalse);
        expect(config.promptSchemes[0].mode, PromptMode.random);

        // From schemeRandom -> combined legacy prompt_mode: 'fixed' + /fixed_profile edit redirects cleanly.
        await call('update_config', {
          'patch': {
            'prompt_mode': 'fixed',
            'fixed_profile': {
              'param_config': {'steps': 41}
            },
          },
        });
        expect(config.generationTarget, GenerationTarget.importedFixed);
        expect(config.fixedProfile.paramConfig.steps, 41);

        // 4. Direct scheme mode & per-scheme fixed_profile edits, plus schemeFixed /fixed_profile guard.
        await call('update_config', {
          'operations': [
            {'op': 'set', 'path': '/use_imported_fixed', 'value': false},
            {'op': 'set', 'path': '/prompt_schemes/0/mode', 'value': 'fixed'},
            {
              'op': 'set',
              'path': '/prompt_schemes/0/fixed_profile/generation_count',
              'value': 6,
            },
          ],
        });
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.generationCount, 6);
        expect(config.settings.generationCount, 6);

        // On schemeFixed, ambiguous /fixed_profile edit is rejected with clear pointer guidance.
        await expectRejected(
          {
            'operations': [
              {
                'op': 'set',
                'path': '/fixed_profile/param_config/steps',
                'value': 18,
              },
            ],
          },
          code: 'invalid_edit',
          messageMatcher: allOf(
            contains('/imported_fixed_profile'),
            contains('/prompt_schemes/0/fixed_profile'),
          ),
        );

        // Authoritative /imported_fixed_profile edit succeeds even while on schemeFixed!
        await call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/imported_fixed_profile/param_config/steps',
              'value': 47,
            },
          ],
        });
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.fixedProfile.paramConfig.steps, 47);
        expect(config.promptSchemes[0].fixedProfile.paramConfig.steps, 12);

        // Single-scheme destructive prompt_schemes replacement must also be rejected.
        await call('delete_prompt_scheme', {'index': 1});
        await expectRejected({
          'patch': {
            'prompt_schemes': [
              {
                'name': '方案 1',
                'mode': 'fixed',
                'fixed_profile': <String, dynamic>{},
              },
            ],
          },
        }, code: 'use_scheme_tools');

        // Full get_config round-trip editing a single field works on schemeFixed,
        // while all protected credentials and proxy settings stay intact.
        config.settings.apiTokens
            .add(ApiTokenConfig(label: 'extra', token: 'pst-extra'));
        config.settings.parallelApiEnabled = true;
        config.settings.apiBaseUrl = 'https://custom.api.example';
        for (final (protectedKey, value) in const <(String, Object)>[
          ('api_key', 'evil'),
          ('api_tokens', <dynamic>[]),
          ('parallel_api_enabled', false),
          ('api_base_url', 'https://evil.example'),
          ('proxy', 'http://127.0.0.1:9999'),
        ]) {
          await expectLater(
            service.call('update_config', {
              'patch': {
                'settings': {protectedKey: value},
              },
            }),
            throwsA(isA<AgentControlException>()
                .having((e) => e.code, 'code', 'protected_setting')),
            reason: protectedKey,
          );
        }
        // Incremental patch AND JSON Pointer operations on /prompt_schemes/<idx>/...
        // preserve protected credentials/proxy, whereas feeding back a full
        // get_config snapshot (containing prompt_schemes) MUST always reject.
        final fullDoc = Map<String, dynamic>.from(await call('get_config'));
        (fullDoc['param_config'] as Map)['steps'] = 29;
        await expectLater(
          service.call('update_config', {'patch': fullDoc}),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'use_scheme_tools')
                .having((e) => e.status, 'status', 400),
          ),
        );

        await call('update_config', {
          'patch': {
            'param_config': {'steps': 14},
          },
        });
        expect(config.promptSchemes[0].profile.paramConfig.steps, 14);

        await call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/0/fixed_profile/param_config/steps',
              'value': 14,
            },
          ],
        });
        expect(config.promptSchemes[0].fixedProfile.paramConfig.steps, 14);
        expect(config.settings.apiKey, 'pst-secret-token');
        expect(
          config.settings.apiTokens.map((t) => t.token),
          containsAll(['pst-secret-token', 'pst-extra']),
        );
        expect(config.settings.parallelApiEnabled, isTrue);
        expect(config.settings.apiBaseUrl, 'https://custom.api.example');
        expect(config.settings.proxy, 'http://127.0.0.1:7890');
      });

      test(
          'B-03: 6-state prompt_mode translation matrix works from all 3 targets via patch and operations including schemeFixed -> fixed',
          () async {
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        config.promptSchemes[0].profile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('A_RAND');
        config.promptSchemes[0].fixedProfile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('A_FIXED');
        config.fixedProfile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('IMPORTED');

        Future<void> setStartTarget(GenerationTarget target) async {
          switch (target) {
            case GenerationTarget.schemeRandom:
              await call(
                  'switch_prompt_scheme', {'index': 0, 'mode': 'random'});
            case GenerationTarget.schemeFixed:
              await call('switch_prompt_scheme', {'index': 0, 'mode': 'fixed'});
            case GenerationTarget.importedFixed:
              await call('switch_prompt_scheme', {'imported_fixed': true});
          }
        }

        for (final viaOps in [false, true]) {
          for (final startTarget in GenerationTarget.values) {
            for (final requestedMode in ['random', 'fixed']) {
              await setStartTarget(startTarget);
              final args = viaOps
                  ? {
                      'operations': [
                        {
                          'op': 'set',
                          'path': '/prompt_mode',
                          'value': requestedMode,
                        },
                      ],
                    }
                  : {
                      'patch': {'prompt_mode': requestedMode},
                    };
              await call('update_config', args);

              final expectedTarget = requestedMode == 'fixed'
                  ? GenerationTarget.importedFixed
                  : GenerationTarget.schemeRandom;
              final expectedPointer =
                  requestedMode == 'fixed' ? '/imported_fixed_profile' : '';
              expect(
                config.generationTarget,
                expectedTarget,
                reason: '$startTarget + $requestedMode (ops=$viaOps)',
              );
              final status = await call('get_status');
              expect(
                status['active_profile_pointer'],
                expectedPointer,
                reason: '$startTarget + $requestedMode (ops=$viaOps)',
              );
              await store.flush();
              final persisted = await store.loadSavedConfigFromBox(box);
              expect(
                persisted['use_imported_fixed'],
                requestedMode == 'fixed',
                reason: '$startTarget + $requestedMode (ops=$viaOps)',
              );
            }
          }
        }
      });

      test(
          'M-05: scheme tools reject passing both index and name across switch, rename, move, and delete',
          () async {
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        final beforeJson = jsonEncode(config.toJson());
        for (final (tool, args) in <(String, Map<String, dynamic>)>[
          ('switch_prompt_scheme', {'index': 0, 'name': 'b'}),
          ('switch_prompt_scheme', {'index': 0, 'name': '方案 1'}),
          ('rename_prompt_scheme', {'index': 0, 'name': 'b', 'new_name': 'x'}),
          ('move_prompt_scheme', {'index': 0, 'name': 'b', 'to': 1}),
          ('delete_prompt_scheme', {'index': 0, 'name': 'b'}),
        ]) {
          await expectLater(
            service.call(tool, args),
            throwsA(
              isA<AgentControlException>()
                  .having((e) => e.code, 'code', 'invalid_argument')
                  .having((e) => e.status, 'status', 400),
            ),
            reason: '$tool $args',
          );
        }
        expect(jsonEncode(config.toJson()), beforeJson);
      });

      test(
          'M-04: update_config rejects full prompt_schemes array replacements and stale get_config snapshots even with complete valid entries',
          () async {
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        config.promptSchemes[0].fixedProfile.paramConfig.steps = 12;
        config.promptSchemes[1].profile.paramConfig.steps = 20;
        await store.saveConfig(config.toJson());
        await store.flush();

        final snapshot = Map<String, dynamic>.from(await call('get_config'));
        final completeSchemes =
            deepCopyJson(snapshot['prompt_schemes']) as List;

        // 1. JSON Patch operations replacing /prompt_schemes wholesale must be rejected.
        await expectLater(
          service.call('update_config', {
            'operations': [
              {
                'op': 'set',
                'path': '/prompt_schemes',
                'value': completeSchemes
              },
            ],
          }),
          failsWith('use_scheme_tools'),
        );

        // 2. Partial patch carrying prompt_schemes (even complete & valid!) must be rejected.
        final editedSchemes = deepCopyJson(completeSchemes) as List;
        (editedSchemes[1] as Map)['param_config']['steps'] = 99;
        await expectLater(
          service.call('update_config', {
            'patch': {'prompt_schemes': editedSchemes},
          }),
          failsWith('use_scheme_tools'),
        );
        expect(config.promptSchemes[1].profile.paramConfig.steps, 20);

        // 3. R2-B02 5-step regression: even after a newer get_config read (S2),
        // submitting an older get_config snapshot (S1) with modified prompt_schemes
        // via patch MUST reject (use_scheme_tools, 400) and never overwrite B=33!
        final s1 = Map<String, dynamic>.from(await call('get_config'));
        await call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/1/param_config/steps',
              'value': 33,
            },
          ],
        });
        // Client B performs another get_config (would poison an unversioned snapshot cache).
        final s2 = Map<String, dynamic>.from(await call('get_config'));
        expect((s2['prompt_schemes'] as List)[1]['param_config']['steps'], 33);

        await store.flush();
        final diskBefore = jsonEncode(await store.loadSavedConfigFromBox(box));
        (s1['prompt_schemes'] as List)[0]['fixed_profile']['param_config']
            ['steps'] = 18;
        await expectLater(
          service.call('update_config', {'patch': s1}),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'use_scheme_tools')
                .having((e) => e.status, 'status', 400),
          ),
        );
        // Even a fresh get_config snapshot (S2) editing prompt_schemes via patch
        // must be rejected in favor of JSON Pointer operations.
        (s2['prompt_schemes'] as List)[0]['fixed_profile']['param_config']
            ['steps'] = 18;
        await expectLater(
          service.call('update_config', {'patch': s2}),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'use_scheme_tools')
                .having((e) => e.status, 'status', 400),
          ),
        );
        expect(config.promptSchemes[1].profile.paramConfig.steps, 33);
        expect(config.promptSchemes[0].fixedProfile.paramConfig.steps, 12);
        await store.flush();
        expect(
          jsonEncode(await store.loadSavedConfigFromBox(box)),
          diskBefore,
        );
      });

      test(
          'R3-B02: stale full get_config snapshot cannot overwrite concurrent top-level random or imported_fixed_profile edits',
          () async {
        // 1. Client A reads S1 -> Client B updates top-level /param_config/steps = 33
        // -> Client A edits another top-level field in S1 and calls update_config({'patch': S1})
        // -> rejected (use_scheme_tools, 400), memory & Hive keep steps == 33!
        config.paramConfig.steps = 20;
        config.fixedProfile.paramConfig.steps = 21;
        await store.saveConfig(config.toJson());
        await store.flush();

        final s1 = Map<String, dynamic>.from(await call('get_config'));
        await call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/param_config/steps',
              'value': 33,
            },
          ],
        });
        await store.flush();
        final diskAfterB1 = jsonEncode(await store.loadSavedConfigFromBox(box));

        final editedS1Random =
            Map<String, dynamic>.from(deepCopyJson(s1) as Map);
        editedS1Random['generation_count'] = 9;
        await expectLater(
          service.call('update_config', {'patch': editedS1Random}),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'use_scheme_tools')
                .having((e) => e.status, 'status', 400),
          ),
        );
        expect(config.paramConfig.steps, 33);
        expect(config.generationCount, isNot(9));
        await store.flush();
        expect(
          jsonEncode(await store.loadSavedConfigFromBox(box)),
          diskAfterB1,
        );

        // 2. Client A reads S1 -> Client B updates /imported_fixed_profile/param_config/steps = 35
        // -> Client A submits update_config({'patch': S1})
        // -> rejected (use_scheme_tools, 400), memory & Hive keep 35!
        final s1Imported = Map<String, dynamic>.from(await call('get_config'));
        await call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/imported_fixed_profile/param_config/steps',
              'value': 35,
            },
          ],
        });
        await store.flush();
        final diskAfterB2 = jsonEncode(await store.loadSavedConfigFromBox(box));

        final editedS1Imported =
            Map<String, dynamic>.from(deepCopyJson(s1Imported) as Map);
        (editedS1Imported['param_config'] as Map)['scale'] = 6.5;
        await expectLater(
          service.call('update_config', {'patch': editedS1Imported}),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'use_scheme_tools')
                .having((e) => e.status, 'status', 400),
          ),
        );
        expect(config.fixedProfile.paramConfig.steps, 35);
        await store.flush();
        expect(
          jsonEncode(await store.loadSavedConfigFromBox(box)),
          diskAfterB2,
        );
      });

      test(
          'M-03: saveConfig throws roll back cleanly with zero mutation across update_config and all scheme tools',
          () async {
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        await call('switch_prompt_scheme', {'index': 0, 'mode': 'fixed'});
        config.activateBatchTool(
          BatchToolSnapshot.enhance(
            enhanceBatch: const I2iRequestBatch(
              plans: [
                I2iRequestPlan(
                  imageB64: 'aW1hZ2U=',
                  maskB64: null,
                  width: 512,
                  height: 512,
                  strength: 0.5,
                  noise: 0.0,
                  addOriginalImage: false,
                  composite: null,
                  summary: 'Enhance',
                ),
              ],
              serial: true,
              summary: 'Enhance',
            ),
            parameters: config.paramConfig,
            upscale: false,
            outputWidth: 512,
            outputHeight: 512,
          ),
        );
        await store.saveConfig(config.toJson());
        await store.flush();

        final failingStore = _FailingSaveConfigService(
          saveBox: box,
          currentUuid: store.currentUuid,
          configIndex: store.configIndex,
        );
        final failingService = AgentControlService(
          payloadConfig: () => config,
          configService: () => failingStore,
          generation: () => port,
        );

        final memBefore = jsonEncode(config.toJson());
        final diskBefore = jsonEncode(await store.loadSavedConfigFromBox(box));
        final targetBefore = config.generationTarget;
        final batchBefore = config.activeBatchTool;

        for (final (tool, args) in <(String, Map<String, dynamic>)>[
          (
            'update_config',
            {
              'patch': {
                'param_config': {'steps': 49},
              },
            }
          ),
          (
            'set_prompt_node',
            {
              'node': '/imported_fixed_profile/prompt_config',
              'changes': {'strs': 'SHOULD_ROLLBACK'},
            }
          ),
          ('switch_prompt_scheme', {'index': 1, 'mode': 'random'}),
          ('create_prompt_scheme', {'name': 'RollbackScheme'}),
          ('rename_prompt_scheme', {'index': 1, 'new_name': 'RenamedFail'}),
          ('move_prompt_scheme', {'index': 0, 'to': 1}),
          ('delete_prompt_scheme', {'index': 1}),
        ]) {
          await expectLater(
            failingService.call(tool, args),
            throwsA(isA<StateError>()),
            reason: tool,
          );
          expect(jsonEncode(config.toJson()), memBefore, reason: tool);
          expect(
            jsonEncode(await store.loadSavedConfigFromBox(box)),
            diskBefore,
            reason: tool,
          );
          expect(config.generationTarget, targetBefore, reason: tool);
          expect(config.activeBatchTool, same(batchBefore), reason: tool);
        }

        // Restore state check: deactivating batch tool still returns to schemeFixed A!
        config.deactivateBatchTool();
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.currentPromptSchemeIndex, 0);
      });

      test(
          'M-06 & M-02: update_config/set_prompt_node preserve batch tools & restore state, and generation is locked while saveConfig is in flight',
          () async {
        await GetIt.I.reset();
        addTearDown(GetIt.I.reset);
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        config.promptSchemes[0].fixedProfile.rootPromptConfig =
            PayloadConfig.fixedPromptConfig('A_FIXED_KEEP');
        config.setPromptSchemeMode(0, PromptMode.fixed);
        config.activateBatchTool(
          BatchToolSnapshot.enhance(
            enhanceBatch: const I2iRequestBatch(
              plans: [
                I2iRequestPlan(
                  imageB64: 'aW1hZ2U=',
                  maskB64: null,
                  width: 512,
                  height: 512,
                  strength: 0.5,
                  noise: 0.0,
                  addOriginalImage: false,
                  composite: null,
                  summary: 'Enhance',
                ),
              ],
              serial: true,
              summary: 'Enhance',
            ),
            parameters: config.paramConfig,
            upscale: false,
            outputWidth: 512,
            outputHeight: 512,
          ),
        );
        config.directorBatchTool = BatchToolSnapshot.director(
          payload: const {'req_type': 'lineart'},
          label: 'Director',
          outputWidth: 512,
          outputHeight: 512,
        );

        final status = CommandStatus();
        GetIt.I.registerSingleton<PayloadConfig>(config);
        GetIt.I.registerSingleton<CommandStatus>(status);
        final api = _StubNoopApiService();
        final genVm = GenerationPageViewmodel(
          apiService: api,
          preparationFeedbackBarrier: () async {},
        );
        addTearDown(genVm.dispose);
        config.settings.debugApiEnabled = true;

        final saveStarted = Completer<void>();
        final saveGate = Completer<void>();
        final pausedStore = _PausedSaveConfigService(
          saveBox: box,
          currentUuid: store.currentUuid,
          configIndex: store.configIndex,
          onSaveStart: () {
            if (!saveStarted.isCompleted) saveStarted.complete();
          },
          gate: saveGate,
        );
        final lockedService = AgentControlService(
          payloadConfig: () => config,
          configService: () => pausedStore,
          generation: () => ViewmodelGenerationPort(genVm, status),
        );

        // Start update_config editing inactive scheme B while Enhance batch tool is active.
        final pendingUpdate = lockedService.call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/prompt_schemes/1/param_config/steps',
              'value': 42,
            },
          ],
        });
        await saveStarted.future;

        // While saveConfig is in flight, UI/VM generation & tool changes MUST be blocked!
        expect(status.isMutatingConfig.value, isTrue);
        expect(
            isGenerationBusy(commandStatus: status, generation: genVm), isTrue);
        expect(genVm.canChangeBatchTool, isFalse);
        genVm.startGeneration();
        expect(status.isGenerationActive.value, isFalse);
        expect(api.calls, 0);

        // Complete save -> update finishes and preserves activeBatchTool, directorBatchTool, and restore state!
        saveGate.complete();
        await pendingUpdate;
        expect(status.isMutatingConfig.value, isFalse);
        expect(config.promptSchemes[1].profile.paramConfig.steps, 42);
        expect(config.batchToolKind, BatchToolKind.enhance);
        expect(config.enhanceBatchTool, isNotNull);
        expect(config.directorBatchTool, isNotNull);

        // Deactivating batch tool still restores schemeFixed A!
        config.deactivateBatchTool();
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.currentPromptSchemeIndex, 0);
        expect(config.rootPromptConfig.strs, ['A_FIXED_KEEP']);

        // M-06 extra: set_prompt_node preserves active batch tool & restore state;
        // clearing use_imported_fixed: false turns off active batchToolKind cleanly.
        config.activateBatchTool(
          BatchToolSnapshot.enhance(
            enhanceBatch: const I2iRequestBatch(
              plans: [
                I2iRequestPlan(
                  imageB64: 'aW1hZ2U=',
                  maskB64: null,
                  width: 512,
                  height: 512,
                  strength: 0.5,
                  noise: 0.0,
                  addOriginalImage: false,
                  composite: null,
                  summary: 'Enhance',
                ),
              ],
              serial: true,
              summary: 'Enhance',
            ),
            parameters: config.paramConfig,
            upscale: false,
            outputWidth: 512,
            outputHeight: 512,
          ),
        );
        expect(config.batchToolKind, BatchToolKind.enhance);
        expect(config.generationTarget, GenerationTarget.importedFixed);
        await lockedService.call('set_prompt_node', {
          'node': '/prompt_schemes/1/prompt_config',
          'changes': {
            'strs': ['B_RANDOM_EDITED_DURING_ENHANCE'],
          },
        });
        expect(config.batchToolKind, BatchToolKind.enhance);
        expect(config.enhanceBatchTool, isNotNull);
        expect(config.directorBatchTool, isNotNull);

        await lockedService.call('update_config', {
          'patch': {'use_imported_fixed': false},
        });
        expect(config.batchToolKind, isNull);
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.enhanceBatchTool, isNotNull);
        expect(config.directorBatchTool, isNotNull);
      });

      test(
          'R2-B03: legacy /fixed_profile edits preserve imported_fixed_profile saved_config templates across operations, patch, Hive restart, and full-doc round-trip',
          () async {
        final tmpl = PromptConfig(
          comment: 'tmpl',
          selectionMethod: 'single_sequential',
          shuffled: false,
          strs: ['KEEP_TEMPLATE_1', 'KEEP_TEMPLATE_2'],
          prompts: [],
        );
        config.fixedProfile
          ..rootPromptConfig = PayloadConfig.fixedPromptConfig('IMP __tmpl__')
          ..savedPromptConfigList = [tmpl]
          ..paramConfig.steps = 20;
        await store.saveConfig(config.toJson());
        await store.flush();

        var stepCounter = 30;
        for (final target in [
          GenerationTarget.schemeRandom,
          GenerationTarget.importedFixed,
        ]) {
          for (final viaOps in [false, true]) {
            if (target == GenerationTarget.schemeRandom) {
              await call(
                  'switch_prompt_scheme', {'index': 0, 'mode': 'random'});
            } else {
              await call('switch_prompt_scheme', {'imported_fixed': true});
            }
            final targetSteps = stepCounter++;
            final args = viaOps
                ? {
                    'operations': [
                      {
                        'op': 'set',
                        'path': '/fixed_profile/param_config/steps',
                        'value': targetSteps,
                      },
                    ],
                  }
                : {
                    'patch': {
                      'fixed_profile': {
                        'param_config': {'steps': targetSteps},
                      },
                    },
                  };
            await call('update_config', args);
            expect(
              config.fixedProfile.paramConfig.steps,
              targetSteps,
              reason: '$target ops=$viaOps',
            );
            expect(
              config.fixedProfile.savedPromptConfigList
                  .map((p) => p.toJson())
                  .toList(),
              [tmpl.toJson()],
              reason: '$target ops=$viaOps',
            );

            // Real Hive close & reopen verifies disk persistence.
            await store.flush();
            await Hive.close();
            Hive.init(directory.path);
            box = await Hive.openBox<dynamic>('savedBox');
            store = ConfigService();
            final reloadedJson = await store.loadSavedConfigFromBox(box);
            config = PayloadConfig.fromJson(reloadedJson);
            config.settings.updatePrimaryApiKey('pst-secret-token');
            config.settings.proxy = 'http://127.0.0.1:7890';
            expect(
              config.fixedProfile.paramConfig.steps,
              targetSteps,
              reason: 'reloaded $target ops=$viaOps',
            );
            expect(
              config.fixedProfile.savedPromptConfigList
                  .map((p) => p.toJson())
                  .toList(),
              [tmpl.toJson()],
              reason: 'reloaded $target ops=$viaOps',
            );
          }
        }

        // Incremental patch on imported_fixed_profile preserves saved_config
        // templates, while full-doc get_config round-trip is always rejected.
        await call('update_config', {
          'patch': {
            'imported_fixed_profile': {
              'param_config': {'steps': 14},
            },
          },
        });
        expect(config.fixedProfile.paramConfig.steps, 14);
        expect(
          config.fixedProfile.savedPromptConfigList
              .map((p) => p.toJson())
              .toList(),
          [tmpl.toJson()],
        );

        final fullDoc = Map<String, dynamic>.from(await call('get_config'));
        (fullDoc['param_config'] as Map)['steps'] = 27;
        await expectLater(
          service.call('update_config', {'patch': fullDoc}),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'use_scheme_tools')
                .having((e) => e.status, 'status', 400),
          ),
        );

        // schemeFixed still rejects ambiguous /fixed_profile edits.
        await call('switch_prompt_scheme', {'index': 0, 'mode': 'fixed'});
        await expectLater(
          service.call('update_config', {
            'operations': [
              {
                'op': 'set',
                'path': '/fixed_profile/param_config/steps',
                'value': 45,
              },
            ],
          }),
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'invalid_edit')
                .having((e) => e.status, 'status', 400),
          ),
        );
      });

      test(
          'R2-M02: paused saveConfig rejects intra-object content edits and UUID switches with 409 without overwriting memory or Hive',
          () async {
        await call('create_prompt_scheme', {'name': 'b', 'activate': false});
        final startUuid = store.currentUuid;
        config.paramConfig.steps = 15;
        await store.saveConfig(config.toJson());
        await store.flush();

        // Prepare a second saved UUID for the UUID switch race case.
        final otherRes = await call('save_config_as', {'title': 'OtherConfig'});
        final otherUuid = otherRes['uuid'] as String;
        final otherDiskBefore = box.get('savedConfig-$otherUuid') as String;

        // 1. Intra-object content change (same _config & same currentUuid) during paused update_config.
        var saveStarted = Completer<void>();
        var saveGate = Completer<void>();
        var pausedStore = _PausedSaveConfigService(
          saveBox: box,
          currentUuid: startUuid,
          configIndex: store.configIndex,
          onSaveStart: () {
            if (!saveStarted.isCompleted) saveStarted.complete();
          },
          gate: saveGate,
        );
        var racingService = AgentControlService(
          payloadConfig: () => config,
          configService: () => pausedStore,
          generation: () => port,
        );

        final pendingUpdate = racingService.call('update_config', {
          'patch': {
            'param_config': {'steps': 19},
          },
        });
        await saveStarted.future;

        // Simulate concurrent intra-object edit (and save to Hive) while save is paused.
        config.paramConfig.steps = 42;
        await store.saveConfig(config.toJson());
        await store.flush();
        final diskWith42 = box.get('savedConfig-$startUuid') as String;

        saveGate.complete();
        await expectLater(
          pendingUpdate,
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'config_changed')
                .having((e) => e.status, 'status', 409),
          ),
        );
        await pausedStore.flush();
        expect(config.paramConfig.steps, 42);
        expect(box.get('savedConfig-$startUuid'), diskWith42);
        expect(
          (json.decode(box.get('savedConfig-$startUuid') as String)
              as Map)['param_config']['steps'],
          42,
        );

        // 2. Intra-object content change during paused scheme tool (rename_prompt_scheme).
        saveStarted = Completer<void>();
        saveGate = Completer<void>();
        pausedStore = _PausedSaveConfigService(
          saveBox: box,
          currentUuid: startUuid,
          configIndex: store.configIndex,
          onSaveStart: () {
            if (!saveStarted.isCompleted) saveStarted.complete();
          },
          gate: saveGate,
        );
        racingService = AgentControlService(
          payloadConfig: () => config,
          configService: () => pausedStore,
          generation: () => port,
        );

        final pendingRename = racingService.call('rename_prompt_scheme', {
          'index': 1,
          'new_name': 'ShouldRejectRename',
        });
        await saveStarted.future;
        config.paramConfig.steps = 44;
        await store.saveConfig(config.toJson());
        await store.flush();

        saveGate.complete();
        await expectLater(
          pendingRename,
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'config_changed')
                .having((e) => e.status, 'status', 409),
          ),
        );
        await pausedStore.flush();
        expect(config.paramConfig.steps, 44);
        expect(config.promptSchemes[1].name, 'b');
        expect(
          (json.decode(box.get('savedConfig-$startUuid') as String)
              as Map)['param_config']['steps'],
          44,
        );

        // 3. UUID switch during pause: neither startUuid nor otherUuid gets overwritten!
        final startDiskBeforeUuidRace =
            box.get('savedConfig-$startUuid') as String;
        saveStarted = Completer<void>();
        saveGate = Completer<void>();
        pausedStore = _PausedSaveConfigService(
          saveBox: box,
          currentUuid: startUuid,
          configIndex: store.configIndex,
          onSaveStart: () {
            if (!saveStarted.isCompleted) saveStarted.complete();
          },
          gate: saveGate,
        );
        racingService = AgentControlService(
          payloadConfig: () => config,
          configService: () => pausedStore,
          generation: () => port,
        );

        final pendingUuidRace = racingService.call('update_config', {
          'patch': {
            'param_config': {'steps': 77},
          },
        });
        await saveStarted.future;
        pausedStore.currentUuid = otherUuid;
        saveGate.complete();
        await expectLater(
          pendingUuidRace,
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'config_changed')
                .having((e) => e.status, 'status', 409),
          ),
        );
        await pausedStore.flush();
        expect(box.get('savedConfig-$startUuid'), startDiskBeforeUuidRace);
        expect(box.get('savedConfig-$otherUuid'), otherDiskBefore);
      });

      test(
          'R3-M01: mid-putAll mutation rolls back to current config (and restores on UUID switch), while rollback failure surfaces instead of false 409',
          () async {
        final startUuid = store.currentUuid;
        config.paramConfig.steps = 15;
        await store.saveConfig(config.toJson());
        await store.flush();

        final otherRes = await call('save_config_as', {'title': 'OtherM01'});
        final otherUuid = otherRes['uuid'] as String;
        final otherDiskBefore = box.get('savedConfig-$otherUuid') as String;

        // 1. Pause INSIDE Hive putAll after pre-write isFresh() already passed;
        // mutate config.paramConfig.steps = 77, resume putAll (so candidate 19
        // actually hits disk before rollback restores 77).
        var putAllPaused = Completer<void>();
        var putAllGate = Completer<void>();
        var wrappedBox = _PausingPutAllBox(
          box,
          pauseOnCall: 1,
          onPaused: () {
            if (!putAllPaused.isCompleted) putAllPaused.complete();
          },
          gate: putAllGate,
        );
        var racingStore = ConfigService()
          ..saveBox = wrappedBox
          ..currentUuid = startUuid
          ..configIndex = Map<String, SavedConfigInfo>.from(store.configIndex);
        var racingService = AgentControlService(
          payloadConfig: () => config,
          configService: () => racingStore,
          generation: () => port,
        );

        final pendingRollback = racingService.call('update_config', {
          'patch': {
            'param_config': {'steps': 19},
          },
        });
        await putAllPaused.future;
        config.paramConfig.steps = 77;
        putAllGate.complete();

        await expectLater(
          pendingRollback,
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'config_changed')
                .having((e) => e.status, 'status', 409),
          ),
        );
        await racingStore.flush();
        expect(wrappedBox.putAllCalls, 2);
        expect(config.paramConfig.steps, 77);
        expect(
          (json.decode(box.get('savedConfig-$startUuid') as String)
              as Map)['param_config']['steps'],
          77,
        );

        // Cold Hive close & reopen reloads 77!
        await Hive.close();
        Hive.init(directory.path);
        box = await Hive.openBox<dynamic>('savedBox');
        store = ConfigService();
        final coldJson = await store.loadSavedConfigFromBox(box);
        config = PayloadConfig.fromJson(coldJson);
        config.settings.updatePrimaryApiKey('pst-secret-token');
        config.settings.proxy = 'http://127.0.0.1:7890';
        expect(config.paramConfig.steps, 77);
        expect(store.currentUuid, startUuid);

        // 2. UUID switch inside putAll restores the original Hive entry for startUuid.
        final startDiskBeforeUuidSwitch =
            box.get('savedConfig-$startUuid') as String;
        putAllPaused = Completer<void>();
        putAllGate = Completer<void>();
        wrappedBox = _PausingPutAllBox(
          box,
          pauseOnCall: 1,
          onPaused: () {
            if (!putAllPaused.isCompleted) putAllPaused.complete();
          },
          gate: putAllGate,
        );
        racingStore = ConfigService()
          ..saveBox = wrappedBox
          ..currentUuid = startUuid
          ..configIndex = Map<String, SavedConfigInfo>.from(store.configIndex);
        racingService = AgentControlService(
          payloadConfig: () => config,
          configService: () => racingStore,
          generation: () => port,
        );

        final pendingUuidSwitch = racingService.call('update_config', {
          'patch': {
            'param_config': {'steps': 19},
          },
        });
        await putAllPaused.future;
        racingStore.currentUuid = otherUuid;
        putAllGate.complete();

        await expectLater(
          pendingUuidSwitch,
          throwsA(
            isA<AgentControlException>()
                .having((e) => e.code, 'code', 'config_changed')
                .having((e) => e.status, 'status', 409),
          ),
        );
        await racingStore.flush();
        expect(box.get('savedConfig-$startUuid'), startDiskBeforeUuidSwitch);
        expect(box.get('savedConfig-$otherUuid'), otherDiskBefore);

        // 3. Same mid-putAll mutation where compensation rollback putAll THROWS:
        // caller MUST NOT get false config_changed (409); gets StateError,
        // memory keeps 77, and flush() surfaces the persistence error!
        putAllPaused = Completer<void>();
        putAllGate = Completer<void>();
        wrappedBox = _PausingPutAllBox(
          box,
          pauseOnCall: 1,
          failOnCall: 2,
          onPaused: () {
            if (!putAllPaused.isCompleted) putAllPaused.complete();
          },
          gate: putAllGate,
        );
        racingStore = ConfigService()
          ..saveBox = wrappedBox
          ..currentUuid = startUuid
          ..configIndex = Map<String, SavedConfigInfo>.from(store.configIndex);
        racingService = AgentControlService(
          payloadConfig: () => config,
          configService: () => racingStore,
          generation: () => port,
        );

        final pendingFailRollback = racingService.call('update_config', {
          'patch': {
            'param_config': {'steps': 19},
          },
        });
        await putAllPaused.future;
        config.paramConfig.steps = 88;
        putAllGate.complete();

        await expectLater(
          pendingFailRollback,
          throwsA(isA<StateError>()),
        );
        expect(config.paramConfig.steps, 88);
        await expectLater(racingStore.flush(), throwsA(isA<StateError>()));
        // Reset config back to 77 on disk so tearDown flush stays clean.
        config.paramConfig.steps = 77;
        await store.saveConfig(config.toJson());
        await store.flush();

        // 4. Lock entry safety: beginConfigMutation() throwing must not leak
        // _mutatingConfigDepth and block subsequent start_generation.
        final flakyPort = _ThrowingEntryGenerationPort();
        config.settings.debugApiEnabled = true;
        final flakyService = AgentControlService(
          payloadConfig: () => config,
          configService: () => store,
          generation: () => flakyPort,
        );
        await expectLater(
          flakyService.call('update_config', {
            'patch': {
              'param_config': {'steps': 25},
            },
          }),
          throwsA(isA<StateError>()),
        );
        flakyPort.throwOnEntry = false;
        final startRes = await flakyService.call('start_generation', {});
        expect(startRes.data, containsPair('started', true));
        expect(flakyPort.mutationDepth, 0);
        flakyPort.stop();
      });

      test(
          'R2-M03: start_generation(count) rolls back cleanly on save failure in both 1->0 and 0->1 directions without starting or leaking locks',
          () async {
        config.settings.debugApiEnabled = true;

        for (final (initialCount, requestedCount) in const [(1, 0), (0, 1)]) {
          config.generationCount = initialCount;
          await store.saveConfig(config.toJson());
          await store.flush();
          final memBefore = jsonEncode(config.toJson());
          final diskBefore =
              jsonEncode(await store.loadSavedConfigFromBox(box));
          port.startCalls = 0;

          final failingStore = _FailingSaveConfigService(
            saveBox: box,
            currentUuid: store.currentUuid,
            configIndex: store.configIndex,
          );
          final failingService = AgentControlService(
            payloadConfig: () => config,
            configService: () => failingStore,
            generation: () => port,
          );

          await expectLater(
            failingService.call('start_generation', {'count': requestedCount}),
            throwsA(isA<StateError>()),
            reason: '$initialCount -> $requestedCount',
          );
          expect(
            config.generationCount,
            initialCount,
            reason: '$initialCount -> $requestedCount',
          );
          expect(
            config.settings.generationCount,
            initialCount,
            reason: '$initialCount -> $requestedCount',
          );
          expect(
            jsonEncode(config.toJson()),
            memBefore,
            reason: '$initialCount -> $requestedCount',
          );
          expect(
            jsonEncode(await store.loadSavedConfigFromBox(box)),
            diskBefore,
            reason: '$initialCount -> $requestedCount',
          );
          expect(port.startCalls, 0);
          expect(port.isActive, isFalse);
          expect(port.mutationDepth, 0);

          // Subsequent config edit works (locks were released cleanly).
          await service.call('update_config', {
            'patch': {
              'param_config': {'steps': 25 + initialCount},
            },
          });
          expect(config.paramConfig.steps, 25 + initialCount);
        }
      });

      test(
          'save_output_to_local defaults to false, forwards to generation port, and wait settles immediately on notSaved',
          () async {
        var saveOutputEnabled = false;
        final configuredService = AgentControlService(
          payloadConfig: () => config,
          configService: () => store,
          generation: () => port,
          saveOutputToLocal: () => saveOutputEnabled,
          pollInterval: const Duration(milliseconds: 5),
        );

        final statusOff =
            (await configuredService.call('get_status', {})).data as Map;
        expect(statusOff['save_output_to_local'], isFalse);

        final pngBytes = _png(64, 32);
        final identity = Object();
        port.onStart = () {
          Timer(const Duration(milliseconds: 10), () {
            port.finishWith(AgentResultView(
              identity: identity,
              status: 'succeeded',
              title: 'memory-only.png',
              info: '',
              imageBytes: pngBytes,
              currentFilePath: null,
              savedFilePaths: const [],
              storageStatus: 'notSaved',
              isStorageTerminal: true,
            ));
          });
        };

        final watch = Stopwatch()..start();
        final startedOff = await configuredService.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
        watch.stop();
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
        expect(port.lastSaveToLocalOutput, isFalse);
        final offData = startedOff.data as Map;
        expect(offData['save_output_to_local'], isFalse);
        final offResults = offData['results'] as List;
        expect(offResults, hasLength(1));
        final firstResult = offResults.single as Map;
        expect(firstResult['has_image'], isTrue);
        expect(firstResult['storage_status'], 'notSaved');
        expect(firstResult.containsKey('file_path'), isFalse);
        expect(firstResult.containsKey('saved_file_paths'), isFalse);

        final preview = await configuredService.call('get_result_image', {
          'id': firstResult['id'],
        });
        expect(preview.images.single.mimeType, 'image/jpeg');
        final full = await configuredService.call('get_result_image', {
          'id': firstResult['id'],
          'size': 'full',
        });
        expect(full.images.single.mimeType, 'image/png');
        expect(full.images.single.bytes, pngBytes);

        saveOutputEnabled = true;
        final statusOn =
            (await configuredService.call('get_status', {})).data as Map;
        expect(statusOn['save_output_to_local'], isTrue);

        final secondIdentity = Object();
        port.onStart = () {
          Timer(const Duration(milliseconds: 10), () {
            port.finishWith(_result(secondIdentity, bytes: pngBytes));
          });
        };
        final startedOn = await configuredService.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
        expect(port.lastSaveToLocalOutput, isTrue);
        expect((startedOn.data as Map)['save_output_to_local'], isTrue);
      });

      test(
          'L-02: _waitUntilIdle relies on AgentResultView.isStorageTerminal as single authority while remaining compatible with legacy fakes',
          () async {
        final configuredService = AgentControlService(
          payloadConfig: () => config,
          configService: () => store,
          generation: () => port,
          saveOutputToLocal: () => false,
          pollInterval: const Duration(milliseconds: 5),
        );

        final terminalId = Object();
        port.onStart = () {
          // Even with an unrecognized storageStatus and no file_path,
          // isStorageTerminal: true settles immediately.
          Timer(const Duration(milliseconds: 10), () {
            port.finishWith(AgentResultView(
              identity: terminalId,
              status: 'succeeded',
              title: 'terminal.png',
              info: '',
              imageBytes: _png(16, 16),
              currentFilePath: null,
              storageStatus: 'customTerminal',
              isStorageTerminal: true,
            ));
          });
        };
        final watch = Stopwatch()..start();
        final immediate = await configuredService.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
        watch.stop();
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
        expect(
          ((immediate.data as Map)['results'] as List).single['storage_status'],
          'customTerminal',
        );

        // When isStorageTerminal is false and storageStatus is pending, wait blocks
        // until isStorageTerminal flips to true.
        final pendingId = Object();
        port.onStart = () {
          Timer(const Duration(milliseconds: 10), () {
            port.finishWith(AgentResultView(
              identity: pendingId,
              status: 'succeeded',
              title: 'pending.png',
              info: '',
              imageBytes: _png(16, 16),
              currentFilePath: null,
              storageStatus: 'encoding',
              isStorageTerminal: false,
            ));
          });
          Timer(const Duration(milliseconds: 50), () {
            final idx = port.views.indexWhere((v) => v.identity == pendingId);
            port.views[idx] = AgentResultView(
              identity: pendingId,
              status: 'succeeded',
              title: 'pending.png',
              info: '',
              imageBytes: _png(16, 16),
              currentFilePath: '/tmp/pending.jpg',
              savedFilePaths: const ['/tmp/pending.jpg'],
              storageStatus: 'jpegSaved',
              isStorageTerminal: true,
            );
          });
        };
        final settled = await configuredService.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
        expect(
          ((settled.data as Map)['results'] as List).single['file_path'],
          '/tmp/pending.jpg',
        );
      });

      test(
          'L-02 / AC-14: memory-only agent run adds zero storage or JPEG jobs while pre-existing manual JPEG queue finishes intact',
          () async {
        await GetIt.I.reset();
        addTearDown(GetIt.I.reset);
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final prefs = HiveAgentControlPreferences(box);
        final sessionRoot =
            await Directory.systemTemp.createTemp('casrand-ac14-sessions-');
        final sessionDir = Directory(
            '${sessionRoot.path}${Platform.pathSeparator}session-ac14-manual');
        final outputDir =
            await Directory.systemTemp.createTemp('casrand-ac14-output-');
        addTearDown(() async {
          if (await sessionRoot.exists()) {
            await sessionRoot.delete(recursive: true);
          }
          if (await outputDir.exists()) {
            await outputDir.delete(recursive: true);
          }
        });

        final samplePng = _png(64, 64);
        final archive = Archive()
          ..addFile(ArchiveFile('image_0.png', samplePng.length, samplePng));
        final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);

        final files = _RecordingAgentFileService();
        final jpegEncoder = _ControllableJpegEncoder();
        final storage = GeneratedImageStorageService(
          desktopJpegSupported: true,
          jpegEncoder: jpegEncoder,
          fileService: files,
          sessionRootDirectoryProvider: () async => sessionRoot,
          sessionDirectoryProvider: () async => sessionDir,
        );
        final status = CommandStatus();
        GetIt.I.registerSingleton<PayloadConfig>(config);
        GetIt.I.registerSingleton<CommandStatus>(status);

        final genVm = GenerationPageViewmodel(
          apiService: _StubZipApiService(zipBytes),
          accountService: _NoopAccountService(),
          fileService: files,
          generatedImageStorage: storage,
          preparationFeedbackBarrier: () async {},
        );
        addTearDown(genVm.dispose);

        config.generationCount = 1;
        config.generationIntervalSec = 0;
        config.settings
          ..debugApiEnabled = true
          ..outputFolderPath = outputDir.path
          ..imageSaveFormat = GeneratedImageSaveFormat.jpegWithMetadata;

        late final AgentControlController controller;
        controller = AgentControlController(
          preferences: prefs,
          appVersion: '1.0.7',
          preferredPort: 0,
          discoveryDirectory: () async => directory,
          service: (_) => AgentControlService(
            payloadConfig: () => config,
            configService: () => store,
            generation: () => ViewmodelGenerationPort(genVm, status),
            saveOutputToLocal: () => controller.saveOutputToLocal,
            pollInterval: const Duration(milliseconds: 5),
          ),
        );
        addTearDown(controller.dispose);

        // Start a manual generation and wait for generation to complete while
        // its JPEG encoder job stays paused in-flight.
        genVm.startGeneration();
        while (status.isGenerationActive.value ||
            status.isStopping.value ||
            jpegEncoder.calls.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(jpegEncoder.calls, hasLength(1));
        expect(storage.hasPendingWork, isTrue);
        expect(storage.pendingJobCount, 1);
        final manualCommand = genVm.commandList.single;

        // Now run memory-only Agent generation while manual JPEG is still queued.
        final watch = Stopwatch()..start();
        final agentRun = await controller.service.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
        watch.stop();
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
        final agentResults = (agentRun.data as Map)['results'] as List;
        expect(agentResults, hasLength(1));
        expect(agentResults.single['storage_status'], 'notSaved');
        expect(agentResults.single.containsKey('file_path'), isFalse);

        // Zero new JPEG jobs were created; pre-existing manual queue is intact.
        expect(jpegEncoder.calls, hasLength(1));
        expect(storage.pendingJobCount, 1);
        expect(await outputDir.list().toList(), isEmpty);

        // Complete the manual JPEG job and close storage cleanly.
        jpegEncoder.calls.single.complete(GeneratedImageJpegEncodingResult(
          status: GeneratedImageJpegEncodingStatus.encoded,
          jpegBytes: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]),
          width: 64,
          height: 64,
          hasTransparency: false,
          metadataJson: null,
        ));
        await storage.close();
        expect(storage.hasPendingWork, isFalse);
        expect(
          manualCommand.value.imageArtifact?.status,
          GeneratedImageStorageStatus.jpegSaved,
        );
        final outputFiles = await outputDir.list().toList();
        expect(outputFiles, hasLength(1));
        expect(outputFiles.single.path, endsWith('.jpg'));
      });

      test(
          'end-to-end: memory-only agent run writes zero local files while preserving get_result_image and leaving manual generation unaffected',
          () async {
        await GetIt.I.reset();
        addTearDown(GetIt.I.reset);
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final prefs = HiveAgentControlPreferences(box);
        expect(prefs.saveOutputToLocal, isFalse);
        expect(HiveAgentControlPreferences(box).saveOutputToLocal, isFalse);

        final sessionRoot =
            await Directory.systemTemp.createTemp('casrand-e2e-sessions-');
        final sessionDir = Directory(
            '${sessionRoot.path}${Platform.pathSeparator}session-should-not-exist');
        final outputDir =
            await Directory.systemTemp.createTemp('casrand-e2e-output-');
        addTearDown(() async {
          if (await sessionRoot.exists()) {
            await sessionRoot.delete(recursive: true);
          }
          if (await outputDir.exists()) {
            await outputDir.delete(recursive: true);
          }
        });

        final samplePng = _png(32, 32);
        final archive = Archive()
          ..addFile(ArchiveFile('image_0.png', samplePng.length, samplePng));
        final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);

        final files = _RecordingAgentFileService();
        final jpegEncoder = _CountingJpegEncoder();
        final storage = GeneratedImageStorageService(
          desktopJpegSupported: true,
          jpegEncoder: jpegEncoder,
          fileService: files,
          sessionRootDirectoryProvider: () async => sessionRoot,
          sessionDirectoryProvider: () async => sessionDir,
        );
        final status = CommandStatus();
        GetIt.I.registerSingleton<PayloadConfig>(config);
        GetIt.I.registerSingleton<CommandStatus>(status);

        final genVm = GenerationPageViewmodel(
          apiService: _StubZipApiService(zipBytes),
          accountService: _NoopAccountService(),
          fileService: files,
          generatedImageStorage: storage,
          preparationFeedbackBarrier: () async {},
        );
        addTearDown(genVm.dispose);

        config.generationIntervalSec = 0;
        config.settings
          ..debugApiEnabled = true
          ..outputFolderPath = outputDir.path
          ..imageSaveFormat = GeneratedImageSaveFormat.jpegWithMetadata;

        late final AgentControlController controller;
        controller = AgentControlController(
          preferences: prefs,
          appVersion: '1.0.6',
          preferredPort: 0,
          discoveryDirectory: () async => directory,
          service: (_) => AgentControlService(
            payloadConfig: () => config,
            configService: () => store,
            generation: () => ViewmodelGenerationPort(genVm, status),
            saveOutputToLocal: () => controller.saveOutputToLocal,
            pollInterval: const Duration(milliseconds: 5),
          ),
        );
        addTearDown(controller.dispose);

        final exportedText = jsonEncode(
            (await controller.service.call('export_config', {})).data);
        final configText =
            jsonEncode((await controller.service.call('get_config', {})).data);
        expect(exportedText, isNot(contains('agentControlSaveOutputToLocal')));
        expect(exportedText, isNot(contains('save_output_to_local')));
        expect(configText, isNot(contains('agentControlSaveOutputToLocal')));
        expect(configText, isNot(contains('save_output_to_local')));

        final agentOffRun = await controller.service.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
        final offData = agentOffRun.data as Map;
        expect(offData['save_output_to_local'], isFalse);
        final offResults = offData['results'] as List;
        expect(offResults, hasLength(1));
        final offResult = offResults.single as Map;
        expect(offResult['status'], 'succeeded');
        expect(offResult['has_image'], isTrue);
        expect(offResult['storage_status'], 'notSaved');
        expect(offResult.containsKey('file_path'), isFalse);
        expect(offResult.containsKey('saved_file_paths'), isFalse);
        expect(files.savedNames, isEmpty);
        expect(jpegEncoder.calls, 0);
        expect(await sessionDir.exists(), isFalse);
        expect(await outputDir.list().toList(), isEmpty);

        final preview = await controller.service.call('get_result_image', {
          'id': offResult['id'],
        });
        expect(preview.images.single.mimeType, 'image/jpeg');
        final full = await controller.service.call('get_result_image', {
          'id': offResult['id'],
          'size': 'full',
        });
        expect(full.images.single.mimeType, 'image/png');
        expect(full.images.single.bytes, samplePng);

        // Manual UI generation on the same viewmodel still saves locally.
        config.settings.imageSaveFormat = GeneratedImageSaveFormat.png;
        genVm.startGeneration();
        while (status.isGenerationActive.value ||
            status.isStopping.value ||
            (genVm.currentCommand?.isExecuting.value ?? false) ||
            storage.hasPendingWork) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(files.savedNames, hasLength(1));
        expect(
          genVm.currentCommand?.value.imageArtifact?.status,
          GeneratedImageStorageStatus.saved,
        );

        // Turning the toggle on persists in Hive and saves Agent runs too.
        await controller.setSaveOutputToLocal(true);
        expect(HiveAgentControlPreferences(box).saveOutputToLocal, isTrue);
        final agentOnRun = await controller.service.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
        final onData = agentOnRun.data as Map;
        expect(onData['save_output_to_local'], isTrue);
        final onResult = (onData['results'] as List).single as Map;
        expect(onResult['storage_status'], 'saved');
        expect(onResult['file_path'], contains(files.savedNames.last));
        expect(onResult['saved_file_paths'], [onResult['file_path']]);
        expect(files.savedNames, hasLength(2));
      });
    });

    test(
        'HIGH-NEW-01: re-prepares split-inpaint after resolveSave, fails after churn with 0 starts, and ViewmodelGenerationPort never fires async prep',
        () async {
      // 1. Mock port: mask dirties during resolveSaveOutputToLocal -> re-prep runs AFTER resolveSave and clears it.
      final events = <String>[];
      var saveResolveCalls = 0;
      final highPort = port;
      final highService = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => highPort,
        resolveSaveOutputToLocal: () async {
          saveResolveCalls++;
          events.add('resolveSave');
          // Dirty mask during save-preference await!
          highPort.splitInpaintPending = true;
          return false;
        },
        pollInterval: const Duration(milliseconds: 5),
      );
      var prepAttempt = 0;
      highPort.onPrepareForStart = () async {
        prepAttempt++;
        events.add('prepare#$prepAttempt');
        highPort.splitInpaintPending = false;
      };
      highPort.onStart = () {
        events.add('start');
        scheduleMicrotask(() {
          highPort.finishWith(_result(const ('h1', 1), bytes: _png(16, 16)));
        });
      };

      final okRes = await highService.call('start_generation', {'count': 1});
      expect((okRes.data as Map)['started'], isTrue);
      expect(saveResolveCalls, 1);
      expect(events, ['resolveSave', 'prepare#1', 'start']);

      await highService.call('wait_for_generation', {'timeout_sec': 5});

      // 2. If mask stays dirty across resolveSave & all prepare retries, start_generation rejects 409 with 0 starts.
      final eventsChurn = <String>[];
      var churnPrepCalls = 0;
      final startCallsBefore = highPort.startCalls;
      highPort.onPrepareForStart = () async {
        churnPrepCalls++;
        eventsChurn.add('prepare#$churnPrepCalls');
        highPort.splitInpaintPending = true;
      };
      await expectLater(
        () => highService.call('start_generation', {'count': 1}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'start_failed')
            .having((e) => e.status, 'status', 409)),
      );
      expect(churnPrepCalls, 3);
      expect(eventsChurn, ['prepare#1', 'prepare#2', 'prepare#3']);
      expect(highPort.startCalls, startCallsBefore);
      highPort.splitInpaintPending = false;
      highPort.onPrepareForStart = null;

      // 3. Real ViewmodelGenerationPort: if split-inpaint becomes pending right before port.start(),
      //    ViewmodelGenerationPort skips async split prep -> 0 API calls even after settling!
      addTearDown(GetIt.I.reset);
      await GetIt.I.reset();
      PrepareI2iRequestUseCase.clearCache();
      final status = CommandStatus();
      config.settings.debugApiEnabled = true;
      final tinyPng = _png(16, 16);
      config.i2iConfig
        ..setPreparedImage(tinyPng, width: 2560, height: 1600)
        ..setMask(tinyPng, []);
      config.setI2iEnabled(true);
      config.paramConfig.nSamples = 4;
      config.generationCount = 1;
      GetIt.I.registerSingleton<PayloadConfig>(config);
      GetIt.I.registerSingleton<ConfigService>(store);
      GetIt.I.registerSingleton<CommandStatus>(status);

      var vmApiCalls = 0;
      var postRejectPrepCalls = 0;
      var allowRealBatch = false;
      final vmApi = _DynamicAgentZipApiService(() {
        vmApiCalls++;
        return Uint8List(0);
      });
      final vmFiles = _RecordingAgentFileService();
      final vm = GenerationPageViewmodel(
        apiService: vmApi,
        accountService: _NoopAccountService(),
        fileService: vmFiles,
        prepareI2iBatch: ({
          required config,
          required targetWidth,
          required targetHeight,
          required transparentBackground,
        }) async {
          if (allowRealBatch) {
            postRejectPrepCalls++;
            return const I2iRequestBatch(
              plans: [
                I2iRequestPlan(
                  imageB64: 'a',
                  maskB64: 'm1',
                  width: 1024,
                  height: 1024,
                  strength: 0.7,
                  noise: 0.0,
                  addOriginalImage: false,
                  composite: null,
                  summary: 't1',
                ),
                I2iRequestPlan(
                  imageB64: 'b',
                  maskB64: 'm2',
                  width: 1024,
                  height: 1024,
                  strength: 0.7,
                  noise: 0.0,
                  addOriginalImage: false,
                  composite: null,
                  summary: 't2',
                ),
              ],
              serial: false,
              summary: 'split',
            );
          }
          config.setMask(tinyPng, []);
          return null;
        },
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(vm.dispose);

      final vmPort = ViewmodelGenerationPort(vm, status);
      final vmService = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => vmPort,
        resolveSaveOutputToLocal: () async {
          config.i2iConfig.setMask(tinyPng, []);
          return false;
        },
        pollInterval: const Duration(milliseconds: 5),
      );
      expect(vmPort.isSplitInpaintPending, isTrue);

      await expectLater(
        () => vmService.call('start_generation', {'count': 1}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'start_failed')
            .having((e) => e.status, 'status', 409)),
      );
      allowRealBatch = true;
      expect(vmPort.isSplitInpaintPending, isTrue);
      vmPort.start(saveToLocalOutput: false);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(vm.isBusyPreparingOrSingle, isFalse);
      expect(vmPort.isActive, isFalse);
      expect(postRejectPrepCalls, 0);
      expect(vmApiCalls, 0);
      config.paramConfig.nSamples = 1;
      config.setI2iEnabled(false);
    });

    test(
        'HIGH-NEW-03: rejects start_generation if explicit ordinary count mutates during resolveSave or prepareForStart',
        () async {
      // 1. User changes generationCount from 1 -> 0 (infinite) while resolving save preference.
      config.generationCount = 2;
      final countGateService = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => port,
        resolveSaveOutputToLocal: () async {
          config.generationCount = 0;
          return false;
        },
        pollInterval: const Duration(milliseconds: 5),
      );
      await expectLater(
        () => countGateService.call('start_generation', {'count': 1}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'start_failed')
            .having((e) => e.status, 'status', 409)),
      );
      expect(port.startCalls, 0);
      expect(config.generationCount, 0);

      // 2. User changes generationCount from 1 -> 100 during prepareForStart.
      config.generationCount = 1;
      port.onPrepareForStart = () async {
        config.generationCount = 100;
      };
      await expectLater(
        () => countGateService.call('start_generation', {'count': 1}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'start_failed')
            .having((e) => e.status, 'status', 409)),
      );
      expect(port.startCalls, 0);
      expect(config.generationCount, 100);
      port.onPrepareForStart = null;
    });

    test(
        'MEDIUM-NEW-01: stop_generation isolates cancelled/stopped Run A from _lastCompletedRun and rapid Run B',
        () async {
      final saveEnteredA = Completer<void>();
      final saveGateA = Completer<bool>();
      var pauseNextSave = false;
      Completer<void>? stopWaitEntered;
      Completer<void>? stopWaitRelease;
      final isolatedService = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => port,
        resolveSaveOutputToLocal: () async {
          if (pauseNextSave) {
            pauseNextSave = false;
            saveEnteredA.complete();
            return saveGateA.future;
          }
          return false;
        },
        pollInterval: const Duration(milliseconds: 5),
        waitDelay: (duration) async {
          final release = stopWaitRelease;
          if (release != null) {
            stopWaitRelease = null;
            final entered = stopWaitEntered;
            if (entered != null && !entered.isCompleted) {
              entered.complete();
            }
            await release.future;
            return;
          }
          await Future<void>.delayed(duration);
        },
      );
      // Seed prior completed Run 0 with 1 card so _lastCompletedRun is non-null.
      port.onStart = () {
        scheduleMicrotask(() {
          port.finishWith(_result(const ('prior-0', 1), bytes: _png(16, 16)));
        });
      };
      final baselineRun = await isolatedService.call('start_generation', {
        'count': 1,
        'wait': true,
        'timeout_sec': 5,
      });
      expect((baselineRun.data as Map)['retained_count'], 1);

      // Run A pauses during resolveSaveOutputToLocal.
      pauseNextSave = true;
      final pendingA = isolatedService.call('start_generation', {'count': 1});
      final expectCancelledA = expectLater(
        pendingA,
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'start_cancelled')
            .having((e) => e.status, 'status', 409)),
      );
      await saveEnteredA.future;

      final pendingStopEntered = Completer<void>();
      final pendingStopRelease = Completer<void>();
      stopWaitEntered = pendingStopEntered;
      stopWaitRelease = pendingStopRelease;
      final stopAFuture =
          isolatedService.call('stop_generation', {'wait': true});
      await pendingStopEntered.future;
      final runBStarted = Completer<void>();
      port.onStart = () {
        port.active = true;
        if (!runBStarted.isCompleted) runBStarted.complete();
      };
      // Release Run A's save gate and IMMEDIATELY fire Run B while Run B completes 1 task
      // and remains active BEFORE Run A's stop wait settles!
      saveGateA.complete(false);
      await expectCancelledA;
      await isolatedService.call('start_generation', {
        'count': 2,
        'wait': false,
      });
      await runBStarted.future;
      port.completed = 1;
      expect(port.active, isTrue);
      pendingStopRelease.complete();

      // stop_generation(A) MUST settle promptly without waiting on Run B and isolate ALL summary fields!
      final stopAResult = (await stopAFuture).data as Map;
      expect(stopAResult['was_generating'], isTrue);
      expect(stopAResult['cancelled_pending_start'], isTrue);
      expect(stopAResult['generating'], isFalse);
      expect(stopAResult['completed_count'], 0);
      expect(stopAResult['retained_count'], 0);
      expect(stopAResult['results'], isEmpty);
      expect(port.active, isTrue);
      port.completed = 0;

      // Finish Run B and verify Run B keeps its own isolated result.
      port.finishWith(_result(const ('runB', 1), bytes: _png(24, 24)));
      final runBWait = await isolatedService.call('wait_for_generation', {
        'timeout_sec': 5,
      });
      final runBResults = (runBWait.data as Map)['results'] as List;
      expect(runBResults, hasLength(1));

      // Manual run stop paused deterministically in _waitUntilManualIdle while Run B
      // immediately launches MUST return promptly without waiting on Run B or leaking state!
      final manualStopEntered = Completer<void>();
      final manualStopRelease = Completer<void>();
      stopWaitEntered = manualStopEntered;
      stopWaitRelease = manualStopRelease;
      port.active = true;
      port.stopping = true;
      port.completed = 3;
      final manualStopFuture =
          isolatedService.call('stop_generation', {'wait': true});
      await manualStopEntered.future;

      port.stopping = false;
      port.onStart = () {
        port.active = true;
      };
      await isolatedService.call('start_generation', {
        'count': 1,
        'wait': false,
      });
      port.completed = 2;
      expect(port.active, isTrue);
      manualStopRelease.complete();

      final manualStop = (await manualStopFuture).data as Map;
      expect(manualStop['was_generating'], isTrue);
      expect(manualStop['generating'], isFalse);
      expect(manualStop['timed_out'], isNot(true));
      expect(manualStop['completed_count'], 0);
      expect(manualStop['retained_count'], 0);
      expect(manualStop['results'], isEmpty);
      expect(port.active, isTrue);
      port.completed = 0;
      port.finishWith(
          _result(const ('after-manual-B', 1), bytes: _png(12, 12)));
      await isolatedService.call('wait_for_generation', {'timeout_sec': 5});

      // Active-run stop_generation paused deterministically in _waitDelay + rapid Run B relaunch
      // MUST return Run A summary only and leave Run B active.
      const activeStopAId = ('active-stop-A', 1);
      port.onStart = () {
        port.active = true;
        port.views.add(AgentResultView(
          identity: activeStopAId,
          status: 'succeeded',
          title: 'result.png',
          info: '',
          imageBytes: _png(12, 12),
          currentFilePath: '/tmp/active-stop-a.png',
          storageStatus: 'encoding',
        ));
      };
      await isolatedService.call('start_generation', {
        'count': 1,
        'wait': false,
      });
      stopWaitEntered = Completer<void>();
      stopWaitRelease = Completer<void>();
      final stopRelease = stopWaitRelease!;
      final stopActiveA =
          isolatedService.call('stop_generation', {'wait': true});
      await stopWaitEntered.future;
      // Finish Run A's storage encoding, then immediately launch Run B BEFORE stopActiveA resumes!
      final aIdx = port.views.indexWhere((v) => v.identity == activeStopAId);
      port.views[aIdx] = _result(activeStopAId, bytes: _png(12, 12));
      port.onStart = () {
        port.active = true;
      };
      await isolatedService.call('start_generation', {
        'count': 1,
        'wait': false,
      });
      expect(port.active, isTrue);
      stopRelease.complete();

      final activeStopData = (await stopActiveA).data as Map;
      expect(activeStopData['was_generating'], isTrue);
      expect(activeStopData['retained_count'], 1);
      expect((activeStopData['results'] as List), hasLength(1));
      expect(port.active, isTrue);
      port.finishWith(_result(const ('active-next-B', 2), bytes: _png(14, 14)));
      final runBFinal = (await isolatedService
              .call('wait_for_generation', {'timeout_sec': 5}))
          .data as Map;
      expect(runBFinal['retained_count'], 1);
      expect((runBFinal['results'] as List), hasLength(1));
    });

    test(
        'HIGH-01, LOW-NEW-01 & MEDIUM-04: multi-waiter refcount across >8 runs & timeout, Record identity pruning, and n_samples==1 pending status',
        () async {
      // MEDIUM-04: n_samples == 1 with splitInpaintPending still reports null expectations.
      config.paramConfig.nSamples = 1;
      port.splitInpaintPending = true;
      final pendingStatus = (await service.call('get_status', {})).data as Map;
      expect(pendingStatus['n_samples'], 1);
      expect(pendingStatus['split_inpaint_pending'], isTrue);
      expect(pendingStatus['effective_n_samples'], isNull);
      expect(pendingStatus['expected_image_count'], isNull);
      port.splitInpaintPending = false;

      // HIGH-01 deterministic concurrent two-waiter refcount test across >8 runs:
      // Waiter A and Waiter B pause deterministically on separate Completer gates
      // inside waitDelay while Run 1 runs and completes; Runs 2..11 complete while
      // refcount==2 keeps Run 1 alive; Waiter A resolves (refcount 2 -> 1); Run 12
      // completes while Waiter B is STILL active; Waiter B still receives Run 1;
      // once Waiter B exits, stored runs prune down to <= 8!
      final waiterAEntered = Completer<void>();
      final waiterBEntered = Completer<void>();
      final waiterAGate = Completer<void>();
      final waiterBGate = Completer<void>();
      var pauseCallIdx = 0;
      final detService = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => port,
        pollInterval: const Duration(milliseconds: 5),
        waitDelay: (duration) async {
          final call = pauseCallIdx++;
          if (call == 0) {
            if (!waiterAEntered.isCompleted) waiterAEntered.complete();
            await waiterAGate.future;
            return;
          }
          if (call == 1) {
            if (!waiterBEntered.isCompleted) waiterBEntered.complete();
            await waiterBGate.future;
            return;
          }
          await Future<void>.delayed(duration);
        },
      );

      port.onStart = () {
        port.active = true;
      };
      await detService.call('start_generation', {'count': 1, 'wait': false});
      final waiterA =
          detService.call('wait_for_generation', {'timeout_sec': 30});
      final waiterB =
          detService.call('wait_for_generation', {'timeout_sec': 30});
      await Future.wait([waiterAEntered.future, waiterBEntered.future]);

      // Complete Run 1 while both Waiter A and Waiter B are paused inside _waitUntilIdle!
      port.finishWith(_result(const ('w-run-1', 1), bytes: _png(18, 18)));

      // Execute Runs 2..11 (> 8 run retention cap) while refcount == 2 keeps Run 1 alive.
      for (var i = 2; i <= 11; i++) {
        port.onStart = () {
          scheduleMicrotask(() {
            port.finishWith(_result(('w-run-other', i), bytes: _png(10, 10)));
          });
        };
        await detService.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
      }
      expect(detService.debugStoredRunCount, 8);

      // Release Waiter A (refcount decrements 2 -> 1, MUST NOT prune Run 1!).
      waiterAGate.complete();
      final resA = (await waiterA).data as Map;
      expect(resA['timed_out'], isNot(true));
      expect(resA['retained_count'], 1);
      final run1CardId = ((resA['results'] as List).single as Map)['id'];

      // Run 12 triggers _pruneStoredRunStates() while ONLY Waiter B holds Run 1 (refcount == 1).
      port.onStart = () {
        scheduleMicrotask(() {
          port.finishWith(
              _result(const ('w-run-other', 12), bytes: _png(10, 10)));
        });
      };
      await detService.call('start_generation', {
        'count': 1,
        'wait': true,
        'timeout_sec': 5,
      });

      // Release Waiter B: MUST STILL return Run 1's exact card, and afterward stored runs prune to <= 8!
      waiterBGate.complete();
      final resB = (await waiterB).data as Map;
      expect(resB['timed_out'], isNot(true));
      expect(resB['retained_count'], 1);
      expect(((resB['results'] as List).single as Map)['id'], run1CardId);
      expect(detService.debugStoredRunCount, lessThanOrEqualTo(8));

      // Timeout refcount check across >8 eviction runs: waiterTimeout expires (2 -> 1),
      // Runs 2..11 complete while waiterKeep holds refcount==1, and waiterKeep still receives Run 1!
      final keepEntered = Completer<void>();
      final keepGate = Completer<void>();
      var keepPaused = false;
      final detTimeoutService = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => port,
        pollInterval: const Duration(milliseconds: 5),
        waitDelay: (duration) async {
          if (!keepPaused) {
            keepPaused = true;
            if (!keepEntered.isCompleted) keepEntered.complete();
            await keepGate.future;
            return;
          }
          await Future<void>.delayed(duration);
        },
      );
      port.onStart = () {
        port.active = true;
      };
      await detTimeoutService
          .call('start_generation', {'count': 1, 'wait': false});
      final waiterKeep =
          detTimeoutService.call('wait_for_generation', {'timeout_sec': 30});
      await keepEntered.future;
      final waiterTimeout =
          detTimeoutService.call('wait_for_generation', {'timeout_sec': 1});
      final timeoutRes = (await waiterTimeout).data as Map;
      expect(timeoutRes['timed_out'], isTrue);

      port.finishWith(_result(const ('w-run-timeout', 1), bytes: _png(18, 18)));
      final run1Listed = ((await detTimeoutService.call('list_results', {}))
          .data as Map)['results'] as List;
      final run1TimeoutCardId = (run1Listed.last as Map)['id'];
      for (var i = 2; i <= 11; i++) {
        port.onStart = () {
          scheduleMicrotask(() {
            port.finishWith(
                _result(('w-run-timeout-other', i), bytes: _png(10, 10)));
          });
        };
        await detTimeoutService.call('start_generation', {
          'count': 1,
          'wait': true,
          'timeout_sec': 5,
        });
      }
      expect(detTimeoutService.debugStoredRunCount, 8);

      keepGate.complete();
      final keepRes = (await waiterKeep).data as Map;
      expect(keepRes['timed_out'], isNot(true));
      expect(keepRes['retained_count'], 1);
      expect(((keepRes['results'] as List).single as Map)['id'],
          run1TimeoutCardId);
      expect(detTimeoutService.debugStoredRunCount, lessThanOrEqualTo(8));

      // LOW-NEW-01: 30 runs using dart Record identities succeed without Expando
      // ArgumentError and prune _valueResultIds in steady state as old cards leave port.results.
      for (var i = 0; i < 30; i++) {
        port.onStart = () {
          port.active = true;
        };
        await service.call('start_generation', {'count': 1, 'wait': false});
        final w = service.call('wait_for_generation', {'timeout_sec': 5});
        await Future<void>.delayed(const Duration(milliseconds: 5));
        port.finishWith(_result(('rec', i), bytes: _png(8, 8)));
        if (port.views.length > 5) {
          port.views.removeRange(0, port.views.length - 5);
        }
        expect(((await w).data as Map)['retained_count'], 1);
      }
      expect(service.debugValueResultIdCount, lessThanOrEqualTo(13));
    });
  });

  group('AgentControlServer', () {
    late Directory directory;
    late ConfigService serverStore;
    late AgentControlServer server;
    late HttpClient client;
    late Uri base;
    const token = 'test-token';

    setUp(() async {
      // The test binding replaces HttpClient with a fake; talk to the real
      // loopback server instead.
      HttpOverrides.global = null;
      directory = await Directory.systemTemp.createTemp('casrand-server-test-');
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final port = _FakeGenerationPort();
      serverStore = ConfigService()
        ..saveBox = box
        ..currentUuid = 'current'
        ..configIndex = {};
      final config = PayloadConfig.fromJson(
        json.decode(await rootBundle.loadString('assets/json/example.json')),
      );
      final service = AgentControlService(
        payloadConfig: () => config,
        configService: () => serverStore,
        generation: () => port,
      );
      server = AgentControlServer(
        service: service,
        token: token,
        serverVersion: '9.9.9',
      );
      final bound = await server.start();
      base = Uri.parse('http://127.0.0.1:$bound');
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await server.stop();
      await serverStore.flush();
      await Hive.close();
      await directory.delete(recursive: true);
    });

    Future<(int, Object?)> send(
      String method,
      String path, {
      Object? body,
      Map<String, String> headers = const {
        'authorization': 'Bearer $token',
      },
    }) async {
      final request = await client.openUrl(method, base.resolve(path));
      headers.forEach(request.headers.set);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(json.encode(body));
      }
      final response = await request.close();
      final text = await utf8.decodeStream(response);
      return (response.statusCode, text.isEmpty ? null : json.decode(text));
    }

    test('health is public, everything else needs the token', () async {
      final (healthStatus, health) = await send('GET', '/health', headers: {});
      expect(healthStatus, 200);
      expect((health as Map)['version'], '9.9.9');
      final (status, _) = await send('GET', '/api/v1/status', headers: {});
      expect(status, 401);
      final (wrong, _) = await send('GET', '/api/v1/status',
          headers: {'authorization': 'Bearer nope'});
      expect(wrong, 401);
      final (ok, data) = await send('GET', '/api/v1/status');
      expect(ok, 200);
      expect((data as Map)['generating'], isFalse);
    });

    test('foreign browser origins are rejected', () async {
      final (status, _) = await send('GET', '/api/v1/status', headers: {
        'authorization': 'Bearer $token',
        'origin': 'https://evil.example',
      });
      expect(status, 403);
    });

    test('MCP initialize, tools/list and tools/call', () async {
      final (initStatus, init) = await send('POST', '/mcp', body: {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {
          'protocolVersion': '2025-06-18',
          'capabilities': {},
          'clientInfo': {'name': 'test', 'version': '1'},
        },
      });
      expect(initStatus, 200);
      expect((init as Map)['result']['protocolVersion'], '2025-06-18');
      expect(init['result']['capabilities']['tools'], isNotNull);
      final instructions = init['result']['instructions'] as String;
      expect(instructions, contains('/imported_fixed_profile'));
      expect(instructions, contains('/prompt_schemes/<index>/fixed_profile'));
      expect(instructions, contains('using_imported_fixed'));
      expect(
        instructions,
        contains('a v1.06 compatibility\nprojection;'),
      );
      expect(instructions, isNot(contains('compatibility\nprojections')));
      expect(instructions, contains('200-card'));
      expect(instructions, contains('active_run_save_output_to_local'));

      final (notifyStatus, _) = await send('POST', '/mcp', body: {
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      });
      expect(notifyStatus, 202);

      final (_, list) = await send('POST', '/mcp', body: {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      });
      final toolList = ((list as Map)['result']['tools'] as List)
          .cast<Map<String, dynamic>>();
      final names = toolList.map((tool) => tool['name']).toSet();
      expect(
        names,
        containsAll([
          'get_status',
          'update_config',
          'set_prompt_node',
          'start_generation',
          'get_result_image',
        ]),
      );
      final switchTool = toolList.firstWhere(
        (tool) => tool['name'] == 'switch_prompt_scheme',
      );
      final switchProps =
          (switchTool['inputSchema'] as Map)['properties'] as Map;
      expect(switchProps['mode']['enum'], ['random', 'fixed']);
      expect(switchProps['imported_fixed']['type'], 'boolean');

      final statusTool =
          toolList.firstWhere((tool) => tool['name'] == 'get_status');
      expect(
        statusTool['description'],
        contains('active_run_save_output_to_local'),
      );
      final startTool =
          toolList.firstWhere((tool) => tool['name'] == 'start_generation');
      expect(startTool['description'], contains('200'));
      expect(startTool['description'], contains('retained_count'));
      expect(startTool['description'], contains('memory_capacity_reached'));

      final (_, call) = await send('POST', '/mcp', body: {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'get_status', 'arguments': {}},
      });
      final result = (call as Map)['result'] as Map;
      expect(result['isError'], isFalse);
      expect(result['structuredContent']['generating'], isFalse);

      final (_, switchedFixed) = await send('POST', '/mcp', body: {
        'jsonrpc': '2.0',
        'id': 30,
        'method': 'tools/call',
        'params': {
          'name': 'switch_prompt_scheme',
          'arguments': {'index': 0, 'mode': 'fixed'},
        },
      });
      expect((switchedFixed as Map)['result']['isError'], isFalse);
      final (_, restStatus) = await send('GET', '/api/v1/status');
      expect((restStatus as Map)['active_profile_pointer'],
          '/prompt_schemes/0/fixed_profile');
      expect(restStatus['prompt_scheme_mode'], 'fixed');
      expect(restStatus['using_imported_fixed'], isFalse);

      final (_, switchedImported) = await send('POST', '/mcp', body: {
        'jsonrpc': '2.0',
        'id': 31,
        'method': 'tools/call',
        'params': {
          'name': 'switch_prompt_scheme',
          'arguments': {'imported_fixed': true},
        },
      });
      expect((switchedImported as Map)['result']['isError'], isFalse);
      final (_, importedStatus) = await send('GET', '/api/v1/status');
      expect((importedStatus as Map)['active_profile_pointer'],
          '/imported_fixed_profile');
      expect(importedStatus['using_imported_fixed'], isTrue);

      final (_, failed) = await send('POST', '/mcp', body: {
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'tools/call',
        'params': {
          'name': 'get_result_image',
          'arguments': {},
        },
      });
      expect((failed as Map)['result']['isError'], isTrue);

      final (_, unknown) = await send('POST', '/mcp', body: {
        'jsonrpc': '2.0',
        'id': 5,
        'method': 'nope',
      });
      expect((unknown as Map)['error']['code'], -32601);

      final (getStatus, _) = await send('GET', '/mcp');
      expect(getStatus, 405);
    });

    test('REST tool calls report errors with status codes', () async {
      final (ok, data) = await send('POST', '/api/v1/tools/get_config', body: {
        'pointer': '/param_config/steps',
      });
      expect(ok, 200);
      expect((data as Map)['result'], isA<int>());
      final (missing, error) =
          await send('POST', '/api/v1/tools/does_not_exist', body: {});
      expect(missing, 404);
      expect((error as Map)['error'], 'unknown_tool');
    });

    test(
        'H-03 / AC-15: REST and MCP return byte-identical PNG and valid matching JPEG preview for memory-only results',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);

      final serverDir =
          await Directory.systemTemp.createTemp('casrand-ac15-server-');
      addTearDown(() async {
        if (await serverDir.exists()) await serverDir.delete(recursive: true);
      });
      final samplePng = _png(64, 48);
      final archive = Archive()
        ..addFile(ArchiveFile('image_0.png', samplePng.length, samplePng));
      final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);

      final files = _RecordingAgentFileService();
      final storage = GeneratedImageStorageService(
        desktopJpegSupported: false,
        fileService: files,
      );
      final status = CommandStatus();
      final localConfig = PayloadConfig.fromJson(
        json.decode(await rootBundle.loadString('assets/json/example.json')),
      )
        ..generationCount = 1
        ..generationIntervalSec = 0;
      localConfig.settings.debugApiEnabled = true;

      GetIt.I.registerSingleton<PayloadConfig>(localConfig);
      GetIt.I.registerSingleton<CommandStatus>(status);

      final genVm = GenerationPageViewmodel(
        apiService: _StubZipApiService(zipBytes),
        accountService: _NoopAccountService(),
        fileService: files,
        generatedImageStorage: storage,
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(genVm.dispose);

      final localService = AgentControlService(
        payloadConfig: () => localConfig,
        configService: () => serverStore,
        generation: () => ViewmodelGenerationPort(genVm, status),
        saveOutputToLocal: () => false,
        pollInterval: const Duration(milliseconds: 5),
      );
      final localServer = AgentControlServer(
        service: localService,
        token: token,
        serverVersion: '1.0.7',
      );
      final boundPort = await localServer.start();
      addTearDown(localServer.stop);
      final localBase = Uri.parse('http://127.0.0.1:$boundPort');

      Future<(int, String?, Uint8List)> sendRaw(
        String method,
        String path, {
        Object? body,
      }) async {
        final req = await client.openUrl(method, localBase.resolve(path));
        req.headers.set('authorization', 'Bearer $token');
        if (body != null) {
          req.headers.contentType = ContentType.json;
          req.write(json.encode(body));
        }
        final res = await req.close();
        final chunks = <int>[];
        await for (final chunk in res) {
          chunks.addAll(chunk);
        }
        return (
          res.statusCode,
          res.headers.contentType?.mimeType,
          Uint8List.fromList(chunks),
        );
      }

      // Start via REST, get result id
      final (restStartCode, _, restStartBytes) = await sendRaw(
        'POST',
        '/api/v1/tools/start_generation',
        body: {'count': 1, 'wait': true, 'timeout_sec': 5},
      );
      expect(restStartCode, 200);
      final startJson = json.decode(utf8.decode(restStartBytes)) as Map;
      final startResult = startJson['result'] as Map;
      expect(startResult['retained_count'], 1);
      expect(startResult['evicted_count'], 0);
      expect(startResult['memory_capacity_reached'], isFalse);
      final resultItem = (startResult['results'] as List).single as Map;
      expect(resultItem['storage_status'], 'notSaved');
      expect(resultItem.containsKey('file_path'), isFalse);
      final id = resultItem['id'] as int;

      // Full bytes via REST vs MCP
      final (restFullCode, restFullMime, restFullBytes) = await sendRaw(
        'GET',
        '/api/v1/results/$id/image',
      );
      expect(restFullCode, 200);
      expect(restFullMime, 'image/png');
      expect(restFullBytes, samplePng);

      final (mcpFullCode, _, mcpFullJsonBytes) = await sendRaw(
        'POST',
        '/mcp',
        body: {
          'jsonrpc': '2.0',
          'id': 101,
          'method': 'tools/call',
          'params': {
            'name': 'get_result_image',
            'arguments': {'id': id, 'size': 'full'},
          },
        },
      );
      expect(mcpFullCode, 200);
      final mcpFull = json.decode(utf8.decode(mcpFullJsonBytes)) as Map;
      final mcpFullContent = (mcpFull['result'] as Map)['content'] as List;
      final mcpFullImage = mcpFullContent.firstWhere(
        (item) => (item as Map)['type'] == 'image',
      ) as Map;
      expect(mcpFullImage['mimeType'], 'image/png');
      expect(base64Decode(mcpFullImage['data'] as String), restFullBytes);

      // Preview JPEG via REST vs MCP
      final (restPrevCode, restPrevMime, restPrevBytes) = await sendRaw(
        'GET',
        '/api/v1/results/$id/image?size=preview',
      );
      expect(restPrevCode, 200);
      expect(restPrevMime, 'image/jpeg');
      expect(img.decodeJpg(restPrevBytes), isNotNull);

      final (mcpPrevCode, _, mcpPrevJsonBytes) = await sendRaw(
        'POST',
        '/mcp',
        body: {
          'jsonrpc': '2.0',
          'id': 102,
          'method': 'tools/call',
          'params': {
            'name': 'get_result_image',
            'arguments': {'id': id, 'size': 'preview'},
          },
        },
      );
      expect(mcpPrevCode, 200);
      final mcpPrev = json.decode(utf8.decode(mcpPrevJsonBytes)) as Map;
      final mcpPrevContent = (mcpPrev['result'] as Map)['content'] as List;
      final mcpPrevImage = mcpPrevContent.firstWhere(
        (item) => (item as Map)['type'] == 'image',
      ) as Map;
      expect(mcpPrevImage['mimeType'], 'image/jpeg');
      expect(base64Decode(mcpPrevImage['data'] as String), restPrevBytes);
      expect(files.savedNames, isEmpty);
    });
  });

  group('AgentControlController', () {
    test('writes and removes the discovery file around the server', () async {
      final directory =
          await Directory.systemTemp.createTemp('casrand-agent-discovery-');
      final preferences = _MemoryPreferences();
      final controller = AgentControlController(
        preferences: preferences,
        appVersion: '1.0.0',
        preferredPort: 0,
        discoveryDirectory: () async => directory,
        service: (_) => AgentControlService(
          payloadConfig: () => throw UnimplementedError(),
          configService: () => throw UnimplementedError(),
          generation: () => _FakeGenerationPort(),
        ),
      );
      await controller.setEnabled(true);
      expect(controller.isRunning, isTrue);
      final file = File('${directory.path}/$agentControlDiscoveryFileName');
      final discovery = json.decode(await file.readAsString()) as Map;
      expect(discovery['mcp_url'], controller.mcpUrl);
      expect(discovery['token'], preferences.token);
      expect(controller.claudeCodeCommand,
          contains('Bearer ${preferences.token}'));

      final oldToken = preferences.token;
      await controller.regenerateToken();
      expect(preferences.token, isNot(oldToken));
      expect(controller.isRunning, isTrue);

      await controller.setEnabled(false);
      expect(controller.isRunning, isFalse);
      expect(await file.exists(), isFalse);
      expect(preferences.enabled, isFalse);
      expect(controller.saveOutputToLocal, isFalse);
      var saveNotifications = 0;
      controller.addListener(() => saveNotifications++);
      await controller.setSaveOutputToLocal(true);
      expect(controller.saveOutputToLocal, isTrue);
      expect(preferences.saveOutputToLocal, isTrue);
      expect(saveNotifications, 1);
      await controller.setSaveOutputToLocal(false);
      expect(controller.saveOutputToLocal, isFalse);
      expect(preferences.saveOutputToLocal, isFalse);
      expect(saveNotifications, 2);
      controller.dispose();
      await directory.delete(recursive: true);
    });

    test(
        'M-10: setSaveOutputToLocal rolls back, records lastError, notifies on persistence failure, and serializes repeated toggles',
        () async {
      final directory =
          await Directory.systemTemp.createTemp('casrand-agent-prefs-fail-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      final realBox = await Hive.openBox<dynamic>('savedBox');
      final box = _ControllablePutBox(realBox);
      final controller = AgentControlController(
        preferences: HiveAgentControlPreferences(box),
        appVersion: '1.0.0',
        preferredPort: 0,
        discoveryDirectory: () async => directory,
        service: (_) => AgentControlService(
          payloadConfig: () => throw UnimplementedError(),
          configService: () => throw UnimplementedError(),
          generation: () => _FakeGenerationPort(),
        ),
      );
      addTearDown(controller.dispose);

      final seenStates = <bool>[];
      controller
          .addListener(() => seenStates.add(controller.saveOutputToLocal));

      // Async put failure: updates immediately then rolls back on persistence error
      box.failAsync = true;
      final pendingAsyncFail = controller.setSaveOutputToLocal(true);
      expect(controller.saveOutputToLocal, isTrue);
      await pendingAsyncFail;
      expect(controller.saveOutputToLocal, isFalse);
      expect(box.get('agentControlSaveOutputToLocal') == true, isFalse);
      expect(controller.lastError, isNotNull);
      expect(seenStates, [true, false]);

      // Sync put failure
      seenStates.clear();
      box.failAsync = false;
      box.failSync = true;
      await controller.setSaveOutputToLocal(true);
      expect(controller.saveOutputToLocal, isFalse);
      expect(controller.lastError, isNotNull);
      expect(seenStates, [true, false]);

      // Subsequent successful toggles clear the save error and serialize properly
      box.failSync = false;
      await Future.wait([
        controller.setSaveOutputToLocal(true),
        controller.setSaveOutputToLocal(false),
        controller.setSaveOutputToLocal(true),
      ]);
      expect(controller.lastError, isNull);
      expect(controller.saveOutputToLocal, isTrue);
      expect(HiveAgentControlPreferences(realBox).saveOutputToLocal, isTrue);
    });

    test(
        'M-10: saveOutputToLocal persists across real Hive close/reopen and cannot be mutated by update_config, import_config, or switch_config',
        () async {
      final directory =
          await Directory.systemTemp.createTemp('casrand-agent-hive-reopen-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      var box = await Hive.openBox<dynamic>('savedBox');
      var store = ConfigService();
      var config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );

      AgentControlController makeController(Box<dynamic> targetBox) {
        late AgentControlController ctrl;
        ctrl = AgentControlController(
          preferences: HiveAgentControlPreferences(targetBox),
          appVersion: '1.0.7',
          preferredPort: 0,
          discoveryDirectory: () async => directory,
          service: (_) => AgentControlService(
            payloadConfig: () => config,
            configService: () => store,
            generation: () => _FakeGenerationPort(),
            saveOutputToLocal: () => ctrl.saveOutputToLocal,
          ),
        );
        return ctrl;
      }

      var controller = makeController(box);
      expect(controller.saveOutputToLocal, isFalse);
      await controller.setSaveOutputToLocal(true);
      await controller.setSaveOutputToLocal(false);
      await controller.setSaveOutputToLocal(true);
      expect(controller.saveOutputToLocal, isTrue);
      controller.dispose();
      await store.flush();
      await box.close();
      await Hive.close();

      // Reopen Hive from disk cleanly
      Hive.init(directory.path);
      box = await Hive.openBox<dynamic>('savedBox');
      store = ConfigService();
      config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      controller = makeController(box);
      expect(controller.saveOutputToLocal, isTrue);

      // Prepare second config for switch_config
      final savedCopy = await controller.service.call('save_config_as', {
        'title': 'Second config',
        'switch': false,
      });
      final secondUuid = (savedCopy.data as Map)['uuid'] as String;

      // Attempt tampering via update_config, import_config, and switch_config
      // while setting is true -> toggle false -> try tampering back to true.
      await controller.setSaveOutputToLocal(false);
      await expectLater(
        () => controller.service.call('update_config', {
          'patch': {
            'settings': {
              'save_output_to_local': true,
              'agentControlSaveOutputToLocal': true,
              'agent_control_save_output_to_local': true,
            },
            'save_output_to_local': true,
          },
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'protected_setting')
            .having((e) => e.status, 'status', 403)),
      );
      await expectLater(
        () => controller.service.call('update_config', {
          'operations': [
            {
              'op': 'set',
              'path': '/settings/save_output_to_local',
              'value': true,
            },
          ],
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'protected_setting')
            .having((e) => e.status, 'status', 403)),
      );
      await expectLater(
        () => controller.service.call('update_config', {
          'operations': [
            {
              'op': 'remove',
              'path': '/settings/agentControlSaveOutputToLocal',
            },
          ],
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'protected_setting')
            .having((e) => e.status, 'status', 403)),
      );
      expect(controller.saveOutputToLocal, isFalse);
      expect(
        ((await controller.service.call('get_status', {})).data
            as Map)['save_output_to_local'],
        isFalse,
      );

      final exported = Map<String, dynamic>.from(
        (await controller.service.call('export_config', {})).data as Map,
      );
      expect(exported.containsKey('save_output_to_local'), isFalse);
      expect(
        (exported['settings'] as Map).containsKey('save_output_to_local'),
        isFalse,
      );
      exported['save_output_to_local'] = true;
      await expectLater(
        () => controller.service.call('import_config', {
          'config': exported,
          'mode': 'replace_current',
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'protected_setting')
            .having((e) => e.status, 'status', 403)),
      );
      final exportedSettingsTamper = Map<String, dynamic>.from(
        (await controller.service.call('export_config', {})).data as Map,
      );
      (exportedSettingsTamper['settings'] as Map)['save_output_to_local'] =
          true;
      (exportedSettingsTamper['settings']
          as Map)['agentControlSaveOutputToLocal'] = true;
      await expectLater(
        () => controller.service.call('import_config', {
          'config': exportedSettingsTamper,
          'mode': 'save_as_new',
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'protected_setting')
            .having((e) => e.status, 'status', 403)),
      );
      expect(controller.saveOutputToLocal, isFalse);

      await controller.service.call('switch_config', {'uuid': secondUuid});
      expect(controller.saveOutputToLocal, isFalse);

      // Also verify toggling back to false persists after real reopen
      controller.dispose();
      await store.flush();
      await box.close();
      await Hive.close();
      Hive.init(directory.path);
      box = await Hive.openBox<dynamic>('savedBox');
      store = ConfigService();
      config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      controller = makeController(box);
      expect(controller.saveOutputToLocal, isFalse);
      controller.dispose();
    });

    test(
        'M-11: get_status exposes active_run_save_output_to_local and mid-run preference toggle applies only to the next run',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);

      final directory =
          await Directory.systemTemp.createTemp('casrand-m11-test-');
      final sessionRoot =
          await Directory.systemTemp.createTemp('casrand-m11-sessions-');
      final outputDir =
          await Directory.systemTemp.createTemp('casrand-m11-output-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
        if (await sessionRoot.exists()) {
          await sessionRoot.delete(recursive: true);
        }
        if (await outputDir.exists()) await outputDir.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final store = ConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      final samplePng = _png(32, 32);
      final archive = Archive()
        ..addFile(ArchiveFile('image_0.png', samplePng.length, samplePng));
      final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);

      final api = _ControllableZipApiService(zipBytes);
      final files = _RecordingAgentFileService();
      final storage = GeneratedImageStorageService(
        desktopJpegSupported: true,
        fileService: files,
        sessionRootDirectoryProvider: () async => sessionRoot,
      );
      final status = CommandStatus();
      GetIt.I.registerSingleton<PayloadConfig>(config);
      GetIt.I.registerSingleton<CommandStatus>(status);

      final genVm = GenerationPageViewmodel(
        apiService: api,
        accountService: _NoopAccountService(),
        fileService: files,
        generatedImageStorage: storage,
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(genVm.dispose);

      config.generationCount = 1;
      config.generationIntervalSec = 0;
      config.settings
        ..debugApiEnabled = true
        ..outputFolderPath = outputDir.path
        ..imageSaveFormat = GeneratedImageSaveFormat.png;

      late final AgentControlController controller;
      controller = AgentControlController(
        preferences: HiveAgentControlPreferences(box),
        appVersion: '1.0.7',
        preferredPort: 0,
        discoveryDirectory: () async => directory,
        service: (_) => AgentControlService(
          payloadConfig: () => config,
          configService: () => store,
          generation: () => ViewmodelGenerationPort(genVm, status),
          saveOutputToLocal: () => controller.saveOutputToLocal,
          pollInterval: const Duration(milliseconds: 5),
        ),
      );
      addTearDown(controller.dispose);

      // 1. Idle -> active_run_save_output_to_local is null
      final idleStatus =
          (await controller.service.call('get_status', {})).data as Map;
      expect(idleStatus['save_output_to_local'], isFalse);
      expect(idleStatus.containsKey('active_run_save_output_to_local'), isTrue);
      expect(idleStatus['active_run_save_output_to_local'], isNull);

      // 2. Manual run -> active_run_save_output_to_local stays null
      final manualGate = api.enqueueGate();
      genVm.startGeneration();
      await manualGate.started.future;
      final manualStatus =
          (await controller.service.call('get_status', {})).data as Map;
      expect(manualStatus['generating'], isTrue);
      expect(manualStatus['active_run_save_output_to_local'], isNull);
      manualGate.response.complete(ApiResponse(status: '200', data: zipBytes));
      while (status.isGenerationActive.value ||
          status.isStopping.value ||
          storage.hasPendingWork) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(files.savedNames, hasLength(1));

      // 3. Agent run starts with saveOutputToLocal=false; mid-run switch to
      // true does NOT affect the in-flight run.
      final run1Gate = api.enqueueGate();
      final run1Start =
          (await controller.service.call('start_generation', {'count': 1})).data
              as Map;
      expect(run1Start['save_output_to_local'], isFalse);
      await run1Gate.started.future;

      await controller.setSaveOutputToLocal(true);
      final midRun1Status =
          (await controller.service.call('get_status', {})).data as Map;
      expect(midRun1Status['save_output_to_local'], isTrue);
      expect(midRun1Status['active_run_save_output_to_local'], isFalse);

      run1Gate.response.complete(ApiResponse(status: '200', data: zipBytes));
      final run1Summary =
          (await controller.service.call('wait_for_generation', {})).data
              as Map;
      final run1Result = (run1Summary['results'] as List).single as Map;
      expect(run1Result['storage_status'], 'notSaved');
      expect(run1Result.containsKey('file_path'), isFalse);
      expect(files.savedNames, hasLength(1));

      final afterRun1Status =
          (await controller.service.call('get_status', {})).data as Map;
      expect(afterRun1Status['save_output_to_local'], isTrue);
      expect(afterRun1Status['active_run_save_output_to_local'], isNull);

      // 4. Next Agent run captures true; mid-run switch to false does NOT stop
      // this run from saving locally.
      final run2Gate = api.enqueueGate();
      await controller.service.call('start_generation', {'count': 1});
      await run2Gate.started.future;
      await controller.setSaveOutputToLocal(false);
      final midRun2Status =
          (await controller.service.call('get_status', {})).data as Map;
      expect(midRun2Status['save_output_to_local'], isFalse);
      expect(midRun2Status['active_run_save_output_to_local'], isTrue);

      run2Gate.response.complete(ApiResponse(status: '200', data: zipBytes));
      final run2Summary =
          (await controller.service.call('wait_for_generation', {})).data
              as Map;
      final run2Result = (run2Summary['results'] as List).single as Map;
      expect(run2Result['storage_status'], 'saved');
      expect(run2Result['file_path'], isNotNull);
      expect(files.savedNames, hasLength(2));
    });

    test(
        'H-04: per-run isolation rejects overlapping start_generation during JPEG settlement and freezes ownedIdentities before manual runs',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final directory =
          await Directory.systemTemp.createTemp('casrand-h04-test-');
      final sessionRoot =
          await Directory.systemTemp.createTemp('casrand-h04-sessions-');
      final sessionDir =
          Directory('${sessionRoot.path}${Platform.pathSeparator}session-h04');
      final outputDir =
          await Directory.systemTemp.createTemp('casrand-h04-output-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
        if (await sessionRoot.exists()) {
          await sessionRoot.delete(recursive: true);
        }
        if (await outputDir.exists()) await outputDir.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final store = ConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      final samplePng = _png(64, 64);
      final archive = Archive()
        ..addFile(ArchiveFile('image_0.png', samplePng.length, samplePng));
      final zipBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);

      final files = _RecordingAgentFileService();
      final jpegEncoder = _ControllableJpegEncoder();
      final storage = GeneratedImageStorageService(
        desktopJpegSupported: true,
        jpegEncoder: jpegEncoder,
        fileService: files,
        sessionRootDirectoryProvider: () async => sessionRoot,
        sessionDirectoryProvider: () async => sessionDir,
      );
      final status = CommandStatus();
      GetIt.I.registerSingleton<PayloadConfig>(config);
      GetIt.I.registerSingleton<CommandStatus>(status);

      final genVm = GenerationPageViewmodel(
        apiService: _StubZipApiService(zipBytes),
        accountService: _NoopAccountService(),
        fileService: files,
        generatedImageStorage: storage,
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(genVm.dispose);

      config.generationCount = 1;
      config.generationIntervalSec = 0;
      config.settings
        ..debugApiEnabled = true
        ..outputFolderPath = outputDir.path
        ..imageSaveFormat = GeneratedImageSaveFormat.jpegWithMetadata;

      late final AgentControlController controller;
      controller = AgentControlController(
        preferences: HiveAgentControlPreferences(box),
        appVersion: '1.0.7',
        preferredPort: 0,
        discoveryDirectory: () async => directory,
        service: (_) => AgentControlService(
          payloadConfig: () => config,
          configService: () => store,
          generation: () => ViewmodelGenerationPort(genVm, status),
          saveOutputToLocal: () => controller.saveOutputToLocal,
          pollInterval: const Duration(milliseconds: 5),
        ),
      );
      addTearDown(controller.dispose);
      await controller.setSaveOutputToLocal(true);

      // Run 1 finishes generating, then pauses in JPEG encoding (settling).
      await controller.service.call('start_generation', {'count': 1});
      while (status.isGenerationActive.value ||
          status.isStopping.value ||
          jpegEncoder.calls.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(jpegEncoder.calls, hasLength(1));

      final settlingStatus =
          (await controller.service.call('get_status', {})).data as Map;
      expect(settlingStatus['generating'], isFalse);
      expect(settlingStatus['active_run_save_output_to_local'], isTrue);

      // Overlapping Agent start_generation is rejected while Run 1 settles.
      await expectLater(
        controller.service.call('start_generation', {'count': 1}),
        throwsA(
          isA<AgentControlException>()
              .having((e) => e.code, 'code', 'generation_in_progress')
              .having((e) => e.status, 'status', 409),
        ),
      );

      // Start a manual generation while Run 1's JPEG is STILL paused!
      genVm.startGeneration();
      while (status.isGenerationActive.value ||
          status.isStopping.value ||
          jpegEncoder.calls.length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(genVm.commandList, hasLength(2));
      final run1Title = genVm.commandList[0].value.title;

      // Finish ONLY Run 1's JPEG while manual Card 2 stays pending in encoder.
      jpegEncoder.calls[0].complete(GeneratedImageJpegEncodingResult(
        status: GeneratedImageJpegEncodingStatus.encoded,
        jpegBytes: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]),
        width: 64,
        height: 64,
        hasTransparency: false,
        metadataJson: null,
      ));

      final run1Summary = (await controller.service.call(
        'wait_for_generation',
        {'timeout_sec': 5},
      ))
          .data as Map;
      final run1Results = run1Summary['results'] as List;
      expect(run1Results, hasLength(1));
      expect(run1Results.single['title'], run1Title);
      expect(run1Results.single['storage_status'], 'jpegSaved');
      expect(run1Results.single['file_path'], endsWith('.jpg'));

      final postRun1Status =
          (await controller.service.call('get_status', {})).data as Map;
      expect(postRun1Status['active_run_save_output_to_local'], isNull);

      // Finish manual Card 2's JPEG, then run Agent Run 2 cleanly.
      jpegEncoder.calls[1].complete(GeneratedImageJpegEncodingResult(
        status: GeneratedImageJpegEncodingStatus.encoded,
        jpegBytes: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]),
        width: 64,
        height: 64,
        hasTransparency: false,
        metadataJson: null,
      ));
      while (storage.hasPendingWork) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      final run2Future = controller.service.call('start_generation', {
        'count': 1,
        'wait': true,
        'timeout_sec': 5,
      });
      while (jpegEncoder.calls.length < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      jpegEncoder.calls[2].complete(GeneratedImageJpegEncodingResult(
        status: GeneratedImageJpegEncodingStatus.encoded,
        jpegBytes: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]),
        width: 64,
        height: 64,
        hasTransparency: false,
        metadataJson: null,
      ));
      final run2Summary = (await run2Future).data as Map;
      final run2Results = run2Summary['results'] as List;
      expect(run2Results, hasLength(1));
      expect(run2Results.single['title'], genVm.commandList[2].value.title);
      expect(run2Results.single['storage_status'], 'jpegSaved');
    });

    test(
        'H-03 / AC-11: memory-only agent runs cap cleanly at 200 cards across n_samples=1, multi-sample, wait=true, and async polling',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);

      final directory =
          await Directory.systemTemp.createTemp('casrand-h03-test-');
      final sessionRoot =
          await Directory.systemTemp.createTemp('casrand-h03-sessions-');
      final outputDir =
          await Directory.systemTemp.createTemp('casrand-h03-output-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
        if (await sessionRoot.exists()) {
          await sessionRoot.delete(recursive: true);
        }
        if (await outputDir.exists()) await outputDir.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final store = ConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );

      final samplePng = _png(16, 16);
      Uint8List zipWithSamples(int n) {
        final archive = Archive();
        for (var i = 0; i < n; i++) {
          archive.addFile(
            ArchiveFile('image_$i.png', samplePng.length, samplePng),
          );
        }
        return Uint8List.fromList(ZipEncoder().encode(archive)!);
      }

      final singleZip = zipWithSamples(1);
      var currentZip = singleZip;
      final api = _DynamicAgentZipApiService(() => currentZip);
      final files = _RecordingAgentFileService();
      final storage = GeneratedImageStorageService(
        desktopJpegSupported: false,
        fileService: files,
        sessionRootDirectoryProvider: () async => sessionRoot,
      );
      final status = CommandStatus();
      GetIt.I.registerSingleton<PayloadConfig>(config);
      GetIt.I.registerSingleton<CommandStatus>(status);

      final genVm = GenerationPageViewmodel(
        apiService: api,
        accountService: _NoopAccountService(),
        fileService: files,
        generatedImageStorage: storage,
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(genVm.dispose);

      config.generationIntervalSec = 0;
      config.settings
        ..debugApiEnabled = true
        ..outputFolderPath = outputDir.path
        ..imageSaveFormat = GeneratedImageSaveFormat.png;

      late final AgentControlController controller;
      controller = AgentControlController(
        preferences: HiveAgentControlPreferences(box),
        appVersion: '1.0.7',
        preferredPort: 0,
        discoveryDirectory: () async => directory,
        service: (_) => AgentControlService(
          payloadConfig: () => config,
          configService: () => store,
          generation: () => ViewmodelGenerationPort(genVm, status),
          saveOutputToLocal: () => controller.saveOutputToLocal,
          pollInterval: const Duration(milliseconds: 5),
        ),
      );
      addTearDown(controller.dispose);

      // 1. n_samples = 1, wait = true, over-capacity (205)
      final run1 = (await controller.service.call('start_generation', {
        'count': 205,
        'wait': true,
        'timeout_sec': 30,
      }))
          .data as Map;
      expect(run1['retained_count'], 200);
      expect(run1['evicted_count'], 0);
      expect(run1['memory_capacity_reached'], isTrue);
      expect(run1['results'] as List, hasLength(200));
      expect(files.savedNames, isEmpty);

      // 2. n_samples = 3, wait = true, over-capacity (70 groups -> 198 cards)
      currentZip = singleZip;
      config.paramConfig.nSamples = 3;
      final run2 = (await controller.service.call('start_generation', {
        'count': 70,
        'wait': true,
        'timeout_sec': 30,
      }))
          .data as Map;
      expect(run2['retained_count'], 198);
      expect(run2['evicted_count'], 0);
      expect(run2['memory_capacity_reached'], isTrue);
      expect(run2['results'] as List, hasLength(198));
      expect(files.savedNames, isEmpty);

      // 3. Unlimited (count = 0), n_samples = 1, async polling (wait: false)
      currentZip = singleZip;
      config.paramConfig.nSamples = 1;
      final asyncStart = (await controller.service.call('start_generation', {
        'count': 0,
        'wait': false,
      }))
          .data as Map;
      expect(asyncStart['started'], isTrue);
      expect(asyncStart['unlimited'], isTrue);
      while (true) {
        final s = (await controller.service.call('get_status', {})).data as Map;
        if (s['generating'] == false &&
            s['active_run_save_output_to_local'] == null) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final asyncSummary =
          (await controller.service.call('wait_for_generation', {})).data
              as Map;
      expect(asyncSummary['retained_count'], 200);
      expect(asyncSummary['evicted_count'], 0);
      expect(asyncSummary['memory_capacity_reached'], isTrue);

      // 4. Local-save enabled: runs all 205, retains 200, evicts 5, cap=false
      await controller.setSaveOutputToLocal(true);
      final savedRun = (await controller.service.call('start_generation', {
        'count': 205,
        'wait': true,
        'timeout_sec': 30,
      }))
          .data as Map;
      expect(savedRun['retained_count'], 200);
      expect(savedRun['evicted_count'], 5);
      expect(savedRun['memory_capacity_reached'], isFalse);
      expect(files.savedNames, hasLength(205));
    });

    test(
        'H-01 & M-01: wait=true run A stays frozen across poll gap when run B starts and never detaches B listener',
        () async {
      final directory =
          await Directory.systemTemp.createTemp('casrand-agent-h01-poll-gap-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final store = ConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      config.settings.debugApiEnabled = true;

      final port = _FakeGenerationPort();
      final service = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => port,
        saveOutputToLocal: () => false,
        pollInterval: const Duration(milliseconds: 80),
      );
      addTearDown(service.dispose);

      // Start Run A with wait=true and a 80ms poll gap.
      final resultA = _FakeGenerationPort.resultCard('cmd-a');
      port.onStart = () {
        if (port.startCalls == 1) {
          port.views.add(resultA);
        }
      };
      final runAFuture = service.call('start_generation', {
        'count': 1,
        'wait': true,
        'timeout_sec': 5,
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Finish Run A during poll gap -> listener freezes Run A!
      port.active = false;
      port._notifier.notifyListeners();

      // Still inside poll gap: immediately check status (M-01: not active / not 409)
      // and start Run B with a new card.
      final statusBetween = (await service.call('get_status', {})).data as Map;
      expect(statusBetween['generating'], isFalse);
      expect(statusBetween['active_run_save_output_to_local'], isNull);

      const resultB = AgentResultView(
        identity: 'cmd-b',
        status: 'running',
        title: 'B.png',
        info: 'B',
        storagePhase: AgentResultStoragePhase.none,
      );
      port.onStart = () {
        port.views.add(resultB);
      };
      final runBStart = (await service.call('start_generation', {
        'count': 1,
        'wait': false,
      }))
          .data as Map;
      expect(runBStart['started'], isTrue);

      // Wait for Run A's wait=true call to wake up cleanly.
      final runA = (await runAFuture).data as Map;
      expect(runA['generating'], isFalse);
      expect(runA['retained_count'], 1);
      final runAResults = runA['results'] as List;
      expect(runAResults, hasLength(1));
      expect((runAResults.single as Map)['title'], 'cmd-a.png');

      // Run B's listener MUST STILL BE ATTACHED (A must not have detached it).
      port.views[1] = _FakeGenerationPort.resultCard('cmd-b');
      port.active = false;
      port._notifier.notifyListeners();
      final statusAfterB = (await service.call('get_status', {})).data as Map;
      expect(statusAfterB['generating'], isFalse);
      expect(statusAfterB['active_run_save_output_to_local'], isNull);

      // M-01: Run C starts immediately without spurious 409.
      port.onStart = () {};
      final runC = (await service.call('start_generation', {
        'count': 1,
        'wait': false,
      }))
          .data as Map;
      expect(runC['started'], isTrue);
      port.active = false;
      port._notifier.notifyListeners();
    });

    test(
        'M-02: start_generation awaits in-flight saveOutputToLocal write and uses persisted rollback policy when write fails',
        () async {
      final directory =
          await Directory.systemTemp.createTemp('casrand-agent-m02-save-race-');
      final outputDir = Directory('${directory.path}/out')..createSync();
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      final realBox = await Hive.openBox<dynamic>('savedBox');
      final putBox = _ControllablePutBox(realBox);
      final store = ConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(realBox),
      );
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final status = CommandStatus();
      GetIt.I.registerSingleton(status);
      GetIt.I.registerSingleton(config);
      final png =
          Uint8List.fromList(img.encodePng(img.Image(width: 8, height: 8)));
      final files = _RecordingAgentFileService();
      final storage = GeneratedImageStorageService(
        desktopJpegSupported: false,
        fileService: files,
      );
      addTearDown(() => storage.close(abandon: true));
      final singleZip = Uint8List.fromList(
        ZipEncoder().encode(
          Archive()..addFile(ArchiveFile('image_0.png', png.length, png)),
        )!,
      );
      final genVm = GenerationPageViewmodel(
        apiService: _StubZipApiService(singleZip),
        accountService: _NoopAccountService(),
        fileService: files,
        generatedImageStorage: storage,
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(genVm.dispose);
      config.generationIntervalSec = 0;
      config.settings
        ..debugApiEnabled = true
        ..outputFolderPath = outputDir.path
        ..imageSaveFormat = GeneratedImageSaveFormat.png;

      late final AgentControlController controller;
      controller = AgentControlController(
        preferences: HiveAgentControlPreferences(putBox),
        appVersion: '1.0.7',
        preferredPort: 0,
        discoveryDirectory: () async => directory,
        service: (_) => AgentControlService(
          payloadConfig: () => config,
          configService: () => store,
          generation: () => ViewmodelGenerationPort(genVm, status),
          saveOutputToLocal: () => controller.saveOutputToLocal,
          resolveSaveOutputToLocal: controller.resolveSaveOutputToLocal,
          pollInterval: const Duration(milliseconds: 5),
        ),
      );
      addTearDown(controller.dispose);

      // Start optimistic toggle to true while Hive write is paused and will fail.
      final writeGate = Completer<void>();
      putBox
        ..putGate = writeGate
        ..failAsync = true;
      final toggleFuture = controller.setSaveOutputToLocal(true);
      expect(controller.saveOutputToLocal, isTrue);

      final genFuture = controller.service.call('start_generation', {
        'count': 1,
        'wait': true,
        'timeout_sec': 10,
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Must NOT have started before preference write settles.
      expect(status.isGenerationActive.value, isFalse);

      writeGate.complete();
      await toggleFuture;
      final summary = (await genFuture).data as Map;
      expect(controller.saveOutputToLocal, isFalse);
      expect(summary['save_output_to_local'], isFalse);
      expect(files.savedNames, isEmpty);
    });

    test(
        'H-03, H-05, M-03 & L-02: rejects Agent mutations mid-drag/save, exposes effective counts and task docs, avoids Command refs, and uses storagePhase',
        () async {
      // L-02: storagePhase is authoritative over legacy status strings
      expect(
        const AgentResultView(
          identity: 'x',
          status: 'succeeded',
          title: 'x.png',
          info: 'x',
          storageStatus: 'futurePendingPhase',
          storagePhase: AgentResultStoragePhase.settling,
        ).isStorageSettling,
        isTrue,
      );
      expect(
        const AgentResultView(
          identity: 'y',
          status: 'succeeded',
          title: 'y.png',
          info: 'y',
          storageStatus: 'customTerminal',
          storagePhase: AgentResultStoragePhase.terminal,
        ).isStorageSettling,
        isFalse,
      );

      final directory =
          await Directory.systemTemp.createTemp('casrand-agent-h03-h05-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final store = _PausingConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final status = CommandStatus();
      GetIt.I.registerSingleton(status);
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton<ConfigService>(store);
      config.settings.debugApiEnabled = true;
      config.paramConfig.nSamples = 3;
      config.generationCount = 4;
      config.generationIntervalSec = 0;

      final png =
          Uint8List.fromList(img.encodePng(img.Image(width: 8, height: 8)));
      final tripleArchive = Archive();
      for (var i = 0; i < 3; i++) {
        tripleArchive.addFile(ArchiveFile('image_$i.png', png.length, png));
      }
      final tripleZip = Uint8List.fromList(ZipEncoder().encode(tripleArchive)!);
      final genVm = GenerationPageViewmodel(
        apiService: _StubZipApiService(tripleZip),
        accountService: _NoopAccountService(),
        fileService: _RecordingAgentFileService(),
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(genVm.dispose);

      final service = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => ViewmodelGenerationPort(genVm, status),
        pollInterval: const Duration(milliseconds: 5),
      );
      addTearDown(service.dispose);

      // H-05 tool schema + status fields
      final startTool =
          service.tools.firstWhere((t) => t.name == 'start_generation');
      expect(startTool.description, contains('generation tasks'));
      expect(startTool.description, contains('count × n_samples'));
      expect(File('docs/agent-control.md').readAsStringSync(),
          contains('count × n_samples'));

      final st = (await service.call('get_status', {})).data as Map;
      expect(st['generation_count'], 4);
      expect(st['n_samples'], 3);
      expect(st['effective_n_samples'], 3);
      expect(st['expected_image_count'], 12);

      // H-03 mid-drag blocks Agent start_generation & update_config
      genVm.beginNSamplesDrag();
      await genVm.setNSamples(8, save: false);
      await expectLater(
        () => service.call('start_generation', {'count': 1}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'generation_in_progress')
            .having((e) => e.status, 'status', 409)),
      );
      await expectLater(
        () => service.call('update_config', {
          'patch': {'generation_count': 2},
        }),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'generation_in_progress')
            .having((e) => e.status, 'status', 409)),
      );

      // Transition into paused save -> still blocks Agent, then failure rolls back cleanly
      final saveGate = Completer<void>();
      store
        ..saveGate = saveGate
        ..failNextSave = true;
      final commitFuture = genVm.commitNSamplesDrag(6);
      await Future<void>.delayed(Duration.zero);
      expect(genVm.isSavingNSamples, isTrue);
      await expectLater(
        () => service.call('start_generation', {'count': 1}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'generation_in_progress')),
      );
      saveGate.complete();
      expect(await commitFuture, isFalse);
      expect(config.paramConfig.nSamples, 3);

      // Now Agent can start cleanly with persisted nSamples=3
      final started = (await service.call('start_generation', {
        'count': 2,
        'wait': true,
        'timeout_sec': 5,
      }))
          .data as Map;
      expect(started['n_samples'], 3);
      expect(started['effective_n_samples'], 3);
      expect(started['expected_image_count'], 6);
    });

    test(
        'HIGH-01 & LOW-01: waiter-protected run survives >8 subsequent runs without mixing results, and value-ID map prunes evicted cards',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final directory =
          await Directory.systemTemp.createTemp('casrand-agent-high01-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final store = ConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      config.settings
        ..debugApiEnabled = true
        ..updatePrimaryApiKey('pst-test');

      final port = _FakeGenerationPort();
      final service = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => port,
        pollInterval: const Duration(milliseconds: 50),
      );
      addTearDown(service.dispose);

      // Start Run 1 with wait=true and let it finish inside the 50ms poll gap.
      port.onStart = () {
        port.views.add(_FakeGenerationPort.resultCard('run-1-only'));
      };
      final run1Future = service.call('start_generation', {
        'count': 1,
        'wait': true,
        'timeout_sec': 10,
      });
      await Future<void>.delayed(const Duration(milliseconds: 5));
      port.active = false;
      port._notifier.notifyListeners();

      // While Run 1's _waitUntilIdle waiter is still asleep, complete 10 more runs (2..11).
      for (var i = 2; i <= 11; i++) {
        port.onStart = () {
          port.views.add(_FakeGenerationPort.resultCard('run-$i'));
        };
        final r = (await service.call('start_generation', {
          'count': 1,
          'wait': false,
        }))
            .data as Map;
        expect(r['started'], isTrue);
        port.active = false;
        port._notifier.notifyListeners();
      }

      // Run 1 MUST return ONLY its own card (not pruned by the 8-run history cap).
      final run1 = (await run1Future).data as Map;
      expect(run1['retained_count'], 1);
      final run1Results = run1['results'] as List;
      expect(run1Results, hasLength(1));
      expect((run1Results.single as Map)['title'], 'run-1-only.png');

      // Evict older cards from page -> _valueResultIds prunes after runs age out.
      final countBeforePrune = service.debugValueResultIdCount;
      expect(countBeforePrune, 11);
      port.views.removeRange(0, 3);
      for (var i = 12; i <= 20; i++) {
        port.onStart = () {
          port.views.add(_FakeGenerationPort.resultCard('run-$i'));
        };
        await service.call('start_generation', {'count': 1, 'wait': false});
        port.active = false;
        port._notifier.notifyListeners();
      }
      // Runs 1..10 have aged out of 8-run retention; evicted cards run-1-only..run-3 are pruned.
      expect(service.debugValueResultIdCount, lessThan(20));
    });

    test(
        'HIGH-04, MEDIUM-01 & MEDIUM-04: rejects conflicting all-combinations count, handles Director/pending split status, and cancels pending start on stop_generation',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final directory =
          await Directory.systemTemp.createTemp('casrand-agent-high04-m01-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final store = ConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      config.settings
        ..debugApiEnabled = true
        ..updatePrimaryApiKey('pst-test');
      config.rootPromptConfig = PromptConfig(
        type: 'config',
        selectionMethod: 'all',
        shuffled: false,
        strs: [],
        prompts: [
          PromptConfig(
            selectionMethod: 'single_sequential',
            shuffled: false,
            strs: List.generate(10, (i) => 'tag-$i'),
            prompts: [],
          ),
        ],
      );
      config.paramConfig.nSamples = 4;
      config.generationCount = 2;
      config.lockToAllCombinations = true;
      expect(config.totalCombinationTaskCount, 10);

      final port = _FakeGenerationPort();
      final service = AgentControlService(
        payloadConfig: () => config,
        configService: () => store,
        generation: () => port,
        pollInterval: const Duration(milliseconds: 5),
      );
      addTearDown(service.dispose);

      // 1. Conflicting count=1 rejected with 409 all_combinations_conflict BEFORE starting.
      await expectLater(
        () => service.call('start_generation', {'count': 1}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'all_combinations_conflict')
            .having((e) => e.status, 'status', 409)
            .having((e) => e.message, 'message', contains('40'))),
      );
      expect(port.startCalls, 0);

      // Director Tools overrides lock_to_all_combinations -> get_status matches VM!
      config.activateBatchTool(BatchToolSnapshot.director(
        payload: const {
          'req_type': 'lineart',
          'image': 'src',
          'width': 1024,
          'height': 1024,
        },
        label: 'Line Art',
        outputWidth: 1024,
        outputHeight: 1024,
      ));
      config.generationCount = 2;
      port.effectiveSamples = 1;
      final directorStatus = (await service.call('get_status', {})).data as Map;
      expect(directorStatus['lock_to_all_combinations'], isFalse);
      expect(directorStatus['expected_image_count'], 2);
      config.deactivateBatchTool();

      // Pending split-inpaint check returns null effective/expected image counts.
      port.effectiveSamples = 4;
      port.splitInpaintPending = true;
      final pendingStatus = (await service.call('get_status', {})).data as Map;
      expect(pendingStatus['split_inpaint_pending'], isTrue);
      expect(pendingStatus['effective_n_samples'], isNull);
      expect(pendingStatus['expected_image_count'], isNull);
      port.splitInpaintPending = false;
      config.lockToAllCombinations = false;

      // 2. prepareForStart error fails cleanly with 409 start_failed and 0 starts.
      port.onPrepareForStart = () async {
        throw StateError('simulated split prep failure');
      };
      await expectLater(
        () => service.call('start_generation', {'count': 1}),
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'start_failed')
            .having((e) => e.status, 'status', 409)),
      );
      expect(port.startCalls, 0);

      // 3. stop_generation during _starting await cancels pending start before _port.start().
      final prepGate = Completer<void>();
      final prepEntered = Completer<void>();
      port.onPrepareForStart = () async {
        prepEntered.complete();
        await prepGate.future;
      };
      final pendingStart = service.call('start_generation', {'count': 1});
      final pendingExpectation = expectLater(
        pendingStart,
        throwsA(isA<AgentControlException>()
            .having((e) => e.code, 'code', 'start_cancelled')
            .having((e) => e.status, 'status', 409)),
      );
      await prepEntered.future;

      final midStatus = (await service.call('get_status', {})).data as Map;
      expect(midStatus['starting'], isTrue);
      expect(midStatus['busy'], isTrue);

      final stopFuture = service.call('stop_generation', {'wait': true});
      await Future<void>.delayed(const Duration(milliseconds: 10));
      prepGate.complete();

      final stopResult = (await stopFuture).data as Map;
      expect(stopResult['was_generating'], isTrue);
      expect(stopResult['cancelled_pending_start'], isTrue);
      await pendingExpectation;
      expect(port.startCalls, 0);
    });

    test(
        'queued multi-sample placeholders report running and wait_for_generation waits for all group sub-tasks',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);

      final directory =
          await Directory.systemTemp.createTemp('casrand-queued-test-');
      final sessionRoot =
          await Directory.systemTemp.createTemp('casrand-queued-sessions-');
      final outputDir =
          await Directory.systemTemp.createTemp('casrand-queued-output-');
      addTearDown(() async {
        await Hive.close();
        if (await directory.exists()) await directory.delete(recursive: true);
        if (await sessionRoot.exists()) {
          await sessionRoot.delete(recursive: true);
        }
        if (await outputDir.exists()) await outputDir.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>('savedBox');
      final store = ConfigService();
      final config = PayloadConfig.fromJson(
        await store.loadSavedConfigFromBox(box),
      );
      config.rootPromptConfig = PromptConfig(
        selectionMethod: 'single_sequential',
        strs: ['group_one', 'group_two'],
        prompts: [],
      );
      config.paramConfig
        ..model = 'nai-diffusion-5-full'
        ..nSamples = 3
        ..randomSeed = false
        ..seed = 900;
      config
        ..generationCount = 2
        ..generationIntervalSec = 0;
      config.settings
        ..debugApiEnabled = true
        ..parallelApiEnabled = true
        ..outputFolderPath = outputDir.path
        ..imageSaveFormat = GeneratedImageSaveFormat.png;

      final samplePng = _png(16, 16);
      final singleZip = Uint8List.fromList(
        ZipEncoder().encode(
          Archive()
            ..addFile(ArchiveFile('image_0.png', samplePng.length, samplePng)),
        )!,
      );
      final api = _ControllableZipApiService(singleZip);
      final gates = List.generate(6, (_) => api.enqueueGate());
      final files = _RecordingAgentFileService();
      final storage = GeneratedImageStorageService(
        desktopJpegSupported: false,
        fileService: files,
        sessionRootDirectoryProvider: () async => sessionRoot,
      );
      final status = CommandStatus();
      GetIt.I.registerSingleton<PayloadConfig>(config);
      GetIt.I.registerSingleton<CommandStatus>(status);

      final vm = GenerationPageViewmodel(
        apiService: api,
        accountService: _NoopAccountService(),
        fileService: files,
        generatedImageStorage: storage,
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(vm.dispose);

      late final AgentControlController controller;
      controller = AgentControlController(
        preferences: HiveAgentControlPreferences(box),
        appVersion: '1.0.7',
        preferredPort: 0,
        discoveryDirectory: () async => directory,
        service: (_) => AgentControlService(
          payloadConfig: () => config,
          configService: () => store,
          generation: () => ViewmodelGenerationPort(vm, status),
          saveOutputToLocal: () => controller.saveOutputToLocal,
          pollInterval: const Duration(milliseconds: 5),
        ),
      );
      await controller.setSaveOutputToLocal(false);
      addTearDown(controller.dispose);

      final waitFuture = controller.service.call('start_generation', {
        'count': 2,
        'wait': true,
        'timeout_sec': 30,
      });

      await gates[0].started.future;
      await Future<void>.delayed(const Duration(milliseconds: 5));

      // Debug mode uses 1 worker for 1st group of 3: slot 0 executing, slots 1..2 queued.
      final midData = (await controller.service.call('list_results', {})).data
          as Map<String, dynamic>;
      final midResults = midData['results'] as List;
      expect(midResults, hasLength(3));
      expect(
        midResults.map((r) => (r as Map)['status']),
        everyElement('running'),
      );

      for (final gate in gates) {
        await gate.started.future;
        gate.response.complete(ApiResponse(status: '200', data: singleZip));
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      final summary = (await waitFuture).data as Map;
      expect(summary['completed_count'], 2);
      expect(summary['retained_count'], 6);
      expect(summary['evicted_count'], 0);
      final doneResults = summary['results'] as List;
      expect(doneResults, hasLength(6));
      expect(
        doneResults.map((r) => (r as Map)['status']),
        everyElement('succeeded'),
      );

      // Stopping mid-group removes unstarted queued slots without falsely reporting them as evicted.
      config.paramConfig.nSamples = 4;
      config.generationCount = 1;
      final stopGates = List.generate(2, (_) => api.enqueueGate());
      final run2Future = controller.service.call('start_generation', {
        'count': 1,
        'wait': true,
        'timeout_sec': 30,
      });
      await stopGates[0].started.future;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final stopCall =
          controller.service.call('stop_generation', {'wait': false});
      stopGates[0]
          .response
          .complete(ApiResponse(status: '200', data: singleZip));
      await stopCall;
      final stopSummary = (await run2Future).data as Map;
      expect(stopSummary['retained_count'], 1);
      expect(stopSummary['evicted_count'], 0);
      expect(stopSummary['results'] as List, hasLength(1));
    });
  });

  group('AgentControlSettingsTiles', () {
    late Map<String, dynamic> translations;

    setUpAll(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/shared_preferences'),
        (call) async => call.method == 'getAll' ? <String, Object>{} : true,
      );
      await EasyLocalization.ensureInitialized();
      translations =
          json.decode(await rootBundle.loadString('assets/l10n/en.json'))
              as Map<String, dynamic>;
    });

    testWidgets('switch starts the server and reveals connection tiles',
        (tester) async {
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('casrand-agent-tiles-'),
      );
      final controller = AgentControlController(
        preferences: _MemoryPreferences(),
        appVersion: '1.0.0',
        preferredPort: 0,
        discoveryDirectory: () async => directory!,
        service: (_) => AgentControlService(
          payloadConfig: () => throw UnimplementedError(),
          configService: () => throw UnimplementedError(),
          generation: () => _FakeGenerationPort(),
        ),
      );
      await tester.pumpWidget(EasyLocalization(
        supportedLocales: const [Locale('en')],
        path: 'test',
        assetLoader: _MapAssetLoader(translations),
        fallbackLocale: const Locale('en'),
        startLocale: const Locale('en'),
        saveLocale: false,
        child: Builder(
          builder: (context) => MaterialApp(
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home: Scaffold(
              body: AgentControlSettingsTiles(controller: controller),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Allow agent control'), findsOneWidget);
      expect(find.byKey(const Key('agent-control-copy-command')), findsNothing);
      expect(find.byKey(const Key('agent-control-save-output')), findsNothing);

      await tester.runAsync(() => controller.setEnabled(true));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const Key('agent-control-copy-command')), findsOneWidget);
      expect(
          find.byKey(const Key('agent-control-save-output')), findsOneWidget);
      var saveTile = tester.widget<SwitchListTile>(
          find.byKey(const Key('agent-control-save-output')));
      expect(saveTile.value, isFalse);
      expect(find.textContaining(controller.mcpUrl!), findsOneWidget);

      await tester.tap(find.byKey(const Key('agent-control-save-output')));
      await tester.pumpAndSettle();
      expect(controller.saveOutputToLocal, isTrue);
      saveTile = tester.widget<SwitchListTile>(
          find.byKey(const Key('agent-control-save-output')));
      expect(saveTile.value, isTrue);

      await tester.tap(find.byKey(const Key('agent-control-save-output')));
      await tester.pumpAndSettle();
      expect(controller.saveOutputToLocal, isFalse);

      await tester.runAsync(() => controller.setEnabled(false));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('agent-control-copy-command')), findsNothing);
      expect(find.byKey(const Key('agent-control-save-output')), findsNothing);
      controller.dispose();
      await tester.runAsync(() => directory!.delete(recursive: true));
    });

    testWidgets(
        'save_output_to_local tile shows next-run hint and rolls back UI on persistence failure',
        (tester) async {
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('casrand-agent-tiles-fail-'),
      );
      await tester.runAsync(() async {
        Hive.init(directory!.path);
      });
      final realBox = await tester.runAsync(
        () => Hive.openBox<dynamic>('savedBox'),
      );
      final box = _ControllablePutBox(realBox!);
      final controller = AgentControlController(
        preferences: HiveAgentControlPreferences(box),
        appVersion: '1.0.7',
        preferredPort: 0,
        discoveryDirectory: () async => directory!,
        service: (_) => AgentControlService(
          payloadConfig: () => throw UnimplementedError(),
          configService: () => throw UnimplementedError(),
          generation: () => _FakeGenerationPort(),
        ),
      );
      await tester.runAsync(() => controller.setEnabled(true));

      await tester.pumpWidget(EasyLocalization(
        supportedLocales: const [Locale('en')],
        path: 'test',
        assetLoader: _MapAssetLoader(translations),
        fallbackLocale: const Locale('en'),
        startLocale: const Locale('en'),
        saveLocale: false,
        child: Builder(
          builder: (context) => MaterialApp(
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home: Scaffold(
              body: AgentControlSettingsTiles(controller: controller),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.textContaining('next agent run'), findsOneWidget);
      expect(find.textContaining('200 cards'), findsOneWidget);

      box.failAsync = true;
      await tester.tap(find.byKey(const Key('agent-control-save-output')));
      await tester.pumpAndSettle();

      expect(controller.saveOutputToLocal, isFalse);
      final saveTile = tester.widget<SwitchListTile>(
          find.byKey(const Key('agent-control-save-output')));
      expect(saveTile.value, isFalse);
      expect(find.textContaining('simulated async Hive put failure'),
          findsOneWidget);

      controller.dispose();
      await tester.runAsync(() async {
        await Hive.close();
        await directory!.delete(recursive: true);
      });
    });
  });
}

class _MapAssetLoader extends AssetLoader {
  const _MapAssetLoader(this.translations);

  final Map<String, dynamic> translations;

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async =>
      translations;
}

class _MemoryPreferences implements AgentControlPreferences {
  @override
  bool enabled = false;

  @override
  bool saveOutputToLocal = false;

  @override
  String? token;
}

class _FailingSaveConfigService extends ConfigService {
  _FailingSaveConfigService({
    required Box<dynamic> saveBox,
    required String currentUuid,
    required Map<String, SavedConfigInfo> configIndex,
  }) {
    this.saveBox = saveBox;
    this.currentUuid = currentUuid;
    this.configIndex = configIndex;
  }

  @override
  Future<void> saveConfig(Map<String, dynamic> jsonData) {
    return Future<void>.error(StateError('simulated disk full'));
  }
}

class _PausedSaveConfigService extends ConfigService {
  _PausedSaveConfigService({
    required Box<dynamic> saveBox,
    required String currentUuid,
    required Map<String, SavedConfigInfo> configIndex,
    required this.onSaveStart,
    required this.gate,
  }) {
    this.saveBox = saveBox;
    this.currentUuid = currentUuid;
    this.configIndex = configIndex;
  }

  final VoidCallback onSaveStart;
  final Completer<void> gate;

  @override
  Future<void> saveConfig(Map<String, dynamic> jsonData) async {
    onSaveStart();
    await gate.future;
    await super.saveConfig(jsonData);
  }
}

class _StubNoopApiService extends ApiService {
  int calls = 0;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    calls++;
    return ApiResponse(status: '500', data: Uint8List(0));
  }
}

class _PausingPutAllBox implements Box<dynamic> {
  _PausingPutAllBox(
    this.delegate, {
    required this.pauseOnCall,
    required this.onPaused,
    required this.gate,
    this.failOnCall,
  });

  final Box<dynamic> delegate;
  final int pauseOnCall;
  final int? failOnCall;
  final VoidCallback onPaused;
  final Completer<void> gate;
  int putAllCalls = 0;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      delegate.get(key, defaultValue: defaultValue);

  @override
  bool containsKey(dynamic key) => delegate.containsKey(key);

  @override
  Iterable<dynamic> get keys => delegate.keys;

  @override
  Future<void> put(dynamic key, dynamic value) => delegate.put(key, value);

  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) async {
    final callNumber = ++putAllCalls;
    if (failOnCall == callNumber) {
      throw StateError('simulated rollback putAll failure');
    }
    if (pauseOnCall == callNumber) {
      onPaused();
      await gate.future;
    }
    await delegate.putAll(entries);
  }

  @override
  Future<void> delete(dynamic key) => delegate.delete(key);

  @override
  Future<void> compact() => delegate.compact();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected Box call: $invocation');
}

class _ThrowingEntryGenerationPort extends _FakeGenerationPort {
  bool throwOnEntry = true;

  @override
  void beginConfigMutation() {
    if (throwOnEntry) throw StateError('simulated lock entry error');
    super.beginConfigMutation();
  }
}

class _NoopAccountService extends AccountService {
  @override
  Future<SubscriptionInfo?> fetchSubscription({
    required String token,
    required String proxy,
    bool forceRefresh = false,
  }) async =>
      null;
}

class _ControllableApiGate {
  final Completer<void> started = Completer<void>();
  final Completer<ApiResponse> response = Completer<ApiResponse>();
}

class _ControllableZipApiService extends ApiService {
  _ControllableZipApiService(this.defaultZipBytes);

  final Uint8List defaultZipBytes;
  final List<_ControllableApiGate> _gates = [];

  _ControllableApiGate enqueueGate() {
    final gate = _ControllableApiGate();
    _gates.add(gate);
    return gate;
  }

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    if (_gates.isNotEmpty) {
      final gate = _gates.removeAt(0);
      if (!gate.started.isCompleted) gate.started.complete();
      return gate.response.future;
    }
    return ApiResponse(status: '200', data: defaultZipBytes);
  }
}

class _DynamicAgentZipApiService extends ApiService {
  _DynamicAgentZipApiService(this.zipProvider);

  final Uint8List Function() zipProvider;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async =>
      ApiResponse(status: '200', data: zipProvider());
}

class _StubZipApiService extends ApiService {
  _StubZipApiService(this.zipBytes);

  final Uint8List zipBytes;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async =>
      ApiResponse(status: '200', data: zipBytes);
}

class _RecordingAgentFileService extends FileService {
  final List<String> savedNames = [];

  @override
  Future<GeneratedImageSaveResult> saveGeneratedImage(
    Uint8List bytes,
    String fileName,
    String saveDir,
  ) async {
    savedNames.add(fileName);
    return GeneratedImageSaveResult(
      destination: GeneratedImageSaveDestination.fileSystem,
      path: '/fake-output/$fileName',
    );
  }
}

class _ControllablePutBox implements Box<dynamic> {
  _ControllablePutBox(this.delegate);

  final Box<dynamic> delegate;
  bool failSync = false;
  bool failAsync = false;
  Completer<void>? putGate;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      delegate.get(key, defaultValue: defaultValue);

  @override
  Future<void> put(dynamic key, dynamic value) {
    if (failSync) {
      throw StateError('simulated sync Hive put failure');
    }
    return _putAsync(key, value);
  }

  Future<void> _putAsync(dynamic key, dynamic value) async {
    final gate = putGate;
    if (gate != null) {
      putGate = null;
      await gate.future;
    }
    if (failAsync) {
      throw StateError('simulated async Hive put failure');
    }
    await delegate.put(key, value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected Box call: $invocation');
}

class _PausingConfigService extends ConfigService {
  Completer<void>? saveGate;
  bool failNextSave = false;

  @override
  Future<void> saveConfig(Map<String, dynamic> jsonData) async {
    final gate = saveGate;
    if (gate != null) {
      saveGate = null;
      await gate.future;
    }
    if (failNextSave) {
      failNextSave = false;
      throw StateError('simulated save error');
    }
    await super.saveConfig(jsonData);
  }
}

class _ControllableJpegEncoder implements GeneratedImageJpegEncoder {
  final List<Completer<GeneratedImageJpegEncodingResult>> calls = [];

  @override
  Future<GeneratedImageJpegEncodingResult> encode(
    Uint8List pngBytes, {
    bool includeMetadata = true,
  }) {
    final completer = Completer<GeneratedImageJpegEncodingResult>();
    calls.add(completer);
    return completer.future;
  }
}

class _CountingJpegEncoder implements GeneratedImageJpegEncoder {
  int calls = 0;

  @override
  Future<GeneratedImageJpegEncodingResult> encode(
    Uint8List pngBytes, {
    bool includeMetadata = true,
  }) async {
    calls++;
    return const GeneratedImageJpegEncodingResult(
      status: GeneratedImageJpegEncodingStatus.failed,
      jpegBytes: null,
      width: 0,
      height: 0,
      hasTransparency: false,
      metadataJson: null,
    );
  }
}
