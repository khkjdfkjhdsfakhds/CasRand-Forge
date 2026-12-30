import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';
import 'package:nai_casrand/data/use_cases/enhance_request_options.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'package:flutter_command/flutter_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/data/models/api_request.dart';
import 'package:nai_casrand/data/models/api_token_config.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/generation_size.dart';
import 'package:nai_casrand/data/models/info_card_content.dart';
import 'package:nai_casrand/data/models/i2i_config.dart';
import 'package:nai_casrand/data/models/navigation_request.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/models/vibe_config_v4.dart';
import 'package:nai_casrand/data/services/api_service.dart';
import 'package:nai_casrand/data/services/file_service.dart';
import 'package:nai_casrand/data/use_cases/autocrop_planner.dart';
import 'package:nai_casrand/data/use_cases/encode_vibe_use_case.dart';
import 'package:nai_casrand/data/use_cases/generate_payload_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_director_tool_request_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_precise_reference_use_case.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';

Future<void> _skipPreparationFeedbackBarrier() async {}

Future<I2iRequestBatch?> _prepareI2iBatchWithoutIsolate({
  required I2IConfig config,
  required int targetWidth,
  required int targetHeight,
  required bool transparentBackground,
}) async {
  if (!config.hasImage) return null;
  if (config.hasInpaintSelection) {
    // This intentionally stays on the test isolate; production uses compute.
    return PrepareI2iRequestUseCase(config: config)
        .planInpaintBatchInCurrentIsolate(
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
  }
  final plan = I2iRequestPlan(
    imageB64: base64Encode(config.imageBytes!),
    maskB64: null,
    width: targetWidth,
    height: targetHeight,
    strength: config.strength,
    noise: config.noise,
    addOriginalImage: config.addOriginalImage,
    composite: null,
    summary: 'test img2img',
  );
  return I2iRequestBatch(
    plans: [plan],
    serial: true,
    summary: plan.summary,
  );
}

GenerationPageViewmodel _testGenerationViewmodel({
  ApiService? apiService,
  FileService? fileService,
  EncodeVibeUseCase? encodeVibeUseCase,
  PrepareDirectorToolRequestUseCase? prepareDirectorToolRequest,
  PreparationFeedbackBarrier preparationFeedbackBarrier =
      _skipPreparationFeedbackBarrier,
}) {
  return GenerationPageViewmodel(
    apiService: apiService,
    fileService: fileService,
    encodeVibeUseCase: encodeVibeUseCase,
    prepareDirectorToolRequest: prepareDirectorToolRequest,
    preparationFeedbackBarrier: preparationFeedbackBarrier,
    prepareI2iBatch: _prepareI2iBatchWithoutIsolate,
  );
}

class _RecordingFailureApiService extends ApiService {
  _RecordingFailureApiService({this.onFetch});

  final void Function()? onFetch;
  final List<Map<String, dynamic>> payloads = [];
  final requests = <ApiRequest>[];

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    requests.add(request);
    payloads.add(
      jsonDecode(jsonEncode(request.payload)) as Map<String, dynamic>,
    );
    onFetch?.call();
    return ApiResponse(
      status: '500',
      data: Uint8List.fromList(
        utf8.encode('{"statusCode":500,"message":"audit failure"}'),
      ),
    );
  }
}

class _SequenceApiService extends ApiService {
  _SequenceApiService(this.responses);

  final List<ApiResponse> responses;
  final List<Map<String, dynamic>> payloads = [];
  int _index = 0;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    payloads.add(
      jsonDecode(jsonEncode(request.payload)) as Map<String, dynamic>,
    );
    final response = responses[_index.clamp(0, responses.length - 1)];
    _index++;
    return response;
  }
}

class _BlockingApiService extends ApiService {
  _BlockingApiService(this.response);

  final ApiResponse response;
  final List<Map<String, dynamic>> payloads = [];
  final Completer<void> release = Completer<void>();

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    payloads.add(
      jsonDecode(jsonEncode(request.payload)) as Map<String, dynamic>,
    );
    await release.future;
    return response;
  }
}

class _FirstRequestBlockingImageApiService extends ApiService {
  final List<Map<String, dynamic>> payloads = [];
  final Completer<void> firstRequestStarted = Completer<void>();
  final Completer<void> releaseFirstRequest = Completer<void>();

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    final payload =
        jsonDecode(jsonEncode(request.payload)) as Map<String, dynamic>;
    payloads.add(payload);
    if (payloads.length == 1) {
      firstRequestStarted.complete();
      await releaseFirstRequest.future;
    }
    final parameters = _parameters(payload);
    return _successResponseWithSize(
      (parameters['width'] as num).toInt(),
      (parameters['height'] as num).toInt(),
    );
  }
}

class _BlockingEncodeVibeUseCase extends EncodeVibeUseCase {
  final Completer<String> release = Completer<String>();
  int calls = 0;

  @override
  Future<String> call({
    required Uint8List imageBytes,
    required double informationExtracted,
    required String model,
    required String token,
    required String proxy,
    String endpoint = EncodeVibeUseCase.officialEndpoint,
    bool Function()? shouldSend,
  }) {
    calls++;
    return release.future;
  }
}

class _PassthroughPrepareDirectorToolRequestUseCase
    extends PrepareDirectorToolRequestUseCase {
  const _PassthroughPrepareDirectorToolRequestUseCase();

  @override
  Future<PreparedDirectorToolImage> call({
    required Uint8List imageBytes,
    required int width,
    required int height,
  }) async {
    return PreparedDirectorToolImage(
      imageB64: base64Encode(imageBytes),
      width: width,
      height: height,
    );
  }
}

class _BlockingPrepareDirectorToolRequestUseCase
    extends PrepareDirectorToolRequestUseCase {
  final Completer<PreparedDirectorToolImage> release = Completer();
  int calls = 0;

  @override
  Future<PreparedDirectorToolImage> call({
    required Uint8List imageBytes,
    required int width,
    required int height,
  }) {
    calls++;
    return release.future;
  }
}

