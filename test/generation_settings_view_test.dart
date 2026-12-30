import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/navigation_request.dart';
import 'package:nai_casrand/data/models/generation_size.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/models/vibe_config_v4.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/use_cases/autocrop_planner.dart';
import 'package:nai_casrand/ui/config_page/view_models/config_page_viewmodel.dart';
import 'package:nai_casrand/ui/config_page/widgets/config_page_view.dart';
import 'package:nai_casrand/ui/core/utils/flushbar.dart';
import 'package:nai_casrand/ui/core/widgets/prompt_mode_switch_button.dart';
import 'package:nai_casrand/ui/core/widgets/slider_list_tile.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';
import 'package:nai_casrand/ui/generation_page/widgets/generation_page_view.dart';
import 'package:nai_casrand/ui/generation_page/widgets/generation_settings_view.dart';
import 'package:nai_casrand/ui/parameters_config/view_models/parameters_config_viewmodel.dart';
import 'package:nai_casrand/ui/parameters_config/widgets/parameters_conifg_view.dart';
import 'package:nai_casrand/ui/precise_reference/view_models/precise_reference_list_viewmodel.dart';
import 'package:nai_casrand/ui/precise_reference/widgets/precise_reference_list_view.dart';
import 'package:nai_casrand/ui/prompt_config/widgets/prompt_config_edit_view.dart';
import 'package:nai_casrand/ui/prompt_tab/view_models/prompt_tab_viewmodel.dart';
import 'package:nai_casrand/ui/prompt_tab/widgets/prompt_tab_view.dart';
import 'package:nai_casrand/ui/settings_page/widgets/settings_page_view.dart';
import 'package:nai_casrand/ui/vibe_config_v4/viewmodels/vibe_config_v4_list_viewmodel.dart';
import 'package:nai_casrand/ui/vibe_config_v4/widgets/vibe_config_v4_list_view.dart';

class _TestAssetLoader extends AssetLoader {
  final Map<String, dynamic> translations;

  const _TestAssetLoader(this.translations);

  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async {
    return translations;
  }
}

class _NoNetworkGenerationPageViewmodel extends GenerationPageViewmodel {
  @override
  void nextCommand() {}
}

