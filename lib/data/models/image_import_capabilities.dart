import 'package:nai_casrand/core/constants/parameters.dart';

enum PreciseReferenceImageMode { none, letterboxV45, bucketV5 }

enum ImageImportAction {
  imageToImage,
  inpaint,
  vibeTransfer,
  preciseReference,
}

class GenerationReferenceUsage {
  final bool usesLegacyVibes;
  final bool usesModernVibes;
  final bool usesPreciseReferences;
  final int vibeCount;
  final int preciseReferenceCount;

  const GenerationReferenceUsage({
    required this.usesLegacyVibes,
    required this.usesModernVibes,
    required this.usesPreciseReferences,
    required this.vibeCount,
    required this.preciseReferenceCount,
  });

  static const none = GenerationReferenceUsage(
    usesLegacyVibes: false,
    usesModernVibes: false,
    usesPreciseReferences: false,
    vibeCount: 0,
    preciseReferenceCount: 0,
  );
}

/// The image-import actions supported by one NovelAI generation model.
///
/// UI surfaces and request preparation should use this authority instead of
/// repeating model-name checks, so an action is never offered when generation
/// cannot consume it.
class ImageImportCapabilities {
  final Set<ImageImportAction> actions;
  final bool isV4Family;
  final bool isV5Family;
  final bool isMediumEffortV5;
  final PreciseReferenceImageMode preciseReferenceImageMode;

  const ImageImportCapabilities._(
    this.actions, {
    required this.isV4Family,
    required this.isV5Family,
    required this.isMediumEffortV5,
    required this.preciseReferenceImageMode,
  });

  factory ImageImportCapabilities.forModel(String model) {
    // V5 Curated also uses this transport, but callers with a V5 selection
    // must pass the selected model, not the ambiguous inpainting transport.
    final baseModel = model == 'nai-diffusion-4-5-curated-inpainting'
        ? 'nai-diffusion-4-5-curated'
        : baseModelForInpaintTransport(model) ?? model;
    final isV5 = baseModel.startsWith('nai-diffusion-5-');
    final mode = switch (baseModel) {
      'nai-diffusion-4-5-full' ||
      'nai-diffusion-4-5-curated' =>
        PreciseReferenceImageMode.letterboxV45,
      'nai-diffusion-5-full' ||
      'nai-diffusion-5-curated' =>
        PreciseReferenceImageMode.bucketV5,
      _ => PreciseReferenceImageMode.none,
    };
    return ImageImportCapabilities._(
      Set.unmodifiable({
        ImageImportAction.imageToImage,
        ImageImportAction.inpaint,
        if (!isV5) ImageImportAction.vibeTransfer,
        if (mode != PreciseReferenceImageMode.none)
          ImageImportAction.preciseReference,
      }),
      isV4Family: baseModel.startsWith('nai-diffusion-4-'),
      isV5Family: isV5,
      isMediumEffortV5: isMediumEffortModel(baseModel),
      preciseReferenceImageMode: mode,
    );
  }

  bool get supportsPreciseReferenceInpainting =>
      preciseReferenceImageMode == PreciseReferenceImageMode.letterboxV45;

  bool get supportsPreciseReferenceFidelity =>
      preciseReferenceImageMode == PreciseReferenceImageMode.letterboxV45;

  bool get supportsPreciseReferenceOutfits =>
      preciseReferenceImageMode == PreciseReferenceImageMode.bucketV5;

  double get preciseReferenceStrengthMax => switch (preciseReferenceImageMode) {
        PreciseReferenceImageMode.none => 0.0,
        PreciseReferenceImageMode.letterboxV45 => 1.0,
        PreciseReferenceImageMode.bucketV5 => 5.0,
      };

  bool supportsPreciseReference({bool isInpaint = false}) =>
      supports(ImageImportAction.preciseReference) &&
      (!isInpaint || supportsPreciseReferenceInpainting);

  bool supports(ImageImportAction action) => actions.contains(action);

  bool get usesLegacyVibe =>
      supports(ImageImportAction.vibeTransfer) && !isV4Family;

  GenerationReferenceUsage resolveReferenceUsage({
    required bool vibeEnabled,
    required bool preciseReferenceEnabled,
    required int legacyVibeCount,
    required int modernVibeCount,
    required int preciseReferenceCount,
    bool isInpaint = false,
  }) {
    if (usesLegacyVibe && vibeEnabled && legacyVibeCount > 0) {
      return GenerationReferenceUsage(
        usesLegacyVibes: true,
        usesModernVibes: false,
        usesPreciseReferences: false,
        vibeCount: legacyVibeCount,
        preciseReferenceCount: 0,
      );
    }
    if (supportsPreciseReference(isInpaint: isInpaint) &&
        preciseReferenceEnabled &&
        preciseReferenceCount > 0) {
      return GenerationReferenceUsage(
        usesLegacyVibes: false,
        usesModernVibes: false,
        usesPreciseReferences: true,
        vibeCount: 0,
        preciseReferenceCount: preciseReferenceCount,
      );
    }
    if (supports(ImageImportAction.vibeTransfer) &&
        vibeEnabled &&
        modernVibeCount > 0) {
      return GenerationReferenceUsage(
        usesLegacyVibes: false,
        usesModernVibes: true,
        usesPreciseReferences: false,
        vibeCount: modernVibeCount,
        preciseReferenceCount: 0,
      );
    }
    return GenerationReferenceUsage.none;
  }
}
