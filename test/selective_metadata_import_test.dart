import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/generation_size.dart';
import 'package:nai_casrand/data/models/metadata_import_options.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:nai_casrand/data/use_cases/generate_payload_use_case.dart';

PayloadConfig _config() {
  final config = PayloadConfig(
    rootPromptConfig: PromptConfig(strs: ['random prompt'], prompts: []),
    negativePromptConfig: PromptConfig(strs: ['random negative'], prompts: []),
    characterConfigList: [],
    savedPromptConfigList: [],
    paramConfig: ParamConfig(
      model: 'nai-diffusion-5-full',
      steps: 18,
      randomSeed: true,
      seed: 7,
    ),
    settings: Settings.fromJson({}),
    overridePrompt: 'existing fixed',
    useOverridePrompt: false,
    useCharacterPromptWithOverride: false,
  );
  config.fixedProfile.negativePromptConfig = PayloadConfig.fixedPromptConfig(
      'existing fixed negative',
      negative: true);
  config.fixedProfile.paramConfig
    ..negativePrompt = 'existing fixed negative'
    ..steps = 12
    ..randomSeed = false
    ..seed = 111;
  return config;
}

void main() {
  test('selective metadata import changes only chosen fixed categories', () {
    final config = _config();
    final randomBefore = config.randomProfile.toJson();

    final availability = config.metadataImportAvailability(
      {
        'uc': 'imported negative',
        'steps': 30,
        'seed': 999,
        'width': 1024,
        'height': 1024,
      },
      prompt: 'imported positive',
      model: 'nai-diffusion-4-5-full',
    );
    expect(availability.prompt, isTrue);
    expect(availability.undesiredContent, isTrue);
    expect(availability.settings, isTrue);
    expect(availability.seed, isTrue);
    expect(availability.characters, isTrue);

    config.importMetadataSelectively(
      {
        'uc': 'imported negative',
        'steps': 30,
        'seed': 999,
        'width': 1024,
        'height': 1024,
      },
      prompt: 'imported positive',
      model: 'nai-diffusion-4-5-full',
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: false,
        characters: false,
        settings: true,
        seed: false,
      ),
    );

    expect(config.promptMode, PromptMode.fixed);
    expect(config.fixedProfile.rootPromptConfig.strs, ['imported positive']);
    expect(
      config.fixedProfile.negativePromptConfig.strs,
      ['existing fixed negative'],
    );
    expect(config.fixedProfile.paramConfig.steps, 30);
    expect(config.fixedProfile.paramConfig.model, 'nai-diffusion-4-5-full');
    expect(config.fixedProfile.paramConfig.seed, 111);
    expect(config.fixedProfile.paramConfig.randomSeed, isFalse);
    expect(config.fixedProfile.characterConfigList, isEmpty);
    expect(config.randomProfile.toJson(), randomBefore);
  });

  test('append and clean affect only newly imported prompt text', () {
    final config = _config();
    config.fixedProfile.characterConfigList = [
      CharacterConfig(
        positions: const [],
        positivePromptConfig:
            PayloadConfig.fixedPromptConfig('existing character'),
        negativePromptConfig:
            PayloadConfig.fixedPromptConfig('existing character negative'),
        gender: CharacterConfig.genderUnset,
        enabled: true,
      ),
    ];

    config.importMetadataSelectively(
      {
        'uc': '{new negative},[artifact]',
        'characterPrompts': [
          {
            'prompt': '{new character},[blue eyes]',
            'uc': '[bad hands],lowres',
          },
        ],
      },
      prompt: '{new subject},[best quality]',
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: true,
        characters: true,
        settings: false,
        seed: false,
        append: true,
        cleanImports: true,
      ),
    );

    expect(
      config.fixedProfile.rootPromptConfig.strs,
      ['existing fixed, new subject, best quality'],
    );
    expect(
      config.fixedProfile.negativePromptConfig.strs,
      ['existing fixed negative, new negative, artifact'],
    );
    expect(config.fixedProfile.characterConfigList, hasLength(2));
    expect(
      config.fixedProfile.characterConfigList.last.positivePromptConfig.strs,
      ['new character, blue eyes'],
    );
    expect(
      config.fixedProfile.characterConfigList.last.negativePromptConfig.strs,
      ['bad hands, lowres'],
    );
  });

  test('explicit empty metadata character lists clear existing characters', () {
    final config = _config();
    config.fixedProfile.characterConfigList = [
      CharacterConfig(
        positions: const [],
        positivePromptConfig:
            PayloadConfig.fixedPromptConfig('stale character'),
        negativePromptConfig:
            PayloadConfig.fixedPromptConfig('stale character negative'),
        gender: CharacterConfig.genderUnset,
        enabled: true,
      ),
    ];
    const metadata = {
      'seed': 246813579,
      'v4_prompt': {
        'caption': {
          'base_caption': 'solo subject',
          'char_captions': <Object>[],
        },
        'use_coords': false,
      },
      'v4_negative_prompt': {
        'caption': {
          'base_caption': 'lowres',
          'char_captions': <Object>[],
        },
      },
    };

    final availability = config.metadataImportAvailability(metadata);
    expect(availability.characters, isTrue);

    final loaded = config.importMetadataSelectively(
      metadata,
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: true,
        characters: true,
        settings: true,
        seed: true,
      ),
    );

    expect(loaded, greaterThan(0));
    expect(config.fixedProfile.characterConfigList, isEmpty);
    expect(config.fixedProfile.paramConfig.randomSeed, isFalse);
    expect(config.fixedProfile.paramConfig.seed, 246813579);
  });

  test('V5 metadata import reproduces every generation-effective field', () {
    final original = _config();
    original
      ..promptMode = PromptMode.fixed
      ..fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('base prompt')
      ..fixedProfile.negativePromptConfig =
          PayloadConfig.fixedPromptConfig('negative prompt', negative: true)
      ..fixedProfile.characterConfigList = [
        CharacterConfig(
          positions: const [],
          freeCenter: const Point<double>(0.244, 0.541),
          positivePromptConfig:
              PayloadConfig.fixedPromptConfig('character prompt'),
          negativePromptConfig: PayloadConfig.fixedPromptConfig(
            'character negative',
            negative: true,
          ),
          gender: CharacterConfig.genderUnset,
          enabled: true,
        ),
      ]
      ..fixedProfile.paramConfig = ParamConfig(
        model: 'nai-diffusion-5-full',
        sizes: const [GenerationSize(width: 1024, height: 1024)],
        scale: 6.25,
        sampler: 'k_dpmpp_2m',
        steps: 41,
        randomSeed: false,
        seed: 246813579,
        nSamples: 2,
        dynamicThresholding: true,
        controlNetStrength: 0.75,
        legacy: true,
        uncondScale: 0.5,
        cfgRescale: 0.35,
        noiseSchedule: 'exponential',
        varietyPlus: true,
        deliberateEulerAncestralBug: false,
        preferBrownian: true,
        straightAlpha: false,
        tagHintQt: 1,
        tagHintUcPreset: 2,
        transparentBackground: true,
        autoPosition: false,
        legacyUc: true,
      );
    final originalPayload = GeneratePayloadUseCase(payloadConfig: original)();
    final metadata = Map<String, dynamic>.from(
      originalPayload.payload['parameters'] as Map<String, dynamic>,
    )
      ..['model_name'] = 'NovelAI Diffusion V5'
      ..['model_hash'] = '0ADF9AB7';

    final imported = _config();
    imported.importMetadataSelectively(
      metadata,
      prompt: originalPayload.payload['input'] as String,
      model: originalPayload.payload['model'] as String,
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: true,
        characters: true,
        settings: true,
        seed: true,
      ),
    );
    final importedPayload = GeneratePayloadUseCase(payloadConfig: imported)();

    expect(importedPayload.payload, originalPayload.payload);
  });

  test('missing metadata fields reset stale values instead of inheriting them',
      () {
    final config = _config();
    config.fixedProfile
      ..characterConfigList = [
        CharacterConfig(
          positions: const [],
          positivePromptConfig: PayloadConfig.fixedPromptConfig('stale role'),
          negativePromptConfig: PayloadConfig.fixedPromptConfig(
            'stale role negative',
            negative: true,
          ),
          gender: CharacterConfig.genderUnset,
          enabled: true,
        ),
      ]
      ..paramConfig = ParamConfig(
        model: 'nai-diffusion-5-full',
        steps: 49,
        scale: 9.5,
        randomSeed: false,
        seed: 987654321,
        varietyPlus: true,
        transparentBackground: true,
        legacyV3Extend: true,
      );
    config
      ..i2iEnabled = true
      ..vibeEnabled = true
      ..preciseReferenceEnabled = true;

    final loaded = config.importMetadataSelectively(
      const {'width': 832, 'height': 1216},
      model: 'nai-diffusion-5-full',
      options: const MetadataImportOptions(
        prompt: false,
        undesiredContent: true,
        characters: true,
        settings: true,
        seed: true,
      ),
    );

    expect(loaded, greaterThan(0));
    expect(config.fixedProfile.characterConfigList, isEmpty);
    expect(config.fixedProfile.paramConfig.steps, 23);
    expect(config.fixedProfile.paramConfig.scale, 7.0);
    expect(config.fixedProfile.paramConfig.varietyPlus, isFalse);
    expect(config.fixedProfile.paramConfig.transparentBackground, isFalse);
    expect(config.fixedProfile.paramConfig.legacyV3Extend, isFalse);
    expect(config.fixedProfile.paramConfig.randomSeed, isTrue);
    expect(config.i2iEnabled, isFalse);
    expect(config.vibeEnabled, isFalse);
    expect(config.preciseReferenceEnabled, isFalse);
  });

  test('missing positive prompt clears stale fixed prompt by default', () {
    final config = _config();
    const metadata = {'width': 832, 'height': 1216};

    final availability = config.metadataImportAvailability(metadata);
    expect(availability.prompt, isTrue);

    config.importMetadataSelectively(
      metadata,
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: false,
        characters: false,
        settings: false,
        seed: false,
      ),
    );

    expect(config.fixedProfile.rootPromptConfig.strs, isEmpty);
  });

  test('resolved V5 model preserves free character centers without model tags',
      () {
    final config = _config();
    const metadata = {
      'v4_prompt': {
        'use_coords': true,
        'caption': {
          'base_caption': 'base',
          'char_captions': [
            {
              'char_caption': 'character',
              'centers': [
                {'x': 0.244, 'y': 0.541},
              ],
            },
          ],
        },
      },
    };

    config.importMetadataSelectively(
      metadata,
      model: 'nai-diffusion-5-curated',
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: false,
        characters: true,
        settings: true,
        seed: false,
      ),
    );

    final character = config.fixedProfile.characterConfigList.single;
    expect(character.positions, isEmpty);
    expect(character.freeCenter, const Point<double>(0.244, 0.541));
  });

  test('explicit null metadata clears nullable V5 settings', () {
    final config = _config();
    config.fixedProfile.paramConfig = ParamConfig(
      model: 'nai-diffusion-5-full',
      randomSeed: false,
      seed: 42,
      varietyPlus: true,
      transparentBackground: true,
      deliberateEulerAncestralBug: false,
      preferBrownian: true,
      straightAlpha: false,
      tagHintQt: 3,
      tagHintUcPreset: 2,
    );

    config.importMetadataSelectively(
      const {
        'skip_cfg_above_sigma': null,
        'tag_hint_transparent_background': null,
        'deliberate_euler_ancestral_bug': null,
        'prefer_brownian': null,
        'straight_alpha': null,
        'tag_hint_qt': null,
        'tag_hint_uc_preset': null,
      },
      model: 'nai-diffusion-5-full',
      options: const MetadataImportOptions(
        prompt: false,
        undesiredContent: false,
        characters: false,
        settings: true,
        seed: false,
      ),
    );

    final imported = config.fixedProfile.paramConfig;
    expect(imported.varietyPlus, isFalse);
    expect(imported.transparentBackground, isFalse);
    expect(imported.deliberateEulerAncestralBug, isNull);
    expect(imported.preferBrownian, isNull);
    expect(imported.straightAlpha, isNull);
    expect(imported.tagHintQt, isNull);
    expect(imported.tagHintUcPreset, isNull);
    expect(imported.randomSeed, isFalse);
    expect(imported.seed, 42);
  });

  test('transparent metadata keeps the original tag order without duplicates',
      () {
    final config = _config();
    const prompt =
        'subject, transparent background, very aesthetic, masterpiece';

    config.importMetadataSelectively(
      const {
        'seed': 123,
        'tag_hint_transparent_background': true,
      },
      prompt: prompt,
      model: 'nai-diffusion-5-curated',
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: false,
        characters: false,
        settings: true,
        seed: true,
      ),
    );

    final payload = GeneratePayloadUseCase(payloadConfig: config)().payload;
    expect(payload['input'], prompt);
    expect(
      (payload['parameters'] as Map)['tag_hint_transparent_background'],
      isTrue,
    );
  });

  test('server quality_boost alias imports the legacy quality setting', () {
    final config = _config();

    config.importMetadataSelectively(
      const {'quality_boost': true},
      model: 'nai-diffusion-4-5-full',
      options: const MetadataImportOptions(
        prompt: false,
        undesiredContent: false,
        characters: false,
        settings: true,
        seed: false,
      ),
    );

    expect(config.fixedProfile.paramConfig.qualityToggle, isTrue);
  });

  test('V4.5 metadata import reproduces the complete generation request', () {
    final original = _config();
    original
      ..promptMode = PromptMode.fixed
      ..fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('v4 base')
      ..fixedProfile.negativePromptConfig =
          PayloadConfig.fixedPromptConfig('v4 negative', negative: true)
      ..fixedProfile.characterConfigList = [
        CharacterConfig(
          positions: const [Point<int>(2, 4)],
          positivePromptConfig: PayloadConfig.fixedPromptConfig('v4 character'),
          negativePromptConfig: PayloadConfig.fixedPromptConfig(
            'v4 character negative',
            negative: true,
          ),
          gender: CharacterConfig.genderUnset,
          enabled: true,
        ),
      ]
      ..fixedProfile.paramConfig = ParamConfig(
        model: 'nai-diffusion-4-5-full',
        sizes: const [GenerationSize(width: 832, height: 1216)],
        scale: 5.5,
        sampler: 'k_euler',
        steps: 23,
        randomSeed: false,
        seed: 13579,
        nSamples: 2,
        ucPreset: 1,
        qualityToggle: true,
        dynamicThresholding: true,
        controlNetStrength: 0.8,
        cfgRescale: 0.2,
        noiseSchedule: 'karras',
        varietyPlus: true,
        deliberateEulerAncestralBug: false,
        preferBrownian: true,
        legacyV3Extend: true,
        autoPosition: false,
        legacyUc: true,
      );
    final expected = GeneratePayloadUseCase(payloadConfig: original)();
    final metadata = Map<String, dynamic>.from(
      expected.payload['parameters'] as Map<String, dynamic>,
    );

    final imported = _config();
    imported.importMetadataSelectively(
      metadata,
      prompt: expected.payload['input'] as String,
      model: expected.payload['model'] as String,
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: true,
        characters: true,
        settings: true,
        seed: true,
      ),
    );

    expect(
      GeneratePayloadUseCase(payloadConfig: imported)().payload,
      expected.payload,
    );
  });

  test('V3 metadata import reproduces the complete generation request', () {
    final original = _config();
    original
      ..promptMode = PromptMode.fixed
      ..fixedProfile.rootPromptConfig =
          PayloadConfig.fixedPromptConfig('v3 base')
      ..fixedProfile.negativePromptConfig =
          PayloadConfig.fixedPromptConfig('v3 negative', negative: true)
      ..fixedProfile.characterConfigList = []
      ..fixedProfile.paramConfig = ParamConfig(
        model: 'nai-diffusion-3',
        sizes: const [GenerationSize(width: 1216, height: 832)],
        scale: 6.0,
        sampler: 'k_dpmpp_sde',
        steps: 37,
        randomSeed: false,
        seed: 97531,
        nSamples: 3,
        ucPreset: 3,
        qualityToggle: true,
        sm: true,
        smDyn: false,
        dynamicThresholding: true,
        controlNetStrength: 0.65,
        legacy: true,
        cfgRescale: 0.4,
        noiseSchedule: 'exponential',
        varietyPlus: true,
        legacyV3Extend: true,
      );
    final expected = GeneratePayloadUseCase(payloadConfig: original)();
    final metadata = Map<String, dynamic>.from(
      expected.payload['parameters'] as Map<String, dynamic>,
    );

    final imported = _config();
    imported.importMetadataSelectively(
      metadata,
      prompt: expected.payload['input'] as String,
      model: expected.payload['model'] as String,
      options: const MetadataImportOptions(
        prompt: true,
        undesiredContent: true,
        characters: true,
        settings: true,
        seed: true,
      ),
    );

    expect(
      GeneratePayloadUseCase(payloadConfig: imported)().payload,
      expected.payload,
    );
  });

  test(
      'degenerate invalid metadata inputs are strict no-ops across full, selective, param-only, and availability checks',
      () {
    final degenerateInputs =
        <({String label, Map<String, dynamic> metadata, String? model})>[
      (
        label: 'invalid steps string',
        metadata: {'steps': 'invalid'},
        model: null
      ),
      (label: 'width without height', metadata: {'width': 1024}, model: null),
      (label: 'height without width', metadata: {'height': 1024}, model: null),
      (label: 'null seed', metadata: {'seed': null}, model: null),
      (
        label: 'empty v4_prompt',
        metadata: {'v4_prompt': <String, dynamic>{}},
        model: null
      ),
      (
        label: 'empty v4_negative_prompt',
        metadata: {'v4_negative_prompt': <String, dynamic>{}},
        model: null,
      ),
      (
        label: 'invalid model info only',
        metadata: {'model_name': 'Unknown', 'model_hash': 'DEAD'},
        model: null,
      ),
      (
        label: 'unrecognized model string',
        metadata: {'model': 'not-a-real-model'},
        model: '   ',
      ),
      (
        label: 'invalid non-map characterPrompts element',
        metadata: {
          'characterPrompts': ['invalid']
        },
        model: null,
      ),
      (
        label: 'empty character object',
        metadata: {
          'characterPrompts': [<String, dynamic>{}]
        },
        model: null,
      ),
      (
        label: 'non-string character prompt and uc types',
        metadata: {
          'characterPrompts': [
            {'prompt': 123, 'uc': <String, dynamic>{}},
          ]
        },
        model: null,
      ),
      (
        label: 'valid character prompt with non-string uc',
        metadata: {
          'characterPrompts': [
            {'prompt': 'girl', 'uc': <String, dynamic>{}},
          ]
        },
        model: null,
      ),
      (
        label: 'character with invalid center coordinates',
        metadata: {
          'characterPrompts': [
            {
              'prompt': 'girl',
              'center': {'x': 'bad', 'y': 0.5}
            },
          ]
        },
        model: null,
      ),
      (
        label: 'character with non-list centers',
        metadata: {
          'characterPrompts': [
            {'prompt': 'girl', 'centers': 'bad'},
          ]
        },
        model: null,
      ),
      (
        label: 'v4 empty char_captions object',
        metadata: {
          'v4_prompt': {
            'caption': {
              'char_captions': [<String, dynamic>{}],
            },
          },
        },
        model: null,
      ),
      (
        label: 'v4 non-string char_caption',
        metadata: {
          'v4_prompt': {
            'caption': {
              'char_captions': [
                {'char_caption': 123}
              ],
            },
          },
        },
        model: null,
      ),
      (
        label: 'v4 non-string negative char_caption',
        metadata: {
          'v4_prompt': {
            'caption': {
              'char_captions': [
                {'char_caption': 'girl'}
              ],
            },
          },
          'v4_negative_prompt': {
            'caption': {
              'char_captions': [
                {'char_caption': 456}
              ],
            },
          },
        },
        model: null,
      ),
      (
        label: 'non-string base input and uc',
        metadata: {'input': 123, 'uc': <String, dynamic>{}},
        model: null,
      ),
      (
        label: 'v4 non-string base_caption',
        metadata: {
          'v4_prompt': {
            'caption': {'base_caption': 123}
          },
          'v4_negative_prompt': {
            'caption': {'base_caption': 456}
          },
        },
        model: null,
      ),
      (
        label: 'empty sizes list',
        metadata: {'sizes': <dynamic>[]},
        model: null,
      ),
      (
        label: 'invalid skip_cfg_above_sigma type',
        metadata: {'skip_cfg_above_sigma': 'bad'},
        model: null,
      ),
    ];

    for (final sample in degenerateInputs) {
      final config = _config()
        ..i2iEnabled = true
        ..vibeEnabled = true
        ..preciseReferenceEnabled = true;
      config.fixedProfile.characterConfigList = [
        CharacterConfig(
          positions: const [],
          positivePromptConfig: PayloadConfig.fixedPromptConfig('keep char'),
          negativePromptConfig:
              PayloadConfig.fixedPromptConfig('keep char neg', negative: true),
          gender: CharacterConfig.genderUnset,
          enabled: true,
        ),
      ];
      final revBefore = config.importedFixedRevision;
      final fixedBefore = config.fixedProfile.toJson();
      var notifications = 0;
      config.addListener(() => notifications++);

      final availability = config.metadataImportAvailability(
        sample.metadata,
        model: sample.model,
      );
      expect(availability.hasAny, isFalse, reason: sample.label);

      expect(
        config.importMetadataToFixedProfile(
          sample.metadata,
          model: sample.model,
        ),
        0,
        reason: sample.label,
      );
      expect(
        config.importMetadataSelectively(
          sample.metadata,
          model: sample.model,
          options: const MetadataImportOptions(
            prompt: true,
            undesiredContent: true,
            characters: true,
            settings: true,
            seed: true,
          ),
        ),
        0,
        reason: sample.label,
      );
      expect(
        config.loadParamJson(sample.metadata),
        0,
        reason: sample.label,
      );
      expect(config.generationTarget, GenerationTarget.schemeRandom,
          reason: sample.label);
      expect(config.importedFixedRevision, revBefore, reason: sample.label);
      expect(notifications, 0, reason: sample.label);
      expect(config.fixedProfile.toJson(), fixedBefore, reason: sample.label);
      expect(config.i2iEnabled, isTrue, reason: sample.label);
      expect(config.vibeEnabled, isTrue, reason: sample.label);
      expect(config.preciseReferenceEnabled, isTrue, reason: sample.label);
    }
  });

  test(
      'selective import checking only an absent settings category on prompt-only metadata is a strict no-op',
      () {
    final config = _config()
      ..i2iEnabled = true
      ..vibeEnabled = true
      ..preciseReferenceEnabled = true;
    final fixedBefore = config.fixedProfile.toJson();
    final revBefore = config.importedFixedRevision;
    var notifications = 0;
    config.addListener(() => notifications++);

    const promptOnly = {'input': 'explicit prompt'};
    final availability = config.metadataImportAvailability(promptOnly);
    expect(availability.prompt, isTrue);
    expect(availability.settings, isFalse);

    final loaded = config.importMetadataSelectively(
      promptOnly,
      options: const MetadataImportOptions(
        prompt: false,
        undesiredContent: false,
        characters: false,
        settings: true,
        seed: false,
      ),
    );

    expect(loaded, 0);
    expect(config.generationTarget, GenerationTarget.schemeRandom);
    expect(config.importedFixedRevision, revBefore);
    expect(notifications, 0);
    expect(config.fixedProfile.toJson(), fixedBefore);
    expect(config.i2iEnabled, isTrue);
    expect(config.vibeEnabled, isTrue);
    expect(config.preciseReferenceEnabled, isTrue);
  });

  test(
      'intentional empty-string and empty-character clears still succeed on explicit inputs',
      () {
    final config = _config();
    config.fixedProfile.characterConfigList = [
      CharacterConfig(
        positions: const [],
        positivePromptConfig: PayloadConfig.fixedPromptConfig('old char'),
        negativePromptConfig:
            PayloadConfig.fixedPromptConfig('old char neg', negative: true),
        gender: CharacterConfig.genderUnset,
        enabled: true,
      ),
    ];

    expect(config.importMetadataToFixedProfile(const {'input': ''}),
        greaterThan(0));
    expect(config.fixedProfile.rootPromptConfig.strs, isEmpty);

    expect(
      config.importMetadataToFixedProfile(const {'characterPrompts': []}),
      greaterThan(0),
    );
    expect(config.fixedProfile.characterConfigList, isEmpty);
  });

  test('mixed valid and invalid character lists keep only valid entries', () {
    final config = _config();

    final loaded = config.importMetadataSelectively(
      const {
        'characterPrompts': [
          <String, dynamic>{},
          {'prompt': 123, 'uc': <String, dynamic>{}},
          'not-a-map',
          {'prompt': 'valid girl', 'uc': 'valid uc'},
          {'char_caption': ''},
          {'uc': 'only uc'},
          {
            'prompt': 'bad coords',
            'center': {'x': 0.5}
          },
          {
            'prompt': 'bad uc',
            'uc': ['list']
          },
        ],
      },
      options: const MetadataImportOptions(
        prompt: false,
        undesiredContent: false,
        characters: true,
        settings: false,
        seed: false,
      ),
    );

    expect(loaded, greaterThan(0));
    final characters = config.fixedProfile.characterConfigList;
    expect(characters, hasLength(3));
    expect(characters[0].positivePromptConfig.strs, ['valid girl']);
    expect(characters[0].negativePromptConfig.strs, ['valid uc']);
    expect(characters[1].positivePromptConfig.strs, isEmpty);
    expect(characters[1].negativePromptConfig.strs, isEmpty);
    expect(characters[2].positivePromptConfig.strs, isEmpty);
    expect(characters[2].negativePromptConfig.strs, ['only uc']);
  });

  test(
      'append-mode selective import with only absent categories is a strict no-op',
      () {
    final samples = <({
      String label,
      Map<String, dynamic> metadata,
      MetadataImportOptions options
    })>[
      (
        label: 'settings-only source with prompt/uc/characters/seed append',
        metadata: {'steps': 28},
        options: const MetadataImportOptions(
          prompt: true,
          undesiredContent: true,
          characters: true,
          settings: false,
          seed: true,
          append: true,
        ),
      ),
      (
        label: 'prompt-only source with uc/characters/settings/seed append',
        metadata: {'input': 'new prompt'},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: true,
          characters: true,
          settings: true,
          seed: true,
          append: true,
        ),
      ),
      (
        label: 'empty string and empty character list in append mode',
        metadata: {'input': '', 'characterPrompts': <Object>[]},
        options: const MetadataImportOptions(
          prompt: true,
          undesiredContent: true,
          characters: true,
          settings: false,
          seed: false,
          append: true,
        ),
      ),
    ];

    for (final sample in samples) {
      final config = _config()
        ..i2iEnabled = true
        ..vibeEnabled = true
        ..preciseReferenceEnabled = true;
      config.fixedProfile.characterConfigList = [
        CharacterConfig(
          positions: const [],
          positivePromptConfig: PayloadConfig.fixedPromptConfig('keep char'),
          negativePromptConfig:
              PayloadConfig.fixedPromptConfig('keep char neg', negative: true),
          gender: CharacterConfig.genderUnset,
          enabled: true,
        ),
      ];
      final fixedBefore = config.fixedProfile.toJson();
      final revBefore = config.importedFixedRevision;
      var notifications = 0;
      config.addListener(() => notifications++);

      final loaded = config.importMetadataSelectively(
        sample.metadata,
        options: sample.options,
      );

      expect(loaded, 0, reason: sample.label);
      expect(config.generationTarget, GenerationTarget.schemeRandom,
          reason: sample.label);
      expect(config.importedFixedRevision, revBefore, reason: sample.label);
      expect(notifications, 0, reason: sample.label);
      expect(config.fixedProfile.toJson(), fixedBefore, reason: sample.label);
      expect(config.i2iEnabled, isTrue, reason: sample.label);
      expect(config.vibeEnabled, isTrue, reason: sample.label);
      expect(config.preciseReferenceEnabled, isTrue, reason: sample.label);
    }
  });

  test(
      'R3-B01: overwrite-mode selective import of corrupted or absent categories from partial metadata is a strict no-op',
      () {
    final samples = <({
      String label,
      Map<String, dynamic> metadata,
      MetadataImportOptions options,
      bool Function(MetadataImportAvailability) expectedAvailable,
    })>[
      (
        label: 'steps + corrupted characterPrompts [{}], characters only',
        metadata: {
          'steps': 28,
          'characterPrompts': [<String, dynamic>{}],
        },
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: true,
          settings: false,
          seed: false,
        ),
        expectedAvailable: (a) => !a.characters && a.settings,
      ),
      (
        label:
            'width/height + corrupted characterPrompts [{}], characters only',
        metadata: {
          'width': 832,
          'height': 1216,
          'characterPrompts': [<String, dynamic>{}],
        },
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: true,
          settings: false,
          seed: false,
        ),
        expectedAvailable: (a) =>
            !a.characters && a.settings && a.prompt && a.undesiredContent,
      ),
      (
        label: 'settings-only {steps: 28}, characters only',
        metadata: {'steps': 28},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: true,
          settings: false,
          seed: false,
        ),
        expectedAvailable: (a) =>
            !a.characters &&
            !a.prompt &&
            !a.undesiredContent &&
            !a.seed &&
            a.settings,
      ),
      (
        label: 'settings-only {steps: 28}, prompt only',
        metadata: {'steps': 28},
        options: const MetadataImportOptions(
          prompt: true,
          undesiredContent: false,
          characters: false,
          settings: false,
          seed: false,
        ),
        expectedAvailable: (a) => !a.prompt && a.settings,
      ),
      (
        label: 'settings-only {steps: 28}, undesiredContent only',
        metadata: {'steps': 28},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: true,
          characters: false,
          settings: false,
          seed: false,
        ),
        expectedAvailable: (a) => !a.undesiredContent && a.settings,
      ),
      (
        label: 'settings-only {steps: 28}, seed only',
        metadata: {'steps': 28},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: false,
          settings: false,
          seed: true,
        ),
        expectedAvailable: (a) => !a.seed && a.settings,
      ),
      (
        label: 'steps + corrupted prompt 123, prompt only',
        metadata: {'steps': 28, 'prompt': 123},
        options: const MetadataImportOptions(
          prompt: true,
          undesiredContent: false,
          characters: false,
          settings: false,
          seed: false,
        ),
        expectedAvailable: (a) => !a.prompt && a.settings,
      ),
      (
        label: 'steps + corrupted uc {}, undesiredContent only',
        metadata: {'steps': 28, 'uc': <String, dynamic>{}},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: true,
          characters: false,
          settings: false,
          seed: false,
        ),
        expectedAvailable: (a) => !a.undesiredContent && a.settings,
      ),
      (
        label: 'steps + corrupted seed bad, seed only',
        metadata: {'steps': 28, 'seed': 'bad'},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: false,
          settings: false,
          seed: true,
        ),
        expectedAvailable: (a) => !a.seed && a.settings,
      ),
      (
        label: 'width/height + corrupted prompt/uc/seed, those categories only',
        metadata: {
          'width': 832,
          'height': 1216,
          'prompt': 123,
          'uc': <String, dynamic>{},
          'seed': 'bad',
        },
        options: const MetadataImportOptions(
          prompt: true,
          undesiredContent: true,
          characters: false,
          settings: false,
          seed: true,
        ),
        expectedAvailable: (a) =>
            !a.prompt && !a.undesiredContent && !a.seed && a.characters,
      ),
    ];

    for (final sample in samples) {
      final config = _config()
        ..i2iEnabled = true
        ..vibeEnabled = true
        ..preciseReferenceEnabled = true;
      config.fixedProfile.characterConfigList = [
        CharacterConfig(
          positions: const [],
          positivePromptConfig: PayloadConfig.fixedPromptConfig('keep char'),
          negativePromptConfig:
              PayloadConfig.fixedPromptConfig('keep char neg', negative: true),
          gender: CharacterConfig.genderUnset,
          enabled: true,
        ),
      ];
      final fixedBefore = config.fixedProfile.toJson();
      final revBefore = config.importedFixedRevision;
      var notifications = 0;
      config.addListener(() => notifications++);

      final availability = config.metadataImportAvailability(sample.metadata);
      expect(sample.expectedAvailable(availability), isTrue,
          reason: '${sample.label} availability');

      final loaded = config.importMetadataSelectively(
        sample.metadata,
        options: sample.options,
      );

      expect(loaded, 0, reason: sample.label);
      expect(config.generationTarget, GenerationTarget.schemeRandom,
          reason: sample.label);
      expect(config.importedFixedRevision, revBefore, reason: sample.label);
      expect(notifications, 0, reason: sample.label);
      expect(config.fixedProfile.toJson(), fixedBefore, reason: sample.label);
      expect(config.fixedProfile.characterConfigList, hasLength(1),
          reason: sample.label);
      expect(config.i2iEnabled, isTrue, reason: sample.label);
      expect(config.vibeEnabled, isTrue, reason: sample.label);
      expect(config.preciseReferenceEnabled, isTrue, reason: sample.label);
    }

    // Explicit empty character list still clears characterConfigList in overwrite mode.
    final explicitClear = _config();
    explicitClear.fixedProfile.characterConfigList = [
      CharacterConfig(
        positions: const [],
        positivePromptConfig: PayloadConfig.fixedPromptConfig('clear me'),
        negativePromptConfig:
            PayloadConfig.fixedPromptConfig('clear me neg', negative: true),
        gender: CharacterConfig.genderUnset,
        enabled: true,
      ),
    ];
    expect(
      explicitClear.metadataImportAvailability(
        const {'characterPrompts': <Object>[]},
      ).characters,
      isTrue,
    );
    expect(
      explicitClear.importMetadataSelectively(
        const {'characterPrompts': <Object>[]},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: true,
          settings: false,
          seed: false,
        ),
      ),
      1,
    );
    expect(explicitClear.fixedProfile.characterConfigList, isEmpty);
  });

  test(
      'AC-08: invalid n_samples is ignored across single-field, selective, full, and availability imports while valid 1..8 imports',
      () {
    final invalidValues = <dynamic>[
      0,
      9,
      -1,
      1.5,
      double.nan,
      double.infinity,
      '3',
      null,
    ];

    for (final invalid in invalidValues) {
      final config = _config();
      config.fixedProfile.paramConfig.nSamples = 4;
      final revBefore = config.importedFixedRevision;

      // 1. Single-field metadata import (loadParamJson)
      expect(
        config.loadParamJson({'n_samples': invalid}),
        0,
        reason: 'single-field invalid n_samples=$invalid',
      );
      expect(config.fixedProfile.paramConfig.nSamples, 4);
      expect(config.generationTarget, GenerationTarget.schemeRandom);
      expect(config.importedFixedRevision, revBefore);

      // 2. Partial metadata with valid steps + invalid n_samples
      final mixedLoaded = config.loadParamJson({
        'steps': 27,
        'n_samples': invalid,
      });
      expect(mixedLoaded, 1, reason: 'mixed single-field n_samples=$invalid');
      expect(config.fixedProfile.paramConfig.steps, 27);
      expect(config.fixedProfile.paramConfig.nSamples, 4);

      // 3. Availability, selective import, and full import when only n_samples is invalid
      final onlyInvalid = _config();
      onlyInvalid.fixedProfile.paramConfig.nSamples = 4;
      final metaOnlyInvalid = <String, dynamic>{'n_samples': invalid};
      expect(
        onlyInvalid.metadataImportAvailability(metaOnlyInvalid).settings,
        isFalse,
        reason: 'availability invalid n_samples=$invalid',
      );
      expect(
        onlyInvalid.importMetadataSelectively(
          metaOnlyInvalid,
          options: const MetadataImportOptions(
            prompt: false,
            undesiredContent: false,
            characters: false,
            settings: true,
            seed: false,
          ),
        ),
        0,
      );
      expect(onlyInvalid.importMetadataToFixedProfile(metaOnlyInvalid), 0);
      expect(onlyInvalid.fixedProfile.paramConfig.nSamples, 4);

      // 4. Selective & full import with valid steps + invalid n_samples skips n_samples
      final withSteps = <String, dynamic>{
        'steps': 25,
        'n_samples': invalid,
      };
      final selective = _config();
      final selectiveCount = selective.importMetadataSelectively(
        withSteps,
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: false,
          settings: true,
          seed: false,
        ),
      );
      final baseline = _config();
      final baselineCount = baseline.importMetadataSelectively(
        const {'steps': 25},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: false,
          settings: true,
          seed: false,
        ),
      );
      expect(selectiveCount, baselineCount);
      expect(selective.fixedProfile.paramConfig.nSamples, 1);

      final full = _config();
      final fullCount = full.importMetadataToFixedProfile(withSteps);
      final fullBaseline = _config();
      final fullBaselineCount =
          fullBaseline.importMetadataToFixedProfile(const {'steps': 25});
      expect(fullCount, fullBaselineCount);
      expect(full.fixedProfile.paramConfig.nSamples, 1);
    }

    // Valid integer values (1..8, including whole double like 2.0) import accurately into importedFixed.
    final validTarget = _config();
    expect(validTarget.loadParamJson({'n_samples': 6}), 1);
    expect(validTarget.generationTarget, GenerationTarget.importedFixed);
    expect(validTarget.fixedProfile.paramConfig.nSamples, 6);

    final wholeDoubleTarget = _config();
    expect(
      wholeDoubleTarget.importMetadataSelectively(
        const {'n_samples': 3.0},
        options: const MetadataImportOptions(
          prompt: false,
          undesiredContent: false,
          characters: false,
          settings: true,
          seed: false,
        ),
      ),
      greaterThan(0),
    );
    expect(wholeDoubleTarget.fixedProfile.paramConfig.nSamples, 3);
  });
}
