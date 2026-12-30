import 'dart:math';

import '../../core/constants/defaults.dart';
import '../../core/constants/parameters.dart';
import 'generation_size.dart';

class ParamConfig {
  static const String defaultModel = 'nai-diffusion-5-full';
  static const double defaultScale = 5.0;
  static const double defaultCfgRescale = 0.0;
  static const int minNSamples = 1;
  static const int maxNSamples = 8;

  List<GenerationSize> sizes;
  int _nSamples;

  int get nSamples => _nSamples;
  set nSamples(int value) => _nSamples = value.clamp(minNSamples, maxNSamples);

  static int _clampNumericNSamples(num value) => value is int
      ? value.clamp(minNSamples, maxNSamples)
      : value.clamp(minNSamples.toDouble(), maxNSamples.toDouble()).toInt();

  static int _parseNSamples(Object? raw) =>
      raw is num && raw.isFinite ? _clampNumericNSamples(raw) : minNSamples;

  int steps;
  String sampler;
  String noiseSchedule;
  double scale;
  double cfgRescale;
  bool sm;
  bool smDyn;
  bool varietyPlus;

  bool? deliberateEulerAncestralBug;
  bool? preferBrownian;

  bool? straightAlpha;
  int? tagHintQt;
  int? tagHintUcPreset;
  bool transparentBackground;

  bool randomSeed;
  int? seed;

  bool dynamicThresholding;
  double controlNetStrength;
  double uncondScale;

  bool qualityToggle;
  int ucPreset;
  String negativePrompt;

  bool legacy;
  bool legacyV3Extend;
  bool addOriginalImage;

  String model = defaultModel;

  bool autoPosition;
  bool legacyUc;

  ParamConfig({
    this.model = defaultModel,
    this.sizes = const [GenerationSize(height: 1216, width: 832)],
    this.scale = defaultScale,
    this.sampler = 'k_euler_ancestral',
    this.steps = 28,
    this.randomSeed = true,
    this.seed = 0,
    int nSamples = minNSamples,
    this.ucPreset = 2,
    this.qualityToggle = false,
    this.sm = true,
    this.smDyn = true,
    this.dynamicThresholding = false,
    this.controlNetStrength = 1.0,
    this.legacy = false,
    this.legacyV3Extend = false,
    this.addOriginalImage = false,
    this.uncondScale = 1.0,
    this.cfgRescale = defaultCfgRescale,
    this.noiseSchedule = 'native',
    this.varietyPlus = false,
    this.deliberateEulerAncestralBug,
    this.preferBrownian,
    this.straightAlpha,
    this.tagHintQt,
    this.tagHintUcPreset,
    this.transparentBackground = false,
    this.negativePrompt = defaultUC,
    this.autoPosition = true,
    this.legacyUc = false,
  }) : _nSamples = nSamples.clamp(minNSamples, maxNSamples);

  Map<String, dynamic> toJson() {
    return {
      'model': model,
      'sizes': sizes.map((elem) => elem.toJson()).toList(),
      'scale': scale,
      'sampler': sampler,
      'steps': steps,
      'n_samples': nSamples,
      'ucPreset': ucPreset,
      'qualityToggle': qualityToggle,
      'sm': sm,
      'sm_dyn': smDyn,
      'random_seed': randomSeed,
      'seed': seed,
      'dynamic_thresholding': dynamicThresholding,
      'controlnet_strength': controlNetStrength,
      'legacy': legacy,
      'legacy_v3_extend': legacyV3Extend,
      'add_original_image': addOriginalImage,
      'uncond_scale': uncondScale,
      'cfg_rescale': cfgRescale,
      'noise_schedule': noiseSchedule,
      'negative_prompt': negativePrompt,
      'reference_image_multiple': [],
      'reference_information_extracted_multiple': [],
      'reference_strength_multiple': [],
      'variety_plus': varietyPlus,
      'deliberate_euler_ancestral_bug': deliberateEulerAncestralBug,
      'prefer_brownian': preferBrownian,
      'straight_alpha': straightAlpha,
      'tag_hint_qt': tagHintQt,
      'tag_hint_uc_preset': tagHintUcPreset,
      'transparent_background': transparentBackground,
      'auto_position': autoPosition,
      'legacy_uc': legacyUc,
    };
  }

  /// Picks the generation size for one request (uniformly random when
  /// multiple sizes are configured).
  GenerationSize pickSize() => sizes[Random().nextInt(sizes.length)];

