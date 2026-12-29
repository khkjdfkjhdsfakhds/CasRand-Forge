import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/core/constants/parameters.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/displayed_image_size.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/navigation_request.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/services/config_service.dart';

class ImageDimensions {
  final int width;
  final int height;

  const ImageDimensions({required this.width, required this.height});
}

typedef ImageDimensionsReader = Future<ImageDimensions> Function(
  Uint8List bytes,
);

typedef ImagePreviewCreator = Future<Uint8List> Function(
  Uint8List bytes,
  ImageDimensions dimensions,
);

typedef _TargetImageState = ({Object config, int revision});

typedef _HandoffTargetGuard = ({
  _TargetImageState imageState,
  String? configUuid,
  GenerationTarget generationTarget,
  PromptScheme scheme,
  GenerationProfile activeProfile,
  int importedFixedRevision,
});

bool _defaultIsGenerationLocked() {
  if (!GetIt.I.isRegistered<CommandStatus>()) return false;
  final status = GetIt.I<CommandStatus>();
  return status.isGenerationActive.value ||
      status.isStopping.value ||
      status.isMutatingConfig.value;
}

String? _readCurrentConfigUuid() {
  if (!GetIt.I.isRegistered<ConfigService>()) return null;
  try {
    return GetIt.I<ConfigService>().currentUuid;
  } on Error {
    return null;
  }
}

enum ImageHandoffAction { imageToImage, inpaint, enhance, directorTools }

enum ImageHandoffPhase { idle, preparing, failure }

ImageDimensions _readImageDimensionsInBackground(Uint8List bytes) {
  final size = displayedImageSize(bytes);
  if (size.width <= 0 || size.height <= 0) {
    throw const FormatException('Image dimensions are unavailable.');
  }
  return ImageDimensions(width: size.width, height: size.height);
}

Future<ImageDimensions> _defaultImageDimensionsReader(Uint8List bytes) {
  return compute(_readImageDimensionsInBackground, bytes);
}

const int _handoffPreviewLongestEdge = 512;

Uint8List _resizeHandoffPreview(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const FormatException('Image preview could not be decoded.');
  }
  final source = img.bakeOrientation(decoded);
  final landscape = source.width >= source.height;
  final preview = img.copyResize(
    source,
    width: landscape ? _handoffPreviewLongestEdge : null,
    height: landscape ? null : _handoffPreviewLongestEdge,
    interpolation: img.Interpolation.linear,
  );
  return Uint8List.fromList(img.encodePng(preview, level: 3));
}

Future<Uint8List> _defaultImagePreviewCreator(
  Uint8List bytes,
  ImageDimensions dimensions,
) {
  if (dimensions.width <= _handoffPreviewLongestEdge &&
      dimensions.height <= _handoffPreviewLongestEdge) {
    return SynchronousFuture(bytes);
  }
  return compute(_resizeHandoffPreview, bytes);
}

/// Coordinates result-image handoffs so navigation can paint before image
/// preparation begins. Only the latest request is allowed to commit.
class ImageHandoffCoordinator extends ChangeNotifier {
  final PayloadConfig payloadConfig;
  final NavigationRequest navigation;
  final ImageDimensionsReader _readDimensions;
  final ImagePreviewCreator _createPreview;
  final bool Function() _isGenerationLocked;

  ImageHandoffPhase _phase = ImageHandoffPhase.idle;
  ImageHandoffAction? _action;
  Uint8List? _bytes;
  Map<String, dynamic>? _metadata;
  String? _prompt;
  String? _model;
  bool _updateFixedProfile = false;
  Object? _error;
  int _generation = 0;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  ImageHandoffCoordinator({
    required this.payloadConfig,
    required this.navigation,
    ImageDimensionsReader? readDimensions,
    ImagePreviewCreator? createPreview,
    bool Function()? isGenerationLocked,
  })  : _readDimensions = readDimensions ?? _defaultImageDimensionsReader,
        _createPreview = createPreview ?? _defaultImagePreviewCreator,
        _isGenerationLocked = isGenerationLocked ?? _defaultIsGenerationLocked;

  ImageHandoffPhase get phase => _phase;
  ImageHandoffAction? get action => _action;
  Object? get error => _error;

  bool isPreparing(ImageHandoffAction action) =>
      _phase == ImageHandoffPhase.preparing && _action == action;

