import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/data/models/command_status.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/ui/core/utils/flushbar.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';

/// Shared busy check covering batch generation, stopping, single-run execution,
/// and async tool/request preparation. Safe when [CommandStatus] or
/// [GenerationPageViewmodel] is absent in isolated widget tests.
bool isGenerationBusy({
  CommandStatus? commandStatus,
  GenerationPageViewmodel? generation,
}) {
  final status = commandStatus ??
      (GetIt.I.isRegistered<CommandStatus>() ? GetIt.I<CommandStatus>() : null);
  final vm = generation ??
      (GetIt.I.isRegistered<GenerationPageViewmodel>()
          ? GetIt.I<GenerationPageViewmodel>()
          : null);
  if (status != null &&
      (status.isGenerationActive.value ||
          status.isStopping.value ||
          status.isMutatingConfig.value)) {
    return true;
  }
  if (vm != null &&
      ((status != null && vm.isBusyPreparingOrSingle) || vm.isSavingNSamples)) {
    return true;
  }
  return false;
}

/// Listenable that fires whenever [isGenerationBusy] may transition.
Listenable generationBusyListenable({
  CommandStatus? commandStatus,
  GenerationPageViewmodel? generation,
}) {
  final status = commandStatus ??
      (GetIt.I.isRegistered<CommandStatus>() ? GetIt.I<CommandStatus>() : null);
  final vm = generation ??
      (GetIt.I.isRegistered<GenerationPageViewmodel>()
          ? GetIt.I<GenerationPageViewmodel>()
          : null);
  return Listenable.merge([
    if (status != null) ...[
      status.isGenerationActive,
      status.isStopping,
      status.isMutatingConfig,
    ],
    if (vm != null) vm,
  ]);
}

void showGenerationLockedError(BuildContext context) {
  if (!context.mounted) return;
  if (ScaffoldMessenger.maybeOf(context) == null) return;
  showErrorBar(context, context.tr('prompt_scheme_locked_generating'));
}

/// Captures the active configuration identity and target before async Precise
/// Reference image preparation so late completion cannot commit into a
/// switched config, UUID, target, scheme, unsupported model, or running batch.
class PreciseReferenceCommitGuard {
  PreciseReferenceCommitGuard.capture(
    PayloadConfig config, {
    ConfigService? configService,
  })  : startConfig = config,
        _configService = configService ??
            (GetIt.I.isRegistered<ConfigService>()
                ? GetIt.I<ConfigService>()
                : null),
        startUuid = _readCurrentConfigUuid(configService),
        startTarget = config.generationTarget,
        startScheme = config.currentPromptScheme,
        startActiveProfile = config.activeProfile;

  final PayloadConfig startConfig;
  final ConfigService? _configService;
  final String? startUuid;
  final GenerationTarget startTarget;
  final PromptScheme startScheme;
  final GenerationProfile startActiveProfile;

  static String? _readCurrentConfigUuid([ConfigService? configService]) {
    final service = configService ??
        (GetIt.I.isRegistered<ConfigService>()
            ? GetIt.I<ConfigService>()
            : null);
    if (service == null) return null;
    try {
      return service.currentUuid;
    } catch (_) {
      return null;
    }
  }

  bool canCommit(
    PayloadConfig Function() currentConfig, {
    required bool Function() isSupported,
  }) {
    if (isGenerationBusy()) return false;
    final live = currentConfig();
    if (!identical(live, startConfig)) return false;
    if (_configService != null &&
        _readCurrentConfigUuid(_configService) != startUuid) {
      return false;
    }
    if (live.generationTarget != startTarget) return false;
    if (!identical(live.currentPromptScheme, startScheme)) return false;
    if (!identical(live.activeProfile, startActiveProfile)) return false;
    return isSupported();
  }
}
