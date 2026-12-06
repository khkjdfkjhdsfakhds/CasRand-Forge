const models = [
  'nai-diffusion-5-full',
  v5FullMediumModel,
  'nai-diffusion-5-curated',
  'nai-diffusion-4-5-full',
  'nai-diffusion-4-5-curated',
  'nai-diffusion-4-full',
  'nai-diffusion-4-curated-preview',
  'nai-diffusion-3',
  'nai-diffusion-furry-3'
];
const v5FullModel = 'nai-diffusion-5-full';

/// V5 Full "Medium effort": a distilled V5 Full. The official frontend
/// offers it through an Effort toggle; CasRand lists it as its own model.
const v5FullMediumModel = 'nai-diffusion-5-full-medium';

/// Settings the official frontend pins for Medium effort
/// (`fixedSettings`). Custom negative prompts are dropped in favor of the
/// Heavy preset, and CFG Rescale is not sent.
const int mediumEffortSteps = 14;
const String mediumEffortSampler = 'k_euler_ancestral';
const int mediumEffortTagHintUcPreset = 2; // heavy
const String v5HeavyUcPreset =
    'lowres, artistic error, film grain, scan artifacts, worst quality, '
    'bad quality, jpeg artifacts, very displeasing, chromatic aberration, '
    'dithering, halftone, screentone, multiple views, logo, '
    'too many watermarks, negative space, blank page';

/// True for the Medium effort model and its inpainting transport.
bool isMediumEffortModel(String model) =>
    model == v5FullMediumModel ||
    model == 'nai-diffusion-5-full-medium-inpainting';

/// The negative prompt the official frontend sends for Medium effort: the
/// Heavy preset, prefixed with `nsfw` unless the prompt already asks for it.
String mediumEffortNegativePrompt(String prompt) =>
    prompt.toLowerCase().contains('nsfw')
        ? v5HeavyUcPreset
        : 'nsfw, $v5HeavyUcPreset';

const samplers = [
  'k_euler',
  'k_euler_ancestral',
  'k_dpmpp_2s_ancestral',
  'k_dpmpp_2m_sde',
  'k_dpmpp_sde',
  'k_dpmpp_2m',
  'ddim_v3'
];
const samplersV4 = [
  'k_euler',
  'k_euler_ancestral',
  'k_dpmpp_2s_ancestral',
  'k_dpmpp_2m_sde',
  'k_dpmpp_sde',
  'k_dpmpp_2m',
];
const noiseSchedules = [
  'native',
  'karras',
  'exponential',
  'polyexponential',
];
const noiseSchedulesV4 = [
  'karras',
  'exponential',
  'polyexponential',
];

const List<String> commentKeys = [
  'uc',
  'scale',
  'sampler',
  'steps',
  'n_samples',
  'ucPreset',
  'qualityToggle',
  'sm',
  'sm_dyn',
  'dynamic_thresholding',
  'controlnet_strength',
  'legacy',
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
  'negative_prompt',
  'seed',
  'use_coords',
];

/// Inpainting model variants, matching the official web frontend.
const Map<String, String> inpaintModelMapping = {
  'nai-diffusion-5-full': 'nai-diffusion-5-full-inpainting',
  v5FullMediumModel: 'nai-diffusion-5-full-medium-inpainting',
  // Curated V5 temporarily uses the V4.5 Curated inpainting endpoint.
  'nai-diffusion-5-curated': 'nai-diffusion-4-5-curated-inpainting',
  'nai-diffusion-4-5-full': 'nai-diffusion-4-5-full-inpainting',
  'nai-diffusion-4-5-curated': 'nai-diffusion-4-5-curated-inpainting',
  'nai-diffusion-4-full': 'nai-diffusion-4-full-inpainting',
  'nai-diffusion-4-curated-preview': 'nai-diffusion-4-curated-inpainting',
  'nai-diffusion-3': 'nai-diffusion-3-inpainting',
  'nai-diffusion-furry-3': 'nai-diffusion-furry-3-inpainting',
};

/// Resolve a transport-only `*-inpainting` model back to the base model used
/// by ordinary generation, img2img and Enhance. Returns `null` when [model] is
/// not a known transport name.
String? baseModelForInpaintTransport(String model) {
  // Legacy V5 inpainting responses predate the full transport naming scheme.
  if (model == 'nai-diffusion-5-inpainting') return 'nai-diffusion-5-full';
  for (final entry in inpaintModelMapping.entries) {
    if (entry.value == model) return entry.key;
  }
  if (model.endsWith('-inpainting')) {
    final stripped = model.substring(0, model.length - '-inpainting'.length);
    if (inpaintModelMapping.containsKey(stripped)) {
      return stripped;
    }
  }
  return null;
}