  /// Different from toJson(), some fields in payload need to be calculated from other params.
  /// [overrideSize] replaces the random size pick (used by img2img/inpaint
  /// requests whose size is derived from the input image).
  Map<String, dynamic> getPayload({
    GenerationSize? overrideSize,
    Random? random,
  }) {
    // Medium effort pins steps and sampler; the stored High values stay
    // untouched so switching back restores them, as on the official site.
    final mediumEffort = isMediumEffortModel(model);
    final effectiveSampler = mediumEffort ? mediumEffortSampler : sampler;
    bool? effectiveDeliberateEulerAncestralBug = deliberateEulerAncestralBug;
    bool? effectivePreferBrownian = preferBrownian;
    final hasImportedSamplerOverrides =
        deliberateEulerAncestralBug != null || preferBrownian != null;
    if (!hasImportedSamplerOverrides &&
        effectiveSampler == 'k_euler_ancestral' &&
        noiseSchedule != 'native') {
      effectiveDeliberateEulerAncestralBug = false;
      effectivePreferBrownian = true;
    }
    double? skipCfgAboveSigma;
    final selectedSize = overrideSize ?? pickSize();
    final width = selectedSize.width;
    final height = selectedSize.height;
    if (varietyPlus) {
      final w = width / 8;
      final h = height / 8;
      final v = pow(4.0 * w * h / 63232, 0.5);
      skipCfgAboveSigma = 19.0 * v;
    }
    var payload = {
      "params_version": 3,
      "width": width,
      "height": height,
      "scale": scale,
      "sampler": effectiveSampler,
      "steps": mediumEffort ? mediumEffortSteps : steps,
      "n_samples": nSamples.clamp(minNSamples, maxNSamples),
      "ucPreset": ucPreset,
      "qualityToggle": qualityToggle,
      'sm': sm,
      'sm_dyn': smDyn,
      "dynamic_thresholding": dynamicThresholding,
      "controlnet_strength": controlNetStrength,
      "legacy": legacy,
      "add_original_image": true,
      "cfg_rescale": cfgRescale,
      "noise_schedule": noiseSchedule,
      "skip_cfg_above_sigma": skipCfgAboveSigma,
      "use_coords": true,
      "seed": randomSeed ? (random ?? Random()).nextInt(1 << 32) : seed ?? 0,
      "characterPrompts": [],
      "v4_prompt": {},
      "v4_negative_prompt": {},
      "negative_prompt": negativePrompt,
      "reference_image_multiple": [],
      "reference_information_extracted_multiple": [],
      "reference_strength_multiple": [],
      "deliberate_euler_ancestral_bug": effectiveDeliberateEulerAncestralBug,
      "prefer_brownian": effectivePreferBrownian,
      "legacy_uc": legacyUc,
    };
    payload['legacy_v3_extend'] = legacyV3Extend;
    payload.removeWhere((k, v) => v == null);
    if (model.contains('diffusion-4') || model.contains('diffusion-5')) {
      payload.remove('sm');
      payload.remove('sm_dyn');
      if (model.contains('diffusion-4') && noiseSchedule.contains('native')) {
        payload['noise_schedule'] = 'karras';
      }
    }
    if (model.contains('diffusion-5')) {
      // V5 uses the newer tag-hint / straight-alpha fields. The web frontend
      // dropped the legacy ucPreset / qualityToggle pair, so for V5 we send
      // these instead, defaulting to the official frontend values.
      payload.remove('ucPreset');
      payload.remove('qualityToggle');
      payload['tag_hint_qt'] = tagHintQt ?? 0;
      payload['tag_hint_uc_preset'] =
          mediumEffort ? mediumEffortTagHintUcPreset : tagHintUcPreset ?? 0;
      if (mediumEffort) payload.remove('cfg_rescale');
      payload['straight_alpha'] = straightAlpha ?? true;
      if (transparentBackground) {
        payload['tag_hint_transparent_background'] = true;
      }
    }
    return payload;
  }