  bool hasFailed(ImageHandoffAction action) =>
      _phase == ImageHandoffPhase.failure && _action == action;

  bool useAsBaseImage(Uint8List bytes) {
    return _start(
      action: ImageHandoffAction.imageToImage,
      bytes: bytes,
      navigate: () => navigation.goToI2i(I2iEntryMode.baseImage),
    );
  }

  bool sendToEnhance(
    Uint8List bytes, {
    Map<String, dynamic>? metadata,
    String? prompt,
    String? model,
    bool updateFixedProfile = false,
  }) {
    return _start(
      action: ImageHandoffAction.enhance,
      bytes: bytes,
      metadata: metadata,
      prompt: prompt,
      model: model,
      updateFixedProfile: updateFixedProfile,
      navigate: () => navigation.goTo(AppDestination.enhance),
    );
  }

  bool sendToDirectorTools(Uint8List bytes) {
    return _start(
      action: ImageHandoffAction.directorTools,
      bytes: bytes,
      navigate: () => navigation.goTo(AppDestination.directorTools),
    );
  }

  bool sendToInpaint(Uint8List bytes) {
    return _start(
      action: ImageHandoffAction.inpaint,
      bytes: bytes,
      navigate: () => navigation.goToI2i(I2iEntryMode.baseImage),
    );
  }

  bool retry() {
    final action = _action;
    final bytes = _bytes;
    if (_phase != ImageHandoffPhase.failure ||
        action == null ||
        bytes == null) {
      return false;
    }
    switch (action) {
      case ImageHandoffAction.imageToImage:
        return _start(
          action: action,
          bytes: bytes,
          navigate: () => navigation.goToI2i(I2iEntryMode.baseImage),
        );
      case ImageHandoffAction.enhance:
        return _start(
          action: action,
          bytes: bytes,
          metadata: _metadata,
          prompt: _prompt,
          model: _model,
          updateFixedProfile: _updateFixedProfile,
          navigate: () => navigation.goTo(AppDestination.enhance),
        );
      case ImageHandoffAction.inpaint:
        return _start(
          action: action,
          bytes: bytes,
          navigate: () => navigation.goToI2i(I2iEntryMode.baseImage),
        );
      case ImageHandoffAction.directorTools:
        return _start(
          action: action,
          bytes: bytes,
          navigate: () => navigation.goTo(AppDestination.directorTools),
        );
    }
  }

