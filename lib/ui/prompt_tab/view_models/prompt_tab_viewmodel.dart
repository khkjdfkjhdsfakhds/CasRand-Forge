import 'package:flutter/foundation.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/core/constants/parameters.dart';

class PromptTabViewmodel extends ChangeNotifier {
  final PayloadConfig? payloadConfig;

  /// When set, this view edits that prompt scheme whether or not it is the
  /// one generating. Otherwise it follows the active profile.
  final GenerationProfile? profile;
  final PromptMode? mode;
  final bool showFixedBanner;
  final PromptConfig? _promptConfig;
  final PromptConfig? _negativePromptConfig;
  final List<CharacterConfig>? _characterConfigList;
  final List<PromptConfig>? _savedConfigList;
  final ParamConfig? _paramConfig;

  PromptConfig get promptConfig =>
      profile?.rootPromptConfig ??
      payloadConfig?.rootPromptConfig ??
      _promptConfig!;
  PromptConfig get negativePromptConfig =>
      profile?.negativePromptConfig ??
      payloadConfig?.negativePromptConfig ??
      _negativePromptConfig!;
  List<CharacterConfig> get characterConfigList =>
      profile?.characterConfigList ??
      payloadConfig?.characterConfigList ??
      _characterConfigList!;
  List<PromptConfig> get savedConfigList =>
      payloadConfig?.sharedSavedPromptConfigList ??
      profile?.savedPromptConfigList ??
      _savedConfigList!;
  ParamConfig get paramConfig =>
      profile?.paramConfig ?? payloadConfig?.paramConfig ?? _paramConfig!;
  bool get isFixedMode => mode != null
      ? mode == PromptMode.fixed
      : (profile == null && payloadConfig?.promptMode == PromptMode.fixed);
  bool get isMediumEffort => isMediumEffortModel(paramConfig.model);
  bool get promptAutocompleteEnabled =>
      payloadConfig?.settings.promptAutocompleteEnabled ?? true;
  bool get swapEnterAndShiftEnter =>
      payloadConfig?.settings.swapEnterAndShiftEnter ?? false;
  String get fixedPromptText =>
      promptConfig.strs.isEmpty ? '' : promptConfig.strs.first;
  String get fixedNegativePromptText =>
      negativePromptConfig.strs.isEmpty ? '' : negativePromptConfig.strs.first;

  String fixedCharacterPromptText(int index) {
    final config = characterConfigList[index].positivePromptConfig;
    return config.strs.isEmpty ? '' : config.strs.first;
  }

  String fixedCharacterNegativePromptText(int index) {
    final config = characterConfigList[index].negativePromptConfig;
    return config.strs.isEmpty ? '' : config.strs.first;
  }

  PromptTabViewmodel({
    this.payloadConfig,
    this.profile,
    this.mode,
    this.showFixedBanner = true,
    PromptConfig? promptConfig,
    PromptConfig? negativePromptConfig,
    List<CharacterConfig>? characterConfigList,
    List<PromptConfig>? savedConfigList,
    ParamConfig? paramConfig,
  })  : _promptConfig = promptConfig,
        _negativePromptConfig = negativePromptConfig,
        _characterConfigList = characterConfigList,
        _savedConfigList = savedConfigList,
        _paramConfig = paramConfig,
        assert(
          payloadConfig != null ||
              (promptConfig != null &&
                  negativePromptConfig != null &&
                  characterConfigList != null &&
                  savedConfigList != null &&
                  paramConfig != null),
        );

  void promptModeChanged() => notifyListeners();

  /// Refreshes prompt cards after a nested character editor changes a shared
  /// character configuration.
  void notifyConfigChanged() => notifyListeners();

  void setFixedPrompt(String value) {
    final target = profile ?? payloadConfig?.activeProfile;
    if (!isFixedMode || target == null) return;
    target.rootPromptConfig = PayloadConfig.fixedPromptConfig(value);
  }

  void setFixedNegativePrompt(String value) {
    final target = profile ?? payloadConfig?.activeProfile;
    if (!isFixedMode || target == null) return;
    target.negativePromptConfig =
        PayloadConfig.fixedPromptConfig(value, negative: true);
    target.paramConfig.negativePrompt = value;
  }

  void setFixedCharacterPrompt(int index, String value) {
    characterConfigList[index].positivePromptConfig =
        PayloadConfig.fixedPromptConfig(value);
  }

  void setFixedCharacterNegativePrompt(int index, String value) {
    characterConfigList[index].negativePromptConfig =
        PayloadConfig.fixedPromptConfig(value, negative: true);
  }

  void renameCharacter(CharacterConfig character, String value) {
    if (!characterConfigList.contains(character) || character.name == value) {
      return;
    }
    character.name = value;
    notifyListeners();
  }

  void setCharacterEnabled(int index, bool value) {
    characterConfigList[index].enabled = value;
    notifyListeners();
  }

  void reorderCharacter(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) {
      newIndex -= 1;
    }
    var item = characterConfigList.removeAt(oldIndex);
    characterConfigList.insert(newIndex, item);
    notifyListeners();
  }

  void reorderCharacterAdjusted(int oldIndex, int newIndex) {
    final item = characterConfigList.removeAt(oldIndex);
    characterConfigList.insert(newIndex, item);
    notifyListeners();
  }

  void removeCharacter(int index) {
    characterConfigList.removeAt(index);
    notifyListeners();
  }

  void setAutoPosition(bool value) {
    paramConfig.autoPosition = value;
    for (final character in characterConfigList) {
      if (value && character.freeCenter != null) {
        character.rememberedFreeCenter = character.freeCenter;
        character.freeCenter = null;
      } else if (!value &&
          character.freeCenter == null &&
          character.rememberedFreeCenter != null) {
        character.freeCenter = character.rememberedFreeCenter;
      }
      if (!value &&
          character.positions.isEmpty &&
          character.freeCenter == null) {
        character.positions = [CharacterConfig.defaultPosition];
      }
    }
    notifyListeners();
  }

  int get maxCharacters => paramConfig.model.contains('diffusion-5') ? 23 : 6;
  bool get canAddCharacter => characterConfigList.length < maxCharacters;

  void addCharacter() {
    if (!canAddCharacter) return;
    characterConfigList.add(CharacterConfig.fromEmpty());
    notifyListeners();
  }
}
