import 'package:nai_casrand/data/use_cases/enhance_request_options.dart';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:nai_casrand/core/constants/parameters.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/generation_size.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/image_import_capabilities.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/vibe_config.dart';
import 'package:nai_casrand/data/models/vibe_config_v4.dart';
import 'package:nai_casrand/data/use_cases/prepare_i2i_request_use_case.dart';
import 'package:nai_casrand/data/use_cases/novelai_text_rendering.dart';

class PromptCommentPair {
  String prompt;
  String comment;

  PromptCommentPair({
    required this.prompt,
    required this.comment,
  });
}

class PayloadGenerationResult {
  Map<String, dynamic> payload;
  String comment;
  String suggestedFileName;

  PayloadGenerationResult({
    required this.payload,
    required this.comment,
    required this.suggestedFileName,
  });
}

class _CharacterPositionSnapshot {
  final List<Point<double>> centers;
  final String basePrompt;
  const _CharacterPositionSnapshot(this.centers, this.basePrompt);
}

class GeneratePayloadUseCase {
  // Local-only provenance: never serialized into the API request. Keeping the
  // full-image points prevents repeated transforms in serial/parallel tiles.
  static final _positionSnapshots = Expando<_CharacterPositionSnapshot>();

  /// Pure coordinate projection shared by request construction and previews.
  /// Crop first, include request padding, clamp, then apply model grid rules.
  static Point<double> effectiveCharacterCenter(
    Point<double> fullImageCenter, {
    required String model,
    I2iRequestPlan? plan,
  }) {
    var center = fullImageCenter;
    final crop = plan?.composite;
    if (crop != null && crop.sourceWidth != null && crop.sourceHeight != null) {
      center = Point(
        (((center.x * crop.sourceWidth! - crop.outer.x) /
                        crop.outer.w *
                        crop.contentWidth +
                    crop.contentOffsetX) /
                plan!.width)
            .clamp(0.0, 1.0),
        (((center.y * crop.sourceHeight! - crop.outer.y) /
                        crop.outer.h *
                        crop.contentHeight +
                    crop.contentOffsetY) /
                plan.height)
            .clamp(0.0, 1.0),
      );
    }
    return CharacterConfig.centerForModel(center, model);
  }

  final PayloadConfig payloadConfig;

  /// Optional img2img / inpainting request plan. When present the payload
  /// switches to the corresponding action and uses the plan's request size.
  final I2iRequestPlan? i2iPlan;
  final List<String>? preparedPreciseReferenceImages;

  /// Per-request overrides used by transient flows such as Enhance. They do
  /// not mutate the user's saved prompt or seed settings.
  final int? seedOverride;
  final String promptSuffix;
  final EnhanceRequestOptions? enhanceOptions;
  final bool applyPlainI2iCompatibilityFields;
  final Random? random;

  GeneratePayloadUseCase({
    required this.payloadConfig,
    this.i2iPlan,
    this.preparedPreciseReferenceImages,
    this.seedOverride,
    this.promptSuffix = '',
    this.enhanceOptions,
    this.applyPlainI2iCompatibilityFields = true,
    this.random,
  });

  ParamConfig get paramConfig => payloadConfig.paramConfig;
  PromptConfig get rootPromptConfig => payloadConfig.rootPromptConfig;
  PromptConfig get negativePromptConfig => payloadConfig.negativePromptConfig;
  List<CharacterConfig> get characterConfigList =>
      payloadConfig.characterConfigList;
  List<PromptConfig> get savedConfigList => payloadConfig.savedPromptConfigList;
  List<VibeConfig> get vibeConfigList => payloadConfig.vibeConfigList;
  List<VibeConfigV4> get vibeConfigV4List => payloadConfig.vibeConfigListV4;
  String get fileNameKey => payloadConfig.settings.fileNamePrefixKey;