  bool _start({
    required ImageHandoffAction action,
    required Uint8List bytes,
    required VoidCallback navigate,
    Map<String, dynamic>? metadata,
    String? prompt,
    String? model,
    bool updateFixedProfile = false,
  }) {
    if (_isGenerationLocked()) {
      return false;
    }
    if (_phase == ImageHandoffPhase.preparing &&
        _action == action &&
        identical(_bytes, bytes)) {
      return false;
    }

    final requestGeneration = ++_generation;
    _phase = ImageHandoffPhase.preparing;
    _action = action;
    _bytes = bytes;
    _metadata = metadata;
    _prompt = prompt;
    _model = model;
    _updateFixedProfile = updateFixedProfile;
    _error = null;
    final guard = _captureGuard(action);
    navigate();
    notifyListeners();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _prepareAndCommit(
        requestGeneration: requestGeneration,
        guard: guard,
        action: action,
        bytes: bytes,
      );
    });
    return true;
  }

  Future<void> _prepareAndCommit({
    required int requestGeneration,
    required _HandoffTargetGuard guard,
    required ImageHandoffAction action,
    required Uint8List bytes,
  }) async {
    try {
      if (_disposed || !_isGuardValid(action, guard)) {
        _finishSuperseded(requestGeneration);
        return;
      }
      final dimensions = await _readDimensions(bytes);
      if (_disposed || requestGeneration != _generation) return;
      if (!_isGuardValid(action, guard)) {
        _finishSuperseded(requestGeneration);
        return;
      }

      Uint8List? previewBytes;
      if (action == ImageHandoffAction.imageToImage ||
          action == ImageHandoffAction.inpaint) {
        previewBytes = await _createPreview(bytes, dimensions);
        if (_disposed || requestGeneration != _generation) return;
        if (!_isGuardValid(action, guard)) {
          _finishSuperseded(requestGeneration);
          return;
        }
      }

      switch (action) {
        case ImageHandoffAction.imageToImage:
          if (payloadConfig.batchToolKind != null) {
            payloadConfig.deactivateBatchTool(restoreI2i: false);
          }
          final replacing = payloadConfig.i2iConfig.hasImage;
          payloadConfig.i2iConfig.setPreparedImage(
            bytes,
            width: dimensions.width,
            height: dimensions.height,
            previewBytes: previewBytes,
          );
          payloadConfig.noteI2iImported(
            replacing: replacing,
            explicitUse: true,
          );
        case ImageHandoffAction.enhance:
          if (_updateFixedProfile) {
            payloadConfig.importMetadataToFixedProfile(
              _metadata ?? const {},
              prompt: _prompt,
              model: _model,
            );
          }
          final modelName = _model ??
              baseModelForInpaintTransport(
                  _metadata?['model']?.toString() ?? '') ??
              modelFromSource(_metadata?['Source']);
          final promptText = _prompt ?? _metadata?['input']?.toString();
          payloadConfig.enhanceConfig.setPreparedImage(
            bytes,
            width: dimensions.width,
            height: dimensions.height,
            prompt: promptText,
            model: modelName,
          );
        case ImageHandoffAction.inpaint:
          if (payloadConfig.batchToolKind != null) {
            payloadConfig.deactivateBatchTool(restoreI2i: false);
          }
          final replacing = payloadConfig.i2iConfig.hasImage;
          payloadConfig.i2iConfig.setPreparedImage(
            bytes,
            width: dimensions.width,
            height: dimensions.height,
            previewBytes: previewBytes,
          );
          payloadConfig.noteI2iImported(
            replacing: replacing,
            explicitUse: true,
          );
          navigation.goToI2i(I2iEntryMode.inpaint);
        case ImageHandoffAction.directorTools:
          payloadConfig.directorToolConfig.setPreparedImage(
            bytes,
            width: dimensions.width,
            height: dimensions.height,
          );
      }
      _phase = ImageHandoffPhase.idle;
      _error = null;
      notifyListeners();
    } catch (error) {
      if (_disposed || requestGeneration != _generation) return;
      if (!_isGuardValid(action, guard)) {
        _finishSuperseded(requestGeneration);
        return;
      }
      _phase = ImageHandoffPhase.failure;
      _error = error;
      notifyListeners();
    }
  }

  _HandoffTargetGuard _captureGuard(ImageHandoffAction action) => (
        imageState: _targetImageState(action),
        configUuid: _readCurrentConfigUuid(),
        generationTarget: payloadConfig.generationTarget,
        scheme: payloadConfig.currentPromptScheme,
        activeProfile: payloadConfig.activeProfile,
        importedFixedRevision: payloadConfig.importedFixedRevision,
      );

  bool _isGuardValid(ImageHandoffAction action, _HandoffTargetGuard guard) {
    if (_isGenerationLocked()) return false;
    if (_readCurrentConfigUuid() != guard.configUuid) return false;
    if (payloadConfig.generationTarget != guard.generationTarget) return false;
    if (!identical(payloadConfig.currentPromptScheme, guard.scheme)) {
      return false;
    }
    if (!identical(payloadConfig.activeProfile, guard.activeProfile)) {
      return false;
    }
    if (payloadConfig.importedFixedRevision != guard.importedFixedRevision) {
      return false;
    }
    return _targetImageStateMatches(action, guard.imageState);
  }

  _TargetImageState _targetImageState(ImageHandoffAction action) =>
      switch (action) {
        ImageHandoffAction.imageToImage || ImageHandoffAction.inpaint => (
            config: payloadConfig.i2iConfig,
            revision: payloadConfig.i2iConfig.imageRevision,
          ),
        ImageHandoffAction.enhance => (
            config: payloadConfig.enhanceConfig,
            revision: payloadConfig.enhanceConfig.imageRevision,
          ),
        ImageHandoffAction.directorTools => (
            config: payloadConfig.directorToolConfig,
            revision: payloadConfig.directorToolConfig.imageRevision,
          ),
      };

  bool _targetImageStateMatches(
    ImageHandoffAction action,
    _TargetImageState expected,
  ) {
    final current = _targetImageState(action);
    return identical(current.config, expected.config) &&
        current.revision == expected.revision;
  }

  void _finishSuperseded(int requestGeneration) {
    if (_disposed || requestGeneration != _generation) return;
    _phase = ImageHandoffPhase.idle;
    _error = null;
    notifyListeners();
  }
}
