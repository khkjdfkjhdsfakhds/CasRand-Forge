import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';

enum PromptMode { random, fixed }

/// One complete, independently persisted set of generation inputs.
///
/// Random and fixed modes deliberately own separate instances of every field
/// here. Switching mode never copies or clears values from the other profile.
class GenerationProfile {
  PromptConfig rootPromptConfig;
  PromptConfig negativePromptConfig;
  List<CharacterConfig> characterConfigList;
  List<PromptConfig> savedPromptConfigList;
  ParamConfig paramConfig;
  int generationCount;
  int generationIntervalSec;
  bool lockToAllCombinations;

  GenerationProfile({
    required this.rootPromptConfig,
    required this.negativePromptConfig,
    required this.characterConfigList,
    required this.savedPromptConfigList,
    required this.paramConfig,
    this.generationCount = 0,
    this.generationIntervalSec = 2,
    this.lockToAllCombinations = false,
  });

  GenerationProfile copy() => GenerationProfile.fromJson(toJson());

  /// [includeSaved] is false for prompt schemes: they all share one saved
  /// config list, which is persisted once by [PayloadConfig].
  Map<String, dynamic> toJson({bool includeSaved = true}) {
    return {
      'prompt_config': rootPromptConfig.toJson(),
      'negative_prompt_config': negativePromptConfig.toJson(),
      'character_config':
          characterConfigList.map((config) => config.toJson()).toList(),
      if (includeSaved)
        'saved_config':
            savedPromptConfigList.map((config) => config.toJson()).toList(),
      'param_config': paramConfig.toJson(),
      'generation_count': generationCount,
      'generation_interval': generationIntervalSec,
      'lock_to_all_combinations': lockToAllCombinations,
    };
  }

  factory GenerationProfile.fromJson(
    Map<String, dynamic> json, {
    int defaultGenerationCount = 0,
    int defaultGenerationIntervalSec = 2,
    bool defaultLockToAllCombinations = false,
  }) {
    final rawChars = json['character_config'];
    final characters = (rawChars is List ? rawChars : const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(CharacterConfig.fromJson)
        .toList();
    final rawSaved = json['saved_config'];
    final saved = (rawSaved is List ? rawSaved : const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(PromptConfig.fromJson)
        .toList();
    final rawPrompt = json['prompt_config'];
    final rawNegative = json['negative_prompt_config'];
    final rawParam = json['param_config'];
    return GenerationProfile(
      rootPromptConfig: PromptConfig.fromJson(
        rawPrompt is Map<String, dynamic> ? rawPrompt : _emptyPromptJson(),
      ),
      negativePromptConfig: PromptConfig.fromJson(
        rawNegative is Map<String, dynamic>
            ? rawNegative
            : _emptyPromptJson(comment: '负面内容'),
      ),
      characterConfigList: characters,
      savedPromptConfigList: saved,
      paramConfig: ParamConfig.fromJson(
        rawParam is Map<String, dynamic> ? rawParam : const {},
      ),
      generationCount:
          json['generation_count'] as int? ?? defaultGenerationCount,
      generationIntervalSec:
          json['generation_interval'] as int? ?? defaultGenerationIntervalSec,
      lockToAllCombinations: json['lock_to_all_combinations'] as bool? ??
          defaultLockToAllCombinations,
    );
  }

  static Map<String, dynamic> _emptyPromptJson({
    String comment = '提示词',
  }) {
    return PromptConfig(
      selectionMethod: 'all',
      shuffled: false,
      comment: comment,
      strs: [],
      prompts: [],
    ).toJson();
  }
}

/// A named dual-mode prompt scheme owning both an independent random profile
/// and an independent per-scheme fixed profile, along with its remembered mode.
class PromptScheme {
  String name;
  PromptMode mode;
  GenerationProfile profile;
  GenerationProfile fixedProfile;

  PromptScheme({
    required this.name,
    this.mode = PromptMode.random,
    required this.profile,
    GenerationProfile? fixedProfile,
  }) : fixedProfile = fixedProfile ?? defaultFixedProfileFrom(profile);

  GenerationProfile get activeProfile =>
      mode == PromptMode.fixed ? fixedProfile : profile;

  /// Creates an independent fixed profile initialized from [source]'s direct
  /// parameters and `paramConfig.negativePrompt` without rolling random
  /// negative prompt trees or advancing sequential state.
  static GenerationProfile defaultFixedProfileFrom(GenerationProfile source) {
    final directNegative = source.paramConfig.negativePrompt;
    return GenerationProfile(
      rootPromptConfig: PromptConfig(
        selectionMethod: 'all',
        shuffled: false,
        comment: '提示词',
        strs: [],
        prompts: [],
      ),
      negativePromptConfig: PromptConfig(
        selectionMethod: 'all',
        shuffled: false,
        comment: '负面内容',
        strs: directNegative.trim().isEmpty ? [] : [directNegative],
        prompts: [],
      ),
      characterConfigList: [],
      savedPromptConfigList: [],
      paramConfig: ParamConfig.fromJson(source.paramConfig.toJson()),
      generationCount: 1,
      generationIntervalSec: source.generationIntervalSec,
      lockToAllCombinations: false,
    );
  }

  /// The current scheme's random profile is stored at the top level of the
  /// configuration document, so its entry carries name, mode, and its
  /// per-scheme fixed profile without duplicating the random fields.
  Map<String, dynamic> toJson({required bool current}) => {
        'name': name,
        'mode': mode.name,
        if (!current) ...profile.toJson(includeSaved: false),
        'fixed_profile': fixedProfile.toJson(includeSaved: false),
      };
}

String defaultPromptSchemeName(int number) => '方案 $number';

enum PromptSchemeNameError { empty, duplicate }
