import 'package:nai_casrand/data/models/prompt_token_snapshot.dart';
import 'package:nai_casrand/core/constants/parameters.dart';
import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/displayed_image_size.dart';
import 'package:nai_casrand/data/use_cases/enhance_request_options.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_command/flutter_command.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/data/models/api_request.dart';
import 'package:nai_casrand/data/models/api_token_config.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/generation_size.dart';
import 'package:nai_casrand/data/models/generation_performance_diagnostics.dart';
import 'package:nai_casrand/data/models/i2i_config.dart';
import 'package:nai_casrand/data/models/image_import_capabilities.dart';
import 'package:nai_casrand/data/models/info_card_content.dart';
import 'package:nai_casrand/data/models/opus_usage.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/models/user_input_validation.dart';
import 'package:lorem_ipsum/lorem_ipsum.dart';
import 'package:nai_casrand/data/services/account_service.dart';
import 'package:nai_casrand/data/services/api_service.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/data/services/file_service.dart';
import 'package:nai_casrand/data/services/generated_image_storage.dart';
import 'package:nai_casrand/data/services/image_service.dart';
import 'package:nai_casrand/data/use_cases/anlas_cost.dart';
import 'package:nai_casrand/data/use_cases/encode_vibe_use_case.dart';
import 'package:nai_casrand/data/use_cases/generate_payload_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_precise_reference_use_case.dart';
import 'package:nai_casrand/data/use_cases/takoma_generation_request_use_case.dart';
import 'package:nai_casrand/data/use_cases/prepare_director_tool_request_use_case.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_scheduler.dart';

const infoCardContentListLength = 200;
const _opusUsageRefreshResultThreshold = 5;
const _balanceSettlementRetryDelays = [
  Duration(milliseconds: 300),
  Duration(seconds: 1),
  Duration(seconds: 2),
];

class _NSamplesTargetSnapshot {
  final PayloadConfig payloadConfig;
  final String? configUuid;
  final GenerationTarget target;
  final PromptScheme scheme;
  final GenerationProfile activeProfile;
  final ParamConfig paramConfig;

  const _NSamplesTargetSnapshot({
    required this.payloadConfig,
    required this.configUuid,
    required this.target,
    required this.scheme,
    required this.activeProfile,
    required this.paramConfig,
  });

  @override
  bool operator ==(Object other) =>
      other is _NSamplesTargetSnapshot &&
      identical(payloadConfig, other.payloadConfig) &&
      configUuid == other.configUuid &&
      target == other.target &&
      identical(scheme, other.scheme) &&
      identical(activeProfile, other.activeProfile) &&
      identical(paramConfig, other.paramConfig);

  @override
  int get hashCode => Object.hash(
        identityHashCode(payloadConfig),
        configUuid,
        target,
        identityHashCode(scheme),
        identityHashCode(activeProfile),
        identityHashCode(paramConfig),
      );
}

typedef PreparationFeedbackBarrier = Future<void> Function();
typedef I2iBatchPreparer = Future<I2iRequestBatch?> Function({
  required I2IConfig config,
  required int targetWidth,
  required int targetHeight,
  required bool transparentBackground,
});

Future<void> _defaultPreparationFeedbackBarrier() async {
  final binding = WidgetsBinding.instance;
  // A hidden or minimized window produces no frames (for example while an
  // agent drives the app in the background); feedback ordering must never
  // hold the request back then.
  if (!binding.framesEnabled) return;
  if (!binding.hasScheduledFrame) binding.scheduleFrame();
  await binding.endOfFrame.timeout(
    const Duration(milliseconds: 500),
    onTimeout: () {},
  );
}

Future<I2iRequestBatch?> _defaultI2iBatchPreparer({
  required I2IConfig config,
  required int targetWidth,
  required int targetHeight,
  required bool transparentBackground,
}) {
  return PrepareI2iRequestUseCase(
    config: config,
    transparentBackground: transparentBackground,
  ).planBatch(
    targetWidth: targetWidth,
    targetHeight: targetHeight,
  );
}

bool _usesTransparentI2iBackground(ParamConfig config, I2IConfig i2i) {
  return effectiveGenerationModel(config.model,
          inpaint: i2i.hasInpaintSelection)
      .contains('diffusion-5');
}

/// Mirrors the official website's `preferredImageFormat: webp`.
Map<String, dynamic> _withOfficialWebpImageFormat(
  Map<String, dynamic> payload,
) {
  final parameters = payload['parameters'];
  if (parameters is! Map) return payload;
  return {
    ...payload,
    'parameters': <String, dynamic>{
      ...parameters.cast<String, dynamic>(),
      'image_format': 'webp',
    },
  };
}

GeneratedImageStoragePolicy _storagePolicySnapshot(
  Settings settings, {
  bool saveToLocalOutput = true,
}) {
  final format = settings.imageSaveFormat;
  if (!saveToLocalOutput) {
    return GeneratedImageStoragePolicy.memoryOnly(
      requestOfficialWebp: format == GeneratedImageSaveFormat.webp,
    );
  }
  final supportsDesktopJpeg = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows);
  final outputDirectory = settings.outputFolderPath;
  if (!supportsDesktopJpeg ||
      !format.isJpeg ||
      outputDirectory.trim().isEmpty) {
    return GeneratedImageStoragePolicy.pngOnly(
      outputDirectory: outputDirectory,
      requestOfficialWebp: format == GeneratedImageSaveFormat.webp,
    );
  }
  return GeneratedImageStoragePolicy(
    jpegEnabled: true,
    pngOutputDirectory: outputDirectory,
    jpegOutputDirectory: outputDirectory,
    jpegIncludesMetadata: format == GeneratedImageSaveFormat.jpegWithMetadata,
  );
}

/// Per-worker generation state. Worker 0 is the legacy single-token path;
/// additional workers exist only while multiple API tokens are enabled.
class _WorkerState {
  Timer? intervalTimer;
  Command<void, InfoCardContent>? command;
  GenerationLease? lease;
  int consecutiveFailures = 0;
  bool paused = false;
}

class _LogicalGenerationTask {
  PayloadGenerationResult? cachedPayloadResult;
  I2iRequestBatch? cachedI2iBatch;
  String? cachedRetryFingerprint;
  GenerationDiagnosticContext? diagnosticContext;
  Command<void, InfoCardContent>? cardCommand;
  Command<void, InfoCardContent>? partialCardCommand;
  InfoCardContent? pendingMemoryPartialContent;
  final Map<int, Uint8List> completedTiles = {};
  int savedPartialTileCount = 0;
}

class _PreparedGroupTemplate {
  const _PreparedGroupTemplate({
    required this.payloadResult,
    required this.i2iBatch,
    required this.diagnosticContext,
    required this.baseSeed,
    required this.vibeExtractionAnlas,
  });

  final PayloadGenerationResult payloadResult;
  final I2iRequestBatch? i2iBatch;
  final GenerationDiagnosticContext? diagnosticContext;
  final int baseSeed;
  final int vibeExtractionAnlas;
}

class _GroupTemplateFailure implements Exception {
  const _GroupTemplateFailure(this.cause, this.ownerToken);

  final Object cause;
  final String ownerToken;

  @override
  String toString() => cause.toString();
}

class _PromptGroupState {
  _PromptGroupState({
    required this.groupNumber,
    required this.sampleCount,
    required this.slotCards,
    required this.prevPromptRoll,
    required this.promptRollCompleter,
  });

  final int groupNumber;
  final int sampleCount;
  final List<Command<void, InfoCardContent>> slotCards;
  final Future<void> prevPromptRoll;
  final Completer<void> promptRollCompleter;
  final Set<int> claimedSamples = {};
  final Set<int> succeededSamples = {};
  final Set<int> terminalSamples = {};
  bool vibeAnlasAttributed = false;
  Future<_PreparedGroupTemplate>? templateFuture;
  bool groupCountCredited = false;
}

Map<String, dynamic> _deepCopyPayloadMap(Map<String, dynamic> source) {
  dynamic copy(dynamic value) {
    if (value is Map) {
      return value.map<String, dynamic>(
        (key, item) => MapEntry(key.toString(), copy(item)),
      );
    }
    if (value is List) return value.map(copy).toList(growable: false);
    return value;
  }

  return copy(source) as Map<String, dynamic>;
}

class _PartialInpaintFailure implements Exception {
  const _PartialInpaintFailure(this.cause, this.bytes, this.completedTiles);
  final Object cause;
  final Uint8List bytes;
  final int completedTiles;
}

class _SettlementEndpointSnapshot {
  final String proxy;
  final String apiBaseUrl;
  final String identity;

  const _SettlementEndpointSnapshot({
    required this.proxy,
    required this.apiBaseUrl,
    required this.identity,
  });
}

class _PendingOpusUsageCommand {
  final Command<void, InfoCardContent> command;
  final String? endpointIdentity;

  const _PendingOpusUsageCommand({
    required this.command,
    required this.endpointIdentity,
  });
}

class _BatchAccounting {
  _BatchAccounting(this.tokens, {required this.reconcileBalances});

  final List<String> tokens;
  final bool reconcileBalances;
  final Map<String, _SettlementEndpointSnapshot> endpoints = {};
  final Map<String, String> startingBalanceIdentities = {};
  final Set<String> endpointChangedTokens = {};
  final Map<String, int> startingBalances = {};
  final Map<String, int> estimatedTotals = {};
  final Map<String, int> successCounts = {};
  final Map<String, int> sentRequests = {};
  final Map<String, Command<void, InfoCardContent>> lastCommands = {};
  final Map<String, int> lastSuccessfulTaskNumbers = {};
  final Map<String, Future<void>> baselineFutures = {};
  final Map<String, List<_PendingOpusUsageCommand>> pendingOpusUsageCommands =
      {};
  final Map<String, Future<void>> opusUsageRefreshes = {};
  final Map<String, int> resultsSinceOpusUsageRefresh = {};
  int activeRequests = 0;
  bool stopped = false;
  Future<void>? finalization;
}

class GenerationPageViewmodel extends ChangeNotifier {
  bool _disposed = false;
  int _stopRevision = 0;
  final EncodeVibeUseCase _encodeVibeUseCase;
  final ApiService _apiService;
  final AccountService _accountService;
  final FileService _fileService;
  final GeneratedImageStorage _generatedImageStorage;
  final ImageService _imageService;
  final PrepareDirectorToolRequestUseCase _prepareDirectorToolRequest;
  final PreparationFeedbackBarrier _preparationFeedbackBarrier;
  final I2iBatchPreparer _prepareI2iBatch;
  final _preparePreciseReferences = PreparePreciseReferenceUseCase();
  final Map<String, Future<String>> _vibeEncodingFutures = {};

  GenerationPageViewmodel({
    EncodeVibeUseCase? encodeVibeUseCase,
    ApiService? apiService,
    AccountService? accountService,
    FileService? fileService,
    GeneratedImageStorage? generatedImageStorage,
    ImageService? imageService,
    PrepareDirectorToolRequestUseCase? prepareDirectorToolRequest,
    PreparationFeedbackBarrier? preparationFeedbackBarrier,
    I2iBatchPreparer? prepareI2iBatch,
  })  : _encodeVibeUseCase = encodeVibeUseCase ??
            EncodeVibeUseCase(apiService: apiService ?? ApiService.shared),
        _apiService = apiService ?? ApiService.shared,
        _accountService = accountService ??
            AccountService(apiService: apiService ?? ApiService.shared),
        _fileService = fileService ?? FileService(),
        _generatedImageStorage = generatedImageStorage ??
            GeneratedImageStorageService(
              fileService: fileService,
              metadataProcessor: imageService == null
                  ? null
                  : (bytes, metadata) async => ImageMetadataEmbeddingResult(
                        bytes:
                            await imageService.embedMetadata(bytes, metadata),
                        mode: metadata.trim().isEmpty
                            ? ImageMetadataEmbeddingMode.erased
                            : ImageMetadataEmbeddingMode.stealth,
                      ),
            ),
        _imageService = imageService ?? ImageService(),
        _prepareDirectorToolRequest = prepareDirectorToolRequest ??
            const PrepareDirectorToolRequestUseCase(),
        _preparationFeedbackBarrier =
            preparationFeedbackBarrier ?? _defaultPreparationFeedbackBarrier,
        _prepareI2iBatch = prepareI2iBatch ?? _defaultI2iBatchPreparer;

  PayloadConfig get payloadConfig => GetIt.I<PayloadConfig>();
  CommandStatus get commandStatus => GetIt.I<CommandStatus>();
  List<Command<void, InfoCardContent>> get commandList =>
      commandStatus.commandList;
  int get colNum => payloadConfig.settings.generationPageColumnCount;

  bool _isSendingToolToBatch = false;
  Object? _toolBatchError;
  bool get isSendingToolToBatch => _isSendingToolToBatch;
  Object? get toolBatchError => _toolBatchError;
  BatchToolSnapshot? get activeBatchTool => payloadConfig.activeBatchTool;
  bool get canChangeBatchTool =>
      !isBusyPreparingOrSingle &&
      !commandStatus.isGenerationActive.value &&
      !commandStatus.isStopping.value &&
      !commandStatus.isMutatingConfig.value;

  Future<bool> setBatchToolEnabled(BatchToolKind kind, bool enabled) async {
    if (!canChangeBatchTool) return false;
    if (!enabled) {
      if (payloadConfig.batchToolKind == kind) {
        payloadConfig.deactivateBatchTool();
      }
      advancedFeaturesChanged();
      return true;
    }
    final saved = kind == BatchToolKind.enhance
        ? payloadConfig.enhanceBatchTool
        : payloadConfig.directorBatchTool;
    if (saved == null) return sendToolToBatch(kind);
    payloadConfig.activateBatchTool(saved);
    advancedFeaturesChanged();
    return true;
  }

  // Batch tool snapshots keep their existing prompt-only profile. References
  // from ordinary generation are not carried into these saved tool requests.
  PayloadConfig _toolPromptConfig(
      BatchToolSnapshot tool, PayloadConfig source) {
    final profile = source.activeProfile;
    final parameters = tool.kind == BatchToolKind.enhance
        ? tool.parameters
        : ParamConfig.fromJson(profile.paramConfig.toJson());
    final toolProfile = GenerationProfile(
      rootPromptConfig: profile.rootPromptConfig,
      negativePromptConfig: profile.negativePromptConfig,
      characterConfigList: profile.characterConfigList,
      savedPromptConfigList: profile.savedPromptConfigList,
      paramConfig: parameters,
    );
    return PayloadConfig(
      rootPromptConfig: profile.rootPromptConfig,
      negativePromptConfig: profile.negativePromptConfig,
      characterConfigList: profile.characterConfigList,
      savedPromptConfigList: profile.savedPromptConfigList,
      paramConfig: parameters,
      // Temporary prompt resolution must not synchronize into live settings.
      settings: Settings.fromJson(source.settings.toJson()),
      overridePrompt: '',
      useOverridePrompt: false,
      useCharacterPromptWithOverride: false,
      fixedProfile: toolProfile,
      promptMode: source.promptMode,
      usingImportedFixedProfile: source.promptMode == PromptMode.fixed,
    );
  }

