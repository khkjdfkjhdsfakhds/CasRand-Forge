import 'package:nai_casrand/data/models/prompt_token_snapshot.dart';
import 'package:nai_casrand/ui/generation_page/widgets/prompt_token_usage.dart';
import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';
import 'package:nai_casrand/data/use_cases/enhance_request_options.dart';
import 'package:nai_casrand/data/use_cases/autocrop_planner.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_command/flutter_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:http/http.dart' as http;
import 'package:nai_casrand/data/models/api_token_config.dart';
import 'package:nai_casrand/data/models/api_request.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/navigation_request.dart';
import 'package:nai_casrand/data/models/opus_usage.dart';
import 'package:nai_casrand/data/models/generation_size.dart';
import 'package:nai_casrand/data/models/generation_performance_diagnostics.dart';
import 'package:nai_casrand/data/models/i2i_config.dart';
import 'package:nai_casrand/data/models/info_card_content.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/models/vibe_config.dart';
import 'package:nai_casrand/data/models/vibe_config_v4.dart';
import 'package:nai_casrand/data/services/account_service.dart';
import 'package:nai_casrand/data/services/api_service.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/data/services/file_service.dart';
import 'package:nai_casrand/data/services/generated_image_storage.dart';
import 'package:nai_casrand/data/use_cases/anlas_cost.dart';
import 'package:nai_casrand/data/use_cases/encode_vibe_use_case.dart';
import 'package:nai_casrand/data/use_cases/generate_payload_use_case.dart';
import 'package:nai_casrand/data/use_cases/i2i_request_size.dart';
import 'package:nai_casrand/data/use_cases/prepare_director_tool_request_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_scheduler.dart';
import 'package:nai_casrand/ui/generation_page/widgets/classic_info_card.dart';
import 'package:nai_casrand/ui/generation_page/widgets/info_card.dart';

import 'i2i_pixel_goldens.dart';

Future<void> _skipPreparationFeedbackBarrier() async {}

class _FakeEncodeVibeUseCase extends EncodeVibeUseCase {
  int calls = 0;
  int failuresRemaining = 0;
  Completer<String>? blocker;
  final List<double> informationValues = [];
  final List<String> models = [];

  @override
  Future<String> call({
    required Uint8List imageBytes,
    required double informationExtracted,
    required String model,
    required String token,
    required String proxy,
    String endpoint = EncodeVibeUseCase.officialEndpoint,
    bool Function()? shouldSend,
  }) async {
    calls++;
    informationValues.add(informationExtracted);
    models.add(model);
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw const VibeEncodingException('simulated encode failure');
    }
    final pending = blocker;
    if (pending != null) return pending.future;
    return 'encoding-$calls';
  }
}

class _FakePrepareDirectorToolRequestUseCase
    extends PrepareDirectorToolRequestUseCase {
  const _FakePrepareDirectorToolRequestUseCase(this.result);

  final PreparedDirectorToolImage result;

  @override
  Future<PreparedDirectorToolImage> call({
    required Uint8List imageBytes,
    required int width,
    required int height,
  }) async =>
      result;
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

class _FailingPrepareDirectorToolRequestUseCase
    extends PrepareDirectorToolRequestUseCase {
  const _FailingPrepareDirectorToolRequestUseCase();

  @override
  Future<PreparedDirectorToolImage> call({
    required Uint8List imageBytes,
    required int width,
    required int height,
  }) {
    throw const FormatException('invalid Director source');
  }
}

class _FakeApiService extends ApiService {
  final ApiResponse response;
  int calls = 0;
  final List<ApiRequest> requests = [];

  _FakeApiService(
    this.response, {
    super.diagnosticObserver,
  });

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    calls++;
    requests.add(request);
    return response;
  }
}

class _SequenceApiService extends ApiService {
  _SequenceApiService(Iterable<ApiResponse> responses)
      : responses = List.of(responses);

  final List<ApiResponse> responses;
  final List<ApiRequest> requests = [];

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    requests.add(request);
    return responses.removeAt(0);
  }
}

class _BlockingApiService extends ApiService {
  final Completer<ApiResponse> response = Completer<ApiResponse>();
  int calls = 0;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) {
    calls++;
    return response.future;
  }
}

class _WaitingFanoutApiService extends ApiService {
  _WaitingFanoutApiService(this.expectedCalls, this.response);

  final int expectedCalls;
  final ApiResponse response;
  final List<ApiRequest> requests = [];
  final Completer<void> allStarted = Completer<void>();

  @override
  Future<http.Response> get(
    Uri url, {
    required String proxy,
    Map<String, String>? headers,
  }) async =>
      http.Response('', 404);

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    requests.add(request);
    if (requests.length == expectedCalls && !allStarted.isCompleted) {
      allStarted.complete();
    }
    await allStarted.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () => throw StateError('fan-out requests did not all start'),
    );
    return response;
  }
}

class _FirstSuccessThenBlockingApiService extends ApiService {
  _FirstSuccessThenBlockingApiService(this.successData);

  final Uint8List successData;
  final Completer<ApiResponse> blockedResponse = Completer<ApiResponse>();
  final Map<String, int> callsByAuthorization = {};
  int calls = 0;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) {
    calls++;
    final authorization = request.headers['authorization'] ?? '';
    final accountCalls = (callsByAuthorization[authorization] ?? 0) + 1;
    callsByAuthorization[authorization] = accountCalls;
    if (accountCalls == 1) {
      return Future.value(ApiResponse(status: '200', data: successData));
    }
    return blockedResponse.future;
  }
}

class _FakeAccountService extends AccountService {
  _FakeAccountService({
    List<SubscriptionInfo?> responses = const [],
    this.blocker,
  }) : responses = List.of(responses);

  final List<SubscriptionInfo?> responses;
  final Completer<SubscriptionInfo?>? blocker;
  int calls = 0;

  @override
  Future<SubscriptionInfo?> fetchSubscription({
    required String token,
    required String proxy,
    bool forceRefresh = false,
  }) async {
    calls++;
    if (responses.isNotEmpty) return responses.removeAt(0);
    final pending = blocker;
    if (pending != null) return pending.future;
    return null;
  }
}

class _ChangingOpusAccountService extends AccountService {
  int calls = 0;

  @override
  Future<SubscriptionInfo?> fetchSubscription({
    required String token,
    required String proxy,
    bool forceRefresh = false,
  }) async {
    calls++;
    return SubscriptionInfo(
      anlas: 100 - calls,
      tier: 3,
      active: true,
      usage: OpusUsage(
        percent: 80 - calls.toDouble(),
        isNegative: false,
        secondsPerPercent: 6048,
        observedAt: DateTime(2026, 8, 21).add(Duration(seconds: calls)),
      ),
    );
  }
}

class _PerTokenAccountService extends AccountService {
  _PerTokenAccountService(this.snapshots);

  final Map<String, SubscriptionInfo> snapshots;
  final Map<String, int> calls = {};
  final Completer<SubscriptionInfo?> laterCalls = Completer();

  @override
  Future<SubscriptionInfo?> fetchSubscription({
    required String token,
    required String proxy,
    bool forceRefresh = false,
  }) async {
    final call = (calls[token] ?? 0) + 1;
    calls[token] = call;
    if (call == 1) return snapshots[token];
    return laterCalls.future;
  }
}

class _TokenSequenceAccountService extends AccountService {
  _TokenSequenceAccountService(Map<String, List<SubscriptionInfo?>> responses)
      : responses = {
          for (final entry in responses.entries)
            entry.key: List.of(entry.value),
        };

  final Map<String, List<SubscriptionInfo?>> responses;

  @override
  Future<SubscriptionInfo?> fetchSubscription({
    required String token,
    required String proxy,
    bool forceRefresh = false,
  }) async {
    return responses[token]!.removeAt(0);
  }
}

class _FixedPerTokenAccountService extends AccountService {
  _FixedPerTokenAccountService(this.snapshots);

  final Map<String, SubscriptionInfo> snapshots;
  final Map<String, int> calls = {};

  @override
  Future<SubscriptionInfo?> fetchSubscription({
    required String token,
    required String proxy,
    bool forceRefresh = false,
  }) async {
    final count = (calls[token] ?? 0) + 1;
    calls[token] = count;
    final snapshot = snapshots[token];
    if (snapshot == null || count == 1 || snapshot.anlas == 0) {
      return snapshot;
    }
    return SubscriptionInfo(
      anlas: max(0, snapshot.anlas! - 30 * (count - 1)),
      tier: snapshot.tier,
      active: snapshot.active,
      usage: snapshot.usage,
      expiresAt: snapshot.expiresAt,
    );
  }
}

class _RecordingFileService extends FileService {
  final List<String> savedNames = [];
  final List<Uint8List> savedBytes = [];

  @override
  Future<String?> savePictureToFile(
    Uint8List bytes,
    String fileName,
    String saveDir,
  ) async {
    savedNames.add(fileName);
    savedBytes.add(Uint8List.fromList(bytes));
    return '/test/$fileName';
  }

  @override
  String generateRandomString() => 'result';
}

class _FailOnceFileService extends _RecordingFileService {
  bool _shouldFail = true;

  @override
  Future<String?> savePictureToFile(
    Uint8List bytes,
    String fileName,
    String saveDir,
  ) async {
    savedNames.add(fileName);
    if (_shouldFail) {
      _shouldFail = false;
      throw StateError('simulated storage failure');
    }
    return '/test/$fileName';
  }
}

class _RecordingGeneratedImageStorage implements GeneratedImageStorage {
  final GeneratedImageStorage delegate;
  final List<GeneratedImageStorageRequest> requests = [];
  final List<GeneratedImageStorageSubmission> submissions = [];

  _RecordingGeneratedImageStorage(this.delegate);

  @override
  GeneratedImageStorageSubmission submit(GeneratedImageStorageRequest request) {
    requests.add(request);
    final submission = delegate.submit(request);
    submissions.add(submission);
    return submission;
  }
}

class _DelayedGeneratedImageStorage implements GeneratedImageStorage {
  final Completer<GeneratedImageFile?> publication = Completer();
  GeneratedImageStorageSubmission? submission;

  @override
  GeneratedImageStorageSubmission submit(GeneratedImageStorageRequest request) {
    return submission = GeneratedImageStorageSubmission.start(
      previewBytes: request.pngBytes,
      publish: () => publication.future,
    );
  }
}

class _QueuedDelayedGeneratedImageStorage implements GeneratedImageStorage {
  final List<Completer<GeneratedImageFile?>> publications = [];
  final List<GeneratedImageStorageSubmission> submissions = [];

  @override
  GeneratedImageStorageSubmission submit(GeneratedImageStorageRequest request) {
    final publication = Completer<GeneratedImageFile?>();
    publications.add(publication);
    final submission = GeneratedImageStorageSubmission.start(
      previewBytes: request.pngBytes,
      publish: () => publication.future,
    );
    submissions.add(submission);
    return submission;
  }
}