  PayloadGenerationResult call() {
    final plan = i2iPlan;
    final selectedParameters = payloadConfig.paramConfig;
    final rawModel = (enhanceOptions != null &&
            payloadConfig.enhanceConfig.sourceModel != null)
        ? payloadConfig.enhanceConfig.sourceModel!
        : selectedParameters.model;
    final model =
        effectiveGenerationModel(rawModel, inpaint: plan?.isInpaint ?? false);
    final paramConfig = model == selectedParameters.model
        ? selectedParameters
        : (ParamConfig.fromJson(selectedParameters.toJson())..model = model);
    final usesV5 = model.contains('diffusion-5');
    final mediumEffort = isMediumEffortModel(model);
    // Get prompt
    final isFixed = payloadConfig.promptMode == PromptMode.fixed;
    final filterEntryComments = !isFixed;
    final effectiveSavedConfigs =
        isFixed ? const <PromptConfig>[] : savedConfigList;
    final basePromptResult = rootPromptConfig.getPrmpts(
        filterEntryComments: filterEntryComments,
        savedConfigs: effectiveSavedConfigs);
    final basePair = PromptCommentPair(
      prompt: basePromptResult.toPrompt(),
      // The Base Prompt section stands for the root, so its title line
      // (e.g. the root config's name) is omitted from the block view.
      comment: basePromptResult.toRootlessComment(),
    );
    // Enhance imports may retain the source image's original prompt for
    // metadata and handoff purposes, but the request must use the prompt
    // currently shown in the active profile. Otherwise editing an imported
    // prompt is silently discarded by the stale source snapshot.
    final rawBasePrompt = basePair.prompt;
    var effectiveBasePrompt = _appendPromptSuffix(
      enhanceOptions?.prompt(rawBasePrompt, model) ?? rawBasePrompt,
      promptSuffix,
    );
    if (usesV5 && paramConfig.transparentBackground) {
      effectiveBasePrompt =
          NovelAiTextRendering.appendTransparentBackground(effectiveBasePrompt);
    }
    final paramPayload = plan == null
        ? paramConfig.getPayload(random: random)
        : paramConfig.getPayload(
            overrideSize: GenerationSize(
              width: plan.width,
              height: plan.height,
            ),
            random: random,
          );
    if (seedOverride != null) {
      paramPayload['seed'] = seedOverride;
    }
    String payloadComment = basePair.comment;

    // Get character prompt
    final List<CharacterPromptResult> characterPromptResultList = [];
    for (final config in payloadConfig.activeCharacterConfigs) {
      characterPromptResultList
          .add(config.getPrompt(savedConfigs: effectiveSavedConfigs));
    }

    // Character prompts
    final characterPrompts = [];
    final v4CharPosCaptions = [];
    final v4CharNegCaptions = [];
    final textCharacters = <TextRenderingCharacter>[];
    final anyFreePosition = characterPromptResultList.any(
      (result) => result.isFreePosition,
    );
    for (final (index, result) in characterPromptResultList.indexed) {
      final center =
          effectiveCharacterCenter(result.center, model: model, plan: plan);
      final posAsDouble = {'x': center.x, 'y': center.y};
      final posAsString = result.isFreePosition
          ? 'x:${result.center.x.toStringAsFixed(3)}, '
              'y:${result.center.y.toStringAsFixed(3)}'
          : (result.gridLabel ?? 'X0');
      final characterPair = PromptCommentPair(
        prompt: result.prompt.toPrompt(),
        comment: result.prompt.toComment(),
      );
      // Medium effort does not accept custom negative prompts (official
      // frontend clears every character UC).
      final characterNegativePair = mediumEffort
          ? PromptCommentPair(prompt: '', comment: '')
          : PromptCommentPair(
              prompt: result.uc.toPrompt(),
              comment: result.uc.toComment(),
            );
      textCharacters.add(TextRenderingCharacter(
        prompt: characterPair.prompt,
        center: center,
      ));
      payloadComment += '\n\nCharacter ${index + 1} at $posAsString:\n'
          '${characterPair.comment}\n'
          '${tr('uc')}:\n${characterNegativePair.comment}';
      characterPrompts.add({
        'prompt': characterPair.prompt,
        'uc': characterNegativePair.prompt,
        'center': posAsDouble,
      });
      v4CharPosCaptions.add({
        'char_caption': characterPair.prompt,
        'centers': [posAsDouble],
      });
      v4CharNegCaptions.add({
        'char_caption': characterNegativePair.prompt,
        'centers': [posAsDouble],
      });
    }
    final negativePromptResult = negativePromptConfig.getPrmpts(
        filterEntryComments: filterEntryComments,
        savedConfigs: effectiveSavedConfigs);
    final mediumNegativePrompt =
        mediumEffort ? mediumEffortNegativePrompt(effectiveBasePrompt) : null;
    final negativePair = mediumNegativePrompt != null
        ? PromptCommentPair(
            prompt: mediumNegativePrompt,
            comment: mediumNegativePrompt,
          )
        : PromptCommentPair(
            prompt: negativePromptResult.toPrompt(),
            comment: negativePromptResult.toRootlessComment(),
          );
    payloadComment += '\n\n${tr('uc')}:\n${negativePair.comment}';
    paramPayload['negative_prompt'] = negativePair.prompt;
    final baseWithoutAutomaticText = effectiveBasePrompt;
    if (usesV5) {
      effectiveBasePrompt = NovelAiTextRendering.appendToBase(
        effectiveBasePrompt,
        textCharacters,
        useCoords: !paramConfig.autoPosition || anyFreePosition,
      );
    }
    final v4Prompt = {
      'caption': {
        'base_caption': effectiveBasePrompt,
        'char_captions': v4CharPosCaptions,
      },
      'use_coords': !paramConfig.autoPosition || anyFreePosition,
      'use_order': true,
    };
    final v4NegPrompt = {
      'caption': {
        'base_caption': negativePair.prompt,
        'char_captions': v4CharNegCaptions,
      },
      'legacy_uc': paramConfig.legacyUc,
    };
    paramPayload['v4_prompt'] = v4Prompt;
    paramPayload['v4_negative_prompt'] = v4NegPrompt;
    paramPayload['characterPrompts'] = characterPrompts;

    final capabilities = ImageImportCapabilities.forModel(rawModel);
    final isInpaint = plan?.isInpaint ?? false;
    final activePreciseReferenceList = payloadConfig.effectivePreciseReferences(
      model: rawModel,
      isInpaint: isInpaint,
    );
    final referenceUsage = capabilities.resolveReferenceUsage(
      vibeEnabled: payloadConfig.vibeEnabled,
      preciseReferenceEnabled: payloadConfig.preciseReferenceEnabled,
      legacyVibeCount: vibeConfigList.length,
      modernVibeCount: vibeConfigV4List.length,
      preciseReferenceCount: activePreciseReferenceList.length,
      isInpaint: isInpaint,
    );
    if (referenceUsage.usesLegacyVibes) {
      // Vibe config for NAI3 models
      final imageB64List = [];
      final referenceStrengthList = [];
      final imformationExtractedList = [];
      for (final vc in vibeConfigList) {
        imageB64List.add(vc.imageB64);
        referenceStrengthList.add(vc.referenceStrength);
        imformationExtractedList.add(vc.infoExtracted);
      }
      paramPayload['reference_image_multiple'] = imageB64List;
      paramPayload['reference_strength_multiple'] = referenceStrengthList;
      paramPayload['reference_information_extracted_multiple'] =
          imformationExtractedList;
    } else if (referenceUsage.usesPreciseReferences) {
      final prepared = preparedPreciseReferenceImages;
      if (prepared != null &&
          prepared.length != activePreciseReferenceList.length) {
        throw StateError(
            'Prepared Precise Reference images do not match the request.');
      }
      paramPayload['director_reference_images'] = prepared ??
          activePreciseReferenceList
              .map((config) => config.imageB64)
              .toList(growable: false);
      paramPayload['director_reference_descriptions'] =
          activePreciseReferenceList.map((config) {
        return {
          'caption': {
            'base_caption': config.resolvedPayloadCaption(
              supportsOutfits: capabilities.supportsPreciseReferenceOutfits,
            ),
            'char_captions': [],
          },
          'legacy_uc': false,
        };
      }).toList(growable: false);
      paramPayload['director_reference_information_extracted'] =
          List<int>.filled(activePreciseReferenceList.length, 1);
      paramPayload['director_reference_strength_values'] =
          activePreciseReferenceList
              .map((config) =>
                  config.resolvedStrength(capabilities: capabilities))
              .toList(growable: false);
      paramPayload['director_reference_secondary_strength_values'] =
          activePreciseReferenceList
              .map((config) =>
                  config.resolvedSecondaryStrength(capabilities: capabilities))
              .toList(growable: false);
    } else if (referenceUsage.usesModernVibes) {
      // Vibe config for NAI4 models
      final imageB64List = [];
      final infoExtractedList = [];
      final referenceStrengthList = [];
      for (final vc in vibeConfigV4List) {
        final encoding = vc.encodingFor(paramConfig.model);
        if (encoding == null) {
          throw StateError(
            'Vibe encoding is not ready for ${vc.fileName} and '
            '${paramConfig.model}.',
          );
        }
        imageB64List.add(encoding);
        referenceStrengthList.add(vc.referenceStrength);
        infoExtractedList.add(vc.informationExtracted);
      }
      paramPayload['reference_image_multiple'] = imageB64List;
      paramPayload['reference_strength_multiple'] = referenceStrengthList;
      paramPayload['reference_information_extracted_multiple'] =
          infoExtractedList;
    }

    // img2img / inpainting request fields, mirroring the official frontend.
    var action = 'generate';
    if (plan != null) {
      final seed = paramPayload['seed'] as int;
      paramPayload['image'] = plan.imageB64;
      paramPayload['extra_noise_seed'] = (seed - 1) & 0xFFFFFFFF;
      if (plan.isInpaint) {
        action = 'infill';
        paramPayload['mask'] = plan.maskB64;
        // The official frontend always requests the raw infill result, then
        // blends it over the source image locally with a feathered mask.
        paramPayload['add_original_image'] = false;
        // The user-facing strength maps to inpaintImg2ImgStrength; the legacy
        // strength/noise pair takes fixed values on modern inpainting.
        paramPayload['strength'] = 0.7;
        paramPayload['noise'] = 0.2;
        paramPayload['inpaintImg2ImgStrength'] = plan.strength;
        if (plan.strength < 1) {
          paramPayload['img2img'] = {
            'strength': plan.strength,
            'color_correct': true,
          };
        }
      } else {
        action = 'img2img';
        paramPayload['strength'] = plan.strength;
        paramPayload['noise'] = plan.noise;
        if (applyPlainI2iCompatibilityFields) {
          paramPayload['color_correct'] = false;
          paramPayload['sm'] = false;
          paramPayload['sm_dyn'] = false;
        }
      }
      if (!plan.isInpaint) enhanceOptions?.apply(paramPayload, model);
      payloadComment += '\n\nI2I: ${plan.summary}';
    }

    final prefixComments = payloadConfig.collectPrefixComments();
    final List<String> extractedPrefixes = [];
    for (final comment in prefixComments) {
      final val = basePromptResult.findPromptWithKey(comment) ??
          characterPromptResultList
              .map((cp) => cp.prompt.findPromptWithKey(comment))
              .firstWhere((p) => p != null, orElse: () => null);
      if (val != null && val.trim().isNotEmpty) {
        extractedPrefixes.add(val.trim());
      }
    }

    final processedFileName = extractedPrefixes.isNotEmpty
        ? extractedPrefixes.join('-')
        : _processFileNameKey(fileNameKey, basePromptResult);

    final payload = <String, dynamic>{
      'input': effectiveBasePrompt,
      'model': model,
      'action': action,
      'parameters': paramPayload,
    };
    _positionSnapshots[payload] = _CharacterPositionSnapshot(
      List.unmodifiable(
          characterPromptResultList.map((result) => result.center)),
      baseWithoutAutomaticText,
    );
    return PayloadGenerationResult(
      comment: payloadComment,
      suggestedFileName: processedFileName,
      payload: payload,
    );
  }

