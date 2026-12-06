import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/use_cases/prepare_precise_reference_use_case.dart';

const _v5 = 'nai-diffusion-5-full';
const _v45 = 'nai-diffusion-4-5-full';

Uint8List _png(img.Image image) => Uint8List.fromList(img.encodePng(image));

Future<String> _prepare(
  Uint8List bytes, {
  String model = _v5,
}) async {
  final reference = await PreciseReferenceConfig.fromBytes(bytes, 'source.png');
  return (await PreparePreciseReferenceUseCase().prepareAll(
    references: [reference],
    model: model,
  ))
      .single;
}

img.Image _decode(String prepared) => img.decodePng(base64Decode(prepared))!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('selects among 97 buckets by log distance, keeping the first on a tie',
      () {
    expect(v5PreciseReferenceBuckets, hasLength(97));
    expect(v5PreciseReferenceBuckets.toSet(), hasLength(97));
    expect(selectV5PreciseReferenceBucket(3, 2), (1216, 832));
    expect(selectV5PreciseReferenceBucket(1, 1), (1024, 1024));
    expect(selectV5PreciseReferenceBucket(256, 4096), (256, 4096));
    expect(selectV5PreciseReferenceBucket(4096, 256), (4096, 256));

    // Find a representable aspect ratio exactly at a floating-point boundary.
    const denominator = 1 << 48;
    for (var i = 1; i < v5PreciseReferenceBuckets.length; i++) {
      final first = v5PreciseReferenceBuckets[i - 1];
      final second = v5PreciseReferenceBuckets[i];
      final left = math.log(first.$1 / first.$2);
      final right = math.log(second.$1 / second.$2);
      final midpoint = (math.exp((left + right) / 2) * denominator).round();
      for (var numerator = midpoint - 2;
          numerator <= midpoint + 2;
          numerator++) {
        final target = math.log(numerator / denominator);
        if ((target - left).abs() == (target - right).abs()) {
          expect(selectV5PreciseReferenceBucket(numerator, denominator), first);
          return;
        }
      }
    }
    fail('No representable tie was found.');
  });

  test('cover geometry rounds the resized edge then floors the center crop',
      () {
    expect(v5PreciseReferenceCoverGeometry(490, 100, 2112, 448),
        (resizeWidth: 2195, resizeHeight: 448, left: 41, top: 0));
    expect(v5PreciseReferenceCoverGeometry(100, 490, 448, 2112),
        (resizeWidth: 448, resizeHeight: 2195, left: 0, top: 41));
  });

  test('V5 re-encodes resized PNGs with transparent and translucent pixels',
      () async {
    final source = img.Image(width: 100, height: 100, numChannels: 4);
    img.fillRect(source,
        x1: 50,
        y1: 0,
        x2: 99,
        y2: 99,
        alphaBlend: false,
        color: img.ColorRgba8(240, 50, 25, 128));
    final result = _decode(await _prepare(_png(source)));
    expect((result.width, result.height, result.numChannels), (1024, 1024, 4));
    expect(result.getPixel(20, 100).a, 0);
    final pixel = result.getPixel(980, 100);
    expect(pixel.a, 128);
    expect(pixel.r, greaterThan(225));
  });

  for (final (width, height, horizontal) in [
    (1024, 1536, true),
    (1472, 1472, false),
    (1536, 1024, false),
    (1026, 1538, true),
  ]) {
    test(
        'V5 strips balanced opaque bars only on legacy canvases ($width×$height)',
        () async {
      final source = img.Image(width: width, height: height, numChannels: 3);
      const leading = 200;
      const trailing = 201;
      img.fillRect(
        source,
        x1: horizontal ? 0 : leading,
        y1: horizontal ? leading : 0,
        x2: width - 1 - (horizontal ? 0 : trailing),
        y2: height - 1 - (horizontal ? trailing : 0),
        color: img.ColorRgb8(0, 200, 80),
      );
      final result = _decode(await _prepare(_png(source)));
      final legacy = width != 1026;
      final cropWidth =
          legacy && !horizontal ? width - leading - trailing : width;
      final cropHeight =
          legacy && horizontal ? height - leading - trailing : height;
      expect((result.width, result.height),
          selectV5PreciseReferenceBucket(cropWidth, cropHeight));
      final edge = horizontal
          ? result.getPixel(result.width ~/ 2, 0)
          : result.getPixel(0, result.height ~/ 2);
      expect(edge.g, legacy ? 200 : 0);
    });
  }

  test('V5 cleans both stealth carrier alpha values on an exact bucket',
      () async {
    final source = img.Image(width: 1024, height: 1024, numChannels: 4);
    img.fill(source, color: img.ColorRgba8(10, 20, 30, 254));
    final magic = ascii.encode('stealth_pngcomp');
    for (var bit = 0; bit < magic.length * 8; bit++) {
      source.getPixel(0, bit).a =
          254 + ((magic[bit ~/ 8] >> (7 - bit % 8)) & 1);
    }
    source.getPixel(2, 2).a = 1;
    final result = _decode(await _prepare(_png(source)));
    expect(result.getPixel(2, 2).a, 0);
    expect(result.getPixel(3, 3).a, 255);
  });

  test('exact bucket PNG bytes pass through unchanged', () async {
    final bytes = _png(img.Image(width: 960, height: 1088, numChannels: 4));
    expect(await _prepare(bytes), base64Encode(bytes));
  });

  test('EXIF orientation is baked before choosing the bucket', () async {
    final source = img.Image(width: 90, height: 60, numChannels: 3);
    source.exif.imageIfd.orientation = 6;
    img.fill(source, color: img.ColorRgb8(205, 10, 20));
    final bytes = Uint8List.fromList(img.encodeJpg(source));
    expect(img.decodeJpgExif(bytes)!.imageIfd.orientation, 6);
    final result = _decode(await _prepare(bytes));
    expect(
        (result.width, result.height), selectV5PreciseReferenceBucket(60, 90));
  });

  test('a PNG eXIf rotation prevents exact-bucket passthrough', () async {
    final source = img.Image(width: 1024, height: 1024, numChannels: 4);
    source.setPixelRgba(0, 0, 240, 50, 10, 255);
    final png = _png(source);
    final exif = img.ExifData()..imageIfd.orientation = 6;
    final tiff = img.OutputBuffer();
    exif.write(tiff);
    final data = [...ascii.encode('eXIf'), ...tiff.getBytes()];
    final chunk = ByteData(data.length + 8)
      ..setUint32(0, data.length - 4)
      ..setUint32(data.length + 4, getCrc32(data));
    final chunkBytes = chunk.buffer.asUint8List()
      ..setRange(4, data.length + 4, data);
    final tagged = Uint8List.fromList([
      ...png.sublist(0, 33),
      ...chunkBytes,
      ...png.sublist(33),
    ]);
    final prepared = await _prepare(tagged);
    expect(prepared, isNot(base64Encode(tagged)));
    final rotated = _decode(prepared);
    expect(rotated.getPixel(0, 0).a, 0);
    expect(rotated.getPixel(1023, 0).r, 240);
    expect(rotated.getPixel(1023, 0).a, 255);
  });

  for (final (width, height, canvasWidth, canvasHeight) in [
    (50, 100, 1024, 1536),
    (100, 99, 1472, 1472),
    (100, 50, 1536, 1024),
  ]) {
    test('V4.5 keeps the $canvasWidth×$canvasHeight black letterbox', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final source = img.Image(width: width, height: height, numChannels: 3);
      img.fill(source, color: img.ColorRgb8(200, 50, 100));
      final result = _decode(await _prepare(_png(source), model: _v45));
      expect((result.width, result.height), (canvasWidth, canvasHeight));
      expect(result.getPixel(0, 0).r, 0);
      expect(result.getPixel(canvasWidth ~/ 2, canvasHeight ~/ 2).r, 200);
      expect(result.getPixel(canvasWidth - 1, canvasHeight - 1).r, 0);
    });
  }

  test('deduplicates in-flight and cached V4.5 processing by image content',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    const channel = MethodChannel('casrand_forge/precise_reference');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      final args = call.arguments as Map;
      return Uint8List(
          (args['targetWidth'] as int) * (args['targetHeight'] as int) * 4);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    final bytes = _png(img.Image(width: 60, height: 80));
    final imported = await PreciseReferenceConfig.fromBytes(bytes, 'first.png');
    final legacy = PreciseReferenceConfig(
        imageB64: base64Encode(bytes), fileName: 'second.png');
    final prepare = PreparePreciseReferenceUseCase();
    final results = await Future.wait([
      prepare.prepareAll(references: [imported, legacy], model: _v45),
      prepare.prepareAll(references: [legacy], model: _v45),
    ]);
    expect(calls, 1);
    expect(results.first, [results.last.single, results.last.single]);
    final bucket =
        (await prepare.prepareAll(references: [imported], model: _v5)).single;
    expect(bucket, isNot(results.last.single));
    expect(calls, 1);
  });

  test(
      'unsupported modes skip work and synthetic placeholders pass through in order',
      () async {
    final prepare = PreparePreciseReferenceUseCase();
    final references = [
      PreciseReferenceConfig(imageB64: 'precise-0', fileName: 'bad.png'),
      PreciseReferenceConfig(imageB64: 'YQ==', fileName: 'non-image.png'),
    ];
    expect(await prepare.prepareAll(references: references, model: _v5),
        ['precise-0', 'YQ==']);
    expect(
        await prepare.prepareAll(
            references: references, model: _v5, isInpaint: true),
        isEmpty);
    expect(
        await prepare.prepareAll(
            references: references, model: 'nai-diffusion-5-full-medium'),
        isEmpty);
    await expectLater(PreciseReferenceConfig.fromBytes(Uint8List(5), 'bad.png'),
        throwsFormatException);
  });

  test('16-bit PNG succeeds on both V5 bucket and macOS V4.5 letterbox',
      () async {
    final image16 = img.Image(
      width: 40,
      height: 60,
      format: img.Format.uint16,
      numChannels: 4,
    );
    img.fill(image16, color: img.ColorUint16.rgba(40000, 20000, 10000, 65535));
    final bytes = _png(image16);
    final reference = await PreciseReferenceConfig.fromBytes(bytes, 'hdr16.png');

    final v5Out = (await PreparePreciseReferenceUseCase().prepareAll(
      references: [reference],
      model: _v5,
    ))
        .single;
    final v5Decoded = _decode(v5Out);
    expect((v5Decoded.width, v5Decoded.height),
        selectV5PreciseReferenceBucket(40, 60));

    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    const channel = MethodChannel('casrand_forge/precise_reference');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Uint8List? receivedSourcePixels;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      receivedSourcePixels = args['sourcePixels'] as Uint8List;
      return Uint8List(
          (args['targetWidth'] as int) * (args['targetHeight'] as int) * 4);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    final v45Out = (await PreparePreciseReferenceUseCase().prepareAll(
      references: [reference],
      model: _v45,
    ))
        .single;
    expect(receivedSourcePixels?.length, 40 * 60 * 4);
    final v45Decoded = _decode(v45Out);
    expect((v45Decoded.width, v45Decoded.height), (1024, 1536));
  });
}
