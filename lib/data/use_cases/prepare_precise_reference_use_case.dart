import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/data/models/image_import_capabilities.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/use_cases/novelai_img2img_normalizer.dart';
import 'package:nai_casrand/data/use_cases/pica_lanczos3.dart';

const List<(int width, int height)> v5PreciseReferenceBuckets = [
  (256, 4096),
  (256, 4032),
  (256, 3968),
  (256, 3904),
  (256, 3840),
  (256, 3776),
  (256, 3712),
  (256, 3648),
  (256, 3584),
  (256, 3520),
  (256, 3456),
  (256, 3392),
  (256, 3328),
  (320, 3264),
  (320, 3200),
  (320, 3136),
  (320, 3072),
  (320, 3008),
  (320, 2944),
  (320, 2880),
  (320, 2816),
  (320, 2752),
  (384, 2688),
  (384, 2624),
  (384, 2560),
  (384, 2496),
  (384, 2432),
  (384, 2368),
  (448, 2304),
  (448, 2240),
  (448, 2176),
  (448, 2112),
  (512, 2048),
  (512, 1984),
  (512, 1920),
  (512, 1856),
  (576, 1792),
  (576, 1728),
  (576, 1664),
  (640, 1600),
  (640, 1536),
  (704, 1472),
  (704, 1408),
  (768, 1344),
  (768, 1280),
  (832, 1216),
  (896, 1152),
  (960, 1088),
  (1024, 1024),
  (1088, 960),
  (1152, 896),
  (1216, 832),
  (1280, 768),
  (1344, 768),
  (1408, 704),
  (1472, 704),
  (1536, 640),
  (1600, 640),
  (1664, 576),
  (1728, 576),
  (1792, 576),
  (1856, 512),
  (1920, 512),
  (1984, 512),
  (2048, 512),
  (2112, 448),
  (2176, 448),
  (2240, 448),
  (2304, 448),
  (2368, 384),
  (2432, 384),
  (2496, 384),
  (2560, 384),
  (2624, 384),
  (2688, 384),
  (2752, 320),
  (2816, 320),
  (2880, 320),
  (2944, 320),
  (3008, 320),
  (3072, 320),
  (3136, 320),
  (3200, 320),
  (3264, 320),
  (3328, 256),
  (3392, 256),
  (3456, 256),
  (3520, 256),
  (3584, 256),
  (3648, 256),
  (3712, 256),
  (3776, 256),
  (3840, 256),
  (3904, 256),
  (3968, 256),
  (4032, 256),
  (4096, 256),
];

const _v45CanvasSizes = [
  (width: 1024, height: 1536),
  (width: 1472, height: 1472),
  (width: 1536, height: 1024),
];

class PreparePreciseReferenceUseCase {
  static const _cacheLimit = 24;
  static const _channel = MethodChannel('casrand_forge/precise_reference');

  final _cache = <String, String>{};
  final _inFlight = <String, Future<String>>{};
  final _sourceKeys = Expando<({String encoded, Future<String?> key})>();

  Future<List<String>> prepareAll({
    required List<PreciseReferenceConfig> references,
    required String model,
    bool isInpaint = false,
  }) async {
    final capabilities = ImageImportCapabilities.forModel(model);
    if (references.isEmpty ||
        !capabilities.supportsPreciseReference(isInpaint: isInpaint)) {
      return const [];
    }
    final images = <String>[];
    // Process one reference at a time per request to bound decoded image memory.
    for (final reference in references) {
      images.add(
          await _prepare(reference, capabilities.preciseReferenceImageMode));
    }
    return images;
  }

