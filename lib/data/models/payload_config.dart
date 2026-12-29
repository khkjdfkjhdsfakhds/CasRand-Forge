import 'dart:math';

import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';

import 'package:flutter/foundation.dart';
import 'package:nai_casrand/core/constants/defaults.dart';
import 'package:nai_casrand/core/constants/parameters.dart';
import 'package:nai_casrand/data/models/api_token_config.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/director_tool_config.dart';
import 'package:nai_casrand/data/models/enhance_config.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/generation_size.dart';
import 'package:nai_casrand/data/models/i2i_config.dart';
import 'package:nai_casrand/data/models/image_import_capabilities.dart';
import 'package:nai_casrand/data/models/metadata_import_options.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/models/vibe_config.dart';
import 'package:nai_casrand/data/models/vibe_config_v4.dart';
import 'package:nai_casrand/data/use_cases/autocrop_planner.dart'
    show defaultContextPx;
import 'package:nai_casrand/data/use_cases/i2i_request_size.dart';
import 'package:nai_casrand/data/use_cases/novelai_text_rendering.dart';

export 'package:nai_casrand/data/models/generation_profile.dart'
    show PromptMode;

class PayloadResult {
  final String comment;
  final Map<String, dynamic> payload;

  const PayloadResult({required this.comment, required this.payload});
}

I2iSizeMode _i2iSizeModeFromJson(dynamic value) {
  return I2iSizeMode.values.firstWhere(
    (mode) => mode.name == value,
    orElse: () => I2iSizeMode.automatic,
  );
}

/// The three mutually-exclusive generation targets a configuration can run.
enum GenerationTarget { schemeRandom, schemeFixed, importedFixed }

class _ParsedPayloadDocument {
  final Settings settings;
  final List<PromptScheme> promptSchemes;
  final int currentSchemeIndex;
  final GenerationProfile fixedProfile;
  final bool usingImportedFixed;
  final GenerationSize i2iRequestSize;
  final I2iSizeMode i2iSizeMode;
  final int i2iContextPx;
  final bool i2iUseRandomSeed;

  const _ParsedPayloadDocument({
    required this.settings,
    required this.promptSchemes,
    required this.currentSchemeIndex,
    required this.fixedProfile,
    required this.usingImportedFixed,
    required this.i2iRequestSize,
    required this.i2iSizeMode,
    required this.i2iContextPx,
    required this.i2iUseRandomSeed,
  });
}

const Map<int, String> xMapping = {
  0: 'X',
  1: 'A',
  2: 'B',
  3: 'C',
  4: 'D',
  5: 'E',
};

const Map<int, double> doubleMapping = {
  0: 0.0,
  1: 0.1,
  2: 0.3,
  3: 0.5,
  4: 0.7,
  5: 0.9,
};

class PayloadConfig extends ChangeNotifier {
  List<PromptScheme> _promptSchemes;
  int _currentPromptSchemeIndex;
  GenerationProfile fixedProfile;

  /// The random profile that generates: the current prompt scheme's.
  GenerationProfile get randomProfile => currentPromptScheme.profile;
  set randomProfile(GenerationProfile value) {
    value.savedPromptConfigList = randomProfile.savedPromptConfigList;
    currentPromptScheme.profile = value;
  }

  List<PromptScheme> get promptSchemes => List.unmodifiable(_promptSchemes);
  int get currentPromptSchemeIndex => _currentPromptSchemeIndex;
  PromptScheme get currentPromptScheme =>
      _promptSchemes[_currentPromptSchemeIndex];

  /// Saved configs are referenced by name from any scheme, so every scheme
  /// holds this one list instance.
  void _shareSavedConfigsAcrossSchemes(List<PromptConfig> savedConfigs) {
    for (final scheme in _promptSchemes) {
      scheme.profile.savedPromptConfigList = savedConfigs;
    }
  }

