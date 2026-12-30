import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/data/models/api_request.dart';
import 'package:nai_casrand/data/models/api_token_config.dart';
import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/opus_usage.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/services/account_service.dart';
import 'package:nai_casrand/data/services/api_service.dart';
import 'package:nai_casrand/data/services/file_service.dart';
import 'package:nai_casrand/data/use_cases/anlas_cost.dart';
import 'package:nai_casrand/data/use_cases/enhance_request_options.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';

import 'enhance_max_test.dart' show configFor, sourcePlan;

Uint8List _zipImages(List<Uint8List> images) {
  final archive = Archive();
  for (final (index, bytes) in images.indexed) {
    archive.addFile(ArchiveFile('image_$index.png', bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

class _PreviewViewmodel extends GenerationPageViewmodel {
  _PreviewViewmodel({
    super.apiService,
    super.accountService,
    super.fileService,
  });

  @override
  Future<void> refreshSubscriptionSnapshot() async {}
}

class _StubAccountService extends AccountService {
  @override
  Future<SubscriptionInfo?> fetchSubscription({
    required String token,
    required String proxy,
    bool forceRefresh = false,
  }) async =>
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
      );
}

class _CapturingApiService extends ApiService {
  _CapturingApiService(this.data);

  final Uint8List data;
  final List<ApiRequest> requests = [];

  @override
  Future<ApiResponse> fetchData(ApiRequest request) async {
    requests.add(request);
    return ApiResponse(status: '200', data: data);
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
}

BatchToolSnapshot _enhance(PayloadConfig config) => BatchToolSnapshot.enhance(
      enhanceBatch: const I2iRequestBatch(
          plans: [sourcePlan], serial: true, summary: 'Enhance'),
      parameters: config.paramConfig,
      upscale: true,
      outputWidth: 2144,
      outputHeight: 1467,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => GetIt.I.reset());

  test('tool snapshot owns parameters and cancel restores random resources',
      () {
    final config = configFor('nai-diffusion-5-full', 'a teapot');
    config.i2iEnabled = true;
    config.vibeEnabled = true;
    config.preciseReferenceEnabled = true;
    final randomBefore = jsonEncode(config.randomProfile.toJson());
    final tool = _enhance(config);
    final steps = tool.parameters.steps;
    config.activateBatchTool(tool);
    expect(config.promptMode, PromptMode.fixed);
    tool.parameters.steps = 2;
    expect(tool.parameters.steps, steps);
    config.deactivateBatchTool();
    expect(config.promptMode, PromptMode.random);
    expect(config.activeBatchTool, isNull);
    expect(config.enhanceBatchTool, same(tool));
    expect(
        config.i2iEnabled &&
            config.vibeEnabled &&
            config.preciseReferenceEnabled,
        isTrue);
    expect(jsonEncode(config.randomProfile.toJson()), randomBefore);
    expect(jsonEncode(config.toJson()), isNot(contains(sourcePlan.imageB64)));
    config.activateBatchTool(tool);
    config.loadJson(config.toJson());
    expect(config.activeBatchTool, isNull);
    expect(config.enhanceBatchTool, isNull);
  });

  test('Max preview uses frozen billing size and ignores paused resources',
      () async {
    final config = configFor('nai-diffusion-5-full', 'a teapot');
    config.settings.subscriptionStatusKnown = true;
    config.settings.subscriptionActive = false;
    final tool = _enhance(config);
    config.activateBatchTool(tool);
    config.paramConfig.steps = 50;
    config.paramConfig.nSamples = 8;
    config.i2iEnabled = true;
    config.vibeEnabled = true;
    GetIt.I.registerSingleton(config);
    GetIt.I.registerSingleton(CommandStatus());
    final vm = _PreviewViewmodel();
    vm.refreshCostEstimate();
    await Future<void>.delayed(Duration.zero);
    final size =
        EnhanceRequestOptions.costSize(sourcePlan.width, sourcePlan.height);
    expect(
        vm.nextCostEstimate.value?.anlas,
        estimateAnlasCost(
                width: size.width,
                height: size.height,
                steps: tool.parameters.steps,
                action: 'img2img',
                strength: .5,
                model: tool.parameters.model,
                subscriptionActive: false)
            .anlas);
    expect(vm.nextCostIsUpperBound, isFalse);
    vm.dispose();
  });

  test(
      'Director preview needs no subscription and charges once for three images',
      () async {
    final config = configFor('nai-diffusion-5-full', 'unused');
    config.settings.subscriptionStatusKnown = false;
    config.activateBatchTool(BatchToolSnapshot.director(payload: const {
      'req_type': 'bg-removal',
      'image': 'image',
      'width': 1024,
      'height': 1024
    }, label: 'Remove Background', outputWidth: 1024, outputHeight: 1024));
    GetIt.I.registerSingleton(config);
    GetIt.I.registerSingleton(CommandStatus());
    final vm = _PreviewViewmodel();
    vm.refreshCostEstimate();
    await Future<void>.delayed(Duration.zero);
    expect(vm.nextCostEstimate.value?.anlas, 65);
    expect(vm.nextCostEstimate.value?.isFreeUnderOpus, isFalse);
    expect(config.activeBatchTool!.usesPrompt, isFalse);
    vm.dispose();
  });

  testWidgets(
      'AC-09: pre-start account eligibility uses activeBatchTool cost and cancel restores profile nSamples',
      (tester) async {
    // 1. Enhance inside Opus free window + free-only account even though profile has nSamples=8
    final config = configFor('nai-diffusion-5-full', 'a teapot');
    config.randomProfile.paramConfig
      ..steps = 28
      ..nSamples = 8;
    config.generationCount = 1;
    config.generationIntervalSec = 0;
    config.settings
      ..debugApiEnabled = false
      ..subscriptionStatusKnown = true
      ..subscriptionActive = true
      ..subscriptionTier = 3
      ..opusUsageAvailable = true
      ..updatePrimaryApiKey('free-only-token')
      ..apiTokens.clear()
      ..apiTokens.add(ApiTokenConfig(
        label: 'FreeOnly',
        token: 'free-only-token',
        isPrimary: true,
        allowPoints: false,
        allowFree: true,
      ));

    const freeEnhancePlan = I2iRequestPlan(
      imageB64: 'aW1hZ2U=',
      maskB64: null,
      width: 832,
      height: 1216,
      strength: 0.5,
      noise: 0,
      addOriginalImage: false,
      composite: null,
      summary: 'Enhance',
    );
    final enhanceTool = BatchToolSnapshot.enhance(
      enhanceBatch: const I2iRequestBatch(
        plans: [freeEnhancePlan],
        serial: true,
        summary: 'Enhance',
      ),
      parameters: config.randomProfile.paramConfig,
      upscale: false,
      outputWidth: 832,
      outputHeight: 1216,
    );
    config.activateBatchTool(enhanceTool);
    GetIt.I.registerSingleton(config);
    GetIt.I.registerSingleton(CommandStatus());

    final samplePng =
        Uint8List.fromList(img.encodePng(img.Image(width: 64, height: 64)));
    final enhanceApi = _CapturingApiService(_zipImages([samplePng]));
    final vm = _PreviewViewmodel(
      apiService: enhanceApi,
      accountService: _StubAccountService(),
      fileService: _NoopFileService(),
    );
    addTearDown(vm.dispose);

    expect(vm.estimateCurrentGenerationCostForToken('free-only-token'), 0);
    expect(vm.isTokenEligibleForCurrentGeneration('free-only-token'), isTrue);

    vm.startGeneration();
    for (var i = 0; i < 100 && vm.commandStatus.isGenerationActive.value; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump(const Duration(seconds: 5));
    expect(enhanceApi.requests, hasLength(1));
    expect(
      (enhanceApi.requests.single.payload['parameters'] as Map)['n_samples'],
      1,
    );

    // Cancel batch tool -> restores random profile nSamples=8 while split-request keeps per-request n_samples=1 Opus-free.
    await vm.setBatchToolEnabled(BatchToolKind.enhance, false);
    await tester.pump();
    expect(config.paramConfig.nSamples, 8);
    expect(vm.estimateCurrentGenerationCostForToken('free-only-token'), 0);
    expect(vm.isTokenEligibleForCurrentGeneration('free-only-token'), isTrue);

    // 2. Director Tools bg-removal (costs 65 Anlas) on profile with nSamples=1 (free under Opus)
    // must be rejected before launch on free-only account!
    config.randomProfile.paramConfig.nSamples = 1;
    config.activateBatchTool(BatchToolSnapshot.director(
      payload: const {
        'req_type': 'bg-removal',
        'image': 'image',
        'width': 1024,
        'height': 1024,
      },
      label: 'Remove Background',
      outputWidth: 1024,
      outputHeight: 1024,
    ));
    expect(vm.estimateCurrentGenerationCostForToken('free-only-token'), 65);
    expect(vm.isTokenEligibleForCurrentGeneration('free-only-token'), isFalse);

    final beforeReqCount = enhanceApi.requests.length;
    vm.startGeneration();
    await tester.pump(const Duration(milliseconds: 10));
    expect(enhanceApi.requests.length, beforeReqCount);
    expect(vm.commandStatus.isGenerationActive.value, isFalse);
  });
}