class _FirstVibeEncodingBlockingUseCase extends EncodeVibeUseCase {
  final Completer<void> firstRequestStarted = Completer<void>();
  final Completer<String> releaseFirst = Completer<String>();
  final List<Uint8List> requestedImages = [];

  @override
  Future<String> call({
    required Uint8List imageBytes,
    required double informationExtracted,
    required String model,
    required String token,
    required String proxy,
    String endpoint = EncodeVibeUseCase.officialEndpoint,
    bool Function()? shouldSend,
  }) {
    requestedImages.add(Uint8List.fromList(imageBytes));
    if (requestedImages.length == 1) {
      firstRequestStarted.complete();
      return releaseFirst.future;
    }
    return Future.value('encoding-B');
  }
}

class _NoopFileService extends FileService {
  @override
  Future<String?> savePictureToFile(
    Uint8List bytes,
    String fileName,
    String saveDir,
  ) async =>
      '/tmp/$fileName';

  @override
  String generateRandomString() => 'audit';
}

class _EnhanceRecordingViewmodel extends GenerationPageViewmodel {
  _EnhanceRecordingViewmodel({
    PreparationFeedbackBarrier preparationFeedbackBarrier =
        _skipPreparationFeedbackBarrier,
  }) : super(preparationFeedbackBarrier: preparationFeedbackBarrier);

  I2iRequestBatch? capturedBatch;

  @override
  Command<void, InfoCardContent> createGenerationCommand({
    required int workerIndex,
    I2iRequestBatch? presetBatch,
    int? seedOverride,
    String promptSuffix = '',
    EnhanceRequestOptions? enhanceOptions,
    BatchToolSnapshot? toolSnapshot,
  }) {
    capturedBatch = presetBatch;
    return Command.createAsyncNoParam(
      () async => InfoCardContent.fromEmpty(),
      initialValue: InfoCardContent.fromEmpty(),
    );
  }

  @override
  void addAndRunCommand(Command<void, InfoCardContent> command) {
    commandList.add(command);
  }
}

ApiResponse _successResponse() {
  final output = _solidPng(20, 40, 60);
  final archive = Archive()
    ..addFile(ArchiveFile('image_0.png', output.length, output));
  return ApiResponse(
    status: '200',
    data: Uint8List.fromList(ZipEncoder().encode(archive)!),
  );
}

ApiResponse _successResponseWithSize(int width, int height) {
  final output = _solidPngWithSize(width, height, 20, 220, 60);
  final archive = Archive()
    ..addFile(ArchiveFile('image_0.png', output.length, output));
  return ApiResponse(
    status: '200',
    data: Uint8List.fromList(ZipEncoder().encode(archive)!),
  );
}

Uint8List _solidPng(int red, int green, int blue) {
  return _solidPngWithSize(64, 64, red, green, blue);
}

Uint8List _solidPngWithSize(
  int width,
  int height,
  int red,
  int green,
  int blue,
) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(red, green, blue));
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _maskPng({required bool left}) {
  final image = img.Image(width: 64, height: 64, numChannels: 3);
  img.fillRect(
    image,
    x1: left ? 4 : 36,
    y1: 12,
    x2: left ? 27 : 59,
    y2: 51,
    color: img.ColorRgb8(255, 255, 255),
  );
  return Uint8List.fromList(img.encodePng(image));
}

Future<void> _runCommand(
  WidgetTester tester,
  Command<void, InfoCardContent> command,
) async {
  await tester.runAsync(command.executeWithFuture);
  await tester.pump();
  expect(command.isExecuting.value, isFalse);
}

Map<String, dynamic> _parameters(Map<String, dynamic> payload) =>
    payload['parameters'] as Map<String, dynamic>;

I2iRequestBatch _smallSerialSplitBatch(Uint8List baseBytes) {
  final requestMask = _solidPng(255, 255, 255);
  final latentMask = _solidPngWithSize(8, 8, 255, 255, 255);
  final baseImageB64 = base64Encode(baseBytes);
  final maskB64 = base64Encode(requestMask);
  final blendMaskB64 = base64Encode(latentMask);

  I2iRequestPlan tile(int x, String label) => I2iRequestPlan(
        imageB64: base64Encode(baseBytes),
        maskB64: maskB64,
        blendMaskB64: blendMaskB64,
        width: 64,
        height: 64,
        strength: 0.7,
        noise: 0,
        addOriginalImage: false,
        composite: AutocropCompositeInfo(
          outer: CropRect(x: x, y: 0, w: 32, h: 64),
          contentOffsetX: 0,
          contentOffsetY: 0,
          contentWidth: 32,
          contentHeight: 64,
          scale: 1,
        ),
        summary: label,
      );

  return I2iRequestBatch(
    plans: [
      tile(0, 'left tile'),
      tile(16, 'overlapping right tile'),
    ],
    compositeBaseImageB64: baseImageB64,
    serial: true,
    summary: 'two serial audit tiles',
  );
}