  Future<String> _prepare(
    PreciseReferenceConfig reference,
    PreciseReferenceImageMode mode,
  ) async {
    final encoded = reference.imageB64;
    final raw = reference.rawImageBytes;
    var entry = _sourceKeys[reference];
    if (entry == null || !identical(entry.encoded, encoded)) {
      entry = (
        encoded: encoded,
        key: compute(_referenceContentKey, (raw, encoded))
      );
      _sourceKeys[reference] = entry;
    }
    final contentKey = await entry.key;
    if (contentKey == null) return encoded;

    final key = '${mode.name}|$contentKey';
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      return cached;
    }
    try {
      return await _inFlight.putIfAbsent(
        key,
        () => _prepareAndCache(key, raw, encoded, mode),
      );
    } on FormatException {
      // Legacy/synthetic configurations may contain an opaque placeholder.
      if (raw == null) return encoded;
      rethrow;
    }
  }

  Future<String> _prepareAndCache(
    String key,
    Uint8List? raw,
    String encoded,
    PreciseReferenceImageMode mode,
  ) async {
    try {
      final bytes =
          raw ?? await compute<String, Uint8List>(base64Decode, encoded);
      final prepared = switch (mode) {
        PreciseReferenceImageMode.bucketV5 =>
          await compute(_processV5Reference, bytes),
        PreciseReferenceImageMode.letterboxV45 =>
          await processV45Letterbox(bytes),
        PreciseReferenceImageMode.none => encoded,
      };
      _cache[key] = prepared;
      if (_cache.length > _cacheLimit) _cache.remove(_cache.keys.first);
      return prepared;
    } finally {
      _inFlight.remove(key);
    }
  }

  static Future<String> processV45Letterbox(Uint8List bytes) async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
      final prepared = await compute(_prepareMacReference, bytes);
      try {
        final processed =
            await _channel.invokeMethod<Uint8List>('processImage', prepared);
        if (processed == null) {
          throw StateError(
              'macOS Precise Reference processing returned no data.');
        }
        return compute(_encodeMacReference, <String, Object>{
          'pixels': processed,
          'width': prepared['targetWidth']!,
          'height': prepared['targetHeight']!,
        });
      } on MissingPluginException {
        // This also supports headless Flutter sessions without the channel.
      }
    }
    return compute(_processDartReference, bytes);
  }
}

String? _referenceContentKey((Uint8List?, String) source) {
  final (raw, encoded) = source;
  try {
    final bytes = raw ?? base64Decode(encoded);
    return '${bytes.length}|${sha256.convert(bytes)}';
  } on FormatException {
    return null;
  }
}

(int, int) selectV5PreciseReferenceBucket(int width, int height) {
  final target = math.log(math.max(width, 1) / math.max(height, 1));
  return v5PreciseReferenceBuckets.reduce((best, candidate) {
    final bestDistance = (target - math.log(best.$1 / best.$2)).abs();
    final candidateDistance =
        (target - math.log(candidate.$1 / candidate.$2)).abs();
    return candidateDistance < bestDistance ? candidate : best;
  });
}

({int resizeWidth, int resizeHeight, int left, int top})
    v5PreciseReferenceCoverGeometry(
        int width, int height, int bucketWidth, int bucketHeight) {
  final scale = math.max(bucketWidth / width, bucketHeight / height);
  final resizeWidth = math.max((width * scale + 0.5).floor(), bucketWidth);
  final resizeHeight = math.max((height * scale + 0.5).floor(), bucketHeight);
  return (
    resizeWidth: resizeWidth,
    resizeHeight: resizeHeight,
    left: (resizeWidth - bucketWidth) ~/ 2,
    top: (resizeHeight - bucketHeight) ~/ 2,
  );
}