  factory ParamConfig.fromJson(Map<String, dynamic> json) {
    return ParamConfig(
      model: json['model'] ?? defaultModel,
      sizes: (json['sizes'] as List<dynamic>?)
              ?.map((elem) => GenerationSize.fromJson(elem))
              .toList() ??
          const [GenerationSize(height: 1216, width: 832)],
      scale: (json['scale'] as num?)?.toDouble() ?? defaultScale,
      sampler: json['sampler'] ?? 'k_euler_ancestral',
      steps: json['steps'] ?? 28,
      nSamples: _parseNSamples(json['n_samples']),
      randomSeed: json['random_seed'] ?? true,
      seed: json['seed'] ?? 0,
      ucPreset: json['ucPreset'] ?? 0,
      qualityToggle: json['qualityToggle'] ?? false,
      sm: json['sm'] ?? true,
      smDyn: json['sm_dyn'] ?? true,
      dynamicThresholding: json['dynamic_thresholding'] ?? false,
      varietyPlus: json['variety_plus'] ?? false,
      controlNetStrength: json['controlnet_strength'] is int
          ? (json['controlnet_strength'] as int).toDouble()
          : json['controlnet_strength'] ?? 1.0,
      legacy: json['legacy'] ?? false,
      legacyV3Extend: json['legacy_v3_extend'] ?? false,
      addOriginalImage: json['add_original_image'] ?? false,
      uncondScale: json['uncond_scale'] is int
          ? (json['uncond_scale'] as int).toDouble()
          : json['uncond_scale'] ?? 1.0,
      cfgRescale:
          (json['cfg_rescale'] as num?)?.toDouble() ?? defaultCfgRescale,
      noiseSchedule: json['noise_schedule'] ?? 'native',
      negativePrompt: json['negative_prompt'] ?? defaultUC,
      autoPosition: json['auto_position'] ?? true,
      legacyUc: json['legacy_uc'] ?? false,
      deliberateEulerAncestralBug:
          json['deliberate_euler_ancestral_bug'] as bool?,
      preferBrownian: json['prefer_brownian'] as bool?,
      straightAlpha: json['straight_alpha'] as bool?,
      tagHintQt: (json['tag_hint_qt'] as num?)?.toInt(),
      tagHintUcPreset: (json['tag_hint_uc_preset'] as num?)?.toInt(),
      transparentBackground: json['transparent_background'] == true,
    );
  }

