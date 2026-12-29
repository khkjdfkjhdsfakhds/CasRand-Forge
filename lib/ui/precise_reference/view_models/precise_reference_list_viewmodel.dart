import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/data/models/image_import_capabilities.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/use_cases/anlas_cost.dart';
import 'package:nai_casrand/data/use_cases/takoma_generation_request_use_case.dart';
import 'package:nai_casrand/ui/core/utils/flushbar.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/navigation/view_models/metadata_drop_area_viewmodel.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

class PreciseReferenceListViewmodel extends ChangeNotifier {
  PreciseReferenceListViewmodel({
    PreciseReferenceImagePreparer? preciseReferencePreparer,
  }) : _preciseReferencePreparer = preciseReferencePreparer;

  final PreciseReferenceImagePreparer? _preciseReferencePreparer;

  PayloadConfig get payloadConfig => GetIt.I<PayloadConfig>();
  List<PreciseReferenceConfig> get referenceList =>
      payloadConfig.preciseReferenceConfigList;

  ImageImportCapabilities get capabilities =>
      ImageImportCapabilities.forModel(payloadConfig.paramConfig.model);
  bool get isSupported => capabilities.supportsPreciseReference();
  bool get isV5 => capabilities.isV5Family;
  bool get isMediumEffortV5 => capabilities.isMediumEffortV5;
  bool get supportsOutfits => capabilities.supportsPreciseReferenceOutfits;
  bool get supportsFidelity => capabilities.supportsPreciseReferenceFidelity;
  double get strengthMax => capabilities.preciseReferenceStrengthMax;
  bool get isInpaintActive => payloadConfig.isI2iInpaintActive;
  bool get isIgnoredByV5Inpainting =>
      isSupported &&
      isInpaintActive &&
      !capabilities.supportsPreciseReferenceInpainting &&
      featureEnabled &&
      referenceList.any((reference) => reference.enabled);
  int get nSamples => payloadConfig.paramConfig.nSamples;
  int get activeReferenceCount =>
      payloadConfig.effectivePreciseReferences().length;
  int get enabledCompatibleReferenceCount =>
      capabilities.supportsPreciseReference(
        isInpaint: isInpaintActive,
      )
          ? referenceList
              .where((reference) =>
                  reference.enabled &&
                  (supportsOutfits ||
                      reference.type != PreciseReferenceType.outfit))
              .length
          : 0;
  int get skippedOutfitCount => isSupported && !supportsOutfits
      ? (featureEnabled
          ? payloadConfig.skippedOutfitPreciseReferenceCount()
          : referenceList
              .where((reference) =>
                  reference.enabled &&
                  reference.type == PreciseReferenceType.outfit)
              .length)
      : 0;
  int get maxReferenceCount => payloadConfig.settings.isTakomaApi
      ? TakomaGenerationRequestUseCase.maxTakomaPreciseReferenceCount
      : TakomaGenerationRequestUseCase.maxOfficialPreciseReferenceCount;
  bool get exceedsProviderReferenceLimit =>
      activeReferenceCount > maxReferenceCount;
  int get activeVibeCount =>
      capabilities.supports(ImageImportAction.vibeTransfer)
          ? payloadConfig.vibeConfigListV4.length
          : 0;
  int get estimatedExtraAnlas =>
      activeReferenceCount * nSamples * preciseReferenceAnlas;
  bool get featureEnabled => payloadConfig.preciseReferenceEnabled;

  static double v5SliderPositionToStrength(double position) {
    final raw =
        position <= 100 ? position / 100 : 1 + ((position - 100) / 100) * 4;
    return (raw * 20).round() / 20;
  }

  static double strengthToV5SliderPosition(double strength) {
    final value = strength.clamp(0.0, 5.0);
    return value <= 1 ? value * 100 : 100 + (value - 1) / 4 * 100;
  }

  void setFeatureEnabled(bool value) {
    payloadConfig.setPreciseReferenceEnabled(value);
    payloadConfig.notifyExternalChange();
    notifyListeners();
  }

  Future<void> pickAndAddNewReference(BuildContext context) async {
    if (!isSupported) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['png', 'jpg', 'jpeg', 'webp'],
        withData: true,
      );
      if (result == null || result.files.single.bytes == null) return;
      final file = result.files.single;
      final added = await addReferenceBytes(file.bytes!, file.name);
      if (!added || !context.mounted) return;
      showInfoBar(context, 'Added ${file.name} as Precise Reference.');
    } catch (err) {
      if (!context.mounted) return;
      showErrorBar(context, 'Error adding Precise Reference: $err');
    }
  }

  Future<bool> addReferenceBytes(Uint8List bytes, String fileName) async {
    if (isGenerationBusy() || !isSupported) return false;
    final guard = PreciseReferenceCommitGuard.capture(payloadConfig);
    bool canCommit() => guard.canCommit(
          () => payloadConfig,
          isSupported: () => isSupported,
        );
    final preparer = _preciseReferencePreparer;
    final bool added;
    if (preparer != null) {
      final reference = await preparer(bytes, fileName);
      if (!canCommit()) return false;
      payloadConfig.commitPreciseReferenceImage(reference);
      added = true;
    } else {
      added = await guard.startConfig.addPreciseReferenceImage(
        bytes,
        fileName,
        canCommit: canCommit,
      );
    }
    if (!added) return false;
    payloadConfig.notifyExternalChange();
    notifyListeners();
    return true;
  }

  Future<void> handleReferenceDropEvent(
    BuildContext context,
    PerformDropEvent event,
  ) async {
    if (!isSupported) return;
    final item = event.session.items.first;
    final reader = item.dataReader;
    if (reader == null) return;
    reader.getFile(null, (file) async {
      try {
        final bytes = await file.readAll();
        final added = await addReferenceBytes(
          bytes,
          file.fileName ?? 'Imported reference',
        );
        if (!added || !context.mounted) return;
        showInfoBar(context, 'Added Precise Reference.');
      } catch (err) {
        if (!context.mounted) return;
        showErrorBar(context, 'Error adding Precise Reference: $err');
      }
    });
  }

  void removeConfigAtIndex(int index) {
    if (index < 0 || index >= referenceList.length) return;
    referenceList.removeAt(index);
    if (referenceList.isEmpty) {
      payloadConfig.clearPreciseReferenceResourceState();
    }
    payloadConfig.notifyExternalChange();
    notifyListeners();
  }

  void setEnabled(PreciseReferenceConfig config, bool value) {
    config.enabled = value;
    payloadConfig.notifyExternalChange();
    notifyListeners();
  }

  void setType(PreciseReferenceConfig config, PreciseReferenceType type) {
    if (config.type == type) return;
    config.type = type;
    config.preferSameOutfit =
        PreciseReferenceConfig.defaultPreferSameOutfit(type);
    payloadConfig.notifyExternalChange();
    notifyListeners();
  }

  void setPreferSameOutfit(PreciseReferenceConfig config, bool value) {
    if (!supportsOutfits || !config.supportsPreferSameOutfit) return;
    config.preferSameOutfit = value;
    payloadConfig.notifyExternalChange();
    notifyListeners();
  }

  void setStrength(PreciseReferenceConfig config, double value) {
    if (!value.isFinite) return;
    config.strength = strengthMax <= 1.0 ? value.clamp(0.0, 1.0) : value;
    notifyListeners();
  }

  void setFidelity(PreciseReferenceConfig config, double value) {
    config.fidelity = value.clamp(0.0, 1.0);
    notifyListeners();
  }
}