String _processV5Reference(Uint8List bytes) {
  final decoded = decodePreciseReferenceImage(bytes);
  final pngSize = _pngHeaderSize(bytes);
  final orientation = decoded.exif.imageIfd.orientation ??
      (pngSize == null ? null : _pngExifOrientation(bytes));
  final exifRotated =
      orientation != null && orientation >= 2 && orientation <= 8;
  var pixels = decoded;
  if (exifRotated) {
    decoded.exif.imageIfd.orientation = orientation;
    pixels = img.bakeOrientation(decoded);
  }

  final stealthCleaned =
      (pngSize != null || img.WebPDecoder().isValidFile(bytes)) &&
          pixels.width * pixels.height <= 0x1000000 &&
          NovelAiImg2ImgNormalizer.hasStealthPngComp(pixels);
  if (stealthCleaned) {
    pixels = NovelAiImg2ImgNormalizer.removeStealthCarrierAlpha(pixels);
  }
  final stripped = _stripV45Letterbox(pixels);
  final (width, height) =
      selectV5PreciseReferenceBucket(stripped.width, stripped.height);
  if (identical(stripped, pixels) &&
      !stealthCleaned &&
      !exifRotated &&
      (pixels.width, pixels.height) == (width, height) &&
      pngSize == (width, height)) {
    return base64Encode(bytes);
  }

  final geometry = v5PreciseReferenceCoverGeometry(
      stripped.width, stripped.height, width, height);
  pixels = stripped.format == img.Format.uint8 &&
          stripped.numChannels == 4 &&
          !stripped.hasPalette
      ? stripped
      : stripped.convert(format: img.Format.uint8, numChannels: 4);
  if (pixels.width != geometry.resizeWidth ||
      pixels.height != geometry.resizeHeight) {
    pixels = picaLanczos3Resize(
      pixels,
      width: geometry.resizeWidth,
      height: geometry.resizeHeight,
    );
  }
  if (pixels.width != width || pixels.height != height) {
    pixels = img.copyCrop(
      pixels,
      x: geometry.left,
      y: geometry.top,
      width: width,
      height: height,
    );
  }
  return base64Encode(img.encodePng(pixels));
}

(int, int)? _pngHeaderSize(Uint8List bytes) {
  const header = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82];
  if (bytes.length < 24) return null;
  for (var i = 0; i < header.length; i++) {
    if (bytes[i] != header[i]) return null;
  }
  final data = ByteData.sublistView(bytes);
  return (data.getUint32(16), data.getUint32(20));
}

// The image package reads EXIF in JPEG and WebP but skips PNG eXIf chunks.
int? _pngExifOrientation(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  for (var offset = 8; offset + 12 <= bytes.length;) {
    final length = data.getUint32(offset);
    if (length > bytes.length - offset - 12) break;
    final type = data.getUint32(offset + 4);
    if (type == 0x49454e44) break; // IEND
    if (type == 0x65584966) {
      // eXIf
      return _readTiffOrientation(ByteData.sublistView(
        bytes,
        offset + 8,
        offset + 8 + length,
      ));
    }
    offset += length + 12;
  }
  return null;
}

// Orientation belongs to the first TIFF directory. Read just that directory
// so malformed pointers to additional directories cannot hold up preparation.
int? _readTiffOrientation(ByteData data) {
  if (data.lengthInBytes < 8) return null;
  final endian = switch (data.getUint16(0)) {
    0x4949 => Endian.little,
    0x4d4d => Endian.big,
    _ => null,
  };
  if (endian == null || data.getUint16(2, endian) != 42) return null;
  final directory = data.getUint32(4, endian);
  if (directory < 8 || directory > data.lengthInBytes - 2) return null;
  final count = data.getUint16(directory, endian);
  final end = directory + 2 + count * 12;
  if (end > data.lengthInBytes) return null;
  for (var entry = directory + 2; entry < end; entry += 12) {
    if (data.getUint16(entry, endian) == 0x0112 &&
        data.getUint16(entry + 2, endian) == 3 &&
        data.getUint32(entry + 4, endian) == 1) {
      return data.getUint16(entry + 8, endian);
    }
  }
  return null;
}

img.Image _stripV45Letterbox(img.Image pixels) {
  if (!_v45CanvasSizes.contains((width: pixels.width, height: pixels.height))) {
    return pixels;
  }
  for (final horizontal in [true, false]) {
    final length = horizontal ? pixels.height : pixels.width;
    final breadth = horizontal ? pixels.width : pixels.height;
    bool blackLine(int line) {
      for (var i = 0; i < breadth; i++) {
        final pixel =
            horizontal ? pixels.getPixel(i, line) : pixels.getPixel(line, i);
        if (pixel.r != 0 ||
            pixel.g != 0 ||
            pixel.b != 0 ||
            pixel.aNormalized != 1) {
          return false;
        }
      }
      return true;
    }

    var leading = 0;
    while (leading < length && blackLine(leading)) {
      leading++;
    }
    if (leading == 0 || leading == length) continue;
    var trailing = 0;
    while (trailing < length - leading && blackLine(length - 1 - trailing)) {
      trailing++;
    }
    if (trailing > 0 && (leading - trailing).abs() <= 1) {
      return img.copyCrop(
        pixels,
        x: horizontal ? 0 : leading,
        y: horizontal ? leading : 0,
        width: horizontal ? breadth : length - leading - trailing,
        height: horizontal ? length - leading - trailing : breadth,
      );
    }
  }
  return pixels;
}