  PromptSchemeNameError? validatePromptSchemeName(
    String name, {
    int? ignoreIndex,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return PromptSchemeNameError.empty;
    for (final (index, scheme) in _promptSchemes.indexed) {
      if (index != ignoreIndex && scheme.name == trimmed) {
        return PromptSchemeNameError.duplicate;
      }
    }
    return null;
  }

  /// The first numbered name after the existing schemes that is still free.
  String nextPromptSchemeName([
    String Function(int number) format = defaultPromptSchemeName,
  ]) {
    var number = _promptSchemes.length + 1;
    while (validatePromptSchemeName(format(number)) != null) {
      number++;
    }
    return format(number);
  }

  void selectPromptScheme(int index) {
    RangeError.checkValidIndex(index, _promptSchemes);
    if (!_usingImportedFixedProfile && index == _currentPromptSchemeIndex) {
      return;
    }
    _usingImportedFixedProfile = false;
    _currentPromptSchemeIndex = index;
    _syncSettingsWithActiveProfile();
    notifyListeners();
  }

  void setPromptSchemeMode(int index, PromptMode mode) {
    RangeError.checkValidIndex(index, _promptSchemes);
    if (_promptSchemes[index].mode == mode) return;
    _promptSchemes[index].mode = mode;
    if (!_usingImportedFixedProfile && index == _currentPromptSchemeIndex) {
      _syncSettingsWithActiveProfile();
    }
    notifyListeners();
  }

  void activateImportedFixedProfile() {
    if (_usingImportedFixedProfile) return;
    _usingImportedFixedProfile = true;
    _syncSettingsWithActiveProfile();
    notifyListeners();
  }

  /// Appends a copy of the current scheme (both random and fixed sides, and
  /// its mode). [activate] makes the copy current.
  void createPromptSchemeFromCurrent(String name, {bool activate = true}) {
    _requireValidPromptSchemeName(name);
    final source = currentPromptScheme;
    final savedConfigs = sharedSavedPromptConfigList;
    final randomCopy = GenerationProfile.fromJson(
      source.profile.toJson(includeSaved: false),
    )..savedPromptConfigList = savedConfigs;
    final fixedCopy = GenerationProfile.fromJson(
      source.fixedProfile.toJson(includeSaved: false),
    )..savedPromptConfigList = [];
    _appendScheme(
      PromptScheme(
        name: name.trim(),
        mode: source.mode,
        profile: randomCopy,
        fixedProfile: fixedCopy,
      ),
      activate: activate,
    );
  }

  /// Creates a fixed-mode user scheme from the independent imported fixed
  /// area plus a clean default random profile sharing templates.
  void saveImportedFixedAsScheme(String name, {bool activate = false}) {
    _requireValidPromptSchemeName(name);
    final fixedCopy = GenerationProfile.fromJson(
      fixedProfile.toJson(includeSaved: false),
    )..savedPromptConfigList = [];
    final directNegative = fixedProfile.paramConfig.negativePrompt;
    final randomCopy = GenerationProfile(
      rootPromptConfig: PromptConfig(
        selectionMethod: 'all',
        shuffled: false,
        comment: '提示词',
        strs: [],
        prompts: [],
      ),
      negativePromptConfig: fixedPromptConfig(
        directNegative.trim().isEmpty ? '' : directNegative,
        negative: true,
      ),
      characterConfigList: [],
      savedPromptConfigList: sharedSavedPromptConfigList,
      paramConfig: ParamConfig.fromJson(fixedProfile.paramConfig.toJson()),
      generationCount: settings.generationCount,
      generationIntervalSec: fixedProfile.generationIntervalSec,
      lockToAllCombinations: false,
    );
    _appendScheme(
      PromptScheme(
        name: name.trim(),
        mode: PromptMode.fixed,
        profile: randomCopy,
        fixedProfile: fixedCopy,
      ),
      activate: activate,
    );
  }

  void _appendScheme(PromptScheme scheme, {required bool activate}) {
    _promptSchemes.add(scheme);
    if (activate) {
      _usingImportedFixedProfile = false;
      _currentPromptSchemeIndex = _promptSchemes.length - 1;
      _syncSettingsWithActiveProfile();
    }
    notifyListeners();
  }

  /// Moves a scheme in the list. The current scheme stays current.
  void movePromptScheme(int from, int to) {
    RangeError.checkValidIndex(from, _promptSchemes);
    RangeError.checkValidIndex(to, _promptSchemes);
    if (from == to) return;
    final current = currentPromptScheme;
    final moved = _promptSchemes.removeAt(from);
    _promptSchemes.insert(to, moved);
    _currentPromptSchemeIndex = _promptSchemes.indexOf(current);
    notifyListeners();
  }

  void renamePromptScheme(int index, String name) {
    RangeError.checkValidIndex(index, _promptSchemes);
    _requireValidPromptSchemeName(name, ignoreIndex: index);
    _promptSchemes[index].name = name.trim();
    notifyListeners();
  }

  /// The last remaining scheme cannot be deleted.
  void deletePromptScheme(int index) {
    RangeError.checkValidIndex(index, _promptSchemes);
    if (_promptSchemes.length == 1) {
      throw StateError('The last prompt scheme cannot be deleted.');
    }
    _promptSchemes.removeAt(index);
    if (index < _currentPromptSchemeIndex ||
        _currentPromptSchemeIndex == _promptSchemes.length) {
      _currentPromptSchemeIndex--;
    }
    if (!_usingImportedFixedProfile) {
      _syncSettingsWithActiveProfile();
    }
    notifyListeners();
  }

  void _requireValidPromptSchemeName(String name, {int? ignoreIndex}) {
    final error = validatePromptSchemeName(name, ignoreIndex: ignoreIndex);
    if (error != null) {
      throw ArgumentError.value(name, 'name', error.name);
    }
  }

  bool _usingImportedFixedProfile;
  int _importedFixedRevision = 0;

  bool get usingImportedFixedProfile => _usingImportedFixedProfile;
  int get importedFixedRevision => _importedFixedRevision;

  GenerationTarget get generationTarget {
    if (_usingImportedFixedProfile) return GenerationTarget.importedFixed;
    return currentPromptScheme.mode == PromptMode.fixed
        ? GenerationTarget.schemeFixed
        : GenerationTarget.schemeRandom;
  }

  PromptMode get promptMode =>
      _usingImportedFixedProfile || currentPromptScheme.mode == PromptMode.fixed
          ? PromptMode.fixed
          : PromptMode.random;

  @Deprecated(
    'Use selectPromptScheme, setPromptSchemeMode, or activateImportedFixedProfile instead.',
  )
  set promptMode(PromptMode value) {
    if (value == PromptMode.fixed) {
      activateImportedFixedProfile();
    } else {
      if (generationTarget == GenerationTarget.schemeRandom) return;
      _applyLegacyPromptMode(PromptMode.random);
      notifyListeners();
    }
  }

  void _applyLegacyPromptMode(PromptMode value) {
    if (value == PromptMode.fixed) {
      _usingImportedFixedProfile = true;
    } else {
      _usingImportedFixedProfile = false;
      currentPromptScheme.mode = PromptMode.random;
    }
    _syncSettingsWithActiveProfile();
  }

  void _syncSettingsWithActiveProfile() {
    settings.generationCount = activeProfile.generationCount;
    settings.generationIntervalSec = activeProfile.generationIntervalSec;
    settings.lockToAllCombinations = promptMode == PromptMode.fixed
        ? false
        : activeProfile.lockToAllCombinations;
  }

  GenerationProfile get activeProfile {
    if (_usingImportedFixedProfile) return fixedProfile;
    return currentPromptScheme.activeProfile;
  }

  PromptConfig get rootPromptConfig => activeProfile.rootPromptConfig;
  set rootPromptConfig(PromptConfig value) =>
      activeProfile.rootPromptConfig = value;
  PromptConfig get negativePromptConfig => activeProfile.negativePromptConfig;
  set negativePromptConfig(PromptConfig value) =>
      activeProfile.negativePromptConfig = value;
  List<CharacterConfig> get characterConfigList =>
      activeProfile.characterConfigList;
  set characterConfigList(List<CharacterConfig> value) =>
      activeProfile.characterConfigList = value;
  List<PromptConfig> get sharedSavedPromptConfigList =>
      randomProfile.savedPromptConfigList;
  List<PromptConfig> get savedPromptConfigList =>
      activeProfile.savedPromptConfigList;
  set savedPromptConfigList(List<PromptConfig> value) {
    if (promptMode == PromptMode.fixed) {
      activeProfile.savedPromptConfigList = value;
    } else {
      _shareSavedConfigsAcrossSchemes(value);
    }
  }

  ParamConfig get paramConfig => activeProfile.paramConfig;
  set paramConfig(ParamConfig value) => activeProfile.paramConfig = value;

  int get generationCount => activeProfile.generationCount;
  set generationCount(int value) {
    activeProfile.generationCount = value;
    settings.generationCount = value;
  }

  int get generationIntervalSec => activeProfile.generationIntervalSec;
  set generationIntervalSec(int value) {
    activeProfile.generationIntervalSec = value;
    settings.generationIntervalSec = value;
  }

  bool get lockToAllCombinations => promptMode == PromptMode.fixed
      ? false
      : activeProfile.lockToAllCombinations;
  set lockToAllCombinations(bool value) {
    final effective = promptMode == PromptMode.fixed ? false : value;
    activeProfile.lockToAllCombinations = effective;
    settings.lockToAllCombinations = effective;
  }

  Settings settings;

  int addVibeImage(
    Uint8List bytes,
    String fileName, {
    double referenceStrength = 0.6,
    double informationExtracted = 0.7,
  }) {
    final capabilities = ImageImportCapabilities.forModel(paramConfig.model);
    final wasEmpty = !hasVibeResources;
    if (capabilities.usesLegacyVibe) {
      vibeConfigList.add(
        VibeConfig.fromBytes(bytes, fileName, 1.0, 0.3),
      );
    } else {
      vibeConfigListV4.add(
        VibeConfigV4.fromImageBytes(
          fileName,
          bytes,
          referenceStrength,
          informationExtracted: informationExtracted,
          model: paramConfig.model,
        ),
      );
    }
    noteVibeImported(wasEmpty: wasEmpty);
    return 1;
  }

  Future<bool> addPreciseReferenceImage(
    Uint8List bytes,
    String fileName, {
    PreciseReferenceType type = PreciseReferenceType.characterAndStyle,
    double strength = 1.0,
    double fidelity = 1.0,
    bool? preferSameOutfit,
  }) async {
    final reference = await PreciseReferenceConfig.fromBytes(
      bytes,
      fileName,
      type: type,
      strength: strength,
      fidelity: fidelity,
      preferSameOutfit: preferSameOutfit,
    );
    final wasEmpty = preciseReferenceConfigList.isEmpty;
    preciseReferenceConfigList.add(reference);
    notePreciseReferenceImported(wasEmpty: wasEmpty);
    return true;
  }

  I2IConfig i2iConfig = I2IConfig();
  EnhanceConfig enhanceConfig = EnhanceConfig();
  DirectorToolConfig directorToolConfig = DirectorToolConfig();
  List<VibeConfig> vibeConfigList = [];
  List<VibeConfigV4> vibeConfigListV4 = [];
  List<PreciseReferenceConfig> preciseReferenceConfigList = [];
  // Prepared tool resources are transient, just like their source images.
  BatchToolSnapshot? enhanceBatchTool;
  BatchToolSnapshot? directorBatchTool;
  BatchToolKind? batchToolKind;
  BatchToolSnapshot? get activeBatchTool => switch (batchToolKind) {
        BatchToolKind.enhance => enhanceBatchTool,
        BatchToolKind.director => directorBatchTool,
        null => null,
      };

  PromptScheme? _schemeBeforeBatchTool;
  PromptMode? _schemeModeBeforeBatchTool;
  bool? _wasUsingImportedFixedBeforeBatchTool;
  bool? _i2iBeforeBatchTool;

  void _clearBatchToolRestoreState() {
    _schemeBeforeBatchTool = null;
    _schemeModeBeforeBatchTool = null;
    _wasUsingImportedFixedBeforeBatchTool = null;
    _i2iBeforeBatchTool = null;
  }

  void activateBatchTool(BatchToolSnapshot tool) {
    _schemeBeforeBatchTool ??= currentPromptScheme;
    _schemeModeBeforeBatchTool ??= currentPromptScheme.mode;
    _wasUsingImportedFixedBeforeBatchTool ??= _usingImportedFixedProfile;
    _i2iBeforeBatchTool ??= i2iEnabled;
    if (tool.kind == BatchToolKind.enhance) {
      enhanceBatchTool = tool;
    } else {
      directorBatchTool = tool;
    }
    batchToolKind = tool.kind;
    i2iEnabled = false;
    _usingImportedFixedProfile = true;
    _syncSettingsWithActiveProfile();
    notifyListeners();
  }

  void deactivateBatchTool({
    PromptMode? fallbackMode,
    bool restoreI2i = true,
  }) {
    batchToolKind = null;
    final wasImported = _wasUsingImportedFixedBeforeBatchTool;
    final savedScheme = _schemeBeforeBatchTool;
    final savedSchemeMode = _schemeModeBeforeBatchTool;
    final savedI2i = _i2iBeforeBatchTool;
    _clearBatchToolRestoreState();

    if (fallbackMode != null) {
      _applyLegacyPromptMode(fallbackMode);
    } else if (wasImported == true) {
      _usingImportedFixedProfile = true;
      _syncSettingsWithActiveProfile();
    } else if (wasImported == false && savedScheme != null) {
      final restoredIndex = _promptSchemes.indexWhere(
        (scheme) => identical(scheme, savedScheme),
      );
      _usingImportedFixedProfile = false;
      if (restoredIndex >= 0) {
        _currentPromptSchemeIndex = restoredIndex;
        if (savedSchemeMode != null) {
          _promptSchemes[restoredIndex].mode = savedSchemeMode;
        }
      } else {
        _currentPromptSchemeIndex =
            _currentPromptSchemeIndex.clamp(0, _promptSchemes.length - 1);
      }
      _syncSettingsWithActiveProfile();
    }

    if (restoreI2i && savedI2i != null) {
      i2iEnabled = savedI2i;
    }
    notifyListeners();
  }

  bool i2iEnabled = false;
  bool vibeEnabled = false;
  bool preciseReferenceEnabled = false;
  bool _i2iManuallyDisabled = false;
  bool _vibeManuallyDisabled = false;
  bool _preciseReferenceManuallyDisabled = false;

  bool get hasVibeResources =>
      vibeConfigList.isNotEmpty || vibeConfigListV4.isNotEmpty;

  bool get isI2iInpaintActive =>
      i2iEnabled && i2iConfig.hasImage && i2iConfig.hasInpaintSelection;

  List<PreciseReferenceConfig> effectivePreciseReferences({
    String? model,
    bool? isInpaint,
  }) {
    final capabilities =
        ImageImportCapabilities.forModel(model ?? paramConfig.model);
    if (!preciseReferenceEnabled ||
        !capabilities.supportsPreciseReference(
          isInpaint: isInpaint ?? isI2iInpaintActive,
        )) {
      return const [];
    }
    return preciseReferenceConfigList
        .where((reference) =>
            reference.enabled &&
            (capabilities.supportsPreciseReferenceOutfits ||
                reference.type != PreciseReferenceType.outfit))
        .toList(growable: false);
  }

  int skippedOutfitPreciseReferenceCount({String? model, bool? isInpaint}) {
    final capabilities =
        ImageImportCapabilities.forModel(model ?? paramConfig.model);
    if (!preciseReferenceEnabled ||
        capabilities.supportsPreciseReferenceOutfits ||
        !capabilities.supportsPreciseReference(
          isInpaint: isInpaint ?? isI2iInpaintActive,
        )) {
      return 0;
    }
    return preciseReferenceConfigList
        .where((reference) =>
            reference.enabled && reference.type == PreciseReferenceType.outfit)
        .length;
  }

  GenerationReferenceUsage get activeReferenceUsage {
    final capabilities = ImageImportCapabilities.forModel(paramConfig.model);
    return capabilities.resolveReferenceUsage(
      vibeEnabled: vibeEnabled,
      preciseReferenceEnabled: preciseReferenceEnabled,
      legacyVibeCount: vibeConfigList.length,
      modernVibeCount: vibeConfigListV4.length,
      preciseReferenceCount: effectivePreciseReferences().length,
      isInpaint: isI2iInpaintActive,
    );
  }

  /// V3 does not consume character captions. Counting and generation share
  /// this participation boundary so switching models does not consume hidden
  /// character progress.
  Iterable<CharacterConfig> get activeCharacterConfigs =>
      paramConfig.model.startsWith('nai-diffusion-4-') ||
              paramConfig.model.startsWith('nai-diffusion-5-')
          ? characterConfigList.where((char) => char.enabled)
          : const <CharacterConfig>[];

  BigInt get totalCombinationCycle {
    final isFixed = promptMode == PromptMode.fixed;
    final filterEntryComments = !isFixed;
    final savedConfigs =
        isFixed ? const <PromptConfig>[] : savedPromptConfigList;
    BigInt cycle(PromptConfig config, {bool filter = true}) =>
        config.calculateCombinationCycle(
          filterEntryComments: filter,
          savedConfigs: savedConfigs,
        );
    return PromptConfig.combineCycles([
      cycle(rootPromptConfig, filter: filterEntryComments),
      cycle(negativePromptConfig, filter: filterEntryComments),
      for (final char in activeCharacterConfigs) ...[
        cycle(char.positivePromptConfig),
        cycle(char.negativePromptConfig),
      ],
    ]);
  }

  int? get totalCombinationTaskCount =>
      PromptConfig.taskCountForCycle(totalCombinationCycle);

  int get totalCombinations =>
      totalCombinationTaskCount ??
      (throw RangeError('Prompt cycle exceeds the task counter range'));

  List<String> collectPrefixComments() {
    if (promptMode == PromptMode.fixed) return const [];
    final result = <String>[];
    result.addAll(rootPromptConfig.collectPrefixComments());
    for (final char in characterConfigList) {
      if (char.enabled) {
        result.addAll(char.positivePromptConfig.collectPrefixComments());
      }
    }
    return result;
  }

  void setI2iEnabled(bool value, {bool userAction = true}) {
    i2iEnabled = value && i2iConfig.hasImage;
    if (userAction) _i2iManuallyDisabled = !value;
    if (i2iEnabled && batchToolKind != null) {
      deactivateBatchTool(restoreI2i: false);
    }
  }

  void noteI2iImported({required bool replacing, bool explicitUse = false}) {
    if (explicitUse || !replacing || !_i2iManuallyDisabled) {
      setI2iEnabled(true, userAction: false);
    }
  }

  void clearI2iResourceState() {
    i2iEnabled = false;
    _i2iManuallyDisabled = false;
  }

  void setVibeEnabled(bool value, {bool userAction = true}) {
    vibeEnabled = value && hasVibeResources;
    if (userAction) _vibeManuallyDisabled = !value;
    if (vibeEnabled) preciseReferenceEnabled = false;
  }

  void noteVibeImported({required bool wasEmpty, bool explicitUse = false}) {
    if (explicitUse || (wasEmpty && !_vibeManuallyDisabled)) {
      vibeEnabled = true;
      preciseReferenceEnabled = false;
    }
  }

  void clearVibeResourceState() {
    vibeEnabled = false;
    _vibeManuallyDisabled = false;
  }

  void setPreciseReferenceEnabled(bool value, {bool userAction = true}) {
    preciseReferenceEnabled = value && preciseReferenceConfigList.isNotEmpty;
    if (userAction) _preciseReferenceManuallyDisabled = !value;
    if (preciseReferenceEnabled) vibeEnabled = false;
  }

  void notePreciseReferenceImported(
      {required bool wasEmpty, bool explicitUse = false}) {
    if (explicitUse || (wasEmpty && !_preciseReferenceManuallyDisabled)) {
      preciseReferenceEnabled = true;
      vibeEnabled = false;
    }
  }

  void clearPreciseReferenceResourceState() {
    preciseReferenceEnabled = false;
    _preciseReferenceManuallyDisabled = false;
  }

  GenerationProfile get _compatFixedProfile =>
      promptMode == PromptMode.fixed ? activeProfile : fixedProfile;

  /// Compatibility accessors for pre-profile code and old saved files.
  String get overridePrompt =>
      _plainPrompt(_compatFixedProfile.rootPromptConfig);
  set overridePrompt(String value) =>
      _compatFixedProfile.rootPromptConfig = fixedPromptConfig(value);
  bool get useOverridePrompt => promptMode == PromptMode.fixed;
  set useOverridePrompt(bool value) {
    final target = value ? PromptMode.fixed : PromptMode.random;
    if (value && _usingImportedFixedProfile) return;
    if (!value && generationTarget == GenerationTarget.schemeRandom) return;
    _applyLegacyPromptMode(target);
    notifyListeners();
  }

  bool get useCharacterPromptWithOverride =>
      _compatFixedProfile.characterConfigList
          .any((character) => character.enabled);
  set useCharacterPromptWithOverride(bool value) {
    for (final character in _compatFixedProfile.characterConfigList) {
      character.enabled = value;
    }
  }

  PayloadConfig({
    required PromptConfig rootPromptConfig,
    required PromptConfig negativePromptConfig,
    required List<CharacterConfig> characterConfigList,
    required List<PromptConfig> savedPromptConfigList,
    required ParamConfig paramConfig,
    required this.settings,
    required String overridePrompt,
    required bool useOverridePrompt,
    required bool useCharacterPromptWithOverride,
    GenerationProfile? randomProfile,
    List<PromptScheme>? promptSchemes,
    int currentPromptSchemeIndex = 0,
    GenerationProfile? fixedProfile,
    PromptMode? promptMode,
    bool? usingImportedFixedProfile,
    GenerationSize? i2iRequestSize,
    I2iSizeMode i2iSizeMode = I2iSizeMode.automatic,
    int i2iContextPx = defaultContextPx,
    bool i2iUseRandomSeed = false,
  })  : _promptSchemes = promptSchemes ??
            [
              PromptScheme(
                name: defaultPromptSchemeName(1),
                profile: randomProfile ??
                    GenerationProfile(
                      rootPromptConfig: rootPromptConfig,
                      negativePromptConfig: negativePromptConfig,
                      characterConfigList: characterConfigList,
                      savedPromptConfigList: savedPromptConfigList,
                      paramConfig: paramConfig,
                      generationCount: settings.generationCount,
                      generationIntervalSec: settings.generationIntervalSec,
                      lockToAllCombinations: settings.lockToAllCombinations,
                    ),
              ),
            ],
        _currentPromptSchemeIndex = currentPromptSchemeIndex,
        fixedProfile = fixedProfile ??
            _legacyFixedProfile(
              overridePrompt: overridePrompt,
              randomParamConfig: paramConfig,
              characterList: characterConfigList,
              useCharacterPromptWithOverride: useCharacterPromptWithOverride,
              generationIntervalSec: settings.generationIntervalSec,
            ),
        _usingImportedFixedProfile = usingImportedFixedProfile ??
            (promptMode == PromptMode.fixed ||
                (promptMode == null && useOverridePrompt)) {
    _shareSavedConfigsAcrossSchemes(this.randomProfile.savedPromptConfigList);
    _syncSettingsWithActiveProfile();
    i2iConfig = I2IConfig(
      requestSize: i2iRequestSize ??
          (paramConfig.sizes.isNotEmpty
              ? paramConfig.sizes.first
              : const GenerationSize(width: 832, height: 1216)),
      sizeMode: i2iSizeMode,
      contextPx: i2iContextPx,
      useRandomSeed: i2iUseRandomSeed,
    );
  }

  Map<String, String> getHeaders() {
    return getHeadersForToken(settings.apiKey);
  }

  Map<String, String> getHeadersForToken(String token) {
    return {
      "authorization": "Bearer $token",
      "content-type": "application/json",
      "referer": "https://novelai.net",
      "user-agent":
          "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:126.0) Gecko/20100101 Firefox/126.0",
    };
  }

  void resetSequentialState() {
    for (final profile in [
      for (final scheme in _promptSchemes) ...[
        scheme.profile,
        scheme.fixedProfile,
      ],
      fixedProfile,
    ]) {
      profile.rootPromptConfig.resetSequentialState();
      profile.negativePromptConfig.resetSequentialState();
      for (final config in profile.savedPromptConfigList) {
        config.resetSequentialState();
      }
      for (final characterConfig in profile.characterConfigList) {
        characterConfig.positivePromptConfig.resetSequentialState();
        characterConfig.negativePromptConfig.resetSequentialState();
      }
    }
  }

  void resetTransientConfigs() {
    enhanceBatchTool = null;
    directorBatchTool = null;
    batchToolKind = null;
    _clearBatchToolRestoreState();
    i2iConfig = I2IConfig(
      requestSize: i2iConfig.requestSize,
      sizeMode: i2iConfig.sizeMode,
      contextPx: i2iConfig.contextPx,
      useRandomSeed: i2iConfig.useRandomSeed,
    );
    enhanceConfig = EnhanceConfig();
    directorToolConfig = DirectorToolConfig();
    vibeConfigList.clear();
    vibeConfigListV4.clear();
    preciseReferenceConfigList.clear();
    i2iEnabled = false;
    vibeEnabled = false;
    preciseReferenceEnabled = false;
    _i2iManuallyDisabled = false;
    _vibeManuallyDisabled = false;
    _preciseReferenceManuallyDisabled = false;
  }

  Map<String, dynamic> toJson() {
    final compatFixedProfile = generationTarget == GenerationTarget.schemeFixed
        ? currentPromptScheme.fixedProfile
        : fixedProfile;
    return {
      "prompt_config": randomProfile.rootPromptConfig.toJson(),
      "negative_prompt_config": randomProfile.negativePromptConfig.toJson(),
      "character_config": randomProfile.characterConfigList
          .map((elem) => elem.toJson())
          .toList(),
      "saved_config": randomProfile.savedPromptConfigList
          .map((elem) => elem.toJson())
          .toList(),
      "param_config": randomProfile.paramConfig.toJson(),
      "settings": settings.toJson(),
      'override_prompt': overridePrompt,
      'use_override_prompt': useOverridePrompt,
      'use_character_prompt_with_override': useCharacterPromptWithOverride,
      'prompt_mode': promptMode.name,
      'use_imported_fixed': _usingImportedFixedProfile,
      'prompt_schemes': [
        for (final (index, scheme) in _promptSchemes.indexed)
          scheme.toJson(current: index == _currentPromptSchemeIndex),
      ],
      'current_prompt_scheme': _currentPromptSchemeIndex,
      'imported_fixed_profile': fixedProfile.toJson(),
      'fixed_profile': compatFixedProfile.toJson(),
      'generation_count': randomProfile.generationCount,
      'generation_interval': randomProfile.generationIntervalSec,
      'lock_to_all_combinations': randomProfile.lockToAllCombinations,
      'i2i_request_size': i2iConfig.requestSize.toJson(),
      'i2i_size_mode': i2iConfig.sizeMode.name,
      'i2i_context_px': i2iConfig.contextPx,
      'i2i_use_random_seed': i2iConfig.useRandomSeed,
    };
  }

  /// Configuration intended for sharing. Authentication remains local.
  Map<String, dynamic> toShareableJson() {
    final json = toJson();
    final settingsJson = Map<String, dynamic>.from(
      json['settings'] as Map<String, dynamic>? ?? const {},
    )
      ..remove('api_key')
      ..remove('api_tokens')
      // A proxy address only works on the device it was set up on.
      ..remove('proxy');
    json['settings'] = settingsJson;
    return json;
  }

  /// Loads a credential-free shared configuration without replacing this
  /// device's primary or additional NovelAI tokens or its proxy. Older exports
  /// still carry the proxy of the device they came from.
  void loadShareableJson(Map<String, dynamic> jsonData) {
    final primary = settings.apiKey;
    final tokens = settings.apiTokens
        .map((entry) => ApiTokenConfig.fromJson(entry.toJson()))
        .toList(growable: false);
    final parallel = settings.parallelApiEnabled;
    final proxy = settings.proxy;
    final parsed = _parsePayloadDocument(jsonData);
    parsed.settings.proxy = proxy;
    parsed.settings.updatePrimaryApiKey(primary);
    parsed.settings.apiTokens
      ..clear()
      ..addAll(tokens);
    parsed.settings.parallelApiEnabled = parallel;
    _commitParsedDocument(parsed);
  }

  /// One random profile from the top level of a configuration or from a
  /// `prompt_schemes` entry; both use the same field names.
  static GenerationProfile _randomProfileFromJson(
    Map<String, dynamic> json, {
    required Settings settings,
    required List<PromptConfig> savedConfigs,
  }) {
    final characters = json['character_config'] as List<dynamic>? ?? const [];
    final paramConfig = ParamConfig.fromJson(json['param_config'] ?? {});
    final negativeJson = json['negative_prompt_config'];
    return GenerationProfile(
      rootPromptConfig: PromptConfig.fromJson(json['prompt_config']),
      negativePromptConfig: negativeJson is Map<String, dynamic>
          ? _negativePromptConfigFromJson(negativeJson)
          : _negativePromptConfigFromLegacy(paramConfig.negativePrompt),
      characterConfigList:
          characters.map((item) => CharacterConfig.fromJson(item)).toList(),
      savedPromptConfigList: savedConfigs,
      paramConfig: paramConfig,
      generationCount:
          json['generation_count'] as int? ?? settings.generationCount,
      generationIntervalSec:
          json['generation_interval'] as int? ?? settings.generationIntervalSec,
      lockToAllCombinations: json['lock_to_all_combinations'] as bool? ??
          settings.lockToAllCombinations,
    );
  }

  /// A document without `prompt_schemes` predates schemes and becomes a single
  /// default scheme holding its top-level content.
  static (List<PromptScheme>, int) _promptSchemesFromJson(
    Map<String, dynamic> json, {
    required Settings settings,
  }) {
    final savedConfigs = (json['saved_config'] as List<dynamic>? ?? const [])
        .map((item) => PromptConfig.fromJson(item))
        .toList();
    GenerationProfile profileFrom(Map<String, dynamic> source) =>
        _randomProfileFromJson(
          source,
          settings: settings,
          savedConfigs: savedConfigs,
        );

    final current = profileFrom(json);
    final entries = json['prompt_schemes'];
    if (entries is! List || entries.isEmpty) {
      return (
        [PromptScheme(name: defaultPromptSchemeName(1), profile: current)],
        0,
      );
    }
    final storedIndex = json['current_prompt_scheme'];
    final currentIndex =
        (storedIndex is int ? storedIndex : 0).clamp(0, entries.length - 1);
    final schemes = <PromptScheme>[];
    for (final (index, raw) in entries.indexed) {
      final entry =
          raw is Map<String, dynamic> ? raw : const <String, dynamic>{};
      final storedName = entry['name'];
      final name = storedName is String && storedName.trim().isNotEmpty
          ? storedName.trim()
          : defaultPromptSchemeName(index + 1);
      final profile = index == currentIndex
          ? current
          : profileFrom(entry['prompt_config'] is Map ? entry : json);
      final mode = entry['mode'] == PromptMode.fixed.name
          ? PromptMode.fixed
          : PromptMode.random;
      final rawFixed = entry['fixed_profile'];
      final schemeFixedProfile = rawFixed is Map<String, dynamic>
          ? _parseFixedProfile(
              rawFixed,
              defaultIntervalSec: settings.generationIntervalSec,
            )
          : PromptScheme.defaultFixedProfileFrom(profile);
      schemes.add(PromptScheme(
        name: name,
        mode: mode,
        profile: profile,
        fixedProfile: schemeFixedProfile,
      ));
    }
    return (schemes, currentIndex);
  }

  static GenerationProfile _parseFixedProfile(
    Map<String, dynamic> json, {
    required int defaultIntervalSec,
  }) =>
      GenerationProfile.fromJson(
        json,
        defaultGenerationCount: 1,
        defaultGenerationIntervalSec: defaultIntervalSec,
        defaultLockToAllCombinations: false,
      );

  static GenerationProfile _legacyFixedProfile({
    required String overridePrompt,
    required ParamConfig randomParamConfig,
    required List<CharacterConfig> characterList,
    required bool useCharacterPromptWithOverride,
    required int generationIntervalSec,
  }) =>
      GenerationProfile(
        rootPromptConfig: fixedPromptConfig(overridePrompt),
        negativePromptConfig: fixedPromptConfig(
          randomParamConfig.negativePrompt,
          negative: true,
        ),
        characterConfigList: useCharacterPromptWithOverride
            ? characterList
                .map((config) => CharacterConfig.fromJson(config.toJson()))
                .toList()
            : [],
        savedPromptConfigList: [],
        paramConfig: ParamConfig.fromJson(randomParamConfig.toJson()),
        generationCount: 1,
        generationIntervalSec: generationIntervalSec,
        lockToAllCombinations: false,
      );

  static _ParsedPayloadDocument _parsePayloadDocument(
    Map<String, dynamic> jsonData,
  ) {
    final rawSettings = jsonData['settings'];
    final loadedSettings = Settings.fromJson(
      rawSettings is Map<String, dynamic>
          ? rawSettings
          : const <String, dynamic>{},
    );
    final (promptSchemes, currentSchemeIndex) =
        _promptSchemesFromJson(jsonData, settings: loadedSettings);
    final randomProfile = promptSchemes[currentSchemeIndex].profile;
    final randomParamConfig = randomProfile.paramConfig;
    final characterList = randomProfile.characterConfigList;
    final importedFixedRaw = jsonData['imported_fixed_profile'];
    final compatFixedRaw = jsonData['fixed_profile'];
    final fixedJson = importedFixedRaw is Map<String, dynamic>
        ? importedFixedRaw
        : (compatFixedRaw is Map<String, dynamic> ? compatFixedRaw : null);
    final fixedProfile = fixedJson != null
        ? _parseFixedProfile(
            fixedJson,
            defaultIntervalSec: loadedSettings.generationIntervalSec,
          )
        : _legacyFixedProfile(
            overridePrompt: jsonData['override_prompt'] is String
                ? jsonData['override_prompt'] as String
                : '',
            randomParamConfig: randomParamConfig,
            characterList: characterList,
            useCharacterPromptWithOverride:
                jsonData['use_character_prompt_with_override'] == true,
            generationIntervalSec: loadedSettings.generationIntervalSec,
          );
    final hasVNextTargetFlags = jsonData.containsKey('use_imported_fixed') ||
        jsonData.containsKey('imported_fixed_profile');
    final usingImportedFixed = hasVNextTargetFlags
        ? jsonData['use_imported_fixed'] == true
        : _promptModeFromJson(jsonData) == PromptMode.fixed;
    final i2iSizeJson = jsonData['i2i_request_size'];
    final i2iRequestSize = i2iSizeJson is Map<String, dynamic>
        ? GenerationSize.fromJson(i2iSizeJson)
        : (randomParamConfig.sizes.isNotEmpty
            ? randomParamConfig.sizes.first
            : const GenerationSize(width: 832, height: 1216));
    return _ParsedPayloadDocument(
      settings: loadedSettings,
      promptSchemes: promptSchemes,
      currentSchemeIndex: currentSchemeIndex,
      fixedProfile: fixedProfile,
      usingImportedFixed: usingImportedFixed,
      i2iRequestSize: i2iRequestSize,
      i2iSizeMode: _i2iSizeModeFromJson(jsonData['i2i_size_mode']),
      i2iContextPx: jsonData['i2i_context_px'] is num
          ? (jsonData['i2i_context_px'] as num).round()
          : defaultContextPx,
      i2iUseRandomSeed: jsonData['i2i_use_random_seed'] == true,
    );
  }

  factory PayloadConfig.fromJson(Map<String, dynamic> jsonData) {
    final parsed = _parsePayloadDocument(jsonData);
    final randomProfile =
        parsed.promptSchemes[parsed.currentSchemeIndex].profile;
    return PayloadConfig(
      rootPromptConfig: randomProfile.rootPromptConfig,
      negativePromptConfig: randomProfile.negativePromptConfig,
      characterConfigList: randomProfile.characterConfigList,
      savedPromptConfigList: randomProfile.savedPromptConfigList,
      paramConfig: randomProfile.paramConfig,
      settings: parsed.settings,
      overridePrompt: jsonData['override_prompt'] is String
          ? jsonData['override_prompt'] as String
          : '',
      useOverridePrompt: jsonData['use_override_prompt'] == true,
      useCharacterPromptWithOverride:
          jsonData['use_character_prompt_with_override'] == true,
      promptSchemes: parsed.promptSchemes,
      currentPromptSchemeIndex: parsed.currentSchemeIndex,
      fixedProfile: parsed.fixedProfile,
      usingImportedFixedProfile: parsed.usingImportedFixed,
      i2iRequestSize: parsed.i2iRequestSize,
      i2iSizeMode: parsed.i2iSizeMode,
      i2iContextPx: parsed.i2iContextPx,
      i2iUseRandomSeed: parsed.i2iUseRandomSeed,
    );
  }

  void loadJson(Map<String, dynamic> jsonData) {
    _commitParsedDocument(_parsePayloadDocument(jsonData));
  }

  void _commitParsedDocument(_ParsedPayloadDocument parsed) {
    enhanceBatchTool = null;
    directorBatchTool = null;
    batchToolKind = null;
    _clearBatchToolRestoreState();
    final liveNavigation = settings.navigation;
    final loadedNavigation = parsed.settings.navigation;
    parsed.settings.navigation = liveNavigation;
    settings = parsed.settings;
    _promptSchemes = parsed.promptSchemes;
    _currentPromptSchemeIndex = parsed.currentSchemeIndex;
    fixedProfile = parsed.fixedProfile;
    _usingImportedFixedProfile = parsed.usingImportedFixed;
    _importedFixedRevision++;
    _syncSettingsWithActiveProfile();
    liveNavigation.replaceWith(loadedNavigation);
    i2iConfig.setRequestSize(
      parsed.i2iRequestSize,
      mode: parsed.i2iSizeMode,
    );
    i2iConfig.setContextPx(parsed.i2iContextPx);
    i2iConfig.setUseRandomSeed(parsed.i2iUseRandomSeed);
    notifyListeners();
  }

  /// Refreshes every listening view after an external controller (Agent
  /// control) replaced or edited the configuration outside a page viewmodel.
  void notifyExternalChange() => notifyListeners();

  /// Metadata always targets the fixed profile. It must never alter the
  /// random profile's prompts, negative cascade, seed mode, or other params.
  int loadParamJson(Map<String, dynamic> json) {
    final paramJson = Map<String, dynamic>.from(json);
    final v4Prompt = json['v4_prompt'];
    if (!paramJson.containsKey('use_coords') &&
        v4Prompt is Map &&
        v4Prompt['use_coords'] is bool) {
      paramJson['use_coords'] = v4Prompt['use_coords'];
    }
    final workingParam =
        ParamConfig.fromJson(fixedProfile.paramConfig.toJson());
    final loadedCount = workingParam.loadJson(paramJson);
    final negative = _metadataNegativePrompt(json);
    if (loadedCount == 0 && negative == null) return 0;
    if (negative != null) {
      fixedProfile.negativePromptConfig = fixedPromptConfig(
        negative,
        negative: true,
      );
      workingParam.negativePrompt = negative;
    }
    fixedProfile.paramConfig = workingParam;
    _usingImportedFixedProfile = true;
    _importedFixedRevision++;
    _syncSettingsWithActiveProfile();
    notifyListeners();
    return loadedCount > 0 ? loadedCount : 1;
  }

  static void writeNegativePromptToProfile(
    GenerationProfile target,
    String value, {
    required bool isFixed,
  }) {
    if (isFixed) {
      target.negativePromptConfig = fixedPromptConfig(
        value,
        negative: true,
      );
      target.paramConfig.negativePrompt = value;
      return;
    }
    final migrated = _negativePromptConfigFromLegacy(value);
    target.negativePromptConfig
      ..selectionMethod = migrated.selectionMethod
      ..shuffled = migrated.shuffled
      ..prob = migrated.prob
      ..num = migrated.num
      ..randomBracketsUpper = migrated.randomBracketsUpper
      ..randomBracketsLower = migrated.randomBracketsLower
      ..type = migrated.type
      ..comment = migrated.comment
      ..filter = migrated.filter
      ..strs = migrated.strs
      ..prompts = migrated.prompts
      ..enabled = migrated.enabled;
    target.negativePromptConfig.resetSequentialState();
    target.paramConfig.negativePrompt = value;
  }

  void setNegativePromptFromString(String value) {
    final isFixed = promptMode == PromptMode.fixed;
    writeNegativePromptToProfile(
      isFixed ? activeProfile : randomProfile,
      value,
      isFixed: isFixed,
    );
  }

  bool setImportedFixedPrompt(String? prompt) {
    if (prompt == null) return false;
    fixedProfile.rootPromptConfig = fixedPromptConfig(prompt);
    _usingImportedFixedProfile = true;
    _importedFixedRevision++;
    _syncSettingsWithActiveProfile();
    notifyListeners();
    return true;
  }

  bool setImportedFixedModel(String? model) {
    final trimmed = model?.trim();
    if (trimmed == null || trimmed.isEmpty) return false;
    fixedProfile.paramConfig.model = trimmed;
    _usingImportedFixedProfile = true;
    _importedFixedRevision++;
    _syncSettingsWithActiveProfile();
    notifyListeners();
    return true;
  }

  (GenerationProfile, int) _buildImportedFixedProfileFromMetadata({
    required GenerationProfile baseProfile,
    required Map<String, dynamic> metadata,
    String? prompt,
    String? model,
  }) {
    final working = baseProfile.copy();
    final importedModel =
        model?.isNotEmpty == true ? model! : working.paramConfig.model;
    working.paramConfig = _metadataDefaultsForModel(importedModel);
    var loadedCount = working.paramConfig.loadJson(
      _metadataSettingsJson(metadata, model: model),
    );
    final seedJson = _metadataSeedJson(metadata);
    loadedCount += working.paramConfig.loadJson(seedJson);
    _keepHighEffortDefaults(working.paramConfig);
    final negative = _metadataNegativePrompt(metadata);
    if (negative != null) {
      working.negativePromptConfig = fixedPromptConfig(
        negative,
        negative: true,
      );
      working.paramConfig.negativePrompt = negative;
      loadedCount++;
    } else {
      working.negativePromptConfig = fixedPromptConfig(
        working.paramConfig.negativePrompt,
        negative: true,
      );
    }
    final positive = prompt ?? _metadataBasePrompt(metadata);
    if (positive != null) {
      working.rootPromptConfig = fixedPromptConfig(
        _normalizeImportedTextPrompt(
          positive,
          metadata,
          targetModel: working.paramConfig.model,
        ),
      );
      loadedCount++;
    } else {
      working.rootPromptConfig = fixedPromptConfig('');
    }
    final characters = _metadataCharacters(metadata, model: model);
    if (characters != null) {
      working.characterConfigList = characters;
      loadedCount += max(1, characters.length);
    } else {
      working.characterConfigList = [];
    }
    return (working, loadedCount);
  }

  int importMetadataToFixedProfile(
    Map<String, dynamic> metadata, {
    String? prompt,
    String? model,
  }) {
    if (!_hasRecognizedMetadataKeys(metadata) &&
        prompt == null &&
        (model == null || model.isEmpty)) {
      return 0;
    }
    final (working, loadedCount) = _buildImportedFixedProfileFromMetadata(
      baseProfile: fixedProfile,
      metadata: metadata,
      prompt: prompt,
      model: model,
    );
    if (loadedCount == 0) return 0;
    fixedProfile = working;
    _usingImportedFixedProfile = true;
    _importedFixedRevision++;
    _syncSettingsWithActiveProfile();
    notifyListeners();
    return loadedCount;
  }

  /// Commits a prepared batch-tool snapshot to the independent imported fixed
  /// area, increments [importedFixedRevision], and activates [snapshot] while
  /// preserving imported-area sizes, scheduling, and saved templates.
  void applyImportedFixedBatchSnapshot(
    BatchToolSnapshot snapshot, {
    required String promptText,
    Map<String, dynamic>? promptMetadata,
  }) {
    if (promptMetadata != null) {
      final previous = fixedProfile;
      final previousSizes =
          List<GenerationSize>.from(previous.paramConfig.sizes);
      final sanitizedMetadata = Map<String, dynamic>.from(promptMetadata)
        ..remove('width')
        ..remove('height');
      final (working, loadedCount) = _buildImportedFixedProfileFromMetadata(
        baseProfile: previous,
        metadata: sanitizedMetadata,
        prompt: promptText,
        model: snapshot.parameters.model,
      );
      if (loadedCount > 0) {
        if (previousSizes.isNotEmpty) {
          working.paramConfig.sizes = previousSizes;
        }
        // Sending image parameters must preserve destination scheduling and
        // saved configs rather than carrying anything else across.
        working
          ..generationCount = previous.generationCount
          ..generationIntervalSec = previous.generationIntervalSec
          ..lockToAllCombinations = previous.lockToAllCombinations
          ..savedPromptConfigList = previous.savedPromptConfigList
          ..paramConfig.randomSeed = true;
        fixedProfile = working;
      }
    } else {
      fixedProfile.rootPromptConfig = fixedPromptConfig(promptText);
    }
    _importedFixedRevision++;
    activateBatchTool(snapshot);
  }

  MetadataImportAvailability metadataImportAvailability(
    Map<String, dynamic> metadata, {
    String? prompt,
    String? model,
  }) {
    final hasRecord = _hasRecognizedMetadataKeys(metadata);
    final settingsJson = hasRecord || (model != null && model.isNotEmpty)
        ? _metadataSettingsJson(metadata, model: model)
        : const <String, dynamic>{};
    final settingsProbe =
        ParamConfig.fromJson(fixedProfile.paramConfig.toJson());
    final settingsCount =
        settingsJson.isEmpty ? 0 : settingsProbe.loadJson(settingsJson);
    return MetadataImportAvailability(
      // A missing prompt in an otherwise valid generation record must be able
      // to clear stale fixed text instead of silently keeping it.
      prompt: hasRecord,
      // Missing categories in a valid generation record mean "use the model
      // default", not "keep unrelated values from the current profile".
      undesiredContent: hasRecord,
      // Empty or absent character metadata means there were no characters;
      // importing that category must clear stale characters in the profile.
      characters: hasRecord,
      settings: settingsCount > 0,
      seed: hasRecord,
    );
  }

  int importMetadataSelectively(
    Map<String, dynamic> metadata, {
    String? prompt,
    String? model,
    required MetadataImportOptions options,
  }) {
    if (!_hasRecognizedMetadataKeys(metadata) &&
        prompt == null &&
        (model == null || model.isEmpty)) {
      return 0;
    }
    final working = fixedProfile.copy();
    var loadedCount = 0;

    if (options.undesiredContent) {
      final imported = _metadataNegativePrompt(metadata);
      if (imported != null) {
        final next = _prepareImportedPrompt(imported, options.cleanImports);
        final value = options.append
            ? _appendPromptText(
                _plainPrompt(working.negativePromptConfig),
                next,
              )
            : next;
        working.negativePromptConfig = fixedPromptConfig(
          value,
          negative: true,
        );
        working.paramConfig.negativePrompt = value;
        loadedCount++;
      } else if (!options.append) {
        final modelDefaults =
            _metadataDefaultsForModel(model ?? working.paramConfig.model);
        working.negativePromptConfig = fixedPromptConfig(
          modelDefaults.negativePrompt,
          negative: true,
        );
        working.paramConfig.negativePrompt = modelDefaults.negativePrompt;
        loadedCount++;
      }
    }

    if (options.characters) {
      final imported = _metadataCharacters(metadata, model: model);
      if (imported != null) {
        if (options.cleanImports) {
          for (final character in imported) {
            character.positivePromptConfig = fixedPromptConfig(
              _prepareImportedPrompt(
                _plainPrompt(character.positivePromptConfig),
                true,
              ),
            );
            character.negativePromptConfig = fixedPromptConfig(
              _prepareImportedPrompt(
                _plainPrompt(character.negativePromptConfig),
                true,
              ),
              negative: true,
            );
          }
        }
        if (options.append) {
          working.characterConfigList.addAll(imported);
        } else {
          working.characterConfigList = imported;
        }
        final v4Prompt = metadata['v4_prompt'];
        if (v4Prompt is Map && v4Prompt['use_coords'] is bool) {
          working.paramConfig.autoPosition = !(v4Prompt['use_coords'] as bool);
        }
        // Count the category itself when the source explicitly contains an
        // empty character list; otherwise a characters-only clear would be
        // mistaken for a no-op and the dialog would reject the import.
        loadedCount += max(1, imported.length);
      } else if (!options.append) {
        working.characterConfigList = [];
        loadedCount++;
      }
    }

    if (options.settings) {
      final currentSeed = working.paramConfig.seed;
      final currentRandomSeed = working.paramConfig.randomSeed;
      final currentNegativePrompt = working.paramConfig.negativePrompt;
      final importedModel =
          model?.isNotEmpty == true ? model! : working.paramConfig.model;
      working.paramConfig = _metadataDefaultsForModel(
        importedModel,
        seed: currentSeed,
        randomSeed: currentRandomSeed,
        negativePrompt: currentNegativePrompt,
      );
      loadedCount += working.paramConfig.loadJson(
        _metadataSettingsJson(metadata, model: model),
      );
      _keepHighEffortDefaults(working.paramConfig);
    }

    if (options.seed) {
      loadedCount += working.paramConfig.loadJson(_metadataSeedJson(metadata));
    }

    // Resolve the selected model first. Removing an automatic block would
    // lose conditioning if the user kept a model without automatic text.
    if (options.prompt) {
      final imported = prompt ?? _metadataBasePrompt(metadata);
      if (imported != null) {
        final normalized = _normalizeImportedTextPrompt(
          imported,
          metadata,
          targetModel: working.paramConfig.model,
          includeCharacters: options.characters,
        );
        final next = _prepareImportedPrompt(normalized, options.cleanImports);
        final value = options.append
            ? _appendPromptText(_plainPrompt(working.rootPromptConfig), next)
            : next;
        working.rootPromptConfig = fixedPromptConfig(value);
        loadedCount++;
      } else if (!options.append) {
        working.rootPromptConfig = fixedPromptConfig('');
        loadedCount++;
      }
    }

    if (loadedCount == 0) return 0;
    fixedProfile = working;
    if (options.settings) _disableTransientGenerationInputs();
    _usingImportedFixedProfile = true;
    _importedFixedRevision++;
    _syncSettingsWithActiveProfile();
    notifyListeners();
    return loadedCount;
  }

  void _disableTransientGenerationInputs() {
    clearI2iResourceState();
    clearVibeResourceState();
    clearPreciseReferenceResourceState();
  }

  /// Medium effort images always record its pinned steps/sampler/CFG
  /// Rescale. Keep the High defaults underneath instead, so switching the
  /// effort back to High behaves like the official site.
  static void _keepHighEffortDefaults(ParamConfig config) {
    if (!isMediumEffortModel(config.model)) return;
    final high = _metadataDefaultsForModel(v5FullModel);
    config
      ..steps = high.steps
      ..sampler = high.sampler
      ..cfgRescale = high.cfgRescale;
  }

  static ParamConfig _metadataDefaultsForModel(
    String model, {
    bool randomSeed = true,
    int? seed = 0,
    String? negativePrompt,
  }) {
    var scale = 5.0;
    if (model == 'nai-diffusion-5-full' ||
        model == 'nai-diffusion-5-curated' ||
        model == v5FullMediumModel) {
      scale = 7.0;
    } else if (model == 'nai-diffusion-4-full' ||
        model == 'nai-diffusion-4-curated-preview') {
      scale = 5.5;
    } else if (model == 'nai-diffusion-furry-3') {
      scale = 6.2;
    }
    return ParamConfig(
      model: model,
      scale: scale,
      sampler: 'k_euler_ancestral',
      steps: 23,
      noiseSchedule: 'karras',
      sm: false,
      smDyn: false,
      randomSeed: randomSeed,
      seed: seed,
      negativePrompt: negativePrompt ?? defaultUC,
    );
  }

  void switchPromptMode() {
    if (_usingImportedFixedProfile) {
      _usingImportedFixedProfile = false;
      currentPromptScheme.mode = PromptMode.random;
    } else {
      currentPromptScheme.mode = currentPromptScheme.mode == PromptMode.random
          ? PromptMode.fixed
          : PromptMode.random;
    }
    _syncSettingsWithActiveProfile();
    notifyListeners();
  }

  static PromptMode _promptModeFromJson(Map<String, dynamic> json) {
    if (json['prompt_mode'] == PromptMode.fixed.name) return PromptMode.fixed;
    if (json['prompt_mode'] == PromptMode.random.name) return PromptMode.random;
    return json['use_override_prompt'] == true
        ? PromptMode.fixed
        : PromptMode.random;
  }

  static PromptConfig fixedPromptConfig(String value, {bool negative = false}) {
    return PromptConfig(
      selectionMethod: 'all',
      shuffled: false,
      comment: negative ? '负面内容' : '提示词',
      strs: value.isEmpty ? [] : [value],
      prompts: [],
    );
  }

  static String _plainPrompt(PromptConfig config) {
    if (config.strs.isNotEmpty) return config.strs.first;
    return '';
  }

  static String? _metadataBasePrompt(Map<String, dynamic> json) {
    final v4 = json['v4_prompt'];
    if (v4 is Map) {
      final caption = v4['caption'];
      if (caption is Map && caption['base_caption'] is String) {
        return caption['base_caption'] as String;
      }
    }
    final input = json['input'];
    return input is String ? input : null;
  }

  static String? _metadataNegativePrompt(Map<String, dynamic> json) {
    final v4 = json['v4_negative_prompt'];
    if (v4 is Map) {
      final caption = v4['caption'];
      if (caption is Map && caption['base_caption'] is String) {
        return caption['base_caption'] as String;
      }
    }
    final value = json['negative_prompt'] ?? json['uc'];
    return value is String ? value : null;
  }

  static const Set<String> _recognizedExtraMetadataKeys = {
    'seed',
    'random_seed',
    'skip_cfg_above_sigma',
    'model',
    'input',
    'prompt',
    'negative_prompt',
    'uc',
    'v4_prompt',
    'v4_negative_prompt',
    'characterPrompts',
    'model_name',
    'model_hash',
  };

  static bool _hasRecognizedMetadataKeys(Map<String, dynamic> metadata) {
    for (final key in metadata.keys) {
      if (_metadataSettingKeys.contains(key) ||
          _recognizedExtraMetadataKeys.contains(key)) {
        return true;
      }
    }
    return false;
  }

  static const Set<String> _metadataSettingKeys = {
    'sizes',
    'width',
    'height',
    'scale',
    'sampler',
    'steps',
    'n_samples',
    'ucPreset',
    'qualityToggle',
    'quality_boost',
    'sm',
    'sm_dyn',
    'dynamic_thresholding',
    'controlnet_strength',
    'legacy',
    'legacy_v3_extend',
    'add_original_image',
    'uncond_scale',
    'cfg_rescale',
    'noise_schedule',
    'deliberate_euler_ancestral_bug',
    'prefer_brownian',
    'straight_alpha',
    'tag_hint_qt',
    'tag_hint_uc_preset',
    'tag_hint_transparent_background',
    'variety_plus',
    'legacy_uc',
    'auto_position',
    'use_coords',
  };

  static const Set<String> _nullableMetadataSettingKeys = {
    'deliberate_euler_ancestral_bug',
    'prefer_brownian',
    'straight_alpha',
    'tag_hint_qt',
    'tag_hint_uc_preset',
    'tag_hint_transparent_background',
  };

  static Map<String, dynamic> _metadataSettingsJson(
    Map<String, dynamic> metadata, {
    String? model,
  }) {
    final result = <String, dynamic>{};
    for (final key in _metadataSettingKeys) {
      if (!metadata.containsKey(key)) continue;
      final value = metadata[key];
      if (value == null && _nullableMetadataSettingKeys.contains(key)) {
        result[key] = null;
        continue;
      }
      if (key == 'sizes' && value is List) {
        final sizes = value
            .whereType<Map>()
            .where(
              (entry) => entry['width'] is num && entry['height'] is num,
            )
            .map(
              (entry) => <String, dynamic>{
                'width': entry['width'],
                'height': entry['height'],
              },
            )
            .toList(growable: false);
        if (sizes.isNotEmpty) result[key] = sizes;
        continue;
      }
      if (_isValidMetadataSetting(key, value)) result[key] = value;
    }
    if (metadata.containsKey('quality_boost') &&
        metadata['quality_boost'] is bool) {
      result['qualityToggle'] = metadata['quality_boost'];
      result.remove('quality_boost');
    }
    // NovelAI stores Variety+ as the computed sigma threshold in generated
    // image metadata. A missing/null threshold means the switch was off. Keep
    // accepting the app's own explicit boolean for compatibility JSON.
    result['variety_plus'] = metadata.containsKey('skip_cfg_above_sigma')
        ? metadata['skip_cfg_above_sigma'] is num
        : metadata['variety_plus'] == true;
    final v4Prompt = metadata['v4_prompt'];
    if (v4Prompt is Map && v4Prompt['use_coords'] is bool) {
      result['auto_position'] = !(v4Prompt['use_coords'] as bool);
    }
    final v4NegativePrompt = metadata['v4_negative_prompt'];
    if (!result.containsKey('legacy_uc') &&
        v4NegativePrompt is Map &&
        v4NegativePrompt['legacy_uc'] is bool) {
      result['legacy_uc'] = v4NegativePrompt['legacy_uc'];
    }
    if (model != null && model.isNotEmpty) result['model'] = model;
    return result;
  }

  static Map<String, dynamic> _metadataSeedJson(
    Map<String, dynamic> metadata,
  ) {
    if (metadata['seed'] is num) return {'seed': metadata['seed']};
    if (metadata['random_seed'] is bool) {
      return {'random_seed': metadata['random_seed']};
    }
    // Generated images always represent one concrete seed. If it is absent,
    // do not inherit an unrelated fixed seed from the current profile.
    return const {'random_seed': true};
  }

  static bool _isValidMetadataSetting(String key, Object? value) {
    if (value == null) return false;
    if (const {'sampler', 'noise_schedule'}.contains(key)) {
      return value is String;
    }
    if (const {
      'width',
      'height',
      'scale',
      'steps',
      'n_samples',
      'ucPreset',
      'controlnet_strength',
      'uncond_scale',
      'cfg_rescale',
      'tag_hint_qt',
      'tag_hint_uc_preset',
    }.contains(key)) {
      return value is num;
    }
    return value is bool;
  }

  static String _normalizeImportedTextPrompt(
    String value,
    Map<String, dynamic> metadata, {
    required String targetModel,
    bool includeCharacters = true,
  }) {
    if (!targetModel.contains('diffusion-5')) return value;
    final v4 = metadata['v4_prompt'];
    final caption = v4 is Map ? v4['caption'] : null;
    final rawCharacters = caption is Map ? caption['char_captions'] : null;
    final sourceCharacters = rawCharacters is List
        ? rawCharacters
        : metadata['characterPrompts'] is List
            ? metadata['characterPrompts'] as List
            : const [];
    final characters = <TextRenderingCharacter>[];
    for (final raw in sourceCharacters) {
      if (raw is! Map) continue;
      final prompt = raw['char_caption'] ?? raw['prompt'];
      if (prompt is! String) continue;
      final centers = raw['centers'];
      final point =
          centers is List && centers.isNotEmpty ? centers.first : raw['center'];
      final x = point is Map ? point['x'] : null;
      final y = point is Map ? point['y'] : null;
      characters.add(TextRenderingCharacter(
        prompt: prompt,
        center:
            Point(x is num ? x.toDouble() : .5, y is num ? y.toDouble() : .5),
      ));
    }
    final useCoords = v4 is Map && v4['use_coords'] == true;
    final normalized = NovelAiTextRendering.removeAutomaticBlock(
      value,
      characters,
      useCoords: useCoords,
    );
    if (normalized == value) return value;
    // A prompt-only selection must not silently discard dialogue whose only
    // source is an excluded character. Still verify against the full source
    // first, so a manual block cannot be misclassified by a partial selection.
    if (!includeCharacters &&
        NovelAiTextRendering.removeAutomaticBlock(
              value,
              const [],
              useCoords: useCoords,
            ) !=
            normalized) {
      return value;
    }
    return normalized;
  }

  static String _prepareImportedPrompt(String value, bool cleanImports) {
    if (!cleanImports) return value;
    return value
        .replaceAll(RegExp(r'[\[\]{}]'), '')
        .replaceAll(RegExp(r',\s*'), ', ')
        .trim();
  }

  static String _appendPromptText(String existing, String imported) {
    final left = existing.trim().replaceFirst(RegExp(r'[,\s]+$'), '');
    final right = imported.trim().replaceFirst(RegExp(r'^[,\s]+'), '');
    if (left.isEmpty) return right;
    if (right.isEmpty) return left;
    return '$left, $right';
  }

  static List<CharacterConfig>? _metadataCharacters(
    Map<String, dynamic> json, {
    String? model,
  }) {
    final v4Prompt = json['v4_prompt'];
    final v4Negative = json['v4_negative_prompt'];
    List<dynamic>? positives;
    List<dynamic>? negatives;
    if (v4Prompt is Map && v4Prompt['caption'] is Map) {
      final value = (v4Prompt['caption'] as Map)['char_captions'];
      if (value is List) positives = value;
    }
    if (v4Negative is Map && v4Negative['caption'] is Map) {
      final value = (v4Negative['caption'] as Map)['char_captions'];
      if (value is List) negatives = value;
    }
    final legacyCharacters = json['characterPrompts'];
    if (positives == null && legacyCharacters is List) {
      positives = legacyCharacters;
    }
    if (positives == null) return null;
    // V5 free-positioning metadata stores the character as a continuous
    // normalized point; preserve it as freeCenter instead of quantizing to a
    // legacy grid cell so the point lands back on the free canvas. V4 also
    // carries use_coords:true but with quantized grid centers, so it must keep
    // using the legacy grid position.
    final v5 = _isV5Metadata(json, model: model);
    final useCoords = v5 && v4Prompt is Map && v4Prompt['use_coords'] == true;
    final result = <CharacterConfig>[];
    for (final (index, raw) in positives.indexed) {
      if (raw is! Map) continue;
      final positive =
          raw['char_caption'] ?? raw['prompt'] ?? raw['caption'] ?? '';
      final negativeRaw =
          index < (negatives?.length ?? 0) ? negatives![index] : null;
      final negative = negativeRaw is Map
          ? negativeRaw['char_caption'] ??
              negativeRaw['uc'] ??
              negativeRaw['caption'] ??
              ''
          : raw['uc'] ?? '';
      final centerRaw =
          raw['centers'] is List && (raw['centers'] as List).isNotEmpty
              ? (raw['centers'] as List).first
              : raw['center'];
      result.add(
        CharacterConfig(
          positions: useCoords ? [] : [_positionFromMetadata(centerRaw)],
          freeCenter: useCoords ? _freeCenterFromMetadata(centerRaw) : null,
          positivePromptConfig: fixedPromptConfig(positive.toString()),
          negativePromptConfig: fixedPromptConfig(
            negative.toString(),
            negative: true,
          ),
          gender: CharacterConfig.genderUnset,
          enabled: true,
        ),
      );
    }
    return result;
  }

  static Point<int> _positionFromMetadata(dynamic raw) {
    if (raw is! Map) return CharacterConfig.defaultPosition;
    int nearest(dynamic value) {
      final number = value is num ? value.toDouble() : 0.5;
      var best = 3;
      var distance = double.infinity;
      for (final entry in doubleMapping.entries) {
        final candidate = (entry.value - number).abs();
        if (candidate < distance) {
          best = entry.key;
          distance = candidate;
        }
      }
      return best;
    }

    return Point<int>(nearest(raw['x']), nearest(raw['y']));
  }

  static bool _isV5Metadata(Map<String, dynamic> json, {String? model}) {
    if (model?.contains('diffusion-5') == true) return true;
    final name = json['model_name'];
    if (name is String && name.contains('V5')) return true;
    if (json['model_hash'] == '0ADF9AB7') return true;
    return false;
  }

  static Point<double>? _freeCenterFromMetadata(dynamic raw) {
    if (raw is! Map) return null;
    final x = raw['x'];
    final y = raw['y'];
    if (x is! num || y is! num) return null;
    return Point<double>(
      x.toDouble().clamp(0.0, 1.0),
      y.toDouble().clamp(0.0, 1.0),
    );
  }

  static PromptConfig _negativePromptConfigFromLegacy(String value) {
    return PromptConfig(
      selectionMethod: 'all',
      shuffled: false,
      comment: '负面内容',
      strs: value.isEmpty ? [] : [value],
      prompts: [],
    );
  }

  static PromptConfig _negativePromptConfigFromJson(Map<String, dynamic> json) {
    final config = PromptConfig.fromJson(json);
    if (config.comment == '反向提示词') {
      config.comment = '负面内容';
    }
    return config;
  }
}