late Map<String, dynamic> testTranslations;
late Map<String, dynamic> zhTestTranslations;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/shared_preferences'),
      (call) async => call.method == 'getAll' ? <String, Object>{} : true,
    );
    await EasyLocalization.ensureInitialized();
    final source = await rootBundle.loadString('assets/l10n/en.json');
    testTranslations = jsonDecode(source) as Map<String, dynamic>;
    final zhSource = await rootBundle.loadString('assets/l10n/zh-CN.json');
    zhTestTranslations = jsonDecode(zhSource) as Map<String, dynamic>;
  });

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

  Widget localizedApp(Widget home) {
    return EasyLocalization(
      key: UniqueKey(),
      supportedLocales: const [Locale('en')],
      path: 'test',
      assetLoader: _TestAssetLoader(testTranslations),
      fallbackLocale: const Locale('en'),
      startLocale: const Locale('en'),
      saveLocale: false,
      child: Builder(
        builder: (context) => MaterialApp(
          localizationsDelegates: context.localizationDelegates,
          supportedLocales: context.supportedLocales,
          locale: context.locale,
          home: home,
        ),
      ),
    );
  }

  testWidgets(
      'advanced tool toggle is reachable at 390 width and restores random mode',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final config = GetIt.I<PayloadConfig>();
    config.activateBatchTool(BatchToolSnapshot.director(payload: const {
      'req_type': 'lineart',
      'image': 'source',
      'width': 1024,
      'height': 1024
    }, label: 'Line Art', outputWidth: 1024, outputHeight: 1024));
    final vm = _NoNetworkGenerationPageViewmodel();
    await tester.pumpWidget(localizedApp(GenerationPageView(viewmodel: vm)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('active-batch-tool-summary')), findsOneWidget);
    await tester.tap(find.byKey(const Key('advanced-features-fab')));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const Key('batch-director-toggle'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(config.activeBatchTool, isNull);
    expect(config.promptMode, PromptMode.random);
    expect(tester.takeException(), isNull);
    vm.dispose();
  });

  testWidgets(
      'T09 UI cycle: A_FIXED -> Enhance -> Director -> Enhance -> exit restores A_FIXED cleanly',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final config = GetIt.I<PayloadConfig>();
    config.setPromptSchemeMode(0, PromptMode.fixed);
    config.promptSchemes[0].fixedProfile
      ..rootPromptConfig = PayloadConfig.fixedPromptConfig('A_FIXED_T09')
      ..negativePromptConfig =
          PayloadConfig.fixedPromptConfig('A_FIXED_NEG_T09', negative: true)
      ..paramConfig.steps = 16;
    config.enhanceBatchTool = BatchToolSnapshot.enhance(
      enhanceBatch: const I2iRequestBatch(
        plans: [
          I2iRequestPlan(
            imageB64: 'aW1hZ2U=',
            maskB64: null,
            width: 512,
            height: 512,
            strength: 0.4,
            noise: 0.0,
            addOriginalImage: false,
            composite: null,
            summary: 'Enhance Batch',
          ),
        ],
        serial: true,
        summary: 'Enhance Batch',
      ),
      parameters: config.paramConfig,
      upscale: false,
      outputWidth: 512,
      outputHeight: 512,
    );
    config.directorBatchTool = BatchToolSnapshot.director(
      payload: const {
        'req_type': 'lineart',
        'image': 'source',
        'width': 1024,
        'height': 1024,
      },
      label: 'Line Art',
      outputWidth: 1024,
      outputHeight: 1024,
    );
    expect(config.generationTarget, GenerationTarget.schemeFixed);

    final vm = _NoNetworkGenerationPageViewmodel();
    addTearDown(vm.dispose);
    await tester.pumpWidget(localizedApp(GenerationPageView(viewmodel: vm)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('advanced-features-fab')));
    await tester.pumpAndSettle();

    final enhanceToggle = find.byKey(const Key('batch-enhance-toggle'));
    final directorToggle = find.byKey(const Key('batch-director-toggle'));

    // 1. A_FIXED -> Enhance
    await tester.ensureVisible(enhanceToggle);
    await tester.tap(enhanceToggle);
    await tester.pumpAndSettle();
    expect(config.batchToolKind, BatchToolKind.enhance);
    expect(config.generationTarget, GenerationTarget.importedFixed);
    expect(tester.widget<SwitchListTile>(enhanceToggle).value, isTrue);
    expect(tester.widget<SwitchListTile>(directorToggle).value, isFalse);

    // 2. Enhance -> Director
    await tester.ensureVisible(directorToggle);
    await tester.tap(directorToggle);
    await tester.pumpAndSettle();
    expect(config.batchToolKind, BatchToolKind.director);
    expect(config.generationTarget, GenerationTarget.importedFixed);
    expect(tester.widget<SwitchListTile>(enhanceToggle).value, isFalse);
    expect(tester.widget<SwitchListTile>(directorToggle).value, isTrue);

    // 3. Director -> Enhance
    await tester.ensureVisible(enhanceToggle);
    await tester.tap(enhanceToggle);
    await tester.pumpAndSettle();
    expect(config.batchToolKind, BatchToolKind.enhance);
    expect(config.generationTarget, GenerationTarget.importedFixed);
    expect(tester.widget<SwitchListTile>(enhanceToggle).value, isTrue);
    expect(tester.widget<SwitchListTile>(directorToggle).value, isFalse);

    // 4. Exit Enhance -> restores intact A_FIXED!
    await tester.ensureVisible(enhanceToggle);
    await tester.tap(enhanceToggle);
    await tester.pumpAndSettle();
    expect(config.activeBatchTool, isNull);
    expect(config.batchToolKind, isNull);
    expect(config.generationTarget, GenerationTarget.schemeFixed);
    expect(config.currentPromptSchemeIndex, 0);
    expect(config.rootPromptConfig.strs, ['A_FIXED_T09']);
    expect(config.negativePromptConfig.strs, ['A_FIXED_NEG_T09']);
    expect(config.paramConfig.steps, 16);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Takoma advanced settings enables PR but keeps Vibe disabled',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config.settings.apiBaseUrl = Settings.takomaApiBaseUrl;
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'image', fileName: 'reference.png'),
    );
    config.vibeConfigListV4.add(
      VibeConfigV4(
          fileName: 'stored.vibe', vibeB64: 'vibe', referenceStrength: 0.5),
    );
    final viewmodel = _NoNetworkGenerationPageViewmodel();
    await tester
        .pumpWidget(localizedApp(GenerationPageView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('advanced-features-fab')));
    await tester.pumpAndSettle();
    final precise = find.widgetWithText(SwitchListTile, 'Precise Reference');
    final vibe = find.widgetWithText(SwitchListTile, 'Vibe Transfer');
    expect(tester.widget<SwitchListTile>(precise).onChanged, isNotNull);
    expect(tester.widget<SwitchListTile>(vibe).onChanged, isNull);
    await tester.ensureVisible(precise);
    await tester.tap(precise);
    await tester.pumpAndSettle();
    expect(config.preciseReferenceEnabled, isTrue);
    viewmodel.dispose();
  });

  testWidgets(
      'V5 Inpaint displays skip notice in generation quick-toggle dialog',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.paramConfig.model = 'nai-diffusion-5-full';
    config.preciseReferenceConfigList.add(
      PreciseReferenceConfig(imageB64: 'image', fileName: 'reference.png'),
    );
    config.i2iConfig.setPreparedImage(Uint8List(1), width: 64, height: 64);
    config.i2iConfig
        .setManualFocusFrame(const CropRect(x: 0, y: 0, w: 32, h: 32));
    config.setI2iEnabled(true);
    final viewmodel = _NoNetworkGenerationPageViewmodel();
    await tester
        .pumpWidget(localizedApp(GenerationPageView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('advanced-features-fab')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('V5 Inpainting skips Precise Reference images'),
      findsOneWidget,
    );
    viewmodel.dispose();
  });

  testWidgets('moved settings appear together on the generation page', (
    tester,
  ) async {
    final viewmodel = _NoNetworkGenerationPageViewmodel();
    await tester.pumpWidget(
      localizedApp(
        Scaffold(body: GenerationSettingsView(viewmodel: viewmodel)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Image size (multiple selections)'), findsOneWidget);
    expect(find.text('Use Random Seed'), findsOneWidget);
    expect(find.text('Generation count'), findsOneWidget);
    expect(
      find.text('Generation interval (seconds; at least 2 recommended)'),
      findsOneWidget,
    );
    expect(find.text('Batch settings'), findsNothing);
    expect(find.text('Fixed Seed'), findsNothing);
    expect(find.text('Override random prompts'), findsNothing);

    final displayMode = tester.widget<SegmentedButton<String>>(
      find.descendant(
        of: find.byKey(const Key('generation-settings-display-mode')),
        matching: find.byType(SegmentedButton<String>),
      ),
    );
    expect(displayMode.segments.map((segment) => segment.value), [
      'classic',
      'waterfall',
    ]);
    expect(displayMode.selected, {'classic'});

    final orderedSettings = [
      find.text('Generation count'),
      find.byKey(const Key('generation-settings-lock-all-combinations')),
      find.byKey(const Key('generation-settings-n-samples')),
      find.text('Generation interval (seconds; at least 2 recommended)'),
      find.text('Image size (multiple selections)'),
      find.text('Use Random Seed'),
      // Display style comes first, and the column count belongs under it
      // because it now applies to both result layouts.
      find.text('Result display style'),
      find.text('Columns per row: 2'),
    ];
    final verticalOffsets =
        orderedSettings.map((finder) => tester.getTopLeft(finder).dy).toList();
    expect(verticalOffsets, orderedEquals(List.of(verticalOffsets)..sort()));
    await tester.tap(
      find.byKey(const Key('generation-settings-random-seed')),
    );
    await tester.pump();

    expect(GetIt.I<PayloadConfig>().paramConfig.randomSeed, isFalse);
    expect(find.text('Fixed Seed'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Fixed Seed')).dy,
      lessThan(tester.getTopLeft(find.text('Columns per row: 2')).dy),
    );

    await tester.tap(
      find.byKey(const Key('generation-settings-fixed-seed')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();

    expect(GetIt.I<PayloadConfig>().paramConfig.seed, isNull);

    viewmodel.startGeneration();
    await tester.pump();

    expect(GetIt.I<PayloadConfig>().paramConfig.seed, 0);
    expect(
      find.descendant(
        of: find.byKey(const Key('generation-settings-fixed-seed')),
        matching: find.text('0'),
      ),
      findsOneWidget,
    );
    viewmodel.stopGeneration();

    expect(find.text('Request per batch'), findsNothing);
    expect(find.text('Interval between batches (seconds)'), findsNothing);
  });

  testWidgets(
      'prompt mode button is omitted on generation page and preserves both profiles',
      (
    tester,
  ) async {
    final config = GetIt.I<PayloadConfig>();
    config.currentPromptScheme.fixedProfile.rootPromptConfig =
        PayloadConfig.fixedPromptConfig('preserved prompt');
    config.randomProfile.paramConfig.steps = 17;
    config.currentPromptScheme.fixedProfile.paramConfig.steps = 31;

    final vm = GenerationPageViewmodel();
    await tester.pumpWidget(
      localizedApp(
        GenerationPageView(viewmodel: vm),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('prompt-mode-switch')), findsNothing);

    await tester.pumpWidget(
      localizedApp(
        Scaffold(
          floatingActionButton: PromptModeSwitchButton(
            payloadConfig: config,
            onChanged: vm.promptModeChanged,
            generationViewmodel: vm,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.shuffle), findsOneWidget);
    await tester.tap(find.byKey(const Key('prompt-mode-switch')));
    await tester.pumpAndSettle();

    expect(find.text('Switch generation profile'), findsOneWidget);
    expect(
      find.textContaining(config.currentPromptScheme.name),
      findsWidgets,
    );
    expect(
      find.textContaining('other profile will not be deleted'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('prompt-mode-dont-ask-again')));
    await tester.tap(find.byKey(const Key('prompt-mode-confirm-switch')));
    await tester.pumpAndSettle();

    expect(config.generationTarget, GenerationTarget.schemeFixed);
    expect(config.promptMode, PromptMode.fixed);
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(config.settings.confirmPromptModeSwitch, isFalse);
    expect(config.overridePrompt, 'preserved prompt');
    expect(config.paramConfig.steps, 31);
    expect(config.randomProfile.paramConfig.steps, 17);
  });

  testWidgets(
      'prompt mode button dialog names active scheme for schemeFixed and explains returning from importedFixed',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.renamePromptScheme(0, 'My Main Scheme');
    config.setPromptSchemeMode(0, PromptMode.fixed);

    final vm = GenerationPageViewmodel();
    await tester.pumpWidget(
      localizedApp(
        Scaffold(
          floatingActionButton: PromptModeSwitchButton(
            payloadConfig: config,
            onChanged: vm.promptModeChanged,
            generationViewmodel: vm,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    await tester.tap(find.byKey(const Key('prompt-mode-switch')));
    await tester.pumpAndSettle();

    expect(find.textContaining('My Main Scheme'), findsWidgets);
    expect(find.textContaining('return to its random cascade'), findsOneWidget);
    await tester.tap(find.byKey(const Key('prompt-mode-confirm-switch')));
    await tester.pumpAndSettle();
    expect(config.generationTarget, GenerationTarget.schemeRandom);
    expect(find.byIcon(Icons.shuffle), findsOneWidget);

    // Imported fixed: FAB reacts live and dialog explains leaving imported area back to remembered scheme's random mode.
    config.activateImportedFixedProfile();
    await tester.pump();
    expect(find.byIcon(Icons.push_pin), findsOneWidget);

    await tester.tap(find.byKey(const Key('prompt-mode-switch')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Imported Fixed Prompt'), findsWidgets);
    expect(find.textContaining('My Main Scheme'), findsWidgets);
    await tester.tap(find.byKey(const Key('prompt-mode-confirm-switch')));
    await tester.pumpAndSettle();

    expect(config.generationTarget, GenerationTarget.schemeRandom);
    expect(config.usingImportedFixedProfile, isFalse);
    expect(find.byIcon(Icons.shuffle), findsOneWidget);
  });

  testWidgets('fixed prompt mode exposes its separate prompt fields', (
    tester,
  ) async {
    final config = GetIt.I<PayloadConfig>();
    config.promptMode = PromptMode.fixed;
    config.overridePrompt = 'preserved prompt';
    config.fixedProfile.characterConfigList = [CharacterConfig.fromEmpty()];

    await tester.pumpWidget(
      localizedApp(
        PromptTabView(
          viewmodel: PromptTabViewmodel(payloadConfig: config),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Fixed-prompt profile is active'), findsOneWidget);
    expect(find.byKey(const Key('fixed-positive-prompt')), findsOneWidget);
    expect(find.byKey(const Key('fixed-negative-prompt')), findsOneWidget);
    expect(find.byKey(const Key('character-gender-tile')), findsOneWidget);
    expect(find.byKey(const Key('character-positive-prompt')), findsOneWidget);
    expect(find.byKey(const Key('character-negative-prompt')), findsOneWidget);
    expect(config.overridePrompt, 'preserved prompt');
  });

  testWidgets('prompt settings mode button shows a tooltip without expanding', (
    tester,
  ) async {
    final config = GetIt.I<PayloadConfig>();
    await tester.pumpWidget(
      localizedApp(
        PromptTabView(
          viewmodel: PromptTabViewmodel(payloadConfig: config),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const Key('prompt-mode-switch'));
    final collapsedWidth = tester.getSize(button).width;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(button));
    await tester.pump(const Duration(seconds: 1));

    expect(tester.getSize(button).width, collapsedWidth);
    expect(find.text('Random prompts'), findsOneWidget);
    await mouse.removePointer();
  });

  testWidgets('image size selector still supports preset and manual sizes', (
    tester,
  ) async {
    final viewmodel = GenerationPageViewmodel();
    await tester.pumpWidget(
      localizedApp(
        Scaffold(body: GenerationSettingsView(viewmodel: viewmodel)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const Key('generation-settings-image-size')),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Edit : Image size (multiple selections)'),
      findsOneWidget,
    );
    expect(find.text('Selected sizes'), findsOneWidget);
    expect(find.text('Preset sizes'), findsOneWidget);
    expect(find.text('Enter a custom size'), findsOneWidget);
    final expectedPresetOrder = [
      '832 × 1216',
      '1216 × 832',
      '1024 × 1024',
      '1024 × 1536',
      '1536 × 1024',
      '1472 × 1472',
      '768 × 1344',
      '1344 × 768',
    ];
    for (final preset in expectedPresetOrder) {
      expect(find.widgetWithText(OutlinedButton, preset), findsOneWidget);
    }
    expect(
      tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(OutlinedButton),
              matching: find.byType(Text),
            ),
          )
          .map((text) => text.data)
          .toList(),
      expectedPresetOrder,
    );
    expect(
      find.widgetWithText(OutlinedButton, '704 × 1472'),
      findsNothing,
    );
    expect(
      find.widgetWithText(OutlinedButton, '1472 × 704'),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const Key('manual-size-width')),
      '833',
    );
    await tester.enterText(
      find.byKey(const Key('manual-size-height')),
      '1217',
    );
    final addButton = find.byKey(const Key('manual-size-add'));
    await tester.ensureVisible(addButton);
    await tester.pumpAndSettle();
    await tester.tap(addButton);
    await tester.pump();

    expect(find.text('896 × 1280'), findsOneWidget);
  });

  testWidgets('invalid manual image size stays open and shows feedback', (
    tester,
  ) async {
    final viewmodel = GenerationPageViewmodel();
    await tester.pumpWidget(
      localizedApp(
        Scaffold(body: GenerationSettingsView(viewmodel: viewmodel)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('generation-settings-image-size')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('manual-size-width')), '0');
    await tester.enterText(find.byKey(const Key('manual-size-height')), '1024');
    final addButton = find.byKey(const Key('manual-size-add'));
    await tester.ensureVisible(addButton);
    await tester.pumpAndSettle();
    await tester.tap(addButton);
    await tester.pump();

    expect(find.byKey(const Key('manual-size-error')), findsOneWidget);
    expect(find.text('Width and height must be greater than zero.'),
        findsOneWidget);
    expect(
      viewmodel.payloadConfig.paramConfig.sizes,
      isNot(contains(const GenerationSize(width: 0, height: 1024))),
    );
  });

  testWidgets('old pages no longer expose the moved settings', (tester) async {
    await tester.pumpWidget(
      localizedApp(
        ParametersConfigView(viewmodel: ParametersConfigViewmodel()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Image Size (W × H)'), findsNothing);
    expect(find.text('Use Random Seed'), findsNothing);
    expect(find.text('Unwanted content'), findsNothing);
    expect(find.text("AI's Choice"), findsNothing);

    await tester.pumpWidget(localizedApp(SettingsPageView()));
    await tester.pumpAndSettle();

    expect(find.text('Batch settings'), findsNothing);
  });

  testWidgets('sampling steps slider supports up to 50 steps', (tester) async {
    await tester.pumpWidget(
      localizedApp(
        ParametersConfigView(viewmodel: ParametersConfigViewmodel()),
      ),
    );
    await tester.pumpAndSettle();

    final slider = tester.widget<Slider>(find.byType(Slider).first);

    expect(slider.max, 50);
    expect(slider.divisions, 50);

    await tester.tap(find.text('Sample Steps: 28'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sampling-steps-input')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('sampling-steps-input')),
      '37',
    );
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();

    expect(GetIt.I<PayloadConfig>().paramConfig.steps, 37);
    expect(find.text('Sample Steps: 37'), findsOneWidget);
  });

  testWidgets('negative prompt stays below the dynamic character area', (
    tester,
  ) async {
    final viewmodel = PromptTabViewmodel(
      promptConfig: PromptConfig(
        shuffled: false,
        comment: 'Base config',
        strs: ['positive'],
        prompts: [],
      ),
      negativePromptConfig: PromptConfig(
        type: 'config',
        shuffled: false,
        comment: 'Negative config',
        strs: [],
        prompts: [
          PromptConfig(
            shuffled: false,
            comment: 'Negative content',
            strs: ['negative'],
            prompts: [],
          ),
        ],
      ),
      characterConfigList: [],
      savedConfigList: [],
      paramConfig: ParamConfig(),
    );

    await tester.pumpWidget(localizedApp(PromptTabView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();

    final baseSection = find.byKey(const Key('base-prompt-section'));
    final negativeSection = find.byKey(const Key('negative-prompt-section'));
    expect(baseSection, findsOneWidget);
    expect(negativeSection, findsOneWidget);
    expect(
      tester.getTopLeft(baseSection).dy,
      lessThan(tester.getTopLeft(negativeSection).dy),
    );

    final negativeConfig = find.byKey(const Key('negative-prompt-config'));
    expect(negativeConfig, findsOneWidget);
    expect(
      find.descendant(of: negativeConfig, matching: find.byIcon(Icons.add)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: negativeConfig, matching: find.byIcon(Icons.paste)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: negativeConfig, matching: find.byIcon(Icons.cached)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: negativeConfig, matching: find.byIcon(Icons.remove)),
      findsOneWidget,
    );

    expect(viewmodel.negativePromptConfig.prompts, hasLength(1));
    await tester.tap(
      find.descendant(of: negativeConfig, matching: find.byIcon(Icons.add)),
    );
    await tester.pump();
    expect(viewmodel.negativePromptConfig.prompts, hasLength(2));

    viewmodel.addCharacter();
    await tester.pumpAndSettle();

    final characterSection =
        find.byKey(const Key('character-prompt-section-0'));
    final baseY = tester.getTopLeft(baseSection).dy;
    final characterY = tester.getTopLeft(characterSection).dy;
    final negativeY = tester.getTopLeft(negativeSection).dy;
    expect(characterSection, findsOneWidget);
    expect(baseY, lessThan(characterY));
    expect(characterY, lessThan(negativeY));
    expect(find.text('负面内容'), findsOneWidget);
  });

  testWidgets('prompt types use separate cards and swapped negative titles', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final viewmodel = PromptTabViewmodel(
      promptConfig: PromptConfig(
        shuffled: false,
        comment: 'Base config',
        strs: ['positive'],
        prompts: [],
      ),
      negativePromptConfig: PromptConfig(
        shuffled: false,
        comment: '负面内容',
        strs: ['negative'],
        prompts: [],
      ),
      characterConfigList: [CharacterConfig.fromEmpty()],
      savedConfigList: [],
      paramConfig: ParamConfig(),
    );

    await tester.pumpWidget(localizedApp(PromptTabView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();

    final sections = [
      find.byKey(const Key('base-prompt-section')),
      find.byKey(const Key('character-prompt-section-0')),
      find.byKey(const Key('negative-prompt-section')),
    ];
    final sectionColors = <Color?>[];
    for (final section in sections) {
      expect(section, findsOneWidget);
      final sectionMaterial = tester
          .widgetList<Material>(
            find.descendant(of: section, matching: find.byType(Material)),
          )
          .firstWhere(
            (material) =>
                material.shape is RoundedRectangleBorder &&
                (material.shape as RoundedRectangleBorder).side !=
                    BorderSide.none,
          );
      sectionColors.add(sectionMaterial.color);
    }

    expect(sectionColors.toSet(), hasLength(3));
    expect(find.text('Negative Prompt'), findsOneWidget);
    // Only the character's negative block keeps a root row; the global
    // negative section stands for its root, so its name is not drawn.
    expect(find.text('负面内容'), findsOneWidget);
    expect(find.byIcon(Icons.edit_note), findsOneWidget);
    expect(find.byIcon(Icons.person_outline), findsOneWidget);
    expect(find.byIcon(Icons.block), findsOneWidget);
    expect(find.text('Character 1'), findsOneWidget);
    expect(find.text('Character #0'), findsNothing);
    expect(
      find.text('Tap properties to edit, scroll if information is cropped'),
      findsNothing,
    );

    final positionTile = find.byKey(const Key('character-position-tile'));
    final genderTile = find.byKey(const Key('character-gender-tile'));
    final positivePrompt = find.byKey(const Key('character-positive-prompt'));
    final negativePrompt = find.byKey(const Key('character-negative-prompt'));
    expect(positionTile, findsOneWidget);
    expect(genderTile, findsOneWidget);
    expect(positivePrompt, findsOneWidget);
    expect(negativePrompt, findsOneWidget);
    expect(
      tester.getTopLeft(positionTile).dy,
      lessThan(tester.getTopLeft(positivePrompt).dy),
    );
    expect(
      tester.getTopLeft(genderTile).dy,
      lessThan(tester.getTopLeft(positivePrompt).dy),
    );
    expect(
      tester.getTopLeft(positivePrompt).dy,
      lessThan(tester.getTopLeft(negativePrompt).dy),
    );
  });

  testWidgets('character position is single-select and AI choice disables grid',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final character = CharacterConfig.fromEmpty();
    final paramConfig = ParamConfig(model: 'nai-diffusion-4-5-full');
    final viewmodel = PromptTabViewmodel(
      promptConfig: PromptConfig(strs: [], prompts: []),
      negativePromptConfig: PromptConfig(strs: [], prompts: []),
      characterConfigList: [character],
      savedConfigList: [],
      paramConfig: paramConfig,
    );
    await tester.pumpWidget(localizedApp(PromptTabView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('character-position-tile')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('character-position-grid')), findsOneWidget);
    expect(find.byKey(const Key('auto-position-checkbox')), findsOneWidget);
    expect(character.positions, [CharacterConfig.defaultPosition]);
    expect(paramConfig.autoPosition, isTrue);
    expect(
      tester
          .widget<Opacity>(
            find.ancestor(
              of: find.byKey(const Key('character-position-grid')),
              matching: find.byType(Opacity),
            ),
          )
          .opacity,
      0.35,
    );

    await tester.tap(
      find.byKey(const Key('character-position-D4')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(character.positions, [CharacterConfig.defaultPosition]);

    await tester.tap(find.byKey(const Key('auto-position-checkbox')));
    await tester.pump();
    expect(paramConfig.autoPosition, isFalse);

    await tester.tap(find.byKey(const Key('character-position-D4')));
    await tester.pump();
    expect(character.positions, [const Point<int>(4, 4)]);

    await tester.tap(find.byKey(const Key('character-position-A1')));
    await tester.pump();
    expect(character.positions, [const Point<int>(1, 1)]);
    await tester.tap(find.byKey(const Key('character-position-A1')));
    await tester.pump();
    expect(character.positions, [const Point<int>(1, 1)]);

    await tester.tap(find.byKey(const Key('auto-position-checkbox')));
    await tester.pump();
    expect(paramConfig.autoPosition, isTrue);
    final opacity = tester.widget<Opacity>(
      find.ancestor(
        of: find.byKey(const Key('character-position-grid')),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, 0.35);
    await tester.tap(
      find.byKey(const Key('character-position-E5')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(character.positions, [const Point<int>(1, 1)]);

    character.positions.clear();
    await tester.tap(find.byKey(const Key('auto-position-checkbox')));
    await tester.pump();
    expect(paramConfig.autoPosition, isFalse);
    expect(character.positions, [CharacterConfig.defaultPosition]);
  });

  testWidgets('V5 manual position exposes AI choice and can switch back',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final character = CharacterConfig.fromEmpty()
      ..freeCenter = const Point<double>(0.244, 0.541);
    final paramConfig = ParamConfig(
      model: 'nai-diffusion-5-full',
      autoPosition: false,
    );
    final viewmodel = PromptTabViewmodel(
      promptConfig: PromptConfig(strs: [], prompts: []),
      negativePromptConfig: PromptConfig(strs: [], prompts: []),
      characterConfigList: [character],
      savedConfigList: [],
      paramConfig: paramConfig,
    );
    await tester.pumpWidget(localizedApp(PromptTabView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('character-position-tile')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('character-free-canvas')), findsOneWidget);
    expect(find.byKey(const Key('auto-position-checkbox')), findsOneWidget);
    expect(find.text("AI's Choice"), findsOneWidget);

    await tester.tap(find.byKey(const Key('auto-position-checkbox')));
    await tester.pump();

    expect(paramConfig.autoPosition, isTrue);
    expect(character.freeCenter, isNull);
    expect(find.byKey(const Key('character-free-canvas')), findsNothing);
    expect(find.byKey(const Key('character-position-grid')), findsOneWidget);
    expect(find.byKey(const Key('auto-position-checkbox')), findsOneWidget);
  });

  testWidgets('gender starts blank and Other removes a selected binary prefix',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final character = CharacterConfig.fromEmpty()
      ..positivePromptConfig.strs = ['portrait'];
    final viewmodel = PromptTabViewmodel(
      promptConfig: PromptConfig(strs: [], prompts: []),
      negativePromptConfig: PromptConfig(strs: [], prompts: []),
      characterConfigList: [character],
      savedConfigList: [],
      paramConfig: ParamConfig(),
    );
    await tester.pumpWidget(localizedApp(PromptTabView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();

    expect(character.gender, CharacterConfig.genderUnset);
    expect(find.text('Other'), findsNothing);
    await tester.tap(find.byKey(const Key('character-gender-tile')));
    await tester.pumpAndSettle();
    expect(find.text('Female'), findsOneWidget);
    expect(find.text('Male'), findsOneWidget);
    expect(find.text('Other'), findsAtLeastNWidgets(1));
    await tester.tap(find.byKey(const Key('character-gender-female')));
    await tester.pumpAndSettle();
    expect(character.positivePromptConfig.strs.single, 'girl, portrait');

    await tester.tap(find.byKey(const Key('character-gender-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('character-gender-other')));
    await tester.pumpAndSettle();
    expect(character.positivePromptConfig.strs.single, 'portrait');
  });

  test('legacy character manager supports at most six characters', () {
    final viewmodel = PromptTabViewmodel(
      promptConfig: PromptConfig(strs: [], prompts: []),
      negativePromptConfig: PromptConfig(strs: [], prompts: []),
      characterConfigList: [],
      savedConfigList: [],
      paramConfig: ParamConfig(model: 'nai-diffusion-4-5-full'),
    );

    for (var i = 0; i < 7; i++) {
      viewmodel.addCharacter();
    }

    expect(viewmodel.characterConfigList, hasLength(6));
  });

  testWidgets('character manager uses prompt title and numbered-only rows', (
    tester,
  ) async {
    final firstCharacter = CharacterConfig.fromEmpty();
    firstCharacter.positivePromptConfig.comment = 'Prompt';
    final secondCharacter = CharacterConfig.fromEmpty();
    secondCharacter.positivePromptConfig.comment = 'Custom title';
    final viewmodel = PromptTabViewmodel(
      promptConfig: PromptConfig(strs: [], prompts: []),
      negativePromptConfig: PromptConfig(strs: [], prompts: []),
      characterConfigList: [firstCharacter, secondCharacter],
      savedConfigList: [],
      paramConfig: ParamConfig(),
    );

    await tester.pumpWidget(localizedApp(PromptTabView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.group));
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(
        of: dialog,
        matching: find.text('Manage Character Prompts'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('Character 1')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('Character 2')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('Character 1 Prompt')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: dialog,
        matching: find.text('Character 2 Custom title'),
      ),
      findsNothing,
    );
  });

  testWidgets('configuration tabs keep their simplified order', (
    tester,
  ) async {
    await tester.pumpWidget(
      localizedApp(
        ConfigPageView(viewmodel: ConfigPageViewmodel()),
      ),
    );
    await tester.pumpAndSettle();

    final labels = tester
        .widgetList<Tab>(find.byType(Tab))
        .map((tab) => tab.text)
        .toList();
    expect(
      labels,
      ['Prompt Config', 'Generation Parameters'],
    );
  });

  testWidgets(
      'run all combinations locks generation count to total combinations', (
    tester,
  ) async {
    final payloadConfig = GetIt.instance<PayloadConfig>();
    payloadConfig.rootPromptConfig = PromptConfig(
      type: 'config',
      selectionMethod: 'all',
      strs: [],
      prompts: [
        PromptConfig(
          selectionMethod: 'single',
          strs: ['tag1', 'tag2', 'tag3'], // 1: random is not exhaustive
          prompts: [],
        ),
        PromptConfig(
          selectionMethod: 'single',
          strs: ['style1', 'style2'], // 1: random is not exhaustive
          prompts: [],
        ),
      ],
    ); // Total = 1 * 1 = 1

    final viewmodel = GenerationPageViewmodel();
    expect(viewmodel.totalCombinations, 1);

    await tester.pumpWidget(
      localizedApp(
        Scaffold(
          body: GenerationSettingsView(viewmodel: viewmodel),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Total combinations: 1'), findsOneWidget);
    expect(find.text('Run all combinations'), findsOneWidget);

    final checkboxFinder = find.byKey(
      const Key('generation-settings-lock-all-combinations'),
    );
    expect(checkboxFinder, findsOneWidget);

    // Tap to lock to all combinations
    await tester.tap(checkboxFinder);
    await tester.pumpAndSettle();

    expect(viewmodel.lockToAllCombinations, isTrue);
    expect(payloadConfig.settings.generationCount, 1);
    expect(
        find.descendant(
          of: find.byKey(const Key('generation-settings-count')),
          matching: find.text('1'),
        ),
        findsOneWidget);

    // Verify count tile is disabled
    final countTile = tester.widget<ListTile>(
      find.descendant(
        of: find.byKey(const Key('generation-settings-count')),
        matching: find.byType(ListTile),
      ),
    );
    expect(countTile.enabled, isFalse);

    // Tap to unlock
    await tester.tap(checkboxFinder);
    await tester.pumpAndSettle();

    expect(viewmodel.lockToAllCombinations, isFalse);
    expect(payloadConfig.settings.lockToAllCombinations, isFalse);
    final countTileUnlocked = tester.widget<ListTile>(
      find.descendant(
        of: find.byKey(const Key('generation-settings-count')),
        matching: find.byType(ListTile),
      ),
    );
    expect(countTileUnlocked.enabled, isTrue);
  });

  testWidgets('run all combinations memory state is restored from settings', (
    tester,
  ) async {
    final payloadConfig = GetIt.I<PayloadConfig>();
    payloadConfig.lockToAllCombinations = true;
    payloadConfig.rootPromptConfig = PromptConfig(
      selectionMethod: 'all',
      strs: [],
      prompts: [
        PromptConfig(
          selectionMethod: 'single_sequential',
          strs: ['A', 'B', 'C'],
          prompts: [],
        ),
      ],
    );

    final viewmodel = _NoNetworkGenerationPageViewmodel();
    await tester.pumpWidget(
      localizedApp(
        Scaffold(
          body: GenerationSettingsView(viewmodel: viewmodel),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(viewmodel.lockToAllCombinations, isTrue);
    final checkbox = tester.widget<CheckboxListTile>(
      find.byKey(const Key('generation-settings-lock-all-combinations')),
    );
    expect(checkbox.value, isTrue);
  });
  testWidgets(
      'oversized full cycle stays exact and does not start a truncated batch',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig = PromptConfig(
        type: 'config',
        selectionMethod: 'all',
        strs: [],
        prompts: [
          PromptConfig(
              selectionMethod: 'single_sequential',
              num: 4000000000,
              strs: ['A1', 'A2'],
              prompts: []),
          PromptConfig(
              selectionMethod: 'single_sequential',
              num: 4000000001,
              strs: ['B1', 'B2'],
              prompts: []),
        ]);
    final viewmodel = _NoNetworkGenerationPageViewmodel();
    addTearDown(viewmodel.dispose);
    viewmodel.setLockToAllCombinations(true);
    await tester.pumpWidget(localizedApp(
        Scaffold(body: GenerationSettingsView(viewmodel: viewmodel))));
    await tester.pumpAndSettle();
    expect(find.textContaining('32000000008000000000'), findsWidgets);
    expect(find.textContaining('exceeds'), findsOneWidget);
    final originalCount = config.settings.generationCount;
    viewmodel.startGeneration();
    expect(config.settings.generationCount, originalCount);
    expect(viewmodel.commandStatus.isGenerationActive.value, isFalse);
    expect(viewmodel.commandList, isEmpty);
  });

  testWidgets(
      'locked count display refreshes from current settings without consuming sequence',
      (tester) async {
    final config = GetIt.I<PayloadConfig>();
    config.rootPromptConfig = PromptConfig(
        selectionMethod: 'single_sequential',
        strs: ['A', 'B', 'C'],
        prompts: []);
    final viewmodel = _NoNetworkGenerationPageViewmodel();
    addTearDown(viewmodel.dispose);
    viewmodel.setLockToAllCombinations(true);
    await tester.pumpWidget(localizedApp(
        Scaffold(body: GenerationSettingsView(viewmodel: viewmodel))));
    await tester.pumpAndSettle();
    config.rootPromptConfig.num = 2;
    config.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Total combinations: 6'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const Key('generation-settings-count')),
            matching: find.text('6')),
        findsOneWidget);
    expect(config.rootPromptConfig.getPrmpts().toPrompt(), 'A');
    expect(config.rootPromptConfig.getPrmpts().toPrompt(), 'A');
  });

  testWidgets(
    'generation settings separate generationCount and interval between random and fixed modes, and hide lock-all-combinations in fixed mode',
    (tester) async {
      final config = GetIt.I<PayloadConfig>();
      config.promptMode = PromptMode.random;
      config.randomProfile.generationCount = 25;
      config.randomProfile.generationIntervalSec = 7;
      config.fixedProfile.generationCount = 3;
      config.fixedProfile.generationIntervalSec = 0;

      final viewmodel = _NoNetworkGenerationPageViewmodel();
      addTearDown(viewmodel.dispose);

      // 1. In random mode: shows random settings and lock-all-combinations checkbox
      await tester.pumpWidget(
        localizedApp(
          Scaffold(body: GenerationSettingsView(viewmodel: viewmodel)),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('generation-settings-lock-all-combinations')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('generation-settings-count')),
          matching: find.text('25'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('generation-settings-interval')),
          matching: find.text('7'),
        ),
        findsOneWidget,
      );

      // 2. Switch to fixed prompt mode
      config.promptMode = PromptMode.fixed;
      await tester.pumpAndSettle();

      // lock-all-combinations MUST be deleted / not rendered in fixed mode
      expect(
        find.byKey(const Key('generation-settings-lock-all-combinations')),
        findsNothing,
      );
      // Fixed mode count and interval are displayed
      expect(
        find.descendant(
          of: find.byKey(const Key('generation-settings-count')),
          matching: find.text('3'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('generation-settings-interval')),
          matching: find.text('0'),
        ),
        findsOneWidget,
      );

      // Edit count in fixed mode
      viewmodel.setGenerationCount('5');
      viewmodel.setGenerationInterval('1');
      await tester.pumpAndSettle();

      expect(config.fixedProfile.generationCount, 5);
      expect(config.fixedProfile.generationIntervalSec, 1);
      // Random profile remains completely unaffected
      expect(config.randomProfile.generationCount, 25);
      expect(config.randomProfile.generationIntervalSec, 7);

      // 3. Switch back to random mode
      config.promptMode = PromptMode.random;
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('generation-settings-lock-all-combinations')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('generation-settings-count')),
          matching: find.text('25'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('generation-settings-interval')),
          matching: find.text('7'),
        ),
        findsOneWidget,
      );
    },
  );
  testWidgets('base and negative sections show root children directly', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final viewmodel = PromptTabViewmodel(
      promptConfig: PromptConfig(
        type: 'config',
        shuffled: false,
        comment: 'Root example',
        strs: [],
        prompts: [
          PromptConfig(comment: 'For output', strs: ['1girl'], prompts: []),
          PromptConfig(
            comment: 'For testing',
            strs: ['test'],
            prompts: [],
            enabled: false,
          ),
        ],
      ),
      negativePromptConfig: PromptConfig(
        shuffled: false,
        comment: 'Negative root',
        strs: ['lowres'],
        prompts: [],
      ),
      characterConfigList: [],
      savedConfigList: [],
      paramConfig: ParamConfig(),
    );

    await tester.pumpWidget(localizedApp(PromptTabView(viewmodel: viewmodel)));
    await tester.pumpAndSettle();

    final baseSection = find.byKey(const Key('base-prompt-section'));
    final negativeSection = find.byKey(const Key('negative-prompt-section'));
    // No extra root row: the root names are gone, the children remain.
    expect(find.text('Root example'), findsNothing);
    expect(find.text('Negative root'), findsNothing);
    expect(
      find.descendant(of: baseSection, matching: find.text('For output')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: baseSection, matching: find.text('For testing')),
      findsOneWidget,
    );
    // Child enable switches and the root's button row stay available.
    final switches = find.descendant(
      of: baseSection,
      matching: find.byType(Switch),
    );
    expect(switches, findsNWidgets(2));
    await tester.tap(switches.last);
    await tester.pump();
    expect(viewmodel.promptConfig.prompts.last.enabled, isTrue);
    expect(
      find.descendant(of: baseSection, matching: find.byIcon(Icons.add)),
      findsOneWidget,
    );
    // The negative string root shows its entries block directly.
    expect(
      find.descendant(
        of: negativeSection,
        matching: find.textContaining('String Values'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: negativeSection, matching: find.text('lowres')),
      findsOneWidget,
    );
    expect(
      find.descendant(
          of: negativeSection, matching: find.byType(ExpansionTile)),
      findsNothing,
    );

    // The root settings moved to the header and follow view model changes.
    final settings = find.byKey(const Key('base-prompt-root-settings'));
    expect(
      find.descendant(
        of: find.descendant(
          of: baseSection,
          matching: find.byKey(const Key('prompt-section-header')),
        ),
        matching: settings,
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: settings, matching: find.textContaining('All')),
      findsOneWidget,
    );
    await tester.tap(settings);
    await tester.pumpAndSettle();
    final editView =
        tester.widget<PromptConfigEditView>(find.byType(PromptConfigEditView));
    expect(editView.viewModel.config, same(viewmodel.promptConfig));
    editView.viewModel.setSelectionMethod('single');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: settings,
        matching: find.textContaining('Single - random'),
      ),
      findsOneWidget,
    );
    expect(viewmodel.promptConfig.selectionMethod, 'single');
    expect(
      find.byKey(const Key('negative-prompt-root-settings')),
      findsOneWidget,
    );
  });

  group(
      'n_samples control, reminder state machine, guards, and responsive AlertDialog',
      () {
    Widget localizedWithConfig({
      required Widget home,
      Locale locale = const Locale('en'),
      Map<String, dynamic>? translations,
      ThemeMode themeMode = ThemeMode.light,
      double textScale = 1.0,
    }) {
      return EasyLocalization(
        key: UniqueKey(),
        supportedLocales: [locale],
        path: 'test',
        assetLoader: _TestAssetLoader(translations ?? testTranslations),
        fallbackLocale: locale,
        startLocale: locale,
        saveLocale: false,
        child: Builder(
          builder: (context) => MaterialApp(
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            theme: ThemeData.light(),
            darkTheme: ThemeData.dark(),
            themeMode: themeMode,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
              ),
              child: child!,
            ),
            home: home,
          ),
        ),
      );
    }

    Future<void> openInputDialog(WidgetTester tester) async {
      final editBtn = find.descendant(
        of: find.byKey(const Key('generation-settings-n-samples')),
        matching: find.byIcon(Icons.edit_outlined),
      );
      await tester.ensureVisible(editBtn);
      await tester.tap(editBtn);
      await tester.pumpAndSettle();
    }

    testWidgets(
        'M-01 & flushbar: SliderListTile strictIntegerInput rejects invalid input and showWarningBar wraps cleanly at 360px',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      var current = 2.0;
      var changeEndCount = 0;
      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  StatefulBuilder(
                    builder: (context, setState) => SliderListTile(
                      key: const Key('strict-tile'),
                      inputKey: const Key('strict-input'),
                      title: 'Strict: ${current.round()}',
                      sliderValue: current,
                      min: 1,
                      max: 8,
                      divisions: 7,
                      inputDecimalPlaces: 0,
                      strictIntegerInput: true,
                      onChanged: (v) => setState(() => current = v),
                      onChangeEnd: (_) => changeEndCount++,
                    ),
                  ),
                  ElevatedButton(
                    onPressed: () => showWarningBar(
                      context,
                      'This is a deliberately very long warning bar message that must wrap cleanly across multiple lines on narrow 360px mobile screens without overflowing.',
                    ),
                    child: const Text('Warn'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Warn'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      ScaffoldMessenger.of(tester.element(find.byKey(const Key('strict-tile'))))
          .clearSnackBars();
      await tester.pumpAndSettle();

      await tester.tap(find.descendant(
        of: find.byKey(const Key('strict-tile')),
        matching: find.byIcon(Icons.edit_outlined),
      ));
      await tester.pumpAndSettle();

      for (final invalid in [
        '0',
        '9',
        '-1',
        '1.5',
        '1,5',
        '1e0',
        '1E0',
        '',
        'abc',
        '9999999999999999999999',
      ]) {
        await tester.enterText(find.byKey(const Key('strict-input')), invalid);
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('strict-input')), findsOneWidget,
            reason: 'Dialog stays open on invalid "$invalid"');
        expect(current, 2.0, reason: 'Unchanged on invalid "$invalid"');
      }

      // Cancel preserves existing value
      await tester.enterText(find.byKey(const Key('strict-input')), '5');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('strict-input')), findsNothing);
      expect(current, 2.0);

      // Reopen and submit valid '8' via Enter (onSubmitted)
      await tester.tap(find.descendant(
        of: find.byKey(const Key('strict-tile')),
        matching: find.byIcon(Icons.edit_outlined),
      ));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('strict-input')), '8');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('strict-input')), findsNothing);
      expect(current, 8.0);
      expect(changeEndCount, 0);
    });

    testWidgets(
        'M-03, M-04, AC-02, AC-06: 12-case notice state machine, scheme isolation, BigInt math, and oversized cycle',
        (tester) async {
      final config = GetIt.I<PayloadConfig>();
      config.createPromptSchemeFromCurrent('B', activate: false);
      config.promptSchemes[0].profile.generationCount = 12;
      config.promptSchemes[0].profile.paramConfig.nSamples = 1;
      config.promptSchemes[1].profile.generationCount = 4;
      config.promptSchemes[1].profile.paramConfig.nSamples = 1;

      final vm = _NoNetworkGenerationPageViewmodel();
      addTearDown(vm.dispose);

      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(body: GenerationSettingsView(viewmodel: vm)),
        ),
      );
      await tester.pumpAndSettle();

      // Case 1: Initial open with nSamples=1 -> no notice
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing);

      // Case 6: Re-submit 1 -> 1 does NOT create restored-single banner
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '1');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing);

      // Case 7: Invalid input or cancel leaves state untouched
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '1.5');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('n-samples-input')), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(vm.nSamples, 1);
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing);

      // Case 3: User input 1 -> 3 shows multi-image warning with 12 × 3 = 36
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '3');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(vm.nSamples, 3);
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget);
      expect(find.textContaining('12 × 3 = 36'), findsOneWidget);
      expect(
          find.textContaining('Opus-free single images typically cost 0 Anlas'),
          findsOneWidget);
      expect(
          find.textContaining('add-ons still bill per image'), findsOneWidget);

      // Case 4: User input 3 -> 4 updates notice count without stacking
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '4');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget);
      expect(find.textContaining('12 × 4 = 48'), findsOneWidget);

      // Case 5: User actively switches 4 -> 1 -> restored-to-1 confirmation with conditional Opus wording
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '1');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(vm.nSamples, 1);
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget);
      expect(find.textContaining('Single-image mode restored (1 per prompt)'),
          findsOneWidget);
      expect(
          find.textContaining(
              'subscription, model, remaining Opus quota, dimensions, steps, and add-ons'),
          findsOneWidget);

      // Case 9 & AC-02: Switching to Scheme B (which has nSamples=1) clears Scheme A's restored banner
      config.selectPromptScheme(1);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing);
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '2');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.textContaining('4 × 2 = 8'), findsOneWidget);

      // Switching back to Scheme A preserves Scheme A's nSamples=1 without stale confirmation
      config.selectPromptScheme(0);
      await tester.pumpAndSettle();
      expect(vm.nSamples, 1);
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing);
      // Switching back to Scheme B preserves Scheme B's nSamples=2 and shows warning
      config.selectPromptScheme(1);
      await tester.pumpAndSettle();
      expect(vm.nSamples, 2);
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget);
      expect(find.textContaining('4 × 2 = 8'), findsOneWidget);

      // Case 8: External / Agent change 2 -> 1 clears warning without fabricating restored-to-1 banner
      config.paramConfig.nSamples = 1;
      config.notifyExternalChange();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing);

      // Case 2 & Case 12: Close & reopen with nSamples=5 -> warning shows immediately;
      // close & reopen after 5 -> 1 -> restored banner is NOT retained across reopen.
      config.paramConfig.nSamples = 5;
      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(
            key: UniqueKey(),
            body: GenerationSettingsView(viewmodel: vm),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget);
      expect(find.textContaining('4 × 5 = 20'), findsOneWidget);

      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '1');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Single-image mode restored (1 per prompt)'),
          findsOneWidget);

      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(
            key: UniqueKey(),
            body: GenerationSettingsView(viewmodel: vm),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing);

      // Unlimited count (0 -> ∞)
      config.generationCount = 0;
      config.paramConfig.nSamples = 3;
      config.notifyExternalChange();
      await tester.pumpAndSettle();
      expect(
          find.textContaining(
              'Continuously generates 3 images per prompt group'),
          findsOneWidget);

      // AC-06: Oversized cycle with finite leftover generationCount=12 shows cannot-start, NOT 12 × 3 = 36
      config.generationCount = 12;
      config.rootPromptConfig = PromptConfig(
        type: 'config',
        selectionMethod: 'all',
        strs: [],
        prompts: [
          PromptConfig(
            selectionMethod: 'single_sequential',
            num: 4000000000,
            strs: ['A1', 'A2'],
            prompts: [],
          ),
          PromptConfig(
            selectionMethod: 'single_sequential',
            num: 4000000001,
            strs: ['B1', 'B2'],
            prompts: [],
          ),
        ],
      );
      config.lockToAllCombinations = true;
      config.notifyExternalChange();
      await tester.pumpAndSettle();
      expect(
          find.textContaining(
              'locked combination cycle is above the supported task counter limit'),
          findsOneWidget);
      expect(find.textContaining('12 × 3 = 36'), findsNothing);

      // Unlocking returns to finite 12 × 3 = 36
      config.lockToAllCombinations = false;
      config.notifyExternalChange();
      await tester.pumpAndSettle();
      expect(find.textContaining('12 × 3 = 36'), findsOneWidget);

      // Large finite BigInt cycle (2 * 2147483647 = 4294967294; 4294967294 × 8 = 34359738352)
      config.rootPromptConfig = PromptConfig(
        selectionMethod: 'single_sequential',
        num: 2147483647,
        strs: ['A', 'B'],
        prompts: [],
      );
      config.lockToAllCombinations = true;
      config.paramConfig.nSamples = 8;
      config.notifyExternalChange();
      await tester.pumpAndSettle();
      expect(
          find.textContaining('4294967294 × 8 = 34359738352'), findsOneWidget);
    });

    testWidgets(
        'M-09 & Case 10-11: batch tools lock UI n_samples to 1 with explicit Enhance/Director/bg-removal subtitles and restore profile nSamples',
        (tester) async {
      final config = GetIt.I<PayloadConfig>();
      config.randomProfile.paramConfig.nSamples = 6;
      final vm = _NoNetworkGenerationPageViewmodel();
      addTearDown(vm.dispose);

      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(body: GenerationSettingsView(viewmodel: vm)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Images per prompt: 6'), findsOneWidget);
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget);

      // Enhance active
      const enhancePlan = I2iRequestPlan(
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
      config.activateBatchTool(BatchToolSnapshot.enhance(
        enhanceBatch: const I2iRequestBatch(
          plans: [enhancePlan],
          serial: true,
          summary: 'Enhance',
        ),
        parameters: config.randomProfile.paramConfig,
        upscale: false,
        outputWidth: 832,
        outputHeight: 1216,
      ));
      await tester.pumpAndSettle();
      expect(find.text('Images per prompt: 1'), findsOneWidget);
      expect(find.textContaining('Fixed to 1 image per prompt in Enhance mode'),
          findsOneWidget);
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing);
      final enhanceSlider = tester.widget<Slider>(find.descendant(
        of: find.byKey(const Key('generation-settings-n-samples')),
        matching: find.byType(Slider),
      ));
      expect(enhanceSlider.onChanged, isNull);

      // Director Tools Remove Background active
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
      await tester.pumpAndSettle();
      expect(find.text('Images per prompt: 1'), findsOneWidget);
      expect(find.textContaining('Remove Background returns 3 variant images'),
          findsOneWidget);

      // Deactivate batch tool -> restores profile's 6 and warning notice
      config.deactivateBatchTool();
      await tester.pumpAndSettle();
      expect(config.paramConfig.nSamples, 6);
      expect(find.text('Images per prompt: 6'), findsOneWidget);
      expect(find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget);
    });

    testWidgets(
        'AC-03 & AC-04: dialog commit guard blocks same-name scheme, UUID reload, random->schemeFixed, schemeFixed->importedFixed, and busy transition',
        (tester) async {
      final store = _TestRecordingSaveConfigService()..currentUuid = 'uuid-1';
      GetIt.I.registerSingleton<ConfigService>(store);
      final config = GetIt.I<PayloadConfig>();
      config.createPromptSchemeFromCurrent('B', activate: false);
      final vm = _NoNetworkGenerationPageViewmodel();
      addTearDown(vm.dispose);

      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(body: GenerationSettingsView(viewmodel: vm)),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Same-name scheme replacement while dialog is open
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '5');
      final firstName = config.promptSchemes[0].name;
      config.createPromptSchemeFromCurrent('Temp', activate: false);
      config.selectPromptScheme(2);
      config.deletePromptScheme(0);
      config.renamePromptScheme(1, firstName);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(config.paramConfig.nSamples, 1);
      expect(find.textContaining('changed before confirming'), findsOneWidget);
      ScaffoldMessenger.of(tester.element(find.byType(GenerationSettingsView)))
          .clearSnackBars();
      await tester.pumpAndSettle();

      // 2. Same-UUID loadJson reload while dialog is open
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '6');
      config.loadJson(config.toJson());
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(config.paramConfig.nSamples, 1);

      // 3. random -> schemeFixed while dialog is open
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '6');
      config.setPromptSchemeMode(
          config.currentPromptSchemeIndex, PromptMode.fixed);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(config.paramConfig.nSamples, 1);

      // 4. schemeFixed -> importedFixed while dialog is open
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '7');
      config.activateImportedFixedProfile();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(config.paramConfig.nSamples, 1);

      // 5. UUID switch while dialog is open
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '7');
      store.currentUuid = 'uuid-2';
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(config.paramConfig.nSamples, 1);

      // 6. Generation becomes busy while dialog is open + slider disables live
      final status = GetIt.I<CommandStatus>();
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '7');
      status.isGenerationActive.value = true;
      await tester.pump();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(config.paramConfig.nSamples, 1);
      final sliderWhenBusy = tester.widget<Slider>(find.descendant(
        of: find.byKey(const Key('generation-settings-n-samples')),
        matching: find.byType(Slider),
      ));
      expect(sliderWhenBusy.onChanged, isNull);
      status.isGenerationActive.value = false;
      await tester.pump();
    });

    testWidgets(
        'AC-05 & L-05: slider drag saves once on onChangeEnd, surfaces save failure, and updates Generate FAB + Vibe + Precise Reference live',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = _TestRecordingSaveConfigService()..currentUuid = 'uuid-a';
      GetIt.I.registerSingleton<ConfigService>(store);
      final config = GetIt.I<PayloadConfig>();
      config.paramConfig
        ..model = 'nai-diffusion-4-5-full'
        ..sizes = const [GenerationSize(width: 832, height: 1216)]
        ..steps = 28;
      config.settings
        ..subscriptionStatusKnown = true
        ..subscriptionActive = true
        ..subscriptionTier = 3;
      config.vibeConfigListV4.addAll(List.generate(
        5,
        (i) => VibeConfigV4(
          fileName: 'v$i.naiv4vibe',
          vibeB64: 'b$i',
          referenceStrength: 0.5,
        ),
      ));
      config.setVibeEnabled(true);
      final dummyPng =
          Uint8List.fromList(img.encodePng(img.Image(width: 16, height: 16)));
      config.preciseReferenceConfigList.add(
        PreciseReferenceConfig(
            imageB64: base64Encode(dummyPng), fileName: 'r.png'),
      );

      final genVm = _NoNetworkGenerationPageViewmodel();
      final vibeVm = VibeConfigV4ListViewmodel();
      final prVm = PreciseReferenceListViewmodel();
      addTearDown(() {
        genVm.dispose();
        vibeVm.dispose();
        prVm.dispose();
      });

      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(
            body: Row(
              children: [
                Expanded(child: GenerationPageView(viewmodel: genVm)),
                Expanded(child: VibeConfigV4ListView(viewmodel: vibeVm)),
                Expanded(
                  child: SingleChildScrollView(
                    child: PreciseReferenceListView(viewmodel: prVm),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open real settings dialog
      await tester.tap(find.byKey(const Key('generation-settings-fab')));
      await tester.pumpAndSettle();

      final sliderFinder = find.descendant(
        of: find.byKey(const Key('generation-settings-n-samples')),
        matching: find.byType(Slider),
      );
      final sliderBox = tester.getRect(sliderFinder);
      final gesture = await tester.startGesture(
        Offset(sliderBox.left + 20, sliderBox.center.dy),
      );
      // Drag all the way right (8) then back toward 3 without releasing -> 0 saves so far!
      await gesture.moveTo(Offset(sliderBox.right - 20, sliderBox.center.dy));
      await tester.pump();
      expect(genVm.nSamples, 8);
      expect(store.saves, isEmpty);
      expect(find.textContaining('2 extra Anlas'), findsNothing);
      expect(find.textContaining('16 extra Anlas'), findsOneWidget);

      await gesture.moveTo(Offset(
        sliderBox.left + 24.0 + (sliderBox.width - 48.0) * (2.0 / 7.0),
        sliderBox.center.dy,
      ));
      await tester.pump();
      expect(store.saves, isEmpty);

      // Release -> saves ONCE!
      await gesture.up();
      await tester.pumpAndSettle();
      expect(store.saves, hasLength(1));
      final persistedNSamples = genVm.nSamples;
      expect(persistedNSamples, 3);
      expect(
        (store.saves.single['param_config'] as Map)['n_samples'],
        persistedNSamples,
      );

      // Verify Vibe + Precise Reference + Generate FAB all reflect the updated nSamples
      expect(
        find.textContaining(
            '5 Vibes × $persistedNSamples image(s): ${2 * persistedNSamples} extra Anlas'),
        findsOneWidget,
      );
      // Switch to PR enabled -> PR cost notice updates too
      prVm.setFeatureEnabled(true);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
            '1 reference(s) × $persistedNSamples image(s): ${5 * persistedNSamples} extra Anlas'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FloatingActionButton>(
                find.byKey(const Key('generation-toggle-fab')))
            .tooltip,
        'Estimated cost: ${genVm.nextCostEstimate.value!.anlas} Anlas',
      );

      // Save error surfaces snackbar feedback and restores previous persisted nSamples
      store.failNext = true;
      await openInputDialog(tester);
      await tester.enterText(find.byKey(const Key('n-samples-input')), '2');
      await tester.tap(find.text('Confirm').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not save images per prompt'),
          findsOneWidget);
      expect(genVm.nSamples, persistedNSamples);
    });

    testWidgets(
        'AC-17 & L-01: real AlertDialog renders with zero overflow across 360px, landscape, desktop, 1.25x scale, zh-CN/en, light/dark, and auto-scrolls notice on dialog commit',
        (tester) async {
      final scenarios = <({
        String name,
        Size size,
        Locale locale,
        Map<String, dynamic> translations,
        ThemeMode themeMode,
        double textScale,
      })>[
        (
          name: 'mobile-360-en-light-1.25x',
          size: const Size(360, 640),
          locale: const Locale('en'),
          translations: testTranslations,
          themeMode: ThemeMode.light,
          textScale: 1.25,
        ),
        (
          name: 'landscape-zh-dark-1.25x',
          size: const Size(640, 360),
          locale: const Locale('zh', 'CN'),
          translations: zhTestTranslations,
          themeMode: ThemeMode.dark,
          textScale: 1.25,
        ),
        (
          name: 'desktop-en-dark',
          size: const Size(1280, 800),
          locale: const Locale('en'),
          translations: testTranslations,
          themeMode: ThemeMode.dark,
          textScale: 1.0,
        ),
      ];

      for (final s in scenarios) {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(s.size);
        final config = GetIt.I<PayloadConfig>();
        config.paramConfig.nSamples = 1;
        config.generationCount = 5;
        final vm = _NoNetworkGenerationPageViewmodel();

        await tester.pumpWidget(
          localizedWithConfig(
            locale: s.locale,
            translations: s.translations,
            themeMode: s.themeMode,
            textScale: s.textScale,
            home: GenerationPageView(viewmodel: vm),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('generation-settings-fab')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '${s.name} open');

        await openInputDialog(tester);
        await tester.enterText(find.byKey(const Key('n-samples-input')), '4');
        await tester.tap(find.text(s.translations['confirm'] as String).last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '${s.name} commit');

        final noticeFinder =
            find.byKey(const Key('generation-settings-n-samples-notice'));
        expect(noticeFinder, findsOneWidget, reason: s.name);

        // Verify the notice card is scrolled into the AlertDialog scrollable viewport.
        final scrollFinder = find.descendant(
          of: find.byType(GenerationSettingsView),
          matching: find.byType(SingleChildScrollView),
        );
        final scrollRect = tester.getRect(scrollFinder);
        final noticeRect = tester.getRect(noticeFinder);
        expect(noticeRect.top, greaterThanOrEqualTo(scrollRect.top - 1.0),
            reason: '${s.name} notice top visible inside AlertDialog');
        expect(noticeRect.top, lessThan(scrollRect.bottom),
            reason: '${s.name} notice starts inside AlertDialog viewport');
        if (noticeRect.height <= scrollRect.height) {
          expect(noticeRect.bottom, lessThanOrEqualTo(scrollRect.bottom + 1.0),
              reason: '${s.name} notice bottom visible inside AlertDialog');
          if (s.locale.languageCode == 'en') {
            final costNoteRect = tester.getRect(find.textContaining(
                'Opus-free single images typically cost 0 Anlas'));
            expect(
                costNoteRect.bottom, lessThanOrEqualTo(scrollRect.bottom + 1.0),
                reason: '${s.name} Opus cost note visible inside scrollRect');
          }
        }

        await tester.tap(find.text(s.translations['confirm'] as String).last);
        await tester.pumpAndSettle();
        vm.dispose();
      }
    });

    testWidgets(
        'M-04, H-03 & M-06: split-inpaint shows composite count, drag dispose rolls back nSamples, and bottom-edge edit scrolls notice into view',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 420));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const splitBatch = I2iRequestBatch(
        plans: [
          I2iRequestPlan(
            imageB64: 'a',
            maskB64: 'm1',
            width: 1024,
            height: 1024,
            strength: 0.7,
            noise: 0.0,
            addOriginalImage: false,
            composite: null,
            summary: 't1',
          ),
          I2iRequestPlan(
            imageB64: 'b',
            maskB64: 'm2',
            width: 1024,
            height: 1024,
            strength: 0.7,
            noise: 0.0,
            addOriginalImage: false,
            composite: null,
            summary: 't2',
          ),
        ],
        serial: false,
        summary: 'split',
      );
      final config = GetIt.I<PayloadConfig>();
      config
        ..generationCount = 5
        ..paramConfig.nSamples = 4;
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

      final splitCompleter = Completer<I2iRequestBatch?>();
      final vm = GenerationPageViewmodel(
        prepareI2iBatch: ({
          required config,
          required targetWidth,
          required targetHeight,
          required transparentBackground,
        }) =>
            splitCompleter.future,
      );
      addTearDown(vm.dispose);

      // M-04: pending split-inpaint check shows honest uncertainty instead of definitive multiplication
      config.paramConfig.nSamples = 4;
      config.notifyExternalChange();
      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(body: GenerationSettingsView(viewmodel: vm)),
        ),
      );
      await tester.pump();
      expect(
        find.textContaining(
            'Checking whether this Inpaint mask splits into tiles'),
        findsOneWidget,
      );
      expect(find.text('Generates 5 × 4 = 20 images total.'), findsNothing);

      // M-04: once resolved, shows composite count (5), NOT 5 × 4 = 20
      splitCompleter.complete(splitBatch);
      await vm.ensureI2iCostEstimateReady();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('produces 5 composite image(s) total'),
        findsOneWidget,
      );
      expect(find.textContaining('5 × 4 = 20'), findsNothing);

      // M-06: shrink viewport height so editBtn sits strictly in the bottom 35% of scrollRect
      // WITHOUT calling ensureVisible beforehand -> commit increases scroll offset so notice bottom stays visible
      config.setI2iEnabled(false);
      config.paramConfig.nSamples = 1;
      config.notifyExternalChange();
      await tester.binding.setSurfaceSize(const Size(420, 290));
      await tester.pumpAndSettle();
      final editBtnFinder = find.descendant(
        of: find.byKey(const Key('generation-settings-n-samples')),
        matching: find.byIcon(Icons.edit_outlined),
      );
      final scrollable = Scrollable.of(
        tester.element(find.byKey(const Key('generation-settings-n-samples'))),
      ).position;
      final btnBoxBefore = tester.getRect(editBtnFinder);
      final viewportBoxBefore =
          tester.getRect(find.byType(SingleChildScrollView));
      final targetBtnCenterY =
          viewportBoxBefore.top + viewportBoxBefore.height * 0.80;
      final desiredDelta = btnBoxBefore.center.dy - targetBtnCenterY;
      scrollable.jumpTo(
        (scrollable.pixels + desiredDelta)
            .clamp(0.0, scrollable.maxScrollExtent),
      );
      await tester.pumpAndSettle();
      final initialScrollRect =
          tester.getRect(find.byType(SingleChildScrollView));
      final initialBtnRect = tester.getRect(editBtnFinder);
      expect(
        initialBtnRect.top,
        greaterThanOrEqualTo(
            initialScrollRect.top + initialScrollRect.height * 0.65),
      );
      expect(
          initialBtnRect.bottom, lessThanOrEqualTo(initialScrollRect.bottom));
      final scrollPosBefore = Scrollable.of(
        tester.element(find.byKey(const Key('generation-settings-n-samples'))),
      ).position.pixels;
      await tester.tap(editBtnFinder);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('n-samples-input')), '4');
      await tester.tap(find.text('Confirm').last);
      await tester.pumpAndSettle();
      final scrollPosAfter = Scrollable.of(
        tester.element(find.byKey(const Key('generation-settings-n-samples'))),
      ).position.pixels;
      expect(scrollPosAfter, greaterThan(scrollPosBefore));
      final scrollRect = tester.getRect(find.byType(SingleChildScrollView));
      final noticeRect = tester.getRect(
          find.byKey(const Key('generation-settings-n-samples-notice')));
      expect(noticeRect.top, greaterThanOrEqualTo(scrollRect.top - 1.0));
      expect(noticeRect.bottom, lessThanOrEqualTo(scrollRect.bottom + 1.0));

      // H-03: drag mid-way and unmount dialog -> drag state clears and rolls back to persisted 4
      final sliderFinder = find.descendant(
        of: find.byKey(const Key('generation-settings-n-samples')),
        matching: find.byType(Slider),
      );
      await tester.ensureVisible(sliderFinder);
      await tester.pumpAndSettle();
      final sliderBox = tester.getRect(sliderFinder);
      final drag = await tester.startGesture(sliderBox.center);
      await drag.moveTo(Offset(sliderBox.right - 12, sliderBox.center.dy));
      await tester.pump();
      expect(vm.isDraggingNSamples, isTrue);
      expect(vm.nSamples, isNot(4));
      await tester.pumpWidget(const SizedBox.shrink());
      await drag.cancel();
      await tester.pump();
      expect(vm.isDraggingNSamples, isFalse);
      expect(vm.nSamples, 4);
    });

    testWidgets(
        'HIGH-02: mid-drag config switch and VM replacement cancel stale gesture so moving/releasing pointer never mutates or saves new target',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(600, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = _TestRecordingSaveConfigService()..currentUuid = 'uuid-a';
      GetIt.I.registerSingleton<ConfigService>(store);
      final config = GetIt.I<PayloadConfig>();
      config.paramConfig.nSamples = 2;
      config.createPromptSchemeFromCurrent('B', activate: false);
      config.selectPromptScheme(1);
      config.paramConfig.nSamples = 1;
      config.selectPromptScheme(0);
      expect(config.paramConfig.nSamples, 2);

      final vm = _NoNetworkGenerationPageViewmodel();
      addTearDown(vm.dispose);
      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(body: GenerationSettingsView(viewmodel: vm)),
        ),
      );
      await tester.pumpAndSettle();

      final sliderFinder = find.descendant(
        of: find.byKey(const Key('generation-settings-n-samples')),
        matching: find.byType(Slider),
      );
      final sliderBox = tester.getRect(sliderFinder);
      final gesture = await tester.startGesture(sliderBox.center);
      await gesture.moveTo(Offset(sliderBox.right - 12, sliderBox.center.dy));
      await tester.pump();
      expect(vm.isDraggingNSamples, isTrue);
      expect(config.paramConfig.nSamples, 8);

      // Switch to scheme B mid-drag!
      config.selectPromptScheme(1);
      await tester.pump();
      expect(vm.isDraggingNSamples, isFalse);
      expect(config.promptSchemes[0].profile.paramConfig.nSamples, 2);
      expect(config.paramConfig.nSamples, 1);

      // Continue moving pointer AND lift finger -> scheme B MUST stay 1 and ZERO saves!
      await gesture.moveTo(Offset(sliderBox.right - 20, sliderBox.center.dy));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(config.promptSchemes[0].profile.paramConfig.nSamples, 2);
      expect(config.paramConfig.nSamples, 1);
      expect(store.saves, isEmpty);
      expect(vm.isDraggingNSamples, isFalse);
      expect(vm.isSavingNSamples, isFalse);

      // Also verify didUpdateWidget replacing VM mid-drag cancels oldVm drag cleanly.
      final vm2 = _NoNetworkGenerationPageViewmodel();
      addTearDown(vm2.dispose);
      final drag2 = await tester.startGesture(sliderBox.center);
      await drag2.moveTo(Offset(sliderBox.right - 12, sliderBox.center.dy));
      await tester.pump();
      expect(vm.isDraggingNSamples, isTrue);
      await tester.pumpWidget(
        localizedWithConfig(
          home: Scaffold(body: GenerationSettingsView(viewmodel: vm2)),
        ),
      );
      await tester.pump();
      expect(vm.isDraggingNSamples, isFalse);
      expect(config.paramConfig.nSamples, 1);
      await drag2.moveTo(Offset(sliderBox.right - 20, sliderBox.center.dy));
      await tester.pump();
      await drag2.up();
      await tester.pumpAndSettle();
      expect(vm2.isDraggingNSamples, isFalse);
      expect(vm2.isSavingNSamples, isFalse);
      expect(config.paramConfig.nSamples, 1);
      expect(store.saves, isEmpty);
    });

    testWidgets(
        'GenerationSettingsView dialog keeps stable width across n_samples 1 -> 2 -> 1 on desktop and 360px mobile without overflow',
        (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = _TestRecordingSaveConfigService()..currentUuid = 'uuid-dlg';
      GetIt.I.registerSingleton<ConfigService>(store);
      final config = GetIt.I<PayloadConfig>()..generationCount = 12;
      config.paramConfig.nSamples = 1;
      final vm = _NoNetworkGenerationPageViewmodel();
      addTearDown(vm.dispose);

      double settingsDialogWidth() => tester
          .getSize(
            find
                .ancestor(
                  of: find.byType(GenerationSettingsView),
                  matching: find.byType(Material),
                )
                .first,
          )
          .width;

      Future<void> setNSamplesViaDialog(String value) async {
        await openInputDialog(tester);
        await tester.enterText(
          find.byKey(const Key('n-samples-input')),
          value,
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }

      Future<void> verifyForSize(Size size, {required bool desktop}) async {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          localizedWithConfig(
            locale: const Locale('zh', 'CN'),
            translations: zhTestTranslations,
            home: GenerationPageView(viewmodel: vm),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('generation-settings-fab')));
        await tester.pumpAndSettle();

        final widthAt1 = settingsDialogWidth();
        expect(
          find.byKey(const Key('generation-settings-n-samples-notice')),
          findsNothing,
        );
        if (desktop) {
          expect(widthAt1, inInclusiveRange(440.0, 480.0));
          expect(find.textContaining('每组出图数'), findsOneWidget);
        } else {
          expect(widthAt1, lessThanOrEqualTo(size.width));
        }

        await setNSamplesViaDialog('2');
        expect(config.paramConfig.nSamples, 2);
        expect(
          find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget,
        );
        expect(settingsDialogWidth(), widthAt1);

        await setNSamplesViaDialog('1');
        expect(config.paramConfig.nSamples, 1);
        expect(
          find.byKey(const Key('generation-settings-n-samples-notice')),
          findsOneWidget,
        );
        expect(
          find.text(
            zhTestTranslations['n_samples_restored_single_title'] as String,
          ),
          findsOneWidget,
        );
        expect(settingsDialogWidth(), widthAt1);
        expect(tester.takeException(), isNull);

        Navigator.of(
          tester.element(find.byType(GenerationSettingsView)),
        ).pop();
        await tester.pumpAndSettle();
      }

      await verifyForSize(const Size(1280, 900), desktop: true);
      await verifyForSize(const Size(360, 800), desktop: false);
    });
  });
}

class _TestRecordingSaveConfigService extends ConfigService {
  final List<Map<String, dynamic>> saves = [];
  bool failNext = false;

  @override
  Future<void> saveConfig(Map<String, dynamic> jsonData) async {
    await Future<void>.delayed(Duration.zero);
    if (failNext) {
      failNext = false;
      throw StateError('simulated write failure');
    }
    saves.add(jsonData);
  }
}