  /// Applies one tile plan to an already-generated payload without consulting
  /// mutable prompt/reference settings or advancing any random/sequential
  /// prompt source. Used by split inpainting so every tile belongs to the same
  /// immutable generation batch.
  static Map<String, dynamic> applyI2iPlanToPayload(
    Map<String, dynamic> basePayload,
    I2iRequestPlan plan,
  ) {
    final payload = _deepCopyJsonMap(basePayload);
    final parameters = payload['parameters'] as Map<String, dynamic>;
    final seed = parameters['seed'] as int;
    parameters
      ..['width'] = plan.width
      ..['height'] = plan.height
      ..['image'] = plan.imageB64
      ..['n_samples'] = 1
      ..['extra_noise_seed'] = (seed - 1) & 0xFFFFFFFF;

    if (plan.isInpaint) {
      payload
        ..['action'] = 'infill'
        ..['model'] = inpaintModelMapping[payload['model']] ?? payload['model'];
      parameters
        ..['mask'] = plan.maskB64
        ..['add_original_image'] = false
        ..['strength'] = 0.7
        ..['noise'] = 0.2
        ..['inpaintImg2ImgStrength'] = plan.strength;
      if (plan.strength < 1) {
        parameters['img2img'] = {
          'strength': plan.strength,
          'color_correct': true,
        };
      } else {
        parameters.remove('img2img');
      }
    } else {
      payload['action'] = 'img2img';
      parameters
        ..remove('mask')
        ..remove('inpaintImg2ImgStrength')
        ..remove('img2img')
        ..['strength'] = plan.strength
        ..['noise'] = plan.noise
        ..['color_correct'] = false
        ..['sm'] = false
        ..['sm_dyn'] = false;
    }
    final snapshot = _positionSnapshots[basePayload];
    if (snapshot != null) {
      final model = payload['model'] as String;
      final characters = parameters['characterPrompts'] as List;
      final positive = parameters['v4_prompt'] as Map;
      final positiveCaption = positive['caption'] as Map;
      final negativeCaption =
          parameters['v4_negative_prompt']['caption'] as Map;
      final textCharacters = <TextRenderingCharacter>[];
      for (var i = 0; i < characters.length; i++) {
        final center = effectiveCharacterCenter(snapshot.centers[i],
            model: model, plan: plan);
        final point = {'x': center.x, 'y': center.y};
        characters[i]['center'] = point;
        positiveCaption['char_captions'][i]['centers'] = [point];
        negativeCaption['char_captions'][i]['centers'] = [point];
        textCharacters.add(TextRenderingCharacter(
            prompt: characters[i]['prompt'] as String, center: center));
      }
      final base = model.contains('diffusion-5')
          ? NovelAiTextRendering.appendToBase(
              snapshot.basePrompt, textCharacters,
              useCoords: positive['use_coords'] == true)
          : snapshot.basePrompt;
      payload['input'] = base;
      positiveCaption['base_caption'] = base;
      _positionSnapshots[payload] = snapshot;
    }
    return payload;
  }

