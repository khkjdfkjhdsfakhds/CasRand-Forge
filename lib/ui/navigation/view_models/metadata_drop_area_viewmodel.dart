import 'dart:typed_data';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/data/models/image_handoff_coordinator.dart';
import 'package:nai_casrand/data/models/image_import_capabilities.dart';
import 'package:nai_casrand/data/models/metadata_import_options.dart';
import 'package:nai_casrand/data/models/navigation_request.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/ui/core/utils/fixed_metadata_import.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';

typedef PreciseReferenceImageImporter = Future<bool> Function(
  Uint8List bytes,
  String fileName,
);

typedef PreciseReferenceImagePreparer = Future<PreciseReferenceConfig> Function(
  Uint8List bytes,
  String fileName,
);

class MetadataDropAreaViewmodel extends ChangeNotifier {
  final PayloadConfig? _payloadConfig;
  final ImageHandoffCoordinator? _imageHandoff;
  final NavigationRequest? _navigation;
  final PreciseReferenceImageImporter? _preciseReferenceImporter;
  final PreciseReferenceImagePreparer? _preciseReferencePreparer;

  MetadataDropAreaViewmodel({
    PayloadConfig? payloadConfig,
    ImageHandoffCoordinator? imageHandoff,
    NavigationRequest? navigation,
    PreciseReferenceImageImporter? preciseReferenceImporter,
    PreciseReferenceImagePreparer? preciseReferencePreparer,
  })  : _payloadConfig = payloadConfig,
        _imageHandoff = imageHandoff,
        _navigation = navigation,
        _preciseReferenceImporter = preciseReferenceImporter,
        _preciseReferencePreparer = preciseReferencePreparer;

  PayloadConfig get payloadConfig => _payloadConfig ?? GetIt.I();
  ParamConfig get config => payloadConfig.paramConfig;
  ImageImportCapabilities get imageImportCapabilities =>
      ImageImportCapabilities.forModel(config.model);

  bool useAsImageToImage(Uint8List bytes) {
    if (isGenerationBusy()) return false;
    final handoff = _imageHandoff ?? GetIt.I<ImageHandoffCoordinator>();
    return handoff.useAsBaseImage(bytes);
  }

  bool useAsEnhance(
    Uint8List bytes, {
    Map<String, dynamic>? metadata,
    String? prompt,
    String? model,
  }) {
    if (isGenerationBusy()) return false;
    final handoff = _imageHandoff ?? GetIt.I<ImageHandoffCoordinator>();
    return handoff.sendToEnhance(bytes,
        metadata: metadata, prompt: prompt, model: model);
  }

  bool useAsDirectorTools(Uint8List bytes) {
    if (isGenerationBusy()) return false;
    final handoff = _imageHandoff ?? GetIt.I<ImageHandoffCoordinator>();
    return handoff.sendToDirectorTools(bytes);
  }

  bool useAsInpaint(Uint8List bytes) {
    if (isGenerationBusy()) return false;
    if (!imageImportCapabilities.supports(ImageImportAction.inpaint)) {
      return false;
    }
    final handoff = _imageHandoff ?? GetIt.I<ImageHandoffCoordinator>();
    return handoff.sendToInpaint(bytes);
  }

  Future<bool> useAsVibeTransfer(Uint8List bytes, String fileName) async {
    if (isGenerationBusy()) return false;
    if (payloadConfig.addVibeImage(bytes, fileName) == 0) return false;
    (_navigation ?? GetIt.I<NavigationRequest>())
        .goTo(AppDestination.vibeReference);
    notifyListeners();
    return true;
  }

  Future<bool> useAsPreciseReference(
    Uint8List bytes,
    String fileName,
  ) async {
    if (isGenerationBusy()) return false;
    if (!imageImportCapabilities.supportsPreciseReference()) return false;
    final navigation = _navigation ?? GetIt.I<NavigationRequest>();
    final startConfig = payloadConfig;
    final configService =
        GetIt.I.isRegistered<ConfigService>() ? GetIt.I<ConfigService>() : null;
    final startUuid = configService?.currentUuid;
    final startTarget = startConfig.generationTarget;
    final startScheme = startConfig.currentPromptScheme;
    final startActiveProfile = startConfig.activeProfile;
    bool canCommit() {
      if (isGenerationBusy()) return false;
      if (!identical(payloadConfig, startConfig)) return false;
      if (configService != null && configService.currentUuid != startUuid) {
        return false;
      }
      if (payloadConfig.generationTarget != startTarget) return false;
      if (!identical(payloadConfig.currentPromptScheme, startScheme)) {
        return false;
      }
      if (!identical(payloadConfig.activeProfile, startActiveProfile)) {
        return false;
      }
      return imageImportCapabilities.supportsPreciseReference();
    }

    final importer = _preciseReferenceImporter;
    if (importer != null) {
      if (!canCommit()) return false;
      final imported = await importer(bytes, fileName);
      if (!imported || !canCommit()) return false;
    } else {
      final preparer = _preciseReferencePreparer ??
          PayloadConfig.preparePreciseReferenceImage;
      final reference = await preparer(bytes, fileName);
      if (!canCommit()) return false;
      payloadConfig.commitPreciseReferenceImage(reference);
    }
    navigation.goTo(AppDestination.vibeReference);
    notifyListeners();
    return true;
  }

  MetadataImportAvailability metadataImportAvailability(
    Map<String, dynamic> metadata, {
    String? prompt,
    String? model,
  }) {
    return payloadConfig.metadataImportAvailability(
      metadata,
      prompt: prompt,
      model: model,
    );
  }

  int importSelectedMetadata(
    BuildContext context,
    Map<String, dynamic> metadata, {
    String? prompt,
    String? model,
    required MetadataImportOptions options,
  }) {
    return commitFixedMetadataImport(
      context,
      apply: () => payloadConfig.importMetadataSelectively(
        metadata,
        prompt: prompt,
        model: model,
        options: options,
      ),
      onApplied: notifyListeners,
      noticeDetail: (count) => tr(
        'loaded_parameters_count',
        namedArgs: {'num': count.toString()},
      ),
    );
  }

  /// Opens the generation configuration page after a standalone prompt import.
  ///
  /// Image actions that also import metadata navigate to their own destination
  /// through [ImageHandoffCoordinator], so callers should invoke this only for
  /// the standalone metadata-import action.
  void goToGenerationConfig() {
    final navigation = _navigation ??
        (GetIt.I.isRegistered<NavigationRequest>()
            ? GetIt.I<NavigationRequest>()
            : null);
    navigation?.goTo(AppDestination.config);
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

  int setModel(BuildContext context, String model) {
    return commitFixedMetadataImport(
      context,
      apply: () => payloadConfig.setImportedFixedModel(model) ? 1 : 0,
      onApplied: notifyListeners,
      noticeDetail: (_) => tr(
        'pasted_parameter',
        namedArgs: {'parameter_name': tr('generation_model')},
      ),
    );
  }
}
