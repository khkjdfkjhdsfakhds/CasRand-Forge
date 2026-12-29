import 'dart:async';
import 'dart:convert';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/data/models/api_request.dart';
import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/image_handoff_coordinator.dart';
import 'package:nai_casrand/data/models/metadata_import_options.dart';
import 'package:nai_casrand/data/models/navigation_request.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/prompt_token_snapshot.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/services/api_service.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/data/use_cases/generate_payload_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_director_tool_request_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'package:nai_casrand/ui/core/widgets/prompt_mode_switch_button.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';
import 'package:nai_casrand/ui/i2i_page/view_models/i2i_page_viewmodel.dart';
import 'package:nai_casrand/ui/navigation/view_models/metadata_drop_area_viewmodel.dart';
import 'package:nai_casrand/ui/navigation/widgets/image_import_dialog.dart';
import 'package:nai_casrand/ui/navigation/widgets/metadata_drop_area.dart';
import 'package:nai_casrand/ui/parameters_config/view_models/parameters_config_viewmodel.dart';
import 'package:nai_casrand/ui/parameters_config/widgets/parameters_conifg_view.dart';
import 'package:nai_casrand/ui/prompt_assistance/prompt_editing_assistance.dart';
import 'package:nai_casrand/ui/prompt_tab/view_models/prompt_tab_viewmodel.dart';
import 'package:nai_casrand/ui/prompt_tab/widgets/prompt_tab_view.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import 'drop_test_fakes.dart';

PromptConfig _prompt(String text, {String comment = 'root'}) => PromptConfig(
      comment: comment,
      shuffled: false,
      strs: [text],
      prompts: [],
    );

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
    characterConfigList: [],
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
      randomSeed: true,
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
    characterConfigList: [],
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
  final importedFixed = GenerationProfile(
    rootPromptConfig: PayloadConfig.fixedPromptConfig('IMPORTED'),
    negativePromptConfig:
        PayloadConfig.fixedPromptConfig('IMPORTED_NEG', negative: true),
    characterConfigList: [],
    savedPromptConfigList: [],
    paramConfig: ParamConfig(
      model: 'nai-diffusion-5-full',
      steps: 31,
      scale: 7.1,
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
    overridePrompt: 'IMPORTED',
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
    fixedProfile: importedFixed,
    usingImportedFixedProfile: false,
  );
}

BatchToolSnapshot _enhanceTool(ParamConfig params) => BatchToolSnapshot.enhance(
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
      parameters: params,
      upscale: false,
      outputWidth: 512,
      outputHeight: 512,
    );

BatchToolSnapshot _directorTool() => BatchToolSnapshot.director(
      payload: const {
        'req_type': 'lineart',
        'image': 'aW1hZ2U=',
        'width': 512,
        'height': 512,
      },
      label: 'Line Art',
      outputWidth: 512,
      outputHeight: 512,
    );

Uint8List _solidPng() {
  final im = img.Image(width: 16, height: 16);
  img.fill(im, color: img.ColorRgb8(40, 80, 120));
  return Uint8List.fromList(img.encodePng(im));
}

class _GatedDirectorPrepUseCase extends PrepareDirectorToolRequestUseCase {
  final Completer<void> gate;
  const _GatedDirectorPrepUseCase(this.gate);

  @override
  Future<PreparedDirectorToolImage> call({
    required Uint8List imageBytes,
    required int width,
    required int height,
  }) async {
    await gate.future;
    return PreparedDirectorToolImage(
      imageB64: base64Encode(imageBytes),
      width: width,
      height: height,
      imageBytes: imageBytes,
    );
  }
}

class _RecordingFailureApiService extends ApiService {
  final List<Map<String, dynamic>> payloads = [];
  final Completer<void> firstCallCompleted = Completer<void>();

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    payloads.add(
      jsonDecode(jsonEncode(request.payload)) as Map<String, dynamic>,
    );
    if (!firstCallCompleted.isCompleted) {
      firstCallCompleted.complete();
    }
    return ApiResponse(
      status: '500',
      data: Uint8List.fromList(
        utf8.encode('{"statusCode":500,"message":"audit failure"}'),
      ),
    );
  }
}

class _TestAssetLoader extends AssetLoader {
  final Map<String, dynamic> translations;
  const _TestAssetLoader(this.translations);
  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async =>
      translations;
}

Widget _localizedHost(Map<String, dynamic> translations, Widget child) {
  return EasyLocalization(
    key: UniqueKey(),
    supportedLocales: const [Locale('en')],
    path: 'test',
    assetLoader: _TestAssetLoader(translations),
    fallbackLocale: const Locale('en'),
    startLocale: const Locale('en'),
    saveLocale: false,
    child: Builder(
      builder: (context) => MaterialApp(
        localizationsDelegates: context.localizationDelegates,
        supportedLocales: context.supportedLocales,
        locale: context.locale,
        home: Scaffold(body: child),
      ),
    ),
  );
}

class _DelayedImageDropFile implements DataReaderFile {
  final Uint8List bytes;
  final Completer<void> gate;
  bool readCompleted = false;
  _DelayedImageDropFile(this.bytes, this.gate);

  @override
  String? get fileName => 'delayed.png';

  @override
  int? get fileSize => bytes.length;

  @override
  Future<Uint8List> readAll() async {
    await gate.future;
    readCompleted = true;
    return bytes;
  }

  @override
  Stream<Uint8List> getStream() => Stream.fromFuture(readAll());

  @override
  void close() {}
}

class _DelayedDropReader extends DataReader {
  final _DelayedImageDropFile file;
  _DelayedDropReader(this.file);

  @override
  List<DataFormat> getFormats(List<DataFormat> allFormats) => allFormats;

  @override
  ReadProgress? getValue<T extends Object>(
    ValueFormat<T> format,
    AsyncValueChanged<T?> onValue, {
    ValueChanged<Object>? onError,
  }) =>
      null;

  @override
  ReadProgress? getFile(
    FileFormat? format,
    AsyncValueChanged<DataReaderFile> onFile, {
    ValueChanged<Object>? onError,
    bool allowVirtualFiles = true,
    bool synthesizeFilesFromURIs = true,
  }) {
    unawaited(Future<void>.sync(() => onFile(file)));
    return null;
  }

  @override
  bool isSynthesized(DataFormat format) => false;

  @override
  bool isVirtual(DataFormat format) => false;

  @override
  List<PlatformFormat> get platformFormats => const [];

  @override
  Future<String?> getSuggestedName() async => 'delayed.png';

  @override
  Future<VirtualFileReceiver?> getVirtualFileReceiver(
          {FileFormat? format}) async =>
      null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Batch tool lifecycle & restore (T09, T10)', () {
    test(
        'Enhance -> Director -> Enhance -> exit restores schemeFixed A_FIXED without overwriting first entry',
        () {
      final config = _fiveTargetConfig()
        ..setPromptSchemeMode(0, PromptMode.fixed);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptScheme.name, 'A');

      config.activateBatchTool(_enhanceTool(config.paramConfig));
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.settings.generationCount, 8);

      config.activateBatchTool(_directorTool());
      expect(config.generationTarget, GenerationTarget.importedFixed);

      config.activateBatchTool(_enhanceTool(config.fixedProfile.paramConfig));
      expect(config.generationTarget, GenerationTarget.importedFixed);

