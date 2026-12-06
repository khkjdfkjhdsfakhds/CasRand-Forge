import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/data/models/image_import_capabilities.dart';

enum PreciseReferenceType { character, style, characterAndStyle, outfit }

extension PreciseReferenceTypeLabel on PreciseReferenceType {
  String get payloadCaption => switch (this) {
        PreciseReferenceType.character => 'character',
        PreciseReferenceType.style => 'style',
        PreciseReferenceType.characterAndStyle => 'character&style',
        PreciseReferenceType.outfit => 'costume',
      };
}

class PreciseReferenceConfig {
  String _imageB64;
  Uint8List? _rawImageBytes;
  Uint8List? _cachedDecodedBytes;
  String fileName;
  PreciseReferenceType type;
  double strength;
  double fidelity;
  bool preferSameOutfit;
  bool enabled;

  PreciseReferenceConfig({
    required String imageB64,
    required this.fileName,
    Uint8List? rawImageBytes,
    this.type = PreciseReferenceType.characterAndStyle,
    double strength = 1.0,
    double fidelity = 1.0,
    bool? preferSameOutfit,
    this.enabled = true,
  })  : _imageB64 = imageB64,
        _rawImageBytes = rawImageBytes?.asUnmodifiableView(),
        preferSameOutfit = preferSameOutfit ?? defaultPreferSameOutfit(type),
        strength = strength.isFinite ? strength : 1.0,
        fidelity = fidelity.isFinite ? fidelity.clamp(0.0, 1.0) : 1.0;

  static Future<PreciseReferenceConfig> fromBytes(
    Uint8List imageBytes,
    String fileName, {
    PreciseReferenceType type = PreciseReferenceType.characterAndStyle,
    double strength = 1.0,
    double fidelity = 1.0,
    bool? preferSameOutfit,
  }) async {
    final source = Uint8List.fromList(imageBytes);
    final encoded = await compute(_validateAndEncodeImage, source);
    return PreciseReferenceConfig(
      imageB64: encoded,
      rawImageBytes: source,
      fileName: fileName,
      type: type,
      strength: strength,
      fidelity: fidelity,
      preferSameOutfit: preferSameOutfit,
    );
  }

  String get imageB64 => _imageB64;

  set imageB64(String value) {
    if (_imageB64 == value) return;
    _imageB64 = value;
    _rawImageBytes = null;
    _cachedDecodedBytes = null;
  }

  Uint8List? get rawImageBytes => _rawImageBytes;

  Uint8List get previewBytes =>
      _rawImageBytes ??
      (_cachedDecodedBytes ??= base64Decode(imageB64).asUnmodifiableView());

  Uint8List get imageBytes => previewBytes;

  static bool defaultPreferSameOutfit(PreciseReferenceType type) =>
      type == PreciseReferenceType.characterAndStyle;

  bool get supportsPreferSameOutfit =>
      type == PreciseReferenceType.character ||
      type == PreciseReferenceType.characterAndStyle;

  String resolvedPayloadCaption({required bool supportsOutfits}) {
    if (supportsOutfits) {
      if (type == PreciseReferenceType.character && preferSameOutfit) {
        return 'character_mainoutfit';
      }
      if (type == PreciseReferenceType.characterAndStyle && !preferSameOutfit) {
        return 'character&style_anyoutfit';
      }
    }
    return type.payloadCaption;
  }

  double resolvedStrength({required ImageImportCapabilities capabilities}) {
    final value = strength.isFinite ? strength : 1.0;
    return capabilities.preciseReferenceStrengthMax <= 1.0
        ? value.clamp(0.0, 1.0)
        : value;
  }

  double resolvedSecondaryStrength({
    required ImageImportCapabilities capabilities,
  }) =>
      capabilities.supportsPreciseReferenceFidelity
          ? 1.0 - (fidelity.isFinite ? fidelity.clamp(0.0, 1.0) : 1.0)
          : 0.0;
}

String _validateAndEncodeImage(Uint8List bytes) {
  decodePreciseReferenceImage(bytes);
  return base64Encode(bytes);
}

img.Image decodePreciseReferenceImage(Uint8List bytes) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } on RangeError {
    // Some image decoders read past the end of truncated input.
  } on Exception {
    // Use the same import error for malformed images and unknown formats.
  }
  if (decoded == null) {
    throw const FormatException('Unsupported Precise Reference image file.');
  }
  return decoded;
}
