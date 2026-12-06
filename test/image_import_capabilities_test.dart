import 'package:flutter_test/flutter_test.dart';
import 'package:nai_casrand/data/models/image_import_capabilities.dart';

void main() {
  test('image import actions follow the active NovelAI model family', () {
    expect(
      ImageImportCapabilities.forModel('nai-diffusion-5-full').actions,
      {
        ImageImportAction.imageToImage,
        ImageImportAction.inpaint,
        ImageImportAction.preciseReference,
      },
    );
    expect(
      ImageImportCapabilities.forModel('nai-diffusion-4-5-full').actions,
      {
        ImageImportAction.imageToImage,
        ImageImportAction.inpaint,
        ImageImportAction.vibeTransfer,
        ImageImportAction.preciseReference,
      },
    );
    expect(
      ImageImportCapabilities.forModel('nai-diffusion-4-full').actions,
      {
        ImageImportAction.imageToImage,
        ImageImportAction.inpaint,
        ImageImportAction.vibeTransfer,
      },
    );
    expect(
      ImageImportCapabilities.forModel('nai-diffusion-3').actions,
      {
        ImageImportAction.imageToImage,
        ImageImportAction.inpaint,
        ImageImportAction.vibeTransfer,
      },
    );
  });

  for (final model in [
    'nai-diffusion-5-full',
    'nai-diffusion-5-curated',
    'nai-diffusion-5-inpainting',
    'nai-diffusion-5-full-inpainting',
  ]) {
    test('$model has V5 Precise Reference capabilities', () {
      final capabilities = ImageImportCapabilities.forModel(model);
      expect(capabilities.isV5Family, isTrue);
      expect(capabilities.supportsPreciseReference(), isTrue);
      expect(capabilities.preciseReferenceImageMode,
          PreciseReferenceImageMode.bucketV5);
      expect(capabilities.supportsPreciseReferenceOutfits, isTrue);
      expect(capabilities.supportsPreciseReferenceFidelity, isFalse);
      expect(capabilities.supportsPreciseReferenceInpainting, isFalse);
      expect(capabilities.preciseReferenceStrengthMax, 5.0);
      expect(capabilities.supports(ImageImportAction.vibeTransfer), isFalse);
      expect(capabilities.supportsPreciseReference(isInpaint: true), isFalse);
      expect(
          _inpaintReferenceUsage(capabilities).usesPreciseReferences, isFalse);
    });
  }

  for (final model in [
    'nai-diffusion-4-5-full',
    'nai-diffusion-4-5-curated',
    'nai-diffusion-4-5-full-inpainting',
    'nai-diffusion-4-5-curated-inpainting',
  ]) {
    test('$model retains V4.5 Precise Reference capabilities', () {
      final capabilities = ImageImportCapabilities.forModel(model);
      expect(capabilities.preciseReferenceImageMode,
          PreciseReferenceImageMode.letterboxV45);
      expect(capabilities.supportsPreciseReferenceInpainting, isTrue);
      expect(capabilities.supportsPreciseReferenceFidelity, isTrue);
      expect(capabilities.supportsPreciseReferenceOutfits, isFalse);
      expect(capabilities.preciseReferenceStrengthMax, 1.0);
      expect(capabilities.supportsPreciseReference(isInpaint: true), isTrue);
      expect(
          _inpaintReferenceUsage(capabilities).usesPreciseReferences, isTrue);
    });
  }

  test('V5 Medium and its transport both disable PR', () {
    for (final model in [
      'nai-diffusion-5-full-medium',
      'nai-diffusion-5-full-medium-inpainting',
    ]) {
      final capabilities = ImageImportCapabilities.forModel(model);
      expect(capabilities.isMediumEffortV5, isTrue);
      expect(capabilities.supportsPreciseReference(), isFalse);
      expect(capabilities.preciseReferenceImageMode,
          PreciseReferenceImageMode.none);
      expect(capabilities.preciseReferenceStrengthMax, 0);
    }
  });
}

GenerationReferenceUsage _inpaintReferenceUsage(
        ImageImportCapabilities capabilities) =>
    capabilities.resolveReferenceUsage(
      vibeEnabled: true,
      preciseReferenceEnabled: true,
      legacyVibeCount: 1,
      modernVibeCount: 1,
      preciseReferenceCount: 1,
      isInpaint: true,
    );