  static Map<String, dynamic> _deepCopyJsonMap(Map<String, dynamic> source) {
    dynamic copy(dynamic value) {
      if (value is Map) {
        return value.map<String, dynamic>(
          (key, item) => MapEntry(key.toString(), copy(item)),
        );
      }
      if (value is List) return value.map(copy).toList(growable: false);
      return value;
    }

    return copy(source) as Map<String, dynamic>;
  }

  String _appendPromptSuffix(String prompt, String suffix) {
    var normalizedSuffix = suffix.trim();
    if (normalizedSuffix.isEmpty) return prompt;
    if (normalizedSuffix.startsWith(',')) {
      normalizedSuffix = normalizedSuffix.substring(1).trimLeft();
    }
    if (normalizedSuffix.toLowerCase() == 'transparent background' &&
        RegExp(
          r'(^|,\s*)transparent background(?=\s*,|$)',
          caseSensitive: false,
        ).hasMatch(prompt)) {
      return prompt;
    }
    if (prompt.trim().isEmpty) return normalizedSuffix;

    final normalizedPrompt = prompt.trimRight();
    final separator = normalizedPrompt.endsWith(',') ? ' ' : ', ';
    return '$normalizedPrompt$separator$normalizedSuffix';
  }

  String _processFileNameKey(
    String rawKey,
    NestedPrompt prompt,
  ) {
    return rawKey.replaceAllMapped(
      // 允许Unicode字符
      RegExp(
        r'__([\p{L}0-9_\-（）().\u4e00-\u9fff\uff00-\uffef]+?)__',
        unicode: true,
      ),
      (match) =>
          prompt.findPromptWithKey(match[1].toString()) ?? '__${match[1]}__',
    );
  }
}
