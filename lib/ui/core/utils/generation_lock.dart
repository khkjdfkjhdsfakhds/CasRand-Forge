import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/data/models/command_status.dart';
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
  if (vm != null && status != null && vm.isBusyPreparingOrSingle) {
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