      config.deactivateBatchTool();
      expect(config.activeBatchTool, isNull);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptScheme.name, 'A');
      expect(config.currentPromptScheme.mode, PromptMode.fixed);
      expect(config.rootPromptConfig.strs, ['A_FIXED']);
      expect(config.settings.generationCount, 4);
      expect(config.settings.generationIntervalSec, 2);
      expect(
          config.promptSchemes[0].profile.rootPromptConfig.strs, ['A_RANDOM']);
    });

    test(
        'entering tool from importedFixed keeps importedFixed active on exit without changing any scheme mode',
        () {
      final config = _fiveTargetConfig()..activateImportedFixedProfile();
      expect(config.promptSchemes[0].mode, PromptMode.random);
      expect(config.promptSchemes[1].mode, PromptMode.fixed);

      config.activateBatchTool(_enhanceTool(config.paramConfig));
      config.fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('EDITED_DURING_ENHANCE');
      config.deactivateBatchTool();

      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.rootPromptConfig.strs, ['EDITED_DURING_ENHANCE']);
      expect(config.promptSchemes[0].mode, PromptMode.random);
      expect(config.promptSchemes[1].mode, PromptMode.fixed);
    });

    test(
        'restores exact prior scheme by object identity across moves and deletions of other schemes',
        () {
      final config = _fiveTargetConfig()..selectPromptScheme(1); // B_FIXED
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptScheme.name, 'B');

      config.activateBatchTool(_enhanceTool(config.paramConfig));
      config.movePromptScheme(1, 0); // B moves from index 1 -> index 0
      expect(config.promptSchemes.map((s) => s.name), ['B', 'A']);
      config.deletePromptScheme(1); // Delete A

      config.deactivateBatchTool();
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptScheme.name, 'B');
      expect(config.currentPromptSchemeIndex, 0);
      expect(config.rootPromptConfig.strs, ['B_FIXED']);
      expect(config.settings.generationCount, 6);
    });

    test(
        'deleting the prior scheme while tool is active falls back safely without altering remaining scheme mode',
        () {
      final config = _fiveTargetConfig();
      config.setPromptSchemeMode(1, PromptMode.random); // B is random
      config.setPromptSchemeMode(0, PromptMode.fixed); // A is fixed
      config.selectPromptScheme(0); // A_FIXED

      config.activateBatchTool(_enhanceTool(config.paramConfig));
      config.deletePromptScheme(0); // Delete A while tool is active
      expect(config.promptSchemes.map((s) => s.name), ['B']);

      config.deactivateBatchTool();
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(config.currentPromptScheme.name, 'B');
      expect(config.currentPromptScheme.mode, PromptMode.random);
      expect(config.rootPromptConfig.strs, ['B_RANDOM']);
      expect(config.settings.generationCount, 5);
    });

    test(
        'resetTransientConfigs and loadJson clear batch tool restore state cleanly',
        () {
      final config = _fiveTargetConfig(); // Starts on A_RANDOM
      config.activateBatchTool(_enhanceTool(config.paramConfig));
      config.resetTransientConfigs();
      expect(config.batchToolKind, isNull);
      // Calling deactivateBatchTool after resetTransientConfigs must not jump back to A_RANDOM.
      config.activateImportedFixedProfile();
      config.deactivateBatchTool();
      expect(config.generationTarget, GenerationTarget.importedFixed);

      final config2 = _fiveTargetConfig(); // Starts on A_RANDOM
      final savedJson =
          jsonDecode(jsonEncode(config2.toJson())) as Map<String, dynamic>;
      config2.activateBatchTool(_enhanceTool(config2.paramConfig));
      config2.loadJson(savedJson);
      expect(config2.batchToolKind, isNull);
      config2.activateImportedFixedProfile();
      config2.deactivateBatchTool();
      expect(config2.generationTarget, GenerationTarget.importedFixed);
    });

    test(
        'PayloadConfig.setI2iEnabled(true) deactivates active batch tool with restoreI2i: false',
        () {
      final config = _fiveTargetConfig()
        ..setPromptSchemeMode(0, PromptMode.fixed);
      config.i2iConfig.setPreparedImage(_solidPng(), width: 16, height: 16);
      config.i2iEnabled = false;

      config.activateBatchTool(_enhanceTool(config.paramConfig));
      expect(config.i2iEnabled, isFalse);

      config.setI2iEnabled(true);
      expect(config.batchToolKind, isNull);
      expect(config.i2iEnabled, isTrue);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptScheme.name, 'A');
    });

    testWidgets(
        'ImageHandoffCoordinator i2i and inpaint handoffs restore schemeFixed without reverting i2iEnabled',
        (tester) async {
      for (final isInpaint in [false, true]) {
        final config = _fiveTargetConfig()
          ..setPromptSchemeMode(0, PromptMode.fixed);
        config.activateBatchTool(_enhanceTool(config.paramConfig));
        final navigation = NavigationRequest();
        final handoff = ImageHandoffCoordinator(
          payloadConfig: config,
          navigation: navigation,
          readDimensions: (_) async =>
              const ImageDimensions(width: 16, height: 16),
          createPreview: (bytes, _) async => bytes,
        );
        handoff.addListener(tester.binding.scheduleFrame);
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        final bytes = _solidPng();
        final started = isInpaint
            ? handoff.sendToInpaint(bytes)
            : handoff.useAsBaseImage(bytes);
        expect(started, isTrue);
        await tester.pumpAndSettle();

        expect(config.batchToolKind, isNull);
        expect(config.i2iEnabled, isTrue);
        expect(config.generationTarget, GenerationTarget.schemeFixed);
        expect(config.currentPromptScheme.name, 'A');
        handoff.dispose();
      }
    });

    test(
        'I2iPageViewmodel.loadImageBytes passes restoreI2i: false so manual disable is respected',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig()
        ..setPromptSchemeMode(0, PromptMode.fixed);
      final initialBytes = _solidPng();
      config.i2iConfig.setPreparedImage(initialBytes, width: 16, height: 16);
      config.setI2iEnabled(true);
      config.activateBatchTool(_enhanceTool(config.paramConfig));
      // User manually disabled i2i while in Enhance before replacing image.
      config.setI2iEnabled(false);
      GetIt.I.registerSingleton(config);

      final vm = I2iPageViewmodel();
      addTearDown(vm.dispose);
      expect(vm.loadImageBytes(_solidPng()), isTrue);
      expect(config.batchToolKind, isNull);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.i2iEnabled, isFalse);
    });

    test(
        'sendToolToBatch bumps importedFixedRevision, resolves schemeFixed via _toolPromptConfig, and invalidates token snapshots',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig()..activateImportedFixedProfile();
      config.fixedProfile.paramConfig.model = 'nai-diffusion-5-full';
      final tokens = PromptTokenSnapshots();
      addTearDown(tokens.dispose);
      final ticket = tokens.begin(config);
      tokens.record(
        config,
        ticket,
        GeneratePayloadUseCase(payloadConfig: config)().payload,
      );
      expect(tokens.latest(config), isNotNull);

      // Switch to A_FIXED (schemeFixed), then send Enhance and Director.
      config.selectPromptScheme(0);
      config.setPromptSchemeMode(0, PromptMode.fixed);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      final png = _solidPng();
      config.enhanceConfig.setPreparedImage(png, width: 16, height: 16);
      config.directorToolConfig
        ..setPreparedImage(png, width: 16, height: 16)
        ..setType('colorize')
        ..setOverrideEnabled(true)
        ..setOverridePrompt('DIRECTOR_OVERRIDE');

      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(CommandStatus());
      final vm = GenerationPageViewmodel(
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(vm.dispose);

      final rev0 = config.importedFixedRevision;
      expect(await vm.sendToolToBatch(BatchToolKind.enhance), isTrue,
          reason: '${vm.toolBatchError}');
      expect(config.importedFixedRevision, rev0 + 1);
      expect(config.rootPromptConfig.strs, ['A_FIXED']);
      expect(config.generationTarget, GenerationTarget.importedFixed);

      // Exit tool restores A_FIXED.
      config.deactivateBatchTool();
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.rootPromptConfig.strs, ['A_FIXED']);

      // Re-enter from importedFixed with cached snapshot, then send Director.
      config.activateImportedFixedProfile();
      final ticket2 = tokens.begin(config);
      tokens.record(
        config,
        ticket2,
        GeneratePayloadUseCase(payloadConfig: config)().payload,
      );
      expect(tokens.latest(config), isNotNull);

      final rev1 = config.importedFixedRevision;
      expect(await vm.sendToolToBatch(BatchToolKind.director), isTrue,
          reason: '${vm.toolBatchError}');
      expect(config.importedFixedRevision, rev1 + 1);
      expect(config.rootPromptConfig.strs, ['DIRECTOR_OVERRIDE']);
      expect(tokens.latest(config), isNull);
    });

    test(
        'sendToolToBatch aborts cleanly without mutation when scheme, config, or source changes mid-flight',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig();
      final png = _solidPng();
      config.enhanceConfig.setPreparedImage(png, width: 16, height: 16);
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(CommandStatus());

      // 1. Scheme switches mid-flight during preparationFeedbackBarrier.
      var gate = Completer<void>();
      var vm = GenerationPageViewmodel(
        preparationFeedbackBarrier: () => gate.future,
      );
      final revBefore = config.importedFixedRevision;
      final sending1 = vm.sendToolToBatch(BatchToolKind.enhance);
      config.selectPromptScheme(1);
      gate.complete();
      expect(await sending1, isFalse);
      expect(vm.toolBatchError, isNull);
      expect(config.activeBatchTool, isNull);
      expect(config.importedFixedRevision, revBefore);
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);
      vm.dispose();

      // 2. Source image removed mid-flight during preparationFeedbackBarrier.
      gate = Completer<void>();
      vm = GenerationPageViewmodel(
        preparationFeedbackBarrier: () => gate.future,
      );
      final sending2 = vm.sendToolToBatch(BatchToolKind.enhance);
      config.enhanceConfig.removeImage();
      gate.complete();
      expect(await sending2, isFalse);
      expect(vm.toolBatchError, isNull);
      expect(config.activeBatchTool, isNull);
      expect(config.importedFixedRevision, revBefore);
      vm.dispose();

      // 3. Director prep awaits while loadJson replaces profiles.
      config.directorToolConfig
        ..setPreparedImage(png, width: 16, height: 16)
        ..setType('colorize')
        ..setOverrideEnabled(true)
        ..setOverridePrompt('STALE_DIRECTOR');
      final directorGate = Completer<void>();
      vm = GenerationPageViewmodel(
        preparationFeedbackBarrier: () async {},
        prepareDirectorToolRequest: _GatedDirectorPrepUseCase(directorGate),
      );
      final snapshotJson =
          jsonDecode(jsonEncode(config.toJson())) as Map<String, dynamic>;
      final sending3 = vm.sendToolToBatch(BatchToolKind.director);
      await Future<void>.delayed(Duration.zero);
      config.loadJson(snapshotJson);
      final revAfterLoad = config.importedFixedRevision;
      directorGate.complete();
      expect(await sending3, isFalse);
      expect(vm.toolBatchError, isNull);
      expect(config.activeBatchTool, isNull);
      expect(config.importedFixedRevision, revAfterLoad);
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);
      vm.dispose();
    });

    test(
        'Director batch tool never expands __xxx__ templates in fixed mode even with legacy saved list',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig();
      config.fixedProfile.savedPromptConfigList = [
        _prompt('expanded_legacy', comment: 'tmpl'),
      ];
      config.activateBatchTool(
        BatchToolSnapshot.director(
          payload: const {
            'req_type': 'colorize',
            'image': 'aW1hZ2U=',
            'width': 512,
            'height': 512,
            'prompt': 'initial',
            'defry': 0,
          },
          label: 'Colorize',
          outputWidth: 512,
          outputHeight: 512,
        ),
      );
      config.rootPromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__');
      final api = _RecordingFailureApiService();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(CommandStatus());
      final vm = GenerationPageViewmodel(
        apiService: api,
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(vm.dispose);

      final cmd = vm.createGenerationCommand(
        workerIndex: 0,
        toolSnapshot: config.activeBatchTool,
      );
      cmd.execute();
      await api.firstCallCompleted.future;
      expect(api.payloads, hasLength(1));
      expect(api.payloads.single['prompt'], '__tmpl__');
      cmd.dispose();
    });

    test(
        'T17: Enhance batch tool never expands __xxx__ templates in base, negative, or character prompts even with legacy saved list',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig()..activateImportedFixedProfile();
      config.fixedProfile.paramConfig.model = 'nai-diffusion-5-full';
      config.fixedProfile.savedPromptConfigList = [
        _prompt('expanded_legacy', comment: 'tmpl'),
      ];
      config.fixedProfile.characterConfigList = [
        CharacterConfig.fromEmpty()
          ..enabled = true
          ..positivePromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__')
          ..negativePromptConfig =
              PayloadConfig.fixedPromptConfig('__tmpl__', negative: true),
      ];
      config.activateBatchTool(_enhanceTool(config.paramConfig));
      config.rootPromptConfig = PayloadConfig.fixedPromptConfig('__tmpl__');
      config.negativePromptConfig =
          PayloadConfig.fixedPromptConfig('__tmpl__', negative: true);

      final api = _RecordingFailureApiService();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(CommandStatus());
      final vm = GenerationPageViewmodel(
        apiService: api,
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(vm.dispose);

      final cmd = vm.createGenerationCommand(
        workerIndex: 0,
        toolSnapshot: config.activeBatchTool,
      );
      cmd.execute();
      await api.firstCallCompleted.future;
      expect(api.payloads, hasLength(1));
      final sent = api.payloads.single;
      expect(sent['input'], contains('__tmpl__'));
      expect(sent['input'], isNot(contains('expanded_legacy')));
      final params = sent['parameters'] as Map<String, dynamic>;
      expect(params['negative_prompt'], '__tmpl__');
      final chars = params['characterPrompts'] as List<dynamic>;
      expect((chars[0] as Map<String, dynamic>)['prompt'], '__tmpl__');
      expect((chars[0] as Map<String, dynamic>)['uc'], '__tmpl__');
      cmd.dispose();
    });
  });

  group('ViewModel profile boundaries (T06, T07)', () {
    late Map<String, dynamic> translations;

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
    });

    test(
        'ParametersConfigViewmodel.setNegativePrompt writes only to bound profile when profile != null',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig(); // Active: A_RANDOM
      GetIt.I.registerSingleton(config);

      final boundFixedVm = ParametersConfigViewmodel(
        profile: config.promptSchemes[1].fixedProfile,
        mode: PromptMode.fixed,
      );
      addTearDown(boundFixedVm.dispose);
      boundFixedVm.setNegativePrompt('B_FIXED_NEW_NEG');

      expect(config.promptSchemes[1].fixedProfile.negativePromptConfig.strs,
          ['B_FIXED_NEW_NEG']);
      expect(config.promptSchemes[1].fixedProfile.paramConfig.negativePrompt,
          'B_FIXED_NEW_NEG');
      // Active scheme A_RANDOM and importedFixed must be untouched!
      expect(config.promptSchemes[0].profile.negativePromptConfig.strs,
          ['A_RANDOM_NEG']);
      expect(config.promptSchemes[0].profile.paramConfig.negativePrompt,
          'A_RANDOM_PARAM_NEG');
      expect(config.fixedProfile.negativePromptConfig.strs, ['IMPORTED_NEG']);

      // Also when bound to inactive random profile.
      final boundRandomVm = ParametersConfigViewmodel(
        profile: config.promptSchemes[1].profile,
        mode: PromptMode.random,
      );
      addTearDown(boundRandomVm.dispose);
      boundRandomVm.setNegativePrompt('B_RANDOM_NEW_NEG');
      expect(config.promptSchemes[1].profile.negativePromptConfig.strs,
          ['B_RANDOM_NEW_NEG']);
      expect(config.promptSchemes[1].profile.paramConfig.negativePrompt,
          'B_RANDOM_NEW_NEG');
      expect(config.promptSchemes[0].profile.negativePromptConfig.strs,
          ['A_RANDOM_NEG']);
    });

    test(
        'ParametersConfigViewmodel.setNegativePrompt infers fixed mode from bound profile when mode is omitted',
        () async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig(); // Active: A_RANDOM
      GetIt.I.registerSingleton(config);

      // 1. Bound to scheme.fixedProfile without passing mode -> must write fixed (new PromptConfig)!
      final prevSchemeFixedNeg =
          config.promptSchemes[1].fixedProfile.negativePromptConfig;
      final schemeFixedVm = ParametersConfigViewmodel(
        profile: config.promptSchemes[1].fixedProfile,
      );
      addTearDown(schemeFixedVm.dispose);
      schemeFixedVm.setNegativePrompt('INFERRED_B_FIXED_NEG');
      expect(
        identical(
          config.promptSchemes[1].fixedProfile.negativePromptConfig,
          prevSchemeFixedNeg,
        ),
        isFalse,
      );
      expect(prevSchemeFixedNeg.strs, ['B_FIXED_NEG']);
      expect(
        config.promptSchemes[1].fixedProfile.negativePromptConfig.strs,
        ['INFERRED_B_FIXED_NEG'],
      );
      expect(
        config.promptSchemes[1].fixedProfile.paramConfig.negativePrompt,
        'INFERRED_B_FIXED_NEG',
      );

      // 2. Bound to imported fixedProfile without passing mode -> must write fixed!
      final prevImportedNeg = config.fixedProfile.negativePromptConfig;
      final importedVm = ParametersConfigViewmodel(
        profile: config.fixedProfile,
      );
      addTearDown(importedVm.dispose);
      importedVm.setNegativePrompt('INFERRED_IMPORTED_NEG');
      expect(
        identical(config.fixedProfile.negativePromptConfig, prevImportedNeg),
        isFalse,
      );
      expect(prevImportedNeg.strs, ['IMPORTED_NEG']);
      expect(config.fixedProfile.negativePromptConfig.strs,
          ['INFERRED_IMPORTED_NEG']);
      expect(config.fixedProfile.paramConfig.negativePrompt,
          'INFERRED_IMPORTED_NEG');

      // 3. Bound to scheme random profile without passing mode -> writes random (in-place)!
      final prevRandomNeg =
          config.promptSchemes[1].profile.negativePromptConfig;
      final randomVm = ParametersConfigViewmodel(
        profile: config.promptSchemes[1].profile,
      );
      addTearDown(randomVm.dispose);
      randomVm.setNegativePrompt('INFERRED_B_RANDOM_NEG');
      expect(
        identical(
          config.promptSchemes[1].profile.negativePromptConfig,
          prevRandomNeg,
        ),
        isTrue,
      );
      expect(prevRandomNeg.strs, ['INFERRED_B_RANDOM_NEG']);

      // 4. Explicit mode != null stays authoritative over profile identity.
      final prevExplicitOverrideNeg =
          config.promptSchemes[1].profile.negativePromptConfig;
      final explicitFixedVm = ParametersConfigViewmodel(
        profile: config.promptSchemes[1].profile,
        mode: PromptMode.fixed,
      );
      addTearDown(explicitFixedVm.dispose);
      explicitFixedVm.setNegativePrompt('EXPLICIT_FIXED_NEG');
      expect(
        identical(
          config.promptSchemes[1].profile.negativePromptConfig,
          prevExplicitOverrideNeg,
        ),
        isFalse,
      );
    });

    testWidgets(
        'PromptTabViewmodel & PromptTabContent support bound fixed profile, banner flag, shared saved configs, and KeyedSubtree switch',
        (tester) async {
      final config = _fiveTargetConfig(); // Active: A_RANDOM
      final bFixed = config.promptSchemes[1].fixedProfile;

      final boundVm = PromptTabViewmodel(
        payloadConfig: config,
        profile: bFixed,
        mode: PromptMode.fixed,
        showFixedBanner: false,
      );
      addTearDown(boundVm.dispose);
      expect(boundVm.isFixedMode, isTrue);
      expect(boundVm.savedConfigList, same(config.sharedSavedPromptConfigList));

      boundVm.setFixedPrompt('B_FIXED_FROM_VM');
      boundVm.setFixedNegativePrompt('B_FIXED_NEG_FROM_VM');
      expect(bFixed.rootPromptConfig.strs, ['B_FIXED_FROM_VM']);
      expect(bFixed.negativePromptConfig.strs, ['B_FIXED_NEG_FROM_VM']);
      expect(bFixed.paramConfig.negativePrompt, 'B_FIXED_NEG_FROM_VM');
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);

      await tester.pumpWidget(
        _localizedHost(
          translations,
          SingleChildScrollView(
            child: PromptTabContent(
              viewmodel: boundVm,
              promptAssistance: PromptEditingAssistance.fromCandidates([]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Fixed-prompt profile is active'), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('fixed-positive-prompt')))
            .controller!
            .text,
        'B_FIXED_FROM_VM',
      );

      // Unbound activePromptViewmodel follows activeProfile (schemeFixed vs importedFixed) and resets editor on switch!
      config.setPromptSchemeMode(0, PromptMode.fixed); // Active: A_FIXED
      final activeVm = PromptTabViewmodel(payloadConfig: config);
      addTearDown(activeVm.dispose);
      activeVm.setFixedPrompt('A_FIXED_EDITED');
      expect(config.promptSchemes[0].fixedProfile.rootPromptConfig.strs,
          ['A_FIXED_EDITED']);
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);

      await tester.pumpWidget(
        _localizedHost(
          translations,
          SingleChildScrollView(
            child: PromptTabContent(
              viewmodel: activeVm,
              promptAssistance: PromptEditingAssistance.fromCandidates([]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Fixed-prompt profile is active'), findsOneWidget);
      final posField = find.byKey(const Key('fixed-positive-prompt'));
      expect(tester.widget<TextField>(posField).controller!.text,
          'A_FIXED_EDITED');

      // Switch active target from schemeFixed -> importedFixed -> controller must reset to 'IMPORTED'!
      config.activateImportedFixedProfile();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(posField).controller!.text, 'IMPORTED');
    });
  });

  group('Unified metadata import helpers & ViewModels (T06, T07)', () {
    late Map<String, dynamic> translations;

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
    });

    test(
        'PayloadConfig.setImportedFixedPrompt and setImportedFixedModel handle valid updates and strict no-ops',
        () {
      final config = _fiveTargetConfig()
        ..setPromptSchemeMode(0, PromptMode.fixed);
      var notifications = 0;
      config.addListener(() => notifications++);

      // Null / empty model / null prompt are strict no-ops.
      expect(config.setImportedFixedPrompt(null), isFalse);
      expect(config.setImportedFixedModel(null), isFalse);
      expect(config.setImportedFixedModel('   '), isFalse);
      expect(config.importMetadataToFixedProfile(const {'unknown_only': 1}), 0);
      expect(
        config.importMetadataSelectively(
          const {'unknown_only': 1},
          options: const MetadataImportOptions(
            prompt: true,
            undesiredContent: true,
            characters: true,
            settings: true,
            seed: true,
          ),
        ),
        0,
      );
      expect(config.importedFixedRevision, 0);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);
      expect(notifications, 0);

      // Valid prompt import -> writes to importedFixed, bumps revision, leaves schemeFixed intact.
      expect(config.setImportedFixedPrompt('NEW_IMPORTED_PROMPT'), isTrue);
      expect(config.importedFixedRevision, 1);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(
          config.fixedProfile.rootPromptConfig.strs, ['NEW_IMPORTED_PROMPT']);
      expect(config.promptSchemes[0].fixedProfile.rootPromptConfig.strs,
          ['A_FIXED']);
      expect(notifications, 1);

      // Same-model import still bumps revision and notifies.
      config.setPromptSchemeMode(0, PromptMode.random);
      config.selectPromptScheme(0);
      final beforeModelNotify = notifications;
      expect(
        config.setImportedFixedModel(config.fixedProfile.paramConfig.model),
        isTrue,
      );
      expect(config.importedFixedRevision, 2);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(notifications, beforeModelNotify + 1);
    });

    testWidgets(
        'ParametersConfigViewmodel and MetadataDropAreaViewmodel route all metadata imports through PayloadConfig with zero-loaded no-ops',
        (tester) async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig()
        ..setPromptSchemeMode(0, PromptMode.fixed);
      GetIt.I.registerSingleton(config);

      final paramsVm = ParametersConfigViewmodel();
      final dropVm = MetadataDropAreaViewmodel(payloadConfig: config);
      addTearDown(paramsVm.dispose);
      addTearDown(dropVm.dispose);

      late BuildContext capturedContext;
      await tester.pumpWidget(
        _localizedHost(
          translations,
          Builder(builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          }),
        ),
      );
      await tester.pumpAndSettle();

      // Zero-loaded / null calls must not switch target, bump revision, or show snackbar.
      paramsVm.setOverridePrompt(capturedContext, null);
      paramsVm.setModelFromMetadata(capturedContext, '  ');
      paramsVm.loadAllMetadata(capturedContext, const {}, null, null);
      paramsVm.loadSingleImageMetadata(
          capturedContext, const {'unknown_key': 1}, 'unknown');
      dropVm.setOverridePrompt(capturedContext, null);
      dropVm.setModel(capturedContext, '  ');
      dropVm.loadAllMetadata(capturedContext, const {}, null, null);
      dropVm.loadSingleImageMetadata(
          capturedContext, const {'unknown_key': 1}, 'unknown');
      await tester.pump();
      expect(config.importedFixedRevision, 0);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(find.byType(SnackBar), findsNothing);

      // Single-field prompt & model via ParametersConfigViewmodel.
      paramsVm.setOverridePrompt(capturedContext, 'PASTE_FROM_PARAMS');
      expect(config.importedFixedRevision, 1);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.fixedProfile.rootPromptConfig.strs, ['PASTE_FROM_PARAMS']);
      expect(config.promptSchemes[0].fixedProfile.rootPromptConfig.strs,
          ['A_FIXED']);

      paramsVm.setModelFromMetadata(capturedContext, 'nai-diffusion-4-5-full');
      expect(config.importedFixedRevision, 2);
      expect(config.fixedProfile.paramConfig.model, 'nai-diffusion-4-5-full');

      paramsVm.loadAllMetadata(
        capturedContext,
        const {'steps': 33, 'uc': 'ALL_PARAMS_NEG'},
        'ALL_PARAMS_POS',
        'nai-diffusion-5-full',
      );
      expect(config.importedFixedRevision, 3);
      expect(config.fixedProfile.rootPromptConfig.strs, ['ALL_PARAMS_POS']);
      expect(config.fixedProfile.paramConfig.steps, 33);

      // Single-field prompt & model & loadAll via MetadataDropAreaViewmodel.
      config.selectPromptScheme(0); // Back to A_FIXED
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      dropVm.setOverridePrompt(capturedContext, 'PASTE_FROM_DROP');
      expect(config.importedFixedRevision, 4);
      expect(config.generationTarget, GenerationTarget.importedFixed);
      expect(config.fixedProfile.rootPromptConfig.strs, ['PASTE_FROM_DROP']);

      dropVm.setModel(capturedContext, 'nai-diffusion-5-curated');
      expect(config.importedFixedRevision, 5);
      expect(config.fixedProfile.paramConfig.model, 'nai-diffusion-5-curated');

      dropVm.loadAllMetadata(
        capturedContext,
        const {'steps': 19, 'uc': 'ALL_DROP_NEG'},
        'ALL_DROP_POS',
        'nai-diffusion-5-full',
      );
      expect(config.importedFixedRevision, 6);
      expect(config.fixedProfile.rootPromptConfig.strs, ['ALL_DROP_POS']);
      expect(config.fixedProfile.paramConfig.steps, 19);
      expect(config.promptSchemes[0].fixedProfile.rootPromptConfig.strs,
          ['A_FIXED']);
      expect(
          config.promptSchemes[0].profile.rootPromptConfig.strs, ['A_RANDOM']);
    });
  });

  group('Unified generation locks on non-card entrypoints (T15)', () {
    late Map<String, dynamic> translations;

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
    });

    tearDown(() async => GetIt.I.reset());

    testWidgets(
        'PromptModeSwitchButton works without CommandStatus and locks during active, stopping, and preparing',
        (tester) async {
      await GetIt.I.reset();
      final config = _fiveTargetConfig();
      var changed = 0;

      // 1. Isolated without CommandStatus: clickable and switches normally.
      config.settings.confirmPromptModeSwitch = false;
      await tester.pumpWidget(
        _localizedHost(
          translations,
          PromptModeSwitchButton(
            payloadConfig: config,
            onChanged: () => changed++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('prompt-mode-switch')));
      await tester.pumpAndSettle();
      expect(changed, 1);
      expect(config.generationTarget, GenerationTarget.schemeFixed);

      // 2. With CommandStatus + GenerationPageViewmodel: locks on active, stopping, and preparing.
      final status = CommandStatus();
      config.directorToolConfig
          .setPreparedImage(_solidPng(), width: 16, height: 16);
      final prepGate = Completer<void>();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(status);
      final genVm = GenerationPageViewmodel(
        preparationFeedbackBarrier: () async {},
        prepareDirectorToolRequest: _GatedDirectorPrepUseCase(prepGate),
      );
      GetIt.I.registerSingleton(genVm);
      addTearDown(genVm.dispose);

      await tester.pumpWidget(
        _localizedHost(
          translations,
          PromptModeSwitchButton(
            payloadConfig: config,
            onChanged: () => changed++,
            generationViewmodel: genVm,
          ),
        ),
      );
      await tester.pumpAndSettle();

      FloatingActionButton fab() => tester.widget<FloatingActionButton>(
            find.byKey(const Key('prompt-mode-switch')),
          );
      expect(fab().onPressed, isNotNull);

      status.isGenerationActive.value = true;
      await tester.pump();
      expect(fab().onPressed, isNull);

      status.isGenerationActive.value = false;
      status.isStopping.value = true;
      await tester.pump();
      expect(fab().onPressed, isNull);

      status.isStopping.value = false;
      await tester.pump();
      expect(fab().onPressed, isNotNull);

      // Preparing via sendToolToBatch also locks.
      final sending = genVm.sendToolToBatch(BatchToolKind.director);
      await tester.pump();
      expect(fab().onPressed, isNull);
      prepGate.complete();
      expect(await sending, isTrue);
      await tester.pump();
      expect(fab().onPressed, isNotNull);
    });

    testWidgets(
        'showPromptModeSwitchDialog disables confirm and blocks commit if generation starts while dialog is open',
        (tester) async {
      await GetIt.I.reset();
      final config = _fiveTargetConfig();
      config.settings.confirmPromptModeSwitch = true;
      final status = CommandStatus();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(status);

      late BuildContext hostContext;
      var changed = 0;
      await tester.pumpWidget(
        _localizedHost(
          translations,
          Builder(builder: (context) {
            hostContext = context;
            return TextButton(
              onPressed: () => showPromptModeSwitchDialog(
                context,
                payloadConfig: config,
                onChanged: () => changed++,
              ),
              child: const Text('Open Switch'),
            );
          }),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Switch'));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const Key('prompt-mode-confirm-switch')), findsOneWidget);

      // Generation starts while dialog is open!
      status.isGenerationActive.value = true;
      await tester.pump();
      final confirmBtn = tester.widget<FilledButton>(
        find.byKey(const Key('prompt-mode-confirm-switch')),
      );
      expect(confirmBtn.onPressed, isNull);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(changed, 0);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Calling showPromptModeSwitchDialog while busy must also reject immediately.
      config.settings.confirmPromptModeSwitch = false;
      unawaited(showPromptModeSwitchDialog(
        hostContext,
        payloadConfig: config,
        onChanged: () => changed++,
      ));
      await tester.pump();
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(changed, 0);
    });

    testWidgets(
        'M-07: showPromptModeSwitchDialog blocks commit if scheme, mode, or config UUID changes while dialog is open',
        (tester) async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig();
      config.settings.confirmPromptModeSwitch = true;
      final status = CommandStatus();
      final store = ConfigService()..currentUuid = 'uuid-a';
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(status);
      GetIt.I.registerSingleton<ConfigService>(store);

      var changed = 0;
      await tester.pumpWidget(
        _localizedHost(
          translations,
          Builder(builder: (context) {
            return TextButton(
              onPressed: () => showPromptModeSwitchDialog(
                context,
                payloadConfig: config,
                onChanged: () => changed++,
              ),
              child: const Text('Open Switch'),
            );
          }),
        ),
      );
      await tester.pumpAndSettle();

      // Open dialog for Scheme A (random), then switch active target to Scheme B (fixed) while open!
      await tester.tap(find.text('Open Switch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('prompt-mode-dont-ask-again')));
      await tester.pump();

      config.selectPromptScheme(1); // B_FIXED
      await tester.pump();
      final confirmBtn = tester.widget<FilledButton>(
        find.byKey(const Key('prompt-mode-confirm-switch')),
      );
      expect(confirmBtn.onPressed, isNull);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptSchemeIndex, 1);
      expect(config.settings.confirmPromptModeSwitch, isTrue);
      expect(changed, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Reopen on Scheme B (fixed), then change ConfigService.currentUuid without changing scheme object.
      await tester.tap(find.text('Open Switch'));
      await tester.pumpAndSettle();
      store.currentUuid = 'uuid-b';
      await tester.pump();
      // Trigger rebuild via status/config or tap confirm directly — confirm must reject on UUID mismatch!
      final confirmBtn2 = tester.widget<FilledButton>(
        find.byKey(const Key('prompt-mode-confirm-switch')),
      );
      if (confirmBtn2.onPressed != null) {
        await tester.tap(find.byKey(const Key('prompt-mode-confirm-switch')));
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.currentPromptSchemeIndex, 1);
      expect(config.settings.confirmPromptModeSwitch, isTrue);
      expect(changed, 0);
    });

    testWidgets(
        'ParametersConfigView FAB, parsed metadata dialog, and paste viewmodel actions block while busy',
        (tester) async {
      await GetIt.I.reset();
      final config = _fiveTargetConfig();
      final status = CommandStatus();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(status);
      final vm = ParametersConfigViewmodel();
      addTearDown(vm.dispose);

      late BuildContext hostContext;
      await tester.pumpWidget(
        _localizedHost(
          translations,
          Builder(builder: (context) {
            hostContext = context;
            return ParametersConfigView(viewmodel: vm);
          }),
        ),
      );
      await tester.pumpAndSettle();

      FloatingActionButton importFab() => tester
          .widget<FloatingActionButton>(find.byType(FloatingActionButton));
      expect(importFab().onPressed, isNotNull);

      status.isGenerationActive.value = true;
      await tester.pump();
      expect(importFab().onPressed, isNull);

      // Direct viewmodel metadata paste calls are blocked while busy.
      final revBefore = config.importedFixedRevision;
      vm.setOverridePrompt(hostContext, 'BLOCKED');
      vm.setModelFromMetadata(hostContext, 'nai-diffusion-4-5-full');
      vm.loadSingleImageMetadata(hostContext, const {'steps': 40}, 'steps');
      vm.loadAllMetadata(hostContext, const {'steps': 40}, 'BLOCKED',
          'nai-diffusion-4-5-full');
      await tester.pump();
      expect(config.importedFixedRevision, revBefore);
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);
      expect(config.generationTarget, GenerationTarget.schemeRandom);

      // Open dialog while idle, then start generation while open -> tiles & Import All lock!
      status.isGenerationActive.value = false;
      await tester.pump();
      unawaited(showParsedMetadataImportDialog(
        hostContext,
        vm,
        commentData: const {'steps': 40, 'width': 1024, 'height': 1024},
        prompt: 'PARSED_PROMPT',
        model: 'nai-diffusion-4-5-full',
      ));
      await tester.pumpAndSettle();
      expect(find.text('Import all metadata'), findsOneWidget);

      status.isStopping.value = true;
      await tester.pump();
      final importAllBtn = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Import all metadata'),
      );
      expect(importAllBtn.onPressed, isNull);
      final promptTile = tester.widget<ListTile>(
        find.widgetWithText(ListTile, 'PARSED_PROMPT'),
      );
      expect(promptTile.onTap, isNull);
      expect(config.importedFixedRevision, revBefore);

      // Calling showImportMetadataDialog while busy aborts at entry.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      unawaited(showImportMetadataDialog(hostContext, vm));
      await tester.pump();
      expect(find.text('Import all metadata'), findsNothing);
    });

    testWidgets(
        'MetadataDropArea, ImageImportDialog, and MetadataDropAreaViewmodel block metadata commits during generation',
        (tester) async {
      await GetIt.I.reset();
      final config = _fiveTargetConfig();
      final status = CommandStatus();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(status);
      final dropVm = MetadataDropAreaViewmodel(payloadConfig: config);
      addTearDown(dropVm.dispose);

      final dropGate = Completer<void>();
      final delayedFile = _DelayedImageDropFile(_solidPng(), dropGate);
      final reader = _DelayedDropReader(delayedFile);
      late BuildContext hostContext;

      await tester.pumpWidget(
        _localizedHost(
          translations,
          MetadataDropArea(
            viewmodel: dropVm,
            childBuilder: (context) {
              hostContext = context;
              return const Text('DROP_TARGET');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      DropRegion dropRegion() =>
          tester.widget<DropRegion>(find.byType(DropRegion));
      final overEvent = DropOverEvent(
        session: FakeDropSession(reader),
        position: DropPosition(local: Offset.zero, global: Offset.zero),
      );
      expect(dropRegion().onDropOver(overEvent), DropOperation.copy);

      status.isGenerationActive.value = true;
      await tester.pump();
      expect(dropRegion().onDropOver(overEvent), DropOperation.none);

      // Even if a drop started while idle and generation began before file read finished, dialog does not open.
      status.isGenerationActive.value = false;
      await tester.pump();
      final dropFuture = dropRegion().onPerformDrop(PerformDropEvent(
        session: FakeDropSession(reader),
        position: DropPosition(local: Offset.zero, global: Offset.zero),
        acceptedOperation: DropOperation.copy,
      ));
      await tester.pump();
      status.isGenerationActive.value = true;
      dropGate.complete();
      await dropFuture;
      await tester.pumpAndSettle();
      expect(delayedFile.readCompleted, isTrue);
      expect(find.byType(ImageImportDialog), findsNothing);

      // Open ImageImportDialog while idle, then start generation while open!
      status.isGenerationActive.value = false;
      await tester.pump();
      unawaited(showImageImportDialog(
        hostContext,
        candidate: ImageImportCandidate(
          bytes: _solidPng(),
          fileName: 'test.png',
          prompt: 'DROPPED_PROMPT',
          model: 'nai-diffusion-5-full',
          metadata: const {'steps': 29, 'uc': 'DROPPED_NEG'},
        ),
        viewmodel: dropVm,
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('metadata-import-confirm')), findsOneWidget);

      status.isGenerationActive.value = true;
      await tester.pump();
      final confirmBtn = tester.widget<FilledButton>(
        find.byKey(const Key('metadata-import-confirm')),
      );
      expect(confirmBtn.onPressed, isNull);
      expect(
        find.byKey(const Key('image-import-generation-locked-warning')),
        findsOneWidget,
      );

      // Destination action with checked metadata refuses to proceed while locked.
      await tester.tap(find.byKey(const Key('image-import-enhance')));
      await tester.pumpAndSettle();
      expect(find.byType(ImageImportDialog), findsOneWidget);

      // Direct viewmodel metadata commits are also blocked while busy.
      final revBefore = config.importedFixedRevision;
      expect(
        dropVm.importSelectedMetadata(
          hostContext,
          const {'steps': 29},
          prompt: 'DROPPED_PROMPT',
          options: const MetadataImportOptions(
            prompt: true,
            undesiredContent: false,
            characters: false,
            settings: true,
            seed: false,
          ),
        ),
        0,
      );
      dropVm.loadAllMetadata(hostContext, const {'steps': 29}, 'DROPPED_PROMPT',
          'nai-diffusion-5-full');
      dropVm.loadSingleImageMetadata(hostContext, const {'steps': 29}, 'steps');
      dropVm.setOverridePrompt(hostContext, 'DROPPED_PROMPT');
      dropVm.setModel(hostContext, 'nai-diffusion-4-5-full');
      await tester.pump();
      expect(config.importedFixedRevision, revBefore);
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
    });

    testWidgets(
        'B-02: ImageHandoffCoordinator enforces generation lock at entry and before commit across active, stopping, and config/target switches',
        (tester) async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig();
      final status = CommandStatus();
      final store = ConfigService()..currentUuid = 'uuid-1';
      final navigation = NavigationRequest();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(status);
      GetIt.I.registerSingleton<ConfigService>(store);
      final genVm = GenerationPageViewmodel(
        preparationFeedbackBarrier: () async {},
      );
      addTearDown(genVm.dispose);
      GetIt.I.registerSingleton(genVm);

      Completer<ImageDimensions> dimGate = Completer<ImageDimensions>();
      Completer<Uint8List> previewGate = Completer<Uint8List>();
      final handoff = ImageHandoffCoordinator(
        payloadConfig: config,
        navigation: navigation,
        readDimensions: (_) => dimGate.future,
        createPreview: (_, __) => previewGate.future,
      );
      handoff.addListener(tester.binding.scheduleFrame);
      addTearDown(handoff.dispose);
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));

      final bytes = _solidPng();

      // 1. Entry blocked during active and stopping.
      status.isGenerationActive.value = true;
      expect(
        handoff.sendToEnhance(
          bytes,
          metadata: const {'steps': 40},
          prompt: 'LOCKED_ENHANCE',
          model: 'nai-diffusion-5-full',
          updateFixedProfile: true,
        ),
        isFalse,
      );
      expect(handoff.useAsBaseImage(bytes), isFalse);
      expect(handoff.sendToInpaint(bytes), isFalse);
      expect(handoff.sendToDirectorTools(bytes), isFalse);
      status.isGenerationActive.value = false;

      status.isStopping.value = true;
      expect(genVm.canChangeBatchTool, isFalse);
      expect(handoff.sendToEnhance(bytes, updateFixedProfile: true), isFalse);
      status.isStopping.value = false;
      expect(genVm.canChangeBatchTool, isTrue);

      // 2. Generation starts while sendToEnhance(updateFixedProfile: true) awaits readDimensions -> aborts cleanly!
      final revBefore = config.importedFixedRevision;
      expect(
        handoff.sendToEnhance(
          bytes,
          metadata: const {'steps': 40},
          prompt: 'MIDFLIGHT_GEN_ENHANCE',
          model: 'nai-diffusion-5-full',
          updateFixedProfile: true,
        ),
        isTrue,
      );
      await tester.pump();
      status.isGenerationActive.value = true;
      dimGate.complete(const ImageDimensions(width: 16, height: 16));
      await tester.pumpAndSettle();
      expect(handoff.phase, ImageHandoffPhase.idle);
      expect(config.importedFixedRevision, revBefore);
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(config.enhanceConfig.imageBytes, isNull);
      status.isGenerationActive.value = false;

      // 3. Stopping starts while useAsBaseImage awaits preview -> aborts without deactivating active batch tool!
      config.activateBatchTool(_enhanceTool(config.paramConfig));
      dimGate = Completer<ImageDimensions>();
      previewGate = Completer<Uint8List>();
      expect(handoff.useAsBaseImage(bytes), isTrue);
      await tester.pump();
      dimGate.complete(const ImageDimensions(width: 16, height: 16));
      await tester.pump();
      status.isStopping.value = true;
      previewGate.complete(bytes);
      await tester.pumpAndSettle();
      expect(handoff.phase, ImageHandoffPhase.idle);
      expect(config.batchToolKind, BatchToolKind.enhance);
      expect(config.i2iConfig.hasImage, isFalse);
      status.isStopping.value = false;
      config.deactivateBatchTool();

      // 4. Config UUID or target switches while sendToEnhance awaits -> aborts without mutating new config/target!
      dimGate = Completer<ImageDimensions>();
      expect(
        handoff.sendToEnhance(
          bytes,
          metadata: const {'steps': 44},
          prompt: 'MIDFLIGHT_SWITCH_ENHANCE',
          model: 'nai-diffusion-5-full',
          updateFixedProfile: true,
        ),
        isTrue,
      );
      await tester.pump();
      store.currentUuid = 'uuid-2';
      dimGate.complete(const ImageDimensions(width: 16, height: 16));
      await tester.pumpAndSettle();
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);
      expect(config.enhanceConfig.imageBytes, isNull);

      store.currentUuid = 'uuid-1';
      dimGate = Completer<ImageDimensions>();
      expect(
        handoff.sendToEnhance(
          bytes,
          metadata: const {'steps': 44},
          prompt: 'MIDFLIGHT_TARGET_ENHANCE',
          model: 'nai-diffusion-5-full',
          updateFixedProfile: true,
        ),
        isTrue,
      );
      await tester.pump();
      config.selectPromptScheme(1); // Target switched!
      dimGate.complete(const ImageDimensions(width: 16, height: 16));
      await tester.pumpAndSettle();
      expect(config.fixedProfile.rootPromptConfig.strs, ['IMPORTED']);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.enhanceConfig.imageBytes, isNull);
    });

    testWidgets(
        'B-02: ImageImportDialog blocks non-metadata i2i/inpaint/enhance/director/vibe/precise actions when generating or stopping',
        (tester) async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig();
      config.activateBatchTool(_enhanceTool(config.paramConfig));
      final status = CommandStatus();
      final nav = NavigationRequest();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(status);
      final handoff = ImageHandoffCoordinator(
        payloadConfig: config,
        navigation: nav,
        readDimensions: (_) async =>
            const ImageDimensions(width: 16, height: 16),
        createPreview: (b, _) async => b,
      );
      addTearDown(handoff.dispose);
      final dropVm = MetadataDropAreaViewmodel(
        payloadConfig: config,
        imageHandoff: handoff,
        navigation: nav,
      );
      addTearDown(dropVm.dispose);

      late BuildContext hostContext;
      await tester.pumpWidget(
        _localizedHost(
          translations,
          Builder(builder: (context) {
            hostContext = context;
            return const SizedBox.shrink();
          }),
        ),
      );
      await tester.pumpAndSettle();

      // Open ImageImportDialog WITHOUT metadata while idle.
      unawaited(showImageImportDialog(
        hostContext,
        candidate: ImageImportCandidate(
          bytes: _solidPng(),
          fileName: 'plain.png',
        ),
        viewmodel: dropVm,
      ));
      await tester.pumpAndSettle();

      // Enter stopping state while dialog is open -> all action buttons disable & cannot mutate batch tool / references!
      status.isStopping.value = true;
      await tester.pump();
      for (final keyName in const [
        'image-import-enhance',
        'image-import-director',
        'image-import-i2i',
        'image-import-inpaint',
        'image-import-vibe',
        'image-import-precise-reference',
      ]) {
        final btn = tester.widget<FilledButton>(find.byKey(Key(keyName)));
        expect(btn.onPressed, isNull, reason: keyName);
      }

      // Direct viewmodel reference calls must also block while stopping/generating.
      expect(await dropVm.useAsVibeTransfer(_solidPng(), 'v.png'), isFalse);
      expect(await dropVm.useAsPreciseReference(_solidPng(), 'p.png'), isFalse);
      expect(config.batchToolKind, BatchToolKind.enhance);
      expect(config.vibeConfigListV4, isEmpty);
      expect(config.preciseReferenceConfigList, isEmpty);
    });

    testWidgets(
        'R2-M04: Precise Reference async import aborts before mutating list or enabled state when generation starts mid-decode',
        (tester) async {
      await GetIt.I.reset();
      addTearDown(GetIt.I.reset);
      final config = _fiveTargetConfig();
      final status = CommandStatus();
      final nav = NavigationRequest();
      GetIt.I.registerSingleton(config);
      GetIt.I.registerSingleton(status);
      final handoff = ImageHandoffCoordinator(
        payloadConfig: config,
        navigation: nav,
      );
      addTearDown(handoff.dispose);
      final dropVm = MetadataDropAreaViewmodel(
        payloadConfig: config,
        imageHandoff: handoff,
        navigation: nav,
      );
      addTearDown(dropVm.dispose);

      await tester.runAsync(() async {
        final targetBefore = config.generationTarget;
        final pending =
            dropVm.useAsPreciseReference(_solidPng(), 'midflight.png');
        // Generation starts while async image decode/resize is in flight.
        status.isGenerationActive.value = true;
        expect(await pending, isFalse);
        expect(config.preciseReferenceConfigList, isEmpty);
        expect(config.preciseReferenceEnabled, isFalse);
        expect(config.generationTarget, targetBefore);
        expect(nav.requestedDestination.value, isNull);
      });
      status.isGenerationActive.value = false;

      // Deterministic Completer-paused decode checks generation start, UUID
      // switch, target switch, and unsupported model switch before commit.
      final store = ConfigService()..currentUuid = 'uuid-1';
      GetIt.I.registerSingleton<ConfigService>(store);
      late Completer<PreciseReferenceConfig> decodeGate;
      final pausedVm = MetadataDropAreaViewmodel(
        payloadConfig: config,
        imageHandoff: handoff,
        navigation: nav,
        preciseReferencePreparer: (bytes, fileName) => decodeGate.future,
      );
      addTearDown(pausedVm.dispose);
      final prepared = PreciseReferenceConfig(
        imageB64: base64Encode(_solidPng()),
        fileName: 'paused.png',
      );

      // 1. Start generation while paused.
      decodeGate = Completer<PreciseReferenceConfig>();
      var pending = pausedVm.useAsPreciseReference(_solidPng(), 'paused.png');
      await tester.pump();
      status.isGenerationActive.value = true;
      decodeGate.complete(prepared);
      expect(await pending, isFalse);
      expect(config.preciseReferenceConfigList, isEmpty);
      expect(config.preciseReferenceEnabled, isFalse);
      expect(nav.requestedDestination.value, isNull);
      status.isGenerationActive.value = false;

      // 2. Switch ConfigService UUID while paused.
      decodeGate = Completer<PreciseReferenceConfig>();
      pending = pausedVm.useAsPreciseReference(_solidPng(), 'paused.png');
      await tester.pump();
      store.currentUuid = 'uuid-2';
      decodeGate.complete(prepared);
      expect(await pending, isFalse);
      expect(config.preciseReferenceConfigList, isEmpty);
      expect(config.preciseReferenceEnabled, isFalse);
      expect(nav.requestedDestination.value, isNull);
      store.currentUuid = 'uuid-1';

      // 3. Switch generation target while paused.
      decodeGate = Completer<PreciseReferenceConfig>();
      pending = pausedVm.useAsPreciseReference(_solidPng(), 'paused.png');
      await tester.pump();
      config.selectPromptScheme(1);
      decodeGate.complete(prepared);
      expect(await pending, isFalse);
      expect(config.generationTarget, GenerationTarget.schemeFixed);
      expect(config.preciseReferenceConfigList, isEmpty);
      expect(config.preciseReferenceEnabled, isFalse);
      expect(nav.requestedDestination.value, isNull);

      // 4. Call loadJson onto same PayloadConfig while paused.
      final snapshotJson =
          jsonDecode(jsonEncode(config.toJson())) as Map<String, dynamic>;
      decodeGate = Completer<PreciseReferenceConfig>();
      pending = pausedVm.useAsPreciseReference(_solidPng(), 'paused.png');
      await tester.pump();
      config.loadJson(snapshotJson);
      decodeGate.complete(prepared);
      expect(await pending, isFalse);
      expect(config.preciseReferenceConfigList, isEmpty);
      expect(config.preciseReferenceEnabled, isFalse);
      expect(nav.requestedDestination.value, isNull);
    });
  });
}