Uint8List directorResponseZip(List<Uint8List> images) {
  final archive = Archive();
  for (final (index, bytes) in images.indexed) {
    archive.addFile(ArchiveFile('image_$index.png', bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

Uint8List indexedResponseZip(Map<int, Uint8List> images) {
  final archive = Archive();
  for (final entry in images.entries) {
    archive.addFile(ArchiveFile(
      'image_${entry.key}.png',
      entry.value.length,
      entry.value,
    ));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

Future<void> waitForCurrentCommand(
  WidgetTester tester,
  GenerationPageViewmodel viewmodel,
) async {
  await tester.pump(const Duration(milliseconds: 1));
  final command = viewmodel.currentCommand;
  if (command == null || !command.isExecuting.value) {
    await tester.pump();
    return;
  }
  final completer = Completer<void>();
  void listener() {
    if (!command.isExecuting.value && !completer.isCompleted) {
      completer.complete();
    }
  }

  command.isExecuting.addListener(listener);
  await tester.runAsync(
    () => completer.future.timeout(const Duration(seconds: 10)),
  );
  command.isExecuting.removeListener(listener);
  await tester.pump();
}

class _SchedulingViewmodel extends GenerationPageViewmodel {
  int nextCommandCalls = 0;

  @override
  void nextCommand() {
    nextCommandCalls++;
  }
}

class _NoSubscriptionRefreshViewmodel extends GenerationPageViewmodel {
  @override
  Future<void> refreshSubscriptionSnapshot() async {}
}

class _WorkerRecordingViewmodel extends GenerationPageViewmodel {
  _WorkerRecordingViewmodel()
      : super(preparationFeedbackBarrier: _skipPreparationFeedbackBarrier);

  final List<int> createdWorkers = [];
  final List<int> createdTasks = [];
  I2iRequestBatch? lastPresetBatch;
  int? lastSeedOverride;
  String? lastPromptSuffix;
  EnhanceRequestOptions? lastEnhanceOptions;
  BatchToolSnapshot? lastToolSnapshot;

  @override
  Command<void, InfoCardContent> createGenerationCommand({
    required int workerIndex,
    I2iRequestBatch? presetBatch,
    int? seedOverride,
    String promptSuffix = '',
    EnhanceRequestOptions? enhanceOptions,
    BatchToolSnapshot? toolSnapshot,
  }) {
    createdWorkers.add(workerIndex);
    lastPresetBatch = presetBatch;
    lastSeedOverride = seedOverride;
    lastPromptSuffix = promptSuffix;
    lastEnhanceOptions = enhanceOptions;
    lastToolSnapshot = toolSnapshot;
    return Command.createAsyncNoParam(
      () async => InfoCardContent(
        title: 'worker-$workerIndex',
        info: '',
        additionalInfo: const {},
      ),
      initialValue: InfoCardContent.fromEmpty(),
    );
  }

  @override
  Command<void, InfoCardContent> createScheduledGenerationCommand({
    required int workerIndex,
    required GenerationLease lease,
  }) {
    createdTasks.add(lease.taskNumber);
    return createGenerationCommand(workerIndex: workerIndex);
  }

  /// Records the command without executing it, so tests stay free of the
  /// zero-duration notification timers flutter_command schedules.
  @override
  void addAndRunCommand(Command<void, InfoCardContent> command) {
    commandList.add(command);
    notifyListeners();
  }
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
          strs: ['test negative prompt'],
          prompts: [],
        ),
        characterConfigList: [],
        savedPromptConfigList: [],
        paramConfig: ParamConfig(
          sizes: const [GenerationSize(width: 832, height: 1216)],
          randomSeed: true,
          seed: 42,
        ),
        settings: Settings.fromJson({
          'generation_count': 0,
          'generation_interval': 10,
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

  testWidgets('pending token count never delays actual generation submission',
      (tester) async {
    final config = GetIt.I<PayloadConfig>()..promptMode = PromptMode.fixed;
    config.paramConfig.model = 'nai-diffusion-5-full';
    config.rootPromptConfig =
        PayloadConfig.fixedPromptConfig('a girl with blue eyes');
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings.debugApiEnabled = true;
    final pendingCount = Completer<List<int>>();
    var countCalls = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: PromptTokenUsage(
                metadata: const {
          "model": "nai-diffusion-5-full",
          "input": "previous image",
          "negative_prompt": "",
        },
                counter: (_, __) {
                  countCalls++;
                  return pendingCount.future;
                }))));
    await tester.pump(const Duration(milliseconds: 200));
    expect(countCalls, 1);
    final bytes =
        Uint8List.fromList(img.encodePng(img.Image(width: 64, height: 64)));
    final api = _FakeApiService(
        ApiResponse(status: '200', data: directorResponseZip([bytes])));
    final vm = GenerationPageViewmodel(
        apiService: api, fileService: _RecordingFileService());
    vm.startGeneration();
    await waitForCurrentCommand(tester, vm);
    expect(api.calls, 1);
    expect(pendingCount.isCompleted, isFalse);
    expect(PromptTokenSnapshots.instance.latest(config)!.positive,
        ['a girl with blue eyes']);
    expect(vm.commandList.single.value.imageBytes, isNotNull);
    vm.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    pendingCount.complete([5, 0]);
    await tester.pump();
  });

  testWidgets(
      'successful corrupt response is never automatically submitted again',
      (tester) async {
    final bytes = Uint8List.fromList([80, 75, 3, 4, 0]);
    final api = _FakeApiService(ApiResponse(status: '200', data: bytes));
    final vm = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
    );
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings.debugApiEnabled = true;
    vm.startGeneration();
    await waitForCurrentCommand(tester, vm);
    await tester.pump(const Duration(seconds: 6));
    await waitForCurrentCommand(tester, vm);
    await tester.pump(const Duration(seconds: 16));
    await waitForCurrentCommand(tester, vm);
    expect(api.calls, 1);
    final retained = vm.commandList.single.value.receivedResponses.single;
    expect(retained.bytes, orderedEquals(bytes));
    expect(retained.logicalTaskId, startsWith('generation:'));
    expect(retained.logicalTaskId, endsWith(':1'));
    expect(retained.responseIndex, 0);
    expect(
        vm.commandList.single.value
            .copyWith(anlasRemaining: 42)
            .receivedResponses
            .single,
        same(retained));
    expect(vm.commandStatus.currentGenerationCount, 0);
    expect(vm.commandStatus.isWaitingForNextGeneration.value, isFalse);
    expect(vm.commandList.single.value.info,
        contains('automatic resubmission stopped'));
    vm.dispose();
  });

  testWidgets('successful infill response survives local compositing failure',
      (tester) async {
    final source = img.Image(width: 64, height: 64, numChannels: 4);
    img.fill(source, color: img.ColorRgba8(20, 100, 180, 255));
    final mask = img.Image(width: 64, height: 64, numChannels: 3);
    img.fill(mask, color: img.ColorRgb8(255, 255, 255));
    final response = directorResponseZip([
      Uint8List.fromList(img.encodePng(img.Image(width: 32, height: 32))),
    ]);
    final api = _FakeApiService(ApiResponse(status: '200', data: response));
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config.i2iConfig
      ..setImage(Uint8List.fromList(img.encodePng(source)))
      ..setMask(Uint8List.fromList(img.encodePng(mask)), []);
    config.i2iEnabled = true;
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings.debugApiEnabled = true;
    final prepared = await tester.runAsync(() =>
        PrepareI2iRequestUseCase(config: config.i2iConfig)
            .planBatch(targetWidth: 64, targetHeight: 64));
    final vm = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
      prepareI2iBatch: (
              {required config,
              required targetWidth,
              required targetHeight,
              required transparentBackground}) async =>
          prepared,
    );
    vm.startGeneration();
    for (var attempt = 0;
        attempt < 100 && vm.commandList.single.value.receivedResponses.isEmpty;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(seconds: 16));
    expect(api.calls, 1);
    final content = vm.commandList.single.value;
    expect(content.info, contains('automatic resubmission stopped'));
    expect(content.info, contains('does not match'));
    expect(content.receivedResponses.single.bytes, orderedEquals(response));
    expect(
        vm.commandStatus.outcomeUnknownFor(vm.commandList.single), isNotNull);
    vm.dispose();
  });

  test('Enhance prepares once in background and forwards website overrides',
      () async {
    final viewmodel = _WorkerRecordingViewmodel();
    final config = GetIt.I<PayloadConfig>();
    final originalPrompt = List<String>.of(config.rootPromptConfig.strs);
    final originalSeed = config.paramConfig.seed;
    final sourceImage = img.Image(width: 64, height: 64, numChannels: 3);
    img.fill(sourceImage, color: img.ColorRgb8(60, 90, 150));
    final sourceBytes = Uint8List.fromList(img.encodePng(sourceImage));
    config.enhanceConfig.setImage(sourceBytes);

    final firstRun = viewmodel.runEnhanceGeneration();
    expect(viewmodel.isPreparingEnhance, isTrue);
    expect(await viewmodel.runEnhanceGeneration(), isFalse);
    expect(await firstRun, isTrue);

    expect(viewmodel.isPreparingEnhance, isFalse);
    expect(viewmodel.createdWorkers, [0]);
    expect(viewmodel.lastSeedOverride, inInclusiveRange(0, 0xFFFFFFFF));
    expect(viewmodel.lastPromptSuffix, isEmpty);
    expect(viewmodel.lastPresetBatch?.plans, hasLength(1));
    final plan = viewmodel.lastPresetBatch!.plans.single;
    final prepared = img.decodePng(base64Decode(plan.imageB64))!;
    expect(prepared.width, plan.width);
    expect(prepared.height, plan.height);
    expect(prepared.getPixel(0, 0).r, 60);
    expect(config.enhanceConfig.imageBytes, sourceBytes);
    expect(plan.width, config.enhanceConfig.targetSize.width);
    expect(plan.height, config.enhanceConfig.targetSize.height);
    expect(plan.strength, config.enhanceConfig.strength);
    expect(plan.noise, config.enhanceConfig.noise);
    expect(config.rootPromptConfig.strs, originalPrompt);
    expect(config.paramConfig.seed, originalSeed);
  });

  test('Max prepares the original size and retains source transparency',
      () async {
    final viewmodel = _WorkerRecordingViewmodel();
    final config = GetIt.I<PayloadConfig>();
    final image = img.Image(width: 64, height: 64, numChannels: 4);
    img.fill(image, color: img.ColorRgba8(60, 90, 150, 128));
    config.enhanceConfig.setImage(Uint8List.fromList(img.encodePng(image)));
    config.enhanceConfig.selectMax();
    expect(await viewmodel.runEnhanceGeneration(), isTrue);
    expect(viewmodel.lastEnhanceOptions?.upscale, isTrue);
    final plan = viewmodel.lastPresetBatch!.plans.single;
    expect(plan.width, 64);
    expect(plan.height, 64);
    final prepared = img.decodePng(base64Decode(plan.imageB64))!;
    expect(prepared.width, 64);
    expect(prepared.getPixel(0, 0).a, 128);
  });

  testWidgets('Remove Background adds Masked, Generated and Blend results', (
    tester,
  ) async {
    Uint8List coloredPng(int red, int green, int blue) {
      final image = img.Image(width: 32, height: 32, numChannels: 3);
      img.fill(image, color: img.ColorRgb8(red, green, blue));
      return Uint8List.fromList(img.encodePng(image));
    }

    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        coloredPng(220, 0, 0),
        coloredPng(0, 220, 0),
        coloredPng(0, 0, 220),
      ]),
    ));
    final files = _RecordingFileService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
      prepareDirectorToolRequest:
          const _PassthroughPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final payload = GetIt.I<PayloadConfig>();
    payload.settings.debugApiEnabled = true;
    payload.directorToolConfig.setImage(coloredPng(80, 80, 80));

    expect(await viewmodel.runDirectorTool(), isTrue);
    await tester.pumpAndSettle();

    expect(api.calls, 1);
    expect(viewmodel.commandList, hasLength(3));
    expect(files.savedNames, hasLength(3));
    final results = viewmodel.commandList.reversed
        .map((command) => command.value)
        .toList(growable: false);
    expect(
      results
          .map((result) => result.additionalInfo['background_removal_variant']),
      ['Masked', 'Generated', 'Blend'],
    );
    expect(results.map((result) => result.imageBytes), everyElement(isNotNull));
    expect(results[0].anlasCost, 6);
    expect(results[0].anlasCostIsEstimated, isTrue);
    expect(results[1].title, contains('generated'));
    expect(results[2].title, contains('blend'));
  });

  testWidgets('Director Tools send Takoma its multipart augment request', (
    tester,
  ) async {
    final api = _FakeApiService(ApiResponse(
      status: '500',
      data: Uint8List.fromList(utf8.encode('{"message":"expected failure"}')),
    ));
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      prepareDirectorToolRequest:
          const _PassthroughPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final payload = GetIt.I<PayloadConfig>();
    final settings = payload.settings;
    settings.updatePrimaryApiKey('takoma-test-token');
    settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'Takoma',
        token: 'takoma-test-token',
        isPrimary: true,
        apiBaseUrl: 'https://api.takoma.app',
      ));
    final sourceBytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 32, height: 32, numChannels: 3)),
    );
    payload.directorToolConfig.setImage(sourceBytes);

    expect(await viewmodel.runDirectorTool(), isTrue);
    await tester.pumpAndSettle();

    final request = api.requests.single;
    expect(request.endpoint, 'https://api.takoma.app/ai/augment-image');
    final parts = request.multipart!.parts;
    expect(parts.map((part) => part.field), ['image', 'request']);
    expect(parts.first.fileName, 'blob');
    expect(parts.first.contentType, 'image/png');
    expect(parts.first.bytes, sourceBytes);
    expect(parts.last.fileName, 'blob');
    expect(parts.last.contentType, 'application/json');
    final form =
        jsonDecode(utf8.decode(parts.last.bytes)) as Map<String, dynamic>;
    expect(form['req_type'], 'bg-removal');
    expect(form['image'], 'image');
    expect(form['width'], 32);
    expect(form['height'], 32);
    viewmodel.dispose();
  });

  testWidgets('Director Tools keep the JSON body for official NovelAI', (
    tester,
  ) async {
    final api = _FakeApiService(ApiResponse(
      status: '500',
      data: Uint8List.fromList(utf8.encode('{"message":"expected failure"}')),
    ));
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      prepareDirectorToolRequest:
          const _PassthroughPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final payload = GetIt.I<PayloadConfig>();
    payload.settings.updatePrimaryApiKey('official-test-token');
    payload.directorToolConfig.setImage(Uint8List.fromList(
      img.encodePng(img.Image(width: 32, height: 32, numChannels: 3)),
    ));

    expect(await viewmodel.runDirectorTool(), isTrue);
    await tester.pumpAndSettle();

    final request = api.requests.single;
    expect(request.endpoint, 'https://image.novelai.net/ai/augment-image');
    expect(request.multipart, isNull);
    expect(request.payload['req_type'], 'bg-removal');
    expect(base64Decode(request.payload['image'] as String), isNotEmpty);
    viewmodel.dispose();
  });

  testWidgets(
      'Director storage failure keeps its paid result and retries only storage',
      (tester) async {
    final outputImage = img.Image(width: 32, height: 32, numChannels: 3);
    final outputBytes = Uint8List.fromList(img.encodePng(outputImage));
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([outputBytes, outputBytes, outputBytes]),
    ));
    final files = _FailOnceFileService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
      prepareDirectorToolRequest:
          const _PassthroughPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final payload = GetIt.I<PayloadConfig>();
    payload.settings.debugApiEnabled = true;
    payload.directorToolConfig.setImage(outputBytes);

    expect(await viewmodel.runDirectorTool(), isTrue);
    for (var attempt = 0;
        attempt < 100 &&
            viewmodel.currentCommand?.value.imageArtifact?.status !=
                GeneratedImageStorageStatus.failed;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    expect(api.calls, 1);
    expect(viewmodel.currentCommand?.value.imageBytes, outputBytes);
    expect(
      viewmodel.currentCommand?.value.imageArtifact?.status,
      GeneratedImageStorageStatus.failed,
    );

    await viewmodel.currentCommand!.value.retryImageStorage!();

    expect(api.calls, 1);
    expect(
      viewmodel.currentCommand?.value.imageArtifact?.status,
      GeneratedImageStorageStatus.saved,
    );
    viewmodel.dispose();
  });

  testWidgets('Director Tools reports HTTP JSON errors before ZIP decoding', (
    tester,
  ) async {
    final api = _FakeApiService(ApiResponse(
      status: '500',
      data: Uint8List.fromList(utf8.encode(
        '{"statusCode":500,"message":"upstream i/o timeout"}',
      )),
    ));
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      prepareDirectorToolRequest:
          const _PassthroughPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final payload = GetIt.I<PayloadConfig>();
    payload.settings.debugApiEnabled = true;
    final source = img.Image(width: 32, height: 32, numChannels: 3);
    payload.directorToolConfig.setImage(
      Uint8List.fromList(img.encodePng(source)),
    );

    expect(await viewmodel.runDirectorTool(), isTrue);
    await tester.pumpAndSettle();

    final error = viewmodel.commandList.single.value.info;
    expect(error, contains('NovelAI server timed out'));
    expect(error, contains('HTTP 500'));
    expect(error, isNot(contains('End of Central Directory')));
    expect(
        viewmodel.commandStatus.outcomeUnknownFor(viewmodel.commandList.single),
        isNull);
    viewmodel.dispose();
    await tester.pumpAndSettle();
  });

  testWidgets('Director Tools normalizes oversized sources like the website', (
    tester,
  ) async {
    final api = _FakeApiService(ApiResponse(
      status: '500',
      data: Uint8List.fromList(utf8.encode('{"message":"expected failure"}')),
    ));
    final requestImage = img.Image(width: 8, height: 8, numChannels: 3);
    final requestBytes = Uint8List.fromList(img.encodePng(requestImage));
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      prepareDirectorToolRequest: _FakePrepareDirectorToolRequestUseCase(
        PreparedDirectorToolImage(
          imageB64: base64Encode(requestBytes),
          width: 1773,
          height: 1773,
        ),
      ),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final source = img.Image(width: 64, height: 64, numChannels: 3);
    img.fill(source, color: img.ColorRgb8(30, 60, 90));
    GetIt.I<PayloadConfig>().directorToolConfig.setImage(
          Uint8List.fromList(img.encodePng(source)),
        );

    expect(await viewmodel.runDirectorTool(), isTrue);
    await tester.pumpAndSettle();

    final request = api.requests.single.payload;
    expect(request['width'], 1773);
    expect(request['height'], 1773);
    expect(base64Decode(request['image'] as String), requestBytes);
    viewmodel.dispose();
  });

  test('Director Tools exposes preparation failures once', () async {
    final viewmodel = GenerationPageViewmodel(
      prepareDirectorToolRequest:
          const _FailingPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    final source = img.Image(width: 64, height: 64, numChannels: 3);
    GetIt.I<PayloadConfig>().directorToolConfig.setImage(
          Uint8List.fromList(img.encodePng(source)),
        );

    expect(await viewmodel.runDirectorTool(), isFalse);
    expect(
      viewmodel.takeDirectorPreparationError(),
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        'invalid Director source',
      ),
    );
    expect(viewmodel.takeDirectorPreparationError(), isNull);
    viewmodel.dispose();
  });

  testWidgets(
      'generation completes without waiting for a stalled balance refresh and shows cost',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final balanceBlocker = Completer<SubscriptionInfo?>();
    final accounts = _FakeAccountService(blocker: balanceBlocker);
    final files = _RecordingFileService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: files,
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings
      ..apiKey = 'pst-test'
      ..debugApiEnabled = false;

    viewmodel.startGeneration();
    await waitForCurrentCommand(tester, viewmodel);

    expect(files.savedNames, hasLength(1));
    expect(viewmodel.currentCommand!.isExecuting.value, isFalse);
    expect(viewmodel.currentCommand!.value.anlasCost, isNotNull);
    expect(viewmodel.currentCommand!.value.anlasCostIsEstimated, isTrue);
    expect(viewmodel.commandStatus.isGenerationActive.value, isFalse);
    expect(accounts.calls, greaterThanOrEqualTo(1));

    balanceBlocker.complete(null);
    await tester.pump();
    viewmodel.dispose();
  });

  testWidgets('V5 result appears before Opus usage settles in the background', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final observedAt = DateTime.now();
    final settlement = Completer<SubscriptionInfo?>();
    final accounts = _FakeAccountService(responses: [
      SubscriptionInfo(
        anlas: 100,
        tier: 3,
        active: true,
        usage: OpusUsage(
          percent: 73,
          isNegative: false,
          secondsPerPercent: 6048,
          observedAt: observedAt,
        ),
      ),
    ], blocker: settlement);
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: _RecordingFileService(),
    );
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config.settings
      ..apiKey = 'pst-test'
      ..debugApiEnabled = false;
    await viewmodel.refreshSubscriptionSnapshot();

    viewmodel.runSingleGeneration();
    final command = viewmodel.currentCommand!;
    await waitForCurrentCommand(tester, viewmodel);

    expect(command.value.imageBytes, isNotNull);
    expect(command.value.opusUsage?.visiblePercent.round(), 73);
    expect(command.value.opusUsageIsEstimated, isTrue);
    expect(command.value.opusUsageSettling, isTrue);

    settlement.complete(SubscriptionInfo(
      anlas: 100,
      tier: 3,
      active: true,
      usage: OpusUsage(
        percent: 72,
        isNegative: false,
        secondsPerPercent: 6048,
        observedAt: observedAt.add(const Duration(seconds: 1)),
      ),
    ));

    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (command.value.opusUsageSettling &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();

    expect(command.value.opusUsage?.visiblePercent.round(), 72);
    expect(command.value.opusUsageIsEstimated, isFalse);
    expect(command.value.opusUsageSettling, isFalse);
    viewmodel.dispose();
  });

  testWidgets('finite V5 batch coalesces per-result subscription refreshes', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final accounts = _ChangingOpusAccountService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: _RecordingFileService(),
    );
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..nSamples = 4;
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings
      ..apiKey = 'pst-test'
      ..debugApiEnabled = false;
    await viewmodel.refreshSubscriptionSnapshot();

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 500 &&
            (viewmodel.commandStatus.isGenerationActive.value ||
                viewmodel.commandList.any(
                  (command) => command.value.opusUsageSettling,
                ));
        attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();

    expect(api.calls, 4);
    expect(
      viewmodel.commandList.where(
        (command) => command.value.imageBytes != null,
      ),
      hasLength(4),
    );
    expect(
      viewmodel.commandList
          .where((command) => command.value.imageBytes != null)
          .map((command) => command.value.opusUsageSettling),
      everyElement(isFalse),
    );
    // Initial snapshot + one batch baseline + one final settlement.
    expect(accounts.calls, 3);
    viewmodel.dispose();
  });

  testWidgets('longer V5 batch refreshes Opus usage every five results', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final accounts = _ChangingOpusAccountService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: _RecordingFileService(),
    );
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config
      ..generationCount = 5
      ..generationIntervalSec = 0;
    config.settings
      ..apiKey = 'pst-test'
      ..debugApiEnabled = false;
    await viewmodel.refreshSubscriptionSnapshot();

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 500 &&
            (viewmodel.commandStatus.isGenerationActive.value ||
                viewmodel.commandList.any(
                  (command) => command.value.opusUsageSettling,
                ));
        attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();

    expect(api.calls, 5);
    expect(
      viewmodel.commandList
          .where((command) => command.value.imageBytes != null)
          .map((command) => command.value.opusUsageSettling),
      everyElement(isFalse),
    );
    // Initial snapshot + baseline + one five-result refresh + final settlement.
    expect(accounts.calls, 4);
    viewmodel.dispose();
  });

  testWidgets('a winning generation is published through image storage',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final outputBytes = Uint8List.fromList(img.encodePng(outputImage));
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([outputBytes]),
    ));
    final files = _RecordingFileService();
    final storage = _RecordingGeneratedImageStorage(
      PngGeneratedImageStorage(fileService: files),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
      generatedImageStorage: storage,
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings
      ..debugApiEnabled = true
      ..outputFolderPath = '/chosen-output';

    viewmodel.startGeneration();
    await waitForCurrentCommand(tester, viewmodel);

    expect(storage.requests, hasLength(1));
    expect(storage.requests.single.pngBytes, outputBytes);
    expect(storage.requests.single.fileName, files.savedNames.single);
    expect(storage.requests.single.logicalTaskId, contains('generation:1'));
    expect(
      storage.requests.single.storagePolicy.pngOutputDirectory,
      '/chosen-output',
    );
    expect(storage.requests.single.storagePolicy.jpegEnabled, isFalse);
    expect(storage.requests.single.storagePolicy.requestOfficialWebp, isFalse);
    expect(
      (api.requests.single.payload['parameters'] as Map)
          .containsKey('image_format'),
      isFalse,
    );
    final content = viewmodel.currentCommand!.value;
    expect(content.imageArtifact, same(storage.submissions.single.artifact));
    expect(
      identical(content.imageBytes, storage.requests.single.pngBytes),
      isTrue,
    );
    expect(content.imageArtifact?.status, GeneratedImageStorageStatus.saved);
    expect(content.currentImageFile?.path, '/test/${files.savedNames.single}');
    expect(viewmodel.commandStatus.currentGenerationCount, 1);
    viewmodel.dispose();
  });

  testWidgets('storage format and folder policy are immutable per request',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 4);
    img.fill(outputImage, color: img.ColorRgba8(20, 40, 60, 255));
    final api = _BlockingApiService();
    final files = _RecordingFileService();
    final storage = _RecordingGeneratedImageStorage(
      PngGeneratedImageStorage(fileService: files),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
      generatedImageStorage: storage,
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings
      ..debugApiEnabled = true
      ..outputFolderPath = '/accepted-output'
      ..imageSaveFormat = GeneratedImageSaveFormat.webp;

    viewmodel.startGeneration();
    await tester.pump(const Duration(milliseconds: 1));
    expect(api.calls, 1);

    settings
      ..outputFolderPath = '/later-output'
      ..imageSaveFormat = GeneratedImageSaveFormat.png;
    api.response.complete(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    await waitForCurrentCommand(tester, viewmodel);

    final request = storage.requests.single;
    expect(request.storagePolicy.pngOutputDirectory, '/accepted-output');
    expect(request.storagePolicy.requestOfficialWebp, isTrue);
    viewmodel.dispose();
  });

  testWidgets('desktop JPEG settings are captured in the storage request',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(outputImage)),
        ]),
      ));
      final files = _RecordingFileService();
      final storage = _RecordingGeneratedImageStorage(
        PngGeneratedImageStorage(fileService: files),
      );
      final viewmodel = GenerationPageViewmodel(
        apiService: api,
        fileService: files,
        generatedImageStorage: storage,
      );
      GetIt.I<PayloadConfig>()
        ..generationCount = 1
        ..generationIntervalSec = 0;
      final settings = GetIt.I<PayloadConfig>().settings;
      settings
        ..debugApiEnabled = true
        ..outputFolderPath = '/shared-output'
        ..imageSaveFormat = GeneratedImageSaveFormat.jpegWithoutMetadata;

      viewmodel.startGeneration();
      await waitForCurrentCommand(tester, viewmodel);

      final policy = storage.requests.single.storagePolicy;
      expect(policy.jpegEnabled, isTrue);
      expect(policy.jpegIncludesMetadata, isFalse);
      expect(policy.requestOfficialWebp, isFalse);
      expect(policy.jpegOutputDirectory, '/shared-output');
      expect(policy.pngOutputDirectory, '/shared-output');
      viewmodel.dispose();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('mobile generation ignores persisted desktop JPEG settings',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(outputImage)),
        ]),
      ));
      final files = _RecordingFileService();
      final storage = _RecordingGeneratedImageStorage(
        PngGeneratedImageStorage(fileService: files),
      );
      final viewmodel = GenerationPageViewmodel(
        apiService: api,
        fileService: files,
        generatedImageStorage: storage,
      );
      GetIt.I<PayloadConfig>()
        ..generationCount = 1
        ..generationIntervalSec = 0;
      final settings = GetIt.I<PayloadConfig>().settings;
      settings
        ..debugApiEnabled = true
        ..outputFolderPath = '/png-output'
        ..imageSaveFormat = GeneratedImageSaveFormat.jpegWithMetadata;

      viewmodel.startGeneration();
      await waitForCurrentCommand(tester, viewmodel);

      expect(storage.requests.single.storagePolicy.jpegEnabled, isFalse);
      expect(
        storage.requests.single.storagePolicy.pngOutputDirectory,
        '/png-output',
      );
      viewmodel.dispose();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the winning PNG is visible while durable storage is pending',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final outputBytes = Uint8List.fromList(img.encodePng(outputImage));
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([outputBytes]),
    ));
    final storage = _DelayedGeneratedImageStorage();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
      generatedImageStorage: storage,
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.debugApiEnabled = true;

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 20 && storage.submission == null;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    final command = viewmodel.currentCommand!;
    expect(storage.submission, isNotNull);
    expect(command.isExecuting.value, isFalse);
    expect(
      command.value.imageArtifact,
      same(storage.submission!.artifact),
    );
    expect(command.value.imageBytes, outputBytes);
    expect(
      command.value.imageArtifact?.status,
      GeneratedImageStorageStatus.saving,
    );
    expect(viewmodel.commandStatus.currentGenerationCount, 1);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: InfoCard(command: command)),
    ));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    storage.publication.complete(const GeneratedImageFile(
      path: '/test/generated.png',
      mediaType: 'image/png',
      isPermanent: true,
    ));
    for (var attempt = 0;
        attempt < 100 &&
            command.value.imageArtifact?.status !=
                GeneratedImageStorageStatus.saved;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    expect(command.isExecuting.value, isFalse);
    expect(
      command.value.imageArtifact?.status,
      GeneratedImageStorageStatus.saved,
    );
    expect(viewmodel.commandStatus.currentGenerationCount, 1);
    viewmodel.dispose();
  });

  testWidgets('pending JPEG storage does not occupy the API worker',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final response = ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    );
    final api = _SequenceApiService([response, response]);
    final storage = _QueuedDelayedGeneratedImageStorage();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
      generatedImageStorage: storage,
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 2
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.debugApiEnabled = true;

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 100 && storage.submissions.length < 2;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    expect(api.requests, hasLength(2));
    expect(storage.submissions, hasLength(2));
    expect(viewmodel.commandStatus.currentGenerationCount, 2);
    expect(
      storage.submissions.map((submission) => submission.artifact.status),
      everyElement(GeneratedImageStorageStatus.saving),
    );

    for (var index = 0; index < storage.publications.length; index++) {
      storage.publications[index].complete(GeneratedImageFile(
        path: '/test/result-$index.png',
        mediaType: 'image/png',
        isPermanent: true,
      ));
    }
    for (var attempt = 0;
        attempt < 100 &&
            storage.submissions.any((submission) =>
                submission.artifact.status !=
                GeneratedImageStorageStatus.saved);
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    expect(viewmodel.commandStatus.currentGenerationCount, 2);
    expect(viewmodel.commandStatus.isGenerationActive.value, isFalse);
    viewmodel.dispose();
  });

  testWidgets('storage retry reuses paid bytes without a second API request',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final response = ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    );
    final api = _SequenceApiService([response, response]);
    final files = _FailOnceFileService();
    final storage = _RecordingGeneratedImageStorage(
      PngGeneratedImageStorage(fileService: files),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
      generatedImageStorage: storage,
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.debugApiEnabled = true;

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 100 &&
            (storage.submissions.isEmpty ||
                storage.submissions.first.artifact.status !=
                    GeneratedImageStorageStatus.failed);
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    expect(api.requests, hasLength(1));
    expect(storage.submissions, hasLength(1));
    expect(
      storage.submissions.first.artifact.status,
      GeneratedImageStorageStatus.failed,
    );
    expect(viewmodel.commandList.single.value.imageBytes, isNotNull);

    await viewmodel.commandList.single.value.retryImageStorage!();
    for (var attempt = 0;
        attempt < 100 && viewmodel.commandStatus.currentGenerationCount < 1;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    expect(api.requests, hasLength(1));
    expect(storage.submissions, hasLength(2));
    expect(
      storage.requests.map((request) => request.logicalTaskId).toSet(),
      hasLength(1),
    );
    expect(
      identical(
        storage.requests.first.pngBytes,
        storage.requests.last.pngBytes,
      ),
      isTrue,
    );
    expect(
      storage.requests.map((request) => request.fileName).toSet(),
      hasLength(1),
    );
    expect(
      storage.submissions.last.artifact.status,
      GeneratedImageStorageStatus.saved,
    );
    expect(viewmodel.commandStatus.currentGenerationCount, 1);
    expect(viewmodel.commandList, hasLength(1));
    expect(viewmodel.commandList.single.value.imageArtifact, isNotNull);
    viewmodel.dispose();
  });

  testWidgets('WebP format requests and saves the official WebP unchanged',
      (tester) async {
    final webp =
        base64Decode('UklGRh4AAABXRUJQVlA4TBEAAAAvAUAAAAdQiirUo/+BiOh/AAA=');
    final archive = Archive()
      ..addFile(ArchiveFile('image_0.webp', webp.length, webp));
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: Uint8List.fromList(ZipEncoder().encode(archive)!),
    ));
    final files = _RecordingFileService();
    final storage = _RecordingGeneratedImageStorage(
      PngGeneratedImageStorage(fileService: files),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
      generatedImageStorage: storage,
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0
      ..settings.debugApiEnabled = true
      ..settings.imageSaveFormat = GeneratedImageSaveFormat.webp;

    viewmodel.startGeneration();
    await waitForCurrentCommand(tester, viewmodel);

    expect(
      (api.requests.single.payload['parameters'] as Map)['image_format'],
      'webp',
    );
    expect(storage.requests.single.pngBytes, webp);
    expect(files.savedNames.single, endsWith('.webp'));
    expect(files.savedBytes.single, webp);
    final content = viewmodel.currentCommand!.value;
    expect(content.currentImageFile?.mediaType, 'image/webp');
    expect(content.imageBytes, webp);
    viewmodel.dispose();
  });

  testWidgets('one paid response publishes every ordered sample once',
      (tester) async {
    final images = List.generate(3, (index) {
      final image = img.Image(width: 32, height: 32, numChannels: 3);
      img.fill(image, color: img.ColorRgb8(index * 40, 20, 30));
      return Uint8List.fromList(img.encodePng(image));
    });
    final api = _SequenceApiService([
      ApiResponse(status: '200', data: directorResponseZip(images)),
    ]);
    final files = _RecordingFileService();
    final storage = _RecordingGeneratedImageStorage(
      PngGeneratedImageStorage(fileService: files),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
      generatedImageStorage: storage,
    );
    final payload = GetIt.I<PayloadConfig>();
    payload.paramConfig.nSamples = 1;
    payload
      ..generationCount = 1
      ..generationIntervalSec = 0
      ..settings.debugApiEnabled = true;

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 100 && viewmodel.commandList.length < 3;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    expect(api.requests, hasLength(1));
    expect(storage.requests, hasLength(3));
    expect(viewmodel.commandList, hasLength(3));
    expect(
      storage.requests.map((request) => request.logicalTaskId),
      containsAllInOrder([
        contains(':sample:0'),
        contains(':sample:1'),
        contains(':sample:2'),
      ]),
    );
    expect(
      viewmodel.commandList.reversed.map(
        (command) => command.value.additionalInfo['sample_index'],
      ),
      containsAllInOrder([0, 1, 2]),
    );
    expect(
      viewmodel.commandList.map((command) => command.value.imageBytes),
      hasLength(3),
    );
    expect(
      viewmodel.commandList.where((command) => command.value.anlasCost != null),
      hasLength(1),
    );
    viewmodel.dispose();
  });

  testWidgets(
      'a damaged multi-sample member keeps valid original sample identities',
      (tester) async {
    Uint8List sample(int red) {
      final image = img.Image(width: 32, height: 32, numChannels: 3);
      img.fill(image, color: img.ColorRgb8(red, 20, 30));
      return Uint8List.fromList(img.encodePng(image));
    }

    final api = _SequenceApiService([
      ApiResponse(
        status: '200',
        data: indexedResponseZip({
          0: sample(10),
          1: Uint8List.fromList(utf8.encode('damaged sample')),
          2: sample(30),
        }),
      ),
    ]);
    final files = _RecordingFileService();
    final storage = _RecordingGeneratedImageStorage(
      PngGeneratedImageStorage(fileService: files),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
      generatedImageStorage: storage,
    );
    final payload = GetIt.I<PayloadConfig>();
    payload.paramConfig.nSamples = 1;
    payload
      ..generationCount = 1
      ..generationIntervalSec = 0
      ..settings.debugApiEnabled = true;

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 100 && viewmodel.commandList.length < 2;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 1));
    }

    expect(api.requests, hasLength(1));
    expect(storage.requests, hasLength(2));
    expect(
      storage.requests.map((request) => request.logicalTaskId),
      containsAllInOrder([
        contains(':sample:0'),
        contains(':sample:2'),
      ]),
    );
    expect(
      viewmodel.commandList.reversed.map(
        (command) => command.value.additionalInfo['sample_index'],
      ),
      containsAllInOrder([0, 2]),
    );
    expect(
      viewmodel.commandList.last.value.additionalInfo['response_warning'],
      contains('sample 2'),
    );
    expect(
      viewmodel.commandList.where((command) => command.value.anlasCost != null),
      hasLength(1),
    );
    viewmodel.dispose();
  });

  testWidgets('pending Vibe encoding contributes two Anlas to next cost', (
    tester,
  ) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-4-5-full';
    config.settings
      ..subscriptionTier = 3
      ..subscriptionActive = true
      ..subscriptionStatusKnown = true;
    config.vibeConfigListV4.add(VibeConfigV4(
      fileName: 'pending.png',
      referenceStrength: 0.6,
      imageBytes: Uint8List.fromList([1, 2, 3]),
    ));
    config.setVibeEnabled(true);
    final viewmodel = _NoSubscriptionRefreshViewmodel();

    viewmodel.refreshCostEstimate();
    await tester.pump();

    expect(viewmodel.nextCostEstimate.value?.anlas, 2);
    expect(viewmodel.nextCostEstimate.value?.isFreeUnderOpus, isFalse);
    viewmodel.dispose();
  });

  testWidgets(
      'displayed reference cost matches payload capabilities for every model family',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..sizes = const [GenerationSize(width: 1024, height: 1024)]
      ..steps = 28
      ..nSamples = 1;
    config.settings
      ..subscriptionTier = 0
      ..subscriptionActive = false
      ..subscriptionStatusKnown = true;
    config.vibeConfigList.addAll(List.generate(
      6,
      (index) => VibeConfig(
        imageB64: 'legacy-$index',
        fileName: 'legacy-$index.png',
        infoExtracted: 1,
        referenceStrength: 0.3,
      ),
    ));
    config.vibeConfigListV4.addAll(List.generate(
      6,
      (index) => VibeConfigV4(
        fileName: 'modern-$index.naiv4vibe',
        vibeB64: 'modern-$index',
        referenceStrength: 0.3,
      ),
    ));
    config.preciseReferenceConfigList.addAll(List.generate(
      2,
      (index) => PreciseReferenceConfig(
        imageB64: 'precise-$index',
        fileName: 'precise-$index.png',
      ),
    ));
    // Exercise imported residual state too: capability resolution, not these
    // booleans alone, decides which resources enter the request and estimate.
    config
      ..vibeEnabled = true
      ..preciseReferenceEnabled = true;
    final viewmodel = _NoSubscriptionRefreshViewmodel();

    for (final model in [
      'nai-diffusion-3',
      'nai-diffusion-4-full',
      'nai-diffusion-4-5-full',
      'nai-diffusion-5-full',
    ]) {
      config.paramConfig.model = model;
      final payload = GeneratePayloadUseCase(payloadConfig: config)().payload;
      final parameters = payload['parameters'] as Map<String, dynamic>;
      final actualVibes =
          (parameters['reference_image_multiple'] as List?)?.length ?? 0;
      final actualPrecise =
          (parameters['director_reference_images'] as List?)?.length ?? 0;
      final base = estimateAnlasCost(
        width: 1024,
        height: 1024,
        steps: 28,
        model: model,
        sm: parameters['sm'] == true,
        smDyn: parameters['sm_dyn'] == true,
      );
      final expected = base.anlas +
          actualPrecise * preciseReferenceAnlas +
          max(0, actualVibes - freeVibeCount) * extraVibeAnlas;

      viewmodel.refreshCostEstimate();
      await tester.pump();

      expect(
        viewmodel.nextCostEstimate.value?.anlas,
        expected,
        reason: '$model estimate must represent only payload resources',
      );
    }
    viewmodel.dispose();
  });

  testWidgets('single-image batch reconciles exact cost in the background', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final accounts = _FakeAccountService(responses: const [
      SubscriptionInfo(anlas: 100, tier: 1, active: true),
      SubscriptionInfo(anlas: 100, tier: 1, active: true),
      SubscriptionInfo(anlas: 80, tier: 1, active: true),
    ]);
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: _RecordingFileService(),
    );
    GetIt.I<PayloadConfig>()
      ..paramConfig.model = 'nai-diffusion-4-5-full'
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings
      ..apiKey = 'pst-test'
      ..debugApiEnabled = false;
    await viewmodel.refreshSubscriptionSnapshot();

    viewmodel.startGeneration();
    await waitForCurrentCommand(tester, viewmodel);
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (viewmodel.currentCommand!.value.anlasRemaining == null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();

    final content = viewmodel.currentCommand!.value;
    expect(content.anlasCost, 20);
    expect(content.anlasCostIsEstimated, isFalse);
    expect(content.anlasRemaining, 80);
    expect(content.batchAnlasCost, isNull);
    expect(accounts.calls, 3);
    viewmodel.dispose();
  });

  testWidgets('batch retries a temporarily unavailable final balance', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final accounts = _FakeAccountService(responses: const [
      SubscriptionInfo(anlas: 100, tier: 1, active: true),
      SubscriptionInfo(anlas: 100, tier: 1, active: true),
      null,
      SubscriptionInfo(anlas: 80, tier: 1, active: true),
    ]);
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: _RecordingFileService(),
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings
      ..apiKey = 'pst-test'
      ..debugApiEnabled = false;
    await viewmodel.refreshSubscriptionSnapshot();

    viewmodel.startGeneration();
    await waitForCurrentCommand(tester, viewmodel);
    await tester.pump(const Duration(seconds: 5));

    final content = viewmodel.currentCommand!.value;
    expect(accounts.calls, 4);
    expect(content.anlasCost, 20);
    expect(content.anlasCostIsEstimated, isFalse);
    expect(content.anlasRemaining, 80);
    viewmodel.dispose();
  });

  testWidgets(
      'multi-image batch keeps per-image estimates and reports one exact total',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final accounts = _FakeAccountService(responses: const [
      SubscriptionInfo(anlas: 100, tier: 1, active: true),
      SubscriptionInfo(anlas: 100, tier: 1, active: true),
      SubscriptionInfo(anlas: 60, tier: 1, active: true),
    ]);
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: _RecordingFileService(),
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 2
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings
      ..apiKey = 'pst-test'
      ..debugApiEnabled = false;
    await viewmodel.refreshSubscriptionSnapshot();

    viewmodel.startGeneration();
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while ((viewmodel.commandList.length < 2 ||
              viewmodel.commandList.last.value.batchAnlasCost == null) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();

    expect(viewmodel.commandList, hasLength(2));
    final first = viewmodel.commandList.first.value;
    final last = viewmodel.commandList.last.value;
    expect(first.anlasCost, isNotNull);
    expect(first.anlasCostIsEstimated, isTrue);
    expect(first.batchAnlasCost, isNull);
    expect(last.anlasCost, isNotNull);
    expect(last.anlasCostIsEstimated, isTrue);
    expect(last.batchAnlasCost, 40);
    expect(last.anlasRemaining, 60);
    expect(accounts.calls, 3);
    viewmodel.dispose();
  });

  testWidgets(
      'retryable service errors back off and pause an account after five', (
    tester,
  ) async {
    final api = _FakeApiService(ApiResponse(
      status: '503',
      data: Uint8List.fromList(utf8.encode(
        '{"statusCode":503,"message":"service unavailable"}',
      )),
    ));
    final viewmodel = GenerationPageViewmodel(apiService: api);
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.debugApiEnabled = true;

    viewmodel.startGeneration();
    await tester.pump();
    await waitForCurrentCommand(tester, viewmodel);

    expect(api.calls, 1);
    expect(viewmodel.commandStatus.isWaitingForNextGeneration.value, isTrue);
    await tester.pump(const Duration(seconds: 4));
    expect(api.calls, 1);
    await tester.pump(const Duration(seconds: 1));
    await waitForCurrentCommand(tester, viewmodel);
    expect(api.calls, 2);

    for (var attempt = 3; attempt <= 5; attempt++) {
      await tester.pump(const Duration(seconds: 14));
      expect(api.calls, attempt - 1);
      await tester.pump(const Duration(seconds: 1));
      await waitForCurrentCommand(tester, viewmodel);
      expect(api.calls, attempt);
    }
    expect(viewmodel.commandStatus.isGenerationActive.value, isFalse);
    expect(
      viewmodel.commandList.last.value.info,
      contains('pause after five consecutive failures'),
    );
    viewmodel.dispose();
  });

  testWidgets('a retry reuses its task card and stable task file number', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _SequenceApiService([
      ApiResponse(
        status: '500',
        data: Uint8List.fromList(utf8.encode('{"message":"retry"}')),
      ),
      ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(outputImage)),
        ]),
      ),
    ]);
    final files = _RecordingFileService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: files,
    );
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig =
        PromptConfig(strs: ['__A__ + __A__'], prompts: [], shuffled: false);
    config.savedPromptConfigList = [
      PromptConfig(
          comment: 'A',
          selectionMethod: 'single_sequential',
          strs: ['A1', 'A2', 'A3'],
          prompts: [])
    ];
    final settings = config.settings;
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    settings.debugApiEnabled = true;

    viewmodel.startGeneration();
    await waitForCurrentCommand(tester, viewmodel);

    expect(viewmodel.commandList, hasLength(1));
    expect(viewmodel.commandList.single.value.imageBytes, isNull);

    await tester.pump(const Duration(seconds: 5));
    await waitForCurrentCommand(tester, viewmodel);

    expect(api.requests, hasLength(2));
    expect(viewmodel.commandList, hasLength(1));
    expect(viewmodel.commandList.single.value.imageBytes, isNotNull);
    expect(files.savedNames.single, contains('-000001-'));
    expect(
      api.requests[1].payload['parameters']['seed'],
      api.requests[0].payload['parameters']['seed'],
    );
    expect(api.requests.map((request) => request.payload['input']),
        ['A1 + A1', 'A1 + A1']);
    expect(GeneratePayloadUseCase(payloadConfig: config)().payload['input'],
        'A2 + A2');
    viewmodel.dispose();
  });

  testWidgets('parallel accounts use their own subscription cost snapshots', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final accounts = _PerTokenAccountService(const {
      'pst-opus': SubscriptionInfo(anlas: 100, tier: 3, active: true),
      'pst-standard': SubscriptionInfo(anlas: 100, tier: 1, active: true),
    });
    final settings = GetIt.I<PayloadConfig>().settings;
    GetIt.I<PayloadConfig>().paramConfig.model = 'nai-diffusion-4-5-full';
    settings.updatePrimaryApiKey('pst-opus');
    settings.apiTokens.first.label = 'Opus';
    settings.apiTokens.add(
      ApiTokenConfig(label: 'Standard', token: 'pst-standard'),
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 2
      ..generationIntervalSec = 0;
    settings
      ..parallelApiEnabled = true
      ..debugApiEnabled = false;
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: _RecordingFileService(),
    );

    viewmodel.startGeneration();
    await tester.pumpAndSettle();

    final byLabel = {
      for (final command in viewmodel.commandList)
        command.value.tokenLabel: command.value,
    };
    expect(byLabel['Opus']?.anlasCost, 0);
    expect(byLabel['Standard']?.anlasCost, greaterThan(0));
    accounts.laterCalls.complete(null);
    await tester.pump(const Duration(seconds: 4));
    viewmodel.dispose();
  });

  testWidgets('fresh insufficient balance skips the image request', (
    tester,
  ) async {
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: Uint8List(0),
    ));
    final accounts = _FakeAccountService(responses: const [
      SubscriptionInfo(anlas: 0, tier: 1, active: true),
    ]);
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 1
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings
      ..updatePrimaryApiKey('pst-empty')
      ..debugApiEnabled = false;
    await viewmodel.refreshSubscriptionSnapshot();

    viewmodel.startGeneration();
    await waitForCurrentCommand(tester, viewmodel);

    expect(api.calls, 0);
    expect(viewmodel.commandList.single.value.info, contains('insufficient'));
    viewmodel.stopGeneration();
    await tester.pump();
    viewmodel.dispose();
  });

  testWidgets('parallel batch keeps estimated and actual cost per account', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final accounts = _TokenSequenceAccountService(const {
      'pst-a': [
        SubscriptionInfo(anlas: 100, tier: 1, active: true),
        SubscriptionInfo(anlas: 90, tier: 1, active: true),
      ],
      'pst-b': [
        SubscriptionInfo(anlas: 100, tier: 1, active: true),
        SubscriptionInfo(anlas: 80, tier: 1, active: true),
      ],
    });
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.updatePrimaryApiKey('pst-a');
    settings.apiTokens.first.label = 'A';
    settings.apiTokens.add(ApiTokenConfig(label: 'B', token: 'pst-b'));
    GetIt.I<PayloadConfig>()
      ..generationCount = 2
      ..generationIntervalSec = 0;
    settings
      ..parallelApiEnabled = true
      ..debugApiEnabled = false;
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: _RecordingFileService(),
    );

    viewmodel.startGeneration();
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (viewmodel.commandList.any(
            (command) => command.value.batchAnlasCost == null,
          ) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();

    final byLabel = {
      for (final command in viewmodel.commandList)
        command.value.tokenLabel: command.value,
    };
    expect(byLabel['A']?.anlasCostIsEstimated, isTrue);
    expect(byLabel['A']?.batchAnlasCost, 10);
    expect(byLabel['B']?.anlasCostIsEstimated, isTrue);
    expect(byLabel['B']?.batchAnlasCost, 20);
    viewmodel.dispose();
  });

  for (final model in [
    'nai-diffusion-5-full',
    'nai-diffusion-5-curated',
    'nai-diffusion-4-5-full'
  ]) {
    for (final transparent in [false, true]) {
      for (final inpaint in [false, true]) {
        testWidgets(
            '$model I2I input alpha is independent of output transparent $transparent, inpaint $inpaint',
            (tester) async {
          final source = img.Image(width: 64, height: 64, numChannels: 4);
          img.fill(source, color: img.ColorRgba8(80, 120, 160, 128));
          final bytes = Uint8List.fromList(img.encodePng(source));
          final api = _FakeApiService(
              ApiResponse(status: '200', data: directorResponseZip([bytes])));
          final vm = GenerationPageViewmodel(
              apiService: api,
              fileService: _RecordingFileService(),
              preparationFeedbackBarrier: () async {});
          final config = GetIt.I<PayloadConfig>();
          config.settings.debugApiEnabled = true;
          config.paramConfig
            ..model = model
            ..transparentBackground = transparent;
          config.i2iConfig
            ..setImage(bytes)
            ..setRequestSize(const GenerationSize(width: 64, height: 64),
                mode: I2iSizeMode.manual);
          if (inpaint) {
            final mask = img.Image(width: 64, height: 64, numChannels: 4);
            img.fill(mask, color: img.ColorRgba8(255, 255, 255, 255));
            config.i2iConfig
                .setMask(Uint8List.fromList(img.encodePng(mask)), []);
          }
          config.noteI2iImported(replacing: false);
          vm.runSingleGeneration();
          for (var i = 0;
              i < 1000 && (vm.currentCommand?.isExecuting.value ?? true);
              i++) {
            await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 2)));
            await tester.pump(const Duration(milliseconds: 10));
          }
          expect(api.requests, hasLength(1),
              reason: vm.currentCommand?.value.info);
          final image = img.decodePng(base64Decode(
              api.requests.single.payload['parameters']['image']))!;
          expect(
              image.getPixel(32, 32).a,
              model.contains('diffusion-5') &&
                      !(inpaint && model.endsWith('curated'))
                  ? 128
                  : 255);
          expect(config.i2iConfig.imageBytes, bytes);
          vm.dispose();
        });
      }
    }
  }

  testWidgets(
      'Curated Inpaint excludes PR fees while plain Img2Img includes them',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5-curated'
      ..steps = 28;
    config.settings
      ..subscriptionStatusKnown = true
      ..subscriptionActive = false
      ..subscriptionTier = 0;
    final source = img.Image(width: 512, height: 512, numChannels: 4);
    img.fill(source, color: img.ColorRgba8(10, 20, 30, 128));
    config.i2iConfig
      ..setImage(Uint8List.fromList(img.encodePng(source)))
      ..setStrength(.6)
      ..setRequestSize(const GenerationSize(width: 512, height: 512),
          mode: I2iSizeMode.manual);
    final mask = img.Image(width: 512, height: 512, numChannels: 4);
    img.fill(mask, color: img.ColorRgba8(255, 255, 255, 255));
    config.i2iConfig.setMask(Uint8List.fromList(img.encodePng(mask)), []);
    config.noteI2iImported(replacing: false);
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'synthetic', fileName: 'reference.png'),
    );
    config.setPreciseReferenceEnabled(true);
    final vm = _NoSubscriptionRefreshViewmodel();
    vm.refreshCostEstimate();
    for (var i = 0; i < 1000 && vm.nextCostEstimate.value == null; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    final expected = estimateAnlasCost(
        width: 512,
        height: 512,
        steps: 28,
        action: 'infill',
        strength: .6,
        tier: 0,
        subscriptionActive: false,
        model: 'nai-diffusion-4-5-curated-inpainting');
    expect(vm.nextCostEstimate.value?.anlas, expected.anlas);
    expect(config.paramConfig.model, 'nai-diffusion-5-curated');
    config.i2iConfig.removeMask();
    vm.refreshCostEstimate();
    final plainExpected = estimateAnlasCost(
        width: 512,
        height: 512,
        steps: 28,
        action: 'img2img',
        strength: .6,
        tier: 0,
        subscriptionActive: false,
        model: 'nai-diffusion-5-curated',
        preciseReferenceCount: 1);
    expect(plainExpected.anlas, isNot(expected.anlas));
    for (var i = 0;
        i < 1000 && vm.nextCostEstimate.value?.anlas != plainExpected.anlas;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(vm.nextCostEstimate.value?.anlas, plainExpected.anlas);
    vm.dispose();
  });

  testWidgets('homepage generation keeps fixed seed despite legacy I2I flag', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    img.fill(outputImage, color: img.ColorRgb8(20, 40, 60));
    final diagnosticEvents = <GenerationPerformanceEvent>[];
    final api = _FakeApiService(
        ApiResponse(
          status: '200',
          data: directorResponseZip([
            Uint8List.fromList(img.encodePng(outputImage)),
          ]),
        ),
        diagnosticObserver: diagnosticEvents.add);
    final files = _RecordingFileService();
    final accounts = _FakeAccountService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      accountService: accounts,
      fileService: files,
      preparationFeedbackBarrier: () async {},
    );
    final config = GetIt.I<PayloadConfig>();
    config.settings.debugApiEnabled = true;
    config.paramConfig
      ..model = 'nai-diffusion-4-5-full'
      ..randomSeed = false
      ..seed = 424242;
    final sourceBytes = stealthCarrierPng();
    config.i2iConfig
      ..setImage(sourceBytes)
      ..setRequestSize(
        const GenerationSize(width: 13, height: 7),
        mode: I2iSizeMode.manual,
      )
      ..setStrength(0.61)
      ..setNoise(0.17)
      ..setUseRandomSeed(true);
    config.noteI2iImported(replacing: false);

    Future<void> runOneGeneration() async {
      viewmodel.runSingleGeneration();
      for (var attempt = 0;
          attempt < 1000 &&
              (viewmodel.currentCommand?.isExecuting.value ?? true);
          attempt++) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(viewmodel.currentCommand?.isExecuting.value, isFalse);
    }

    await runOneGeneration();

    final request = api.requests.first.payload;
    final diagnostics = api.requests.first.diagnosticContext;
    final parameters = request['parameters'] as Map<String, dynamic>;
    final normalized = img.decodePng(base64Decode(parameters['image']))!;
    expect(request['action'], 'img2img');
    expect((normalized.width, normalized.height), (13, 7));
    expect(normalized.numChannels, 4);
    expect(
      rgbaSha256(normalized),
      resizedLandscapeOpaqueRgbaSha256,
    );
    expect(config.i2iConfig.imageBytes, sourceBytes);
    expect(
      (
        img.decodePng(config.i2iConfig.imageBytes!)!.width,
        img.decodePng(config.i2iConfig.imageBytes!)!.height
      ),
      (16, 8),
    );
    expect(parameters['strength'], 0.61);
    expect(parameters['noise'], 0.17);
    expect(parameters['seed'], 424242);
    expect(parameters['extra_noise_seed'], 424241);
    expect(parameters['color_correct'], isFalse);
    expect(parameters['sm'], isFalse);
    expect(parameters['sm_dyn'], isFalse);
    expect(diagnostics, isNotNull);
    expect(diagnostics!.normalizedImageBytes, greaterThan(0));
    expect(diagnostics.correlationId, isNotEmpty);
    expect(
      diagnosticEvents.map((event) => event.stage),
      containsAllInOrder([
        GenerationPerformanceStage.preparationStarted,
        GenerationPerformanceStage.preparationCompleted,
      ]),
    );
    expect(config.paramConfig.randomSeed, isFalse);
    expect(config.paramConfig.seed, 424242);
    expect(accounts.calls, 0);
    expect(
      files.savedNames,
      hasLength(1),
      reason: viewmodel.commandList.last.value.info,
    );
    viewmodel.stopGeneration();
    await tester.pumpAndSettle();
    viewmodel.dispose();
  });

  testWidgets('homepage uses stable fixed seeds and fresh random task seeds', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: () async {},
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async {
        final plan = I2iRequestPlan(
          imageB64: base64Encode(config.imageBytes!),
          maskB64: null,
          width: targetWidth,
          height: targetHeight,
          strength: config.strength,
          noise: config.noise,
          addOriginalImage: false,
          composite: null,
          summary: 'seed integration test',
        );
        return I2iRequestBatch(
          plans: [plan],
          serial: true,
          summary: plan.summary,
        );
      },
    );
    final config = GetIt.I<PayloadConfig>();
    config.settings.debugApiEnabled = true;
    config.paramConfig
      ..randomSeed = false
      ..seed = 424242;
    config.i2iConfig
      ..setImage(Uint8List.fromList(img.encodePng(outputImage)))
      ..setRequestSize(
        const GenerationSize(width: 64, height: 64),
        mode: I2iSizeMode.manual,
      );
    config.noteI2iImported(replacing: false);

    Future<void> runOneGeneration() async {
      viewmodel.runSingleGeneration();
      await waitForCurrentCommand(tester, viewmodel);
    }

    await runOneGeneration();
    await runOneGeneration();
    expect(
      api.requests.take(2).map((request) =>
          (request.payload['parameters'] as Map<String, dynamic>)['seed']),
      everyElement(424242),
    );

    config.paramConfig.randomSeed = true;
    await runOneGeneration();
    await runOneGeneration();
    final randomParameters = api.requests.skip(2).map(
          (request) => request.payload['parameters'] as Map<String, dynamic>,
        );
    final randomSeeds = randomParameters
        .map((parameters) => parameters['seed'] as int)
        .toList();
    expect(randomSeeds.toSet(), hasLength(2));
    expect(
      randomParameters.map((parameters) => parameters['extra_noise_seed']),
      [
        (randomSeeds[0] - 1) & 0xFFFFFFFF,
        (randomSeeds[1] - 1) & 0xFFFFFFFF,
      ],
    );
    viewmodel.stopGeneration();
    await tester.pumpAndSettle();
    viewmodel.dispose();
  });

  testWidgets('local I2I preparation failure emits a redacted diagnostic', (
    tester,
  ) async {
    final diagnosticEvents = <GenerationPerformanceEvent>[];
    final api = _FakeApiService(
      ApiResponse(status: '200', data: Uint8List(0)),
      diagnosticObserver: diagnosticEvents.add,
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      preparationFeedbackBarrier: () async {},
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async {
        throw const FormatException('PRIVATE_FILENAME');
      },
    );
    final config = GetIt.I<PayloadConfig>();
    config
      ..generationCount = 1
      ..generationIntervalSec = 0
      ..settings.debugApiEnabled = true;
    final source = img.Image(width: 8, height: 8, numChannels: 3);
    config.i2iConfig.setImage(Uint8List.fromList(img.encodePng(source)));
    config.noteI2iImported(replacing: false);

    viewmodel.runSingleGeneration();
    await waitForCurrentCommand(tester, viewmodel);

    expect(api.requests, isEmpty);
    final failed = diagnosticEvents.last;
    expect(failed.stage, GenerationPerformanceStage.failed);
    expect(failed.errorClass, 'local_preparation');
    expect(jsonEncode(failed.toJson()), isNot(contains('PRIVATE_FILENAME')));
    viewmodel.dispose();
  });

  testWidgets('ordinary I2I publishes busy state before heavy preparation', (
    tester,
  ) async {
    final barrierEntered = Completer<void>();
    final releaseBarrier = Completer<void>();
    var prepareCalls = 0;
    final outputImage = img.Image(width: 8, height: 8, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: () async {
        if (!barrierEntered.isCompleted) barrierEntered.complete();
        await releaseBarrier.future;
      },
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async {
        prepareCalls++;
        final plan = I2iRequestPlan(
          imageB64: base64Encode(config.imageBytes!),
          maskB64: null,
          width: targetWidth,
          height: targetHeight,
          strength: config.strength,
          noise: config.noise,
          addOriginalImage: false,
          composite: null,
          summary: 'test img2img',
        );
        return I2iRequestBatch(
          plans: [plan],
          serial: true,
          summary: plan.summary,
        );
      },
    );
    final config = GetIt.I<PayloadConfig>();
    config
      ..generationCount = 1
      ..generationIntervalSec = 0
      ..settings.debugApiEnabled = true;
    config.i2iConfig.setImage(Uint8List.fromList(img.encodePng(outputImage)));
    config.noteI2iImported(replacing: false);

    viewmodel.startGeneration();
    await tester.pump(const Duration(milliseconds: 1));
    await tester.runAsync(
      () => barrierEntered.future.timeout(const Duration(seconds: 5)),
    );

    expect(viewmodel.currentCommand?.isExecuting.value, isTrue);
    expect(prepareCalls, 0);

    releaseBarrier.complete();
    await waitForCurrentCommand(tester, viewmodel);
    expect(prepareCalls, 1);
    viewmodel.stopGeneration();
    await tester.pumpAndSettle();
    viewmodel.dispose();
  });

  test('Vibe encoding is cached by model and Information Extracted', () async {
    final fake = _FakeEncodeVibeUseCase();
    final viewmodel = GenerationPageViewmodel(encodeVibeUseCase: fake);
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-4-5-full';
    final vibe = VibeConfigV4(
      fileName: 'reference.png',
      imageBytes: Uint8List.fromList([1, 2, 3]),
      referenceStrength: 0.6,
      informationExtracted: 0.7,
    );
    config.vibeConfigListV4.add(vibe);
    config.setVibeEnabled(true);

    await viewmodel.ensureVibeEncodings(token: 'test-token');
    await viewmodel.ensureVibeEncodings(token: 'test-token');
    expect(fake.calls, 1);
    expect(vibe.encodingFor(config.paramConfig.model), 'encoding-1');

    vibe.informationExtracted = 0.8;
    await viewmodel.ensureVibeEncodings(token: 'test-token');
    expect(fake.calls, 2);
    expect(fake.informationValues, [0.7, 0.8]);

    config.paramConfig.model = 'nai-diffusion-4-full';
    await viewmodel.ensureVibeEncodings(token: 'test-token');
    expect(fake.calls, 3);
    expect(fake.models.last, 'nai-diffusion-4-full');

    config.paramConfig.model = 'nai-diffusion-4-5-full';
    vibe.informationExtracted = 0.7;
    await viewmodel.ensureVibeEncodings(token: 'test-token');
    expect(fake.calls, 3);
    expect(vibe.encodingFor(config.paramConfig.model), 'encoding-1');
  });

  test('Precise Reference state prevents unused Vibe extraction on V4.5',
      () async {
    final fake = _FakeEncodeVibeUseCase();
    final viewmodel = GenerationPageViewmodel(encodeVibeUseCase: fake);
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-4-5-full';
    config.vibeConfigListV4.add(
      VibeConfigV4(
        fileName: 'reference.png',
        imageBytes: Uint8List.fromList([1]),
        referenceStrength: 0.6,
      ),
    );
    config.setVibeEnabled(true);
    // Simulate stale/migrated state that bypassed the mutually exclusive
    // setters. Precise Reference wins in the V4.5 payload.
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'synthetic', fileName: 'precise.png'),
    );
    config.preciseReferenceEnabled = true;

    await viewmodel.ensureVibeEncodings(token: 'test-token');

    expect(fake.calls, 0);
  });

  test('concurrent workers share one in-flight Vibe extraction', () async {
    final fake = _FakeEncodeVibeUseCase()..blocker = Completer<String>();
    final viewmodel = GenerationPageViewmodel(encodeVibeUseCase: fake);
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-4-5-full';
    final vibe = VibeConfigV4(
      fileName: 'reference.png',
      imageBytes: Uint8List.fromList([1]),
      referenceStrength: 0.6,
    );
    config.vibeConfigListV4.add(vibe);
    config.setVibeEnabled(true);

    final first = viewmodel.ensureVibeEncodings(token: 'test-token');
    await Future<void>.delayed(Duration.zero);
    final second = viewmodel.ensureVibeEncodings(token: 'test-token');
    await Future<void>.delayed(Duration.zero);

    expect(fake.calls, 1);
    fake.blocker!.complete('shared-encoding');
    await Future.wait([first, second]);
    expect(vibe.encodingFor(config.paramConfig.model), 'shared-encoding');
  });

  test('failed Vibe extraction is cleared so a later attempt can retry',
      () async {
    final fake = _FakeEncodeVibeUseCase()..failuresRemaining = 1;
    final viewmodel = GenerationPageViewmodel(encodeVibeUseCase: fake);
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-4-5-full';
    final vibe = VibeConfigV4(
      fileName: 'reference.png',
      imageBytes: Uint8List.fromList([1]),
      referenceStrength: 0.6,
    );
    config.vibeConfigListV4.add(vibe);
    config.setVibeEnabled(true);

    await expectLater(
      viewmodel.ensureVibeEncodings(token: 'test-token'),
      throwsA(isA<VibeEncodingException>()),
    );
    expect(vibe.encodingFor(config.paramConfig.model), isNull);

    await viewmodel.ensureVibeEncodings(token: 'test-token');
    expect(fake.calls, 2);
    expect(vibe.encodingFor(config.paramConfig.model), 'encoding-2');
  });

  test('encoded-only Vibe explains when the current model is unsupported',
      () async {
    final fake = _FakeEncodeVibeUseCase();
    final viewmodel = GenerationPageViewmodel(encodeVibeUseCase: fake);
    final config = GetIt.I<PayloadConfig>();
    final vibe = VibeConfigV4(
      fileName: 'encoded-only.naiv4vibe',
      referenceStrength: 0.6,
    );
    vibe.cacheEncoding(
      model: 'nai-diffusion-4-5-full',
      informationExtracted: 0.7,
      encoding: 'v45-only',
    );
    config.vibeConfigListV4.add(vibe);
    config.paramConfig.model = 'nai-diffusion-4-full';
    config.setVibeEnabled(true);

    await expectLater(
      viewmodel.ensureVibeEncodings(token: 'test-token'),
      throwsA(
        isA<VibeEncodingException>().having(
          (error) => error.message,
          'message',
          allOf(contains('encoded-only.naiv4vibe'),
              contains('no original image')),
        ),
      ),
    );
    expect(fake.calls, 0);
  });

  test('adding a prompt command refreshes the generation page immediately', () {
    final viewmodel = GenerationPageViewmodel();
    var notificationCount = 0;
    viewmodel.addListener(() => notificationCount++);

    final command = Command.createSyncNoParam(
      () => const InfoCardContent(
        title: 'prompt',
        info: 'generated prompt',
        additionalInfo: {},
      ),
      initialValue: InfoCardContent.fromEmpty(),
    );

    viewmodel.addAndRunCommand(command);

    expect(viewmodel.commandList, contains(command));
    expect(notificationCount, 1);
    expect(command.value.title, 'prompt');
  });

  test('generation settings update the existing config fields', () {
    final viewmodel = GenerationPageViewmodel();
    final payloadConfig = GetIt.I<PayloadConfig>();

    viewmodel.setRandomSeedEnabled(false);
    viewmodel.setSeed('123456');
    viewmodel.setGenerationInterval('12');
    viewmodel.setGenerationCount('20');

    expect(payloadConfig.paramConfig.randomSeed, isFalse);
    expect(payloadConfig.paramConfig.seed, 123456);
    expect(payloadConfig.settings.generationIntervalSec, 12);
    expect(payloadConfig.settings.generationCount, 20);
  });

  test('invalid numeric settings leave the previous values unchanged', () {
    final viewmodel = GenerationPageViewmodel();
    final payloadConfig = GetIt.I<PayloadConfig>();

    viewmodel.setSeed('not-a-number');
    viewmodel.setGenerationInterval('invalid');
    viewmodel.setGenerationCount('invalid');
    viewmodel.setGenerationInterval('-1');
    viewmodel.setGenerationCount('-1');

    expect(payloadConfig.paramConfig.seed, 42);
    expect(payloadConfig.settings.generationIntervalSec, 10);
    expect(payloadConfig.settings.generationCount, 0);
  });

  test('empty fixed seed becomes zero when generation starts', () {
    final viewmodel = _SchedulingViewmodel();
    final payloadConfig = GetIt.I<PayloadConfig>();

    viewmodel.setRandomSeedEnabled(false);
    viewmodel.setSeed('');

    expect(payloadConfig.paramConfig.seed, isNull);

    viewmodel.startGeneration();

    expect(payloadConfig.paramConfig.seed, 0);
    expect(viewmodel.nextCommandCalls, 1);
    viewmodel.stopGeneration();
  });

  test('digest hides reference image payload fields', () {
    final viewmodel = GenerationPageViewmodel();

    final digest = viewmodel.digestPayloadResult(PayloadGenerationResult(
      comment: '',
      suggestedFileName: '',
      payload: {
        'input': 'prompt',
        'model': 'nai-diffusion-4-5-full',
        'action': 'generate',
        'parameters': {
          'width': 832,
          'reference_image_multiple': ['vibe-image'],
          'director_reference_images': ['precise-image'],
          'director_reference_descriptions': ['precise-description'],
          'director_reference_information_extracted': [1.0],
          'director_reference_strength_values': [1.0],
          'director_reference_secondary_strength_values': [0.0],
        },
      },
    ));

    expect(digest['width'], 832);
    expect(digest.containsKey('reference_image_multiple'), isFalse);
    expect(digest.containsKey('director_reference_images'), isFalse);
    expect(digest.containsKey('director_reference_descriptions'), isFalse);
    expect(
      digest.containsKey('director_reference_information_extracted'),
      isFalse,
    );
    expect(digest.containsKey('director_reference_strength_values'), isFalse);
    expect(
      digest.containsKey('director_reference_secondary_strength_values'),
      isFalse,
    );
  });

  test('size selection stays non-empty and rounds manual sizes to 64', () {
    final viewmodel = GenerationPageViewmodel();
    final paramConfig = GetIt.I<PayloadConfig>().paramConfig;
    const initialSize = GenerationSize(width: 832, height: 1216);

    viewmodel.removeSize(initialSize);
    expect(paramConfig.sizes, [initialSize]);

    viewmodel.addManualSize('833', '1217');
    expect(
      paramConfig.sizes,
      contains(const GenerationSize(width: 896, height: 1280)),
    );

    viewmodel.addManualSize('invalid', '1024');
    expect(paramConfig.sizes, hasLength(2));

    viewmodel.addSize(initialSize);
    expect(paramConfig.sizes, hasLength(2));
  });

  test('manual size input rejects values outside the generation boundary', () {
    final viewmodel = GenerationPageViewmodel();
    final paramConfig = GetIt.I<PayloadConfig>().paramConfig;
    final initialSizes = List<GenerationSize>.of(paramConfig.sizes);

    expect(viewmodel.addManualSize('0', '1024').isValid, isFalse);
    expect(viewmodel.addManualSize('-64', '1024').isValid, isFalse);
    expect(viewmodel.addManualSize('2048', '2048').isValid, isFalse);
    expect(
      viewmodel.addManualSize('999999999999999999999999', '64').isValid,
      isFalse,
    );
    expect(paramConfig.sizes, initialSizes);
  });

  testWidgets('generation waits for the configured interval between images', (
    tester,
  ) async {
    final viewmodel = _SchedulingViewmodel();
    final commandStatus = GetIt.I<CommandStatus>();
    GetIt.I<PayloadConfig>().generationIntervalSec = 1;
    commandStatus.isGenerationActive.value = true;

    viewmodel.scheduleNextGeneration();

    expect(commandStatus.isWaitingForNextGeneration.value, isTrue);
    await tester.pump(const Duration(milliseconds: 999));
    expect(viewmodel.nextCommandCalls, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(viewmodel.nextCommandCalls, 1);
    expect(commandStatus.isWaitingForNextGeneration.value, isFalse);
    viewmodel.dispose();
  });

  test('zero interval starts the next image immediately', () {
    final viewmodel = _SchedulingViewmodel();
    final commandStatus = GetIt.I<CommandStatus>();
    GetIt.I<PayloadConfig>().generationIntervalSec = 0;
    commandStatus.isGenerationActive.value = true;

    viewmodel.scheduleNextGeneration();

    expect(viewmodel.nextCommandCalls, 1);
    expect(commandStatus.isWaitingForNextGeneration.value, isFalse);
    viewmodel.dispose();
  });

  testWidgets('stopping generation cancels the pending interval', (
    tester,
  ) async {
    final viewmodel = _SchedulingViewmodel();
    final commandStatus = GetIt.I<CommandStatus>();
    GetIt.I<PayloadConfig>().generationIntervalSec = 1;
    commandStatus.isGenerationActive.value = true;

    viewmodel.scheduleNextGeneration();
    viewmodel.stopGeneration();
    await tester.pump(const Duration(seconds: 1));

    expect(viewmodel.nextCommandCalls, 0);
    expect(commandStatus.isGenerationActive.value, isFalse);
    expect(commandStatus.isWaitingForNextGeneration.value, isFalse);
    viewmodel.dispose();
  });

  testWidgets('stopping waits for the in-flight request before finishing', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _BlockingApiService();
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
    );
    final commandStatus = GetIt.I<CommandStatus>();
    GetIt.I<PayloadConfig>()
      ..generationCount = 2
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.debugApiEnabled = true;

    viewmodel.startGeneration();
    await tester.pump(const Duration(milliseconds: 1));
    expect(api.calls, 1);

    viewmodel.stopGeneration();
    await tester.pump();

    expect(commandStatus.isGenerationActive.value, isTrue);
    expect(commandStatus.isStopping.value, isTrue);
    expect(commandStatus.isWaitingForNextGeneration.value, isFalse);
    expect(api.calls, 1);

    api.response.complete(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    ));
    await waitForCurrentCommand(tester, viewmodel);

    expect(commandStatus.isGenerationActive.value, isFalse);
    expect(commandStatus.isStopping.value, isFalse);
    expect(api.calls, 1);
    expect(viewmodel.commandList.single.value.imageBytes, isNotNull);
    viewmodel.dispose();
  });

  testWidgets('finite generation stops and unlimited generation continues', (
    tester,
  ) async {
    final viewmodel = _SchedulingViewmodel();
    final commandStatus = GetIt.I<CommandStatus>();
    GetIt.I<PayloadConfig>()
      ..generationIntervalSec = 1
      ..generationCount = 2;
    commandStatus.currentGenerationCount = 2;
    commandStatus.isGenerationActive.value = true;

    viewmodel.continueAfterGenerationAttempt();

    expect(commandStatus.isGenerationActive.value, isFalse);
    expect(commandStatus.isWaitingForNextGeneration.value, isFalse);

    GetIt.I<PayloadConfig>().generationCount = 0;
    commandStatus.currentGenerationCount = 0;
    commandStatus.isGenerationActive.value = true;
    viewmodel.continueAfterGenerationAttempt();

    expect(commandStatus.isWaitingForNextGeneration.value, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(viewmodel.nextCommandCalls, 1);
    viewmodel.dispose();
  });

  testWidgets('multiple enabled tokens start one parallel worker each', (
    tester,
  ) async {
    final viewmodel = _WorkerRecordingViewmodel();
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.parallelApiEnabled = true;
    settings.apiTokens.addAll([
      ApiTokenConfig(label: 'A', token: 'pst-a'),
      ApiTokenConfig(label: 'B', token: 'pst-b'),
      ApiTokenConfig(label: 'C', token: 'pst-c'),
    ]);

    viewmodel.startGeneration();

    expect(viewmodel.createdWorkers, [0, 1, 2, 3]);
    expect(viewmodel.commandList, hasLength(4));
    viewmodel.stopGeneration();
    await tester.pump();
    viewmodel.dispose();
  });

  testWidgets('one Takoma token fans out one prompt with consecutive seeds', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _WaitingFanoutApiService(
      4,
      ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(outputImage)),
        ]),
      ),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
    );
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..nSamples = 4;
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings
      ..updatePrimaryApiKey('takoma-fanout-token')
      ..parallelApiEnabled = true
      ..debugApiEnabled = false
      // Takoma forwards image_format and returns the official WebP.
      ..imageSaveFormat = GeneratedImageSaveFormat.webp;
    config.settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'Takoma',
        token: 'takoma-fanout-token',
        isPrimary: true,
        apiBaseUrl: 'https://api.takoma.app',
        concurrency: 4,
      ));

    final source = img.Image(width: 40, height: 40, numChannels: 4);
    source.setPixelRgba(12, 12, 150, 30, 60, 255);
    final reference =
        await tester.runAsync(() => PreciseReferenceConfig.fromBytes(
              Uint8List.fromList(img.encodePng(source)),
              'v5.png',
              type: PreciseReferenceType.outfit,
            ));
    config.preciseReferenceConfigList.add(reference!);
    config.setPreciseReferenceEnabled(true);
    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 1000 && viewmodel.commandStatus.isGenerationActive.value;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)));
      await tester.pump(const Duration(milliseconds: 4));
    }
    await tester.pump();

    expect(api.requests, hasLength(4));
    expect(
      api.requests.map((request) => request.endpoint),
      everyElement('https://api.takoma.app/ai/generate-image'),
    );
    expect(
      api.requests.map((request) => request.headers['authorization']),
      everyElement('Bearer takoma-fanout-token'),
    );
    for (final request in api.requests) {
      final parameters = request.payload['parameters'] as Map;
      expect(parameters['director_reference_images'], ['director_ref_0']);
      expect(parameters['director_reference_information_extracted'], [1]);
      final part = request.multipart!.parts.first;
      expect(part.field, 'director_ref_0');
      final pixels = img.decodePng(part.bytes)!;
      expect((pixels.width, pixels.height), (1024, 1024));
      expect(pixels.getPixel(0, 0).a, 0);
    }
    final seeds = api.requests
        .map((request) =>
            (request.payload['parameters'] as Map<String, dynamic>)['seed'])
        .cast<int>()
        .toList()
      ..sort();
    final prompts =
        api.requests.map((request) => request.payload['input']).toSet();
    expect(seeds, hasLength(4));
    expect(seeds[1] - seeds[0], 1);
    expect(seeds[2] - seeds[1], 1);
    expect(seeds[3] - seeds[2], 1);
    expect(prompts, hasLength(1));
    expect(
      api.requests.map(
          (request) => (request.payload['parameters'] as Map)['image_format']),
      everyElement('webp'),
    );
    expect(
      viewmodel.commandList
          .where((command) => command.value.imageBytes != null),
      hasLength(4),
    );
    viewmodel.dispose();
  });

  testWidgets('Takoma concurrency one keeps a single worker', (tester) async {
    final viewmodel = _WorkerRecordingViewmodel();
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config
      ..generationCount = 4
      ..generationIntervalSec = 0;
    config.settings
      ..parallelApiEnabled = true
      ..debugApiEnabled = false;
    config.settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'Takoma',
        token: 'takoma-single-token',
        isPrimary: true,
        apiBaseUrl: 'https://api.takoma.app',
        concurrency: 1,
      ));

    viewmodel.startGeneration();

    expect(viewmodel.createdWorkers, [0]);
    expect(viewmodel.createdTasks, [1]);
    viewmodel.stopGeneration();
    viewmodel.dispose();
  });

  testWidgets(
      'mixed official and Takoma accounts use one official plus four Takoma workers',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _WaitingFanoutApiService(
      5,
      ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(outputImage)),
        ]),
      ),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
    );
    final config = GetIt.I<PayloadConfig>()
      ..promptMode = PromptMode.random
      ..rootPromptConfig = PromptConfig(
        selectionMethod: 'single_sequential',
        strs: ['prompt-a', 'prompt-b', 'prompt-c', 'prompt-d', 'prompt-e'],
        prompts: [],
      );
    config.paramConfig.model = 'nai-diffusion-5-full';
    config
      ..generationCount = 5
      ..generationIntervalSec = 0;
    config.settings
      ..parallelApiEnabled = true
      ..debugApiEnabled = false;
    config.settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'Takoma',
        token: 'takoma-mixed-token',
        isPrimary: true,
        apiBaseUrl: 'https://api.takoma.app',
        concurrency: 4,
      ))
      ..add(ApiTokenConfig(
        label: 'NovelAI',
        token: 'official-mixed-token',
        apiBaseUrl: 'https://api.novelai.net',
        concurrency: 1,
      ));

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 500 && viewmodel.commandStatus.isGenerationActive.value;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();

    expect(api.requests, hasLength(5));
    final takomaRequests = api.requests
        .where((request) =>
            request.headers['authorization'] == 'Bearer takoma-mixed-token')
        .toList();
    final officialRequests = api.requests
        .where((request) =>
            request.headers['authorization'] == 'Bearer official-mixed-token')
        .toList();
    expect(takomaRequests, hasLength(4));
    expect(officialRequests, hasLength(1));
    expect(
      takomaRequests.map((request) => request.endpoint),
      everyElement('https://api.takoma.app/ai/generate-image'),
    );
    expect(
      officialRequests.single.endpoint,
      'https://api.novelai.net/ai/generate-image',
    );
    expect(
      api.requests.map((request) => request.payload['input']).toSet(),
      {'prompt-a', 'prompt-b', 'prompt-c', 'prompt-d', 'prompt-e'},
    );
    viewmodel.dispose();
  });

  testWidgets('per-account concurrency limits the shared worker pool',
      (tester) async {
    final viewmodel = _WorkerRecordingViewmodel();
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config
      ..generationCount = 5
      ..generationIntervalSec = 0;
    config.settings
      ..parallelApiEnabled = true
      ..debugApiEnabled = false;
    config.settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'Takoma',
        token: 'takoma-limited-token',
        isPrimary: true,
        apiBaseUrl: 'https://api.takoma.app',
        concurrency: 2,
      ))
      ..add(ApiTokenConfig(
        label: 'NovelAI',
        token: 'official-limited-token',
        apiBaseUrl: 'https://api.novelai.net',
        concurrency: 1,
      ));

    viewmodel.startGeneration();

    expect(viewmodel.createdWorkers, [0, 1, 2]);
    expect(viewmodel.createdTasks, [1, 2, 3]);
    expect(viewmodel.commandList, hasLength(3));
    viewmodel.stopGeneration();
    viewmodel.dispose();
  });

  testWidgets('parallel second-wave cards show logical task numbers 6 to 10', (
    tester,
  ) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FirstSuccessThenBlockingApiService(
      directorResponseZip([
        Uint8List.fromList(img.encodePng(outputImage)),
      ]),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
    );
    GetIt.I<PayloadConfig>()
      ..generationCount = 40
      ..generationIntervalSec = 0;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings
      ..debugApiEnabled = true
      ..generationPageColumnCount = 5
      ..resultDisplayMode = 'classic'
      ..parallelApiEnabled = true
      ..apiTokens.addAll([
        ApiTokenConfig(label: 'A', token: 'pst-a'),
        ApiTokenConfig(label: 'B', token: 'pst-b'),
        ApiTokenConfig(label: 'C', token: 'pst-c'),
        ApiTokenConfig(label: 'D', token: 'pst-d'),
      ]);

    viewmodel.startGeneration();
    for (var attempt = 0; attempt < 100 && api.calls < 10; attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(api.calls, 10);
    expect(viewmodel.commandStatus.currentGenerationCount, 5);

    await tester.binding.setSurfaceSize(const Size(2200, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final requestingCommands = viewmodel.commandList.reversed.take(5).toList();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GridView.count(
          crossAxisCount: 5,
          children: [
            for (final command in requestingCommands)
              ClassicInfoCard(command: command),
          ],
        ),
      ),
    ));
    await tester.pump();

    for (var taskNumber = 6; taskNumber <= 10; taskNumber++) {
      expect(
        find.text('Requesting $taskNumber/40 ...'),
        findsOneWidget,
      );
    }
    expect(find.text('Requesting 5/40 ...'), findsNothing);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GridView.count(
          crossAxisCount: 5,
          children: [
            for (final command in requestingCommands)
              InfoCard(command: command),
          ],
        ),
      ),
    ));
    await tester.pump();
    for (var taskNumber = 6; taskNumber <= 10; taskNumber++) {
      expect(
        find.text('Requesting $taskNumber/40 ...'),
        findsOneWidget,
      );
    }
    expect(find.text('Requesting 5/40 ...'), findsNothing);

    viewmodel.stopGeneration();
    api.blockedResponse.complete(ApiResponse(
      status: '500',
      data: Uint8List.fromList(utf8.encode('{"message":"stopped"}')),
    ));
    await tester.pumpAndSettle();
    viewmodel.dispose();
  });

  testWidgets('disabled tokens do not get workers', (tester) async {
    final viewmodel = _WorkerRecordingViewmodel();
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.parallelApiEnabled = true;
    settings.apiTokens.addAll([
      ApiTokenConfig(label: 'A', token: 'pst-a'),
      ApiTokenConfig(label: 'B', token: 'pst-b', enabled: false),
      ApiTokenConfig(label: 'C', token: 'pst-c'),
    ]);

    viewmodel.startGeneration();

    expect(viewmodel.createdWorkers, [0, 1, 2]);
    viewmodel.stopGeneration();
    await tester.pump();
    viewmodel.dispose();
  });

  testWidgets('worker count never exceeds the requested generation count', (
    tester,
  ) async {
    final viewmodel = _WorkerRecordingViewmodel();
    GetIt.I<PayloadConfig>().generationCount = 2;
    final settings = GetIt.I<PayloadConfig>().settings;
    settings.parallelApiEnabled = true;
    settings.apiTokens.addAll([
      ApiTokenConfig(label: 'A', token: 'pst-a'),
      ApiTokenConfig(label: 'B', token: 'pst-b'),
      ApiTokenConfig(label: 'C', token: 'pst-c'),
    ]);

    viewmodel.startGeneration();

    expect(viewmodel.createdWorkers, [0, 1]);
    expect(viewmodel.createdTasks, [1, 2]);
    viewmodel.stopGeneration();
    await tester.pump();
    viewmodel.dispose();
  });

  testWidgets('legacy single API key keeps the single-worker behaviour', (
    tester,
  ) async {
    final viewmodel = _WorkerRecordingViewmodel();

    viewmodel.startGeneration();

    expect(viewmodel.createdWorkers, [0]);
    viewmodel.stopGeneration();
    await tester.pump();
    viewmodel.dispose();
  });

  testWidgets(
      'runSingleGeneration issues one worker-0 command outside the loop',
      (tester) async {
    final viewmodel = _WorkerRecordingViewmodel();
    final commandStatus = GetIt.I<CommandStatus>();

    viewmodel.runSingleGeneration();

    expect(viewmodel.createdWorkers, [0]);
    expect(commandStatus.isGenerationActive.value, isFalse);
    await tester.pump();
    viewmodel.dispose();
  });

  testWidgets('runSingleGeneration ignores an active batch tool', (
    tester,
  ) async {
    final viewmodel = _WorkerRecordingViewmodel();
    final config = GetIt.I<PayloadConfig>();
    const plan = I2iRequestPlan(
      imageB64: 'aW1hZ2U=',
      maskB64: null,
      width: 1216,
      height: 832,
      strength: 0.5,
      noise: 0,
      addOriginalImage: false,
      composite: null,
      summary: 'Enhance batch tool',
    );
    config.activateBatchTool(BatchToolSnapshot.enhance(
      enhanceBatch: const I2iRequestBatch(
        plans: [plan],
        serial: true,
        summary: 'Enhance batch tool',
      ),
      parameters: ParamConfig(model: 'nai-diffusion-5-full'),
      upscale: false,
      outputWidth: 1216,
      outputHeight: 832,
    ));

    viewmodel.runSingleGeneration();

    expect(viewmodel.lastToolSnapshot, isNull);
    await tester.pump();
    viewmodel.dispose();
  });

  testWidgets('a failed attempt still waits before retrying', (tester) async {
    final viewmodel = _SchedulingViewmodel();
    final commandStatus = GetIt.I<CommandStatus>();
    GetIt.I<PayloadConfig>()
      ..generationIntervalSec = 1
      ..generationCount = 2;
    commandStatus.currentGenerationCount = 1;
    commandStatus.isGenerationActive.value = true;

    // Failed attempts do not increment currentGenerationCount, but they still
    // pass through the same post-attempt interval before a retry.
    viewmodel.continueAfterGenerationAttempt();

    expect(commandStatus.isWaitingForNextGeneration.value, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(viewmodel.nextCommandCalls, 1);
    viewmodel.dispose();
  });
  testWidgets('locked single candidate repeat batch dispatches five tasks',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig = PromptConfig(
        type: 'config',
        selectionMethod: 'all',
        shuffled: false,
        strs: [],
        prompts: [
          PromptConfig(selectionMethod: 'single', strs: ['R'], prompts: []),
          PromptConfig(
              selectionMethod: 'single_sequential',
              strs: ['C1', 'C2', 'C3', 'C4', 'C5'],
              prompts: []),
          PromptConfig(
              selectionMethod: 'single_sequential',
              num: 17,
              strs: ['A'],
              prompts: []),
        ]);
    final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(img.Image(width: 64, height: 64)))
        ])));
    final viewmodel = GenerationPageViewmodel(
        apiService: api,
        fileService: _RecordingFileService(),
        accountService: _FakeAccountService());
    addTearDown(viewmodel.dispose);
    config.settings.debugApiEnabled = true;
    config
      ..generationCount = 85
      ..generationIntervalSec = 0
      ..lockToAllCombinations = true;
    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 500 && viewmodel.commandStatus.isGenerationActive.value;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();
    expect(config.settings.generationCount, 5);
    expect(viewmodel.commandStatus.isGenerationActive.value, isFalse);
    expect(api.calls, 5);
    expect(api.requests.map((r) => r.payload['input']).toList(),
        List.generate(5, (i) => 'R, C${i + 1}, A'));
  });

  testWidgets(
      'one-off paid action skips a primary account that disallows points',
      (tester) async {
    final image = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(image)),
      ]),
    ));
    final config = GetIt.I<PayloadConfig>();
    config.settings
      ..updatePrimaryApiKey('pst-blocked')
      ..apiTokens.first.allowPoints = false
      ..apiTokens.add(ApiTokenConfig(label: 'Ready', token: 'pst-ready'))
      ..parallelApiEnabled = true
      ..debugApiEnabled = false;
    final vm = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
    );
    addTearDown(vm.dispose);

    vm.runSingleGeneration();
    await waitForCurrentCommand(tester, vm);

    expect(api.calls, 1);
    expect(api.requests.single.headers['authorization'], 'Bearer pst-ready');
    expect(vm.currentCommand?.value.imageBytes, isNotNull);
  });

  testWidgets('parallel-off generation uses the only enabled listed account',
      (tester) async {
    final image = img.Image(width: 64, height: 64, numChannels: 3);
    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(image)),
      ]),
    ));
    final config = GetIt.I<PayloadConfig>();
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings
      ..updatePrimaryApiKey('pst-main')
      ..parallelApiEnabled = false
      ..debugApiEnabled = true;
    config.settings.apiTokens.first.enabled = false;
    config.settings.apiTokens.add(ApiTokenConfig(
      label: 'Selected',
      token: 'pst-selected',
      enabled: true,
    ));
    final vm = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
    );
    addTearDown(vm.dispose);

    vm.runSingleGeneration();
    await waitForCurrentCommand(tester, vm);

    expect(api.calls, 1);
    expect(api.requests.single.headers['authorization'], 'Bearer pst-selected');
  });

  for (final remember in [true, false]) {
    testWidgets(
        'locked full cycle with parallel APIs starts a fresh complete batch remember=$remember',
        (tester) async {
      final config = GetIt.I<PayloadConfig>();
      config.rootPromptConfig =
          PromptConfig(strs: ['__A__ + __A__'], prompts: [], shuffled: false);
      config.savedPromptConfigList = [
        PromptConfig(
            comment: 'A',
            selectionMethod: 'single_sequential',
            strs: ['A1', 'A2', 'A3', 'A4', 'A5', 'A6'],
            prompts: [])
      ];
      final generate = GeneratePayloadUseCase(payloadConfig: config);
      generate();
      generate();
      final api = _FakeApiService(ApiResponse(
          status: '200',
          data: directorResponseZip([
            Uint8List.fromList(img.encodePng(img.Image(width: 64, height: 64)))
          ])));
      final viewmodel = GenerationPageViewmodel(
          apiService: api,
          fileService: _RecordingFileService(),
          accountService: _FakeAccountService());
      addTearDown(viewmodel.dispose);
      config.settings
        ..debugApiEnabled = true
        ..rememberSequentialProgress = remember
        ..parallelApiEnabled = true
        ..apiTokens
            .add(ApiTokenConfig(label: 'Second', token: 'local-test-second'));
      config
        ..generationCount = 999
        ..generationIntervalSec = 0
        ..lockToAllCombinations = true;
      expect(viewmodel.totalCombinations, 6);
      viewmodel.startGeneration();
      for (var attempt = 0;
          attempt < 500 && viewmodel.commandStatus.isGenerationActive.value;
          attempt++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pump();
      expect(config.settings.generationCount, 6);
      expect(viewmodel.commandStatus.isGenerationActive.value, isFalse);
      expect(api.calls, 6);
      expect(
          api.requests.map((r) => r.payload['input']).toList(),
          remember
              ? [
                  'A3 + A3',
                  'A4 + A4',
                  'A5 + A5',
                  'A6 + A6',
                  'A1 + A1',
                  'A2 + A2'
                ]
              : [
                  'A1 + A1',
                  'A2 + A2',
                  'A3 + A3',
                  'A4 + A4',
                  'A5 + A5',
                  'A6 + A6'
                ]);
      expect(api.requests.map((r) => r.headers['authorization']).toSet(),
          hasLength(2));
      viewmodel.startGeneration();
      for (var attempt = 0;
          attempt < 500 && viewmodel.commandStatus.isGenerationActive.value;
          attempt++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pump();
      expect(api.calls, 12);
      expect(config.settings.generationCount, 6);
      expect(api.requests.skip(6).map((r) => r.payload['input']),
          api.requests.take(6).map((r) => r.payload['input']));
    });

    testWidgets('token with allowPoints=false blocks request when cost > 0',
        (tester) async {
      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([Uint8List(0)]),
      ));
      final vm = GenerationPageViewmodel(
        apiService: api,
        fileService: _RecordingFileService(),
        preparationFeedbackBarrier: () async {},
      );
      final config = GetIt.I<PayloadConfig>();
      config.settings.debugApiEnabled = false;
      config.settings.apiTokens.first.allowPoints = false;
      config.paramConfig
        ..model = 'nai-diffusion-4-5-curated'
        ..steps = 50;

      vm.runSingleGeneration();
      for (var i = 0;
          i < 100 && (vm.currentCommand?.isExecuting.value ?? true);
          i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)));
        await tester.pump(const Duration(milliseconds: 10));
      }

      expect(api.calls, 0);
      expect(
        vm.currentCommand?.value.info,
        anyOf(
          contains('This account is configured not to spend Anlas points'),
          contains('api_token_points_blocked_error'),
        ),
      );
      vm.dispose();
    });

    testWidgets(
        'insufficient points reassign a single task to another enabled account',
        (tester) async {
      final image = img.Image(width: 64, height: 64, numChannels: 3);
      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(image)),
        ]),
      ));
      final accounts = _FixedPerTokenAccountService(const {
        'pst-empty': SubscriptionInfo(anlas: 0, tier: 1, active: true),
        'pst-ready': SubscriptionInfo(anlas: 100, tier: 1, active: true),
      });
      final config = GetIt.I<PayloadConfig>();
      config
        ..generationCount = 1
        ..generationIntervalSec = 0;
      config.settings
        ..updatePrimaryApiKey('pst-empty')
        ..apiTokens.add(ApiTokenConfig(label: 'Ready', token: 'pst-ready'))
        ..parallelApiEnabled = true
        ..debugApiEnabled = false;
      final vm = GenerationPageViewmodel(
        apiService: api,
        accountService: accounts,
        fileService: _RecordingFileService(),
      );
      addTearDown(vm.dispose);

      vm.startGeneration();
      for (var i = 0;
          i < 500 && vm.commandStatus.isGenerationActive.value;
          i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pump(const Duration(seconds: 1));

      expect(api.calls, 1);
      expect(api.requests.single.headers['authorization'], 'Bearer pst-ready');
      expect(vm.commandList.single.value.imageBytes, isNotNull);
    });

    testWidgets(
        'startGeneration excludes allowPoints=false accounts from paid generation',
        (tester) async {
      final image = img.Image(width: 64, height: 64, numChannels: 3);
      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(image)),
        ]),
      ));
      final accounts = _FixedPerTokenAccountService(const {
        'pst-blocked': SubscriptionInfo(anlas: 100, tier: 1, active: true),
        'pst-allowed': SubscriptionInfo(anlas: 100, tier: 1, active: true),
      });
      final config = GetIt.I<PayloadConfig>();
      config.paramConfig
        ..model = 'nai-diffusion-4-5-curated'
        ..steps = 50;
      config.settings
        ..updatePrimaryApiKey('pst-blocked')
        ..apiTokens.first.allowPoints = false
        ..apiTokens.add(ApiTokenConfig(
            label: 'Allowed', token: 'pst-allowed', allowPoints: true))
        ..parallelApiEnabled = true
        ..debugApiEnabled = false;
      config
        ..generationCount = 1
        ..generationIntervalSec = 0;
      final vm = GenerationPageViewmodel(
        apiService: api,
        accountService: accounts,
        fileService: _RecordingFileService(),
      );
      addTearDown(vm.dispose);

      vm.startGeneration();
      for (var i = 0;
          i < 500 && vm.commandStatus.isGenerationActive.value;
          i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pump(const Duration(seconds: 1));

      expect(api.calls, 1);
      expect(
          api.requests.single.headers['authorization'], 'Bearer pst-allowed');
      expect(vm.commandList, hasLength(1));
      expect(vm.commandList.single.value.imageBytes, isNotNull);
    });

    testWidgets('Takoma accounts send mask inpainting as multipart', (
      tester,
    ) async {
      final api =
          _FakeApiService(ApiResponse(status: '200', data: Uint8List(0)));
      final config = GetIt.I<PayloadConfig>();
      final source = img.Image(width: 64, height: 64, numChannels: 4);
      img.fill(source, color: img.ColorRgba8(20, 100, 180, 255));
      final mask = img.Image(width: 64, height: 64, numChannels: 3);
      img.fill(mask, color: img.ColorRgb8(255, 255, 255));
      config.paramConfig.model = 'nai-diffusion-5-full';
      config.i2iConfig
        ..setImage(Uint8List.fromList(img.encodePng(source)))
        ..setMask(Uint8List.fromList(img.encodePng(mask)), []);
      config.i2iEnabled = true;
      config
        ..generationCount = 1
        ..generationIntervalSec = 0;
      config.settings
        ..debugApiEnabled = false
        ..updatePrimaryApiKey('takoma-inpaint-token');
      config.settings.apiTokens
        ..clear()
        ..add(ApiTokenConfig(
          label: 'Takoma',
          token: 'takoma-inpaint-token',
          isPrimary: true,
          apiBaseUrl: 'https://api.takoma.app',
        ));
      final prepared = await tester.runAsync(() =>
          PrepareI2iRequestUseCase(config: config.i2iConfig)
              .planBatch(targetWidth: 64, targetHeight: 64));
      final vm = GenerationPageViewmodel(
        apiService: api,
        fileService: _RecordingFileService(),
        preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
        prepareI2iBatch: (
                {required config,
                required targetWidth,
                required targetHeight,
                required transparentBackground}) async =>
            prepared!,
      );

      vm.startGeneration();
      await waitForCurrentCommand(tester, vm);

      // Verified against the live relay: infill with a mask part returns 200.
      expect(api.calls, 1);
      final request = api.requests.single;
      expect(request.endpoint, startsWith('https://api.takoma.app'));
      expect(request.payload['action'], 'infill');
      final parameters = request.payload['parameters'] as Map<String, dynamic>;
      expect(parameters['image'], 'image');
      expect(parameters['mask'], 'mask');
      expect(request.multipart!.parts.map((part) => part.field),
          containsAll(<String>['image', 'mask', 'request']));
      vm.dispose();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets(
        'startGeneration emits a single error card when all accounts disallow points for paid generation',
        (tester) async {
      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([Uint8List(0)]),
      ));
      final config = GetIt.I<PayloadConfig>();
      config.paramConfig
        ..model = 'nai-diffusion-4-5-curated'
        ..steps = 50;
      config.settings
        ..updatePrimaryApiKey('pst-blocked-1')
        ..apiTokens.first.allowPoints = false
        ..apiTokens.add(ApiTokenConfig(
            label: 'Blocked 2', token: 'pst-blocked-2', allowPoints: false))
        ..parallelApiEnabled = true
        ..debugApiEnabled = false;
      config
        ..generationCount = 1
        ..generationIntervalSec = 0;
      final vm = GenerationPageViewmodel(
        apiService: api,
        fileService: _RecordingFileService(),
      );
      addTearDown(vm.dispose);

      vm.startGeneration();
      await waitForCurrentCommand(tester, vm);

      expect(api.calls, 0);
      expect(vm.commandList, hasLength(1));
      expect(vm.commandList.single.value.imageBytes, isNull);
      expect(
        vm.commandList.single.value.info,
        anyOf(
          contains('This account is configured not to spend Anlas points'),
          contains('api_token_points_blocked_error'),
        ),
      );
    });

    testWidgets(
        'startGeneration excludes allowFree=false accounts from free generation',
        (tester) async {
      final image = img.Image(width: 64, height: 64, numChannels: 3);
      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([
          Uint8List.fromList(img.encodePng(image)),
        ]),
      ));
      final accounts = _FixedPerTokenAccountService(const {
        'pst-nofree': SubscriptionInfo(anlas: 100, tier: 3, active: true),
        'pst-free': SubscriptionInfo(anlas: 100, tier: 3, active: true),
      });
      final config = GetIt.I<PayloadConfig>();
      config.paramConfig
        ..model = 'nai-diffusion-4-5-curated'
        ..sizes = [const GenerationSize(width: 832, height: 1216)]
        ..steps = 28;
      config.settings
        ..updatePrimaryApiKey('pst-nofree')
        ..subscriptionTier = 3
        ..subscriptionActive = true
        ..apiTokens.first.allowFree = false
        ..apiTokens.add(ApiTokenConfig(
            label: 'FreeAllowed', token: 'pst-free', allowFree: true))
        ..parallelApiEnabled = true
        ..debugApiEnabled = false;
      config
        ..generationCount = 1
        ..generationIntervalSec = 0;
      final vm = GenerationPageViewmodel(
        apiService: api,
        accountService: accounts,
        fileService: _RecordingFileService(),
      );
      addTearDown(vm.dispose);

      vm.startGeneration();
      for (var i = 0;
          i < 500 && vm.commandStatus.isGenerationActive.value;
          i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pump(const Duration(seconds: 1));

      expect(api.calls, 1);
      expect(api.requests.single.headers['authorization'], 'Bearer pst-free');
      expect(vm.commandList, hasLength(1));
      expect(vm.commandList.single.value.imageBytes, isNotNull);
    });

    testWidgets(
        'startGeneration emits a single error card when all accounts disallow free quota for free generation',
        (tester) async {
      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([Uint8List(0)]),
      ));
      final accounts = _FixedPerTokenAccountService(const {
        'pst-nofree-1': SubscriptionInfo(anlas: 100, tier: 3, active: true),
        'pst-nofree-2': SubscriptionInfo(anlas: 100, tier: 3, active: true),
      });
      final config = GetIt.I<PayloadConfig>();
      config.paramConfig
        ..model = 'nai-diffusion-4-5-curated'
        ..sizes = [const GenerationSize(width: 832, height: 1216)]
        ..steps = 28;
      config.settings
        ..updatePrimaryApiKey('pst-nofree-1')
        ..subscriptionTier = 3
        ..subscriptionActive = true
        ..apiTokens.first.allowFree = false
        ..apiTokens.add(ApiTokenConfig(
            label: 'NoFree 2', token: 'pst-nofree-2', allowFree: false))
        ..parallelApiEnabled = true
        ..debugApiEnabled = false;
      config
        ..generationCount = 1
        ..generationIntervalSec = 0;
      final vm = GenerationPageViewmodel(
        apiService: api,
        accountService: accounts,
        fileService: _RecordingFileService(),
      )
        ..seedSubscriptionSnapshotForTesting(
          'pst-nofree-1',
          const SubscriptionInfo(anlas: 100, tier: 3, active: true),
        )
        ..seedSubscriptionSnapshotForTesting(
          'pst-nofree-2',
          const SubscriptionInfo(anlas: 100, tier: 3, active: true),
        );
      addTearDown(vm.dispose);

      vm.startGeneration();
      await waitForCurrentCommand(tester, vm);

      expect(api.calls, 0);
      expect(vm.commandList, hasLength(1));
      expect(vm.commandList.single.value.imageBytes, isNull);
      expect(
        vm.commandList.single.value.info,
        anyOf(
          contains('This account is configured not to use free Opus quota'),
          contains('api_token_free_blocked_error'),
        ),
      );
    });

    testWidgets(
        'inpaint with composite outputs finished image size in additionalInfo',
        (tester) async {
      final base = img.Image(width: 256, height: 256, numChannels: 4);
      img.fill(base, color: img.ColorRgba8(100, 100, 100, 255));
      final baseBytes = Uint8List.fromList(img.encodePng(base));

      final config = GetIt.I<PayloadConfig>();
      config.settings.debugApiEnabled = true;
      config.i2iEnabled = true;
      final mask = img.Image(width: 256, height: 256, numChannels: 4);
      img.fillRect(mask,
          x1: 96,
          y1: 96,
          x2: 160,
          y2: 160,
          color: img.ColorRgba8(255, 255, 255, 255));
      config.i2iConfig
        ..setImage(baseBytes)
        ..setMask(Uint8List.fromList(img.encodePng(mask)), [])
        ..setManualFocusFrame(const CropRect(x: 32, y: 32, w: 128, h: 128));
      config.noteI2iImported(replacing: false);

      final prepared = await tester.runAsync(() =>
          PrepareI2iRequestUseCase(config: config.i2iConfig)
              .planBatch(targetWidth: 256, targetHeight: 256));
      final plan = prepared!.plans.first;
      final infill =
          img.Image(width: plan.width, height: plan.height, numChannels: 4);
      img.fill(infill, color: img.ColorRgba8(200, 200, 200, 255));
      final infillBytes = Uint8List.fromList(img.encodePng(infill));

      final api = _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([infillBytes]),
      ));
      final vm = GenerationPageViewmodel(
        apiService: api,
        fileService: _RecordingFileService(),
        preparationFeedbackBarrier: () async {},
        prepareI2iBatch: (
                {required config,
                required targetWidth,
                required targetHeight,
                required transparentBackground}) async =>
            prepared,
      );

      vm.runSingleGeneration();
      for (var i = 0;
          i < 500 && (vm.currentCommand?.isExecuting.value ?? true);
          i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)));
        await tester.pump(const Duration(milliseconds: 10));
      }

      expect(api.calls, 1);
      final additional = vm.currentCommand?.value.additionalInfo;
      expect(additional, isNotNull);
      expect(additional!['width'], 256);
      expect(additional['height'], 256);
      expect(additional['inpaint_request_width'], isNotNull);
      expect(additional['inpaint_request_height'], isNotNull);
      vm.dispose();
    });
  }

  testWidgets(
      'M-08: scheduler and workers read activeProfile generationCount & generationIntervalSec even when settings are desynced',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig = PromptConfig(strs: ['m08'], prompts: []);
    config.activeProfile
      ..generationCount = 3
      ..generationIntervalSec = 0;
    // Deliberately desync settings to verify scheduler ignores stale settings.
    config.settings
      ..debugApiEnabled = true
      ..parallelApiEnabled = true
      ..apiTokens
          .add(ApiTokenConfig(label: 'Second', token: 'local-test-second'))
      ..generationCount = 99
      ..generationIntervalSec = 45;

    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(img.Image(width: 64, height: 64))),
      ]),
    ));
    final vm = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
      accountService: _FakeAccountService(),
    );
    addTearDown(vm.dispose);

    vm.startGeneration();
    for (var attempt = 0;
        attempt < 200 && vm.commandStatus.isGenerationActive.value;
        attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();

    expect(vm.commandStatus.isGenerationActive.value, isFalse);
    expect(api.calls, 3);
    expect(config.settings.generationCount, 99);
    expect(config.settings.generationIntervalSec, 45);
  });

  testWidgets(
      'T01/T05: startGeneration generates exact API payloads and honors per-target count and interval across all 5 targets',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    final tmpl = PromptConfig(
      comment: 'tmpl',
      selectionMethod: 'single_sequential',
      shuffled: false,
      strs: ['EXP1', 'EXP2'],
      prompts: [],
    );
    final aRandom = GenerationProfile(
      rootPromptConfig: PromptConfig(strs: ['A_R __tmpl__'], prompts: []),
      negativePromptConfig:
          PromptConfig(strs: ['A_R_NEG __tmpl__'], prompts: []),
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
      generationCount: 2,
      generationIntervalSec: 0,
    );
    final aFixed = GenerationProfile(
      rootPromptConfig: PayloadConfig.fixedPromptConfig('A_F __tmpl__'),
      negativePromptConfig:
          PayloadConfig.fixedPromptConfig('A_F_NEG __tmpl__', negative: true),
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
        negativePrompt: 'A_F_NEG __tmpl__',
      ),
      generationCount: 3,
      generationIntervalSec: 0,
    );
    final bRandom = GenerationProfile(
      rootPromptConfig: PromptConfig(strs: ['B_R'], prompts: []),
      negativePromptConfig: PromptConfig(strs: ['B_R_NEG'], prompts: []),
      characterConfigList: const [],
      savedPromptConfigList: [tmpl],
      paramConfig: ParamConfig(
        model: 'nai-diffusion-5-curated',
        steps: 21,
        randomSeed: false,
        seed: 201,
      ),
      generationCount: 1,
      generationIntervalSec: 0,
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
        negativePrompt: 'B_F_NEG',
      ),
      generationCount: 2,
      generationIntervalSec: 3,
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
        negativePrompt: 'IMP_NEG',
      ),
      generationCount: 2,
      generationIntervalSec: 0,
    );
    config.loadJson(
      PayloadConfig(
        rootPromptConfig: aRandom.rootPromptConfig,
        negativePromptConfig: aRandom.negativePromptConfig,
        characterConfigList: aRandom.characterConfigList,
        savedPromptConfigList: aRandom.savedPromptConfigList,
        paramConfig: aRandom.paramConfig,
        settings: Settings.fromJson({
          'debug_api_enabled': true,
          'generation_count': 99,
          'generation_interval': 0,
        }),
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
            mode: PromptMode.random,
            profile: bRandom,
            fixedProfile: bFixed,
          ),
        ],
        currentPromptSchemeIndex: 0,
        fixedProfile: imported,
        usingImportedFixedProfile: false,
      ).toJson(),
    );

    final api = _FakeApiService(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(img.Image(width: 64, height: 64))),
      ]),
    ));
    final vm = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
      accountService: _FakeAccountService(),
    );
    addTearDown(vm.dispose);

    Future<List<ApiRequest>> runTarget() async {
      final start = api.requests.length;
      vm.startGeneration();
      for (var attempt = 0;
          attempt < 200 && vm.commandStatus.isGenerationActive.value;
          attempt++) {
        await tester.pump(const Duration(milliseconds: 25));
      }
      await tester.pump();
      expect(vm.commandStatus.isGenerationActive.value, isFalse);
      return api.requests.sublist(start);
    }

    // 1. A_RANDOM: expands template, count 2
    final r1 = await runTarget();
    expect(r1, hasLength(2));
    expect(r1[0].payload['input'], contains('A_R EXP1'));
    expect(r1[1].payload['input'], contains('A_R EXP2'));
    expect(r1[0].payload['parameters']['negative_prompt'], 'A_R_NEG EXP1');
    expect(r1[0].payload['parameters']['steps'], 11);
    expect(r1[0].payload['model'], 'nai-diffusion-5-full');
    expect(
        r1[0].payload['parameters']['characterPrompts'][0]['prompt'], 'A_R_C');

    // 2. A_FIXED: never expands __tmpl__, count 3
    config.setPromptSchemeMode(0, PromptMode.fixed);
    final r2 = await runTarget();
    expect(r2, hasLength(3));
    expect(r2[0].payload['input'], contains('A_F __tmpl__'));
    expect(r2[0].payload['parameters']['negative_prompt'], 'A_F_NEG __tmpl__');
    expect(r2[0].payload['parameters']['steps'], 12);
    expect(r2[0].payload['model'], 'nai-diffusion-4-5-full');
    expect(
        r2[0].payload['parameters']['characterPrompts'][0]['prompt'], 'A_F_C');

    // 3. B_RANDOM: count 1
    config.selectPromptScheme(1);
    final r3 = await runTarget();
    expect(r3, hasLength(1));
    expect(r3[0].payload['input'], 'B_R');
    expect(r3[0].payload['parameters']['negative_prompt'], 'B_R_NEG');
    expect(r3[0].payload['parameters']['steps'], 21);
    expect(r3[0].payload['model'], 'nai-diffusion-5-curated');

    // 4. B_FIXED: count 2 AND non-zero interval (3s) even when compat settings
    // are explicitly desynced (count=99, interval=0), proving activeProfile authority.
    config.setPromptSchemeMode(1, PromptMode.fixed);
    config.settings
      ..generationIntervalSec = 0
      ..generationCount = 99;
    final startB = api.requests.length;
    vm.startGeneration();
    await tester.pump(const Duration(seconds: 1));
    expect(api.requests.sublist(startB), hasLength(1));
    expect(vm.commandStatus.isGenerationActive.value, isTrue);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(vm.commandStatus.isGenerationActive.value, isFalse);
    final r4 = api.requests.sublist(startB);
    expect(r4, hasLength(2));
    expect(r4[0].payload['input'], 'B_F __tmpl__');
    expect(r4[0].payload['parameters']['negative_prompt'], 'B_F_NEG');
    expect(r4[0].payload['parameters']['steps'], 22);
    expect(r4[0].payload['model'], 'nai-diffusion-3');

    // 5. IMPORTED: count 2, never expands __tmpl__ even with legacy saved list!
    config.activateImportedFixedProfile();
    final r5 = await runTarget();
    expect(r5, hasLength(2));
    expect(r5[0].payload['input'], 'IMP __tmpl__');
    expect(r5[0].payload['parameters']['negative_prompt'], 'IMP_NEG');
    expect(r5[0].payload['parameters']['steps'], 31);
    expect(r5[0].payload['model'], 'nai-diffusion-4-full');
  });

  testWidgets(
      'H-03: memory-only batch stops before evicting its own cards across nSamples=1, nSamples=3, and multi-worker runs',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 16, height: 16)),
    );
    final singleZip = directorResponseZip([png]);
    var activeZip = singleZip;

    final api = _DynamicZipApiService(() => activeZip);
    final files = _RecordingFileService();
    final storage = GeneratedImageStorageService(
      desktopJpegSupported: false,
      fileService: files,
    );
    final vm = GenerationPageViewmodel(
      apiService: api,
      accountService: _FakeAccountService(),
      fileService: files,
      generatedImageStorage: storage,
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm.dispose);

    config.generationIntervalSec = 0;
    config.settings.debugApiEnabled = true;

    Future<void> runUntilIdle() async {
      for (var i = 0;
          i < 600 && vm.commandStatus.isGenerationActive.value;
          i++) {
        await tester.pump(const Duration(milliseconds: 5));
      }
      await tester.pump();
      expect(vm.commandStatus.isGenerationActive.value, isFalse);
    }

    // 1. nSamples = 1, count = 205 -> stops at 200 cards, capacity reached = true
    activeZip = singleZip;
    config.paramConfig.nSamples = 1;
    config.generationCount = 205;
    vm.startGeneration(saveToLocalOutput: false);
    await runUntilIdle();
    expect(api.calls, 200);
    expect(vm.commandList, hasLength(200));
    expect(vm.lastRunMemoryCapacityReached, isTrue);
    expect(vm.lastRunProducedCardCount, 200);

    // 2. Exact cap: nSamples = 1, count = 200 -> finishes without tripping flag
    api.calls = 0;
    config.generationCount = 200;
    vm.startGeneration(saveToLocalOutput: false);
    await runUntilIdle();
    expect(api.calls, 200);
    expect(vm.lastRunMemoryCapacityReached, isFalse);
    expect(vm.lastRunProducedCardCount, 200);

    // 3. Multi-sample: nSamples = 3, count = 70 -> stops at 66*3 = 198 cards
    api.calls = 0;
    activeZip = singleZip;
    config.paramConfig.nSamples = 3;
    config.generationCount = 70;
    vm.startGeneration(saveToLocalOutput: false);
    await runUntilIdle();
    expect(api.calls, 198);
    expect(vm.commandList, hasLength(200));
    expect(vm.lastRunMemoryCapacityReached, isTrue);
    expect(vm.lastRunProducedCardCount, 198);

    // 4. Multi-worker concurrency: 2 tokens, nSamples = 1, count = 205 -> 200
    api.calls = 0;
    activeZip = singleZip;
    config.paramConfig.nSamples = 1;
    config.generationCount = 205;
    config.settings
      ..debugApiEnabled = false
      ..parallelApiEnabled = true
      ..apiTokens = [
        ApiTokenConfig(
            label: 'A', token: 'token-a', enabled: true, concurrency: 2),
        ApiTokenConfig(
            label: 'B', token: 'token-b', enabled: true, concurrency: 2),
      ];
    vm.startGeneration(saveToLocalOutput: false);
    await runUntilIdle();
    expect(api.calls, 200);
    expect(vm.lastRunMemoryCapacityReached, isTrue);
    expect(vm.lastRunProducedCardCount, 200);
  });

  testWidgets(
      'AC-09: split-mask Inpaint (serial & parallel) pins tile n_samples=1 and cost while non-split Inpaint delivers N composited results',
      (tester) async {
    Future<I2iRequestBatch> makeSplitBatch({required bool distantIslands}) {
      return tester.runAsync(() async {
        final cfg = I2IConfig();
        if (distantIslands) {
          final base = img.Image(width: 2560, height: 1600, numChannels: 3);
          final mask = img.Image(width: 2560, height: 1600, numChannels: 3);
          img.fillRect(mask,
              x1: 0,
              y1: 0,
              x2: 191,
              y2: 191,
              color: img.ColorRgb8(255, 255, 255));
          img.fillRect(mask,
              x1: 2368,
              y1: 1408,
              x2: 2559,
              y2: 1599,
              color: img.ColorRgb8(255, 255, 255));
          cfg.setImage(Uint8List.fromList(img.encodePng(base)));
          cfg.setMask(Uint8List.fromList(img.encodePng(mask)), []);
        } else {
          final base = img.Image(width: 2000, height: 3000, numChannels: 3);
          final mask = img.Image(width: 2000, height: 3000, numChannels: 3);
          img.fillRect(mask,
              x1: 50,
              y1: 50,
              x2: 1950,
              y2: 2950,
              color: img.ColorRgb8(255, 255, 255));
          cfg.setImage(Uint8List.fromList(img.encodePng(base)));
          cfg.setMask(Uint8List.fromList(img.encodePng(mask)), []);
        }
        return (await PrepareI2iRequestUseCase(config: cfg)
            .planBatch(targetWidth: 832, targetHeight: 1216))!;
      }).then((b) => b!);
    }

    // 1. Serial split inpaint with nSamples = 8 + Vibe surcharge
    final serialBatch = await makeSplitBatch(distantIslands: false);
    expect(serialBatch.isSplit, isTrue);
    expect(serialBatch.serial, isTrue);

    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-4-5-full'
      ..steps = 28
      ..nSamples = 8;
    config.generationCount = 1;
    config.generationIntervalSec = 0;
    config.settings
      ..debugApiEnabled = true
      ..subscriptionStatusKnown = true
      ..subscriptionActive = false
      ..subscriptionTier = 0;
    config.vibeConfigListV4.addAll(List.generate(
      5,
      (i) => VibeConfigV4(
        fileName: 'v-$i.naiv4vibe',
        vibeB64: 'vibe-$i',
        referenceStrength: 0.5,
      ),
    ));
    config.setVibeEnabled(true);

    final baseImg = img.Image(width: 128, height: 128, numChannels: 3);
    config.i2iConfig.setPreparedImage(
      Uint8List.fromList(img.encodePng(baseImg)),
      width: 2000,
      height: 3000,
    );
    final maskSmall = img.Image(width: 128, height: 128, numChannels: 3);
    img.fill(maskSmall, color: img.ColorRgb8(255, 255, 255));
    config.i2iConfig.setMask(Uint8List.fromList(img.encodePng(maskSmall)), []);
    config.setI2iEnabled(true);

    final sizedCache = <String, Uint8List>{};
    Uint8List pngFor(int w, int h) => sizedCache.putIfAbsent(
          '${w}x$h',
          () => Uint8List.fromList(
            img.encodePng(img.Image(width: w, height: h, numChannels: 3)),
          ),
        );

    final api1 = _SequenceApiService(
      List.generate(serialBatch.tileCount, (idx) {
        final p = serialBatch.plans[idx];
        return ApiResponse(
          status: '200',
          data: directorResponseZip([pngFor(p.width, p.height)]),
        );
      }),
    );
    final vm1 = GenerationPageViewmodel(
      apiService: api1,
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async =>
          serialBatch,
    );
    addTearDown(vm1.dispose);

    vm1.refreshCostEstimate();
    await tester.pump();
    final expectedSplitBase = estimateBatchAnlasCost(
      tiles: serialBatch.plans
          .map((p) => (width: p.width, height: p.height))
          .toList(),
      steps: 28,
      action: 'infill',
      strength: serialBatch.plans.first.strength,
      model: 'nai-diffusion-4-5-full-inpainting',
      subscriptionActive: false,
      nSamples: 1,
    );
    final expectedSplitCost =
        expectedSplitBase.anlas + extraVibeAnlas * 1 * serialBatch.plans.length;
    expect(vm1.nextCostEstimate.value?.anlas, expectedSplitCost);

    vm1.startGeneration();
    for (var attempt = 0;
        attempt < 1000 && vm1.commandStatus.isGenerationActive.value;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();
    expect(api1.requests, hasLength(serialBatch.tileCount));
    for (final req in api1.requests) {
      expect((req.payload['parameters'] as Map)['n_samples'], 1);
    }
    expect(vm1.commandList, hasLength(1));
    expect(vm1.commandList.single.value.anlasCost, expectedSplitCost);
    expect(config.paramConfig.nSamples, 8);

    // 2. Parallel (non-serial) split inpaint with nSamples = 8
    final parallelBatch = await makeSplitBatch(distantIslands: true);
    expect(parallelBatch.isSplit, isTrue);
    expect(parallelBatch.serial, isFalse);
    final api2 = _SequenceApiService(
      List.generate(parallelBatch.tileCount, (idx) {
        final p = parallelBatch.plans[idx];
        return ApiResponse(
          status: '200',
          data: directorResponseZip([pngFor(p.width, p.height)]),
        );
      }),
    );
    final vm2 = GenerationPageViewmodel(
      apiService: api2,
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async =>
          parallelBatch,
    );
    addTearDown(vm2.dispose);
    final beforeVm2Cards = vm2.commandList.length;
    vm2.startGeneration();
    for (var attempt = 0;
        attempt < 1000 &&
            (vm2.isBusyPreparingOrSingle ||
                vm2.commandStatus.isGenerationActive.value);
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();
    expect(api2.requests, hasLength(parallelBatch.tileCount));
    for (final req in api2.requests) {
      expect((req.payload['parameters'] as Map)['n_samples'], 1);
    }
    expect(vm2.commandList.length - beforeVm2Cards, 1);
    expect(config.paramConfig.nSamples, 8);

    // 3. Non-split Inpaint preserves nSamples = 3 as 3 split requests (n_samples=1) and delivers 3 composited results.
    final singleTileBatch = await tester.runAsync(() async {
      final cfg = I2IConfig();
      final base = img.Image(width: 512, height: 512, numChannels: 3);
      final mask = img.Image(width: 512, height: 512, numChannels: 3);
      img.fillRect(mask,
          x1: 128,
          y1: 128,
          x2: 384,
          y2: 384,
          color: img.ColorRgb8(255, 255, 255));
      cfg.setImage(Uint8List.fromList(img.encodePng(base)));
      cfg.setMask(Uint8List.fromList(img.encodePng(mask)), []);
      return (await PrepareI2iRequestUseCase(config: cfg)
          .planBatch(targetWidth: 832, targetHeight: 1216))!;
    });
    expect(singleTileBatch!.isSplit, isFalse);
    config.paramConfig.nSamples = 3;
    final singlePlan = singleTileBatch.plans.single;
    final samplePng3 = Uint8List.fromList(img.encodePng(
      img.Image(
          width: singlePlan.width, height: singlePlan.height, numChannels: 3),
    ));
    final api3 = _FakeApiService(
      ApiResponse(status: '200', data: directorResponseZip([samplePng3])),
    );
    final vm3 = GenerationPageViewmodel(
      apiService: api3,
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async =>
          singleTileBatch,
    );
    addTearDown(vm3.dispose);
    final beforeVm3Cards = vm3.commandList.length;
    vm3.startGeneration();
    for (var attempt = 0;
        attempt < 1000 &&
            (vm3.isBusyPreparingOrSingle ||
                vm3.commandStatus.isGenerationActive.value);
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();
    expect(api3.requests, hasLength(3));
    for (final req in api3.requests) {
      expect((req.payload['parameters'] as Map)['n_samples'], 1);
    }
    expect(vm3.commandList.length - beforeVm3Cards, 3);
  });

  testWidgets(
      'AC-10: Takoma concurrency disables implicit prompt cloning when nSamples == 1 and groups sequential prompts cleanly when nSamples == 3',
      (tester) async {
    final outputImage = img.Image(width: 64, height: 64, numChannels: 3);
    final samplePng = Uint8List.fromList(img.encodePng(outputImage));
    final api = _WaitingFanoutApiService(
      4,
      ApiResponse(
        status: '200',
        data: directorResponseZip([samplePng]),
      ),
    );
    final viewmodel = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
    );
    addTearDown(viewmodel.dispose);
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig = PromptConfig(
      selectionMethod: 'single_sequential',
      strs: ['prompt_a', 'prompt_b', 'prompt_c', 'prompt_d'],
      prompts: [],
    );
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..nSamples = 1
      ..randomSeed = true;
    config
      ..generationCount = 4
      ..generationIntervalSec = 0;
    config.settings
      ..updatePrimaryApiKey('takoma-fanout-token')
      ..parallelApiEnabled = true
      ..debugApiEnabled = false;
    config.settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'Takoma',
        token: 'takoma-fanout-token',
        isPrimary: true,
        apiBaseUrl: 'https://api.takoma.app',
        concurrency: 4,
      ));

    viewmodel.startGeneration();
    for (var attempt = 0;
        attempt < 500 && viewmodel.commandStatus.isGenerationActive.value;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)));
      await tester.pump(const Duration(milliseconds: 4));
    }
    await tester.pump();

    expect(api.requests, hasLength(4));
    for (final request in api.requests) {
      expect((request.payload['parameters'] as Map)['n_samples'], 1);
    }
    // Implicit prompt cloning is removed when nSamples == 1.
    final prompts =
        api.requests.map((request) => request.payload['input']).toSet();
    expect(prompts, {'prompt_a', 'prompt_b', 'prompt_c', 'prompt_d'});

    // Fixed seed semantics remain intact when nSamples == 1.
    final fixedApi = _WaitingFanoutApiService(
      4,
      ApiResponse(
        status: '200',
        data: directorResponseZip([samplePng]),
      ),
    );
    final fixedVm = GenerationPageViewmodel(
      apiService: fixedApi,
      fileService: _RecordingFileService(),
    );
    addTearDown(fixedVm.dispose);
    config.paramConfig
      ..randomSeed = false
      ..seed = 777;
    fixedVm.startGeneration();
    for (var attempt = 0;
        attempt < 500 && fixedVm.commandStatus.isGenerationActive.value;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)));
      await tester.pump(const Duration(milliseconds: 4));
    }
    await tester.pump();
    expect(fixedApi.requests, hasLength(4));
    for (final request in fixedApi.requests) {
      final params = request.payload['parameters'] as Map<String, dynamic>;
      expect(params['n_samples'], 1);
      expect(params['seed'], 777);
    }

    // Explicit nSamples = 3, generationCount = 2 splits each group into 3 n_samples=1
    // requests sharing that group's prompt with seed 777, 778, 779.
    final groupedApi = _WaitingFanoutApiService(
      4,
      ApiResponse(
        status: '200',
        data: directorResponseZip([samplePng]),
      ),
    );
    final groupedVm = GenerationPageViewmodel(
      apiService: groupedApi,
      fileService: _RecordingFileService(),
    );
    addTearDown(groupedVm.dispose);
    config.rootPromptConfig = PromptConfig(
      selectionMethod: 'single_sequential',
      strs: ['prompt_a', 'prompt_b'],
      prompts: [],
    );
    config.paramConfig
      ..nSamples = 3
      ..randomSeed = false
      ..seed = 777;
    config.generationCount = 2;
    groupedVm.startGeneration();
    for (var attempt = 0;
        attempt < 500 && groupedVm.commandStatus.isGenerationActive.value;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)));
      await tester.pump(const Duration(milliseconds: 4));
    }
    await tester.pump();
    expect(groupedApi.requests, hasLength(6));
    final byPrompt = <String, List<int>>{};
    for (final request in groupedApi.requests) {
      final params = request.payload['parameters'] as Map<String, dynamic>;
      expect(params['n_samples'], 1);
      final input = request.payload['input'] as String;
      byPrompt.putIfAbsent(input, () => []).add(params['seed'] as int);
    }
    expect(byPrompt.keys.toSet(), {'prompt_a', 'prompt_b'});
    for (final entry in byPrompt.entries) {
      final sorted = [...entry.value]..sort();
      expect(sorted, [777, 778, 779]);
    }
  });

  testWidgets(
      'AC-04: setNSamples refuses edits during active, stopping, mutating, preparing, single-run, and batch-tool states',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    final status = GetIt.I<CommandStatus>();
    final saveCalls = <Map<String, dynamic>>[];
    final store = _RecordingSaveConfigService(saveCalls)..currentUuid = 'u1';
    GetIt.I.registerSingleton<ConfigService>(store);

    final barrier = Completer<void>();
    final api = _BlockingApiService();
    final vm = GenerationPageViewmodel(
      apiService: api,
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: () => barrier.future,
    );
    addTearDown(vm.dispose);

    expect(vm.nSamples, 1);

    // 1. active
    status.isGenerationActive.value = true;
    expect(await vm.setNSamples(4), isFalse);
    expect(vm.nSamples, 1);
    status.isGenerationActive.value = false;

    // 2. stopping
    status.isStopping.value = true;
    expect(await vm.setNSamples(4), isFalse);
    expect(vm.nSamples, 1);
    status.isStopping.value = false;

    // 3. mutating config
    status.isMutatingConfig.value = true;
    expect(await vm.setNSamples(4), isFalse);
    expect(vm.nSamples, 1);
    status.isMutatingConfig.value = false;

    // 4. preparing (sendToolToBatch paused in preparationFeedbackBarrier)
    config.enhanceConfig.setImage(
      Uint8List.fromList(img.encodePng(img.Image(width: 64, height: 64))),
    );
    final prepFuture = vm.sendToolToBatch(BatchToolKind.enhance);
    await tester.pump();
    expect(vm.isBusyPreparingOrSingle, isTrue);
    expect(await vm.setNSamples(4), isFalse);
    expect(vm.nSamples, 1);
    status.isStopping.value = true;
    barrier.complete();
    await prepFuture;
    status.isStopping.value = false;
    await vm.setBatchToolEnabled(BatchToolKind.enhance, false);

    // 5. active batch tool
    config.activateBatchTool(BatchToolSnapshot.director(
      payload: const {
        'req_type': 'bg-removal',
        'image': 'img',
        'width': 512,
        'height': 512,
      },
      label: 'Remove Background',
      outputWidth: 512,
      outputHeight: 512,
    ));
    expect(await vm.setNSamples(4), isFalse);
    expect(vm.nSamples, 1);
    config.deactivateBatchTool();

    // 6. single generation executing
    config.settings.debugApiEnabled = true;
    vm.runSingleGeneration();
    await tester.pump();
    expect(vm.isBusyPreparingOrSingle, isTrue);
    expect(await vm.setNSamples(4), isFalse);
    expect(vm.nSamples, 1);
    api.response.complete(ApiResponse(
      status: '200',
      data: directorResponseZip([
        Uint8List.fromList(img.encodePng(img.Image(width: 32, height: 32))),
      ]),
    ));
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();

    expect(saveCalls, isEmpty);
  });

  testWidgets(
      'AC-05: setNSamples save:false skips persistence, persistNSamples reports errors/stale UUID, and rapid 1->8->1 I2I async race does not overwrite newer estimate',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-4-5-full'
      ..steps = 28;
    config.settings
      ..subscriptionStatusKnown = true
      ..subscriptionActive = false
      ..subscriptionTier = 0;
    config.i2iConfig.setPreparedImage(
      Uint8List.fromList(img.encodePng(img.Image(width: 64, height: 64))),
      width: 832,
      height: 1216,
    );
    config.setI2iEnabled(true);

    final saveCalls = <Map<String, dynamic>>[];
    final store = _RecordingSaveConfigService(saveCalls)
      ..currentUuid = 'uuid-a';
    GetIt.I.registerSingleton<ConfigService>(store);

    final slowEightCompleter = Completer<I2iRequestBatch?>();
    var planCalls = 0;
    const oneTileBatch = I2iRequestBatch(
      plans: [
        I2iRequestPlan(
          imageB64: 'aW1hZ2U=',
          maskB64: null,
          width: 832,
          height: 1216,
          strength: 0.7,
          noise: 0.2,
          addOriginalImage: false,
          composite: null,
          summary: 'i2i',
        ),
      ],
      serial: true,
      summary: 'i2i',
    );
    final vm = GenerationPageViewmodel(
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async {
        planCalls++;
        // Call 2 corresponds to nSamples=8; hold it so nSamples=1 finishes first.
        if (planCalls == 2) return slowEightCompleter.future;
        return oneTileBatch;
      },
    );
    addTearDown(vm.dispose);
    vm.refreshCostEstimate();
    await tester.pump();
    final oneCost = vm.nextCostEstimate.value!.anlas;

    // Rapid 1 -> 8 -> 1 without persisting intermediate ticks
    expect(await vm.setNSamples(8, save: false), isTrue);
    await tester.pump();
    expect(await vm.setNSamples(1, save: false), isTrue);
    await tester.pump();
    expect(saveCalls, isEmpty);
    expect(vm.nextCostEstimate.value?.anlas, oneCost);

    // Late completion of n=8 must NOT overwrite n=1 estimate!
    slowEightCompleter.complete(oneTileBatch);
    await tester.pump();
    expect(vm.nextCostEstimate.value?.anlas, oneCost);

    // Persist once
    expect(await vm.setNSamples(3, save: true), isTrue);
    expect(saveCalls, hasLength(1));
    expect((saveCalls.single['param_config'] as Map)['n_samples'], 3);

    // Save error callback fires and restores original persisted nSamples
    store.failNextSave = true;
    var saveErrors = 0;
    expect(
      await vm.setNSamples(4, save: true, onSaveError: () => saveErrors++),
      isFalse,
    );
    expect(saveErrors, 1);
    expect(vm.nSamples, 3);

    // Drag without save followed by failed save rolls back to pre-drag origin (3)
    expect(await vm.setNSamples(7, save: false), isTrue);
    expect(vm.nSamples, 7);
    store.failNextSave = true;
    expect(
      await vm.setNSamples(6, save: true, onSaveError: () => saveErrors++),
      isFalse,
    );
    expect(saveErrors, 2);
    expect(vm.nSamples, 3);

    // Stale UUID switch mid-save blocks duplicate saves while in flight and rolls back
    final startParam = config.paramConfig;
    final saveGate = Completer<void>();
    store.saveGate = saveGate;
    final pendingSave = vm.setNSamples(5, save: true);
    await tester.pump();
    expect(vm.isSavingNSamples, isTrue);
    expect(vm.canEditNSamples, isFalse);
    expect(await vm.setNSamples(6), isFalse);
    store.currentUuid = 'uuid-b';
    saveGate.complete();
    await tester.pump();
    expect(await pendingSave, isFalse);
    expect(vm.isSavingNSamples, isFalse);
    expect(startParam.nSamples, 3);
  });

  testWidgets(
      'H-02 & L-01: memory-only 200-card cap protects Card #1 on 199+partial, parallel 198+2 partial, and retry partial progress',
      (tester) async {
    final sizedZipCache = <String, Uint8List>{};
    Uint8List zipForSize(int w, int h) => sizedZipCache.putIfAbsent(
          '${w}x$h',
          () => directorResponseZip([
            Uint8List.fromList(
              img.encodePng(img.Image(width: w, height: h, numChannels: 3)),
            ),
          ]),
        );
    ApiResponse okResponseForRequest(ApiRequest request) {
      final params = request.payload['parameters'] as Map?;
      final w = (params?['width'] as num?)?.toInt() ?? 64;
      final h = (params?['height'] as num?)?.toInt() ?? 64;
      return ApiResponse(status: '200', data: zipForSize(w, h));
    }

    const fastBatch = I2iRequestBatch(
      plans: [
        I2iRequestPlan(
          imageB64: 'a',
          maskB64: null,
          width: 64,
          height: 64,
          strength: 0.7,
          noise: 0.0,
          addOriginalImage: false,
          composite: null,
          summary: 'fast',
        ),
      ],
      serial: true,
      summary: 'fast',
    );
    late I2iRequestBatch twoTileSplit;
    late I2iRequestBatch threeTileSplit;
    await tester.runAsync(() async {
      final cfg2 = I2IConfig();
      final base = img.Image(width: 2560, height: 1600, numChannels: 3);
      img.fillRect(base,
          x1: 0, y1: 0, x2: 1024, y2: 800, color: img.ColorRgb8(200, 20, 20));
      img.fillRect(base,
          x1: 1500,
          y1: 0,
          x2: 2559,
          y2: 799,
          color: img.ColorRgb8(20, 200, 20));
      img.fillRect(base,
          x1: 1500,
          y1: 800,
          x2: 2559,
          y2: 1599,
          color: img.ColorRgb8(20, 20, 200));
      final mask2 = img.Image(width: 2560, height: 1600, numChannels: 3);
      img.fillRect(mask2,
          x1: 0, y1: 0, x2: 191, y2: 191, color: img.ColorRgb8(255, 255, 255));
      img.fillRect(mask2,
          x1: 2368,
          y1: 1408,
          x2: 2559,
          y2: 1599,
          color: img.ColorRgb8(255, 255, 255));
      cfg2.setImage(Uint8List.fromList(img.encodePng(base)));
      cfg2.setMask(Uint8List.fromList(img.encodePng(mask2)), []);
      twoTileSplit = (await PrepareI2iRequestUseCase(config: cfg2)
          .planBatch(targetWidth: 1024, targetHeight: 1024))!;

      final cfg3 = I2IConfig();
      final mask3 = img.Image(width: 2560, height: 1600, numChannels: 3);
      img.fillRect(mask3,
          x1: 0, y1: 0, x2: 191, y2: 191, color: img.ColorRgb8(255, 255, 255));
      img.fillRect(mask3,
          x1: 2368,
          y1: 0,
          x2: 2559,
          y2: 191,
          color: img.ColorRgb8(255, 255, 255));
      img.fillRect(mask3,
          x1: 0,
          y1: 1408,
          x2: 191,
          y2: 1599,
          color: img.ColorRgb8(255, 255, 255));
      cfg3.setImage(Uint8List.fromList(img.encodePng(base)));
      cfg3.setMask(Uint8List.fromList(img.encodePng(mask3)), []);
      threeTileSplit = (await PrepareI2iRequestUseCase(config: cfg3)
          .planBatch(targetWidth: 1024, targetHeight: 1024))!;
    });
    expect(twoTileSplit.isSplit, isTrue);
    expect(twoTileSplit.tileCount, 2);
    expect(threeTileSplit.isSplit, isTrue);
    expect(threeTileSplit.tileCount, 3);

    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-4-5-full'
      ..nSamples = 1;
    config.i2iConfig.setPreparedImage(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      width: 2560,
      height: 1600,
    );
    config.i2iConfig.setMask(
        Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
        []);
    config.setI2iEnabled(true);
    config.generationIntervalSec = 0;

    final files = _RecordingFileService();
    final storage = GeneratedImageStorageService(
      desktopJpegSupported: false,
      fileService: files,
    );
    addTearDown(() => storage.close(abandon: true));

    final card1Png = Uint8List.fromList(img.encodePng(
      img.Image(width: 64, height: 64, numChannels: 3)
        ..setPixelRgb(0, 0, 42, 137, 211),
    ));
    final card1Zip = directorResponseZip([card1Png]);

    Future<Command<void, InfoCardContent>?> runUntilStopped(
      GenerationPageViewmodel vm,
    ) async {
      Command<void, InfoCardContent>? firstSeen;
      final deadline = Stopwatch()..start();
      while (deadline.elapsed < const Duration(seconds: 45) &&
          (vm.commandStatus.isGenerationActive.value ||
              vm.commandStatus.isStopping.value ||
              (vm.currentCommand?.isExecuting.value ?? false) ||
              storage.hasPendingWork)) {
        if (firstSeen == null && vm.commandList.isNotEmpty) {
          firstSeen = vm.commandList.first;
        }
        await tester.pump(const Duration(milliseconds: 250));
        if (firstSeen == null && vm.commandList.isNotEmpty) {
          firstSeen = vm.commandList.first;
        }
        if (vm.commandStatus.isGenerationActive.value ||
            vm.commandStatus.isStopping.value ||
            (vm.currentCommand?.isExecuting.value ?? false) ||
            storage.hasPendingWork) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
      }
      expect(vm.commandStatus.isGenerationActive.value, isFalse);
      expect(vm.commandStatus.isStopping.value, isFalse);
      expect(vm.currentCommand?.isExecuting.value ?? false, isFalse);
      expect(storage.hasPendingWork, isFalse);
      return firstSeen ??
          (vm.commandList.isNotEmpty ? vm.commandList.first : null);
    }

    // Subtest A: 199 fast cards then Task 200 partially fails at 1/2 split-inpaint tiles.
    var planA = 0;
    var fastCallA = 0;
    final apiA = _ScriptedSplitApiService((request) {
      final reqImage = (request.payload['parameters'] as Map?)?['image'];
      if (reqImage == twoTileSplit.plans[1].imageB64) {
        return Future<ApiResponse>.error(
          const NovelAiApiException('tile 2 failed', statusCode: 400),
        );
      }
      if (reqImage == fastBatch.plans.first.imageB64 && ++fastCallA == 1) {
        return Future<ApiResponse>.value(
            ApiResponse(status: '200', data: card1Zip));
      }
      return Future<ApiResponse>.value(okResponseForRequest(request));
    });
    config.generationCount = 205;
    config.settings
      ..debugApiEnabled = false
      ..parallelApiEnabled = false
      ..apiTokens = [
        ApiTokenConfig(
            label: 'A', token: 'tok-a', enabled: true, concurrency: 1),
      ];
    final vmA = GenerationPageViewmodel(
      apiService: apiA,
      accountService: _FakeAccountService(),
      fileService: files,
      generatedImageStorage: storage,
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async {
        planA++;
        return planA <= 199 ? fastBatch : twoTileSplit;
      },
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vmA.dispose);
    vmA.startGeneration(saveToLocalOutput: false);
    final firstSeenA = await runUntilStopped(vmA);

    expect(vmA.commandList, hasLength(200));
    final firstCardA = vmA.commandList.first;
    expect(identical(firstCardA, firstSeenA), isTrue);
    expect(listEquals(firstCardA.value.imageBytes, card1Png), isTrue);
    expect(vmA.lastRunMemoryCapacityReached, isTrue);
    expect(vmA.lastRunProducedCardCount, 200);
    final lastCardA = vmA.commandList.last.value;
    expect(lastCardA.imageBytes, isNotNull);
    expect(
        lastCardA.imageArtifact?.status, GeneratedImageStorageStatus.notSaved);
    expect(
      lastCardA.additionalInfo['response_warning'],
      anyOf(
        'generation_partial_retained_memory',
        'Partial tiles retained in memory',
      ),
    );
    expect(
      lastCardA.info,
      anyOf(
        contains('generation_partial_retained_memory_detail'),
        contains('not saved to local output folder'),
      ),
    );

    // Subtest B: 198 fast cards + 2 parallel workers synchronized to fail Tile 1
    // across simultaneous, A-first, and B-first failure completion -> both partial
    // cards kept cleanly and Card #1 remains identical across all release orders.
    vmA.commandList.clear();
    Future<void> runParallelPartialOrder(
      List<int> releaseOrder, {
      bool simultaneous = false,
    }) async {
      var planB = 0;
      var fastCallB = 0;
      var tile1WaiterIdx = 0;
      final tile1Entered = [Completer<void>(), Completer<void>()];
      final tile1Release = [Completer<void>(), Completer<void>()];
      final apiB = _ScriptedSplitApiService((request) async {
        final reqImage = (request.payload['parameters'] as Map?)?['image'];
        if (reqImage == twoTileSplit.plans[1].imageB64) {
          final idx = tile1WaiterIdx++;
          if (idx < 2) {
            tile1Entered[idx].complete();
            await tile1Release[idx].future;
          }
          throw const NovelAiApiException(
            'parallel partial fail',
            statusCode: 400,
          );
        }
        if (reqImage == fastBatch.plans.first.imageB64 && ++fastCallB == 1) {
          return ApiResponse(status: '200', data: card1Zip);
        }
        return okResponseForRequest(request);
      });
      config.settings
        ..parallelApiEnabled = true
        ..apiTokens = [
          ApiTokenConfig(
              label: 'A', token: 'tok-a', enabled: true, concurrency: 1),
          ApiTokenConfig(
              label: 'B', token: 'tok-b', enabled: true, concurrency: 1),
        ];
      final vmB = GenerationPageViewmodel(
        apiService: apiB,
        accountService: _FakeAccountService(),
        fileService: files,
        generatedImageStorage: storage,
        prepareI2iBatch: ({
          required config,
          required targetWidth,
          required targetHeight,
          required transparentBackground,
        }) async {
          planB++;
          return planB <= 198 ? fastBatch : twoTileSplit;
        },
        preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
      );
      List<Command<void, InfoCardContent>> partialCards() => vmB.commandList
          .where((c) =>
              c.value.imageBytes != null &&
              c.value.additionalInfo['completed_tiles'] == 1)
          .toList();

      addTearDown(vmB.dispose);
      vmB.startGeneration(saveToLocalOutput: false);
      Command<void, InfoCardContent>? firstSeenB;
      final tileDeadline = Stopwatch()..start();
      while (tileDeadline.elapsed < const Duration(seconds: 25) &&
          !(tile1Entered[0].isCompleted && tile1Entered[1].isCompleted)) {
        if (firstSeenB == null && vmB.commandList.isNotEmpty) {
          firstSeenB = vmB.commandList.first;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
          tile1Entered[0].isCompleted && tile1Entered[1].isCompleted, isTrue);
      if (simultaneous) {
        tile1Release[0].complete();
        tile1Release[1].complete();
      } else {
        tile1Release[releaseOrder[0]].complete();
        final partialDeadline = Stopwatch()..start();
        while (partialDeadline.elapsed < const Duration(seconds: 25) &&
            !(vmB.commandList.length >= 200 && partialCards().length == 1)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(partialCards(), hasLength(1));
        tile1Release[releaseOrder[1]].complete();
      }
      firstSeenB ??= await runUntilStopped(vmB);
      await runUntilStopped(vmB);

      expect(vmB.commandList, hasLength(200));
      expect(identical(vmB.commandList.first, firstSeenB), isTrue);
      expect(
          listEquals(vmB.commandList.first.value.imageBytes, card1Png), isTrue);
      expect(vmB.lastRunMemoryCapacityReached, isTrue);
      expect(vmB.lastRunProducedCardCount, 200);
      final finalPartialCards = partialCards();
      expect(finalPartialCards, hasLength(2));
      for (final partial in finalPartialCards) {
        expect(partial.value.imageBytes, isNotNull);
        expect(partial.value.imageArtifact?.status,
            GeneratedImageStorageStatus.notSaved);
        expect(partial.value.additionalInfo['completed_tiles'], 1);
      }
      vmB.commandList.clear();
    }

    await runParallelPartialOrder([0, 1], simultaneous: true);
    await runParallelPartialOrder([0, 1]);
    await runParallelPartialOrder([1, 0]);

    // Subtest C (L-01): 198 fast cards + Task 199 fails retryable 503 after 1/3 tiles,
    // capture the completed_tiles==1 Command BEFORE Attempt 2 Tile 1 succeeds,
    // and assert the SAME instance updates in-place to completed_tiles==2 with 0 disk writes.
    var planC = 0;
    var fastCallC = 0;
    var tile0CallsC = 0;
    var tile1CallsC = 0;
    var tile2CallsC = 0;
    Command<void, InfoCardContent>? partialCardAttempt1;
    Object? tilesAtTile1Retry;
    late final GenerationPageViewmodel vmC;
    final apiC = _ScriptedSplitApiService((request) {
      final reqImage = (request.payload['parameters'] as Map?)?['image'];
      if (reqImage == threeTileSplit.plans[0].imageB64) {
        tile0CallsC++;
        return Future<ApiResponse>.value(okResponseForRequest(request));
      }
      if (reqImage == threeTileSplit.plans[1].imageB64) {
        tile1CallsC++;
        if (tile1CallsC == 1) {
          return Future<ApiResponse>.error(
            const NovelAiApiException('transient tile 1', statusCode: 503),
          );
        }
        return () async {
          await Future<void>.delayed(Duration.zero);
          if (tile1CallsC == 2) {
            partialCardAttempt1 = vmC.commandList.last;
            tilesAtTile1Retry =
                partialCardAttempt1!.value.additionalInfo['completed_tiles'];
          }
          return okResponseForRequest(request);
        }();
      }
      if (reqImage == threeTileSplit.plans[2].imageB64) {
        tile2CallsC++;
        return Future<ApiResponse>.error(
          NovelAiApiException(
            'tile 2 attempt $tile2CallsC',
            statusCode: tile2CallsC == 1 ? 503 : 400,
          ),
        );
      }
      if (reqImage == fastBatch.plans.first.imageB64 && ++fastCallC == 1) {
        return Future<ApiResponse>.value(
            ApiResponse(status: '200', data: card1Zip));
      }
      return Future<ApiResponse>.value(okResponseForRequest(request));
    });
    config.settings
      ..parallelApiEnabled = false
      ..apiTokens = [
        ApiTokenConfig(
            label: 'A', token: 'tok-a', enabled: true, concurrency: 1),
      ];
    vmC = GenerationPageViewmodel(
      apiService: apiC,
      accountService: _FakeAccountService(),
      fileService: files,
      generatedImageStorage: storage,
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async {
        planC++;
        return planC <= 198 ? fastBatch : threeTileSplit;
      },
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vmC.dispose);
    vmC.startGeneration(saveToLocalOutput: false);
    final firstSeenC = await runUntilStopped(vmC);

    expect(vmC.commandList, hasLength(200));
    expect(identical(vmC.commandList.first, firstSeenC), isTrue);
    expect(
        listEquals(vmC.commandList.first.value.imageBytes, card1Png), isTrue);
    expect(vmC.lastRunProducedCardCount, 200);
    expect(tile0CallsC, 1);
    expect(tile1CallsC, 2);
    expect(tile2CallsC, greaterThanOrEqualTo(2));
    expect(tilesAtTile1Retry, 1);
    expect(partialCardAttempt1, isNotNull);
    expect(identical(vmC.commandList.last, partialCardAttempt1), isTrue);
    expect(vmC.commandList.last.value.additionalInfo['completed_tiles'], 2);
    expect(files.savedNames, isEmpty);

    // Extra card-cap execution guard: during an active memory-only run when the
    // 200th card slot is already executing in commandList (Task 200 paused on
    // Completer), addAndRunCommand rejects an extra command without executing its body.
    vmC.commandList.clear();
    config.generationCount = 201;
    var fastCallD = 0;
    ApiRequest? task200Req;
    final task200PausedEntered = Completer<void>();
    final task200PausedRelease = Completer<ApiResponse>();
    final apiD = _ScriptedSplitApiService((request) {
      fastCallD++;
      if (fastCallD == 200) {
        task200Req = request;
        task200PausedEntered.complete();
        return task200PausedRelease.future;
      }
      return Future<ApiResponse>.value(okResponseForRequest(request));
    });
    final vmD = GenerationPageViewmodel(
      apiService: apiD,
      accountService: _FakeAccountService(),
      fileService: files,
      generatedImageStorage: storage,
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async =>
          fastBatch,
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vmD.dispose);
    vmD.startGeneration(saveToLocalOutput: false);
    final pausedDeadline = Stopwatch()..start();
    while (pausedDeadline.elapsed < const Duration(seconds: 25) &&
        !(task200PausedEntered.isCompleted && vmD.commandList.length == 200)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(task200PausedEntered.isCompleted, isTrue);
    expect(vmD.commandStatus.isGenerationActive.value, isTrue);
    expect(vmD.commandList, hasLength(200));

    var extraBodyInvocations = 0;
    final refusedCmd = Command.createAsyncNoParam(
      () async {
        extraBodyInvocations++;
        return InfoCardContent.fromEmpty();
      },
      initialValue: InfoCardContent.fromEmpty(),
    );
    vmD.addAndRunCommand(refusedCmd);
    await tester.pump();
    expect(vmD.commandList, hasLength(200));
    expect(extraBodyInvocations, 0);

    task200PausedRelease.complete(okResponseForRequest(task200Req!));
    await runUntilStopped(vmD);
    expect(vmD.commandList, hasLength(200));
    expect(vmD.lastRunMemoryCapacityReached, isTrue);
    expect(files.savedNames, isEmpty);
    refusedCmd.dispose();
    await tester.pump(const Duration(seconds: 15));
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets(
      'H-04, M-04 & M-05: split-inpaint pre-start eligibility pins n=1, effectiveSamplesPerTask=1, and unknown/exhausted V5 Opus quota stays conservative',
      (tester) async {
    late I2iRequestBatch splitBatch;
    await tester.runAsync(() async {
      final cfg = I2IConfig();
      final base = img.Image(width: 2560, height: 1600, numChannels: 3);
      final mask = img.Image(width: 2560, height: 1600, numChannels: 3);
      img.fillRect(mask,
          x1: 0, y1: 0, x2: 191, y2: 191, color: img.ColorRgb8(255, 255, 255));
      img.fillRect(mask,
          x1: 2368,
          y1: 1408,
          x2: 2559,
          y2: 1599,
          color: img.ColorRgb8(255, 255, 255));
      cfg.setImage(Uint8List.fromList(img.encodePng(base)));
      cfg.setMask(Uint8List.fromList(img.encodePng(mask)), []);
      splitBatch = (await PrepareI2iRequestUseCase(config: cfg)
          .planBatch(targetWidth: 1024, targetHeight: 1024))!;
    });

    final tilePng =
        Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16)));
    final capturedRequests = <ApiRequest>[];
    final api = _CapturingFakeApiService(
      ApiResponse(status: '200', data: directorResponseZip([tilePng])),
      capturedRequests,
    );
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..steps = 28
      ..nSamples = 8;
    config.i2iConfig.setPreparedImage(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      width: 2560,
      height: 1600,
    );
    config.i2iConfig.setMask(
        Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
        []);
    config.setI2iEnabled(true);
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;

    // 1. M-05: Unknown Opus quota (usage=null) must NOT claim free across nSamples=1/3/8.
    config.settings
      ..debugApiEnabled = false
      ..parallelApiEnabled = true
      ..subscriptionStatusKnown = true
      ..subscriptionActive = true
      ..subscriptionTier = 3
      ..opusUsageAvailable = null
      ..apiTokens = [
        ApiTokenConfig(
          label: 'FreeOnly',
          token: 'pst-free',
          allowFree: true,
          allowPoints: false,
        ),
        ApiTokenConfig(
          label: 'PointsOnly',
          token: 'pst-points',
          allowFree: false,
          allowPoints: true,
        ),
      ];
    final vmUnknown = GenerationPageViewmodel(
      apiService: api,
      accountService: _FakeAccountService(responses: [
        const SubscriptionInfo(anlas: 500, tier: 3, active: true),
      ]),
      fileService: _RecordingFileService(),
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async =>
          splitBatch,
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vmUnknown.dispose);

    await vmUnknown.refreshSubscriptionSnapshot();
    await vmUnknown.ensureI2iCostEstimateReady();
    expect(vmUnknown.isSplitInpaintActive, isTrue);
    expect(vmUnknown.effectiveSamplesPerTask, 1);

    vmUnknown.refreshCostEstimate();
    await tester.pump();
    expect(vmUnknown.nextCostEstimate.value, isNotNull);
    expect(vmUnknown.nextCostEstimate.value!.anlas, greaterThan(0));
    expect(vmUnknown.isTokenEligibleForCurrentGeneration('pst-free'), isFalse);
    expect(vmUnknown.isTokenEligibleForCurrentGeneration('pst-points'), isTrue);

    // 2. M-05: Exhausted Opus quota (isNegative=true) on regular V5 across nSamples 1/3/8 stays paid.
    config.setI2iEnabled(false);
    config.paramConfig.sizes = const [GenerationSize(width: 832, height: 1216)];
    final vmExhausted = GenerationPageViewmodel(
      apiService: api,
      accountService: _FakeAccountService(responses: [
        SubscriptionInfo(
          anlas: 500,
          tier: 3,
          active: true,
          usage: OpusUsage(
            percent: 0,
            isNegative: true,
            secondsPerPercent: 60,
            observedAt: DateTime.now(),
          ),
        ),
      ]),
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vmExhausted.dispose);
    await vmExhausted.refreshSubscriptionSnapshot();
    for (final samples in [1, 3, 8]) {
      config.paramConfig.nSamples = samples;
      vmExhausted.refreshCostEstimate();
      await tester.pump();
      expect(vmExhausted.nextCostEstimate.value!.anlas, greaterThan(0));
      expect(
          vmExhausted.isTokenEligibleForCurrentGeneration('pst-free'), isFalse);
      expect(vmExhausted.isTokenEligibleForCurrentGeneration('pst-points'),
          isTrue);
    }

    // 3. Confirmed Opus quota + split-inpaint + nSamples=8: split tiles are 1024x1024 at n=1 -> 0 Anlas!
    // FreeOnly MUST be eligible and PointsOnly MUST be excluded even with nSamples=8!
    config.setI2iEnabled(true);
    config.paramConfig.nSamples = 8;
    final vm = GenerationPageViewmodel(
      apiService: api,
      accountService: _FakeAccountService(responses: [
        SubscriptionInfo(
          anlas: 500,
          tier: 3,
          active: true,
          usage: OpusUsage(
            percent: 25,
            isNegative: false,
            secondsPerPercent: 60,
            observedAt: DateTime.now(),
          ),
        ),
      ]),
      fileService: _RecordingFileService(),
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async =>
          splitBatch,
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm.dispose);

    await vm.refreshSubscriptionSnapshot();
    vm.seedSubscriptionSnapshotForTesting(
      'pst-points',
      SubscriptionInfo(
        anlas: 500,
        tier: 3,
        active: true,
        usage: OpusUsage(
          percent: 25,
          isNegative: false,
          secondsPerPercent: 60,
          observedAt: DateTime.now(),
        ),
      ),
    );
    await vm.ensureI2iCostEstimateReady();
    vm.refreshCostEstimate();
    await tester.pump();
    expect(vm.nextCostEstimate.value!.anlas, 0);
    expect(vm.isTokenEligibleForCurrentGeneration('pst-free'), isTrue);
    expect(vm.isTokenEligibleForCurrentGeneration('pst-points'), isFalse);

    vm.startGeneration();
    for (var i = 0;
        i < 500 &&
            (vm.commandStatus.isGenerationActive.value ||
                (vm.currentCommand?.isExecuting.value ?? false));
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(capturedRequests, hasLength(2));
    for (final req in capturedRequests) {
      expect(req.headers['authorization'], 'Bearer pst-free');
      final body = req.payload;
      expect((body['parameters'] as Map)['n_samples'], 1);
    }
  });

  testWidgets(
      'HIGH-03, MEDIUM-02 & MEDIUM-03: cold-cache manual/single start awaits split prep, rejects failure/stale revision, and isolates secondary V5 Opus quota',
      (tester) async {
    late I2iRequestBatch splitBatchA;
    late I2iRequestBatch splitBatchB;
    await tester.runAsync(() async {
      final cfgA = I2IConfig();
      final base = img.Image(width: 2560, height: 1600, numChannels: 3);
      final maskA = img.Image(width: 2560, height: 1600, numChannels: 3);
      img.fillRect(maskA,
          x1: 0, y1: 0, x2: 191, y2: 191, color: img.ColorRgb8(255, 255, 255));
      img.fillRect(maskA,
          x1: 2368,
          y1: 1408,
          x2: 2559,
          y2: 1599,
          color: img.ColorRgb8(255, 255, 255));
      cfgA.setImage(Uint8List.fromList(img.encodePng(base)));
      cfgA.setMask(Uint8List.fromList(img.encodePng(maskA)), []);
      splitBatchA = (await PrepareI2iRequestUseCase(config: cfgA)
          .planBatch(targetWidth: 1024, targetHeight: 1024))!;

      final cfgB = I2IConfig();
      final maskB = img.Image(width: 2560, height: 1600, numChannels: 3);
      img.fillRect(maskB,
          x1: 2368,
          y1: 0,
          x2: 2559,
          y2: 191,
          color: img.ColorRgb8(255, 255, 255));
      img.fillRect(maskB,
          x1: 0,
          y1: 1408,
          x2: 191,
          y2: 1599,
          color: img.ColorRgb8(255, 255, 255));
      cfgB.setImage(Uint8List.fromList(img.encodePng(base)));
      cfgB.setMask(Uint8List.fromList(img.encodePng(maskB)), []);
      splitBatchB = (await PrepareI2iRequestUseCase(config: cfgB)
          .planBatch(targetWidth: 1024, targetHeight: 1024))!;
    });

    final sizedZipCache = <String, Uint8List>{};
    Uint8List zipFor(int w, int h) => sizedZipCache.putIfAbsent(
          '${w}x$h',
          () => directorResponseZip([
            Uint8List.fromList(
              img.encodePng(img.Image(width: w, height: h, numChannels: 3)),
            ),
          ]),
        );

    final captured = <ApiRequest>[];
    final api = _ScriptedSplitApiService((req) async {
      captured.add(req);
      final params = req.payload['parameters'] as Map?;
      return ApiResponse(
        status: '200',
        data: zipFor(
          (params?['width'] as num?)?.toInt() ?? 1024,
          (params?['height'] as num?)?.toInt() ?? 1024,
        ),
      );
    });

    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..steps = 28
      ..nSamples = 8;
    config.i2iConfig.setPreparedImage(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      width: 2560,
      height: 1600,
    );
    config.i2iConfig.setMask(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      [],
    );
    config.setI2iEnabled(true);
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;

    // MEDIUM-02: Primary Account A has confirmed Opus; B has no snapshot; C has expired (>2m) snapshot.
    // B and C MUST NOT borrow A's free quota!
    config.settings
      ..debugApiEnabled = false
      ..parallelApiEnabled = true
      ..subscriptionStatusKnown = true
      ..subscriptionActive = true
      ..subscriptionTier = 3
      ..opusUsageAvailable = true
      ..apiTokens = [
        ApiTokenConfig(
          label: 'PrimaryFree',
          token: 'pst-a',
          isPrimary: true,
          allowFree: true,
          allowPoints: false,
        ),
        ApiTokenConfig(
          label: 'NoSnapFree',
          token: 'pst-b',
          allowFree: true,
          allowPoints: false,
        ),
        ApiTokenConfig(
          label: 'StaleSnapFree',
          token: 'pst-c',
          allowFree: true,
          allowPoints: false,
        ),
        ApiTokenConfig(
          label: 'PointsOnly',
          token: 'pst-points',
          allowFree: false,
          allowPoints: true,
        ),
      ];

    final delayPrep = Completer<I2iRequestBatch?>();
    final prepStarted = Completer<void>();
    var prepCalls = 0;
    final vm = GenerationPageViewmodel(
      apiService: api,
      accountService: _FixedPerTokenAccountService({
        'pst-a': SubscriptionInfo(
          anlas: 500,
          tier: 3,
          active: true,
          usage: OpusUsage(
            percent: 20,
            isNegative: false,
            secondsPerPercent: 60,
            observedAt: DateTime.now(),
          ),
        ),
        'pst-b': const SubscriptionInfo(anlas: 500, tier: 3, active: true),
        'pst-c': const SubscriptionInfo(anlas: 500, tier: 3, active: true),
        'pst-points': const SubscriptionInfo(anlas: 500, tier: 3, active: true),
      }),
      fileService: _RecordingFileService(),
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async {
        prepCalls++;
        if (prepCalls == 1) {
          prepStarted.complete();
          return delayPrep.future;
        }
        return splitBatchB;
      },
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm.dispose);

    // Seed expired snapshot (>2 min old) for pst-c and fresh confirmed for pst-a only.
    vm.seedSubscriptionSnapshotForTesting(
      'pst-a',
      SubscriptionInfo(
        anlas: 500,
        tier: 3,
        active: true,
        usage: OpusUsage(
          percent: 20,
          isNegative: false,
          secondsPerPercent: 60,
          observedAt: DateTime.now(),
        ),
      ),
    );
    vm.seedSubscriptionSnapshotForTesting(
      'pst-c',
      SubscriptionInfo(
        anlas: 500,
        tier: 3,
        active: true,
        usage: OpusUsage(
          percent: 20,
          isNegative: false,
          secondsPerPercent: 60,
          observedAt: DateTime.now().subtract(const Duration(minutes: 5)),
        ),
      ),
      fetchedAt: DateTime.now().subtract(const Duration(minutes: 5)),
    );

    // Pre-resolution: B (no snapshot) and C (expired snapshot) MUST NOT borrow A's Opus free quota
    // on V5 OR inherit primary subscriptionTier/active on V4.5!
    config.setI2iEnabled(false);
    config.paramConfig.sizes = const [GenerationSize(width: 832, height: 1216)];
    config.paramConfig.nSamples = 1;
    expect(vm.estimateCurrentGenerationCostForToken('pst-a'), 0);
    expect(vm.isTokenEligibleForCurrentGeneration('pst-a'), isTrue);
    expect(vm.estimateCurrentGenerationCostForToken('pst-b'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b'), isFalse);
    expect(vm.estimateCurrentGenerationCostForToken('pst-c'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-c'), isFalse);

    config.paramConfig.model = 'nai-diffusion-4-5-curated';
    expect(vm.estimateCurrentGenerationCostForToken('pst-a'), 0);
    expect(vm.isTokenEligibleForCurrentGeneration('pst-a'), isTrue);
    expect(vm.estimateCurrentGenerationCostForToken('pst-b'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b'), isFalse);
    expect(vm.estimateCurrentGenerationCostForToken('pst-c'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-c'), isFalse);
    config.paramConfig.model = 'nai-diffusion-5';

    // Cold-cache manual startGeneration with nSamples=8 & uncached split-inpaint:
    // Mutate mask mid-preparation -> stale splitBatchA MUST be discarded and splitBatchB used!
    config.setI2iEnabled(true);
    config.paramConfig.nSamples = 8;
    expect(vm.isI2iInpaintPendingSplitResolution, isTrue);

    vm.startGeneration(saveToLocalOutput: false);
    expect(vm.isBusyPreparingOrSingle, isTrue);
    await prepStarted.future;
    // Mutate mask mid-await so revision advances before splitBatchA resolves.
    config.i2iConfig.setMask(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      [],
    );
    delayPrep.complete(splitBatchA);

    for (var i = 0;
        i < 500 &&
            (vm.isBusyPreparingOrSingle ||
                vm.commandStatus.isGenerationActive.value ||
                (vm.currentCommand?.isExecuting.value ?? false));
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(prepCalls, greaterThanOrEqualTo(2));
    expect(captured, hasLength(splitBatchB.tileCount));
    final expectedBatchBImages =
        splitBatchB.plans.map((p) => p.imageB64).toSet();
    for (final req in captured) {
      expect(req.headers['authorization'], 'Bearer pst-a');
      expect((req.payload['parameters'] as Map)['n_samples'], 1);
      expect(
        expectedBatchBImages,
        contains((req.payload['parameters'] as Map)['image']),
      );
    }

    // Also test cold-cache runSingleGeneration (with uncached mask change) -> chooses pst-a at n=1!
    captured.clear();
    PrepareI2iRequestUseCase.clearCache();
    config.i2iConfig.setMask(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      [],
    );
    expect(vm.isI2iInpaintPendingSplitResolution, isTrue);
    vm.runSingleGeneration();
    for (var i = 0;
        i < 500 &&
            (vm.isBusyPreparingOrSingle ||
                (vm.currentCommand?.isExecuting.value ?? false));
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(captured, hasLength(splitBatchB.tileCount));
    expect(
      captured.every((req) => req.headers['authorization'] == 'Bearer pst-a'),
      isTrue,
    );

    // Failed split prep aborts cold-cache manual start with 0 API calls and error card.
    captured.clear();
    vm.commandList.clear();
    final vmFail = GenerationPageViewmodel(
      apiService: api,
      accountService: _FakeAccountService(),
      fileService: _RecordingFileService(),
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) async =>
          throw StateError('simulated split prep crash'),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vmFail.dispose);
    config.i2iConfig.setMask(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      [],
    );
    vmFail.startGeneration(saveToLocalOutput: false);
    for (var i = 0;
        i < 100 &&
            (vmFail.isBusyPreparingOrSingle ||
                (vmFail.currentCommand?.isExecuting.value ?? false));
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(captured, isEmpty);
    expect(vmFail.commandList, hasLength(1));
    expect(vmFail.commandList.single.value.info,
        contains('simulated split prep crash'));

    // Cold-cache runSingleGeneration failure also aborts with 0 API calls and error card.
    captured.clear();
    vmFail.commandList.clear();
    PrepareI2iRequestUseCase.clearCache();
    config.i2iConfig.setMask(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      [],
    );
    vmFail.runSingleGeneration();
    for (var i = 0;
        i < 100 &&
            (vmFail.isBusyPreparingOrSingle ||
                (vmFail.currentCommand?.isExecuting.value ?? false));
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(captured, isEmpty);
    expect(vmFail.commandList, hasLength(1));
    expect(vmFail.commandList.single.value.info,
        contains('simulated split prep crash'));

    // MEDIUM-NEW-02: stop A -> start B -> resolve A late -> B keeps prep lock,
    // 3rd start is ignored, A leaks no error card, and B runs once completed.
    vmFail.commandList.clear();
    captured.clear();
    PrepareI2iRequestUseCase.clearCache();
    final prepStartedA = Completer<void>();
    final prepGateA = Completer<I2iRequestBatch?>();
    final prepStartedB = Completer<void>();
    final prepGateB = Completer<I2iRequestBatch?>();
    var racePrepCalls = 0;
    final vmRace = GenerationPageViewmodel(
      apiService: api,
      accountService: _FakeAccountService(),
      fileService: _RecordingFileService(),
      prepareI2iBatch: ({
        required config,
        required targetWidth,
        required targetHeight,
        required transparentBackground,
      }) {
        racePrepCalls++;
        if (racePrepCalls == 1) {
          prepStartedA.complete();
          return prepGateA.future;
        }
        if (racePrepCalls == 2) {
          prepStartedB.complete();
          return prepGateB.future;
        }
        return Future<I2iRequestBatch?>.value(splitBatchB);
      },
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vmRace.dispose);
    vmRace.seedSubscriptionSnapshotForTesting(
      'pst-a',
      SubscriptionInfo(
        anlas: 500,
        tier: 3,
        active: true,
        usage: OpusUsage(
          percent: 20,
          isNegative: false,
          secondsPerPercent: 60,
          observedAt: DateTime.now(),
        ),
      ),
    );
    config.i2iConfig.setMask(
      Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16))),
      [],
    );
    vmRace.startGeneration(saveToLocalOutput: false);
    await prepStartedA.future;
    vmRace.stopGeneration();
    expect(vmRace.isBusyPreparingOrSingle, isFalse);

    vmRace.startGeneration(saveToLocalOutput: false);
    expect(vmRace.isBusyPreparingOrSingle, isTrue);
    await prepStartedB.future;

    // Resolve stale Run A late with an error -> MUST NOT clear Run B's lock or leak error.
    prepGateA.completeError(StateError('stale A error'));
    await tester.pump();
    await tester.pump();
    expect(vmRace.isBusyPreparingOrSingle, isTrue);
    expect(vmRace.lastStartPreparationError, isNull);
    expect(vmRace.commandList, isEmpty);
    expect(captured, isEmpty);

    // 3rd start attempt while Run B still owns prep lock MUST be ignored.
    vmRace.startGeneration(saveToLocalOutput: false);
    expect(racePrepCalls, 2);

    prepGateB.complete(splitBatchB);
    for (var i = 0;
        i < 500 &&
            (vmRace.isBusyPreparingOrSingle ||
                vmRace.commandStatus.isGenerationActive.value ||
                (vmRace.currentCommand?.isExecuting.value ?? false));
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(captured, hasLength(splitBatchB.tileCount));
    await tester.pump(const Duration(seconds: 15));
  });

  testWidgets(
      'MEDIUM-02: switching primary account from confirmed Opus A to uncached B clears shared subscription state under delayed and failed fetches',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5'
      ..sizes = const [GenerationSize(width: 832, height: 1216)]
      ..steps = 28
      ..nSamples = 1;
    config.settings
      ..debugApiEnabled = false
      ..updatePrimaryApiKey('pst-a')
      ..apiTokens.first.allowFree = true
      ..apiTokens.first.allowPoints = false;

    final fetchBEntered = Completer<void>();
    final fetchBGate = Completer<SubscriptionInfo?>();
    final vm = GenerationPageViewmodel(
      apiService:
          _FakeApiService(ApiResponse(status: '200', data: Uint8List(0))),
      accountService: _ScriptedAccountService((token) async {
        if (token == 'pst-a') {
          return SubscriptionInfo(
            anlas: 500,
            tier: 3,
            active: true,
            usage: OpusUsage(
              percent: 10,
              isNegative: false,
              secondsPerPercent: 60,
              observedAt: DateTime.now(),
            ),
          );
        }
        if (token == 'pst-b') {
          if (!fetchBEntered.isCompleted) fetchBEntered.complete();
          return fetchBGate.future;
        }
        if (token == 'pst-b2') {
          throw StateError('subscription endpoint failed');
        }
        return null;
      }),
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm.dispose);

    await vm.refreshSubscriptionSnapshot();
    expect(vm.estimateCurrentGenerationCostForToken('pst-a'), 0);
    expect(vm.isTokenEligibleForCurrentGeneration('pst-a'), isTrue);
    expect(config.settings.subscriptionTier, 3);
    expect(config.settings.subscriptionActive, isTrue);

    // Switch primary to uncached Account B: even BEFORE refresh begins, owner mismatch prevents inheriting A!
    config.settings
      ..updatePrimaryApiKey('pst-b')
      ..apiTokens.first.allowFree = true
      ..apiTokens.first.allowPoints = false;
    expect(vm.estimateCurrentGenerationCostForToken('pst-b'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b'), isFalse);
    config.paramConfig.model = 'nai-diffusion-4-5-curated';
    expect(vm.estimateCurrentGenerationCostForToken('pst-b'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b'), isFalse);
    config.paramConfig.model = 'nai-diffusion-5';

    // Delayed fetch in flight: shared settings cleared, V5 & V4.5 stay conservative.
    final pendingRefresh = vm.refreshSubscriptionSnapshot();
    await fetchBEntered.future;
    expect(config.settings.subscriptionTier, 0);
    expect(config.settings.subscriptionActive, isFalse);
    expect(config.settings.subscriptionStatusKnown, isFalse);
    expect(config.settings.opusUsageAvailable, isNull);
    expect(vm.estimateCurrentGenerationCostForToken('pst-b'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b'), isFalse);
    config.paramConfig.model = 'nai-diffusion-4-5-curated';
    expect(vm.estimateCurrentGenerationCostForToken('pst-b'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b'), isFalse);
    config.paramConfig.model = 'nai-diffusion-5';

    // Failed fetch returning null: shared state stays cleared & conservative.
    fetchBGate.complete(null);
    await pendingRefresh;
    expect(config.settings.subscriptionTier, 0);
    expect(config.settings.subscriptionActive, isFalse);
    expect(config.settings.subscriptionStatusKnown, isFalse);
    expect(config.settings.opusUsageAvailable, isNull);
    expect(vm.estimateCurrentGenerationCostForToken('pst-b'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b'), isFalse);

    // Failed fetch throwing exception: still cleared & conservative on V5 and V4.5.
    config.settings
      ..updatePrimaryApiKey('pst-b2')
      ..apiTokens.first.allowFree = true
      ..apiTokens.first.allowPoints = false;
    await vm.refreshSubscriptionSnapshot();
    expect(config.settings.subscriptionTier, 0);
    expect(config.settings.subscriptionActive, isFalse);
    expect(config.settings.subscriptionStatusKnown, isFalse);
    expect(config.settings.opusUsageAvailable, isNull);
    expect(vm.estimateCurrentGenerationCostForToken('pst-b2'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b2'), isFalse);
    config.paramConfig.model = 'nai-diffusion-4-5-curated';
    expect(vm.estimateCurrentGenerationCostForToken('pst-b2'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-b2'), isFalse);
  });

  testWidgets(
      'MEDIUM-02: same token switching apiBaseUrl invalidates cache and rejects delayed old-endpoint snapshot',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5'
      ..sizes = const [GenerationSize(width: 832, height: 1216)]
      ..steps = 28
      ..nSamples = 1;
    config.settings
      ..debugApiEnabled = false
      ..updatePrimaryApiKey('pst-same')
      ..apiTokens.first.allowFree = true
      ..apiTokens.first.allowPoints = false
      ..apiTokens.first.apiBaseUrl = AccountService.officialApiBaseUrl;

    final delayedOldEntered = Completer<void>();
    final delayedOldGate = Completer<SubscriptionInfo?>();
    final vm = GenerationPageViewmodel(
      apiService:
          _FakeApiService(ApiResponse(status: '200', data: Uint8List(0))),
      accountService: _ScriptedAccountService(
        (_) async => null,
        onFetchWithBase: (token, apiBaseUrl) async {
          if (apiBaseUrl == AccountService.officialApiBaseUrl) {
            return SubscriptionInfo(
              anlas: 500,
              tier: 3,
              active: true,
              usage: OpusUsage(
                percent: 10,
                isNegative: false,
                secondsPerPercent: 60,
                observedAt: DateTime.now(),
              ),
            );
          }
          if (apiBaseUrl == 'https://old.example.com') {
            if (!delayedOldEntered.isCompleted) delayedOldEntered.complete();
            return delayedOldGate.future;
          }
          return null;
        },
      ),
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm.dispose);

    // 1. Official endpoint confirms Opus -> free on V5 and V4.5.
    await vm.refreshSubscriptionSnapshot();
    expect(vm.estimateCurrentGenerationCostForToken('pst-same'), 0);
    expect(vm.isTokenEligibleForCurrentGeneration('pst-same'), isTrue);

    // 2. Switch same token to a different apiBaseUrl -> old endpoint cache MUST NOT hit!
    config.settings.apiTokens.first.apiBaseUrl = 'https://relay.example.com';
    expect(
        vm.estimateCurrentGenerationCostForToken('pst-same'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-same'), isFalse);
    config.paramConfig.model = 'nai-diffusion-4-5-curated';
    expect(
        vm.estimateCurrentGenerationCostForToken('pst-same'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-same'), isFalse);
    config.paramConfig.model = 'nai-diffusion-5';

    // 3. Delayed response from old endpoint arriving after switching to new endpoint MUST NOT leak!
    config.settings.apiTokens.first.apiBaseUrl = 'https://old.example.com';
    final pendingOld = vm.refreshSubscriptionSnapshot();
    await delayedOldEntered.future;

    config.settings.apiTokens.first.apiBaseUrl = 'https://new.example.com';
    delayedOldGate.complete(
      SubscriptionInfo(
        anlas: 500,
        tier: 3,
        active: true,
        usage: OpusUsage(
          percent: 10,
          isNegative: false,
          secondsPerPercent: 60,
          observedAt: DateTime.now(),
        ),
      ),
    );
    await pendingOld;

    expect(config.settings.subscriptionTier, 0);
    expect(config.settings.subscriptionActive, isFalse);
    expect(config.settings.subscriptionStatusKnown, isFalse);
    expect(config.settings.opusUsageAvailable, isNull);
    expect(
        vm.estimateCurrentGenerationCostForToken('pst-same'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-same'), isFalse);
    config.paramConfig.model = 'nai-diffusion-4-5-curated';
    expect(
        vm.estimateCurrentGenerationCostForToken('pst-same'), greaterThan(0));
    expect(vm.isTokenEligibleForCurrentGeneration('pst-same'), isFalse);
  });

  testWidgets(
      'MEDIUM-02: same token switching apiBaseUrl isolates historical balances and pins settlement retries to original endpoint',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-4-5-curated'
      ..sizes = const [GenerationSize(width: 832, height: 1216)]
      ..steps = 28
      ..nSamples = 2;
    config.settings
      ..debugApiEnabled = false
      ..apiKey = ''
      ..apiTokens = [];

    final imgBytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 8, height: 8, numChannels: 3)),
    );
    final respZip = directorResponseZip([imgBytes]);
    final capturedRequests = <ApiRequest>[];
    final settlementUrls = <String>[];
    var oldSettlePolls = 0;
    final poll2Completed = Completer<void>();

    final vm = GenerationPageViewmodel(
      apiService: _CapturingFakeApiService(
        ApiResponse(status: '200', data: respZip),
        capturedRequests,
      ),
      accountService: _ScriptedAccountService(
        (_) async => null,
        onFetchWithBase: (token, apiBaseUrl) async {
          if (token == 'pst-same' &&
              apiBaseUrl == AccountService.officialApiBaseUrl) {
            return const SubscriptionInfo(anlas: 0, tier: 0, active: false);
          }
          if (token == 'pst-backup') {
            return const SubscriptionInfo(anlas: 200, tier: 0, active: false);
          }
          if (token == 'pst-same' &&
              apiBaseUrl == 'https://old-settle.example.com') {
            if (capturedRequests.isEmpty) {
              return const SubscriptionInfo(anlas: 100, tier: 0, active: false);
            }
            settlementUrls.add(apiBaseUrl);
            oldSettlePolls++;
            if (oldSettlePolls == 1) {
              // Mid-retry switch to new endpoint BEFORE poll #2!
              config.settings.apiTokens.first.apiBaseUrl =
                  'https://new-settle.example.com';
              return const SubscriptionInfo(anlas: 100, tier: 0, active: false);
            }
            if (!poll2Completed.isCompleted) poll2Completed.complete();
            return const SubscriptionInfo(anlas: 70, tier: 0, active: false);
          }
          if (token == 'pst-same' &&
              apiBaseUrl == 'https://new-settle.example.com') {
            settlementUrls.add(apiBaseUrl);
            return const SubscriptionInfo(anlas: 999, tier: 3, active: true);
          }
          return null;
        },
      ),
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm.dispose);

    // 1. Endpoint A caches balance == 0 for 'pst-same' and balance == 200 for 'pst-backup'.
    config.settings
      ..parallelApiEnabled = true
      ..apiKey = 'pst-same'
      ..apiTokens = [
        ApiTokenConfig(
          label: 'SamePrimary',
          token: 'pst-same',
          isPrimary: true,
          allowFree: false,
          allowPoints: true,
          apiBaseUrl: AccountService.officialApiBaseUrl,
        ),
        ApiTokenConfig(
          label: 'BackupPaid',
          token: 'pst-backup',
          allowFree: false,
          allowPoints: true,
          apiBaseUrl: AccountService.officialApiBaseUrl,
        ),
      ];
    await vm.refreshSubscriptionSnapshot();
    expect(vm.lastAnlasBalances['pst-same'], 0);

    // 2. Switch 'pst-same' to relay endpoint: old 0 balance MUST NOT leak or cause 'pst-backup' to win!
    config.settings.apiTokens.first.apiBaseUrl = 'https://relay.example.com';
    config.settings.apiTokens.last.apiBaseUrl = 'https://relay.example.com';
    vm.seedSubscriptionSnapshotForTesting(
      'pst-backup',
      const SubscriptionInfo(anlas: 200, tier: 0, active: false),
    );
    expect(vm.lastAnlasBalances['pst-same'], isNull);

    vm.runSingleGeneration();
    for (var i = 0; i < 100 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(capturedRequests, hasLength(2));
    expect(
      capturedRequests.map((r) => r.headers['authorization']).toSet(),
      {'Bearer pst-same', 'Bearer pst-backup'},
    );
    await tester.pump(const Duration(seconds: 15));

    // 3. Pin settled subscription retries to original endpoint even when apiBaseUrl changes mid-retry!
    capturedRequests.clear();
    config.settings.apiTokens = [
      ApiTokenConfig(
        label: 'SameSettle',
        token: 'pst-same',
        isPrimary: true,
        allowFree: false,
        allowPoints: true,
        apiBaseUrl: 'https://old-settle.example.com',
      ),
    ];
    await vm.refreshSubscriptionSnapshot();
    expect(vm.lastAnlasBalances['pst-same'], 100);
    vm.runSingleGeneration();
    for (var i = 0; i < 200 && !poll2Completed.isCompleted; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(poll2Completed.isCompleted, isTrue);
    expect(oldSettlePolls, 2);
    expect(
      settlementUrls,
      everyElement('https://old-settle.example.com'),
    );
    // New endpoint keeps isolated balance (null) and conservative pricing (> 0).
    expect(vm.lastAnlasBalances['pst-same'], isNull);
    expect(
      vm.estimateCurrentGenerationCostForToken('pst-same'),
      greaterThan(0),
    );
    // Switching back to old endpoint finds the settled balance 70 written cleanly there.
    config.settings.apiTokens.first.apiBaseUrl =
        'https://old-settle.example.com';
    expect(vm.lastAnlasBalances['pst-same'], 70);
    await tester.pump(const Duration(seconds: 15));
  });

  testWidgets(
      'MEDIUM-02: switching apiBaseUrl before first settlement poll pins endpoint identity end-to-end and blocks cross-endpoint subtraction',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-4-5-curated'
      ..sizes = const [GenerationSize(width: 832, height: 1216)]
      ..steps = 28
      ..nSamples = 1;
    final imgBytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 8, height: 8, numChannels: 3)),
    );
    final respZip = directorResponseZip([imgBytes]);

    // 1. Single generation: switch BEFORE first settlement poll.
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings
      ..debugApiEnabled = false
      ..parallelApiEnabled = true
      ..apiKey = 'pst-s1'
      ..apiTokens = [
        ApiTokenConfig(
          label: 'Single1',
          token: 'pst-s1',
          isPrimary: true,
          allowFree: false,
          allowPoints: true,
          apiBaseUrl: 'https://old-single.example.com',
        ),
      ];
    var singleRequestSent = false;
    final singleGenerateEndpoints = <String>[];
    final singleSettlementUrls = <String>[];
    final singleSettled = Completer<void>();
    final vm1 = GenerationPageViewmodel(
      apiService: _ScriptedSplitApiService((request) async {
        singleGenerateEndpoints.add(request.endpoint);
        singleRequestSent = true;
        config.settings.apiTokens.first.apiBaseUrl =
            'https://new-single.example.com';
        return ApiResponse(status: '200', data: respZip);
      }),
      accountService: _ScriptedAccountService(
        (_) async => null,
        onFetchWithBase: (token, apiBaseUrl) async {
          if (token != 'pst-s1') return null;
          if (!singleRequestSent) {
            return const SubscriptionInfo(anlas: 100, tier: 0, active: false);
          }
          singleSettlementUrls.add(apiBaseUrl);
          if (!singleSettled.isCompleted) singleSettled.complete();
          if (apiBaseUrl == 'https://old-single.example.com') {
            return const SubscriptionInfo(anlas: 80, tier: 0, active: false);
          }
          return const SubscriptionInfo(anlas: 999, tier: 0, active: false);
        },
      ),
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm1.dispose);
    await vm1.refreshSubscriptionSnapshot();
    vm1.runSingleGeneration();
    for (var i = 0; i < 100 && !singleSettled.isCompleted; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 50));
    expect(singleRequestSent, isTrue);
    expect(
      singleGenerateEndpoints,
      [startsWith('https://old-single.example.com')],
    );
    expect(singleSettled.isCompleted, isTrue);
    expect(singleSettlementUrls, ['https://old-single.example.com']);
    expect(vm1.currentCommand!.value.anlasCost, 20);
    expect(vm1.currentCommand!.value.anlasCostIsEstimated, isFalse);
    expect(vm1.currentCommand!.value.anlasRemaining, 80);
    expect(vm1.lastAnlasBalances['pst-s1'], isNull);
    config.settings.apiTokens.first.apiBaseUrl =
        'https://old-single.example.com';
    expect(vm1.lastAnlasBalances['pst-s1'], 80);
    await tester.pump(const Duration(seconds: 5));

    // 2. Batch generation (generationCount = 1): switch BEFORE _finalizeBatchToken.
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings
      ..debugApiEnabled = false
      ..parallelApiEnabled = true
      ..apiKey = 'pst-b1'
      ..apiTokens = [
        ApiTokenConfig(
          label: 'Batch1',
          token: 'pst-b1',
          isPrimary: true,
          allowFree: false,
          allowPoints: true,
          apiBaseUrl: 'https://old-batch.example.com',
        ),
      ];
    var batch1RequestSent = false;
    final batch1GenerateEndpoints = <String>[];
    final batch1AccountUrls = <String>[];
    final batch1Settled = Completer<void>();
    final vm2 = GenerationPageViewmodel(
      apiService: _ScriptedSplitApiService((request) async {
        batch1GenerateEndpoints.add(request.endpoint);
        batch1RequestSent = true;
        config.settings.apiTokens.first.apiBaseUrl =
            'https://new-batch.example.com';
        return ApiResponse(status: '200', data: respZip);
      }),
      accountService: _ScriptedAccountService(
        (_) async => null,
        onFetchWithBase: (token, apiBaseUrl) async {
          if (token != 'pst-b1') return null;
          batch1AccountUrls.add(apiBaseUrl);
          if (!batch1RequestSent) {
            return const SubscriptionInfo(anlas: 100, tier: 0, active: false);
          }
          if (!batch1Settled.isCompleted) batch1Settled.complete();
          if (apiBaseUrl == 'https://old-batch.example.com') {
            return const SubscriptionInfo(anlas: 80, tier: 0, active: false);
          }
          return const SubscriptionInfo(anlas: 999, tier: 0, active: false);
        },
      ),
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm2.dispose);
    await vm2.refreshSubscriptionSnapshot();
    vm2.startGeneration();
    for (var i = 0; i < 100 && !batch1Settled.isCompleted; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      batch1GenerateEndpoints,
      [startsWith('https://old-batch.example.com')],
    );
    expect(batch1Settled.isCompleted, isTrue);
    expect(
      batch1AccountUrls.where((u) => u == 'https://new-batch.example.com'),
      isEmpty,
    );
    expect(batch1AccountUrls, everyElement('https://old-batch.example.com'));
    final batch1Card = vm2.commandList.last.value;
    expect(batch1Card.anlasCost, 20);
    expect(batch1Card.anlasCostIsEstimated, isFalse);
    expect(batch1Card.anlasRemaining, 80);
    expect(vm2.lastAnlasBalances['pst-b1'], isNull);
    config.settings.apiTokens.first.apiBaseUrl =
        'https://old-batch.example.com';
    expect(vm2.lastAnlasBalances['pst-b1'], 80);
    await tester.pump(const Duration(seconds: 5));

    // 3. Mid-batch multi-endpoint switch (generationCount = 2): refuse cross-endpoint subtraction.
    config
      ..generationCount = 2
      ..generationIntervalSec = 0;
    config.settings
      ..debugApiEnabled = false
      ..parallelApiEnabled = true
      ..apiKey = 'pst-m2'
      ..apiTokens = [
        ApiTokenConfig(
          label: 'Multi2',
          token: 'pst-m2',
          isPrimary: true,
          allowFree: false,
          allowPoints: true,
          apiBaseUrl: 'https://batch-a.example.com',
        ),
      ];
    var multiRequestsSent = 0;
    final multiEndpoints = <String>[];
    final multiAccountUrls = <String>[];
    final multiSettled = Completer<void>();
    final vm3 = GenerationPageViewmodel(
      apiService: _ScriptedSplitApiService((request) async {
        multiRequestsSent++;
        multiEndpoints.add(request.endpoint);
        if (multiRequestsSent == 1) {
          config.settings.apiTokens.first.apiBaseUrl =
              'https://batch-b.example.com';
        }
        return ApiResponse(status: '200', data: respZip);
      }),
      accountService: _ScriptedAccountService(
        (_) async => null,
        onFetchWithBase: (token, apiBaseUrl) async {
          if (token != 'pst-m2') return null;
          multiAccountUrls.add(apiBaseUrl);
          if (multiRequestsSent < 2) {
            return const SubscriptionInfo(anlas: 100, tier: 0, active: false);
          }
          if (!multiSettled.isCompleted) multiSettled.complete();
          return const SubscriptionInfo(anlas: 60, tier: 0, active: false);
        },
      ),
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm3.dispose);
    await vm3.refreshSubscriptionSnapshot();
    vm3.startGeneration();
    for (var i = 0; i < 100 && !multiSettled.isCompleted; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 50));
    expect(multiSettled.isCompleted, isTrue);
    expect(multiEndpoints, [
      startsWith('https://batch-a.example.com'),
      startsWith('https://batch-b.example.com'),
    ]);
    expect(
      multiAccountUrls.where((u) => u == 'https://batch-b.example.com'),
      isEmpty,
    );
    final lastCard = vm3.commandList.last.value;
    expect(lastCard.anlasCostIsEstimated, isTrue);
    expect(lastCard.batchAnlasCost, isNull);
    expect(lastCard.anlasRemaining, isNull);
    expect(vm3.lastAnlasBalances['pst-m2'], isNull);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'MEDIUM-02: V5 mixed-endpoint batch isolates mid-batch and final Opus usage settlement per request endpoint',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..sizes = const [GenerationSize(width: 832, height: 1216)]
      ..steps = 28
      ..nSamples = 1;
    config
      ..generationCount = 7
      ..generationIntervalSec = 0;
    config.settings
      ..debugApiEnabled = false
      ..parallelApiEnabled = true
      ..apiKey = 'pst-v5'
      ..apiTokens = [
        ApiTokenConfig(
          label: 'V5Mixed',
          token: 'pst-v5',
          isPrimary: true,
          allowFree: true,
          allowPoints: true,
          apiBaseUrl: 'https://v5-a.example.com',
        ),
      ];

    final imgBytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 8, height: 8, numChannels: 3)),
    );
    final respZip = directorResponseZip([imgBytes]);
    final observedAt = DateTime.now();
    var v5Started = false;
    var v5RequestsSent = 0;
    var midBatchRefreshed = false;
    final v5Endpoints = <String>[];
    final v5AccountUrls = <String>[];
    final v5Finalized = Completer<void>();

    final vm = GenerationPageViewmodel(
      apiService: _ScriptedSplitApiService((request) async {
        v5RequestsSent++;
        v5Endpoints.add(request.endpoint);
        if (v5RequestsSent == 3) {
          config.settings.apiTokens.first.apiBaseUrl =
              'https://v5-b.example.com';
        } else if (v5RequestsSent == 5) {
          config.settings.apiTokens.first.apiBaseUrl =
              'https://v5-a.example.com';
        } else if (v5RequestsSent == 6) {
          config.settings.apiTokens.first.apiBaseUrl =
              'https://v5-b.example.com';
        }
        return ApiResponse(status: '200', data: respZip);
      }),
      accountService: _ScriptedAccountService(
        (_) async => null,
        onFetchWithBase: (token, apiBaseUrl) async {
          if (token != 'pst-v5') return null;
          if (!v5Started) {
            return SubscriptionInfo(
              anlas: 100,
              tier: 3,
              active: true,
              usage: OpusUsage(
                percent: 90.0,
                isNegative: false,
                secondsPerPercent: 6048,
                observedAt: observedAt,
              ),
            );
          }
          v5AccountUrls.add(apiBaseUrl);
          if (v5RequestsSent < 5) {
            return SubscriptionInfo(
              anlas: 100,
              tier: 3,
              active: true,
              usage: OpusUsage(
                percent: 90.0,
                isNegative: false,
                secondsPerPercent: 6048,
                observedAt: observedAt,
              ),
            );
          }
          if (!midBatchRefreshed) {
            midBatchRefreshed = true;
            return SubscriptionInfo(
              anlas: 90,
              tier: 3,
              active: true,
              usage: OpusUsage(
                percent: 75.0,
                isNegative: false,
                secondsPerPercent: 6048,
                observedAt: observedAt,
              ),
            );
          }
          if (!v5Finalized.isCompleted) v5Finalized.complete();
          return SubscriptionInfo(
            anlas: 85,
            tier: 3,
            active: true,
            usage: OpusUsage(
              percent: 60.0,
              isNegative: false,
              secondsPerPercent: 6048,
              observedAt: observedAt,
            ),
          );
        },
      ),
      fileService: _RecordingFileService(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(vm.dispose);

    await vm.refreshSubscriptionSnapshot();
    v5Started = true;
    vm.startGeneration();
    for (var i = 0; i < 150 && !v5Finalized.isCompleted; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 50));

    expect(v5Finalized.isCompleted, isTrue);
    expect(midBatchRefreshed, isTrue);
    expect(v5Endpoints, [
      startsWith('https://v5-a.example.com'),
      startsWith('https://v5-a.example.com'),
      startsWith('https://v5-a.example.com'),
      startsWith('https://v5-b.example.com'),
      startsWith('https://v5-b.example.com'),
      startsWith('https://v5-a.example.com'),
      startsWith('https://v5-b.example.com'),
    ]);
    expect(
      v5AccountUrls.where((u) => u == 'https://v5-b.example.com'),
      isEmpty,
    );
    expect(v5AccountUrls, everyElement('https://v5-a.example.com'));
    expect(vm.commandList, hasLength(7));

    // Cards 0, 1, 2 (v5-a): settled at 5-result mid-batch refresh (75.0%).
    for (final idx in [0, 1, 2]) {
      final card = vm.commandList[idx].value;
      expect(card.opusUsage?.percent, closeTo(75.0, 0.01));
      expect(card.opusUsageIsEstimated, isFalse);
      expect(card.opusUsageSettling, isFalse);
    }
    // Cards 3, 4 (v5-b): must NOT receive v5-a's mid-batch Opus usage or preview.
    for (final idx in [3, 4]) {
      final card = vm.commandList[idx].value;
      expect(card.opusUsage, isNull);
      expect(card.opusUsageIsEstimated, isTrue);
      expect(card.opusUsageSettling, isFalse);
    }
    // Card 5 (v5-a): settled at finalization (60.0%) despite fetchData flipping to v5-b.
    final card5 = vm.commandList[5].value;
    expect(card5.opusUsage?.percent, closeTo(60.0, 0.01));
    expect(card5.opusUsageIsEstimated, isFalse);
    expect(card5.opusUsageSettling, isFalse);
    // Card 6 (v5-b): must NOT receive v5-a's final Opus usage, batch cost, or remaining Anlas.
    final card6 = vm.commandList[6].value;
    expect(card6.opusUsage, isNull);
    expect(card6.opusUsageIsEstimated, isTrue);
    expect(card6.opusUsageSettling, isFalse);
    expect(card6.batchAnlasCost, isNull);
    expect(card6.anlasCostIsEstimated, isTrue);
    expect(card6.anlasRemaining, isNull);
    expect(vm.lastAnlasBalances['pst-v5'], isNull);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'split-request groups enforce n_samples=1 on official NovelAI, dispatch pipelined without barriers, and lock contiguous group slot order',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig = PromptConfig(
      selectionMethod: 'single_sequential',
      strs: ['group_one_prompt', 'group_two_prompt'],
      prompts: [],
    );
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..nSamples = 4
      ..randomSeed = false
      ..seed = 100;
    config
      ..generationCount = 2
      ..generationIntervalSec = 0;
    config.settings
      ..updatePrimaryApiKey('pst-official-pipeline')
      ..parallelApiEnabled = true
      ..debugApiEnabled = false;
    config.settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'Official',
        token: 'pst-official-pipeline',
        isPrimary: true,
        enabled: true,
        apiBaseUrl: 'https://image.novelai.net',
        concurrency: 4,
      ));

    final samplePng = Uint8List.fromList(
      img.encodePng(img.Image(width: 16, height: 16, numChannels: 3)),
    );
    final respZip = directorResponseZip([samplePng]);
    final gates = <String, Completer<ApiResponse>>{};
    final sentRequests = <ApiRequest>[];

    final vm = GenerationPageViewmodel(
      apiService: _ScriptedSplitApiService((request) {
        sentRequests.add(request);
        final params = request.payload['parameters'] as Map<String, dynamic>;
        final key = '${request.payload['input']}#${params['seed']}';
        final gate = Completer<ApiResponse>();
        gates[key] = gate;
        return gate.future;
      }),
      accountService: _ScriptedAccountService(
        (_) async => const SubscriptionInfo(anlas: 500, tier: 3, active: true),
        onFetchWithBase: (_, __) async =>
            const SubscriptionInfo(anlas: 500, tier: 3, active: true),
      ),
      fileService: _RecordingFileService(),
    );
    addTearDown(vm.dispose);

    vm.startGeneration();
    for (var i = 0; i < 40 && sentRequests.length < 4; i++) {
      await tester.pump(const Duration(milliseconds: 2));
    }

    // Group 1 dispatched 4 concurrent requests, each pinned to n_samples=1.
    expect(sentRequests, hasLength(4));
    expect(vm.commandList, hasLength(4));
    for (final req in sentRequests) {
      final params = req.payload['parameters'] as Map<String, dynamic>;
      expect(params['n_samples'], 1);
      expect(req.payload['input'], 'group_one_prompt');
    }
    expect(
      sentRequests
          .map((r) => (r.payload['parameters'] as Map)['seed'] as int)
          .toList()
        ..sort(),
      [100, 101, 102, 103],
    );

    // Finish ONLY (Group 1, seed=100) while 101..103 remain blocked.
    // Pipelined scheduling must immediately start the 5th image (Group 2, seed=100).
    gates['group_one_prompt#100']!
        .complete(ApiResponse(status: '200', data: respZip));
    for (var i = 0; i < 40 && sentRequests.length < 5; i++) {
      await tester.pump(const Duration(milliseconds: 2));
    }
    expect(sentRequests, hasLength(5));
    expect(sentRequests[4].payload['input'], 'group_two_prompt');
    expect((sentRequests[4].payload['parameters'] as Map)['seed'], 100);
    // Group 2 pre-reserved all 4 slots; 3 unclaimed Group 2 slots show Queued.
    expect(vm.commandList, hasLength(8));
    expect(
      vm.commandList.where(vm.commandStatus.isQueued),
      hasLength(3),
    );
    expect(vm.commandStatus.currentGenerationCount, 0);

    // Complete remaining Group 2, then remaining Group 1 in reverse order.
    // Group 1 image cards still blocked: free workers take remaining Group 2 slots?
    // Actually only 1 worker is free so wait sequentially on Group 2 slots cleanly:
    Future<void> drainPendingGates(Iterable<String> keys) async {
      for (final key in keys) {
        for (var i = 0; i < 40 && !gates.containsKey(key); i++) {
          await tester.pump(const Duration(milliseconds: 2));
        }
        gates[key]!.complete(ApiResponse(status: '200', data: respZip));
        await tester.pump(const Duration(milliseconds: 2));
      }
    }

    await drainPendingGates([
      'group_two_prompt#100',
      'group_two_prompt#101',
      'group_two_prompt#102',
      'group_two_prompt#103',
    ]);
    for (var i = 0;
        i < 40 && vm.commandStatus.currentGenerationCount < 1;
        i++) {
      await tester.pump(const Duration(milliseconds: 2));
    }
    expect(vm.commandStatus.currentGenerationCount, 1);

    await drainPendingGates([
      'group_one_prompt#103',
      'group_one_prompt#102',
      'group_one_prompt#101',
    ]);
    for (var i = 0; i < 60 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 2));
    }

    expect(sentRequests, hasLength(8));
    expect(vm.commandStatus.currentGenerationCount, 2);
    final orderedSlots = vm.commandList.reversed
        .map((c) => (
              input: c.value.additionalInfo['input'],
              seed: c.value.additionalInfo['seed'],
            ))
        .toList();
    expect(orderedSlots, [
      (input: 'group_two_prompt', seed: 100),
      (input: 'group_two_prompt', seed: 101),
      (input: 'group_two_prompt', seed: 102),
      (input: 'group_two_prompt', seed: 103),
      (input: 'group_one_prompt', seed: 100),
      (input: 'group_one_prompt', seed: 101),
      (input: 'group_one_prompt', seed: 102),
      (input: 'group_one_prompt', seed: 103),
    ]);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'single-concurrency split-request groups honor generationIntervalSec, render queued slots in UI cards, and stop cleans unstarted queued cards',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig = PromptConfig(
      selectionMethod: 'single_sequential',
      strs: ['seq_one', 'seq_two'],
      prompts: [],
    );
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..nSamples = 3
      ..randomSeed = false
      ..seed = 500;
    config
      ..generationCount = 2
      ..generationIntervalSec = 2;
    config.settings
      ..updatePrimaryApiKey('pst-single-seq')
      ..parallelApiEnabled = false
      ..debugApiEnabled = false;
    config.settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'Single',
        token: 'pst-single-seq',
        isPrimary: true,
        enabled: true,
        apiBaseUrl: 'https://image.novelai.net',
        concurrency: 1,
      ));

    final samplePng = Uint8List.fromList(
      img.encodePng(img.Image(width: 16, height: 16, numChannels: 3)),
    );
    final respZip = directorResponseZip([samplePng]);
    final gates = <Completer<ApiResponse>>[];
    final sent = <ApiRequest>[];

    final vm = GenerationPageViewmodel(
      apiService: _ScriptedSplitApiService((request) {
        sent.add(request);
        final c = Completer<ApiResponse>();
        gates.add(c);
        return c.future;
      }),
      accountService: _ScriptedAccountService(
        (_) async => const SubscriptionInfo(anlas: 500, tier: 3, active: true),
        onFetchWithBase: (_, __) async =>
            const SubscriptionInfo(anlas: 500, tier: 3, active: true),
      ),
      fileService: _RecordingFileService(),
    );
    addTearDown(vm.dispose);

    vm.startGeneration();
    for (var i = 0; i < 20 && sent.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 2));
    }
    expect(sent, hasLength(1));
    expect(vm.commandList, hasLength(3));
    final queuedCard = vm.commandList.reversed.toList()[1];
    expect(vm.commandStatus.isQueued(queuedCard), isTrue);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 240,
          height: 240,
          child: ClassicInfoCard(command: queuedCard),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byIcon(Icons.schedule_outlined), findsOneWidget);
    expect(find.text('Queued 1/2 · #2 ...'), findsOneWidget);
    expect(
      vm.commandStatus.requestingLabel(
        vm.commandList.reversed.first,
        configuredTotal: 2,
      ),
      'Requesting 1/2 · #1 ...',
    );

    gates.single.complete(ApiResponse(status: '200', data: respZip));
    await tester.pump();
    // Before the 2-second interval elapses, 2nd variant must wait.
    await tester.pump(const Duration(milliseconds: 500));
    expect(sent, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    expect(sent, hasLength(2));

    // Complete remaining 4 variants across 2-second intervals.
    for (var idx = 1; idx < 6; idx++) {
      for (var i = 0; i < 20 && gates.length <= idx; i++) {
        await tester.pump(const Duration(seconds: 2));
      }
      gates[idx].complete(ApiResponse(status: '200', data: respZip));
      await tester.pump(const Duration(milliseconds: 5));
      if (idx < 5) {
        await tester.pump(const Duration(seconds: 2));
      }
    }
    for (var i = 0; i < 20 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 5));
    }
    expect(sent, hasLength(6));
    expect(vm.commandStatus.currentGenerationCount, 2);

    // Mid-group stop test: 2 concurrent workers on nSamples=4 -> stop cancels 2 unstarted queued slots.
    config.paramConfig.nSamples = 4;
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings.apiTokens.single.concurrency = 2;
    sent.clear();
    gates.clear();

    vm.startGeneration();
    for (var i = 0; i < 20 && sent.length < 2; i++) {
      await tester.pump(const Duration(milliseconds: 2));
    }
    expect(sent, hasLength(2));
    final cardsAfterStart = vm.commandList.length;
    expect(vm.commandList.where(vm.commandStatus.isQueued), hasLength(2));

    vm.stopGeneration();
    await tester.pump();
    expect(vm.commandStatus.isQueued(queuedCard), isFalse);
    expect(vm.commandList.where(vm.commandStatus.isQueued), isEmpty);
    expect(vm.commandList, hasLength(cardsAfterStart - 2));

    gates[0].complete(ApiResponse(status: '200', data: respZip));
    gates[1].complete(ApiResponse(status: '200', data: respZip));
    for (var i = 0; i < 20 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 5));
    }
    expect(vm.commandStatus.isGenerationActive.value, isFalse);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'split-request retries failed variant in-place, enforces uint32 wrap, supports single-shot runSingleGeneration, and respects Opus allowFree=true allowPoints=false & PR billing',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-5-full'
      ..steps = 28
      ..sizes = const [GenerationSize(width: 832, height: 1216)]
      ..nSamples = 4
      ..randomSeed = false
      ..seed = 0xFFFFFFFE;
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.settings
      ..updatePrimaryApiKey('pst-opus-free')
      ..parallelApiEnabled = true
      ..debugApiEnabled = false
      ..subscriptionTier = 3
      ..subscriptionActive = true
      ..subscriptionStatusKnown = true;
    config.settings.apiTokens
      ..clear()
      ..add(ApiTokenConfig(
        label: 'OpusFreeOnly',
        token: 'pst-opus-free',
        isPrimary: true,
        enabled: true,
        allowFree: true,
        allowPoints: false,
        apiBaseUrl: 'https://image.novelai.net',
        concurrency: 4,
      ));

    final samplePng = Uint8List.fromList(
      img.encodePng(img.Image(width: 16, height: 16, numChannels: 3)),
    );
    final respZip = directorResponseZip([samplePng]);
    final seedAttempts = <int, int>{};

    final vm = GenerationPageViewmodel(
      apiService: _ScriptedSplitApiService((request) async {
        final params = request.payload['parameters'] as Map<String, dynamic>;
        final seed = params['seed'] as int;
        final attempt = (seedAttempts[seed] ?? 0) + 1;
        seedAttempts[seed] = attempt;
        if (seed == 0xFFFFFFFF && attempt == 1) {
          return ApiResponse(
            status: '500',
            data: Uint8List.fromList(utf8.encode('transient')),
          );
        }
        return ApiResponse(status: '200', data: respZip);
      }),
      accountService: _ScriptedAccountService(
        (_) async => SubscriptionInfo(
          anlas: 0,
          tier: 3,
          active: true,
          usage: OpusUsage(
            percent: 100,
            isNegative: false,
            secondsPerPercent: 6048,
            observedAt: DateTime.now(),
          ),
        ),
        onFetchWithBase: (_, __) async => SubscriptionInfo(
          anlas: 0,
          tier: 3,
          active: true,
          usage: OpusUsage(
            percent: 100,
            isNegative: false,
            secondsPerPercent: 6048,
            observedAt: DateTime.now(),
          ),
        ),
      ),
      fileService: _RecordingFileService(),
    );
    addTearDown(vm.dispose);

    await vm.refreshSubscriptionSnapshot();
    vm.refreshCostEstimate();
    await tester.pump();
    expect(vm.nextCostEstimate.value?.anlas, 0);
    expect(vm.nextCostEstimate.value?.isFreeUnderOpus, isTrue);
    expect(vm.isTokenEligibleForCurrentGeneration('pst-opus-free'), isTrue);

    vm.startGeneration();
    for (var i = 0; i < 100 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(seedAttempts[0xFFFFFFFE], 1);
    expect(seedAttempts[0xFFFFFFFF], 2);
    expect(seedAttempts[0], 1);
    expect(seedAttempts[1], 1);
    expect(vm.commandStatus.currentGenerationCount, 1);
    expect(
      vm.commandList.reversed
          .map((c) => c.value.additionalInfo['seed'])
          .toList(),
      [0xFFFFFFFE, 0xFFFFFFFF, 0, 1],
    );

    // runSingleGeneration with nSamples = 4 produces 1 group (4 locked cards).
    seedAttempts.clear();
    final beforeSingle = vm.commandList.length;
    vm.runSingleGeneration();
    for (var i = 0; i < 100 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(vm.commandList.length - beforeSingle, 4);
    expect(vm.commandStatus.currentGenerationCount, 1);

    // Paid Precise Reference scales cost across all K=4 split requests (4 * 5 = 20).
    final prBytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 32, height: 32, numChannels: 4)),
    );
    final ref = await tester.runAsync(() => PreciseReferenceConfig.fromBytes(
          prBytes,
          'pr.png',
          type: PreciseReferenceType.character,
        ));
    config.preciseReferenceConfigList.add(ref!);
    config.setPreciseReferenceEnabled(true);
    vm.refreshCostEstimate();
    await tester.pump();
    expect(vm.nextCostEstimate.value?.anlas, 20);
    expect(vm.nextCostEstimate.value?.isFreeUnderOpus, isFalse);
    expect(vm.isTokenEligibleForCurrentGeneration('pst-opus-free'), isFalse);

    // bg-removal sibling cards appear in forward variant order ['Masked', 'Generated', 'Blend'].
    final directorVm = GenerationPageViewmodel(
      apiService: _FakeApiService(ApiResponse(
        status: '200',
        data: directorResponseZip([samplePng, samplePng, samplePng]),
      )),
      fileService: _RecordingFileService(),
      prepareDirectorToolRequest:
          const _PassthroughPrepareDirectorToolRequestUseCase(),
      preparationFeedbackBarrier: _skipPreparationFeedbackBarrier,
    );
    addTearDown(directorVm.dispose);
    directorVm.commandList.clear();
    config.settings
      ..debugApiEnabled = true
      ..apiTokens.single.allowPoints = true;
    config.directorToolConfig.setImage(samplePng);
    expect(await directorVm.runDirectorTool(), isTrue);
    await tester.pumpAndSettle();
    expect(
      directorVm.commandList.reversed
          .map((c) => c.value.additionalInfo['background_removal_variant'])
          .toList(),
      ['Masked', 'Generated', 'Blend'],
    );
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'shared group template failure quarantines only failing token and blocks encode-vibe on allowPoints=false',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig
      ..model = 'nai-diffusion-4-5-full'
      ..steps = 28
      ..sizes = const [GenerationSize(width: 832, height: 1216)]
      ..nSamples = 2
      ..randomSeed = false
      ..seed = 321;
    config
      ..generationCount = 1
      ..generationIntervalSec = 0;
    config.vibeConfigListV4.add(VibeConfigV4(
      fileName: 'vibe.png',
      imageBytes: Uint8List.fromList([1, 2, 3]),
      referenceStrength: 0.6,
      informationExtracted: 0.7,
    ));
    config.setVibeEnabled(true);
    config.settings
      ..parallelApiEnabled = true
      ..debugApiEnabled = false
      ..subscriptionTier = 3
      ..subscriptionActive = true
      ..subscriptionStatusKnown = true
      ..opusUsageAvailable = true
      ..apiTokens = [
        ApiTokenConfig(
          label: 'FreeOnly',
          token: 'pst-free-only',
          isPrimary: true,
          enabled: true,
          allowFree: true,
          allowPoints: false,
        ),
        ApiTokenConfig(
          label: 'Broke',
          token: 'pst-broke',
          enabled: true,
          allowFree: true,
          allowPoints: true,
        ),
        ApiTokenConfig(
          label: 'Healthy',
          token: 'pst-healthy',
          enabled: true,
          allowFree: true,
          allowPoints: true,
        ),
      ];

    final samplePng = Uint8List.fromList(
      img.encodePng(img.Image(width: 16, height: 16, numChannels: 3)),
    );
    final respZip = directorResponseZip([samplePng]);
    final encoderCalls = <String>[];
    final imageTokens = <String>[];
    final encodeFailGate = Completer<void>();

    final vm = GenerationPageViewmodel(
      encodeVibeUseCase: _TokenScriptedEncodeVibeUseCase((token) async {
        encoderCalls.add(token);
        if (token == 'pst-broke') {
          await encodeFailGate.future;
          throw const NovelAiApiException('no balance', statusCode: 402);
        }
        return 'encoded-by-$token';
      }),
      apiService: _ScriptedSplitApiService((request) async {
        imageTokens.add(request.headers['authorization'] ?? '');
        return ApiResponse(status: '200', data: respZip);
      }),
      accountService: _ScriptedAccountService(
        (_) async => SubscriptionInfo(
          anlas: 500,
          tier: 3,
          active: true,
          usage: OpusUsage(
            percent: 100,
            isNegative: false,
            secondsPerPercent: 6048,
            observedAt: DateTime.now(),
          ),
        ),
        onFetchWithBase: (_, __) async => SubscriptionInfo(
          anlas: 500,
          tier: 3,
          active: true,
          usage: OpusUsage(
            percent: 100,
            isNegative: false,
            secondsPerPercent: 6048,
            observedAt: DateTime.now(),
          ),
        ),
      ),
      fileService: _RecordingFileService(),
    );
    addTearDown(vm.dispose);

    // 1. allowPoints=false must never call encode-vibe.
    await expectLater(
      vm.ensureVibeEncodings(token: 'pst-free-only'),
      throwsA(
          isA<NovelAiApiException>().having((e) => e.statusCode, 'code', 403)),
    );
    expect(encoderCalls, isEmpty);

    // 2. Shared group template fails on pst-broke (402); pst-healthy takes over without being paused.
    config.settings.apiTokens[0].enabled = false;
    vm.startGeneration();
    await tester.pump(const Duration(milliseconds: 5));
    expect(encoderCalls, ['pst-broke']);
    encodeFailGate.complete();
    for (var i = 0; i < 60 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(encoderCalls, ['pst-broke', 'pst-healthy']);
    expect(imageTokens, ['Bearer pst-healthy', 'Bearer pst-healthy']);
    expect(vm.commandStatus.currentGenerationCount, 1);
    expect(
        vm.commandList.reversed
            .take(2)
            .every((c) => c.value.imageBytes != null),
        isTrue);
    await tester.pump(const Duration(seconds: 5));
  });
}

class _TokenScriptedEncodeVibeUseCase extends EncodeVibeUseCase {
  _TokenScriptedEncodeVibeUseCase(this._onCall);

  final Future<String> Function(String token) _onCall;

  @override
  Future<String> call({
    required Uint8List imageBytes,
    required double informationExtracted,
    required String model,
    required String token,
    required String proxy,
    String endpoint = EncodeVibeUseCase.officialEndpoint,
    bool Function()? shouldSend,
  }) =>
      _onCall(token);
}

class _ScriptedAccountService extends AccountService {
  _ScriptedAccountService(
    this._onFetch, {
    Future<SubscriptionInfo?> Function(String token, String apiBaseUrl)?
        onFetchWithBase,
  }) : _onFetchWithBase = onFetchWithBase;

  final Future<SubscriptionInfo?> Function(String token) _onFetch;
  final Future<SubscriptionInfo?> Function(String token, String apiBaseUrl)?
      _onFetchWithBase;

  @override
  Future<SubscriptionInfo?> fetchSubscription({
    required String token,
    required String proxy,
    bool forceRefresh = false,
  }) =>
      _onFetch(token);

  @override
  Future<SubscriptionInfo?> fetchSubscriptionForBase({
    required String token,
    required String proxy,
    bool forceRefresh = false,
    String apiBaseUrl = AccountService.officialApiBaseUrl,
  }) =>
      _onFetchWithBase != null
          ? _onFetchWithBase(token, apiBaseUrl)
          : super.fetchSubscriptionForBase(
              token: token,
              proxy: proxy,
              forceRefresh: forceRefresh,
              apiBaseUrl: apiBaseUrl,
            );
}

class _ScriptedSplitApiService extends ApiService {
  _ScriptedSplitApiService(this._handler);

  final Future<ApiResponse> Function(ApiRequest request) _handler;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) => _handler(request);
}

class _CapturingFakeApiService extends ApiService {
  _CapturingFakeApiService(this._response, this.captured);

  final ApiResponse _response;
  final List<ApiRequest> captured;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    captured.add(request);
    return _response;
  }
}

class _RecordingSaveConfigService extends ConfigService {
  _RecordingSaveConfigService(this.saved);

  final List<Map<String, dynamic>> saved;
  bool failNextSave = false;
  Completer<void>? saveGate;

  @override
  Future<void> saveConfig(Map<String, dynamic> jsonData) async {
    if (saveGate != null) {
      final gate = saveGate!;
      saveGate = null;
      await gate.future;
    }
    if (failNextSave) {
      failNextSave = false;
      throw StateError('disk full');
    }
    saved.add(jsonData);
  }
}

class _DynamicZipApiService extends ApiService {
  _DynamicZipApiService(this.zipProvider);

  final Uint8List Function() zipProvider;
  int calls = 0;

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    calls++;
    return ApiResponse(status: '200', data: zipProvider());
  }
}