({int width, int height}) _selectV45CanvasSize(int width, int height) {
  final sourceRatio = width / height;
  return _v45CanvasSizes.reduce((best, candidate) {
    final bestDistance = (sourceRatio - best.width / best.height).abs();
    final candidateDistance =
        (sourceRatio - candidate.width / candidate.height).abs();
    return candidateDistance < bestDistance ? candidate : best;
  });
}

Map<String, Object> _prepareMacReference(Uint8List imageBytes) {
  final rawSource = decodePreciseReferenceImage(imageBytes);
  final sourceImage = rawSource.format == img.Format.uint8 &&
          rawSource.numChannels == 4 &&
          !rawSource.hasPalette
      ? rawSource
      : rawSource.convert(format: img.Format.uint8, numChannels: 4);
  final geometry = _referenceGeometry(sourceImage.width, sourceImage.height);
  return <String, Object>{
    'sourcePixels': sourceImage.getBytes(order: img.ChannelOrder.rgba),
    'sourceWidth': sourceImage.width,
    'sourceHeight': sourceImage.height,
    ...geometry,
  };
}

String _encodeMacReference(Map<String, Object> values) {
  final pixels = values['pixels']! as Uint8List;
  final image = img.Image.fromBytes(
    width: values['width']! as int,
    height: values['height']! as int,
    bytes: pixels.buffer,
    bytesOffset: pixels.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return base64Encode(img.encodePng(image));
}

String _processDartReference(Uint8List imageBytes) {
  final sourceImage = decodePreciseReferenceImage(imageBytes);
  final geometry = _referenceGeometry(sourceImage.width, sourceImage.height);
  final targetWidth = geometry['targetWidth']! as int;
  final targetHeight = geometry['targetHeight']! as int;
  final drawWidth = geometry['drawWidth']! as int;
  final drawHeight = geometry['drawHeight']! as int;
  final resizedImage = img.copyResize(
    sourceImage,
    width: drawWidth,
    height: drawHeight,
    interpolation: img.Interpolation.cubic,
  );
  final canvas = img.Image(
    width: targetWidth,
    height: targetHeight,
    numChannels: 3,
  );
  img.fill(canvas, color: img.ColorRgb8(0, 0, 0));
  img.compositeImage(
    canvas,
    resizedImage,
    dstX: ((targetWidth - drawWidth) / 2).round(),
    dstY: ((targetHeight - drawHeight) / 2).round(),
  );
  return base64Encode(img.encodePng(canvas));
}

Map<String, Object> _referenceGeometry(int sourceWidth, int sourceHeight) {
  final targetSize = _selectV45CanvasSize(sourceWidth, sourceHeight);
  final sourceRatio = sourceWidth / sourceHeight;
  final targetRatio = targetSize.width / targetSize.height;
  final drawWidth = sourceRatio > targetRatio
      ? targetSize.width
      : math.max(1, (targetSize.height * sourceRatio).round());
  final drawHeight = sourceRatio > targetRatio
      ? math.max(1, (targetSize.width / sourceRatio).round())
      : targetSize.height;
  return <String, Object>{
    'targetWidth': targetSize.width,
    'targetHeight': targetSize.height,
    'drawWidth': drawWidth,
    'drawHeight': drawHeight,
    'offsetX': (targetSize.width - drawWidth) / 2,
    'offsetY': (targetSize.height - drawHeight) / 2,
  };
}