  Future<bool> sendToolToBatch(BatchToolKind kind) async {
    if (!canChangeBatchTool) return false;
    final owner = payloadConfig;
    final enhance = owner.enhanceConfig;
    final director = owner.directorToolConfig;
    if (kind == BatchToolKind.enhance && !enhance.hasImage ||
        kind == BatchToolKind.director && !director.hasImage) {
      return false;
    }
    _isSendingToolToBatch = true;
    _toolBatchError = null;
    final stopRevision = _stopRevision;
    final fingerprint = _generationRetryFingerprint();
    final profile = owner.activeProfile;
    final enhanceRevision = enhance.imageRevision;
    final directorRevision = director.requestRevision;
    notifyListeners();
    try {
      await _preparationFeedbackBarrier();
      if (_disposed ||
          stopRevision != _stopRevision ||
          commandStatus.isGenerationActive.value ||
          commandStatus.isStopping.value ||
          commandStatus.isMutatingConfig.value ||
          !identical(payloadConfig, owner) ||
          !identical(owner.activeProfile, profile) ||
          fingerprint != _generationRetryFingerprint()) {
        return false;
      }
      if (kind == BatchToolKind.enhance &&
              (!enhance.hasImage || enhanceRevision != enhance.imageRevision) ||
          kind == BatchToolKind.director &&
              (!director.hasImage ||
                  directorRevision != director.requestRevision)) {
        return false;
      }
      late BatchToolSnapshot snapshot;
      Map<String, dynamic>? promptMetadata;
      String? promptText;
      if (kind == BatchToolKind.enhance) {
        final model = profile.paramConfig.model;
        final useMax = enhance.usesMax(model);
        if (!useMax && !enhance.availableScales.contains(enhance.scale)) {
          return false;
        }
        final revision = _enhancePreparationFingerprint();
        final size = enhance.requestSize(model);
        final output = enhance.outputSize(model);
        final parameters = ParamConfig.fromJson(profile.paramConfig.toJson())
          ..nSamples = 1
          ..randomSeed = true;
        final plan = await preparePlainImg2ImgBytesInBackground(
          imageBytes: enhance.imageBytes!,
          sourceWidth: enhance.width,
          sourceHeight: enhance.height,
          targetWidth: size.width,
          targetHeight: size.height,
          strength: enhance.strength,
          noise: enhance.noise,
          addOriginalImage: false,
          transparentBackground: EnhanceRequestOptions.supportsMax(model),
        );
        if (revision != _enhancePreparationFingerprint()) return false;
        snapshot = BatchToolSnapshot.enhance(
          enhanceBatch: I2iRequestBatch(
              plans: [plan], serial: true, summary: plan.summary),
          parameters: parameters,
          upscale: useMax,
          outputWidth: output.width,
          outputHeight: output.height,
        );
        // Resolve once when sending a random profile; thereafter fixed mode
        // uses plain text until the user explicitly selects random prompts.
        final resolved = GeneratePayloadUseCase(
          payloadConfig: _toolPromptConfig(snapshot, owner),
        )();
        promptMetadata =
            Map<String, dynamic>.from(resolved.payload['parameters']);
        promptText = resolved.payload['input'] as String;
      } else {
        final revision = director.requestRevision;
        final request = director.getRequestParameters();
        final name = director.displayName;
        final prepared = await _prepareDirectorToolRequest(
          imageBytes: director.imageBytes!,
          width: director.width,
          height: director.height,
        );
        if (!identical(owner.directorToolConfig, director) ||
            revision != director.requestRevision) {
          return false;
        }
        snapshot = BatchToolSnapshot.director(
          payload: {
            ...request,
            'image': prepared.imageB64,
            'width': prepared.width,
            'height': prepared.height
          },
          label: name,
          outputWidth: prepared.width,
          outputHeight: prepared.height,
        );
        final raw = request['prompt'] as String? ?? '';
        promptText = director.type == 'emotion' && raw.contains(';;')
            ? raw.substring(raw.indexOf(';;') + 2)
            : raw;
      }
      if (_disposed ||
          stopRevision != _stopRevision ||
          commandStatus.isGenerationActive.value ||
          commandStatus.isStopping.value ||
          commandStatus.isMutatingConfig.value ||
          !identical(payloadConfig, owner) ||
          !identical(owner.activeProfile, profile) ||
          fingerprint != _generationRetryFingerprint()) {
        return false;
      }
      owner.applyImportedFixedBatchSnapshot(
        snapshot,
        promptText: promptText,
        promptMetadata: promptMetadata,
      );
      _cachedPayloadResult = null;
      _cachedI2iBatch = null;
      _costEstimateKey = null;
      return true;
    } catch (error) {
      _toolBatchError = error;
      return false;
    } finally {
      _isSendingToolToBatch = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _validatePreciseReferenceCount(int count, String token) {
    final takoma = payloadConfig.settings.isTakomaToken(token);
    final max = takoma
        ? TakomaGenerationRequestUseCase.maxTakomaPreciseReferenceCount
        : TakomaGenerationRequestUseCase.maxOfficialPreciseReferenceCount;
    if (count > max) {
      throw NovelAiApiException(
        tr(
          takoma
              ? 'precise_reference_takoma_max_count_error'
              : 'precise_reference_official_max_count_error',
          namedArgs: {'max': '$max', 'current': '$count'},
        ),
        statusCode: 400,
      );
    }
  }

  Future<List<String>> _preparePreciseReferencesForGeneration({
    required String model,
    required bool isInpaint,
    required String token,
  }) {
    final references = payloadConfig.effectivePreciseReferences(
      model: model,
      isInpaint: isInpaint,
    );
    _validatePreciseReferenceCount(references.length, token);
    return _preparePreciseReferences.prepareAll(
      references: references,
      model: model,
      isInpaint: isInpaint,
    );
  }

  PayloadGenerationResult _buildToolPayload(BatchToolSnapshot tool) {
    if (tool.kind == BatchToolKind.enhance) {
      final seed = EnhanceRequestOptions.nextSeed();
      return GeneratePayloadUseCase(
        payloadConfig: _toolPromptConfig(tool, payloadConfig),
        i2iPlan: tool.enhanceBatch!.plans.first,
        seedOverride: seed,
        enhanceOptions: EnhanceRequestOptions(upscale: tool.upscale),
      )();
    }
    final request = Map<String, dynamic>.from(tool.directorPayload);
    if (tool.usesPrompt) {
      final config = payloadConfig;
      final isFixed = config.promptMode == PromptMode.fixed;
      final prompt = config.rootPromptConfig
          .getPrmpts(
            filterEntryComments: !isFixed,
            savedConfigs: isFixed ? const [] : config.savedPromptConfigList,
          )
          .toPrompt();
      if (tool.directorType == 'emotion') {
        final emotion = (request['prompt'] as String).split(';;').first;
        request['prompt'] = '$emotion;;$prompt';
      } else {
        request['prompt'] = prompt;
      }
    }
    return PayloadGenerationResult(
        payload: request,
        comment: tool.summary,
        suggestedFileName: tool.directorType);
  }

  bool get isBusyPreparingOrSingle =>
      _isSendingToolToBatch ||
      _isPreparingEnhance ||
      _isPreparingDirector ||
      _isPreparingStart ||
      (!commandStatus.isGenerationActive.value &&
          (currentCommand?.isExecuting.value ?? false));

  Command<void, InfoCardContent>? currentCommand;
  Command<void, InfoCardContent>? _lastEnhanceCommand;
  Command<void, InfoCardContent>? _lastDirectorCommand;
  Object? _lastEnhanceSource;
  Object? _lastDirectorSource;
  int? _lastEnhanceImageRevision;
  int? _lastDirectorImageRevision;

  Command<void, InfoCardContent>? get lastEnhanceCommand {
    final source = payloadConfig.enhanceConfig;
    if (!identical(source, _lastEnhanceSource) ||
        source.imageRevision != _lastEnhanceImageRevision) {
      _lastEnhanceCommand = null;
      _lastEnhanceSource = null;
    }
    return _lastEnhanceCommand;
  }

  set lastEnhanceCommand(Command<void, InfoCardContent>? command) {
    _lastEnhanceCommand = command;
    final source = payloadConfig.enhanceConfig;
    _lastEnhanceSource = command == null ? null : source;
    _lastEnhanceImageRevision = command == null ? null : source.imageRevision;
  }

  Command<void, InfoCardContent>? get lastDirectorCommand {
    final source = payloadConfig.directorToolConfig;
    if (!identical(source, _lastDirectorSource) ||
        source.imageRevision != _lastDirectorImageRevision) {
      _lastDirectorCommand = null;
      _lastDirectorSource = null;
    }
    return _lastDirectorCommand;
  }

  set lastDirectorCommand(Command<void, InfoCardContent>? command) {
    _lastDirectorCommand = command;
    final source = payloadConfig.directorToolConfig;
    _lastDirectorSource = command == null ? null : source;
    _lastDirectorImageRevision = command == null ? null : source.imageRevision;
  }

  bool _isPreparingEnhance = false;
  bool get isPreparingEnhance => _isPreparingEnhance;
  bool _isPreparingDirector = false;
  bool get isPreparingDirector => _isPreparingDirector;
  Object? _enhancePreparationError;
  Object? _directorPreparationError;

  Object? takeEnhancePreparationError() {
    final error = _enhancePreparationError;
    _enhancePreparationError = null;
    return error;
  }

  Object? takeDirectorPreparationError() {
    final error = _directorPreparationError;
    _directorPreparationError = null;
    return error;
  }

  PayloadGenerationResult? _cachedPayloadResult;
  I2iRequestBatch? _cachedI2iBatch;
  String? _cachedRetryFingerprint;
  GenerationDiagnosticContext? _cachedDiagnosticContext;
  int _primaryConsecutiveFailures = 0;
  bool _primaryWorkerPaused = false;
  Timer? _generationIntervalTimer;

  /// Tokens captured at generation start; index-aligned with workers.
  List<String> _activeTokens = [];
  List<String> _activeTokenLabels = [];
  final Map<int, _WorkerState> _extraWorkers = {};
  final Map<int, _LogicalGenerationTask> _logicalTasks = {};
  final Map<int, _PromptGroupState> _promptGroups = {};
  Future<void> _lastGroupPromptRoll = Future<void>.value();
  GenerationScheduler? _scheduler;
  int _runningSamplesPerGroup = 1;
  int _runningGroupCount = 0;
  GenerationLease? _primaryLease;
  _BatchAccounting? _activeBatch;
  BatchToolSnapshot? _runningBatchTool;
  bool _currentRunSaveToLocalOutput = true;
  final Set<Command<void, InfoCardContent>> _currentRunMemoryCards = {};
  final Set<int> _inFlightBgRemovalTasks = {};
  int _currentRunProducedCardCount = 0;
  bool _currentRunMemoryCapacityReached = false;
  final Expando<int> _uncommittedNSamplesOrigin = Expando<int>();
  final Expando<int> _nSamplesRevisionByConfig = Expando<int>();
  Future<void> _nSamplesSaveTail = Future<void>.value();
  int _savingNSamplesCount = 0;
  bool _isDraggingNSamples = false;
  Object? _dragStartTarget;
  int _dragSessionSeq = 0;
  int? _activeDragSessionId;
  int _prepareStartSeq = 0;
  int? _activePrepareStartToken;
  bool get _isPreparingStart => _activePrepareStartToken != null;
  String? _lastStartPreparationError;

  bool get isSavingNSamples => _savingNSamplesCount > 0;
  bool get isDraggingNSamples => _isDraggingNSamples;
  String? get lastStartPreparationError => _lastStartPreparationError;

  bool get lastRunMemoryCapacityReached => _currentRunMemoryCapacityReached;
  int get lastRunProducedCardCount => _currentRunProducedCardCount;

  int get _currentMemoryRunReservedCards =>
      _currentRunMemoryCards.length + (_inFlightBgRemovalTasks.length * 2);

  int _groupNumberForSubTask(int subTaskNumber) {
    final k = max(1, _runningSamplesPerGroup);
    return ((subTaskNumber - 1) ~/ k) + 1;
  }

  int _sampleIndexForSubTask(int subTaskNumber) {
    final k = max(1, _runningSamplesPerGroup);
    return (subTaskNumber - 1) % k;
  }

  I2iRequestBatch? _resolvedCurrentI2iBatch() {
    if (activeBatchTool != null ||
        !payloadConfig.i2iEnabled ||
        !payloadConfig.i2iConfig.hasImage) {
      return null;
    }
    final i2i = payloadConfig.i2iConfig;
    final paramConfig = payloadConfig.paramConfig;
    final target = i2i.requestSize;
    final transparent = _usesTransparentI2iBackground(paramConfig, i2i);
    final preview = _costPreviewI2iBatch;
    if (preview != null &&
        identical(_costPreviewI2iConfig, i2i) &&
        _costPreviewI2iRevision == i2i.planRevision &&
        _costPreviewI2iWidth == target.width &&
        _costPreviewI2iHeight == target.height &&
        _costPreviewI2iTransparent == transparent) {
      return preview;
    }
    return PrepareI2iRequestUseCase.peekCachedBatch(
      config: i2i,
      targetWidth: target.width,
      targetHeight: target.height,
      transparentBackground: transparent,
    );
  }

  /// True when an active split-mask Inpaint plan splits the canvas into tiles,
  /// pinning each tile request to `n_samples = 1` and producing 1 composite.
  bool get isSplitInpaintActive => _resolvedCurrentI2iBatch()?.isSplit ?? false;

  /// True when I2I Inpaint is enabled and the tile-split batch is not cached yet.
  bool get isI2iInpaintPendingSplitResolution =>
      activeBatchTool == null &&
      payloadConfig.isI2iInpaintActive &&
      _resolvedCurrentI2iBatch() == null;

  /// Authoritative per-task image count across regular generation, Enhance,
  /// Director Tools, and split-mask Inpaint.
  int get effectiveSamplesPerTask {
    final tool = _runningBatchTool ?? activeBatchTool;
    if (tool != null) {
      return tool.kind == BatchToolKind.director &&
              tool.directorType == 'bg-removal'
          ? 3
          : 1;
    }
    if (isSplitInpaintActive) return 1;
    return max(1, payloadConfig.paramConfig.nSamples);
  }

  I2iRequestBatch? _costPreviewI2iBatch;
  I2IConfig? _costPreviewI2iConfig;
  int _costPreviewI2iRevision = -1;
  int _costPreviewI2iWidth = -1;
  int _costPreviewI2iHeight = -1;
  bool _costPreviewI2iTransparent = false;

  bool _isDisplaySubscriptionToken(String token) {
    final tokens = payloadConfig.settings.effectiveApiTokens;
    if (tokens.isEmpty) return true;
    return tokens.first.token == token;
  }

  ({int tier, bool active, bool opusAvailable}) _subscriptionPricingForToken(
    String? token, {
    String? identity,
  }) {
    final snapshot = token == null
        ? null
        : _freshSubscriptionSnapshot(token, identity: identity);
    if (snapshot != null) {
      return (
        tier: snapshot.tier,
        active: snapshot.active,
        opusAvailable: snapshot.usage != null && !snapshot.usage!.isNegative,
      );
    }
    final settings = payloadConfig.settings;
    final owner = _settingsSubscriptionOwnerIdentity;
    final displayToken = settings.effectiveApiTokens.firstOrNull?.token;
    final settingsMatchesToken = identity != null
        ? (owner != null
            ? owner == identity
            : (token != null &&
                _isDisplaySubscriptionToken(token) &&
                _subscriptionRefreshIdentity(settings, token) == identity))
        : token == null
            ? (owner == null ||
                (displayToken != null &&
                    owner ==
                        _subscriptionRefreshIdentity(settings, displayToken)))
            : (_isDisplaySubscriptionToken(token) &&
                (owner == null ||
                    owner == _subscriptionRefreshIdentity(settings, token)));
    if (settingsMatchesToken) {
      return (
        tier: settings.subscriptionTier,
        active: settings.subscriptionActive,
        opusAvailable: settings.opusUsageAvailable == true,
      );
    }
    return (tier: 0, active: false, opusAvailable: false);
  }

  @visibleForTesting
  void seedSubscriptionSnapshotForTesting(
    String token,
    SubscriptionInfo info, {
    DateTime? fetchedAt,
  }) {
    final key = _subscriptionRefreshIdentity(payloadConfig.settings, token);
    _subscriptionSnapshots[key] = info;
    _subscriptionSnapshotTimes[key] = fetchedAt ?? DateTime.now();
    if (token == payloadConfig.settings.effectiveApiTokens.firstOrNull?.token) {
      _settingsSubscriptionOwnerIdentity = key;
    }
    _costEstimateKey = null;
  }

  Future<bool> ensureI2iCostEstimateReady({int? prepareToken}) async {
    bool isCancelledPrepareToken() =>
        prepareToken != null && _activePrepareStartToken != prepareToken;
    if (isCancelledPrepareToken()) return false;
    _lastStartPreparationError = null;
    for (var attempt = 0;
        attempt < 3 && isI2iInpaintPendingSplitResolution;
        attempt++) {
      final startTarget = captureNSamplesTarget();
      final startConfig = payloadConfig;
      final i2i = startConfig.i2iConfig;
      final paramConfig = startConfig.paramConfig;
      final startRevision = i2i.planRevision;
      final target = i2i.requestSize;
      final transparent = _usesTransparentI2iBackground(paramConfig, i2i);
      final I2iRequestBatch? batch;
      try {
        batch = await _prepareI2iBatch(
          config: i2i,
          targetWidth: target.width,
          targetHeight: target.height,
          transparentBackground: transparent,
        );
      } catch (error) {
        if (!isCancelledPrepareToken()) {
          _lastStartPreparationError = error.toString();
        }
        return false;
      }
      if (_disposed || isCancelledPrepareToken()) return false;
      if (!identical(payloadConfig, startConfig) ||
          !identical(payloadConfig.i2iConfig, i2i) ||
          captureNSamplesTarget() != startTarget) {
        if (!isCancelledPrepareToken()) {
          _lastStartPreparationError =
              'Configuration changed while preparing split-inpaint tiles.';
        }
        return false;
      }
      final currentTransparent =
          _usesTransparentI2iBackground(payloadConfig.paramConfig, i2i);
      if (i2i.planRevision != startRevision ||
          i2i.requestSize != target ||
          currentTransparent != transparent) {
        continue;
      }
      if (batch == null) {
        if (!isCancelledPrepareToken()) {
          _lastStartPreparationError =
              'Img2Img inpaint request plan could not be prepared.';
        }
        return false;
      }
      _recordCostPreviewI2iBatch(
        i2i: i2i,
        revision: startRevision,
        width: target.width,
        height: target.height,
        transparent: transparent,
        batch: batch,
      );
      _costEstimateKey = null;
      refreshCostEstimate();
      return true;
    }
    if (isI2iInpaintPendingSplitResolution) {
      if (!isCancelledPrepareToken()) {
        _lastStartPreparationError ??=
            'Img2Img inpaint plan kept changing before preparation finished.';
      }
      return false;
    }
    return true;
  }

  void _recordCostPreviewI2iBatch({
    required I2IConfig i2i,
    required int revision,
    required int width,
    required int height,
    required bool transparent,
    required I2iRequestBatch batch,
  }) {
    final wasSplit = _costPreviewI2iBatch?.isSplit ?? false;
    _costPreviewI2iBatch = batch;
    _costPreviewI2iConfig = i2i;
    _costPreviewI2iRevision = revision;
    _costPreviewI2iWidth = width;
    _costPreviewI2iHeight = height;
    _costPreviewI2iTransparent = transparent;
    if (!_disposed && wasSplit != batch.isSplit) {
      notifyListeners();
    }
  }

  /// Last known Anlas balance per endpoint/token/proxy identity (updated after each generation).
  final Map<String, int> _lastAnlasBalances = {};
  final Map<String, DateTime> _lastAnlasBalanceTimes = {};
  final Map<String, SubscriptionInfo> _subscriptionSnapshots = {};
  final Map<String, DateTime> _subscriptionSnapshotTimes = {};

  int? _lastAnlasBalanceFor(String token) =>
      _lastAnlasBalances[_subscriptionRefreshIdentity(
        payloadConfig.settings,
        token,
      )];

  Map<String, int> get lastAnlasBalances {
    final settings = payloadConfig.settings;
    final result = <String, int>{};
    for (final entry in settings.effectiveApiTokens) {
      final value = _lastAnlasBalanceFor(entry.token);
      if (value != null) {
        result[entry.token] = value;
      }
    }
    final primaryKey = settings.apiKey;
    if (primaryKey.isNotEmpty && !result.containsKey(primaryKey)) {
      final value = _lastAnlasBalanceFor(primaryKey);
      if (value != null) {
        result[primaryKey] = value;
      }
    }
    return result;
  }

  /// Estimated Anlas for the next generation, shown on the start buttons
  /// before anything is sent. Null while unknown or still computing.
  final ValueNotifier<AnlasCost?> nextCostEstimate = ValueNotifier(null);
  String? _costEstimateKey;
  int _costEstimateEpoch = 0;
  final Set<String> _subscriptionRefreshInFlight = {};
  final Map<String, DateTime> _lastSubscriptionRefreshAttempts = {};
  String? _displayedSubscriptionToken;
  String? _settingsSubscriptionOwnerIdentity;

  String _subscriptionRefreshIdentity(Settings settings, String token) =>
      '${settings.apiBaseUrlForToken(token)}\u0000$token\u0000${settings.proxy}';

  _SettlementEndpointSnapshot _captureSettlementEndpoint(
    Settings settings,
    String token,
  ) {
    final proxy = settings.proxy;
    final apiBaseUrl = settings.apiBaseUrlForToken(token);
    return _SettlementEndpointSnapshot(
      proxy: proxy,
      apiBaseUrl: apiBaseUrl,
      identity: '$apiBaseUrl\u0000$token\u0000$proxy',
    );
  }

  void _clearSharedSubscriptionFields(Settings settings) {
    settings.subscriptionTier = 0;
    settings.subscriptionActive = false;
    settings.subscriptionStatusKnown = false;
    settings.opusUsageAvailable = null;
    _settingsSubscriptionOwnerIdentity = null;
  }

  /// True when the estimate is an upper bound (several sizes configured, one
  /// picked at random per request — the estimate uses the most expensive).
  bool get nextCostIsUpperBound =>
      activeBatchTool == null &&
      payloadConfig.paramConfig.sizes.length > 1 &&
      !(payloadConfig.i2iEnabled && payloadConfig.i2iConfig.hasImage);

  /// Whether SMEA multipliers apply to the current model (V4/V5 drop the
  /// sm flags from the payload entirely).
  bool get _smActive =>
      !payloadConfig.paramConfig.model.contains('diffusion-4') &&
      !payloadConfig.paramConfig.model.contains('diffusion-5');

  int get _pendingVibeEncodingAnlas {
    if (activeBatchTool != null) return 0;
    final config = payloadConfig;
    final model = config.paramConfig.model;
    final capabilities = ImageImportCapabilities.forModel(model);
    if (!config.vibeEnabled || !capabilities.isV4Family) return 0;
    if (config.effectivePreciseReferences().isNotEmpty) {
      return 0;
    }
    final pendingCount = config.vibeConfigListV4
        .where((vibe) => vibe.canEncode && vibe.encodingFor(model) == null)
        .length;
    return pendingCount * 2;
  }

  /// Recomputes [nextCostEstimate] when any relevant input changed. Cheap to
  /// call from build methods: a fingerprint short-circuits repeats, and the
  /// img2img planning that needs image decoding runs asynchronously.
  void refreshCostEstimate() {
    refreshSubscriptionSnapshot();
    final tool = activeBatchTool;
    if (tool != null) {
      final settings = payloadConfig.settings;
      final key = 'tool:${identityHashCode(tool)}:'
          '${settings.subscriptionStatusKnown}:${settings.subscriptionTier}:'
          '${settings.subscriptionActive}:${settings.opusUsageAvailable}';
      if (key == _costEstimateKey) return;
      _costEstimateKey = key;
      final epoch = ++_costEstimateEpoch;
      Future<void>.microtask(() {
        if (epoch != _costEstimateEpoch) return;
        if (tool.kind == BatchToolKind.director) {
          final cost = estimateDirectorToolAnlas(
            tool: tool.directorType,
            width: tool.outputWidth,
            height: tool.outputHeight,
          );
          nextCostEstimate.value = AnlasCost(
              anlas: cost, isFreeUnderOpus: false, perImageAnlas: cost);
          return;
        }
        if (!settings.subscriptionStatusKnown) {
          nextCostEstimate.value = null;
          return;
        }
        final plan = tool.enhanceBatch!.plans.first;
        final size = tool.upscale
            ? EnhanceRequestOptions.costSize(plan.width, plan.height)
            : EnhanceRequestOptions.apiSize(plan.width, plan.height);
        final parameters = tool.parameters;
        final primaryToken = settings.effectiveApiTokens.firstOrNull;
        final pricing = _subscriptionPricingForToken(primaryToken?.token);
        nextCostEstimate.value = estimateAnlasCost(
          width: size.width,
          height: size.height,
          steps: parameters.steps,
          action: 'img2img',
          strength: plan.strength,
          sm: false,
          smDyn: false,
          tier: pricing.tier,
          subscriptionActive: pricing.active,
          model: parameters.model,
          opusUsageAvailable: pricing.opusAvailable,
        );
      });
      return;
    }
    final paramConfig = payloadConfig.paramConfig;
    final i2i = payloadConfig.i2iConfig;
    final sizes = payloadConfig.i2iEnabled && i2i.hasImage
        ? [i2i.requestSize]
        : paramConfig.sizes;
    if (sizes.isEmpty) return;
    if (!payloadConfig.settings.subscriptionStatusKnown) {
      nextCostEstimate.value = null;
      return;
    }
    final sm = _smActive && paramConfig.sm;
    final smDyn = _smActive && paramConfig.smDyn;
    final key = [
      payloadConfig.i2iEnabled && i2i.hasImage,
      i2i.planRevision,
      i2i.strength,
      sizes.map((size) => '${size.width}x${size.height}').join(','),
      paramConfig.steps,
      sm,
      smDyn,
      paramConfig.model,
      payloadConfig.settings.subscriptionTier,
      payloadConfig.settings.subscriptionActive,
      payloadConfig.settings.opusUsageAvailable,
      payloadConfig.effectivePreciseReferences().length,
      payloadConfig.isI2iInpaintActive,
      i2i.hasMask,
      i2i.manualFocusFrame != null,
      payloadConfig.vibeEnabled ? payloadConfig.vibeConfigListV4.length : 0,
      payloadConfig.activeReferenceUsage.vibeCount,
      _pendingVibeEncodingAnlas,
      paramConfig.nSamples,
    ].join('|');
    if (key == _costEstimateKey) return;
    _costEstimateKey = key;
    final epoch = ++_costEstimateEpoch;
    Future<void>.microtask(() {
      if (epoch == _costEstimateEpoch) _computeCostEstimate(epoch);
    });
  }

  Future<void> _computeCostEstimate(int epoch) async {
    final paramConfig = payloadConfig.paramConfig;
    final i2i = payloadConfig.i2iConfig;
    final primaryToken = payloadConfig.settings.effectiveApiTokens.firstOrNull;
    final pricing = _subscriptionPricingForToken(primaryToken?.token);
    final tier = pricing.tier;
    final subscriptionActive = pricing.active;
    final opusUsageAvailable = pricing.opusAvailable;
    final sm = _smActive && paramConfig.sm;
    final smDyn = _smActive && paramConfig.smDyn;
    final referenceUsage = payloadConfig.activeReferenceUsage;
    final preciseCount = referenceUsage.preciseReferenceCount;
    final vibeCount = referenceUsage.vibeCount;
    final vibeEncodingAnlas = _pendingVibeEncodingAnlas;
    // With several sizes one is picked at random per request; estimate the
    // most expensive so the display is an honest upper bound.
    final useI2i = payloadConfig.i2iEnabled && i2i.hasImage;
    final sizes = useI2i ? [i2i.requestSize] : paramConfig.sizes;
    var largest = sizes.first;
    for (final size in sizes) {
      if (size.width * size.height > largest.width * largest.height) {
        largest = size;
      }
    }

    AnlasCost? estimate;
    try {
      if (!useI2i) {
        _costPreviewI2iBatch = null;
        final single = estimateAnlasCost(
          width: largest.width,
          height: largest.height,
          steps: paramConfig.steps,
          sm: sm,
          smDyn: smDyn,
          tier: tier,
          subscriptionActive: subscriptionActive,
          model: paramConfig.model,
          opusUsageAvailable: opusUsageAvailable,
          nSamples: 1,
          preciseReferenceCount: preciseCount,
          vibeCount: vibeCount,
        );
        estimate = estimateSplitGroupAnlasCost(
          singleRequestCost: single,
          imagesPerPrompt: paramConfig.nSamples,
        );
      } else {
        final i2iRevision = i2i.planRevision;
        final transparentBg = _usesTransparentI2iBackground(paramConfig, i2i);
        final batch = await _prepareI2iBatch(
          config: i2i,
          targetWidth: largest.width,
          targetHeight: largest.height,
          transparentBackground: transparentBg,
        );
        if (batch != null) {
          _recordCostPreviewI2iBatch(
            i2i: i2i,
            revision: i2iRevision,
            width: largest.width,
            height: largest.height,
            transparent: transparentBg,
            batch: batch,
          );
          final base = estimateBatchAnlasCost(
            tiles: batch.plans
                .map((plan) => (width: plan.width, height: plan.height))
                .toList(),
            steps: paramConfig.steps,
            action: batch.plans.first.isInpaint ? 'infill' : 'img2img',
            strength: i2i.strength,
            sm: sm,
            smDyn: smDyn,
            tier: tier,
            subscriptionActive: subscriptionActive,
            model: effectiveGenerationModel(paramConfig.model,
                inpaint: batch.plans.first.isInpaint),
            opusUsageAvailable: opusUsageAvailable,
            nSamples: 1,
          );
          // Precise references and extra vibes are billed per request, so a
          // split mask pays them once per tile.
          final batchPreciseCount = payloadConfig
              .effectivePreciseReferences(
                model: paramConfig.model,
                isInpaint: batch.plans.first.isInpaint,
              )
              .length;
          final extraPerRequest = batchPreciseCount * preciseReferenceAnlas +
              max(0, vibeCount - freeVibeCount) * extraVibeAnlas;
          final singleRequest = AnlasCost(
            anlas: base.anlas + extraPerRequest * batch.plans.length,
            isFreeUnderOpus: base.isFreeUnderOpus && extraPerRequest == 0,
            perImageAnlas: base.perImageAnlas,
          );
          estimate = batch.isSplit
              ? singleRequest
              : estimateSplitGroupAnlasCost(
                  singleRequestCost: singleRequest,
                  imagesPerPrompt: paramConfig.nSamples,
                );
        }
      }
    } catch (_) {
      estimate = null;
    }
    if (estimate != null && vibeEncodingAnlas > 0) {
      estimate = AnlasCost(
        anlas: estimate.anlas + vibeEncodingAnlas,
        isFreeUnderOpus: false,
        perImageAnlas: estimate.perImageAnlas,
      );
    }
    if (epoch != _costEstimateEpoch) return;
    nextCostEstimate.value = estimate;
  }

  /// Refreshes the active account used for the pre-generation price display.
  /// Calls within one minute are coalesced. Generation uses this cached
  /// snapshot for pricing and never waits for an account query before sending.
  Future<void> refreshSubscriptionSnapshot() async {
    final settings = payloadConfig.settings;
    if (settings.debugApiEnabled) {
      settings.subscriptionTier = 0;
      settings.subscriptionActive = false;
      settings.subscriptionStatusKnown = true;
      settings.opusUsageAvailable = false;
      _settingsSubscriptionOwnerIdentity = null;
      return;
    }
    final tokens = settings.effectiveApiTokens;
    if (tokens.isEmpty ||
        tokens.first.token.isEmpty ||
        tokens.first.token == 'pst-abcd') {
      settings.subscriptionTier = 0;
      settings.subscriptionActive = false;
      settings.subscriptionStatusKnown = true;
      settings.opusUsageAvailable = false;
      _settingsSubscriptionOwnerIdentity = null;
      return;
    }
    final token = tokens.first.token;
    final proxy = settings.proxy;
    final apiBaseUrl = settings.apiBaseUrlForToken(token);
    final refreshIdentity = _subscriptionRefreshIdentity(settings, token);
    if (_displayedSubscriptionToken != refreshIdentity) {
      _displayedSubscriptionToken = refreshIdentity;
      _clearSharedSubscriptionFields(settings);
      _costEstimateKey = null;
      final cached = _freshSubscriptionSnapshot(token);
      if (cached != null) {
        _recordSubscriptionInfo(token, cached, identity: refreshIdentity);
      }
    }
    if (_subscriptionRefreshInFlight.contains(refreshIdentity)) return;
    final now = DateTime.now();
    final lastAttempt = _lastSubscriptionRefreshAttempts[refreshIdentity];
    if (lastAttempt != null &&
        now.difference(lastAttempt) < const Duration(minutes: 1)) {
      return;
    }
    _subscriptionRefreshInFlight.add(refreshIdentity);
    _lastSubscriptionRefreshAttempts[refreshIdentity] = now;
    try {
      final info = await _accountService.fetchSubscriptionForBase(
        token: token,
        proxy: proxy,
        apiBaseUrl: apiBaseUrl,
      );
      if (_disposed) return;
      final liveSettings = payloadConfig.settings;
      final isStillCurrent = identical(liveSettings, settings) &&
          liveSettings.effectiveApiTokens.firstOrNull?.token == token &&
          _subscriptionRefreshIdentity(liveSettings, token) == refreshIdentity;
      if (!isStillCurrent) return;
      if (info != null) {
        _recordSubscriptionInfo(token, info, identity: refreshIdentity);
      } else {
        _clearSharedSubscriptionFields(liveSettings);
      }
    } catch (_) {
      if (!_disposed) {
        final liveSettings = payloadConfig.settings;
        if (identical(liveSettings, settings) &&
            liveSettings.effectiveApiTokens.firstOrNull?.token == token &&
            _subscriptionRefreshIdentity(liveSettings, token) ==
                refreshIdentity) {
          _clearSharedSubscriptionFields(liveSettings);
        }
      }
    } finally {
      _subscriptionRefreshInFlight.remove(refreshIdentity);
    }
    _costEstimateKey = null;
    if (!_disposed) notifyListeners();
  }

  void _recordSubscriptionInfo(
    String token,
    SubscriptionInfo info, {
    String? identity,
  }) {
    final settings = payloadConfig.settings;
    final now = DateTime.now();
    final currentIdentity = _subscriptionRefreshIdentity(settings, token);
    final effectiveIdentity = identity ?? currentIdentity;
    _subscriptionSnapshots[effectiveIdentity] = info;
    _subscriptionSnapshotTimes[effectiveIdentity] = now;
    final displayToken = settings.effectiveApiTokens.firstOrNull?.token;
    if (token == displayToken && effectiveIdentity == currentIdentity) {
      settings.subscriptionTier = info.tier;
      settings.subscriptionActive = info.active;
      settings.subscriptionStatusKnown = true;
      settings.opusUsageAvailable =
          info.usage == null ? null : !info.usage!.isNegative;
      _settingsSubscriptionOwnerIdentity = currentIdentity;
    }
    if (info.anlas != null) {
      _lastAnlasBalances[effectiveIdentity] = info.anlas!;
      _lastAnlasBalanceTimes[effectiveIdentity] = now;
    }
  }

  void setCardsPerCol(int value) {
    payloadConfig.settings.generationPageColumnCount = value;
    notifyListeners();
  }

  void setResultDisplayMode(String value) {
    payloadConfig.settings.resultDisplayMode = value;
    notifyListeners();
  }

  void promptModeChanged() {
    _costEstimateKey = null;
    notifyListeners();
  }

  void advancedFeaturesChanged() {
    _costEstimateKey = null;
    notifyListeners();
  }

  void setRandomSeedEnabled(bool? value) {
    if (value == null) return;
    payloadConfig.paramConfig.randomSeed = value;
    notifyListeners();
  }

  void setSeed(String value) {
    final normalizedValue = value.trim();
    if (normalizedValue.isEmpty) {
      payloadConfig.paramConfig.seed = null;
      notifyListeners();
      return;
    }
    final parseResult = int.tryParse(normalizedValue);
    if (parseResult == null) return;
    payloadConfig.paramConfig.seed = parseResult;
    notifyListeners();
  }

  void removeSize(GenerationSize size) {
    final sizes = payloadConfig.paramConfig.sizes;
    if (sizes.length == 1) return;
    payloadConfig.paramConfig.sizes = List.of(sizes)..remove(size);
    notifyListeners();
  }

  void addSize(GenerationSize size) {
    final sizes = payloadConfig.paramConfig.sizes;
    if (sizes.contains(size)) return;
    payloadConfig.paramConfig.sizes = List.of(sizes)..add(size);
    notifyListeners();
  }

  UserInputValidationResult<GenerationSize> addManualSize(
    String width,
    String height,
  ) {
    final result = validateManualGenerationSize(width, height);
    final size = result.value;
    if (size != null) addSize(size);
    return result;
  }

  void setGenerationInterval(String value) {
    final parseResult = int.tryParse(value);
    if (parseResult == null || parseResult < 0) return;
    payloadConfig.generationIntervalSec = parseResult;
    if (GetIt.I.isRegistered<ConfigService>()) {
      GetIt.I<ConfigService>().saveConfig(payloadConfig.toJson());
    }
    notifyListeners();
  }

  int get generationCount => payloadConfig.generationCount;
  int get generationIntervalSec => payloadConfig.generationIntervalSec;

  bool get lockToAllCombinations =>
      payloadConfig.isEffectiveLockToAllCombinations;

  int get totalCombinations => payloadConfig.totalCombinations;
  BigInt get totalCombinationCycle => payloadConfig.totalCombinationCycle;
  bool get allCombinationsTooLarge =>
      payloadConfig.totalCombinationTaskCount == null;

  void setLockToAllCombinations(bool value) {
    payloadConfig.lockToAllCombinations = value;
    final count = value ? payloadConfig.totalCombinationTaskCount : null;
    if (count != null) {
      setGenerationCount(count.toString());
    } else if (GetIt.I.isRegistered<ConfigService>()) {
      GetIt.I<ConfigService>().saveConfig(payloadConfig.toJson());
    }
    notifyListeners();
  }

  void setGenerationCount(String value) {
    final parseResult = int.tryParse(value);
    if (parseResult == null || parseResult < 0) return;
    payloadConfig.generationCount = parseResult;
    if (GetIt.I.isRegistered<ConfigService>()) {
      GetIt.I<ConfigService>().saveConfig(payloadConfig.toJson());
    }
    notifyListeners();
  }

  bool get canEditNSamples =>
      !isGenerationBusy(commandStatus: commandStatus, generation: this) &&
      activeBatchTool == null &&
      !isSavingNSamples;

  int get nSamples => payloadConfig.paramConfig.nSamples;

  static String? _readConfigUuid(ConfigService store) {
    try {
      return store.currentUuid;
    } catch (_) {
      return null;
    }
  }

  /// Captures the active config/scheme/profile identity so async saves and
  /// open UI dialogs never commit across an external target change.
  Object captureNSamplesTarget() {
    final config = payloadConfig;
    final uuid = GetIt.I.isRegistered<ConfigService>()
        ? _readConfigUuid(GetIt.I<ConfigService>())
        : null;
    return _NSamplesTargetSnapshot(
      payloadConfig: config,
      configUuid: uuid,
      target: config.generationTarget,
      scheme: config.currentPromptScheme,
      activeProfile: config.activeProfile,
      paramConfig: config.paramConfig,
    );
  }

  int? beginNSamplesDrag() {
    if (!canEditNSamples) return null;
    final startConfig = payloadConfig;
    final startParamConfig = startConfig.paramConfig;
    _uncommittedNSamplesOrigin[startParamConfig] ??= startParamConfig.nSamples;
    _dragStartTarget = captureNSamplesTarget();
    final sessionId = ++_dragSessionSeq;
    _activeDragSessionId = sessionId;
    if (!_isDraggingNSamples) {
      _isDraggingNSamples = true;
      notifyListeners();
    }
    return sessionId;
  }

  void cancelNSamplesDrag({bool notify = true}) {
    if (!_isDraggingNSamples && _activeDragSessionId == null) return;
    final startTarget = _dragStartTarget;
    _isDraggingNSamples = false;
    _dragStartTarget = null;
    _activeDragSessionId = null;
    if (startTarget is _NSamplesTargetSnapshot) {
      final startParamConfig = startTarget.paramConfig;
      final origin = _uncommittedNSamplesOrigin[startParamConfig];
      if (origin != null) {
        startParamConfig.nSamples = origin;
        _uncommittedNSamplesOrigin[startParamConfig] = null;
        _nSamplesRevisionByConfig[startParamConfig] =
            (_nSamplesRevisionByConfig[startParamConfig] ?? 0) + 1;
      }
      if (!_disposed &&
          identical(payloadConfig, startTarget.payloadConfig) &&
          identical(payloadConfig.paramConfig, startParamConfig)) {
        if (notify) {
          _costEstimateKey = null;
          refreshCostEstimate();
          payloadConfig.notifyExternalChange();
          notifyListeners();
        } else {
          Future<void>.microtask(() {
            if (_disposed) return;
            _costEstimateKey = null;
            refreshCostEstimate();
            payloadConfig.notifyExternalChange();
            notifyListeners();
          });
        }
        return;
      }
    }
    if (notify && !_disposed) {
      notifyListeners();
    } else if (!_disposed) {
      Future<void>.microtask(() {
        if (!_disposed) notifyListeners();
      });
    }
  }

  bool updateNSamplesDrag(int sessionId, int value) {
    if (_disposed ||
        !_isDraggingNSamples ||
        _activeDragSessionId != sessionId ||
        _dragStartTarget == null) {
      return false;
    }
    if (captureNSamplesTarget() != _dragStartTarget || !canEditNSamples) {
      cancelNSamplesDrag();
      return false;
    }
    final startConfig = payloadConfig;
    final startParamConfig = startConfig.paramConfig;
    final clamped =
        value.clamp(ParamConfig.minNSamples, ParamConfig.maxNSamples);
    _nSamplesRevisionByConfig[startParamConfig] =
        (_nSamplesRevisionByConfig[startParamConfig] ?? 0) + 1;
    startParamConfig.nSamples = clamped;
    _costEstimateKey = null;
    refreshCostEstimate();
    startConfig.notifyExternalChange();
    notifyListeners();
    return true;
  }

  Future<bool> commitNSamplesDrag(
    int value, {
    int? dragSessionId,
    VoidCallback? onSaveError,
  }) async {
    if (!_isDraggingNSamples) {
      return false;
    }
    if (dragSessionId != null && _activeDragSessionId != dragSessionId) {
      return false;
    }
    final dragTarget = _dragStartTarget;
    final busyOrBlocked =
        isGenerationBusy(commandStatus: commandStatus, generation: this) ||
            activeBatchTool != null;
    final targetChanged =
        dragTarget != null && captureNSamplesTarget() != dragTarget;
    if (busyOrBlocked || targetChanged) {
      _isDraggingNSamples = false;
      _dragStartTarget = null;
      _activeDragSessionId = null;
      if (dragTarget is _NSamplesTargetSnapshot) {
        final startParamConfig = dragTarget.paramConfig;
        final origin = _uncommittedNSamplesOrigin[startParamConfig];
        if (origin != null) {
          startParamConfig.nSamples = origin;
          _uncommittedNSamplesOrigin[startParamConfig] = null;
          _nSamplesRevisionByConfig[startParamConfig] =
              (_nSamplesRevisionByConfig[startParamConfig] ?? 0) + 1;
        }
        if (!_disposed &&
            identical(payloadConfig, dragTarget.payloadConfig) &&
            identical(payloadConfig.paramConfig, startParamConfig)) {
          _costEstimateKey = null;
          refreshCostEstimate();
          payloadConfig.notifyExternalChange();
        }
      }
      notifyListeners();
      if (targetChanged) {
        onSaveError?.call();
      }
      return false;
    }
    _savingNSamplesCount++;
    _isDraggingNSamples = false;
    _dragStartTarget = null;
    _activeDragSessionId = null;
    try {
      final startConfig = payloadConfig;
      final startParamConfig = startConfig.paramConfig;
      final previousValue = startParamConfig.nSamples;
      final clamped =
          value.clamp(ParamConfig.minNSamples, ParamConfig.maxNSamples);
      final rollbackValue =
          _uncommittedNSamplesOrigin[startParamConfig] ?? previousValue;
      final editRevision =
          (_nSamplesRevisionByConfig[startParamConfig] ?? 0) + 1;
      _nSamplesRevisionByConfig[startParamConfig] = editRevision;
      startParamConfig.nSamples = clamped;
      _costEstimateKey = null;
      refreshCostEstimate();
      startConfig.notifyExternalChange();
      notifyListeners();
      return await _persistNSamplesSnapshot(
        startTarget: captureNSamplesTarget(),
        startConfig: startConfig,
        startParamConfig: startParamConfig,
        rollbackValue: rollbackValue,
        editRevision: editRevision,
        onSaveError: onSaveError,
        alreadyCountedSaving: true,
      );
    } finally {
      _savingNSamplesCount--;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<bool> setNSamples(
    int value, {
    bool save = true,
    VoidCallback? onSaveError,
  }) async {
    if (!canEditNSamples) return false;
    final startConfig = payloadConfig;
    final startParamConfig = startConfig.paramConfig;
    final previousValue = startParamConfig.nSamples;
    final clamped =
        value.clamp(ParamConfig.minNSamples, ParamConfig.maxNSamples);
    final rollbackValue =
        _uncommittedNSamplesOrigin[startParamConfig] ?? previousValue;
    if (!save) {
      _uncommittedNSamplesOrigin[startParamConfig] ??= previousValue;
    }
    final editRevision = (_nSamplesRevisionByConfig[startParamConfig] ?? 0) + 1;
    _nSamplesRevisionByConfig[startParamConfig] = editRevision;
    startParamConfig.nSamples = clamped;
    _costEstimateKey = null;
    refreshCostEstimate();
    startConfig.notifyExternalChange();
    notifyListeners();
    if (!save) return true;
    return _persistNSamplesSnapshot(
      startTarget: captureNSamplesTarget(),
      startConfig: startConfig,
      startParamConfig: startParamConfig,
      rollbackValue: rollbackValue,
      editRevision: editRevision,
      onSaveError: onSaveError,
    );
  }

  Future<bool> persistNSamples({VoidCallback? onSaveError}) {
    final startConfig = payloadConfig;
    final startParamConfig = startConfig.paramConfig;
    final rollbackValue = _uncommittedNSamplesOrigin[startParamConfig] ??
        startParamConfig.nSamples;
    final editRevision = _nSamplesRevisionByConfig[startParamConfig] ?? 0;
    return _persistNSamplesSnapshot(
      startTarget: captureNSamplesTarget(),
      startConfig: startConfig,
      startParamConfig: startParamConfig,
      rollbackValue: rollbackValue,
      editRevision: editRevision,
      onSaveError: onSaveError,
    );
  }

  Future<bool> _persistNSamplesSnapshot({
    required Object startTarget,
    required PayloadConfig startConfig,
    required ParamConfig startParamConfig,
    required int rollbackValue,
    required int editRevision,
    VoidCallback? onSaveError,
    bool alreadyCountedSaving = false,
  }) async {
    if (!GetIt.I.isRegistered<ConfigService>()) {
      if ((_nSamplesRevisionByConfig[startParamConfig] ?? 0) == editRevision) {
        _uncommittedNSamplesOrigin[startParamConfig] = null;
      }
      return true;
    }
    final store = GetIt.I<ConfigService>();
    bool isFresh() =>
        !_disposed &&
        GetIt.I.isRegistered<PayloadConfig>() &&
        captureNSamplesTarget() == startTarget;

    void rollbackIfCurrentEdit() {
      if ((_nSamplesRevisionByConfig[startParamConfig] ?? 0) != editRevision) {
        return;
      }
      startParamConfig.nSamples = rollbackValue;
      _uncommittedNSamplesOrigin[startParamConfig] = null;
      if (!_disposed &&
          GetIt.I.isRegistered<PayloadConfig>() &&
          identical(payloadConfig, startConfig) &&
          identical(payloadConfig.paramConfig, startParamConfig)) {
        _costEstimateKey = null;
        refreshCostEstimate();
        startConfig.notifyExternalChange();
        notifyListeners();
      }
    }

    final previousSave = _nSamplesSaveTail;
    final gate = Completer<void>();
    _nSamplesSaveTail = gate.future;
    if (!alreadyCountedSaving) {
      _savingNSamplesCount++;
      notifyListeners();
    }
    try {
      await previousSave;
      if (!isFresh()) {
        rollbackIfCurrentEdit();
        onSaveError?.call();
        return false;
      }
      final snapshot = startConfig.toJson();
      await store.saveConfigIfFresh(snapshot, isFresh: isFresh);
      if (!isFresh()) {
        rollbackIfCurrentEdit();
        onSaveError?.call();
        return false;
      }
      if ((_nSamplesRevisionByConfig[startParamConfig] ?? 0) == editRevision) {
        _uncommittedNSamplesOrigin[startParamConfig] = null;
      }
      return true;
    } catch (_) {
      rollbackIfCurrentEdit();
      onSaveError?.call();
      return false;
    } finally {
      if (!alreadyCountedSaving) {
        _savingNSamplesCount--;
        if (!_disposed) {
          notifyListeners();
        }
      }
      gate.complete();
    }
  }

  bool _appendCardCommand(Command<void, InfoCardContent> command) {
    while (commandList.length >= infoCardContentListLength) {
      if (!_currentRunSaveToLocalOutput &&
          commandStatus.isGenerationActive.value &&
          _currentRunMemoryCards.contains(commandList.first)) {
        _currentRunMemoryCapacityReached = true;
        _scheduler?.requestStop();
        return false;
      }
      commandStatus.removeProgress(commandList.removeAt(0));
    }
    commandList.add(command);
    if (commandStatus.isGenerationActive.value) {
      _currentRunProducedCardCount++;
      if (!_currentRunSaveToLocalOutput) {
        _currentRunMemoryCards.add(command);
      }
    }
    return true;
  }

  void addAndRunCommand(Command<void, InfoCardContent> command) {
    if (!_appendCardCommand(command)) {
      return;
    }
    notifyListeners();
    command();
  }

  void _completePromptGroupRollIfPending(int groupNumber) {
    final group = _promptGroups[groupNumber];
    if (group != null && !group.promptRollCompleter.isCompleted) {
      group.promptRollCompleter.complete();
    }
  }

  void _discardRejectedScheduledCommand({
    required Command<void, InfoCardContent> command,
    required GenerationLease? lease,
    required int workerIndex,
  }) {
    commandStatus.removeProgress(command);
    if (lease != null) {
      _inFlightBgRemovalTasks.remove(lease.taskNumber);
      final task = _logicalTasks[lease.taskNumber];
      if (task != null && identical(task.cardCommand, command)) {
        task.cardCommand = null;
      }
      _scheduler?.cancel(lease);
      _completePromptGroupRollIfPending(
          _groupNumberForSubTask(lease.taskNumber));
    }
    if (workerIndex == 0) {
      if (identical(currentCommand, command)) currentCommand = null;
    } else {
      final state = _extraWorkers[workerIndex];
      if (state != null && identical(state.command, command)) {
        state.command = null;
      }
    }
    if (!_disposed) notifyListeners();
    _finishScheduledBatchIfNeeded();
  }

  void addLoremInfoCardContent() async {
    // Async command as image requires loading
    commandFunc() async {
      await Future.delayed(const Duration(milliseconds: 500));
      final random = Random();
      final bytes = Uint8List.sublistView(
        await rootBundle.load('assets/appicon.png'),
      );
      return InfoCardContent(
        title:
            '#${commandList.length}: ${loremIpsum(words: random.nextInt(3) + 3, initWithLorem: true)}',
        info: loremIpsum(words: random.nextInt(300), initWithLorem: true),
        additionalInfo: {"Random Seed": random.nextInt(1 << 31)},
        imageBytes: random.nextInt(2) == 1 ? null : bytes,
      );
    }

    // Skip if active command exists
    if (currentCommand != null && currentCommand!.isExecuting.value) return;
    final command = Command.createAsyncNoParam(
      commandFunc,
      initialValue: InfoCardContent.fromEmpty(),
    );
    currentCommand = command;
    addAndRunCommand(command);
  }

  String _tokenForWorker(int workerIndex) {
    if (_activeBatch != null && workerIndex < _activeTokens.length) {
      return _activeTokens[workerIndex];
    }
    final tokens = payloadConfig.settings.effectiveApiTokens;
    // One-off actions (Generate once, Enhance, Director Tools) do not create
    // batch workers. Prefer an eligible account for the current request.
    final preferred = tokens.where((entry) {
      if (!isTokenEligibleForCurrentGeneration(entry.token)) return false;
      final cost = estimateCurrentGenerationCostForToken(entry.token);
      if (cost > 0) {
        final balance = _lastAnlasBalanceFor(entry.token);
        return balance == null || balance > 0;
      }
      return true;
    }).firstOrNull;
    if (preferred != null && preferred.token.isNotEmpty) {
      return preferred.token;
    }
    final anyEligible = tokens
        .where((entry) => isTokenEligibleForCurrentGeneration(entry.token))
        .firstOrNull;
    if (anyEligible != null && anyEligible.token.isNotEmpty) {
      return anyEligible.token;
    }
    return tokens.firstOrNull?.token ?? payloadConfig.settings.apiKey;
  }

  /// Runs a split-mask inpaint: every focus tile is requested and composited
  /// onto the same canvas. Overlapping tiles run one after another so each
  /// sees the previous result; non-overlapping grid tiles run concurrently,
  /// capped like the reference implementation.
  Future<Uint8List> _runSplitInpaint({
    required I2iRequestBatch batch,
    required PayloadGenerationResult basePayloadResult,
    required Future<Uint8List> Function(Map<String, dynamic>) sendPlan,
    required Map<int, Uint8List> completedTiles,
  }) async {
    const maxTileConcurrency = 4;
    final useCase = PrepareI2iRequestUseCase(
      config: payloadConfig.i2iConfig,
      transparentBackground: (basePayloadResult.payload['model'] as String)
          .contains('diffusion-5'),
    );
    var canvas = useCase.newCompositeCanvas(
      baseImageB64: batch.compositeBaseImageB64,
    );
    Object? failure;
    if (batch.serial) {
      // Replaying cached tiles also reconstructs the exact source canvas for
      // the next overlapping tile. A paid success never enters sendPlan again.
      try {
        for (final (index, plan) in batch.plans.indexed) {
          var response = completedTiles[index];
          if (response == null) {
            final requestPlan = index == 0
                ? plan
                : await useCase.rebaseFocusPlanInBackground(
                    canvas: canvas, plan: plan);
            response =
                await sendPlan(GeneratePayloadUseCase.applyI2iPlanToPayload(
              basePayloadResult.payload,
              requestPlan,
            ));
            completedTiles[index] = response;
          }
          canvas = await useCase.blendInpaintTileInBackground(
              canvas: canvas, responseBytes: response, plan: plan);
        }
      } catch (error) {
        failure = error;
      }
    } else {
      final missing = [
        for (var i = 0; i < batch.plans.length; i++)
          if (!completedTiles.containsKey(i)) i
      ];
      try {
        for (var start = 0;
            start < missing.length;
            start += maxTileConcurrency) {
          // Future.wait waits for every submitted sibling, including failures.
          // Record each success independently before the group can throw.
          await Future.wait(
              missing.skip(start).take(maxTileConcurrency).map((index) async {
            final response =
                await sendPlan(GeneratePayloadUseCase.applyI2iPlanToPayload(
              basePayloadResult.payload,
              batch.plans[index],
            ));
            completedTiles[index] = response;
          }));
        }
      } catch (error) {
        failure = error;
      }
      for (var index = 0; index < batch.plans.length; index++) {
        final response = completedTiles[index];
        if (response != null) {
          canvas = await useCase.blendInpaintTileInBackground(
              canvas: canvas,
              responseBytes: response,
              plan: batch.plans[index]);
        }
      }
    }
    if (failure != null && completedTiles.isEmpty) throw failure;
    final sources = <Uint8List>[...completedTiles.values];
    if (batch.compositeBaseImageB64 != null) {
      try {
        sources.add(base64Decode(batch.compositeBaseImageB64!));
      } catch (_) {}
    }
    final bytes = await useCase.finishCompositeInBackground(
      canvas: canvas,
      responseBytes: sources.firstOrNull ?? Uint8List(0),
      metadataSources: sources,
    );
    if (failure != null) {
      throw _PartialInpaintFailure(failure, bytes, completedTiles.length);
    }
    return bytes;
  }

  String? _tokenLabelForWorker(int workerIndex) {
    if (_activeTokenLabels.toSet().length <= 1) return null;
    if (workerIndex < _activeTokenLabels.length) {
      return _activeTokenLabels[workerIndex];
    }
    return null;
  }

  /// Builds the actual generation command for one attempt. Overridable in
  /// tests to avoid network access.
  ///
  /// [presetBatch] bypasses the Img2Img config entirely and sends the given
  /// request batch instead — used by Enhance, whose source image lives in its
  /// own config.
  @visibleForTesting
  Command<void, InfoCardContent> createGenerationCommand({
    required int workerIndex,
    I2iRequestBatch? presetBatch,
    int? seedOverride,
    String promptSuffix = '',
    EnhanceRequestOptions? enhanceOptions,
    BatchToolSnapshot? toolSnapshot,
  }) {
    final promptTokenTicket =
        PromptTokenSnapshots.instance.begin(payloadConfig);
    final enhanceFingerprint = enhanceOptions == null || toolSnapshot != null
        ? null
        : _enhancePreparationFingerprint();
    final batchAccounting = _activeBatch;
    final stopRevision = _stopRevision;
    bool shouldSend() => !_disposed && stopRevision == _stopRevision;
    final token = _tokenForWorker(workerIndex);
    final scheduledLease = _leaseForWorker(workerIndex);
    final schedulerContext = _scheduler;
    final logicalTask = scheduledLease == null
        ? null
        : _logicalTasks.putIfAbsent(
            scheduledLease.taskNumber,
            _LogicalGenerationTask.new,
          );
    final _PromptGroupState? promptGroup =
        (scheduledLease != null && toolSnapshot == null && presetBatch == null)
            ? _promptGroups[_groupNumberForSubTask(scheduledLease.taskNumber)]
            : null;
    final int? sampleIndexInGroup = scheduledLease == null
        ? null
        : _sampleIndexForSubTask(scheduledLease.taskNumber);
    final requestTimestamp = commandStatus.generationTimestamp;
    final requestNumber = promptGroup?.groupNumber ??
        scheduledLease?.taskNumber ??
        commandStatus.currentGenerationCount;
    final tokenLabel = _tokenLabelForWorker(workerIndex);
    final acceptedSettings = payloadConfig.settings;
    final saveToLocalOutput =
        scheduledLease != null || commandStatus.isGenerationActive.value
            ? _currentRunSaveToLocalOutput
            : true;
    final storagePolicy = _storagePolicySnapshot(
      acceptedSettings,
      saveToLocalOutput: saveToLocalOutput,
    );
    final acceptedProxy = acceptedSettings.proxy;
    int? startingBalance;
    DateTime? startingBalanceTime;
    _SettlementEndpointSnapshot? startingSettlementEndpoint;
    var vibeExtractionAnlas = 0;
    late final Command<void, InfoCardContent> command;

    commandFunc() async {
      final settings = payloadConfig.settings;
      final directorBatch = toolSnapshot?.kind == BatchToolKind.director;
      final endpoint = directorBatch
          ? settings.apiEndpointForToken(token, '/ai/augment-image')
          : settings.debugApiEnabled
              ? settings.debugApiPath
              : settings.apiEndpointForToken(token, '/ai/generate-image');
      final requestApiBaseUrl = settings.apiBaseUrlForToken(token);
      final requestIdentity =
          '$requestApiBaseUrl\u0000$token\u0000$acceptedProxy';
      final capturedEndpoint = _SettlementEndpointSnapshot(
        proxy: acceptedProxy,
        apiBaseUrl: requestApiBaseUrl,
        identity: requestIdentity,
      );
      startingSettlementEndpoint = capturedEndpoint;
      if (batchAccounting != null) {
        final batchEndpoint = batchAccounting.endpoints[token];
        if (batchEndpoint == null) {
          batchAccounting.endpoints[token] = capturedEndpoint;
        } else if (batchEndpoint.identity != requestIdentity) {
          batchAccounting.endpointChangedTokens.add(token);
        }
      }
      startingBalance = _lastAnlasBalances[requestIdentity];
      startingBalanceTime = _lastAnlasBalanceTimes[requestIdentity];
      batchAccounting?.activeRequests++;

      PayloadGenerationResult? payloadResult;
      I2iRequestBatch? i2iBatch;
      GenerationDiagnosticContext? diagnosticContext;
      final receivedResponses = <ReceivedGenerationResponse>[];
      void markOutcomeUnknown(NovelAiApiException error) {
        if (_disposed) return;
        final card = logicalTask?.cardCommand ?? command;
        card.value = InfoCardContent(
          title: tr('generation_outcome_unknown'),
          info: error.toString(),
          additionalInfo:
              payloadResult == null ? {} : digestPayloadResult(payloadResult),
          tokenLabel: tokenLabel,
          receivedResponses: List.unmodifiable(receivedResponses),
        );
        commandStatus.setOutcomeUnknown(card,
            message: error.toString(), phase: GenerationOutcomePhase.unknown);
        if (scheduledLease != null) {
          schedulerContext?.suspendOutcome(scheduledLease);
        }
        if (identical(schedulerContext, _scheduler)) {
          if (workerIndex == 0 && identical(currentCommand, command)) {
            _primaryWorkerPaused = true;
            currentCommand = null;
            _primaryLease = null;
          } else {
            final state = _extraWorkers[workerIndex];
            if (state != null && identical(state.command, command)) {
              state.paused = true;
              state.command = null;
              state.lease = null;
            }
          }
          _wakeIdleWorkers();
          _finishScheduledBatchIfNeeded();
        } else if (scheduledLease == null &&
            identical(currentCommand, command)) {
          currentCommand = null;
        }
        if (!_disposed) notifyListeners();
      }

      final enhanceModel = enhanceOptions == null
          ? null
          : payloadConfig.enhanceConfig.sourceModel;
      try {
        if (promptGroup == null) {
          vibeExtractionAnlas = toolSnapshot != null
              ? 0
              : await ensureVibeEncodings(
                  token: token,
                  modelOverride: enhanceModel,
                  isInpaint: presetBatch?.plans.first.isInpaint,
                  shouldContinue: shouldSend,
                  endpoint: settings.debugApiEnabled
                      ? EncodeVibeUseCase.endpointForDebugGenerationPath(
                          endpoint)
                      : settings.apiEndpointForToken(token, '/ai/encode-vibe'),
                );
        }

        if (enhanceFingerprint != null &&
            enhanceFingerprint != _enhancePreparationFingerprint()) {
          throw const RequestNotSentException();
        }

        // Retry the exact random prompt/seed only while every input that can
        // affect the request is still compatible with the cached payload.
        // A failed request must never pin a removed/replaced reference image,
        // I2I plan, model, prompt, seed, or generation parameter for later runs.
        if (toolSnapshot != null) {
          payloadResult = logicalTask?.cachedPayloadResult ??
              _buildToolPayload(toolSnapshot);
          i2iBatch = toolSnapshot.enhanceBatch;
          if (logicalTask != null) {
            logicalTask.cachedPayloadResult = payloadResult;
            logicalTask.cachedI2iBatch = i2iBatch;
          }
        } else if (presetBatch != null) {
          i2iBatch = presetBatch;
          final preparedReferences =
              await _preparePreciseReferencesForGeneration(
            model: enhanceModel ?? payloadConfig.paramConfig.model,
            isInpaint: i2iBatch.plans.first.isInpaint,
            token: token,
          );
          if (!shouldSend() ||
              (enhanceFingerprint != null &&
                  enhanceFingerprint != _enhancePreparationFingerprint())) {
            throw const RequestNotSentException();
          }
          payloadResult = GeneratePayloadUseCase(
            preparedPreciseReferenceImages: preparedReferences,
            payloadConfig: payloadConfig,
            i2iPlan: i2iBatch.plans.first,
            seedOverride: seedOverride,
            promptSuffix: promptSuffix,
            enhanceOptions: enhanceOptions,
            applyPlainI2iCompatibilityFields: enhanceOptions != null,
          )();
        } else if (promptGroup != null &&
            scheduledLease != null &&
            sampleIndexInGroup != null) {
          late final _PreparedGroupTemplate template;
          while (true) {
            try {
              template = await _getOrBuildGroupTemplate(
                group: promptGroup,
                token: token,
                endpoint: endpoint,
                shouldSend: shouldSend,
              );
              break;
            } on _GroupTemplateFailure catch (failure) {
              if (failure.ownerToken == token || !shouldSend()) {
                Error.throwWithStackTrace(failure.cause, StackTrace.current);
              }
            }
          }
          if (!promptGroup.vibeAnlasAttributed) {
            vibeExtractionAnlas = template.vibeExtractionAnlas;
          }
          i2iBatch = template.i2iBatch;
          diagnosticContext = template.diagnosticContext;
          payloadResult = _cloneGroupVariantPayload(
            template: template,
            sampleIndex: sampleIndexInGroup,
          );
        } else {
          final currentFingerprint = _generationRetryFingerprint();
          final cachedPayload = _getCachedPayload(workerIndex);
          final canReuseCache = cachedPayload != null &&
              _getCachedRetryFingerprint(workerIndex) == currentFingerprint;
          if (canReuseCache) {
            payloadResult = cachedPayload;
            i2iBatch = _getCachedBatch(workerIndex);
            diagnosticContext = _getCachedDiagnosticContext(workerIndex);
          } else {
            if (cachedPayload != null) {
              _setCachedPayload(workerIndex, null, null);
            }

            // I2I preparation may yield. If the user edits its image, mask,
            // frame, size, or any other request input meanwhile, discard that
            // obsolete plan and prepare again from the newest state.
            while (true) {
              vibeExtractionAnlas += await ensureVibeEncodings(
                token: token,
                shouldContinue: shouldSend,
                endpoint: settings.debugApiEnabled
                    ? EncodeVibeUseCase.endpointForDebugGenerationPath(endpoint)
                    : settings.apiEndpointForToken(token, '/ai/encode-vibe'),
              );
              final buildFingerprint = _generationRetryFingerprint();
              i2iBatch = null;
              final preparationStopwatch = Stopwatch()..start();
              final i2iConfig = payloadConfig.i2iConfig;
              final correlationId = payloadConfig.i2iEnabled &&
                      i2iConfig.hasImage &&
                      _apiService.diagnosticsEnabled
                  ? _apiService.createDiagnosticCorrelationId()
                  : null;
              if (correlationId != null) {
                _apiService.recordDiagnostic(GenerationPerformanceEvent(
                  correlationId: correlationId,
                  stage: GenerationPerformanceStage.preparationStarted,
                ));
              }
              if (payloadConfig.i2iEnabled && i2iConfig.hasImage) {
                final target = i2iConfig.requestSize;
                try {
                  await _preparationFeedbackBarrier();
                  if (!shouldSend()) throw const RequestNotSentException();
                  i2iBatch = await _prepareI2iBatch(
                    config: i2iConfig,
                    targetWidth: target.width,
                    targetHeight: target.height,
                    transparentBackground: _usesTransparentI2iBackground(
                      payloadConfig.paramConfig,
                      i2iConfig,
                    ),
                  );
                } catch (_) {
                  preparationStopwatch.stop();
                  if (correlationId != null) {
                    _apiService.recordDiagnostic(GenerationPerformanceEvent(
                      correlationId: correlationId,
                      stage: GenerationPerformanceStage.failed,
                      elapsedMicroseconds:
                          preparationStopwatch.elapsedMicroseconds,
                      errorClass: 'local_preparation',
                    ));
                  }
                  rethrow;
                }
              }
              preparationStopwatch.stop();
              if (buildFingerprint != _generationRetryFingerprint()) {
                continue;
              }
              final plan = i2iBatch?.plans.first;
              final preparedReferences =
                  await _preparePreciseReferencesForGeneration(
                model: payloadConfig.paramConfig.model,
                isInpaint: plan?.isInpaint ?? false,
                token: token,
              );
              if (!shouldSend()) throw const RequestNotSentException();
              if (buildFingerprint != _generationRetryFingerprint()) continue;
              payloadResult = GeneratePayloadUseCase(
                payloadConfig: payloadConfig,
                i2iPlan: plan,
                preparedPreciseReferenceImages: preparedReferences,
              )();
              if (buildFingerprint != _generationRetryFingerprint()) {
                continue;
              }
              diagnosticContext = i2iBatch == null
                  ? null
                  : _newDiagnosticContext(
                      correlationId: correlationId,
                      preparationMicroseconds:
                          preparationStopwatch.elapsedMicroseconds,
                      batch: i2iBatch,
                    );
              if (diagnosticContext != null) {
                _apiService.recordDiagnostic(GenerationPerformanceEvent(
                  correlationId: diagnosticContext.correlationId,
                  stage: GenerationPerformanceStage.preparationCompleted,
                  elapsedMicroseconds:
                      diagnosticContext.preparationMicroseconds,
                  normalizedImageBytes: diagnosticContext.normalizedImageBytes,
                ));
              }
              _setCachedPayload(
                workerIndex,
                payloadResult,
                i2iBatch,
                retryFingerprint: buildFingerprint,
                diagnosticContext: diagnosticContext,
              );
              break;
            }
          }
        }
        if (toolSnapshot == null && promptGroup == null) {
          _applyCurrentVibesToPayload(payloadResult,
              modelOverride: enhanceModel);
        }
        if (!directorBatch) {
          final rawParameters = payloadResult.payload['parameters'];
          if (rawParameters is Map<String, dynamic>) {
            rawParameters['n_samples'] = 1;
          }
        }

        final parameters = payloadResult.payload['parameters'] as Map?;
        final references = parameters?['director_reference_images'] as List?;
        _validatePreciseReferenceCount(references?.length ?? 0, token);

        final estimatedGenerationCost = _estimateResultAnlas(
          token: token,
          payloadResult: payloadResult,
          batch: i2iBatch,
          vibeExtractionAnlas: 0,
          subscriptionIdentity: requestIdentity,
        );
        final totalEstimatedCost =
            estimatedGenerationCost + vibeExtractionAnlas;
        if (!settings.debugApiEnabled) {
          if (totalEstimatedCost > 0 && !settings.allowsPointsForToken(token)) {
            throw NovelAiApiException(
              tr('api_token_points_blocked_error'),
              statusCode: 403,
            );
          }
          if (totalEstimatedCost == 0 && !settings.allowsFreeForToken(token)) {
            throw NovelAiApiException(
              tr('api_token_free_blocked_error'),
              statusCode: 403,
            );
          }
          if (_hasFreshInsufficientBalance(token, totalEstimatedCost)) {
            throw const NovelAiApiException(
              'The freshly refreshed Anlas balance is insufficient for this '
              'estimated request.',
              statusCode: 402,
            );
          }
        }

        final headers = payloadConfig.getHeadersForToken(token);
        String? incompleteResponseWarning;
        // Inpaint results are blended locally as PNG and Director Tools use a
        // separate endpoint, so only plain generation/I2I/Enhance responses
        // arrive as WebP. Takoma forwards `image_format` like NovelAI.
        final firstI2iPlan = i2iBatch?.plans.firstOrNull;
        final requestsOfficialWebp = storagePolicy.requestOfficialWebp &&
            !directorBatch &&
            !(i2iBatch?.isSplit ?? false) &&
            i2iBatch?.compositeBaseImageB64 == null &&
            firstI2iPlan?.composite == null &&
            firstI2iPlan?.isInpaint != true;
        Future<ProcessedResponseImages> sendPlanImages(
          Map<String, dynamic> planPayload,
        ) async {
          if (!shouldSend()) throw const RequestNotSentException();
          final payload = requestsOfficialWebp
              ? _withOfficialWebpImageFormat(planPayload)
              : planPayload;
          // Preparing a large set of PR parts must not stall the UI.
          final takomaRequest = !settings.isTakomaToken(token)
              ? null
              : references?.isNotEmpty == true
                  ? await compute(TakomaGenerationRequestUseCase.build, payload)
                  : TakomaGenerationRequestUseCase.build(payload);
          if (!shouldSend()) throw const RequestNotSentException();
          if (!directorBatch) {
            PromptTokenSnapshots.instance
                .record(payloadConfig, promptTokenTicket, payload);
          }
          batchAccounting?.sentRequests.update(
            token,
            (value) => value + 1,
            ifAbsent: () => 1,
          );
          final request = ApiRequest(
            endpoint: endpoint,
            proxy: acceptedProxy,
            headers: headers,
            payload: takomaRequest?.payload ?? payload,
            multipart: takomaRequest?.multipart,
            diagnosticContext: diagnosticContext,
            shouldSend: shouldSend,
          );
          final response = await _apiService.fetchData(request);
          final data = ApiService.requireSuccessfulData(
            response,
            operation: 'generate the image',
          );
          receivedResponses.add(ReceivedGenerationResponse(
            logicalTaskId:
                'generation:${requestTimestamp.microsecondsSinceEpoch}:'
                '${scheduledLease?.taskNumber ?? 0}',
            responseIndex: receivedResponses.length,
            bytes: data,
          ));
          final processingStopwatch = Stopwatch()..start();
          if (diagnosticContext != null) {
            _apiService.recordDiagnostic(GenerationPerformanceEvent(
              correlationId: diagnosticContext.correlationId,
              stage: GenerationPerformanceStage.resultProcessingStarted,
            ));
          }
          try {
            final parameters = payload['parameters'] as Map<String, dynamic>?;
            final expectedSampleCount = directorBatch
                ? (toolSnapshot!.directorType == 'bg-removal' ? 3 : 1)
                : (parameters?['n_samples'] as num?)?.toInt();
            final processed = _imageService.processResponseImages(
              data,
              expectedSampleCount: expectedSampleCount,
            );
            incompleteResponseWarning ??= processed.incompleteWarning;
            processingStopwatch.stop();
            if (diagnosticContext != null) {
              _apiService.recordDiagnostic(GenerationPerformanceEvent(
                correlationId: diagnosticContext.correlationId,
                stage: GenerationPerformanceStage.resultProcessingCompleted,
                elapsedMicroseconds: processingStopwatch.elapsedMicroseconds,
              ));
            }
            return processed;
          } catch (_) {
            processingStopwatch.stop();
            if (diagnosticContext != null) {
              _apiService.recordDiagnostic(GenerationPerformanceEvent(
                correlationId: diagnosticContext.correlationId,
                stage: GenerationPerformanceStage.failed,
                elapsedMicroseconds: processingStopwatch.elapsedMicroseconds,
                errorClass: 'result_processing',
              ));
            }
            rethrow;
          }
        }

        Future<Uint8List> sendPlan(Map<String, dynamic> payload) async {
          final processed = await sendPlanImages(payload);
          final imageZero = processed.sampleIndices.indexOf(0);
          if (imageZero < 0) {
            throw Exception('Image file image_0.png not found in archive.');
          }
          return processed[imageZero];
        }

        final inpaintPlan = i2iBatch?.plans.firstOrNull;
        final hasInpaintComposite = inpaintPlan?.composite != null ||
            i2iBatch?.compositeBaseImageB64 != null;

        List<Uint8List> imageResults;
        List<int> responseSampleIndices;
        if (i2iBatch != null && i2iBatch.isSplit) {
          imageResults = [
            await _runSplitInpaint(
              batch: i2iBatch,
              basePayloadResult: payloadResult,
              sendPlan: sendPlan,
              completedTiles: logicalTask?.completedTiles ?? <int, Uint8List>{},
            ),
          ];
          responseSampleIndices = const [0];
        } else {
          final processed = await sendPlanImages(payloadResult.payload);
          imageResults = processed.toList(growable: false);
          responseSampleIndices = processed.sampleIndices;
          // NovelAI returns raw infill pixels. Match the official frontend by
          // blending every infill response locally with its feathered mask.
          if (inpaintPlan?.isInpaint == true) {
            final useCase = PrepareI2iRequestUseCase(
              config: payloadConfig.i2iConfig,
            );
            imageResults = await Future.wait([
              for (final responseBytes in imageResults)
                useCase.compositeInpaintResponse(
                  responseBytes: responseBytes,
                  plan: inpaintPlan!,
                  compositeBaseImageB64: i2iBatch?.compositeBaseImageB64,
                ),
            ]);
          }
        }
        if (directorBatch) {
          final expected = toolSnapshot!.directorType == 'bg-removal' ? 3 : 1;
          // Preserve every returned paid image. A partial response is a
          // completed request with a warning, never another billable retry.
          if (imageResults.length != expected) {
            incompleteResponseWarning =
                'Director Tools returned ${imageResults.length}/$expected images.';
          }
        }
        if (scheduledLease != null &&
            schedulerContext?.reserveSuccess(scheduledLease) != true) {
          return InfoCardContent.fromEmpty();
        }
        final filePrefix = payloadResult.suggestedFileName.isNotEmpty
            ? _getSafeFileName(payloadResult.suggestedFileName)
            : '';
        final estimatedCost = _estimateResultAnlas(
          token: token,
          payloadResult: payloadResult,
          batch: i2iBatch,
          vibeExtractionAnlas: vibeExtractionAnlas,
          subscriptionIdentity: requestIdentity,
        );
        final model = payloadResult.payload['model']?.toString() ?? '';
        final opusPreview = directorBatch
            ? null
            : _opusPreviewFor(
                token: token,
                model: model,
                subscriptionIdentity: requestIdentity,
              );
        final settleOpusUsage = !directorBatch &&
            _shouldSettleOpusUsage(
              token: token,
              model: model,
              debugApiEnabled: settings.debugApiEnabled,
              subscriptionIdentity: requestIdentity,
            );
        final submissions = <GeneratedImageStorageSubmission>[];
        final contents = <InfoCardContent>[];
        final primaryCard = logicalTask?.cardCommand ?? command;
        var siblingAnchor = primaryCard;
        final displaySampleCount =
            (promptGroup != null && promptGroup.sampleCount > 1)
                ? promptGroup.sampleCount
                : imageResults.length;
        final logicalTaskId = (promptGroup != null &&
                sampleIndexInGroup != null &&
                promptGroup.sampleCount > 1)
            ? 'generation:${promptGroup.groupNumber}:'
                '${requestTimestamp.microsecondsSinceEpoch}'
            : scheduledLease == null
                ? 'generation:$requestNumber:'
                    '${requestTimestamp.microsecondsSinceEpoch}'
                : 'generation:${scheduledLease.taskNumber}:'
                    '${requestTimestamp.microsecondsSinceEpoch}';
        for (final (sampleIndex, imageBytes) in imageResults.indexed) {
          final responseSampleIndex = responseSampleIndices[sampleIndex];
          final displaySampleIndex = (promptGroup != null &&
                  promptGroup.sampleCount > 1 &&
                  sampleIndex == 0)
              ? sampleIndexInGroup!
              : responseSampleIndex;
          final fileName = [
            if (filePrefix.isNotEmpty) filePrefix,
            _fileService.generateTimestampString(
              requestTimestamp,
            ),
            requestNumber.toString().padLeft(6, '0'),
            if (displaySampleCount > 1) 'sample-${displaySampleIndex + 1}',
            '${_fileService.generateRandomString()}.png',
          ].join('-');
          final storageRequest = GeneratedImageStorageRequest(
            logicalTaskId: '$logicalTaskId:sample:$displaySampleIndex',
            pngBytes: imageBytes,
            fileName: fileName,
            storagePolicy: storagePolicy,
          );
          final submission = _generatedImageStorage.submit(storageRequest);
          submissions.add(submission);
          late Command<void, InfoCardContent> resultCommand;
          final rawParams =
              payloadResult.payload['parameters'] as Map<dynamic, dynamic>?;
          final content = InfoCardContent(
            title: fileName,
            info: payloadResult.comment,
            additionalInfo: {
              ...digestPayloadResult(payloadResult),
              if (toolSnapshot != null) 'batch_tool': toolSnapshot.label,
              if (toolSnapshot?.directorType == 'bg-removal')
                'background_removal_variant': responseSampleIndex < 3
                    ? const [
                        'Masked',
                        'Generated',
                        'Blend'
                      ][responseSampleIndex]
                    : 'Image ${responseSampleIndex + 1}',
              if (enhanceOptions?.upscale == true ||
                  toolSnapshot?.upscale == true) ...{
                'enhance_request_width':
                    (payloadResult.payload['parameters'] as Map)['width'],
                'enhance_request_height':
                    (payloadResult.payload['parameters'] as Map)['height'],
                'width': displayedImageSize(imageBytes).width.round(),
                'height': displayedImageSize(imageBytes).height.round(),
              } else if (hasInpaintComposite) ...{
                if (rawParams != null) ...{
                  'inpaint_request_width': rawParams['width'],
                  'inpaint_request_height': rawParams['height'],
                },
                'width': displayedImageSize(imageBytes).width.round(),
                'height': displayedImageSize(imageBytes).height.round(),
              },
              'sample_index': displaySampleIndex,
              'sample_count': displaySampleCount,
              if (incompleteResponseWarning != null)
                'response_warning': incompleteResponseWarning,
            },
            imageArtifact: submission.artifact,
            retryImageStorage: storagePolicy.saveToLocalOutput
                ? () => _retryImageStorage(
                      command: resultCommand,
                      request: storageRequest,
                    )
                : null,
            anlasCost: sampleIndex == 0 ? estimatedCost : null,
            anlasCostIsEstimated: sampleIndex == 0,
            tokenLabel: tokenLabel,
            opusUsage: sampleIndex == 0 ? opusPreview : null,
            opusUsageIsEstimated: sampleIndex == 0 && settleOpusUsage,
            opusUsageSettling: sampleIndex == 0 && settleOpusUsage,
          );
          contents.add(content);
          if (sampleIndex == 0) {
            resultCommand = primaryCard;
            command.value = content;
          } else {
            resultCommand = _insertCompletedSiblingResult(
              insertBefore: siblingAnchor,
              content: content,
            );
            siblingAnchor = resultCommand;
          }
        }
        final previewContent = contents.first;
        commandStatus.clearState(primaryCard);
        commandStatus.unbindAttempt(primaryCard);
        if (scheduledLease != null && !identical(primaryCard, command)) {
          primaryCard.value = previewContent;
          notifyListeners();
        }
        if (scheduledLease != null) {
          _inFlightBgRemovalTasks.remove(scheduledLease.taskNumber);
          if (promptGroup != null && vibeExtractionAnlas > 0) {
            promptGroup.vibeAnlasAttributed = true;
          }
          if (schedulerContext?.detachWorkerForPersistence(scheduledLease) !=
              true) {
            return InfoCardContent.fromEmpty();
          }
          if (!_completeScheduledGeneration(
            lease: scheduledLease,
            workerIndex: workerIndex,
            token: token,
            estimatedCost: estimatedCost,
            batch: batchAccounting,
            schedulerContext: schedulerContext!,
            task: logicalTask,
            requestTimestamp: requestTimestamp,
          )) {
            return InfoCardContent.fromEmpty();
          }
          for (final submission in submissions) {
            unawaited(_watchScheduledStorage(submission));
          }
          return previewContent;
        }

        if (requestTimestamp == commandStatus.generationTimestamp) {
          _setCachedPayload(workerIndex, null, null);
          _recordAttemptSuccess(workerIndex);
          commandStatus.currentGenerationCount++;
        }
        for (final submission in submissions) {
          unawaited(_watchScheduledStorage(submission));
        }
        return previewContent;
      } catch (error) {
        if (_disposed) return InfoCardContent.fromEmpty();
        final cause = error is _PartialInpaintFailure ? error.cause : error;
        // A successful response is already billable. Decoding, compositing or
        // other local processing failures cannot put that request back in the
        // generation queue. Server errors on a later tile keep their existing
        // retry semantics and reuse completed tiles.
        final e = receivedResponses.isNotEmpty &&
                cause is! NovelAiApiException &&
                cause is! RequestNotSentException
            ? NovelAiApiException(
                'The server returned a successful image response, but local '
                'processing failed; automatic resubmission stopped. '
                'The received response data is retained with this task. $cause',
                isOutcomeUnknown: true,
              )
            : cause;
        if (error is _PartialInpaintFailure &&
            error.completedTiles > (logicalTask?.savedPartialTileCount ?? 0)) {
          if (logicalTask != null) {
            logicalTask.savedPartialTileCount = error.completedTiles;
          }
          final fileName =
              '${_fileService.generateTimestampString(requestTimestamp)}-'
              '${scheduledLease?.taskNumber ?? 0}-partial-${error.completedTiles}-'
              '${_fileService.generateRandomString()}.png';
          final request = GeneratedImageStorageRequest(
            logicalTaskId: 'partial:${requestTimestamp.microsecondsSinceEpoch}:'
                '${scheduledLease?.taskNumber ?? 0}:${error.completedTiles}',
            pngBytes: error.bytes,
            fileName: fileName,
            storagePolicy: storagePolicy,
          );
          final submission = _generatedImageStorage.submit(request);
          final partialTitle = storagePolicy.saveToLocalOutput
              ? tr('generation_partial_saved')
              : tr('generation_partial_retained_memory');
          final partialDetail = storagePolicy.saveToLocalOutput
              ? tr('generation_partial_saved_detail')
              : tr('generation_partial_retained_memory_detail');
          late final Command<void, InfoCardContent> partialCard;
          final partialContent = InfoCardContent(
            title: fileName,
            info: partialDetail,
            additionalInfo: {
              'response_warning': partialTitle,
              'completed_tiles': error.completedTiles,
              'total_tiles': i2iBatch?.tileCount
            },
            imageArtifact: submission.artifact,
            retryImageStorage: storagePolicy.saveToLocalOutput
                ? () =>
                    _retryImageStorage(command: partialCard, request: request)
                : null,
            tokenLabel: tokenLabel,
          );
          final memoryModeActive = !_currentRunSaveToLocalOutput &&
              commandStatus.isGenerationActive.value;
          if (memoryModeActive) {
            final existingPartial = logicalTask?.partialCardCommand;
            if (existingPartial != null &&
                commandList.contains(existingPartial)) {
              existingPartial.value = partialContent;
              notifyListeners();
            } else {
              final hasHeadroom = _currentMemoryRunReservedCards + 1 <=
                      infoCardContentListLength &&
                  (commandList.length < infoCardContentListLength ||
                      !_currentRunMemoryCards.contains(commandList.first));
              if (hasHeadroom) {
                partialCard = _addCompletedResult(partialContent);
                if (commandList.contains(partialCard)) {
                  logicalTask?.partialCardCommand = partialCard;
                } else {
                  logicalTask?.pendingMemoryPartialContent = partialContent;
                  _currentRunMemoryCapacityReached = true;
                  _scheduler?.requestStop();
                }
              } else {
                logicalTask?.pendingMemoryPartialContent = partialContent;
                _currentRunMemoryCapacityReached = true;
                _scheduler?.requestStop();
              }
            }
          } else {
            partialCard = _addCompletedResult(partialContent);
          }
          unawaited(_watchScheduledStorage(submission));
        }
        final currentBatch = identical(schedulerContext, _scheduler);
        final unknown = e is NovelAiApiException && e.isOutcomeUnknown;
        final cancelled = e is RequestNotSentException;
        var failureCount = 0;
        if (unknown) {
          if (scheduledLease != null) {
            _inFlightBgRemovalTasks.remove(scheduledLease.taskNumber);
          }
          markOutcomeUnknown(e);
          if (promptGroup != null && sampleIndexInGroup != null) {
            promptGroup.terminalSamples.add(sampleIndexInGroup);
            if (promptGroup.terminalSamples.length == promptGroup.sampleCount) {
              _completePromptGroupRollIfPending(promptGroup.groupNumber);
              _promptGroups.remove(promptGroup.groupNumber);
            }
          }
        } else if (cancelled) {
          if (scheduledLease != null) {
            _inFlightBgRemovalTasks.remove(scheduledLease.taskNumber);
            schedulerContext?.cancel(scheduledLease);
            if (promptGroup != null && sampleIndexInGroup != null) {
              promptGroup.terminalSamples.add(sampleIndexInGroup);
              if (promptGroup.terminalSamples.length ==
                  promptGroup.sampleCount) {
                _completePromptGroupRollIfPending(promptGroup.groupNumber);
                _promptGroups.remove(promptGroup.groupNumber);
              }
            }
          }
        } else {
          final scheduledFailure = scheduledLease == null
              ? null
              : schedulerContext?.completeFailure(
                  scheduledLease,
                  // A 402/403 is account-specific for a paid operation.
                  // Quarantine this worker so the requeued task is claimed by
                  // another enabled account immediately.
                  pauseWorker: _isPointsFailure(cause),
                );
          if (currentBatch) {
            failureCount = scheduledFailure == null
                ? _recordAttemptFailure(workerIndex)
                : _recordScheduledFailure(workerIndex, scheduledFailure);
          }
        }
        final pauseNotice = commandStatus.isGenerationActive.value &&
                failureCount >= 5
            ? '\nAutomatic attempts for this token will pause after five consecutive failures.'
            : '';
        if (cancelled) {
          commandStatus.clearState(logicalTask?.cardCommand ?? command);
        }
        final pendingPartial = logicalTask?.pendingMemoryPartialContent;
        if (pendingPartial != null) {
          logicalTask?.pendingMemoryPartialContent = null;
          return InfoCardContent(
            title: pendingPartial.title,
            info: '${pendingPartial.info}\n${e.toString()}$pauseNotice',
            receivedResponses: List.unmodifiable(receivedResponses),
            additionalInfo: {
              if (payloadResult != null) ...digestPayloadResult(payloadResult),
              ...pendingPartial.additionalInfo,
              'error': '${e.toString()}$pauseNotice',
            },
            imageArtifact: pendingPartial.imageArtifact,
            anlasCost: vibeExtractionAnlas == 0 ? null : vibeExtractionAnlas,
            anlasCostIsEstimated: vibeExtractionAnlas != 0,
            tokenLabel: tokenLabel,
          );
        }
        return InfoCardContent(
          title: cancelled
              ? tr('generation_request_cancelled')
              : unknown
                  ? tr('generation_outcome_unknown')
                  : 'Error occurred in generation process.',
          info: '${e.toString()}$pauseNotice',
          receivedResponses: List.unmodifiable(receivedResponses),
          additionalInfo:
              payloadResult != null ? digestPayloadResult(payloadResult) : {},
          anlasCost: vibeExtractionAnlas == 0 ? null : vibeExtractionAnlas,
          anlasCostIsEstimated: vibeExtractionAnlas != 0,
          tokenLabel: tokenLabel,
        );
      }
    }

    command = Command.createAsyncNoParam(
      commandFunc,
      initialValue: InfoCardContent(
          title: '',
          info: '',
          additionalInfo: const {},
          tokenLabel: tokenLabel),
    );
    command.isExecuting.addListener(() {
      if (command.isExecuting.value) return;
      _handleGenerationCommandFinished(
        command: logicalTask?.cardCommand ?? command,
        token: token,
        startingBalance: startingBalance,
        startingBalanceTime: startingBalanceTime,
        settlementEndpoint: startingSettlementEndpoint,
        startingBalanceIdentity: startingSettlementEndpoint?.identity,
        batch: batchAccounting,
      );
    });
    return command;
  }

  Future<_PreparedGroupTemplate> _getOrBuildGroupTemplate({
    required _PromptGroupState group,
    required String token,
    required String endpoint,
    required bool Function() shouldSend,
  }) {
    final existing = group.templateFuture;
    if (existing != null) return existing;
    late final Future<_PreparedGroupTemplate> created;
    created = _buildGroupTemplate(
      group: group,
      token: token,
      endpoint: endpoint,
      shouldSend: shouldSend,
    ).catchError((Object error, StackTrace stackTrace) {
      if (identical(group.templateFuture, created)) {
        group.templateFuture = null;
      }
      if (error is _GroupTemplateFailure) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      Error.throwWithStackTrace(
        _GroupTemplateFailure(error, token),
        stackTrace,
      );
    });
    group.templateFuture = created;
    return created;
  }

  Future<_PreparedGroupTemplate> _buildGroupTemplate({
    required _PromptGroupState group,
    required String token,
    required String endpoint,
    required bool Function() shouldSend,
  }) async {
    final settings = payloadConfig.settings;
    var vibeExtractionAnlas = 0;
    while (true) {
      vibeExtractionAnlas += await ensureVibeEncodings(
        token: token,
        shouldContinue: shouldSend,
        endpoint: settings.debugApiEnabled
            ? EncodeVibeUseCase.endpointForDebugGenerationPath(endpoint)
            : settings.apiEndpointForToken(token, '/ai/encode-vibe'),
      );
      final buildFingerprint = _generationRetryFingerprint();
      I2iRequestBatch? i2iBatch;
      final preparationStopwatch = Stopwatch()..start();
      final i2iConfig = payloadConfig.i2iConfig;
      final correlationId = payloadConfig.i2iEnabled &&
              i2iConfig.hasImage &&
              _apiService.diagnosticsEnabled
          ? _apiService.createDiagnosticCorrelationId()
          : null;
      if (correlationId != null) {
        _apiService.recordDiagnostic(GenerationPerformanceEvent(
          correlationId: correlationId,
          stage: GenerationPerformanceStage.preparationStarted,
        ));
      }
      if (payloadConfig.i2iEnabled && i2iConfig.hasImage) {
        final target = i2iConfig.requestSize;
        try {
          await _preparationFeedbackBarrier();
          if (!shouldSend()) throw const RequestNotSentException();
          i2iBatch = await _prepareI2iBatch(
            config: i2iConfig,
            targetWidth: target.width,
            targetHeight: target.height,
            transparentBackground: _usesTransparentI2iBackground(
              payloadConfig.paramConfig,
              i2iConfig,
            ),
          );
        } catch (_) {
          preparationStopwatch.stop();
          if (correlationId != null) {
            _apiService.recordDiagnostic(GenerationPerformanceEvent(
              correlationId: correlationId,
              stage: GenerationPerformanceStage.failed,
              elapsedMicroseconds: preparationStopwatch.elapsedMicroseconds,
              errorClass: 'local_preparation',
            ));
          }
          rethrow;
        }
      }
      preparationStopwatch.stop();
      if (buildFingerprint != _generationRetryFingerprint()) {
        continue;
      }
      final plan = i2iBatch?.plans.first;
      final preparedReferences = await _preparePreciseReferencesForGeneration(
        model: payloadConfig.paramConfig.model,
        isInpaint: plan?.isInpaint ?? false,
        token: token,
      );
      if (!shouldSend()) throw const RequestNotSentException();
      if (buildFingerprint != _generationRetryFingerprint()) continue;

      await group.prevPromptRoll;
      if (!shouldSend()) throw const RequestNotSentException();
      if (buildFingerprint != _generationRetryFingerprint()) continue;

      late final PayloadGenerationResult payloadResult;
      try {
        payloadResult = GeneratePayloadUseCase(
          payloadConfig: payloadConfig,
          i2iPlan: plan,
          preparedPreciseReferenceImages: preparedReferences,
        )();
      } finally {
        if (!group.promptRollCompleter.isCompleted) {
          group.promptRollCompleter.complete();
        }
      }
      _applyCurrentVibesToPayload(payloadResult);
      final diagnosticContext = i2iBatch == null
          ? null
          : _newDiagnosticContext(
              correlationId: correlationId,
              preparationMicroseconds: preparationStopwatch.elapsedMicroseconds,
              batch: i2iBatch,
            );
      if (diagnosticContext != null) {
        _apiService.recordDiagnostic(GenerationPerformanceEvent(
          correlationId: diagnosticContext.correlationId,
          stage: GenerationPerformanceStage.preparationCompleted,
          elapsedMicroseconds: diagnosticContext.preparationMicroseconds,
          normalizedImageBytes: diagnosticContext.normalizedImageBytes,
        ));
      }
      final params = payloadResult.payload['parameters'] as Map?;
      var baseSeed = (params?['seed'] as num?)?.toInt() ?? 0;
      if (payloadConfig.paramConfig.randomSeed &&
          group.sampleCount > 1 &&
          baseSeed > (1 << 32) - group.sampleCount) {
        baseSeed = Random().nextInt((1 << 32) - group.sampleCount);
      }
      return _PreparedGroupTemplate(
        payloadResult: payloadResult,
        i2iBatch: i2iBatch,
        diagnosticContext: diagnosticContext,
        baseSeed: baseSeed,
        vibeExtractionAnlas: vibeExtractionAnlas,
      );
    }
  }

  PayloadGenerationResult _cloneGroupVariantPayload({
    required _PreparedGroupTemplate template,
    required int sampleIndex,
  }) {
    final payloadCopy = _deepCopyPayloadMap(template.payloadResult.payload);
    final parameters = payloadCopy['parameters'];
    if (parameters is Map<String, dynamic>) {
      final variantSeed = (template.baseSeed + sampleIndex) & 0xFFFFFFFF;
      parameters['n_samples'] = 1;
      parameters['seed'] = variantSeed;
      if (parameters.containsKey('extra_noise_seed')) {
        parameters['extra_noise_seed'] = (variantSeed - 1) & 0xFFFFFFFF;
      }
    }
    return PayloadGenerationResult(
      payload: payloadCopy,
      comment: template.payloadResult.comment,
      suggestedFileName: template.payloadResult.suggestedFileName,
    );
  }

  bool _completeScheduledGeneration({
    required GenerationLease lease,
    required int workerIndex,
    required String token,
    required int estimatedCost,
    required _BatchAccounting? batch,
    required GenerationScheduler schedulerContext,
    required _LogicalGenerationTask? task,
    required DateTime requestTimestamp,
  }) {
    if (schedulerContext.completeSuccess(lease) != true) return false;
    final groupNumber = _groupNumberForSubTask(lease.taskNumber);
    final sampleIndex = _sampleIndexForSubTask(lease.taskNumber);
    final group = _promptGroups[groupNumber];
    var groupCompleted = false;
    if (group != null) {
      group.succeededSamples.add(sampleIndex);
      group.terminalSamples.add(sampleIndex);
      if (!group.groupCountCredited &&
          group.succeededSamples.length == group.sampleCount) {
        group.groupCountCredited = true;
        groupCompleted = true;
      }
      if (group.terminalSamples.length == group.sampleCount) {
        _promptGroups.remove(groupNumber);
      }
    } else {
      groupCompleted = true;
    }
    if (batch != null) {
      batch.estimatedTotals.update(
        token,
        (value) => value + estimatedCost,
        ifAbsent: () => estimatedCost,
      );
      batch.successCounts.update(
        token,
        (value) => value + 1,
        ifAbsent: () => 1,
      );
    }
    if (task != null) {
      task.completedTiles.clear();
      task.cachedPayloadResult = null;
      task.cachedI2iBatch = null;
      task.cachedRetryFingerprint = null;
      task.diagnosticContext = null;
    }
    if (batch != null && task?.cardCommand != null) {
      final previousTask = batch.lastSuccessfulTaskNumbers[token] ?? -1;
      if (lease.taskNumber >= previousTask) {
        batch.lastSuccessfulTaskNumbers[token] = lease.taskNumber;
        batch.lastCommands[token] = task!.cardCommand!;
      }
    }
    // The history and any pending save own their result now. A completed task
    // must not keep evicted image bytes alive for the rest of a long batch.
    if (identical(_logicalTasks[lease.taskNumber], task)) {
      _logicalTasks.remove(lease.taskNumber);
    }
    if (identical(schedulerContext, _scheduler)) {
      _recordAttemptSuccess(workerIndex);
    }
    if (groupCompleted &&
        requestTimestamp == commandStatus.generationTimestamp) {
      commandStatus.currentGenerationCount++;
    }
    if (!_disposed) notifyListeners();
    if (identical(schedulerContext, _scheduler)) {
      _finishScheduledBatchIfNeeded();
    }
    return true;
  }

  Future<void> _watchScheduledStorage(
    GeneratedImageStorageSubmission submission,
  ) async {
    try {
      await submission.completed;
    } catch (_) {
      // Generation has already succeeded and been charged. Persistence has
      // its own recoverable state on the result artifact and must never put
      // the logical task back through the NovelAI generation endpoint.
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _retryImageStorage({
    required Command<void, InfoCardContent> command,
    required GeneratedImageStorageRequest request,
  }) async {
    if (command.value.imageArtifact?.status !=
        GeneratedImageStorageStatus.failed) {
      return;
    }
    final submission = _generatedImageStorage.submit(request);
    command.value = command.value.copyWith(imageArtifact: submission.artifact);
    notifyListeners();
    try {
      await submission.completed;
    } catch (_) {
      // The replacement artifact contains the concrete storage error and can
      // be retried again with the same paid response bytes.
    }
    if (!_disposed) notifyListeners();
  }

  @visibleForTesting
  Command<void, InfoCardContent> createScheduledGenerationCommand({
    required int workerIndex,
    required GenerationLease lease,
  }) {
    return createGenerationCommand(
        workerIndex: workerIndex, toolSnapshot: _runningBatchTool);
  }

  int _estimateResultAnlas({
    required String token,
    required PayloadGenerationResult payloadResult,
    required I2iRequestBatch? batch,
    required int vibeExtractionAnlas,
    String? subscriptionIdentity,
  }) {
    try {
      if (payloadResult.payload['req_type'] != null) {
        return estimateDirectorToolAnlas(
          tool: payloadResult.payload['req_type'] as String,
          width: payloadResult.payload['width'] as int,
          height: payloadResult.payload['height'] as int,
        );
      }
      final parameters =
          payloadResult.payload['parameters'] as Map<String, dynamic>;
      var width = (parameters['width'] as num).toInt();
      var height = (parameters['height'] as num).toInt();
      if (parameters['upscaled_enhance'] == true) {
        final size = EnhanceRequestOptions.costSize(width, height);
        width = size.width;
        height = size.height;
      }
      final steps = (parameters['steps'] as num).toInt();
      const nSamples = 1;
      final action = payloadResult.payload['action']?.toString() ?? 'generate';
      final preciseCount =
          (parameters['director_reference_images'] as List?)?.length ?? 0;
      final vibeCount =
          (parameters['reference_image_multiple'] as List?)?.length ?? 0;
      final pricing =
          _subscriptionPricingForToken(token, identity: subscriptionIdentity);
      final tier = pricing.tier;
      final subscriptionActive = pricing.active;
      final opusUsageAvailable = pricing.opusAvailable;
      final model = payloadResult.payload['model']?.toString() ?? '';
      final sm = parameters['sm'] == true;
      final smDyn = parameters['sm_dyn'] == true;
      final plans = batch?.plans ?? const <I2iRequestPlan>[];
      final strength = plans.isNotEmpty
          ? plans.first.strength
          : (parameters['inpaintImg2ImgStrength'] as num?)?.toDouble() ??
              (parameters['strength'] as num?)?.toDouble() ??
              1.0;
      if (batch != null && batch.isSplit) {
        const splitNSamples = 1;
        final base = estimateBatchAnlasCost(
          tiles: plans
              .map((plan) => (width: plan.width, height: plan.height))
              .toList(growable: false),
          steps: steps,
          action: action,
          strength: strength,
          sm: sm,
          smDyn: smDyn,
          tier: tier,
          subscriptionActive: subscriptionActive,
          model: model,
          opusUsageAvailable: opusUsageAvailable,
          nSamples: splitNSamples,
        );
        final referenceCostPerRequest = (preciseCount * preciseReferenceAnlas +
                max(0, vibeCount - freeVibeCount) * extraVibeAnlas) *
            splitNSamples;
        return base.anlas +
            referenceCostPerRequest * plans.length +
            vibeExtractionAnlas;
      }

      return estimateAnlasCost(
            width: width,
            height: height,
            steps: steps,
            action: action,
            nSamples: nSamples,
            strength: strength,
            sm: sm,
            smDyn: smDyn,
            tier: tier,
            subscriptionActive: subscriptionActive,
            model: model,
            opusUsageAvailable: opusUsageAvailable,
            preciseReferenceCount: preciseCount,
            vibeCount: vibeCount,
          ).anlas +
          vibeExtractionAnlas;
    } catch (_) {
      return (nextCostEstimate.value?.anlas ?? 0) + vibeExtractionAnlas;
    }
  }

  int estimateCurrentGenerationCostForToken(String token) {
    final tool = _runningBatchTool ?? activeBatchTool;
    if (tool != null) {
      if (tool.kind == BatchToolKind.director) {
        return estimateDirectorToolAnlas(
          tool: tool.directorType.isEmpty ? 'bg-removal' : tool.directorType,
          width: tool.outputWidth,
          height: tool.outputHeight,
        );
      }
      if (tool.kind == BatchToolKind.enhance && tool.enhanceBatch != null) {
        final plan = tool.enhanceBatch!.plans.first;
        final size = tool.upscale
            ? EnhanceRequestOptions.costSize(plan.width, plan.height)
            : EnhanceRequestOptions.apiSize(plan.width, plan.height);
        final pricing = _subscriptionPricingForToken(token);
        final tier = pricing.tier;
        final active = pricing.active;
        final opusAvailable = pricing.opusAvailable;
        return estimateAnlasCost(
          width: size.width,
          height: size.height,
          steps: tool.parameters.steps,
          action: 'img2img',
          strength: plan.strength,
          tier: tier,
          subscriptionActive: active,
          model: tool.parameters.model,
          opusUsageAvailable: opusAvailable,
        ).anlas;
      }
    }
    final paramConfig = payloadConfig.paramConfig;
    final i2i = payloadConfig.i2iConfig;
    final useI2i = payloadConfig.i2iEnabled && i2i.hasImage;
    final sizes = useI2i ? [i2i.requestSize] : paramConfig.sizes;
    var largest = sizes.isNotEmpty
        ? sizes.first
        : const GenerationSize(width: 832, height: 1216);
    for (final size in sizes) {
      if (size.width * size.height > largest.width * largest.height) {
        largest = size;
      }
    }
    final pricing = _subscriptionPricingForToken(token);
    final tier = pricing.tier;
    final active = pricing.active;
    final opusAvailable = pricing.opusAvailable;
    final sm = _smActive && paramConfig.sm;
    final smDyn = _smActive && paramConfig.smDyn;
    final capabilities = ImageImportCapabilities.forModel(paramConfig.model);
    final vibeCount = payloadConfig.vibeEnabled && capabilities.isV4Family
        ? payloadConfig.vibeConfigListV4.length
        : 0;
    if (useI2i) {
      final batch = _resolvedCurrentI2iBatch();
      if (batch != null && batch.plans.isNotEmpty) {
        final firstPlan = batch.plans.first;
        final model = effectiveGenerationModel(
          paramConfig.model,
          inpaint: firstPlan.isInpaint,
        );
        final batchPreciseCount = payloadConfig
            .effectivePreciseReferences(
              model: paramConfig.model,
              isInpaint: firstPlan.isInpaint,
            )
            .length;
        final base = estimateBatchAnlasCost(
          tiles: batch.plans
              .map((plan) => (width: plan.width, height: plan.height))
              .toList(growable: false),
          steps: paramConfig.steps,
          action: firstPlan.isInpaint ? 'infill' : 'img2img',
          strength: i2i.strength,
          sm: sm,
          smDyn: smDyn,
          tier: tier,
          subscriptionActive: active,
          model: model,
          opusUsageAvailable: opusAvailable,
          nSamples: 1,
        );
        final extraPerRequest = batchPreciseCount * preciseReferenceAnlas +
            max(0, vibeCount - freeVibeCount) * extraVibeAnlas;
        return base.anlas + extraPerRequest * batch.plans.length;
      }
    }
    final preciseCount = payloadConfig.effectivePreciseReferences().length;

    return estimateAnlasCost(
          width: largest.width,
          height: largest.height,
          steps: paramConfig.steps,
          action: useI2i ? 'img2img' : 'generate',
          nSamples: 1,
          sm: sm,
          smDyn: smDyn,
          tier: tier,
          subscriptionActive: active,
          model: paramConfig.model,
          opusUsageAvailable: opusAvailable,
          preciseReferenceCount: preciseCount,
          vibeCount: vibeCount,
        ).anlas +
        _pendingVibeEncodingAnlas;
  }

  bool isTokenEligibleForCurrentGeneration(String token) {
    if (payloadConfig.settings.debugApiEnabled) {
      return true;
    }
    final cost = estimateCurrentGenerationCostForToken(token);
    if (cost > 0) {
      return payloadConfig.settings.allowsPointsForToken(token);
    } else {
      return payloadConfig.settings.allowsFreeForToken(token);
    }
  }

  SubscriptionInfo? _freshSubscriptionSnapshot(
    String token, {
    String? identity,
  }) {
    final key =
        identity ?? _subscriptionRefreshIdentity(payloadConfig.settings, token);
    final fetchedAt = _subscriptionSnapshotTimes[key];
    if (fetchedAt == null ||
        DateTime.now().difference(fetchedAt) >= const Duration(minutes: 2)) {
      return null;
    }
    return _subscriptionSnapshots[key];
  }

  OpusUsage? _opusPreviewFor({
    required String token,
    required String model,
    String? subscriptionIdentity,
  }) {
    if (!model.contains('diffusion-5')) return null;
    final snapshot =
        _freshSubscriptionSnapshot(token, identity: subscriptionIdentity);
    if (snapshot == null || !snapshot.active || snapshot.tier < opusTier) {
      return null;
    }
    return snapshot.usage?.projectedAt(DateTime.now());
  }

  bool _shouldSettleOpusUsage({
    required String token,
    required String model,
    required bool debugApiEnabled,
    String? subscriptionIdentity,
  }) {
    if (debugApiEnabled || !model.contains('diffusion-5')) return false;
    final snapshot =
        _freshSubscriptionSnapshot(token, identity: subscriptionIdentity);
    return snapshot == null || (snapshot.active && snapshot.tier >= opusTier);
  }

  bool _hasFreshInsufficientBalance(String token, int estimatedCost) {
    if (estimatedCost <= 0) return false;
    final snapshot = _freshSubscriptionSnapshot(token);
    final balance = snapshot?.anlas;
    return balance != null && balance < estimatedCost;
  }

  void _handleGenerationCommandFinished({
    required Command<void, InfoCardContent> command,
    required String token,
    required int? startingBalance,
    required DateTime? startingBalanceTime,
    _SettlementEndpointSnapshot? settlementEndpoint,
    String? startingBalanceIdentity,
    required _BatchAccounting? batch,
  }) {
    if (batch != null) batch.activeRequests--;
    if (_disposed) return;
    final content = command.value;
    if (content.imageBytes != null && batch != null) {
      batch.lastCommands[token] = command;
      if (content.opusUsageSettling) {
        _queueBatchOpusUsageRefresh(
          batch: batch,
          command: command,
          token: token,
          endpointIdentity: settlementEndpoint?.identity,
        );
      }
    } else if (content.imageBytes != null &&
        !payloadConfig.settings.debugApiEnabled) {
      unawaited(_refreshSingleResultBalance(
        command: command,
        token: token,
        startingBalance: startingBalance,
        startingBalanceTime: startingBalanceTime,
        settlementEndpoint: settlementEndpoint,
        startingBalanceIdentity: startingBalanceIdentity,
      ));
    }
    if (batch?.stopped == true && batch!.reconcileBalances) {
      _tryFinalizeBatch(batch);
    }
  }

  Future<void> _refreshSingleResultBalance({
    required Command<void, InfoCardContent> command,
    required String token,
    required int? startingBalance,
    required DateTime? startingBalanceTime,
    _SettlementEndpointSnapshot? settlementEndpoint,
    String? startingBalanceIdentity,
  }) async {
    final resolvedEndpoint = settlementEndpoint ??
        _captureSettlementEndpoint(payloadConfig.settings, token);
    final identityConfirmed = settlementEndpoint != null &&
        startingBalanceIdentity != null &&
        startingBalanceIdentity == settlementEndpoint.identity;
    final effectiveStartingBalance = identityConfirmed ? startingBalance : null;
    final effectiveStartingBalanceTime =
        identityConfirmed ? startingBalanceTime : null;
    final estimatedCost = command.value.anlasCost ?? 0;
    final info = await _fetchSettledSubscription(
      token: token,
      proxy: resolvedEndpoint.proxy,
      apiBaseUrl: resolvedEndpoint.apiBaseUrl,
      startingBalance: effectiveStartingBalance,
      estimatedCost: estimatedCost,
      startingUsage: command.value.opusUsage,
      settleUsage: command.value.opusUsageSettling,
    );
    if (info == null) {
      _finishUsageSettlementWithoutSnapshot(command);
      return;
    }
    _recordSubscriptionInfo(token, info, identity: resolvedEndpoint.identity);
    final canApplySettlement = settlementEndpoint != null;
    final remaining = info.anlas;
    if (remaining == null) {
      if (canApplySettlement) {
        _applyUsageSettlement(command, info.usage);
      } else {
        _finishUsageSettlementWithoutSnapshot(command);
      }
      return;
    }
    final baselineIsFresh = effectiveStartingBalanceTime != null &&
        DateTime.now().difference(effectiveStartingBalanceTime) <
            const Duration(minutes: 2);
    final exactCost = identityConfirmed &&
            baselineIsFresh &&
            effectiveStartingBalance != null &&
            effectiveStartingBalance >= remaining
        ? effectiveStartingBalance - remaining
        : null;
    final effectiveRemaining =
        canApplySettlement ? remaining : command.value.anlasRemaining;
    final effectiveUsage =
        canApplySettlement ? info.usage : command.value.opusUsage;
    final effectiveUsageIsEstimated = canApplySettlement
        ? info.usage == null
        : command.value.opusUsageIsEstimated;
    command.value = command.value.copyWith(
      anlasCost: exactCost ?? command.value.anlasCost,
      anlasCostIsEstimated: exactCost == null,
      anlasRemaining: effectiveRemaining,
      opusUsage: effectiveUsage,
      opusUsageIsEstimated: effectiveUsageIsEstimated,
      opusUsageSettling: false,
    );
    if (canApplySettlement) {
      _applyUsageSettlement(command, info.usage);
    } else {
      _finishUsageSettlementWithoutSnapshot(command);
    }
    notifyListeners();
  }

  void _queueBatchOpusUsageRefresh({
    required _BatchAccounting batch,
    required Command<void, InfoCardContent> command,
    required String token,
    String? endpointIdentity,
  }) {
    batch.pendingOpusUsageCommands.putIfAbsent(token, () => []).add(
          _PendingOpusUsageCommand(
            command: command,
            endpointIdentity: endpointIdentity,
          ),
        );
    final resultCount = (batch.resultsSinceOpusUsageRefresh[token] ?? 0) + 1;
    batch.resultsSinceOpusUsageRefresh[token] = resultCount;
    if (resultCount >= _opusUsageRefreshResultThreshold) {
      _startBatchOpusUsageRefresh(batch, token);
    }
  }

  void _startBatchOpusUsageRefresh(
    _BatchAccounting batch,
    String token,
  ) {
    if (batch.opusUsageRefreshes.containsKey(token)) return;
    final pending = batch.pendingOpusUsageCommands[token];
    if (pending == null || pending.isEmpty) return;
    final entries = List<_PendingOpusUsageCommand>.of(pending);
    pending.clear();
    batch.resultsSinceOpusUsageRefresh[token] = 0;

    late final Future<void> refresh;
    refresh = _refreshBatchOpusUsage(
      batch: batch,
      token: token,
      entries: entries,
    ).whenComplete(() {
      if (identical(batch.opusUsageRefreshes[token], refresh)) {
        batch.opusUsageRefreshes.remove(token);
      }
      if (!batch.stopped &&
          (batch.resultsSinceOpusUsageRefresh[token] ?? 0) >=
              _opusUsageRefreshResultThreshold) {
        _startBatchOpusUsageRefresh(batch, token);
      }
    });
    batch.opusUsageRefreshes[token] = refresh;
    unawaited(refresh);
  }

  Future<void> _refreshBatchOpusUsage({
    required _BatchAccounting batch,
    required String token,
    required List<_PendingOpusUsageCommand> entries,
  }) async {
    final endpoint = batch.endpoints[token] ??
        _captureSettlementEndpoint(payloadConfig.settings, token);
    SubscriptionInfo? info;
    try {
      info = await _accountService.fetchSubscriptionForBase(
        token: token,
        proxy: endpoint.proxy,
        apiBaseUrl: endpoint.apiBaseUrl,
        forceRefresh: true,
      );
    } catch (_) {
      info = null;
    }
    if (info == null) {
      batch.pendingOpusUsageCommands
          .putIfAbsent(token, () => [])
          .insertAll(0, entries);
      return;
    }
    _recordSubscriptionInfo(token, info, identity: endpoint.identity);
    for (final entry in entries) {
      if (entry.endpointIdentity != null &&
          entry.endpointIdentity == endpoint.identity) {
        _applyUsageSettlement(entry.command, info.usage);
      } else {
        _finishUsageSettlementWithoutSnapshot(entry.command);
      }
    }
    notifyListeners();
  }

  List<_PendingOpusUsageCommand> _takePendingOpusUsageCommands(
    _BatchAccounting batch,
    String token,
  ) {
    final commands = batch.pendingOpusUsageCommands.remove(token);
    batch.resultsSinceOpusUsageRefresh.remove(token);
    return commands ?? const <_PendingOpusUsageCommand>[];
  }

  void _settlePendingBatchOpusUsage(
    _BatchAccounting batch,
    String token,
    OpusUsage? usage, {
    required String endpointIdentity,
  }) {
    for (final entry in _takePendingOpusUsageCommands(batch, token)) {
      if (entry.endpointIdentity != null &&
          entry.endpointIdentity == endpointIdentity) {
        _applyUsageSettlement(entry.command, usage);
      } else {
        _finishUsageSettlementWithoutSnapshot(entry.command);
      }
    }
  }

  void _finishPendingBatchOpusUsageWithoutSnapshot(
    _BatchAccounting batch,
    String token,
  ) {
    for (final entry in _takePendingOpusUsageCommands(batch, token)) {
      _finishUsageSettlementWithoutSnapshot(entry.command);
    }
  }

  Future<void> _awaitBatchOpusUsageRefresh(
    _BatchAccounting batch,
    String token,
  ) async {
    final refresh = batch.opusUsageRefreshes[token];
    if (refresh != null) await refresh;
  }

  void _finishUsageSettlementWithoutSnapshot(
    Command<void, InfoCardContent> command,
  ) {
    final title = command.value.title;
    void update(Command<void, InfoCardContent> target) {
      if (target.value.title != title) return;
      target.value = target.value.copyWith(opusUsageSettling: false);
    }

    update(command);
    for (final target in commandList) {
      update(target);
    }
    notifyListeners();
  }

  void _applyUsageSettlement(
    Command<void, InfoCardContent> command,
    OpusUsage? usage,
  ) {
    final title = command.value.title;
    void update(Command<void, InfoCardContent> target) {
      if (target.value.title != title) return;
      target.value = target.value.copyWith(
        opusUsage: usage,
        opusUsageIsEstimated: usage == null,
        opusUsageSettling: false,
      );
    }

    update(command);
    for (final target in commandList) {
      update(target);
    }
  }

  Future<void> _captureBatchStartingBalance(
    _BatchAccounting batch,
    String token,
  ) async {
    final endpoint = batch.endpoints[token] ??
        _captureSettlementEndpoint(payloadConfig.settings, token);
    final info = await _accountService.fetchSubscriptionForBase(
      token: token,
      proxy: endpoint.proxy,
      apiBaseUrl: endpoint.apiBaseUrl,
      forceRefresh: true,
    );
    if (info == null) return;
    _recordSubscriptionInfo(token, info, identity: endpoint.identity);
    final balance = info.anlas;
    if (balance != null && (batch.sentRequests[token] ?? 0) == 0) {
      batch.startingBalances[token] = balance;
      batch.startingBalanceIdentities[token] = endpoint.identity;
    }
  }

  void _tryFinalizeBatch(_BatchAccounting batch) {
    if (!batch.stopped || batch.activeRequests != 0) return;
    final successfulTokens = batch.successCounts.entries
        .where((entry) => entry.value > 0)
        .map((entry) => entry.key);
    if (successfulTokens
        .any((token) => !batch.lastCommands.containsKey(token))) {
      return;
    }
    batch.finalization ??= _finalizeBatchBalances(batch);
  }

  Future<SubscriptionInfo?> _fetchSettledSubscription({
    required String token,
    required String proxy,
    required String apiBaseUrl,
    required int? startingBalance,
    required int estimatedCost,
    OpusUsage? startingUsage,
    bool settleUsage = false,
  }) async {
    SubscriptionInfo? lastUsableInfo;
    final shouldRetry =
        startingBalance != null || (settleUsage && startingUsage != null);
    final retryDelays =
        !shouldRetry ? const <Duration>[] : _balanceSettlementRetryDelays;
    for (var attempt = 0; attempt <= retryDelays.length; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(retryDelays[attempt - 1]);
        if (_disposed) return lastUsableInfo;
      }
      final info = await _accountService.fetchSubscriptionForBase(
        token: token,
        proxy: proxy,
        apiBaseUrl: apiBaseUrl,
        forceRefresh: true,
      );
      if (info == null) continue;
      lastUsableInfo = info;
      final remaining = info.anlas;
      final usage = info.usage;
      final balanceMayStillBeStale = estimatedCost > 0 &&
          startingBalance != null &&
          remaining == startingBalance;
      final usageMayStillBeStale = settleUsage &&
          startingUsage != null &&
          usage != null &&
          usage.isNegative == startingUsage.isNegative &&
          (usage.percent - startingUsage.percent).abs() < 0.0001;
      final mayStillBeStale = balanceMayStillBeStale || usageMayStillBeStale;
      if (!mayStillBeStale || attempt == retryDelays.length) return info;
    }
    return lastUsableInfo;
  }

  Future<void> _finalizeBatchBalances(_BatchAccounting batch) async {
    await Future.wait(batch.tokens.map(
      (token) => _finalizeBatchToken(batch, token),
    ));
  }

  Future<void> _finalizeBatchToken(
    _BatchAccounting batch,
    String token,
  ) async {
    await batch.baselineFutures[token];
    await _awaitBatchOpusUsageRefresh(batch, token);
    final command = batch.lastCommands[token];
    if (command == null) return;
    final pinnedEndpoint = batch.endpoints[token];
    final resolvedEndpoint = pinnedEndpoint ??
        _captureSettlementEndpoint(payloadConfig.settings, token);
    final endpointChanged = batch.endpointChangedTokens.contains(token);
    final startingIdentityMatches = pinnedEndpoint != null &&
        !endpointChanged &&
        batch.startingBalanceIdentities[token] == pinnedEndpoint.identity;
    final starting =
        startingIdentityMatches ? batch.startingBalances[token] : null;
    final info = await _fetchSettledSubscription(
      token: token,
      proxy: resolvedEndpoint.proxy,
      apiBaseUrl: resolvedEndpoint.apiBaseUrl,
      startingBalance: starting,
      estimatedCost: batch.estimatedTotals[token] ?? 0,
    );
    if (info == null) {
      _finishPendingBatchOpusUsageWithoutSnapshot(batch, token);
      return;
    }
    _recordSubscriptionInfo(token, info, identity: resolvedEndpoint.identity);
    _settlePendingBatchOpusUsage(
      batch,
      token,
      info.usage,
      endpointIdentity: resolvedEndpoint.identity,
    );
    final remaining = info.anlas;
    if (remaining == null) {
      notifyListeners();
      return;
    }
    final actual =
        startingIdentityMatches && starting != null && starting >= remaining
            ? starting - remaining
            : null;
    final successCount = batch.successCounts[token] ?? 0;
    final showPerAccountBatchBreakdown = batch.tokens.length > 1;
    command.value = command.value.copyWith(
      anlasCost:
          !showPerAccountBatchBreakdown && actual != null && successCount == 1
              ? actual
              : command.value.anlasCost,
      anlasCostIsEstimated: showPerAccountBatchBreakdown
          ? command.value.anlasCostIsEstimated
          : !(actual != null && successCount == 1),
      anlasRemaining:
          endpointChanged ? command.value.anlasRemaining : remaining,
      batchAnlasCost:
          showPerAccountBatchBreakdown || successCount > 1 ? actual : null,
    );
    notifyListeners();
  }

  @visibleForTesting
  Future<int> ensureVibeEncodings({
    required String token,
    String? modelOverride,
    bool? isInpaint,
    String endpoint = EncodeVibeUseCase.officialEndpoint,
    bool Function()? shouldContinue,
  }) async {
    if (payloadConfig.settings.isTakomaToken(token)) return 0;
    var extractedCount = 0;

    // Encoding yields to the event loop. The user may remove A and add B while
    // A is still being extracted, so keep preparing snapshots until the
    // *current* list is fully ready. Results remain cached only on the exact
    // Vibe object and model/information pair that started each extraction.
    while (true) {
      if (shouldContinue?.call() == false) {
        throw const RequestNotSentException();
      }
      final config = payloadConfig;
      final model = modelOverride ?? config.paramConfig.model;
      final capabilities = ImageImportCapabilities.forModel(model);
      if (!config.vibeEnabled || !capabilities.isV4Family) {
        return extractedCount * 2;
      }
      // Precise Reference takes the V4.5 reference payload slot. The normal
      // setters keep the two features mutually exclusive, but this guard also
      // protects migrated or transient state from spending 2 Anlas on an
      // encoding that would not be sent.
      if (config
          .effectivePreciseReferences(model: model, isInpaint: isInpaint)
          .isNotEmpty) {
        return extractedCount * 2;
      }

      final vibes = List.of(config.vibeConfigListV4);
      for (final vibe in vibes) {
        if (shouldContinue?.call() == false) {
          throw const RequestNotSentException();
        }
        if (vibe.encodingFor(model) != null) continue;
        final imageBytes = vibe.imageBytes;
        if (imageBytes == null || imageBytes.isEmpty) {
          throw VibeEncodingException(
            'The Vibe "${vibe.fileName}" has no encoding for $model and no '
            'original image to extract again.',
          );
        }

        final info = vibe.informationExtracted;
        final cacheKey = '${identityHashCode(vibe)}|$model|'
            '${info.toStringAsFixed(6)}';
        var future = _vibeEncodingFutures[cacheKey];
        var ownsExtraction = false;
        if (future == null) {
          if (!config.settings.debugApiEnabled &&
              !config.settings.allowsPointsForToken(token)) {
            throw NovelAiApiException(
              tr('api_token_points_blocked_error'),
              statusCode: 403,
            );
          }
          ownsExtraction = true;
          future = _encodeVibeUseCase(
            imageBytes: imageBytes,
            informationExtracted: info,
            model: model,
            token: token,
            shouldSend: shouldContinue,
            proxy: config.settings.proxy,
            endpoint: endpoint,
          );
          _vibeEncodingFutures[cacheKey] = future;
        }
        try {
          final encoding = await future;
          if (ownsExtraction) extractedCount++;
          vibe.cacheEncoding(
            model: model,
            informationExtracted: info,
            encoding: encoding,
          );
        } catch (_) {
          if (identical(_vibeEncodingFutures[cacheKey], future)) {
            _vibeEncodingFutures.remove(cacheKey);
          }
          rethrow;
        } finally {
          // Successful encodings stay cached; failures can be retried.
          if (vibe.encodingFor(model, informationExtracted: info) != null &&
              identical(_vibeEncodingFutures[cacheKey], future)) {
            _vibeEncodingFutures.remove(cacheKey);
          }
        }
      }

      final currentConfig = payloadConfig;
      final currentModel = modelOverride ?? currentConfig.paramConfig.model;
      final currentCapabilities =
          ImageImportCapabilities.forModel(currentModel);
      if (!currentConfig.vibeEnabled || !currentCapabilities.isV4Family) {
        return extractedCount * 2;
      }
      if (currentConfig
          .effectivePreciseReferences(model: currentModel, isInpaint: isInpaint)
          .isNotEmpty) {
        return extractedCount * 2;
      }
      if (currentConfig.vibeConfigListV4
          .every((vibe) => vibe.encodingFor(currentModel) != null)) {
        return extractedCount * 2;
      }
    }
  }

  void _applyCurrentVibesToPayload(
    PayloadGenerationResult result, {
    String? modelOverride,
  }) {
    final config = payloadConfig;
    final model = modelOverride ?? config.paramConfig.model;
    final capabilities = ImageImportCapabilities.forModel(model);
    if (!capabilities.isV4Family) return;

    final parameters = result.payload['parameters'];
    if (parameters is! Map<String, dynamic>) return;
    // A retry may reuse a cached payload after the user changes or disables
    // Vibe settings. Clear the V4 reference arrays before applying the current
    // state so stale encodings never leak into the next request.
    parameters['reference_image_multiple'] = <String>[];
    parameters['reference_strength_multiple'] = <double>[];
    parameters['reference_information_extracted_multiple'] = <double>[];

    if (!config.vibeEnabled) return;
    if (parameters.containsKey('director_reference_images')) {
      return;
    }

    final encodings = <String>[];
    final strengths = <double>[];
    final informationExtracted = <double>[];
    for (final vibe in config.vibeConfigListV4) {
      final encoding = vibe.encodingFor(model);
      if (encoding == null) {
        throw StateError('Vibe encoding is not ready for ${vibe.fileName}.');
      }
      encodings.add(encoding);
      strengths.add(vibe.referenceStrength);
      informationExtracted.add(vibe.informationExtracted);
    }
    parameters['reference_image_multiple'] = encodings;
    parameters['reference_strength_multiple'] = strengths;
    parameters['reference_information_extracted_multiple'] =
        informationExtracted;
  }

  String _generationRetryFingerprint() {
    final config = payloadConfig;
    final model = config.paramConfig.model;
    return jsonEncode({
      'prompt_mode': config.promptMode.name,
      'active_profile': config.activeProfile.toJson(),
      // The cached result also owns the prompt-derived suggested file name.
      // Rebuild it when the user's file-name template changes.
      'file_name_prefix_key': config.settings.fileNamePrefixKey,
      'i2i': {
        'enabled': config.i2iEnabled,
        'config_id': identityHashCode(config.i2iConfig),
        'revision': config.i2iConfig.revision,
      },
      'precise_reference': {
        'enabled': config.preciseReferenceEnabled,
        'items': config.preciseReferenceConfigList
            .map((item) => {
                  'config_id': identityHashCode(item),
                  'image_id': identityHashCode(item.imageB64),
                  'image_length': item.imageB64.length,
                  'enabled': item.enabled,
                  'type': item.type.name,
                  'prefer_same_outfit': item.preferSameOutfit,
                  'strength': item.strength,
                  'fidelity': item.fidelity,
                })
            .toList(growable: false),
      },
      'vibe': {
        'enabled': config.vibeEnabled,
        'legacy': config.vibeConfigList
            .map((item) => {
                  'config_id': identityHashCode(item),
                  'image_id': identityHashCode(item.imageB64),
                  'image_length': item.imageB64.length,
                  'information_extracted': item.infoExtracted,
                  'strength': item.referenceStrength,
                })
            .toList(growable: false),
        'v4': config.vibeConfigListV4
            .map((item) => {
                  'config_id': identityHashCode(item),
                  'strength': item.referenceStrength,
                  'information_extracted': item.informationExtracted,
                  'encoding_id': identityHashCode(item.encodingFor(model)),
                  'encoding_length': item.encodingFor(model)?.length,
                })
            .toList(growable: false),
      },
    });
  }

  PayloadGenerationResult? _getCachedPayload(int workerIndex) {
    final task = _logicalTaskForWorker(workerIndex);
    if (task != null) return task.cachedPayloadResult;
    if (workerIndex == 0) return _cachedPayloadResult;
    return null;
  }

  String? _getCachedRetryFingerprint(int workerIndex) {
    final task = _logicalTaskForWorker(workerIndex);
    if (task != null) return task.cachedRetryFingerprint;
    if (workerIndex == 0) return _cachedRetryFingerprint;
    return null;
  }

  I2iRequestBatch? _getCachedBatch(int workerIndex) {
    final task = _logicalTaskForWorker(workerIndex);
    if (task != null) return task.cachedI2iBatch;
    if (workerIndex == 0) return _cachedI2iBatch;
    return null;
  }

  GenerationDiagnosticContext? _getCachedDiagnosticContext(int workerIndex) {
    final task = _logicalTaskForWorker(workerIndex);
    if (task != null) return task.diagnosticContext;
    if (workerIndex == 0) return _cachedDiagnosticContext;
    return null;
  }

  void _setCachedPayload(
    int workerIndex,
    PayloadGenerationResult? result,
    I2iRequestBatch? batch, {
    String? retryFingerprint,
    GenerationDiagnosticContext? diagnosticContext,
  }) {
    final task = _logicalTaskForWorker(workerIndex);
    if (task != null) {
      if (!identical(task.cachedPayloadResult, result)) {
        task.completedTiles.clear();
        task.savedPartialTileCount = 0;
      }
      task.cachedPayloadResult = result;
      task.cachedI2iBatch = batch;
      task.cachedRetryFingerprint = result == null ? null : retryFingerprint;
      task.diagnosticContext = result == null ? null : diagnosticContext;
      return;
    }
    if (workerIndex == 0) {
      _cachedPayloadResult = result;
      _cachedI2iBatch = batch;
      _cachedRetryFingerprint = result == null ? null : retryFingerprint;
      _cachedDiagnosticContext = result == null ? null : diagnosticContext;
      return;
    }
  }

  GenerationDiagnosticContext? _newDiagnosticContext({
    required String? correlationId,
    required int preparationMicroseconds,
    required I2iRequestBatch batch,
  }) {
    if (correlationId == null) return null;
    return GenerationDiagnosticContext(
      correlationId: correlationId,
      preparationMicroseconds: preparationMicroseconds,
      normalizedImageBytes: batch.plans.fold<int>(
        0,
        (total, plan) => total + _decodedBase64Length(plan.imageB64),
      ),
    );
  }

  static int _decodedBase64Length(String value) {
    if (value.isEmpty) return 0;
    var padding = 0;
    if (value.endsWith('==')) {
      padding = 2;
    } else if (value.endsWith('=')) {
      padding = 1;
    }
    return (value.length * 3 ~/ 4) - padding;
  }

  _LogicalGenerationTask? _logicalTaskForWorker(int workerIndex) {
    final lease = _leaseForWorker(workerIndex);
    if (lease == null) return null;
    return _logicalTasks.putIfAbsent(
      lease.taskNumber,
      _LogicalGenerationTask.new,
    );
  }

  GenerationLease? _leaseForWorker(int workerIndex) =>
      workerIndex == 0 ? _primaryLease : _extraWorkers[workerIndex]?.lease;

  bool _prepareScheduledTaskCard(
    Command<void, InfoCardContent> command,
    GenerationLease lease,
    String token,
  ) {
    final task = _logicalTasks.putIfAbsent(
      lease.taskNumber,
      _LogicalGenerationTask.new,
    );
    final groupNumber = _groupNumberForSubTask(lease.taskNumber);
    final sampleIndex = _sampleIndexForSubTask(lease.taskNumber);
    final sampleCount = max(1, _runningSamplesPerGroup);
    final totalGroups = _runningGroupCount == 0 ? null : _runningGroupCount;
    final card = task.cardCommand;
    if (card == null) {
      task.cardCommand = command;
      commandStatus.setProgress(
        command,
        taskNumber: groupNumber,
        totalTaskCount: totalGroups,
        sampleIndex: sampleIndex,
        sampleCount: sampleCount,
      );
      return true;
    }
    commandStatus.setProgress(
      card,
      taskNumber: groupNumber,
      totalTaskCount: totalGroups,
      sampleIndex: sampleIndex,
      sampleCount: sampleCount,
    );
    final batch = _activeBatch;
    commandStatus.bindAttempt(card, command);
    command.isExecuting.addListener(() {
      if (_disposed || command.isExecuting.value) return;
      final content = command.value;
      if (content.title.isNotEmpty || content.imageBytes != null) {
        card.value = content;
        if (content.imageBytes != null && batch != null) {
          batch.lastCommands[token] = card;
        }
      }
      commandStatus.unbindAttempt(card);
      notifyListeners();
    });
    return false;
  }

  int _recordScheduledFailure(
    int workerIndex,
    GenerationFailureResult failure,
  ) {
    if (workerIndex == 0) {
      _primaryConsecutiveFailures = failure.consecutiveFailureCount;
      _primaryWorkerPaused = failure.workerPaused;
    } else {
      final state = _extraWorkers[workerIndex];
      state?.consecutiveFailures = failure.consecutiveFailureCount;
      state?.paused = failure.workerPaused;
    }
    return failure.consecutiveFailureCount;
  }

  void _recordAttemptSuccess(int workerIndex) {
    if (workerIndex == 0) {
      _primaryConsecutiveFailures = 0;
      _primaryWorkerPaused = false;
      return;
    }
    final state = _extraWorkers[workerIndex];
    if (state == null) return;
    state.consecutiveFailures = 0;
    state.paused = false;
  }

  int _recordAttemptFailure(int workerIndex) {
    if (workerIndex == 0) {
      _primaryConsecutiveFailures++;
      return _primaryConsecutiveFailures;
    }
    final state = _extraWorkers[workerIndex];
    if (state == null) return 0;
    state.consecutiveFailures++;
    return state.consecutiveFailures;
  }

  /// Point-consuming requests cannot succeed on this account until its
  /// balance/allowance changes.  In a multi-account batch the logical task
  /// must therefore move to another worker instead of retrying the same
  /// account indefinitely.  Restrict this to the point/permission statuses;
  /// authentication and transport failures retain their normal retry policy.
  bool _isPointsFailure(Object error) {
    if (error is! NovelAiApiException) return false;
    return error.statusCode == 402 || error.statusCode == 403;
  }

  Duration _failureBackoff(int consecutiveFailures) {
    if (consecutiveFailures >= 2) return const Duration(seconds: 15);
    if (consecutiveFailures == 1) return const Duration(seconds: 5);
    return Duration.zero;
  }

  bool get _allWorkersPaused =>
      _primaryWorkerPaused &&
      _extraWorkers.values.every((state) => state.paused);

  void _wakeIdleWorkers() {
    if (!commandStatus.isGenerationActive.value ||
        commandStatus.isStopping.value) {
      return;
    }
    if (!_primaryWorkerPaused &&
        !commandStatus.isWaitingForNextGeneration.value &&
        !(currentCommand?.isExecuting.value ?? false)) {
      nextCommand();
    }
    for (final entry in _extraWorkers.entries.toList()) {
      final state = entry.value;
      if (!state.paused &&
          state.intervalTimer == null &&
          !(state.command?.isExecuting.value ?? false)) {
        _nextCommandForExtraWorker(entry.key);
      }
    }
  }

  _PromptGroupState? _ensureGroupSlotsReserved(int groupNumber) {
    final existing = _promptGroups[groupNumber];
    if (existing != null) return existing;

    final k = max(1, _runningSamplesPerGroup);
    final reservedBudget = _runningBatchTool?.kind == BatchToolKind.director &&
            _runningBatchTool?.directorType == 'bg-removal'
        ? 3
        : k;
    if (!_currentRunSaveToLocalOutput &&
        _currentMemoryRunReservedCards + reservedBudget >
            infoCardContentListLength) {
      _currentRunMemoryCapacityReached = true;
      _scheduler?.requestStop();
      return null;
    }

    if (k == 1) {
      final prevPromptRoll = _lastGroupPromptRoll;
      final promptRollCompleter = Completer<void>();
      _lastGroupPromptRoll = promptRollCompleter.future;
      final group = _PromptGroupState(
        groupNumber: groupNumber,
        sampleCount: 1,
        slotCards: const [],
        prevPromptRoll: prevPromptRoll,
        promptRollCompleter: promptRollCompleter,
      );
      _promptGroups[groupNumber] = group;
      return group;
    }

    final slotCards = List<Command<void, InfoCardContent>>.generate(
      k,
      (_) => Command.createAsyncNoParam(
        () async => InfoCardContent.fromEmpty(),
        initialValue: InfoCardContent.fromEmpty(),
      ),
      growable: false,
    );
    final totalGroups = _runningGroupCount == 0 ? null : _runningGroupCount;
    final appended = <Command<void, InfoCardContent>>[];
    for (var s = k - 1; s >= 0; s--) {
      final slot = slotCards[s];
      if (!_appendCardCommand(slot)) {
        for (final added in appended) {
          commandStatus.removeProgress(added);
          commandList.remove(added);
          _currentRunMemoryCards.remove(added);
          if (_currentRunProducedCardCount > 0) {
            _currentRunProducedCardCount--;
          }
        }
        return null;
      }
      appended.add(slot);
      commandStatus.setQueued(slot);
      commandStatus.setProgress(
        slot,
        taskNumber: groupNumber,
        totalTaskCount: totalGroups,
        sampleIndex: s,
        sampleCount: k,
      );
    }

    final prevPromptRoll = _lastGroupPromptRoll;
    final promptRollCompleter = Completer<void>();
    _lastGroupPromptRoll = promptRollCompleter.future;
    final group = _PromptGroupState(
      groupNumber: groupNumber,
      sampleCount: k,
      slotCards: slotCards,
      prevPromptRoll: prevPromptRoll,
      promptRollCompleter: promptRollCompleter,
    );
    _promptGroups[groupNumber] = group;
    if (!_disposed) notifyListeners();
    return group;
  }

  void _removeUnstartedQueuedSlots() {
    var removed = false;
    final slotsToRemove =
        commandList.where(commandStatus.isQueued).toList(growable: false);
    for (final slot in slotsToRemove) {
      commandStatus.removeProgress(slot);
      if (commandList.remove(slot)) {
        removed = true;
      }
      _currentRunMemoryCards.remove(slot);
      if (_currentRunProducedCardCount > 0) {
        _currentRunProducedCardCount--;
      }
    }
    for (final group in _promptGroups.values) {
      if (group.claimedSamples.isEmpty &&
          !group.promptRollCompleter.isCompleted) {
        group.promptRollCompleter.complete();
      }
    }
    if (removed && !_disposed) {
      notifyListeners();
    }
  }

  GenerationLease? _claimNextLease(int workerIndex) {
    final scheduler = _scheduler;
    if (scheduler == null) return null;
    if (scheduler.hasPendingRetry) {
      return scheduler.claim(workerIndex.toString());
    }
    if (!scheduler.hasMoreNewTasks) {
      return null;
    }
    final nextGroupNumber = _groupNumberForSubTask(scheduler.nextNewTaskNumber);
    final group = _ensureGroupSlotsReserved(nextGroupNumber);
    if (group == null) return null;
    final lease = scheduler.claim(workerIndex.toString());
    if (lease == null) {
      _removeUnstartedQueuedSlots();
      return null;
    }
    final claimedGroupNumber = _groupNumberForSubTask(lease.taskNumber);
    final claimedSampleIndex = _sampleIndexForSubTask(lease.taskNumber);
    final claimedGroup = _promptGroups[claimedGroupNumber];
    if (claimedGroup != null) {
      claimedGroup.claimedSamples.add(claimedSampleIndex);
      if (claimedSampleIndex >= 0 &&
          claimedSampleIndex < claimedGroup.slotCards.length) {
        final logicalTask = _logicalTasks.putIfAbsent(
          lease.taskNumber,
          _LogicalGenerationTask.new,
        );
        logicalTask.cardCommand ??= claimedGroup.slotCards[claimedSampleIndex];
      }
    }
    if (!_currentRunSaveToLocalOutput &&
        _runningBatchTool?.kind == BatchToolKind.director &&
        _runningBatchTool?.directorType == 'bg-removal') {
      _inFlightBgRemovalTasks.add(lease.taskNumber);
    }
    return lease;
  }

  void nextCommand() {
    if (!commandStatus.isGenerationActive.value || _primaryWorkerPaused) return;
    if (commandStatus.isWaitingForNextGeneration.value) return;

    // Skip if active command exists
    if (currentCommand != null && currentCommand!.isExecuting.value) return;

    final lease = _claimNextLease(0);
    if (_scheduler != null && lease == null) {
      _finishScheduledBatchIfNeeded();
      return;
    }
    _primaryLease = lease;
    final command = lease == null
        ? createGenerationCommand(
            workerIndex: 0,
            toolSnapshot: _runningBatchTool,
          )
        : createScheduledGenerationCommand(workerIndex: 0, lease: lease);
    final addTaskCard = lease == null ||
        _prepareScheduledTaskCard(command, lease, _tokenForWorker(0));
    command.isExecuting.addListener(() {
      if (_disposed) return;
      notifyListeners();
      // Only update after execution
      if (command.isExecuting.value) return;

      if (identical(currentCommand, command)) continueAfterGenerationAttempt();
    });

    // Execute command
    currentCommand = command;
    if (addTaskCard) {
      addAndRunCommand(command);
      if (!commandList.contains(command)) {
        _discardRejectedScheduledCommand(
          command: command,
          lease: lease,
          workerIndex: 0,
        );
      }
    } else {
      command();
    }
  }

  /// Runs one Director Tool against its source image. These go to the
  /// augment-image endpoint; they are billed by pixel count, and the Opus
  /// free allowance does not apply.
  Future<bool> runDirectorTool() async {
    if (_isSendingToolToBatch || _isPreparingDirector || _isPreparingEnhance) {
      return false;
    }
    if (commandStatus.isGenerationActive.value ||
        commandStatus.isStopping.value ||
        commandStatus.isMutatingConfig.value) {
      return false;
    }
    if (currentCommand != null && currentCommand!.isExecuting.value) {
      return false;
    }
    final config = payloadConfig.directorToolConfig;
    final imageBytes = config.imageBytes;
    if (imageBytes == null) return false;

    // Capture one immutable request snapshot at the click boundary. Response
    // handling must not be reclassified if the user prepares another tool or
    // image while this request is in flight.
    final stopRevision = _stopRevision;
    bool shouldSend() => !_disposed && stopRevision == _stopRevision;
    final requestRevision = config.requestRevision;
    final requestParameters = config.getRequestParameters();
    final toolType = config.type;
    final toolName = config.displayName;
    final sourceWidth = config.width;
    final sourceHeight = config.height;
    final settings = payloadConfig.settings;
    final token = _tokenForWorker(0);
    final proxy = settings.proxy;
    final headers = payloadConfig.getHeadersForToken(token);
    final storagePolicy = _storagePolicySnapshot(settings);
    final debugApiEnabled = settings.debugApiEnabled;
    final requestTimestamp = DateTime.now();
    final requestNumber = commandStatus.currentGenerationCount;
    commandStatus.generationTimestamp = requestTimestamp;

    _isPreparingDirector = true;
    _directorPreparationError = null;
    notifyListeners();
    late final Map<String, dynamic> payload;
    late final ApiMultipartBody? multipart;
    late final int requestWidth;
    late final int requestHeight;
    try {
      await _preparationFeedbackBarrier();
      if (!shouldSend()) return false;
      final prepared = await _prepareDirectorToolRequest(
        imageBytes: imageBytes,
        width: sourceWidth,
        height: sourceHeight,
      );
      final currentConfig = payloadConfig.directorToolConfig;
      if (!shouldSend() ||
          !identical(currentConfig, config) ||
          currentConfig.requestRevision != requestRevision ||
          commandStatus.isGenerationActive.value ||
          commandStatus.isStopping.value ||
          commandStatus.isMutatingConfig.value ||
          (currentCommand?.isExecuting.value ?? false)) {
        return false;
      }
      requestWidth = prepared.width;
      requestHeight = prepared.height;
      payload = <String, dynamic>{
        ...requestParameters,
        'width': requestWidth,
        'height': requestHeight,
        'image': prepared.imageB64,
      };
      // Takoma refuses the JSON body on its augment endpoint and expects the
      // official client's form: an `image` file part plus a `request` part
      // whose `image` field names that file part. Official NovelAI keeps the
      // JSON body it already accepts.
      multipart = settings.isTakomaToken(token)
          ? ApiMultipartBody(parts: <ApiMultipartPart>[
              ApiMultipartPart(
                field: 'image',
                fileName: 'blob',
                contentType: 'image/png',
                bytes: prepared.preparedBytes,
              ),
              ApiMultipartPart(
                field: 'request',
                fileName: 'blob',
                contentType: 'application/json',
                bytes:
                    Uint8List.fromList(utf8.encode(jsonEncode(<String, dynamic>{
                  ...requestParameters,
                  'width': requestWidth,
                  'height': requestHeight,
                  'image': 'image',
                }))),
              ),
            ])
          : null;
    } catch (error) {
      _directorPreparationError = error;
      return false;
    } finally {
      _isPreparingDirector = false;
      notifyListeners();
    }

    int? startingBalance;
    DateTime? startingBalanceTime;
    _SettlementEndpointSnapshot? startingSettlementEndpoint;
    late final Command<void, InfoCardContent> command;
    commandFunc() async {
      final requestApiBaseUrl = settings.apiBaseUrlForToken(token);
      final requestIdentity = '$requestApiBaseUrl\u0000$token\u0000$proxy';
      startingSettlementEndpoint = _SettlementEndpointSnapshot(
        proxy: proxy,
        apiBaseUrl: requestApiBaseUrl,
        identity: requestIdentity,
      );
      startingBalance = _lastAnlasBalances[requestIdentity];
      startingBalanceTime = _lastAnlasBalanceTimes[requestIdentity];
      try {
        if (!shouldSend()) throw const RequestNotSentException();
        final estimatedCost = estimateDirectorToolAnlas(
          tool: toolType,
          width: requestWidth,
          height: requestHeight,
        );
        if (estimatedCost > 0 && !settings.allowsPointsForToken(token)) {
          throw NovelAiApiException(
            tr('api_token_points_blocked_error'),
            statusCode: 403,
          );
        }
        final response = await _apiService.fetchData(ApiRequest(
          endpoint: settings.apiEndpointForToken(token, '/ai/augment-image'),
          proxy: proxy,
          headers: headers,
          payload: payload,
          multipart: multipart,
          shouldSend: shouldSend,
        ));
        final data = ApiService.requireSuccessfulData(
          response,
          operation: 'run Director Tools',
        );
        final unpacked = _imageService.processResponseImages(data);
        const backgroundVariants = ['Masked', 'Generated', 'Blend'];
        if (toolType == 'bg-removal' &&
            unpacked.length < backgroundVariants.length) {
          throw Exception(
            'Remove Background returned ${unpacked.length} image(s); expected 3.',
          );
        }
        final responseImages = toolType == 'bg-removal'
            ? unpacked.take(backgroundVariants.length).toList(growable: false)
            : [unpacked.first];
        // The request carries the source image inline; keep it out of the card.
        final info = Map<String, dynamic>.from(payload)..remove('image');
        final results = <InfoCardContent>[];
        late Command<void, InfoCardContent> siblingAnchor;
        for (final (index, imageBytes) in responseImages.indexed) {
          final variant =
              toolType == 'bg-removal' ? backgroundVariants[index] : toolName;
          final fileName = [
            _fileService.generateTimestampString(requestTimestamp),
            (requestNumber + index).toString().padLeft(6, '0'),
            toolType,
            if (toolType == 'bg-removal') variant.toLowerCase(),
            '${_fileService.generateRandomString()}.png',
          ].join('-');
          final storageRequest = GeneratedImageStorageRequest(
            logicalTaskId:
                'director:${requestTimestamp.microsecondsSinceEpoch}:'
                '$toolType:$index',
            pngBytes: imageBytes,
            fileName: fileName,
            storagePolicy: storagePolicy,
          );
          final storageSubmission = _generatedImageStorage.submit(
            storageRequest,
          );
          if (requestTimestamp == commandStatus.generationTimestamp) {
            commandStatus.currentGenerationCount++;
          }
          final resultInfo = <String, dynamic>{
            ...info,
            if (toolType == 'bg-removal') 'background_removal_variant': variant,
          };
          final resultLabel =
              toolType == 'bg-removal' ? '$toolName · $variant' : toolName;
          late Command<void, InfoCardContent> resultCommand;
          final content = InfoCardContent(
            title: fileName,
            info:
                '$resultLabel\n${resultInfo.entries.map((e) => '${e.key}: ${e.value}').join('\n')}',
            additionalInfo: resultInfo,
            imageArtifact: storageSubmission.artifact,
            retryImageStorage: () => _retryImageStorage(
              command: resultCommand,
              request: storageRequest,
            ),
            // One API request produced all three variants; report its total
            // cost once instead of making every card look separately billed.
            anlasCost: index == 0 ? estimatedCost : null,
            anlasCostIsEstimated: index == 0,
          );
          results.add(content);
          if (index == 0) {
            resultCommand = command;
            siblingAnchor = command;
          } else {
            resultCommand = _insertCompletedSiblingResult(
              insertBefore: siblingAnchor,
              content: content,
            );
            siblingAnchor = resultCommand;
          }
          unawaited(_watchScheduledStorage(storageSubmission));
        }
        commandStatus.clearState(command);
        return results.first;
      } catch (e) {
        if (_disposed) return InfoCardContent.fromEmpty();
        return InfoCardContent(
          title: 'Error occurred in Director Tools.',
          info: e.toString(),
          additionalInfo: const {},
        );
      }
    }

    command = Command.createAsyncNoParam(
      commandFunc,
      initialValue: InfoCardContent.fromEmpty(),
    );
    command.isExecuting.addListener(() {
      if (_disposed) return;
      notifyListeners();
      if (command.isExecuting.value) return;
      if (command.value.imageBytes != null && !debugApiEnabled) {
        unawaited(_refreshSingleResultBalance(
          command: command,
          token: token,
          startingBalance: startingBalance,
          startingBalanceTime: startingBalanceTime,
          settlementEndpoint: startingSettlementEndpoint,
          startingBalanceIdentity: startingSettlementEndpoint?.identity,
        ));
      }
    });
    lastDirectorCommand = command;
    currentCommand = command;
    addAndRunCommand(command);
    return true;
  }

  Command<void, InfoCardContent> _addCompletedResult(InfoCardContent content) {
    final command = Command.createAsyncNoParam(
      () async => content,
      initialValue: content,
    );
    if (_appendCardCommand(command)) {
      notifyListeners();
    }
    return command;
  }

  Command<void, InfoCardContent> _insertCompletedSiblingResult({
    required Command<void, InfoCardContent> insertBefore,
    required InfoCardContent content,
  }) {
    final command = Command.createAsyncNoParam(
      () async => content,
      initialValue: content,
    );
    while (commandList.length >= infoCardContentListLength) {
      if (!_currentRunSaveToLocalOutput &&
          commandStatus.isGenerationActive.value &&
          _currentRunMemoryCards.contains(commandList.first)) {
        _currentRunMemoryCapacityReached = true;
        _scheduler?.requestStop();
        return command;
      }
      commandStatus.removeProgress(commandList.removeAt(0));
    }
    final anchorIndex = commandList.indexOf(insertBefore);
    if (anchorIndex >= 0) {
      commandList.insert(anchorIndex, command);
    } else {
      commandList.add(command);
    }
    if (commandStatus.isGenerationActive.value) {
      _currentRunProducedCardCount++;
      if (!_currentRunSaveToLocalOutput) {
        _currentRunMemoryCards.add(command);
      }
    }
    notifyListeners();
    return command;
  }

  void clearDirectorResult() {
    lastDirectorCommand = null;
    notifyListeners();
  }

  /// Runs one generation outside the start/stop loop (used by the
  /// img2img page's "generate once" action).
  void runSingleGeneration() {
    if (_isSendingToolToBatch ||
        _isPreparingEnhance ||
        _isPreparingDirector ||
        _isPreparingStart ||
        isDraggingNSamples ||
        isSavingNSamples) {
      return;
    }
    if (commandStatus.isGenerationActive.value ||
        commandStatus.isStopping.value ||
        commandStatus.isMutatingConfig.value) {
      return;
    }
    if (currentCommand != null && currentCommand!.isExecuting.value) return;
    if (_needsPreStartSplitResolution(saveToLocalOutput: true)) {
      final prepToken = ++_prepareStartSeq;
      _activePrepareStartToken = prepToken;
      _lastStartPreparationError = null;
      final stopRevision = _stopRevision;
      final startTarget = captureNSamplesTarget();
      notifyListeners();
      unawaited(_prepareAndRunSingleGeneration(
        prepToken: prepToken,
        stopRevision: stopRevision,
        startTarget: startTarget,
      ));
      return;
    }
    _runSingleGenerationNow();
  }

  Future<void> _prepareAndRunSingleGeneration({
    required int prepToken,
    required int stopRevision,
    required Object startTarget,
  }) async {
    final ready = await ensureI2iCostEstimateReady(prepareToken: prepToken);
    if (_disposed || _activePrepareStartToken != prepToken) {
      return;
    }
    _activePrepareStartToken = null;
    notifyListeners();
    if (stopRevision != _stopRevision ||
        captureNSamplesTarget() != startTarget ||
        _isSendingToolToBatch ||
        _isPreparingEnhance ||
        _isPreparingDirector ||
        isDraggingNSamples ||
        isSavingNSamples ||
        commandStatus.isGenerationActive.value ||
        commandStatus.isStopping.value ||
        commandStatus.isMutatingConfig.value ||
        (currentCommand?.isExecuting.value ?? false)) {
      return;
    }
    if (!ready) {
      final errorContent = InfoCardContent(
        title: 'Error occurred in generation process.',
        info: _lastStartPreparationError ?? tr('i2i_split_prepare_failed'),
        additionalInfo: const {},
      );
      final command = Command.createAsyncNoParam(
        () async => errorContent,
        initialValue: errorContent,
      );
      currentCommand = command;
      addAndRunCommand(command);
      return;
    }
    _runSingleGenerationNow();
  }

  void _runSingleGenerationNow() {
    final cycleCount =
        lockToAllCombinations ? payloadConfig.totalCombinationTaskCount : null;
    if (lockToAllCombinations && cycleCount == null) {
      notifyListeners();
      return;
    }
    final paramConfig = payloadConfig.paramConfig;
    if (!paramConfig.randomSeed && paramConfig.seed == null) {
      paramConfig.seed = 0;
    }
    final candidateTokens = payloadConfig.settings.effectiveApiTokens;
    final eligibleTokens = candidateTokens
        .where((entry) => isTokenEligibleForCurrentGeneration(entry.token))
        .toList(growable: false);
    if (eligibleTokens.isEmpty &&
        candidateTokens.isNotEmpty &&
        !payloadConfig.settings.debugApiEnabled) {
      final sampleToken =
          candidateTokens.firstOrNull?.token ?? payloadConfig.settings.apiKey;
      final cost = estimateCurrentGenerationCostForToken(sampleToken);
      final errorInfo = cost > 0
          ? '${tr('generation_no_eligible_points_accounts')}\n${tr('api_token_points_blocked_error')}'
          : '${tr('generation_no_eligible_free_accounts')}\n${tr('api_token_free_blocked_error')}';
      final errorContent = InfoCardContent(
        title: 'Error occurred in generation process.',
        info: errorInfo,
        additionalInfo: const {},
      );
      final command = Command.createAsyncNoParam(
        () async => errorContent,
        initialValue: errorContent,
      );
      currentCommand = command;
      addAndRunCommand(command);
      return;
    }
    if (effectiveSamplesPerTask > 1) {
      _startGenerationNow(saveToLocalOutput: true, overrideGroupCount: 1);
      return;
    }
    commandStatus.generationTimestamp = DateTime.now();
    final command = createGenerationCommand(workerIndex: 0);
    command.isExecuting.addListener(notifyListeners);
    currentCommand = command;
    addAndRunCommand(command);
  }

  /// Runs one Enhance pass: a plain img2img request built from the Enhance
  /// destination's own source image, at the preset strength/noise and the
  /// magnified size. Returns false when busy or without a source image.
  Future<bool> runEnhanceGeneration() async {
    if (_isSendingToolToBatch ||
        _isPreparingEnhance ||
        _isPreparingDirector ||
        commandStatus.isGenerationActive.value ||
        commandStatus.isStopping.value ||
        commandStatus.isMutatingConfig.value) {
      return false;
    }
    if (currentCommand != null && currentCommand!.isExecuting.value) {
      return false;
    }
    final enhance = payloadConfig.enhanceConfig;
    final bytes = enhance.imageBytes;
    if (bytes == null) return false;
    final stopRevision = _stopRevision;
    bool shouldSend() => !_disposed && stopRevision == _stopRevision;
    final imageRevision = enhance.imageRevision;
    final scale = enhance.scale;
    final presetIndex = enhance.presetIndex;
    final showIndividualSettings = enhance.showIndividualSettings;
    final strength = enhance.strength;
    final noise = enhance.noise;
    final model = enhance.sourceModel ??
        baseModelForInpaintTransport(payloadConfig.paramConfig.model) ??
        payloadConfig.paramConfig.model;
    final useMax = enhance.usesMax(model);
    if (!useMax && !enhance.availableScales.contains(scale)) return false;
    final target = enhance.requestSize(model);
    final generationFingerprint = _enhancePreparationFingerprint();

    _isPreparingEnhance = true;
    _enhancePreparationError = null;
    notifyListeners();
    try {
      await _preparationFeedbackBarrier();
      if (!shouldSend()) return false;
      final plan = await preparePlainImg2ImgBytesInBackground(
        imageBytes: bytes,
        sourceWidth: enhance.width,
        sourceHeight: enhance.height,
        targetWidth: target.width,
        targetHeight: target.height,
        strength: strength,
        noise: noise,
        addOriginalImage: false,
        transparentBackground: EnhanceRequestOptions.supportsMax(model),
      );
      final currentEnhance = payloadConfig.enhanceConfig;
      if (!shouldSend() ||
          !identical(currentEnhance, enhance) ||
          commandStatus.isGenerationActive.value ||
          commandStatus.isStopping.value ||
          commandStatus.isMutatingConfig.value ||
          (currentCommand?.isExecuting.value ?? false) ||
          !currentEnhance.hasImage ||
          currentEnhance.imageRevision != imageRevision ||
          currentEnhance.scale != scale ||
          currentEnhance.presetIndex != presetIndex ||
          currentEnhance.showIndividualSettings != showIndividualSettings ||
          currentEnhance.strength != strength ||
          currentEnhance.noise != noise ||
          currentEnhance.requestSize(model) != target ||
          _enhancePreparationFingerprint() != generationFingerprint) {
        return false;
      }

      final seed = EnhanceRequestOptions.nextSeed();
      commandStatus.generationTimestamp = DateTime.now();
      final command = createGenerationCommand(
        workerIndex: 0,
        presetBatch: I2iRequestBatch(
          plans: [plan],
          serial: true,
          summary: plan.summary,
        ),
        seedOverride: seed,
        enhanceOptions: EnhanceRequestOptions(upscale: useMax),
      );
      command.isExecuting.addListener(notifyListeners);
      lastEnhanceCommand = command;
      currentCommand = command;
      _isPreparingEnhance = false;
      addAndRunCommand(command);
      return true;
    } catch (error) {
      _enhancePreparationError = error;
      return false;
    } finally {
      if (_isPreparingEnhance) {
        _isPreparingEnhance = false;
        notifyListeners();
      }
    }
  }

  void clearEnhanceResult() {
    lastEnhanceCommand = null;
    notifyListeners();
  }

  String _enhancePreparationFingerprint() {
    final settings = payloadConfig.settings;
    return jsonEncode({
      'generation': _generationRetryFingerprint(),
      'enhance_revision': payloadConfig.enhanceConfig.imageRevision,
      'enhance_source_model': payloadConfig.enhanceConfig.sourceModel,
      'enhance_max': payloadConfig.enhanceConfig.maxSelected,
      'enhance_scale': payloadConfig.enhanceConfig.scale,
      'enhance_strength': payloadConfig.enhanceConfig.strength,
      'enhance_noise': payloadConfig.enhanceConfig.noise,
      'api_key': settings.apiKey,
      'proxy': settings.proxy,
      'debug_api_enabled': settings.debugApiEnabled,
      'debug_api_path': settings.debugApiPath,
      'output_folder_path': settings.outputFolderPath,
      'image_save_format': settings.imageSaveFormat.jsonValue,
    });
  }

  void _nextCommandForExtraWorker(int workerIndex) {
    if (!commandStatus.isGenerationActive.value) return;
    final state = _extraWorkers[workerIndex];
    if (state == null || state.paused) return;
    if (state.command != null && state.command!.isExecuting.value) return;

    final lease = _claimNextLease(workerIndex);
    if (_scheduler != null && lease == null) {
      _finishScheduledBatchIfNeeded();
      return;
    }
    state.lease = lease;
    final command = lease == null
        ? createGenerationCommand(
            workerIndex: workerIndex,
            toolSnapshot: _runningBatchTool,
          )
        : createScheduledGenerationCommand(
            workerIndex: workerIndex,
            lease: lease,
          );
    final addTaskCard = lease == null ||
        _prepareScheduledTaskCard(
          command,
          lease,
          _tokenForWorker(workerIndex),
        );
    command.isExecuting.addListener(() {
      if (_disposed) return;
      notifyListeners();
      if (command.isExecuting.value) return;
      if (identical(_extraWorkers[workerIndex], state) &&
          identical(state.command, command)) {
        _continueExtraWorkerAfterAttempt(workerIndex);
      }
    });
    state.command = command;
    if (addTaskCard) {
      addAndRunCommand(command);
      if (!commandList.contains(command)) {
        _discardRejectedScheduledCommand(
          command: command,
          lease: lease,
          workerIndex: workerIndex,
        );
      }
    } else {
      command();
    }
  }

  void _showWorkerWaiting(int workerIndex, Duration delay) {
    final failures = workerIndex == 0
        ? _primaryConsecutiveFailures
        : (_extraWorkers[workerIndex]?.consecutiveFailures ?? 0);
    if (failures == 0 || delay == Duration.zero) return;
    final card = _logicalTaskForWorker(workerIndex)?.cardCommand;
    if (card == null) return;
    final attempt = _leaseForWorker(workerIndex)?.attemptNumber ?? failures;
    commandStatus.setWaiting(card,
        retryAt: DateTime.now().add(delay),
        message: '${tr('generation_retry_attempt', namedArgs: {
              'attempt': '$attempt'
            })} · ${card.value.info}');
  }

  void _continueExtraWorkerAfterAttempt(int workerIndex) {
    if (!commandStatus.isGenerationActive.value) return;

    final schedulerStatus = _scheduler?.status;
    if (schedulerStatus != null) {
      if (schedulerStatus.stopRequested) {
        if (schedulerStatus.finished) stopGeneration();
        return;
      }
      if (schedulerStatus.finished) {
        stopGeneration();
        return;
      }
    } else {
      final generationCount = payloadConfig.generationCount;
      if (generationCount != 0 &&
          commandStatus.currentGenerationCount >= generationCount) {
        stopGeneration();
        return;
      }
    }

    final state = _extraWorkers[workerIndex];
    if (state == null) return;
    if (state.paused || state.consecutiveFailures >= 5) {
      state.paused = true;
      if (_allWorkersPaused) stopGeneration();
      _wakeIdleWorkers();
      return;
    }
    state.intervalTimer?.cancel();
    final configuredDelay = Duration(
      seconds: payloadConfig.generationIntervalSec,
    );
    final backoff = _failureBackoff(state.consecutiveFailures);
    final delay =
        configuredDelay.compareTo(backoff) >= 0 ? configuredDelay : backoff;
    if (delay == Duration.zero) {
      _nextCommandForExtraWorker(workerIndex);
      return;
    }
    _showWorkerWaiting(workerIndex, delay);
    state.intervalTimer = Timer(delay, () {
      state.intervalTimer = null;
      _nextCommandForExtraWorker(workerIndex);
    });
  }

  void _startExtraWorkers() {
    // Keep every enabled account available even for a one-image batch.  A
    // task rejected by the first account for lack of Anlas must be able to
    // move to a second account rather than retrying the same worker.
    for (var index = 1; index < _activeTokens.length; index++) {
      _extraWorkers[index] = _WorkerState();
      _nextCommandForExtraWorker(index);
    }
  }

  void _clearExtraWorkers() {
    for (final state in _extraWorkers.values) {
      state.intervalTimer?.cancel();
    }
    _extraWorkers.clear();
  }

  void _cancelWorkerIntervals() {
    for (final state in _extraWorkers.values) {
      state.intervalTimer?.cancel();
      state.intervalTimer = null;
    }
  }

  bool _needsPreStartSplitResolution({required bool saveToLocalOutput}) {
    if (!isI2iInpaintPendingSplitResolution) return false;
    if (payloadConfig.paramConfig.nSamples > 1) {
      return true;
    }
    if (!payloadConfig.settings.debugApiEnabled) {
      final tokens = payloadConfig.settings.effectiveApiTokens;
      if (tokens.any((entry) => !entry.allowFree || !entry.allowPoints)) {
        return true;
      }
    }
    return false;
  }

  void startGeneration({
    bool saveToLocalOutput = true,
    bool allowAsyncSplitPrep = true,
  }) {
    if (_isSendingToolToBatch ||
        _isPreparingEnhance ||
        _isPreparingDirector ||
        _isPreparingStart ||
        isDraggingNSamples ||
        isSavingNSamples) {
      return;
    }
    if (commandStatus.isGenerationActive.value ||
        commandStatus.isStopping.value ||
        commandStatus.isMutatingConfig.value ||
        (currentCommand?.isExecuting.value ?? false)) {
      return;
    }
    if (!allowAsyncSplitPrep && isI2iInpaintPendingSplitResolution) {
      return;
    }
    if (_needsPreStartSplitResolution(saveToLocalOutput: saveToLocalOutput)) {
      final prepToken = ++_prepareStartSeq;
      _activePrepareStartToken = prepToken;
      _lastStartPreparationError = null;
      final stopRevision = _stopRevision;
      final startTarget = captureNSamplesTarget();
      notifyListeners();
      unawaited(_prepareAndStartGeneration(
        saveToLocalOutput: saveToLocalOutput,
        prepToken: prepToken,
        stopRevision: stopRevision,
        startTarget: startTarget,
      ));
      return;
    }
    _startGenerationNow(saveToLocalOutput: saveToLocalOutput);
  }

  Future<void> _prepareAndStartGeneration({
    required bool saveToLocalOutput,
    required int prepToken,
    required int stopRevision,
    required Object startTarget,
  }) async {
    final ready = await ensureI2iCostEstimateReady(prepareToken: prepToken);
    if (_disposed || _activePrepareStartToken != prepToken) {
      return;
    }
    _activePrepareStartToken = null;
    notifyListeners();
    if (stopRevision != _stopRevision ||
        captureNSamplesTarget() != startTarget ||
        _isSendingToolToBatch ||
        _isPreparingEnhance ||
        _isPreparingDirector ||
        isDraggingNSamples ||
        isSavingNSamples ||
        commandStatus.isGenerationActive.value ||
        commandStatus.isStopping.value ||
        commandStatus.isMutatingConfig.value ||
        (currentCommand?.isExecuting.value ?? false)) {
      return;
    }
    if (!ready) {
      final errorContent = InfoCardContent(
        title: 'Error occurred in generation process.',
        info: _lastStartPreparationError ?? tr('i2i_split_prepare_failed'),
        additionalInfo: const {},
      );
      final command = Command.createAsyncNoParam(
        () async => errorContent,
        initialValue: errorContent,
      );
      currentCommand = command;
      addAndRunCommand(command);
      return;
    }
    _startGenerationNow(saveToLocalOutput: saveToLocalOutput);
  }

  void _startGenerationNow({
    bool saveToLocalOutput = true,
    int? overrideGroupCount,
  }) {
    final cycleCount =
        lockToAllCombinations ? payloadConfig.totalCombinationTaskCount : null;
    if (lockToAllCombinations && cycleCount == null) {
      notifyListeners();
      return;
    }
    final paramConfig = payloadConfig.paramConfig;
    if (!paramConfig.randomSeed && paramConfig.seed == null) {
      paramConfig.seed = 0;
      notifyListeners();
    }
    _generationIntervalTimer?.cancel();
    commandStatus.isWaitingForNextGeneration.value = false;
    _primaryConsecutiveFailures = 0;
    _primaryWorkerPaused = false;
    if (!payloadConfig.settings.rememberSequentialProgress) {
      if (activeBatchTool == null ||
          activeBatchTool!.usesPrompt &&
              payloadConfig.promptMode == PromptMode.random) {
        payloadConfig.resetSequentialState();
      }
      _cachedPayloadResult = null;
      _cachedI2iBatch = null;
      _cachedRetryFingerprint = null;
      _cachedDiagnosticContext = null;
    }
    _clearExtraWorkers();
    for (final group in _promptGroups.values) {
      if (!group.promptRollCompleter.isCompleted) {
        group.promptRollCompleter.complete();
      }
    }
    _promptGroups.clear();
    _lastGroupPromptRoll = Future<void>.value();
    if (overrideGroupCount == null && lockToAllCombinations) {
      payloadConfig.generationCount = cycleCount!;
    }
    final candidateTokens = payloadConfig.settings.effectiveApiTokens;
    final eligibleEntries = candidateTokens
        .where((entry) => isTokenEligibleForCurrentGeneration(entry.token))
        .toList(growable: false);
    if (eligibleEntries.isEmpty &&
        candidateTokens.isNotEmpty &&
        !payloadConfig.settings.debugApiEnabled) {
      final sampleToken =
          candidateTokens.firstOrNull?.token ?? payloadConfig.settings.apiKey;
      final cost = estimateCurrentGenerationCostForToken(sampleToken);
      final errorInfo = cost > 0
          ? '${tr('generation_no_eligible_points_accounts')}\n${tr('api_token_points_blocked_error')}'
          : '${tr('generation_no_eligible_free_accounts')}\n${tr('api_token_free_blocked_error')}';
      final errorContent = InfoCardContent(
        title: 'Error occurred in generation process.',
        info: errorInfo,
        additionalInfo: const {},
      );
      final command = Command.createAsyncNoParam(
        () async => errorContent,
        initialValue: errorContent,
      );
      currentCommand = command;
      addAndRunCommand(command);
      return;
    }
    final groupCount = overrideGroupCount ?? payloadConfig.generationCount;
    final batchTool = activeBatchTool;
    final splitInpaint = isSplitInpaintActive;
    final samplesPerGroup =
        (batchTool != null || splitInpaint) ? 1 : max(1, paramConfig.nSamples);
    final totalSubTasks = groupCount == 0 ? 0 : groupCount * samplesPerGroup;

    int workerSlotsForEntry(ApiTokenConfig entry) {
      if (totalSubTasks == 0) return entry.concurrency;
      return min(totalSubTasks, entry.concurrency);
    }

    // Every account exposes one or more worker slots according to its
    // configured concurrency. All providers (NovelAI and Takoma) send
    // n_samples=1 per request, expanding each prompt group across K independent
    // sub-tasks (shared prompt/parameters, consecutive seeds) so pipelined
    // workers can claim group g+1 as soon as slots finish without barrier wait.
    final activeEntries = !payloadConfig.settings.debugApiEnabled
        ? [
            for (final entry in eligibleEntries)
              ...List<ApiTokenConfig>.generate(
                workerSlotsForEntry(entry),
                (_) => entry,
              ),
          ]
        : eligibleEntries;
    final workerCount = activeEntries.length;
    _activeTokens =
        activeEntries.map((entry) => entry.token).toList(growable: false);
    _activeTokenLabels =
        activeEntries.map((entry) => entry.label).toList(growable: false);
    if (_activeTokens.isEmpty) return;
    _runningGroupCount = groupCount;
    _runningSamplesPerGroup = samplesPerGroup;
    _logicalTasks.clear();
    _scheduler = GenerationScheduler(
      taskCount: totalSubTasks,
      workerIds: List.generate(workerCount, (index) => index.toString()),
    );
    final batch = _BatchAccounting(
      <String>{..._activeTokens}.toList(growable: false),
      reconcileBalances: !payloadConfig.settings.debugApiEnabled,
    );
    for (final token in batch.tokens) {
      final endpoint =
          _captureSettlementEndpoint(payloadConfig.settings, token);
      batch.endpoints[token] = endpoint;
      final knownBalance = _lastAnlasBalances[endpoint.identity];
      if (knownBalance != null) {
        batch.startingBalances[token] = knownBalance;
        batch.startingBalanceIdentities[token] = endpoint.identity;
      }
    }
    _activeBatch = batch;
    _runningBatchTool = batchTool;
    _currentRunSaveToLocalOutput = saveToLocalOutput;
    _currentRunMemoryCards.clear();
    _inFlightBgRemovalTasks.clear();
    _currentRunProducedCardCount = 0;
    _currentRunMemoryCapacityReached = false;
    if (batch.reconcileBalances) {
      for (final token in batch.tokens) {
        batch.baselineFutures[token] =
            _captureBatchStartingBalance(batch, token);
      }
    }
    commandStatus.currentGenerationCount = 0;
    commandStatus.isStopping.value = false;
    commandStatus.isGenerationActive.value = true;
    commandStatus.generationTimestamp = DateTime.now();
    nextCommand();
    _startExtraWorkers();
  }

  void _finishScheduledBatchIfNeeded() {
    if (_scheduler?.status.finished == true) {
      stopGeneration();
    }
  }

  void stopGeneration() {
    if (_activePrepareStartToken != null &&
        !commandStatus.isGenerationActive.value &&
        _scheduler == null) {
      _stopRevision++;
      _activePrepareStartToken = null;
      notifyListeners();
      return;
    }
    final scheduler = _scheduler;
    if (!commandStatus.isStopping.value) {
      _stopRevision++;
      commandStatus.isStopping.value = true;
      scheduler?.requestStop();
      _removeUnstartedQueuedSlots();
      _generationIntervalTimer?.cancel();
      _generationIntervalTimer = null;
      _cancelWorkerIntervals();
      for (final card in commandList) {
        if (commandStatus.waitingFor(card) != null) {
          commandStatus.clearState(card);
        }
      }
      commandStatus.isWaitingForNextGeneration.value = false;
    }
    if (scheduler != null && !scheduler.status.finished) {
      return;
    }
    _completeGenerationStop();
  }

  void _completeGenerationStop() {
    _clearExtraWorkers();
    _removeUnstartedQueuedSlots();
    commandStatus.isGenerationActive.value = false;
    commandStatus.isStopping.value = false;
    final batch = _activeBatch;
    _activeBatch = null;
    _runningBatchTool = null;
    _currentRunSaveToLocalOutput = true;
    _currentRunMemoryCards.clear();
    _inFlightBgRemovalTasks.clear();
    if (batch != null) {
      batch.stopped = true;
      if (batch.reconcileBalances) _tryFinalizeBatch(batch);
    }
    for (final group in _promptGroups.values) {
      if (!group.promptRollCompleter.isCompleted) {
        group.promptRollCompleter.complete();
      }
    }
    _promptGroups.clear();
    _lastGroupPromptRoll = Future<void>.value();
    _runningSamplesPerGroup = 1;
    _runningGroupCount = 0;
    _scheduler = null;
    _primaryLease = null;
    _activeTokens = [];
    _activeTokenLabels = [];
  }

  void scheduleNextGeneration({Duration minimumDelay = Duration.zero}) {
    if (!commandStatus.isGenerationActive.value) return;

    _generationIntervalTimer?.cancel();
    final configuredDelay = Duration(
      seconds: payloadConfig.generationIntervalSec,
    );
    final delay = configuredDelay.compareTo(minimumDelay) >= 0
        ? configuredDelay
        : minimumDelay;
    if (delay == Duration.zero) {
      nextCommand();
      return;
    }

    _showWorkerWaiting(0, delay);
    commandStatus.isWaitingForNextGeneration.value = true;
    _generationIntervalTimer = Timer(delay, () {
      _generationIntervalTimer = null;
      commandStatus.isWaitingForNextGeneration.value = false;
      nextCommand();
    });
  }

  @visibleForTesting
  void continueAfterGenerationAttempt() {
    if (!commandStatus.isGenerationActive.value) return;

    final schedulerStatus = _scheduler?.status;
    if (schedulerStatus != null) {
      if (schedulerStatus.stopRequested) {
        if (schedulerStatus.finished) stopGeneration();
        return;
      }
      if (schedulerStatus.finished) {
        stopGeneration();
        return;
      }
    } else {
      final generationCount = payloadConfig.generationCount;
      if (generationCount != 0 &&
          commandStatus.currentGenerationCount >= generationCount) {
        stopGeneration();
        return;
      }
    }
    if (_primaryWorkerPaused || _primaryConsecutiveFailures >= 5) {
      _primaryWorkerPaused = true;
      if (_allWorkersPaused) stopGeneration();
      _wakeIdleWorkers();
      return;
    }
    scheduleNextGeneration(
      minimumDelay: _failureBackoff(_primaryConsecutiveFailures),
    );
  }

  void toggleGeneration() {
    if (commandStatus.isStopping.value) return;
    if (commandStatus.isGenerationActive.value) {
      stopGeneration();
    } else {
      startGeneration();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generationIntervalTimer?.cancel();
    _clearExtraWorkers();
    nextCostEstimate.dispose();
    super.dispose();
  }

  /// Make PayloadResult into readable Map<String, dynamic> for better visualization
  Map<String, dynamic> digestPayloadResult(
    PayloadGenerationResult payloadResult,
  ) {
    // 明确将 payload 转换为可空动态类型
    final additionalInfo = Map<String, dynamic>.from(payloadResult.payload);
    if (additionalInfo.containsKey('req_type')) {
      return additionalInfo..remove('image');
    }

    // 使用 Map.from 确保 parameters 的类型为 Map<String, dynamic>
    final additionalInfoParam = Map<String, dynamic>.from(
      additionalInfo['parameters']! as Map,
    );

    // 移除不需要的键
    for (final key in [
      'reference_image_multiple',
      'reference_information_extracted_multiple',
      'reference_strength_multiple',
      'director_reference_images',
      'director_reference_descriptions',
      'director_reference_information_extracted',
      'director_reference_strength_values',
      'director_reference_secondary_strength_values',
      'image',
      'mask',
    ]) {
      additionalInfoParam.remove(key);
    }

    additionalInfo.remove('parameters');

    // 合并时使用显式类型转换
    additionalInfo.addAll(additionalInfoParam.cast<String, dynamic>());

    return additionalInfo;
  }

  String _getSafeFileName(String fileName) {
    String safeName = fileName.replaceAll(RegExp(r'[<>"/\\|?*{}\[\]]'), '');
    safeName = safeName.replaceAll(RegExp(r'[:]'), '_');
    return safeName.substring(0, min(200, safeName.length));
  }

  void setUC(String value) {
    payloadConfig.setNegativePromptFromString(value);
    notifyListeners();
  }
}