  int loadJson(Map<String, dynamic> json) {
    int loadCount = 0;
    if (json.containsKey('sampler') || json.containsKey('noise_schedule')) {
      clearImportedSamplerOverrides();
    }
    if (json['model'] is String && (json['model'] as String).isNotEmpty) {
      model = json['model'] as String;
      loadCount++;
    }
    if (json['sizes'] is List) {
      final importedSizes = (json['sizes'] as List)
          .whereType<Map<String, dynamic>>()
          .where(
            (entry) =>
                entry['width'] is num &&
                entry['height'] is num &&
                (entry['width'] as num).isFinite &&
                (entry['height'] as num).isFinite &&
                (entry['width'] as num) > 0 &&
                (entry['height'] as num) > 0,
          )
          .map(GenerationSize.fromJson)
          .toList();
      if (importedSizes.isNotEmpty) {
        sizes = importedSizes;
        loadCount++;
      }
    }
    if (json.containsKey('width') && json.containsKey('height')) {
      final width = json['width'];
      final height = json['height'];
      if (width is num &&
          height is num &&
          width.isFinite &&
          height.isFinite &&
          width > 0 &&
          height > 0) {
        sizes = [
          GenerationSize(width: width.toInt(), height: height.toInt()),
        ];
        loadCount += 2;
      }
    }
    if (json.containsKey('scale')) {
      final value = json['scale'];
      if (value is num && value.isFinite) {
        scale = value.toDouble();
        loadCount++;
      }
    }
    if (json.containsKey('sampler')) {
      final value = json['sampler'];
      if (value is String && value.isNotEmpty) {
        sampler = value;
        loadCount++;
      }
    }
    if (json.containsKey('steps')) {
      final value = json['steps'];
      if (value is num && value.isFinite) {
        steps = value.toInt();
        loadCount++;
      }
    }
    if (json.containsKey('n_samples')) {
      final value = json['n_samples'];
      if (value is num && value.isFinite) {
        nSamples = _clampNumericNSamples(value);
        loadCount++;
      }
    }
    if (json.containsKey('ucPreset')) {
      final value = json['ucPreset'];
      if (value is num && value.isFinite) {
        ucPreset = value.toInt();
        loadCount++;
      }
    }
    if (json.containsKey('qualityToggle')) {
      final value = json['qualityToggle'];
      if (value is bool) {
        qualityToggle = value;
        loadCount++;
      }
    }
    if (json.containsKey('sm')) {
      final value = json['sm'];
      if (value is bool) {
        sm = value;
        loadCount++;
      }
    }
    if (json.containsKey('sm_dyn')) {
      final value = json['sm_dyn'];
      if (value is bool) {
        smDyn = value;
        loadCount++;
      }
    }
    if (json.containsKey('dynamic_thresholding')) {
      final value = json['dynamic_thresholding'];
      if (value is bool) {
        dynamicThresholding = value;
        loadCount++;
      }
    }
    if (json.containsKey('controlnet_strength')) {
      final value = json['controlnet_strength'];
      if (value is num && value.isFinite) {
        controlNetStrength = value.toDouble();
        loadCount++;
      }
    }
    if (json.containsKey('legacy')) {
      final value = json['legacy'];
      if (value is bool) {
        legacy = value;
        loadCount++;
      }
    }
    if (json.containsKey('legacy_v3_extend')) {
      final value = json['legacy_v3_extend'];
      if (value is bool) {
        legacyV3Extend = value;
        loadCount++;
      }
    }
    if (json.containsKey('add_original_image')) {
      final value = json['add_original_image'];
      if (value is bool) {
        addOriginalImage = value;
        loadCount++;
      }
    }
    if (json.containsKey('uncond_scale')) {
      final value = json['uncond_scale'];
      if (value is num && value.isFinite) {
        uncondScale = value.toDouble();
        loadCount++;
      }
    }
    if (json.containsKey('cfg_rescale')) {
      final value = json['cfg_rescale'];
      if (value is num && value.isFinite) {
        cfgRescale = value.toDouble();
        loadCount++;
      }
    }
    if (json.containsKey('noise_schedule')) {
      final value = json['noise_schedule'];
      if (value is String && value.isNotEmpty) {
        noiseSchedule = value;
        loadCount++;
      }
    }
    if (json.containsKey('deliberate_euler_ancestral_bug')) {
      final value = json['deliberate_euler_ancestral_bug'];
      if (value == null || value is bool) {
        deliberateEulerAncestralBug = value as bool?;
        loadCount++;
      }
    }
    if (json.containsKey('prefer_brownian')) {
      final value = json['prefer_brownian'];
      if (value == null || value is bool) {
        preferBrownian = value as bool?;
        loadCount++;
      }
    }
    if (json.containsKey('straight_alpha')) {
      final value = json['straight_alpha'];
      if (value == null || value is bool) {
        straightAlpha = value as bool?;
        loadCount++;
      }
    }
    if (json.containsKey('tag_hint_qt')) {
      final value = json['tag_hint_qt'];
      if (value == null || (value is num && value.isFinite)) {
        tagHintQt = (value as num?)?.toInt();
        loadCount++;
      }
    }
    if (json.containsKey('tag_hint_uc_preset')) {
      final value = json['tag_hint_uc_preset'];
      if (value == null || (value is num && value.isFinite)) {
        tagHintUcPreset = (value as num?)?.toInt();
        loadCount++;
      }
    }
    if (json.containsKey('tag_hint_transparent_background')) {
      final value = json['tag_hint_transparent_background'];
      if (value == null || value is bool) {
        transparentBackground = value == true;
        loadCount++;
      }
    }
    if (json.containsKey('negative_prompt')) {
      final value = json['negative_prompt'];
      if (value is String) {
        negativePrompt = value;
        loadCount++;
      }
    }
    if (json.containsKey('seed')) {
      final importedSeed = json['seed'];
      if (importedSeed is num && importedSeed.isFinite) {
        seed = importedSeed.toInt();
        randomSeed = false;
        loadCount++;
      }
    } else if (json['random_seed'] is bool) {
      randomSeed = json['random_seed'] as bool;
      loadCount++;
    }
    if (json.containsKey('use_coords')) {
      final value = json['use_coords'];
      if (value is bool) {
        autoPosition = !value;
        loadCount++;
      }
    }
    if (json.containsKey('uc')) {
      final value = json['uc'];
      if (value is String) {
        negativePrompt = value;
        loadCount++;
      }
    }
    if (json['variety_plus'] is bool) {
      varietyPlus = json['variety_plus'] as bool;
      loadCount++;
    }
    if (json['legacy_uc'] is bool) {
      legacyUc = json['legacy_uc'] as bool;
      loadCount++;
    }
    if (json['auto_position'] is bool) {
      autoPosition = json['auto_position'] as bool;
      loadCount++;
    }
    return loadCount;
  }

  void clearImportedSamplerOverrides() {
    deliberateEulerAncestralBug = null;
    preferBrownian = null;
  }
}
