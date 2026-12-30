import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:easy_localization/easy_localization.dart';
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
import 'package:nai_casrand/data/services/api_service.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'package:nai_casrand/ui/agent_control/agent_control_settings_tiles.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';
import 'package:get_it/get_it.dart';

class _FakeGenerationPort implements AgentGenerationPort {
  bool active = false;
  bool stopping = false;
  bool busy = false;
  bool refuseStart = false;
  int completed = 0;
  int startCalls = 0;
  int mutationDepth = 0;
  final List<AgentResultView> views = [];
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
  List<AgentResultView> get results => List.unmodifiable(views);

  @override
  void start() {
    startCalls++;
    if (refuseStart) return;
    active = true;
    onStart?.call();
  }

  @override
  void stop() => active = false;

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
      controller.dispose();
      await directory.delete(recursive: true);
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

      await tester.runAsync(() => controller.setEnabled(true));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const Key('agent-control-copy-command')), findsOneWidget);
      expect(find.textContaining(controller.mcpUrl!), findsOneWidget);

      await tester.runAsync(() => controller.setEnabled(false));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('agent-control-copy-command')), findsNothing);
      controller.dispose();
      await tester.runAsync(() => directory!.delete(recursive: true));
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
