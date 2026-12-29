import 'package:flutter/material.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/core/widgets/prompt_mode_switch_button.dart';

/// Shared UI commit helper for metadata imports targeting `PayloadConfig.fixedProfile`.
///
/// Blocks mutations while generation/preparation/stopping is active and ensures
/// zero-loaded / cancelled / invalid imports stay strict no-ops without firing
/// listeners or displaying import notices.
int commitFixedMetadataImport(
  BuildContext context, {
  required int Function() apply,
  required VoidCallback onApplied,
  required String Function(int loadedCount) noticeDetail,
}) {
  if (isGenerationBusy()) {
    showGenerationLockedError(context);
    return 0;
  }
  final loadedCount = apply();
  if (loadedCount <= 0) return 0;
  onApplied();
  showFixedModeImportNotice(context, noticeDetail(loadedCount));
  return loadedCount;
}
