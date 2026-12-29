import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/core/constants/parameters.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/image_import_capabilities.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/ui/core/utils/fixed_metadata_import.dart';

class ParametersConfigViewmodel extends ChangeNotifier {
  PayloadConfig get payloadConfig => GetIt.I();
  ParamConfig get config => profile?.paramConfig ?? payloadConfig.paramConfig;

  /// When set, this view edits that prompt scheme whether or not it is the
  /// one generating. Otherwise it follows the active profile.
  final GenerationProfile? profile;
  final PromptMode? mode;

  ParametersConfigViewmodel({this.profile, this.mode});

  setSteps(double value) {
    config.steps = value.toInt();
    notifyListeners();
  }

  void setStepsFromText(String value) {
    final parsedValue = int.tryParse(value);
    if (parsedValue == null || parsedValue < 0 || parsedValue > 50) return;
    config.steps = parsedValue;
    notifyListeners();
  }

  setScale(double value) {
    config.scale = value;
    notifyListeners();
  }

  setCfgRescale(double value) {
    config.cfgRescale = value;
    notifyListeners();
  }

  setSampler(String value) {
    config.sampler = value;
    config.clearImportedSamplerOverrides();
    notifyListeners();
  }

  setNoiseScheduler(String value) {
    config.noiseSchedule = value;
    config.clearImportedSamplerOverrides();
    notifyListeners();
  }

  setSm(bool value) {
    config.sm = value;
    notifyListeners();
  }

  setSmDyn(bool value) {
    config.smDyn = value;
    notifyListeners();
  }

  setVarietyPlus(bool value) {
    config.varietyPlus = value;
    notifyListeners();
  }

  setTransparentBackground(bool? value) {
    if (value == null) return;
    config.transparentBackground = value;
    notifyListeners();
  }

  bool _isFixedBoundProfile(GenerationProfile boundProfile) {
    if (mode != null) return mode == PromptMode.fixed;
    if (!GetIt.I.isRegistered<PayloadConfig>()) return false;
    final config = payloadConfig;
    return identical(boundProfile, config.fixedProfile) ||
        config.promptSchemes
            .any((s) => identical(s.fixedProfile, boundProfile));
  }

  setNegativePrompt(String value) {
    final boundProfile = profile;
    if (boundProfile != null) {
      PayloadConfig.writeNegativePromptToProfile(
        boundProfile,
        value,
        isFixed: _isFixedBoundProfile(boundProfile),
      );
    } else {
      payloadConfig.setNegativePromptFromString(value);
    }
    notifyListeners();
  }

  void setModel(String value) {
    config.model = value;
    config.clearImportedSamplerOverrides();
    notifyListeners();
  }

  int setModelFromMetadata(BuildContext context, String value) {
    return commitFixedMetadataImport(
      context,
      apply: () => payloadConfig.setImportedFixedModel(value) ? 1 : 0,
      onApplied: notifyListeners,
      noticeDetail: (_) => tr(
        'pasted_parameter',
        namedArgs: {'parameter_name': tr('generation_model')},
      ),
    );
  }

  /// V5 Full Medium effort pins steps, sampler and CFG Rescale. Their stored
  /// values stay untouched, so switching back to V5 Full restores them.
  bool get isMediumEffort => isMediumEffortModel(config.model);

  ImageImportCapabilities get capabilities =>
      ImageImportCapabilities.forModel(config.model);
  bool get isV4 => capabilities.isV4Family;
  bool get isV5 => capabilities.isV5Family;
  bool get isModern => isV4 || isV5;

  void setLegacyUc(bool? value) {
    if (value == null) return;
    config.legacyUc = value;
    notifyListeners();
  }

  int loadAllMetadata(
    BuildContext context,
    Map<String, dynamic> commentData,
    String? prompt,
    String? model,
  ) {
    return commitFixedMetadataImport(
      context,
      apply: () => payloadConfig.importMetadataToFixedProfile(
        commentData,
        prompt: prompt,
        model: model,
      ),
      onApplied: notifyListeners,
      noticeDetail: (count) => tr(
        'loaded_parameters_count',
        namedArgs: {'num': count.toString()},
      ),
    );
  }

  int loadSingleImageMetadata(
      BuildContext context, Map<String, dynamic> commentData, String key) {
    return commitFixedMetadataImport(
      context,
      apply: () => payloadConfig.loadParamJson(commentData),
      onApplied: notifyListeners,
      noticeDetail: (_) => tr(
        'pasted_parameter',
        namedArgs: {'parameter_name': key},
      ),
    );
  }

  int setOverridePrompt(BuildContext context, String? prompt) {
    return commitFixedMetadataImport(
      context,
      apply: () => payloadConfig.setImportedFixedPrompt(prompt) ? 1 : 0,
      onApplied: notifyListeners,
      noticeDetail: (_) => tr(
        'pasted_parameter',
        namedArgs: {'parameter_name': tr('prompt')},
      ),
    );
  }
}
