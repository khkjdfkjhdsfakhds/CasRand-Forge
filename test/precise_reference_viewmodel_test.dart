import 'dart:async';
import 'dart:convert';

import 'package:easy_localization/easy_localization.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/models/vibe_config_v4.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';
import 'package:nai_casrand/ui/precise_reference/view_models/precise_reference_list_viewmodel.dart';
import 'package:nai_casrand/ui/i2i_tab/view_models/i2i_tab_viewmodel.dart';
import 'package:nai_casrand/ui/i2i_tab/widgets/i2i_tab_view.dart';
import 'package:nai_casrand/data/use_cases/autocrop_planner.dart';
import 'package:nai_casrand/ui/precise_reference/widgets/precise_reference_list_view.dart';

class _Translations extends AssetLoader {
  const _Translations(this.values);
  final Map<String, dynamic> values;

  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async => values;
}

Uint8List _png() =>
    Uint8List.fromList(img.encodePng(img.Image(width: 32, height: 24)));

void main() {
  late Map<String, dynamic> translations;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/shared_preferences'),
      (call) async => call.method == 'getAll' ? <String, Object>{} : true,
    );
    await EasyLocalization.ensureInitialized();
    translations =
        jsonDecode(await rootBundle.loadString('assets/l10n/en.json'))
            as Map<String, dynamic>;
  });

  Widget page(Widget body) => EasyLocalization(
        supportedLocales: const [Locale('en')],
        path: 'test',
        assetLoader: _Translations(translations),
        startLocale: const Locale('en'),
        saveLocale: false,
        child: Builder(
            builder: (context) => MaterialApp(
                  localizationsDelegates: context.localizationDelegates,
                  supportedLocales: context.supportedLocales,
                  locale: context.locale,
                  home: Scaffold(body: body),
                )),
      );

  setUp(() async {
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton(
      PayloadConfig(
        rootPromptConfig: PromptConfig(strs: [], prompts: []),
        negativePromptConfig: PromptConfig(strs: [], prompts: []),
        characterConfigList: [],
        savedPromptConfigList: [],
        paramConfig: ParamConfig(
          model: 'nai-diffusion-4-5-full',
          nSamples: 2,
        ),
        settings: Settings.fromJson({}),
        overridePrompt: '',
        useOverridePrompt: false,
        useCharacterPromptWithOverride: false,
      ),
    );
  });

  tearDown(() async {
    await GetIt.instance.reset();
  });

  test('estimates extra Anlas for active references only', () {
    final payloadConfig = GetIt.I<PayloadConfig>();
    payloadConfig.preciseReferenceConfigList.addAll([
      PreciseReferenceConfig(imageB64: 'a', fileName: 'a.png'),
      PreciseReferenceConfig(
        imageB64: 'b',
        fileName: 'b.png',
        enabled: false,
      ),
    ]);
    final viewmodel = PreciseReferenceListViewmodel();
    viewmodel.setFeatureEnabled(true);

    expect(viewmodel.isSupported, isTrue);
    expect(viewmodel.activeReferenceCount, 1);
    expect(viewmodel.estimatedExtraAnlas, 10);
  });

  test('strength and fidelity setters clamp to zero-one range', () {
    final payloadConfig = GetIt.I<PayloadConfig>();
    final config = PreciseReferenceConfig(imageB64: 'a', fileName: 'a.png');
    payloadConfig.preciseReferenceConfigList.add(config);
    final viewmodel = PreciseReferenceListViewmodel();

    viewmodel.setStrength(config, -1);
    viewmodel.setFidelity(config, 2);

    expect(config.strength, 0.0);
    expect(config.fidelity, 1.0);
  });

  test('manual disable survives additions, then deleting all resets it',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final sourceImage = img.Image(width: 64, height: 64);
    img.fill(sourceImage, color: img.ColorRgb8(0, 120, 255));
    final bytes = Uint8List.fromList(img.encodePng(sourceImage));
    final payloadConfig = GetIt.I<PayloadConfig>();
    final viewmodel = PreciseReferenceListViewmodel();

    await viewmodel.addReferenceBytes(bytes, 'first.png');
    expect(payloadConfig.preciseReferenceEnabled, isTrue);
    viewmodel.setFeatureEnabled(false);
    await viewmodel.addReferenceBytes(bytes, 'second.png');
    expect(payloadConfig.preciseReferenceEnabled, isFalse);

    viewmodel.removeConfigAtIndex(1);
    viewmodel.removeConfigAtIndex(0);
    expect(payloadConfig.preciseReferenceEnabled, isFalse);
    await viewmodel.addReferenceBytes(bytes, 'third.png');
    expect(payloadConfig.preciseReferenceEnabled, isTrue);
  });

  test('reference import preserves original bytes and caches its preview',
      () async {
    final source = _png();
    final config = await PreciseReferenceConfig.fromBytes(source, 'source.png');
    final image = img.decodePng(config.imageBytes)!;
    expect((image.width, image.height), (32, 24));
    expect(config.imageB64, base64Encode(source));
    expect(config.rawImageBytes, source);
    expect(config.previewBytes, same(config.previewBytes));
  });

  test('V5 strength slider uses the same position for its 1.0 midpoint', () {
    const toStrength = PreciseReferenceListViewmodel.v5SliderPositionToStrength;
    const toPosition = PreciseReferenceListViewmodel.strengthToV5SliderPosition;
    for (final (position, strength) in [
      (0.0, 0.0),
      (100.0, 1.0),
      (200.0, 5.0)
    ]) {
      expect(toStrength(position), strength);
      expect(toPosition(strength), position);
    }
    expect(toStrength(47), 0.45);
    expect(toStrength(133), 2.3);
    expect(toPosition(-0.5), 0);
    expect(toPosition(6), 200);
  });

  test(
      'V5 preserves finite strengths and resets outfit preference on type changes',
      () {
    final config = GetIt.I<PayloadConfig>()
      ..paramConfig.model = 'nai-diffusion-5-full';
    final reference =
        PreciseReferenceConfig(imageB64: 'ref', fileName: 'reference.png');
    config.preciseReferenceConfigList.add(reference);
    final viewmodel = PreciseReferenceListViewmodel();
    expect(reference.preferSameOutfit, isTrue);
    viewmodel.setType(reference, PreciseReferenceType.character);
    expect(reference.preferSameOutfit, isFalse);
    viewmodel.setPreferSameOutfit(reference, true);
    expect(reference.preferSameOutfit, isTrue);
    viewmodel.setType(reference, PreciseReferenceType.outfit);
    expect(reference.preferSameOutfit, isFalse);
    for (final strength in [-0.5, 3.25, 6.0]) {
      viewmodel.setStrength(reference, strength);
      expect(reference.strength, strength);
    }
    viewmodel.setStrength(reference, double.infinity);
    expect(reference.strength, 6.0);
    config.paramConfig.model = 'nai-diffusion-4-5-full';
    expect(reference.strength, 6.0);
    viewmodel.setStrength(reference, 6.0);
    expect(reference.strength, 1.0);
  });

  test('V5 Inpaint removes refs from estimates and V4.5 skips only outfit', () {
    final config = GetIt.I<PayloadConfig>()
      ..paramConfig.model = 'nai-diffusion-5-curated';
    config.preciseReferenceConfigList.addAll([
      PreciseReferenceConfig(imageB64: 'ref', fileName: 'regular.png'),
      PreciseReferenceConfig(
          imageB64: 'ref2',
          fileName: 'outfit.png',
          type: PreciseReferenceType.outfit),
    ]);
    config.setPreciseReferenceEnabled(true);
    final viewmodel = PreciseReferenceListViewmodel();
    expect(viewmodel.estimatedExtraAnlas, 20);
    config.i2iConfig.setPreparedImage(_png(), width: 32, height: 24);
    config.i2iConfig
        .setManualFocusFrame(const CropRect(x: 0, y: 0, w: 16, h: 16));
    config.setI2iEnabled(true);
    expect(viewmodel.isIgnoredByV5Inpainting, isTrue);
    expect(config.activeReferenceUsage.usesPreciseReferences, isFalse);
    expect(viewmodel.estimatedExtraAnlas, 0);
    config.paramConfig.model = 'nai-diffusion-4-5-curated';
    expect(viewmodel.isIgnoredByV5Inpainting, isFalse);
    expect(viewmodel.activeReferenceCount, 1);
    expect(viewmodel.skippedOutfitCount, 1);
    expect(viewmodel.estimatedExtraAnlas, 10);
  });

  testWidgets(
      'V5 shows PR above Vibe, hides fidelity, and accepts unbounded input',
      (tester) async {
    final config = GetIt.I<PayloadConfig>()
      ..paramConfig.model = 'nai-diffusion-5-full';
    final reference = PreciseReferenceConfig(
      imageB64: base64Encode(_png()),
      fileName: 'character.png',
      type: PreciseReferenceType.character,
    );
    config.preciseReferenceConfigList.add(reference);
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(page(I2iTabView(viewmodel: I2iTabViewmodel())));
    await tester.pumpAndSettle();
    final precise = find.byKey(const Key('precise-reference-section'));
    final vibe = find.byKey(const Key('vibe-feature-switch'));
    expect(tester.getTopLeft(precise).dy, lessThan(tester.getTopLeft(vibe).dy));
    expect(tester.widget<Switch>(vibe).onChanged, isNull);
    expect(find.byType(PreciseReferenceListView), findsOneWidget);
    expect(find.textContaining('Fidelity'), findsNothing);
    expect(find.text('Prefer same outfit'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.edit_note));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '-0.5');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(reference.strength, -0.5);

    await tester.tap(find.byType(DropdownButton<PreciseReferenceType>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Style Reference').last);
    await tester.pumpAndSettle();
    expect(find.text('Prefer same outfit'), findsNothing);
    expect(reference.type, PreciseReferenceType.style);
  });

  testWidgets('V4.5 safely renders an unsupported outfit item', (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.preciseReferenceConfigList.add(PreciseReferenceConfig(
      imageB64: base64Encode(_png()),
      fileName: 'outfit.png',
      type: PreciseReferenceType.outfit,
    ));
    config.setPreciseReferenceEnabled(true);
    await tester.pumpWidget(page(SingleChildScrollView(
      child:
          PreciseReferenceListView(viewmodel: PreciseReferenceListViewmodel()),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Outfit (V5 only)'), findsOneWidget);
    expect(find.textContaining('V4.5 will skip 1'), findsOneWidget);
    expect(find.textContaining('Fidelity'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('V5 Full Medium displays the model-specific notice',
      (tester) async {
    GetIt.I<PayloadConfig>().paramConfig.model = 'nai-diffusion-5-full-medium';
    await tester.pumpWidget(page(I2iTabView(viewmodel: I2iTabViewmodel())));
    await tester.pumpAndSettle();
    expect(
        find.textContaining(
            'V5 Full Medium does not support Precise Reference'),
        findsOneWidget);
    expect(
        tester
            .widget<Switch>(
                find.byKey(const Key('precise-reference-feature-switch')))
            .onChanged,
        isNull);
  });

  testWidgets(
      'V4.5 toggling PR switch immediately flips Vibe switch off in the same view',
      (tester) async {
    final config = GetIt.I<PayloadConfig>()
      ..paramConfig.model = 'nai-diffusion-4-5-full';
    config.vibeConfigListV4.add(
      VibeConfigV4(
        fileName: 'stored.vibe',
        vibeB64: 'vibe',
        referenceStrength: 0.6,
      ),
    );
    config.setVibeEnabled(true);
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(
        imageB64: base64Encode(_png()),
        fileName: 'ref.png',
      ),
    );

    await tester.binding.setSurfaceSize(const Size(800, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(page(I2iTabView(viewmodel: I2iTabViewmodel())));
    await tester.pumpAndSettle();

    final vibeFinder = find.byKey(const Key('vibe-feature-switch'));
    final prFinder = find.byKey(const Key('precise-reference-feature-switch'));
    expect(tester.widget<Switch>(vibeFinder).value, isTrue);
    expect(tester.widget<Switch>(prFinder).value, isFalse);

    await tester.tap(prFinder);
    await tester.pumpAndSettle();

    expect(tester.widget<Switch>(prFinder).value, isTrue);
    expect(tester.widget<Switch>(vibeFinder).value, isFalse);
  });

  testWidgets(
      'R3-M02 & R3-m01: list addReferenceBytes aborts on UUID switch, loadJson, target switch, or busy state and suppresses Added infobar',
      (tester) async {
    final baseJson =
        jsonDecode(await rootBundle.loadString('assets/json/example.json'))
            as Map<String, dynamic>;
    final config = GetIt.I<PayloadConfig>()
      ..paramConfig.model = 'nai-diffusion-5-full';
    config.createPromptSchemeFromCurrent('B', activate: false);
    config.setPromptSchemeMode(1, PromptMode.fixed);

    final status = CommandStatus();
    final store = ConfigService()..currentUuid = 'uuid-a';
    GetIt.I.registerSingleton<CommandStatus>(status);
    GetIt.I.registerSingleton<ConfigService>(store);

    final bytes = _png();
    final prepared = PreciseReferenceConfig(
      imageB64: base64Encode(bytes),
      fileName: 'paused.png',
    );
    late Completer<PreciseReferenceConfig> decodeGate;
    final viewmodel = PreciseReferenceListViewmodel(
      preciseReferencePreparer: (b, name) => decodeGate.future,
    );
    addTearDown(viewmodel.dispose);

    // 1. Mid-decode ConfigService.currentUuid change aborts and returns false.
    decodeGate = Completer<PreciseReferenceConfig>();
    var pending = viewmodel.addReferenceBytes(bytes, 'uuid-race.png');
    await tester.pump();
    store.currentUuid = 'uuid-b';
    decodeGate.complete(prepared);
    expect(await pending, isFalse);
    expect(viewmodel.referenceList, isEmpty);
    expect(viewmodel.featureEnabled, isFalse);
    store.currentUuid = 'uuid-a';

    // 2. Mid-decode loadJson onto the same PayloadConfig instance aborts.
    decodeGate = Completer<PreciseReferenceConfig>();
    pending = viewmodel.addReferenceBytes(bytes, 'loadjson-race.png');
    await tester.pump();
    config.loadJson(baseJson);
    decodeGate.complete(prepared);
    expect(await pending, isFalse);
    expect(viewmodel.referenceList, isEmpty);
    expect(viewmodel.featureEnabled, isFalse);

    // 3. Mid-decode generationTarget switch aborts.
    config.createPromptSchemeFromCurrent('B2', activate: false);
    config.setPromptSchemeMode(1, PromptMode.fixed);
    decodeGate = Completer<PreciseReferenceConfig>();
    pending = viewmodel.addReferenceBytes(bytes, 'target-race.png');
    await tester.pump();
    config.selectPromptScheme(1);
    decodeGate.complete(prepared);
    expect(await pending, isFalse);
    expect(viewmodel.referenceList, isEmpty);
    expect(viewmodel.featureEnabled, isFalse);

    // 4. Mid-decode generation start aborts and returns false.
    decodeGate = Completer<PreciseReferenceConfig>();
    pending = viewmodel.addReferenceBytes(bytes, 'busy-race.png');
    await tester.pump();
    status.isGenerationActive.value = true;
    decodeGate.complete(prepared);
    expect(await pending, isFalse);
    expect(viewmodel.referenceList, isEmpty);
    expect(viewmodel.featureEnabled, isFalse);
    status.isGenerationActive.value = false;

    // 5. pickAndAddNewReference suppresses Added infobar when aborted mid-decode,
    // and shows it ONLY when addReferenceBytes returns true.
    FilePicker? prevPicker;
    try {
      prevPicker = FilePicker.platform;
    } catch (_) {
      prevPicker = null;
    }
    FilePicker.platform = _StubFilePicker(bytes, 'picked.png');
    if (prevPicker != null) {
      addTearDown(() => FilePicker.platform = prevPicker!);
    }

    await tester.pumpWidget(
      page(
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => viewmodel.pickAndAddNewReference(context),
            child: const Text('Pick'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    decodeGate = Completer<PreciseReferenceConfig>();
    await tester.tap(find.text('Pick'));
    await tester.pump();
    store.currentUuid = 'uuid-c';
    decodeGate.complete(prepared);
    await tester.pumpAndSettle();
    expect(find.text('Added picked.png as Precise Reference.'), findsNothing);
    expect(viewmodel.referenceList, isEmpty);
    expect(viewmodel.featureEnabled, isFalse);

    // Now succeed cleanly -> returns true and shows infobar.
    decodeGate = Completer<PreciseReferenceConfig>();
    await tester.tap(find.text('Pick'));
    await tester.pump();
    decodeGate.complete(prepared);
    await tester.pumpAndSettle();
    expect(find.text('Added picked.png as Precise Reference.'), findsOneWidget);
    expect(viewmodel.referenceList, hasLength(1));
    expect(viewmodel.featureEnabled, isTrue);
  });

  testWidgets(
      'L-05: setNSamples updates Precise Reference cost notice immediately on 1 -> 3 -> 1',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.nSamples = 1;
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(
        imageB64: base64Encode(_png()),
        fileName: 'ref.png',
      ),
    );
    config.setPreciseReferenceEnabled(true);
    GetIt.I.registerSingleton(CommandStatus());
    final genVm = GenerationPageViewmodel();
    final prVm = PreciseReferenceListViewmodel();
    addTearDown(() {
      genVm.dispose();
      prVm.dispose();
    });

    await tester.pumpWidget(
      page(SingleChildScrollView(
          child: PreciseReferenceListView(viewmodel: prVm))),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('1 reference(s) × 1 image(s): 5 extra Anlas'),
        findsOneWidget);

    await genVm.setNSamples(3, save: false);
    await tester.pump();
    expect(find.textContaining('1 reference(s) × 3 image(s): 15 extra Anlas'),
        findsOneWidget);

    await genVm.setNSamples(1, save: false);
    await tester.pump();
    expect(find.textContaining('1 reference(s) × 1 image(s): 5 extra Anlas'),
        findsOneWidget);
  });
}

class _StubFilePicker extends FilePicker {
  _StubFilePicker(this.bytes, this.fileName);

  final Uint8List bytes;
  final String fileName;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    return FilePickerResult([
      PlatformFile(name: fileName, size: bytes.length, bytes: bytes),
    ]);
  }
}