void main() {
  setUp(() async {
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton(CommandStatus());
    GetIt.instance.registerSingleton(NavigationRequest());
    GetIt.instance.registerSingleton(
      PayloadConfig(
        rootPromptConfig: PromptConfig(strs: [], prompts: []),
        negativePromptConfig: PromptConfig(
          shuffled: false,
          strs: ['audit negative prompt'],
          prompts: [],
        ),
        characterConfigList: [],
        savedPromptConfigList: [],
        paramConfig: ParamConfig(
          sizes: const [GenerationSize(width: 832, height: 1216)],
          randomSeed: false,
          seed: 42,
        )..model = 'nai-diffusion-4-5-full',
        settings: Settings.fromJson({
          'api_key': 'pst-audit',
          'debug_api_enabled': true,
          'debug_api_path': 'https://audit.invalid/generate-image',
          'generation_count': 0,
          'generation_interval': 0,
        }),
        overridePrompt: '',
        useOverridePrompt: false,
        useCharacterPromptWithOverride: false,
      ),
    );
  });

  tearDown(() async {
    await GetIt.instance.reset();
  });

  testWidgets(
      'sending Enhance waits for feedback and imports fixed prompts without starting API',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config.rootPromptConfig.strs = ['a teapot'];
    config.enhanceConfig
        .setPreparedImage(_solidPng(20, 60, 180), width: 64, height: 64);
    config.enhanceConfig.selectMax();
    config.i2iEnabled = true;
    config.vibeEnabled = true;
    final randomBefore = jsonEncode(config.randomProfile.toJson());
    final gate = Completer<void>();
    final api = _RecordingFailureApiService();
    final vm = _testGenerationViewmodel(
        apiService: api, preparationFeedbackBarrier: () => gate.future);
    final sent = await tester.runAsync(() async {
      final sending = vm.sendToolToBatch(BatchToolKind.enhance);
      expect(vm.isSendingToolToBatch, isTrue);
      expect(config.activeBatchTool, isNull);
      expect(api.payloads, isEmpty);
      gate.complete();
      return sending;
    });
    expect(sent, isTrue);
    expect(config.promptMode, PromptMode.fixed);
    expect(config.rootPromptConfig.strs, ['a teapot']);
    expect(config.activeBatchTool!.upscale, isTrue);
    expect(config.paramConfig.randomSeed, isTrue);
    expect(config.paramConfig.nSamples, 1);
    expect(api.payloads, isEmpty);
    expect(await vm.setBatchToolEnabled(BatchToolKind.enhance, false), isTrue);
    expect(config.promptMode, PromptMode.random);
    expect(config.i2iEnabled && config.vibeEnabled, isTrue);
    expect(jsonEncode(config.randomProfile.toJson()), randomBefore);
    vm.dispose();
  });

  testWidgets(
      'Enhance batch reuses frozen source and parameters with new seeds and random prompts',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config.rootPromptConfig
      ..selectionMethod = 'single_sequential'
      ..shuffled = false
      ..strs = ['prompt-A', 'prompt-B'];
    config.enhanceConfig
        .setPreparedImage(_solidPng(10, 20, 30), width: 64, height: 64);
    config.enhanceConfig.selectMax();
    final api = _SequenceApiService([_successResponse()]);
    final vm = _testGenerationViewmodel(
        apiService: api, fileService: _NoopFileService());
    expect(
        await tester.runAsync(() => vm.sendToolToBatch(BatchToolKind.enhance)),
        isTrue);
    final sent = config.activeBatchTool!;
    config.promptMode = PromptMode.random;
    config.paramConfig.model = 'nai-diffusion-4-5-full';
    config.paramConfig.steps = 50;
    config.enhanceConfig.removeImage();
    config
      ..generationCount = 2
      ..generationIntervalSec = 0;
    vm.startGeneration();
    for (var i = 0; i < 100 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(api.payloads, hasLength(2));
    expect(vm.commandStatus.currentGenerationCount, 2);
    expect(
        api.payloads.map((p) => p['input']).toList(), ['prompt-A', 'prompt-B']);
    for (final payload in api.payloads) {
      final parameters = _parameters(payload);
      expect(payload['model'], 'nai-diffusion-5-full');
      expect(parameters['steps'], sent.parameters.steps);
      expect(parameters['image'], sent.enhanceBatch!.plans.single.imageB64);
      expect(parameters['upscaled_enhance'], isTrue);
      expect(parameters['extra_noise_seed'], (parameters['seed'] as int) - 1);
    }
    expect(_parameters(api.payloads[0])['seed'],
        isNot(_parameters(api.payloads[1])['seed']));
    vm.dispose();
  });

  testWidgets(
      'Director three response variants count and charge one logical task',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    final png = _solidPng(10, 20, 30);
    final archive = Archive();
    for (var i = 0; i < 3; i++) {
      archive.addFile(ArchiveFile('image_$i.png', png.length, png));
    }
    final api = _SequenceApiService([
      ApiResponse(
          status: '200',
          data: Uint8List.fromList(ZipEncoder().encode(archive)!))
    ]);
    final vm = _testGenerationViewmodel(
        apiService: api, fileService: _NoopFileService());
    config.activateBatchTool(BatchToolSnapshot.director(payload: {
      'req_type': 'bg-removal',
      'image': base64Encode(png),
      'width': 1024,
      'height': 1024,
    }, label: 'Remove Background', outputWidth: 1024, outputHeight: 1024));
    config
      ..generationCount = 2
      ..generationIntervalSec = 0;
    vm.startGeneration();
    for (var i = 0; i < 100 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(api.payloads, hasLength(2));
    expect(vm.commandStatus.currentGenerationCount, 2);
    expect(vm.commandList, hasLength(6));
    expect(
        vm.commandList
            .where((c) => c.value.anlasCost != null)
            .map((c) => c.value.anlasCost),
        [65, 65]);
    expect(
        vm.commandList.reversed
            .map((c) => c.value.additionalInfo['background_removal_variant'])
            .toList(),
        ['Masked', 'Generated', 'Blend', 'Masked', 'Generated', 'Blend']);
    for (final payload in api.payloads) {
      expect(payload, isNot(contains('seed')));
      expect(payload, isNot(contains('prompt')));
      expect(payload, isNot(contains('parameters')));
    }
    vm.dispose();
  });

  testWidgets(
      'Enhance scheduled retry keeps complete payload despite prompt edits',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config.rootPromptConfig.strs = ['prompt-A'];
    config.enhanceConfig
        .setPreparedImage(_solidPng(10, 20, 30), width: 64, height: 64);
    final api = _SequenceApiService([
      ApiResponse(
          status: '503',
          data: Uint8List.fromList(
              utf8.encode('{"statusCode":503,"message":"unavailable"}'))),
      _successResponse(),
    ]);
    final vm = _testGenerationViewmodel(
        apiService: api, fileService: _NoopFileService());
    expect(
        await tester.runAsync(() => vm.sendToolToBatch(BatchToolKind.enhance)),
        isTrue);
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    vm.startGeneration();
    for (var i = 0; i < 50 && api.payloads.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(api.payloads, hasLength(1),
        reason: vm.commandList.map((c) => c.value.info).join(' | '));
    config.rootPromptConfig.strs = ['edited after failure'];
    await tester.pump(const Duration(seconds: 6));
    for (var i = 0; i < 100 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(api.payloads, hasLength(2));
    expect(api.payloads.last, api.payloads.first);
    expect(vm.commandStatus.currentGenerationCount, 1);
    vm.dispose();
  });

  testWidgets('unchanged failed retry preserves the same sequential prompt',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig
      ..selectionMethod = 'single_sequential'
      ..shuffled = false
      ..num = 1
      ..strs = ['prompt-A', 'prompt-B'];

    for (var attempt = 0; attempt < 5; attempt++) {
      await _runCommand(
        tester,
        viewmodel.createGenerationCommand(workerIndex: 0),
      );
    }

    expect(api.payloads, hasLength(5));
    expect(api.payloads.map((payload) => payload['input']).toSet(), {
      'prompt-A',
    });
    expect(
      api.payloads.map((payload) => _parameters(payload)['seed']).toSet(),
      hasLength(1),
    );
    viewmodel.dispose();
  });

  testWidgets('file-name template change invalidates the full cached result',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig
      ..selectionMethod = 'single_sequential'
      ..shuffled = false
      ..num = 1
      ..strs = ['prompt-A', 'prompt-B'];

    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );
    config.settings.fileNamePrefixKey = 'changed-prefix';
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(api.payloads, hasLength(2));
    expect(api.payloads.first['input'], 'prompt-A');
    expect(api.payloads.last['input'], 'prompt-B');
    viewmodel.dispose();
  });

  testWidgets('PR retry sends current B instead of cached A', (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();

    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'precise-A', fileName: 'A.png'),
    );
    config.setPreciseReferenceEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.preciseReferenceConfigList
      ..clear()
      ..add(
        PreciseReferenceConfig(imageB64: 'precise-B', fileName: 'B.png'),
      );
    config.setPreciseReferenceEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(api.payloads, hasLength(2));
    expect(
      _parameters(api.payloads.first)['director_reference_images'],
      ['precise-A'],
    );
    expect(
      _parameters(api.payloads.last)['director_reference_images'],
      ['precise-B'],
    );
    viewmodel.dispose();
  });

  testWidgets('Vibe retry sends current B instead of cached A', (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();

    config.vibeConfigListV4.add(
      VibeConfigV4(
        fileName: 'A.png',
        vibeB64: 'vibe-A',
        referenceStrength: 0.6,
      ),
    );
    config.setVibeEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.vibeConfigListV4
      ..clear()
      ..add(
        VibeConfigV4(
          fileName: 'B.png',
          vibeB64: 'vibe-B',
          referenceStrength: 0.6,
        ),
      );
    config.setVibeEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(api.payloads, hasLength(2));
    expect(
      _parameters(api.payloads.first)['reference_image_multiple'],
      ['vibe-A'],
    );
    expect(
      _parameters(api.payloads.last)['reference_image_multiple'],
      ['vibe-B'],
    );
    viewmodel.dispose();
  });

  testWidgets('I2I retry sends current B instead of cached A', (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();

    config.i2iConfig.setImage(_solidPng(255, 0, 0));
    config.setI2iEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.i2iConfig.setImage(_solidPng(0, 0, 255));
    config.setI2iEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(api.payloads, hasLength(2));
    final firstImage = _parameters(api.payloads.first)['image'] as String;
    final secondImage = _parameters(api.payloads.last)['image'] as String;
    expect(secondImage, isNot(firstImage));
    final decoded = img.decodePng(base64Decode(secondImage))!;
    final pixel = decoded.getPixel(decoded.width ~/ 2, decoded.height ~/ 2);
    expect(pixel.b.toInt(), greaterThan(pixel.r.toInt()));
    viewmodel.dispose();
  });

  testWidgets('successful PR generation clears A before later B',
      (tester) async {
    final api = _SequenceApiService([_successResponse(), _successResponse()]);
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _NoopFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
      prepareI2iBatch: _prepareI2iBatchWithoutIsolate,
    );
    final config = GetIt.I<PayloadConfig>();
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'precise-A', fileName: 'A.png'),
    );
    config.setPreciseReferenceEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.preciseReferenceConfigList
      ..clear()
      ..add(
        PreciseReferenceConfig(imageB64: 'precise-B', fileName: 'B.png'),
      );
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(
      _parameters(api.payloads.last)['director_reference_images'],
      ['precise-B'],
    );
    viewmodel.dispose();
  });

  testWidgets('PR retry omits references after feature is disabled',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'precise-A', fileName: 'A.png'),
    );
    config.setPreciseReferenceEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.setPreciseReferenceEnabled(false);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(
      _parameters(api.payloads.last).containsKey('director_reference_images'),
      isFalse,
    );
    viewmodel.dispose();
  });

  testWidgets('I2I retry becomes txt2img after source removal', (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.i2iConfig.setImage(_solidPng(255, 0, 0));
    config.setI2iEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.i2iConfig.removeImage();
    config.clearI2iResourceState();
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(api.payloads.last['action'], 'generate');
    expect(_parameters(api.payloads.last).containsKey('image'), isFalse);
    viewmodel.dispose();
  });

  testWidgets('Vibe retry removes encoding after feature is disabled',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.vibeConfigListV4.add(
      VibeConfigV4(
        fileName: 'A.png',
        vibeB64: 'vibe-A',
        referenceStrength: 0.6,
      ),
    );
    config.setVibeEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.setVibeEnabled(false);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(
      _parameters(api.payloads.last)['reference_image_multiple'],
      isEmpty,
    );
    viewmodel.dispose();
  });

  testWidgets('Director next run uses B after failed A request',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      prepareDirectorToolRequest:
          const _PassthroughPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final config = GetIt.I<PayloadConfig>().directorToolConfig;
    final a = _solidPng(255, 0, 0);
    final b = _solidPng(0, 0, 255);

    config.setImage(a);
    expect(await viewmodel.runDirectorTool(), isTrue);
    await tester.pumpAndSettle();
    config.setImage(b);
    expect(await viewmodel.runDirectorTool(), isTrue);
    await tester.pumpAndSettle();

    expect(api.payloads, hasLength(2));
    expect(api.payloads.first['image'], base64Encode(a));
    expect(api.payloads.last['image'], base64Encode(b));
    viewmodel.dispose();
  });

  test('Enhance preparation is cancelled when A is replaced by B', () async {
    final viewmodel = _EnhanceRecordingViewmodel();
    final enhance = GetIt.I<PayloadConfig>().enhanceConfig;
    final a = _solidPng(255, 0, 0);
    final b = _solidPng(0, 0, 255);

    enhance.setImage(a);
    final pending = viewmodel.runEnhanceGeneration();
    enhance.setImage(b);
    final started = await pending;

    expect(started, isFalse);
    expect(viewmodel.capturedBatch, isNull);
    viewmodel.dispose();
  });

  test('Director preparation rejects duplicates and cancels after changes',
      () async {
    final api = _RecordingFailureApiService();
    final preparer = _BlockingPrepareDirectorToolRequestUseCase();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      prepareDirectorToolRequest: preparer,
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final config = GetIt.I<PayloadConfig>().directorToolConfig;
    final a = _solidPng(255, 0, 0);
    final b = _solidPng(0, 0, 255);
    config
      ..setImage(a)
      ..setType('lineart');

    final pending = viewmodel.runDirectorTool();
    expect(viewmodel.isPreparingDirector, isTrue);
    expect(await viewmodel.runDirectorTool(), isFalse);
    config
      ..setImage(b)
      ..setType('sketch');
    preparer.release.complete(PreparedDirectorToolImage(
      imageB64: base64Encode(a),
      width: 1024,
      height: 1024,
    ));

    expect(await pending, isFalse);
    expect(viewmodel.isPreparingDirector, isFalse);
    expect(api.payloads, isEmpty);
    viewmodel.dispose();
  });

  test('Director tool payload fields do not leak across all tool switches', () {
    final config = GetIt.I<PayloadConfig>().directorToolConfig;
    config.setImage(_solidPng(10, 20, 30));
    config
      ..setOverrideEnabled(true)
      ..setOverridePrompt('audit prompt')
      ..setDefry(4);

    for (final type in [
      'colorize',
      'emotion',
      'lineart',
      'sketch',
      'declutter',
      'declutter-keep-bubbles',
      'bg-removal',
    ]) {
      config.setType(type);
      final payload = config.getPayload();
      expect(payload['req_type'], type);
      if (type == 'colorize' || type == 'emotion') {
        expect(payload['prompt'], isNotNull);
        expect(payload['defry'], 4);
      } else {
        expect(payload.containsKey('prompt'), isFalse);
        expect(payload.containsKey('defry'), isFalse);
      }
    }
  });

  testWidgets('PR retry drops references after switching to a non-V4.5 model',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'precise-A', fileName: 'A.png'),
    );
    config.setPreciseReferenceEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.paramConfig.model = 'nai-diffusion-4-full';
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(api.payloads.last['model'], 'nai-diffusion-4-full');
    expect(
      _parameters(api.payloads.last).containsKey('director_reference_images'),
      isFalse,
    );
    viewmodel.dispose();
  });

  for (final (provider, limit) in [
    (Settings.takomaApiBaseUrl, 6),
    (Settings.officialApiBaseUrl, 16),
  ]) {
    testWidgets(
        '$provider accepts $limit prepared references and rejects ${limit + 1} locally',
        (tester) async {
      final api = _RecordingFailureApiService();
      final viewmodel = _testGenerationViewmodel(apiService: api);
      final config = GetIt.I<PayloadConfig>();
      config.paramConfig.model = 'nai-diffusion-5-full';
      config.settings.apiTokens
        ..clear()
        ..add(ApiTokenConfig(
            label: 'Mocked provider',
            token: config.settings.apiKey,
            isPrimary: true,
            apiBaseUrl: provider));
      // Each PNG is already bucket-sized and distinct, so all part names survive deduplication.
      await tester.runAsync(() async {
        for (var i = 0; i <= limit; i++) {
          final bytes = _solidPngWithSize(256, 3328, 20 + i, 40, 60);
          final reference =
              await PreciseReferenceConfig.fromBytes(bytes, '$i.png');
          config.preciseReferenceConfigList.add(reference..enabled = i < limit);
        }
      });
      config.setPreciseReferenceEnabled(true);
      await _runCommand(
          tester, viewmodel.createGenerationCommand(workerIndex: 0));
      expect(api.requests, hasLength(1));
      final sent =
          _parameters(api.requests.single.payload)['director_reference_images']
              as List;
      expect(sent, hasLength(limit));
      if (provider == Settings.takomaApiBaseUrl) {
        expect(sent, List.generate(limit, (i) => 'director_ref_$i'));
        expect(api.requests.single.multipart!.parts.map((part) => part.field), [
          ...sent,
          'request',
        ]);
      } else {
        expect(api.requests.single.multipart, isNull);
      }

      config.preciseReferenceConfigList.last.enabled = true;
      final rejected = viewmodel.createGenerationCommand(workerIndex: 0);
      await _runCommand(tester, rejected);
      expect(api.requests, hasLength(1));
      expect(
          rejected.value.info,
          contains(provider == Settings.takomaApiBaseUrl
              ? 'precise_reference_takoma_max_count_error'
              : 'precise_reference_official_max_count_error'));
      viewmodel.dispose();
    });
  }

  testWidgets(
      'direct Enhance uses V5 reference preparation for the source model',
      (tester) async {
    final requestReceived = Completer<void>.sync();
    final api = _RecordingFailureApiService(
      onFetch: () {
        if (!requestReceived.isCompleted) requestReceived.complete();
      },
    );
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-4-5-full';
    config.enhanceConfig
      ..setPreparedImage(_solidPng(20, 80, 60), width: 64, height: 64)
      ..setSourceMetadata(model: 'nai-diffusion-5-curated');
    final source = _solidPng(80, 20, 60);
    final reference =
        await tester.runAsync(() => PreciseReferenceConfig.fromBytes(
              source,
              'outfit.png',
              type: PreciseReferenceType.outfit,
            ));
    config.preciseReferenceConfigList.add(reference!);
    config.setPreciseReferenceEnabled(true);

    final started = await tester.runAsync(viewmodel.runEnhanceGeneration);
    expect(started, isTrue);
    await tester.runAsync(
      () => requestReceived.future.timeout(const Duration(seconds: 5)),
    );
    await tester.pump();
    expect(api.payloads, hasLength(1),
        reason: viewmodel.currentCommand?.value.info);
    final payload = api.payloads.single;
    expect(payload['model'], 'nai-diffusion-5-curated');
    expect(payload['action'], 'img2img');
    final parameters = _parameters(payload);
    final imageB64 =
        (parameters['director_reference_images'] as List).single as String;
    final pixels = img.decodePng(base64Decode(imageB64))!;
    expect((pixels.width, pixels.height), (1024, 1024));
    expect(parameters['reference_image_multiple'] ?? const [], isEmpty);
    viewmodel.dispose();
  });

  testWidgets('outfit preference changes invalidate a failed PR payload',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    final reference = PreciseReferenceConfig(
      imageB64: 'precise-a',
      fileName: 'ref.png',
      type: PreciseReferenceType.character,
    );
    config.preciseReferenceConfigList.add(reference);
    config.setPreciseReferenceEnabled(true);
    await _runCommand(
        tester, viewmodel.createGenerationCommand(workerIndex: 0));
    reference.preferSameOutfit = true;
    await _runCommand(
        tester, viewmodel.createGenerationCommand(workerIndex: 0));
    expect(api.payloads.map((payload) {
      final descriptions =
          _parameters(payload)['director_reference_descriptions'] as List;
      return descriptions.single['caption']['base_caption'];
    }), ['character', 'character_mainoutfit']);
    viewmodel.dispose();
  });

  testWidgets('PR retry respects a card being disabled', (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    final reference =
        PreciseReferenceConfig(imageB64: 'precise-A', fileName: 'A.png');
    config.preciseReferenceConfigList.add(reference);
    config.setPreciseReferenceEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    reference.enabled = false;
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(
      _parameters(api.payloads.last)['director_reference_images'] ?? const [],
      isEmpty,
    );
    viewmodel.dispose();
  });

  testWidgets('failed PR request can switch cleanly to Vibe', (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = GenerationPageViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'precise-A', fileName: 'A.png'),
    );
    config.setPreciseReferenceEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.vibeConfigListV4.add(
      VibeConfigV4(
        fileName: 'B.png',
        vibeB64: 'vibe-B',
        referenceStrength: 0.6,
      ),
    );
    config.setVibeEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    final parameters = _parameters(api.payloads.last);
    expect(parameters['reference_image_multiple'], ['vibe-B']);
    expect(parameters['director_reference_images'] ?? const [], isEmpty);
    viewmodel.dispose();
  });

  test('Vibe encoding tolerates list replacement while extraction is pending',
      () async {
    final encoder = _BlockingEncodeVibeUseCase();
    final viewmodel = GenerationPageViewmodel(encodeVibeUseCase: encoder);
    final config = GetIt.I<PayloadConfig>();
    final a = VibeConfigV4(
      fileName: 'A.png',
      imageBytes: Uint8List.fromList([1, 2, 3]),
      referenceStrength: 0.6,
    );
    final b = VibeConfigV4(
      fileName: 'B.png',
      vibeB64: 'vibe-B',
      referenceStrength: 0.6,
    );
    config.vibeConfigListV4.add(a);
    config.setVibeEnabled(true);

    final pending = viewmodel.ensureVibeEncodings(token: 'test-token');
    await Future<void>.delayed(Duration.zero);
    config.vibeConfigListV4
      ..clear()
      ..add(b);
    encoder.release.complete('encoding-A');

    await expectLater(pending, completes);
    expect(config.vibeConfigListV4, [same(b)]);
    expect(b.encodingFor(config.paramConfig.model), 'vibe-B');
    viewmodel.dispose();
  });

  test(
      'Vibe generation finishes with B when unencoded A is replaced mid-extraction',
      () async {
    final api = _SequenceApiService([_successResponse()]);
    final encoder = _FirstVibeEncodingBlockingUseCase();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      encodeVibeUseCase: encoder,
      fileService: _NoopFileService(),
    );
    final config = GetIt.I<PayloadConfig>();
    final imageA = Uint8List.fromList([1, 2, 3]);
    final imageB = Uint8List.fromList([4, 5, 6]);
    config.vibeConfigListV4.add(
      VibeConfigV4(
        fileName: 'A.png',
        imageBytes: imageA,
        referenceStrength: 0.6,
      ),
    );
    config.setVibeEnabled(true);

    final command = viewmodel.createGenerationCommand(workerIndex: 0);
    final completion = command.executeWithFuture();
    await encoder.firstRequestStarted.future
        .timeout(const Duration(seconds: 2));
    expect(encoder.requestedImages, [imageA]);

    config.vibeConfigListV4
      ..clear()
      ..add(
        VibeConfigV4(
          fileName: 'B.png',
          imageBytes: imageB,
          referenceStrength: 0.6,
        ),
      );
    encoder.releaseFirst.complete('encoding-A');
    await completion.timeout(const Duration(seconds: 2));

    expect(encoder.requestedImages, [imageA, imageB]);
    expect(api.payloads, hasLength(1));
    expect(
      _parameters(api.payloads.single)['reference_image_multiple'],
      ['encoding-B'],
    );
    viewmodel.dispose();
  });

  testWidgets('I2I retry uses a changed mask instead of the cached mask',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.i2iConfig.setImage(_solidPng(80, 90, 100));
    config.i2iConfig.setMask(_maskPng(left: true), const []);
    config.setI2iEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.i2iConfig.setMask(_maskPng(left: false), const []);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    final first = _parameters(api.payloads.first)['mask'] as String;
    final second = _parameters(api.payloads.last)['mask'] as String;
    expect(second, isNot(first));
    viewmodel.dispose();
  });

  testWidgets('I2I retry becomes img2img after its mask is removed',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.i2iConfig.setImage(_solidPng(80, 90, 100));
    config.i2iConfig.setMask(_maskPng(left: true), const []);
    config.setI2iEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.i2iConfig.removeMask();
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(api.payloads.last['action'], 'img2img');
    expect(_parameters(api.payloads.last).containsKey('mask'), isFalse);
    viewmodel.dispose();
  });

  testWidgets('I2I retry applies changed strength and noise', (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.i2iConfig.setImage(_solidPng(80, 90, 100));
    config.i2iConfig
      ..setStrength(0.25)
      ..setNoise(0.1);
    config.setI2iEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.i2iConfig
      ..setStrength(0.8)
      ..setNoise(0.4);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    final parameters = _parameters(api.payloads.last);
    expect(parameters['strength'], closeTo(0.8, 0.000001));
    expect(parameters['noise'], closeTo(0.4, 0.000001));
    viewmodel.dispose();
  });

  testWidgets('I2I retry applies changed request size', (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.i2iConfig
      ..setImage(_solidPng(80, 90, 100))
      ..setRequestSize(const GenerationSize(width: 832, height: 1216));
    config.setI2iEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.i2iConfig.setRequestSize(
      const GenerationSize(width: 1024, height: 1024),
    );
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    final parameters = _parameters(api.payloads.last);
    expect(parameters['width'], 1024);
    expect(parameters['height'], 1024);
    viewmodel.dispose();
  });

  testWidgets('I2I retry applies a newly selected manual focus frame',
      (tester) async {
    final api = _RecordingFailureApiService();
    final viewmodel = _testGenerationViewmodel(apiService: api);
    final config = GetIt.I<PayloadConfig>();
    config.i2iConfig.setImage(_solidPng(80, 90, 100));
    config.setI2iEnabled(true);
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    config.i2iConfig.setManualFocusFrame(
      const CropRect(x: 8, y: 8, w: 48, h: 48),
    );
    await _runCommand(
      tester,
      viewmodel.createGenerationCommand(workerIndex: 0),
    );

    expect(api.payloads.last['action'], 'infill');
    expect(_parameters(api.payloads.last)['mask'], isNotNull);
    viewmodel.dispose();
  });

  test('Enhance preparation is cancelled when its image is removed', () async {
    final viewmodel = _EnhanceRecordingViewmodel();
    final enhance = GetIt.I<PayloadConfig>().enhanceConfig;
    enhance.setImage(_solidPng(255, 0, 0));

    final pending = viewmodel.runEnhanceGeneration();
    enhance.removeImage();
    final started = await pending;

    expect(started, isFalse);
    expect(viewmodel.capturedBatch, isNull);
    viewmodel.dispose();
  });

  test('Enhance preparation is cancelled when scale or preset changes',
      () async {
    final viewmodel = _EnhanceRecordingViewmodel();
    final enhance = GetIt.I<PayloadConfig>().enhanceConfig;
    enhance.setImage(_solidPng(255, 0, 0));

    final pending = viewmodel.runEnhanceGeneration();
    enhance
      ..setScale(1.0)
      ..setPresetIndex(4);
    final started = await pending;

    expect(started, isFalse);
    expect(viewmodel.capturedBatch, isNull);
    viewmodel.dispose();
  });

  for (final testCase in <({
    String name,
    void Function(PayloadConfig config) change,
  })>[
    (
      name: 'prompt',
      change: (config) => config.rootPromptConfig.strs = ['changed prompt'],
    ),
    (
      name: 'model',
      change: (config) => config.paramConfig.model = 'nai-diffusion-3',
    ),
    (
      name: 'API token',
      change: (config) => config.settings.updatePrimaryApiKey('pst-changed'),
    ),
  ]) {
    test('Enhance preparation is cancelled when ${testCase.name} changes',
        () async {
      final barrier = Completer<void>();
      final viewmodel = _EnhanceRecordingViewmodel(
        preparationFeedbackBarrier: () => barrier.future,
      );
      final config = GetIt.I<PayloadConfig>();
      config.enhanceConfig.setImage(_solidPng(255, 0, 0));

      final pending = viewmodel.runEnhanceGeneration();
      expect(viewmodel.isPreparingEnhance, isTrue);
      testCase.change(config);
      barrier.complete();

      expect(await pending, isFalse);
      expect(viewmodel.capturedBatch, isNull);
      viewmodel.dispose();
    });
  }

  testWidgets(
      'Director response keeps the request snapshot while config changes',
      (tester) async {
    final api = _BlockingApiService(_successResponse());
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _NoopFileService(),
      prepareDirectorToolRequest:
          const _PassthroughPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final config = GetIt.I<PayloadConfig>().directorToolConfig;
    final a = _solidPng(255, 0, 0);
    final b = _solidPng(0, 0, 255);
    config
      ..setImage(a)
      ..setType('lineart');

    expect(await viewmodel.runDirectorTool(), isTrue);
    for (var attempt = 0; attempt < 20 && api.payloads.isEmpty; attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(api.payloads, hasLength(1));
    config
      ..setImage(b)
      ..setType('bg-removal');
    api.release.complete();
    await tester.pumpAndSettle();

    expect(api.payloads.single['req_type'], 'lineart');
    expect(api.payloads.single['image'], base64Encode(a));
    expect(viewmodel.lastDirectorCommand, isNull,
        reason: 'A new source must not display the previous source result.');
    expect(viewmodel.commandList.single.value.imageBytes, isNotNull);
    expect(viewmodel.commandList.single.value.additionalInfo['req_type'],
        'lineart');
    viewmodel.dispose();
  });

  test(
      'Focus inpaint response composites onto initiating A after source becomes B',
      () async {
    final api = _FirstRequestBlockingImageApiService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _NoopFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
      prepareI2iBatch: _prepareI2iBatchWithoutIsolate,
    );
    final config = GetIt.I<PayloadConfig>();
    final initiatingImage = _solidPng(240, 20, 20);
    config.i2iConfig.setImage(initiatingImage);
    config.i2iConfig.setMask(
      _maskPng(left: true),
      const [],
      focusFrame: const CropRect(x: 0, y: 0, w: 32, h: 64),
    );
    config.setI2iEnabled(true);

    final command = viewmodel.createGenerationCommand(
      workerIndex: 0,
      presetBatch: _smallSerialSplitBatch(initiatingImage),
    );
    final completion = command.executeWithFuture();
    await api.firstRequestStarted.future.timeout(const Duration(seconds: 5));
    expect(api.payloads, hasLength(1), reason: command.value.info);
    config.i2iConfig.setImage(_solidPng(20, 20, 240));
    api.releaseFirstRequest.complete();
    await completion.timeout(const Duration(seconds: 5));

    expect(command.isExecuting.value, isFalse);
    final output = img.decodePng(command.value.imageBytes!)!;
    final untouched = output.getPixel(63, 32);
    expect(untouched.r.toInt(), greaterThan(untouched.b.toInt()));
    expect(untouched.r.toInt(), greaterThan(180));
    viewmodel.dispose();
  });

  test(
      'split inpaint freezes prompt model references and seed before first await',
      () async {
    final api = _FirstRequestBlockingImageApiService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _NoopFileService(),
    );
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig
      ..selectionMethod = 'single_sequential'
      ..shuffled = false
      ..num = 1
      ..strs = ['prompt-A', 'prompt-next'];
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'precise-A', fileName: 'A.png'),
    );
    config.setPreciseReferenceEnabled(true);
    final batch = _smallSerialSplitBatch(_solidPng(240, 20, 20));

    final command = viewmodel.createGenerationCommand(
      workerIndex: 0,
      presetBatch: batch,
    );
    final completion = command.executeWithFuture();
    await api.firstRequestStarted.future.timeout(const Duration(seconds: 5));
    expect(api.payloads, hasLength(1), reason: command.value.info);

    config.rootPromptConfig.strs = ['prompt-B'];
    config.paramConfig.model = 'nai-diffusion-3';
    config.paramConfig.seed = 987654321;
    config.preciseReferenceConfigList
      ..clear()
      ..add(
        PreciseReferenceConfig(imageB64: 'precise-B', fileName: 'B.png'),
      );
    config.i2iConfig.setImage(_solidPng(20, 20, 240));
    api.releaseFirstRequest.complete();
    await completion.timeout(const Duration(seconds: 5));

    expect(command.isExecuting.value, isFalse);
    expect(api.payloads, hasLength(2));
    final first = api.payloads.first;
    final second = api.payloads.last;
    expect(first['input'], 'prompt-A');
    expect(second['input'], first['input']);
    expect(second['model'], first['model']);
    expect(second['action'], first['action']);
    expect(_parameters(second)['seed'], _parameters(first)['seed']);
    expect(
      _parameters(second)['director_reference_images'],
      ['precise-A'],
    );
    expect(
      _parameters(second)['director_reference_images'],
      _parameters(first)['director_reference_images'],
    );
    expect(
      _parameters(second)['image'],
      isNot(_parameters(first)['image']),
    );
    final secondSource = img.decodePng(
      base64Decode(_parameters(second)['image'] as String),
    )!;
    final updatedContext = secondSource.getPixel(0, 32);
    final untouchedContext = secondSource.getPixel(31, 32);
    expect(updatedContext.g.toInt(), greaterThan(updatedContext.r.toInt()));
    expect(untouchedContext.r.toInt(), greaterThan(untouchedContext.g.toInt()));
    viewmodel.dispose();
  });

  test('parallel PR preprocessing keeps both source color identities',
      () async {
    final results = await Future.wait([
      PreciseReferenceConfig.fromBytes(_solidPng(255, 0, 0), 'A.png'),
      PreciseReferenceConfig.fromBytes(_solidPng(0, 0, 255), 'B.png'),
    ]);

    final prepare = PreparePreciseReferenceUseCase();
    final prepared = await Future.wait([
      for (final reference in results)
        prepare.prepareAll(
          references: [reference],
          model: 'nai-diffusion-4-5-full',
        ),
    ]);
    final a = img.decodePng(base64Decode(prepared[0].single))!;
    final b = img.decodePng(base64Decode(prepared[1].single))!;
    final aPixel = a.getPixel(a.width ~/ 2, a.height ~/ 2);
    final bPixel = b.getPixel(b.width ~/ 2, b.height ~/ 2);
    expect(aPixel.r.toInt(), greaterThan(aPixel.b.toInt()));
    expect(bPixel.b.toInt(), greaterThan(bPixel.r.toInt()));
  });

  test('100 cross-feature payload builds never leak inactive image fields', () {
    final config = GetIt.I<PayloadConfig>();
    for (var index = 0; index < 100; index++) {
      config.resetTransientConfigs();
      config.preciseReferenceConfigList.add(
        PreciseReferenceConfig(
          imageB64: 'precise-$index',
          fileName: 'precise-$index.png',
        ),
      );
      config.setPreciseReferenceEnabled(true);
      final precise = GeneratePayloadUseCase(payloadConfig: config)().payload;
      final preciseParams = _parameters(precise);
      expect(preciseParams['director_reference_images'], ['precise-$index']);
      expect(preciseParams['reference_image_multiple'] ?? const [], isEmpty);
      expect(preciseParams.containsKey('image'), isFalse);

      config.vibeConfigListV4.add(
        VibeConfigV4(
          fileName: 'vibe-$index.png',
          vibeB64: 'vibe-$index',
          referenceStrength: 0.5,
        ),
      );
      config.setVibeEnabled(true);
      final vibe = GeneratePayloadUseCase(payloadConfig: config)().payload;
      final vibeParams = _parameters(vibe);
      expect(vibeParams['reference_image_multiple'], ['vibe-$index']);
      expect(vibeParams['director_reference_images'] ?? const [], isEmpty);
      expect(vibeParams.containsKey('image'), isFalse);
    }
  });
}