/// Resolve the request model before preparing pixels, captions or costs.
///
/// Inpaint requests replace the user-facing base model with the matching
/// `*-inpainting` transport name. Non-inpaint requests must also undo a leaked
/// transport name (for example an Enhance source imported from an inpaint
/// result), otherwise the API rejects `img2img` for the transport model.
String effectiveGenerationModel(String model, {required bool inpaint}) =>
    inpaint
        ? inpaintModelMapping[model] ?? model
        : baseModelForInpaintTransport(model) ?? model;

const Map<String, String> sourceToModel = {
  'NovelAI Diffusion V5 81E2A1BD': 'nai-diffusion-5-full',
  'NovelAI Diffusion V5 0ADF9AB7': 'nai-diffusion-5-full',
  'NovelAI Diffusion V5 657484A5': 'nai-diffusion-5-full',
  'NovelAI Diffusion V5 AD5A716B': 'nai-diffusion-5-curated',
  'NovelAI Diffusion V5 DB276663': 'nai-diffusion-5-curated',
  'NovelAI Diffusion V5 93F4BD30': v5FullMediumModel,
  'NovelAI Diffusion V5 70AB5786': v5FullMediumModel,
  'Stable Diffusion XL C1E1DE52': 'nai-diffusion-3',
  'Stable Diffusion XL 7BCCAA2C': 'nai-diffusion-3',
  'Stable Diffusion XL B0BDF6C1': 'nai-diffusion-3',
  'Stable Diffusion XL 1120E6A9': 'nai-diffusion-3',
  'Stable Diffusion XL 8BA2AF87': 'nai-diffusion-3',
  'Stable Diffusion XL 9CC2F394': 'nai-diffusion-furry-3',
  'Stable Diffusion XL 4BE8C60C': 'nai-diffusion-furry-3',
  'Stable Diffusion XL C8704949': 'nai-diffusion-furry-3',
  'Stable Diffusion XL 37C2B166': 'nai-diffusion-furry-3',
  'Stable Diffusion XL F306816B': 'nai-diffusion-furry-3',
  'NovelAI Diffusion V4 F6E18726': 'nai-diffusion-4-curated-preview',
  'NovelAI Diffusion V4 7ABFFA2A': 'nai-diffusion-4-curated-preview',
  'NovelAI Diffusion V4 C1CCBA86': 'nai-diffusion-4-curated-preview',
  'NovelAI Diffusion V4 770A9E12': 'nai-diffusion-4-curated-preview',
  'NovelAI Diffusion V4 79F47848': 'nai-diffusion-4-full',
  'NovelAI Diffusion V4 37442FCA': 'nai-diffusion-4-full',
  'NovelAI Diffusion V4 4F49EC75': 'nai-diffusion-4-full',
  'NovelAI Diffusion V4 CA4B7203': 'nai-diffusion-4-full',
  'NovelAI Diffusion V4 F6302A9D': 'nai-diffusion-4-full',
  'NovelAI Diffusion V4.5 4BDE2A90': 'nai-diffusion-4-5-full',
  'NovelAI Diffusion V4.5 1229B44F': 'nai-diffusion-4-5-full',
  'NovelAI Diffusion V4.5 B9F340FD': 'nai-diffusion-4-5-full',
  'NovelAI Diffusion V4.5 F3D95188': 'nai-diffusion-4-5-full',
  'NovelAI Diffusion V4.5 B5A2A797': 'nai-diffusion-4-5-curated',
  'NovelAI Diffusion V4.5 C02D4F98': 'nai-diffusion-4-5-curated',
  'NovelAI Diffusion V4.5 5AB81C7C': 'nai-diffusion-4-5-curated',
};

/// Resolves both known hashes and NovelAI's forward-compatible family rules.
/// New V5/V4 hashes default to the Curated variant, matching the web client.
String? modelFromSource(Object? rawSource) {
  final source = rawSource?.toString() ?? '';
  final exact = sourceToModel[source];
  if (exact != null) return exact;
  if (source.contains('NovelAI Diffusion V5')) {
    return 'nai-diffusion-5-curated';
  }
  if (source.contains('NovelAI Diffusion V4.5') ||
      source.contains('DiffusionModelMetaName.NAIv4next')) {
    return 'nai-diffusion-4-5-curated';
  }
  if (source.contains('NovelAI Diffusion V4')) {
    return 'nai-diffusion-4-curated-preview';
  }
  return null;
}
