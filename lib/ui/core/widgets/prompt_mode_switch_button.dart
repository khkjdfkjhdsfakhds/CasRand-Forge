import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/ui/core/utils/flushbar.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';

class PromptModeSwitchButton extends StatelessWidget {
  const PromptModeSwitchButton({
    super.key,
    required this.payloadConfig,
    required this.onChanged,
    this.heroTag,
    this.generationViewmodel,
  });

  final PayloadConfig payloadConfig;
  final VoidCallback onChanged;
  final Object? heroTag;
  final GenerationPageViewmodel? generationViewmodel;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        payloadConfig,
        generationBusyListenable(generation: generationViewmodel),
      ]),
      builder: (context, _) {
        final fixed = payloadConfig.promptMode == PromptMode.fixed;
        final label = context.tr(
          fixed ? 'prompt_mode_fixed' : 'prompt_mode_random',
        );
        final locked = isGenerationBusy(generation: generationViewmodel);
        return FloatingActionButton.extended(
          key: const Key('prompt-mode-switch'),
          heroTag: heroTag,
          onPressed: locked
              ? null
              : () => showPromptModeSwitchDialog(
                    context,
                    payloadConfig: payloadConfig,
                    onChanged: onChanged,
                    generationViewmodel: generationViewmodel,
                  ),
          tooltip:
              locked ? context.tr('prompt_scheme_locked_generating') : label,
          isExtended: false,
          icon: Icon(fixed ? Icons.push_pin : Icons.shuffle),
          label: Text(label),
        );
      },
    );
  }
}

String? _readCurrentConfigUuid() {
  if (!GetIt.I.isRegistered<ConfigService>()) return null;
  try {
    return GetIt.I<ConfigService>().currentUuid;
  } on Error {
    return null;
  }
}

Future<void> showPromptModeSwitchDialog(
  BuildContext context, {
  required PayloadConfig payloadConfig,
  required VoidCallback onChanged,
  GenerationPageViewmodel? generationViewmodel,
}) async {
  if (isGenerationBusy(generation: generationViewmodel)) {
    showGenerationLockedError(context);
    return;
  }

  Future<void> switchMode() async {
    payloadConfig.switchPromptMode();
    onChanged();
    if (GetIt.I.isRegistered<ConfigService>()) {
      await GetIt.I<ConfigService>().saveConfig(payloadConfig.toJson());
    }
    if (context.mounted) {
      showPromptModeNotice(context, payloadConfig.promptMode);
    }
  }

  if (!payloadConfig.settings.confirmPromptModeSwitch) {
    await switchMode();
    return;
  }

  var doNotAskAgain = false;
  final initialConfigUuid = _readCurrentConfigUuid();
  final initialScheme = payloadConfig.currentPromptScheme;
  final initialSchemeMode = initialScheme.mode;
  final initialTarget = payloadConfig.generationTarget;
  final initialUsingImported = payloadConfig.usingImportedFixedProfile;
  final initialImportedRevision = payloadConfig.importedFixedRevision;

  bool targetChanged() {
    if (_readCurrentConfigUuid() != initialConfigUuid) return true;
    if (payloadConfig.generationTarget != initialTarget) return true;
    if (!identical(payloadConfig.currentPromptScheme, initialScheme)) {
      return true;
    }
    if (payloadConfig.currentPromptScheme.mode != initialSchemeMode) {
      return true;
    }
    if (payloadConfig.usingImportedFixedProfile != initialUsingImported) {
      return true;
    }
    if (payloadConfig.importedFixedRevision != initialImportedRevision) {
      return true;
    }
    return false;
  }

  final schemeName = initialScheme.name;
  final (currentText, effectText) = switch (initialTarget) {
    GenerationTarget.importedFixed => (
        context.tr('prompt_mode_current_imported'),
        context.tr(
          'prompt_mode_switch_imported_to_random_effect',
          namedArgs: {'name': schemeName},
        ),
      ),
    GenerationTarget.schemeFixed => (
        context.tr(
          'prompt_mode_current_scheme',
          namedArgs: {
            'name': schemeName,
            'mode': context.tr('prompt_mode_fixed'),
          },
        ),
        context.tr(
          'prompt_mode_switch_scheme_to_random_effect',
          namedArgs: {'name': schemeName},
        ),
      ),
    GenerationTarget.schemeRandom => (
        context.tr(
          'prompt_mode_current_scheme',
          namedArgs: {
            'name': schemeName,
            'mode': context.tr('prompt_mode_random'),
          },
        ),
        context.tr(
          'prompt_mode_switch_scheme_to_fixed_effect',
          namedArgs: {'name': schemeName},
        ),
      ),
  };
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => ListenableBuilder(
        listenable: Listenable.merge([
          payloadConfig,
          generationBusyListenable(generation: generationViewmodel),
        ]),
        builder: (context, _) {
          final locked = isGenerationBusy(generation: generationViewmodel);
          final staleTarget = targetChanged();
          return AlertDialog(
            title: Text(context.tr('prompt_mode_switch_title')),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(currentText),
                  const SizedBox(height: 12),
                  Text(effectText),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.lock_outline, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child:
                            Text(context.tr('prompt_mode_profiles_preserved')),
                      ),
                    ],
                  ),
                  if (locked) ...[
                    const SizedBox(height: 12),
                    Text(
                      context.tr('prompt_scheme_locked_generating'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  if (staleTarget) ...[
                    const SizedBox(height: 12),
                    Text(
                      context.tr('prompt_mode_target_changed'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    key: const Key('prompt-mode-dont-ask-again'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(context.tr('do_not_ask_again')),
                    value: doNotAskAgain,
                    onChanged: (value) =>
                        setState(() => doNotAskAgain = value ?? false),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(context.tr('cancel')),
              ),
              FilledButton(
                key: const Key('prompt-mode-confirm-switch'),
                onPressed: locked || staleTarget
                    ? null
                    : () => Navigator.of(dialogContext).pop(true),
                child: Text(context.tr('prompt_mode_confirm_switch')),
              ),
            ],
          );
        },
      ),
    ),
  );
  if (confirmed != true || !context.mounted) return;
  if (isGenerationBusy(generation: generationViewmodel)) {
    showGenerationLockedError(context);
    return;
  }
  if (targetChanged()) {
    if (ScaffoldMessenger.maybeOf(context) != null) {
      showErrorBar(context, context.tr('prompt_mode_target_changed'));
    }
    return;
  }
  if (doNotAskAgain) {
    payloadConfig.settings.confirmPromptModeSwitch = false;
  }
  await switchMode();
}

void showPromptModeNotice(BuildContext context, PromptMode mode) {
  showInfoBar(
    context,
    context.tr(
      mode == PromptMode.fixed
          ? 'prompt_mode_fixed_notice'
          : 'prompt_mode_random_notice',
    ),
  );
}

void showFixedModeImportNotice(BuildContext context, String detail) {
  showInfoBar(
    context,
    '$detail\n${context.tr('prompt_mode_fixed_notice')}',
  );
}
