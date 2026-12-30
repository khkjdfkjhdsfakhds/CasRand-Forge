import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:nai_casrand/core/constants/defaults.dart';
import 'package:nai_casrand/data/models/batch_tool_snapshot.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/user_input_validation.dart';
import 'package:nai_casrand/ui/core/utils/flushbar.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/core/widgets/editable_list_tile.dart';
import 'package:nai_casrand/ui/core/widgets/slider_list_tile.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';

class GenerationSettingsView extends StatefulWidget {
  final GenerationPageViewmodel viewmodel;

  const GenerationSettingsView({super.key, required this.viewmodel});

  @override
  State<GenerationSettingsView> createState() => _GenerationSettingsViewState();
}

class _GenerationSettingsViewState extends State<GenerationSettingsView> {
  final GlobalKey _noticeScrollKey = GlobalKey();
  late Listenable _mergedListenable;
  late Object _lastTarget;
  late int _lastObservedNSamples;
  bool _restoredSingleBanner = false;
  bool _applyingLocalEdit = false;
  Object? _dialogTargetIdentity;
  int? _activeSliderDragSession;
  bool _sliderDragInvalidated = false;

  GenerationPageViewmodel get viewmodel => widget.viewmodel;

  @override
  void initState() {
    super.initState();
    _lastTarget = viewmodel.captureNSamplesTarget();
    _lastObservedNSamples = viewmodel.payloadConfig.paramConfig.nSamples;
    _mergedListenable = _buildListenable();
    _mergedListenable.addListener(_handleEnvironmentChanged);
    if (viewmodel.isI2iInpaintPendingSplitResolution) {
      viewmodel.refreshCostEstimate();
    }
  }

  @override
  void didUpdateWidget(covariant GenerationSettingsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.viewmodel, widget.viewmodel)) {
      _mergedListenable.removeListener(_handleEnvironmentChanged);
      if (_activeSliderDragSession != null) {
        _sliderDragInvalidated = true;
        _activeSliderDragSession = null;
      }
      oldWidget.viewmodel.cancelNSamplesDrag(notify: false);
      _lastTarget = viewmodel.captureNSamplesTarget();
      _lastObservedNSamples = viewmodel.payloadConfig.paramConfig.nSamples;
      _restoredSingleBanner = false;
      _dialogTargetIdentity = null;
      _mergedListenable = _buildListenable();
      _mergedListenable.addListener(_handleEnvironmentChanged);
    }
  }

  @override
  void dispose() {
    _mergedListenable.removeListener(_handleEnvironmentChanged);
    viewmodel.cancelNSamplesDrag(notify: false);
    super.dispose();
  }

  Listenable _buildListenable() => Listenable.merge([
        viewmodel,
        viewmodel.payloadConfig,
        generationBusyListenable(generation: viewmodel),
      ]);

  void _handleEnvironmentChanged() {
    final config = viewmodel.payloadConfig;
    final currentTarget = viewmodel.captureNSamplesTarget();
    final currentN = config.paramConfig.nSamples;
    final toolActive = viewmodel.activeBatchTool != null;

    if (currentTarget != _lastTarget) {
      if (_activeSliderDragSession != null) {
        _sliderDragInvalidated = true;
        _activeSliderDragSession = null;
      }
      viewmodel.cancelNSamplesDrag();
      _lastTarget = currentTarget;
      _lastObservedNSamples = currentN;
      _restoredSingleBanner = false;
      return;
    }

    if (toolActive) {
      if (_activeSliderDragSession != null) {
        _sliderDragInvalidated = true;
        _activeSliderDragSession = null;
      }
      viewmodel.cancelNSamplesDrag();
      _lastObservedNSamples = currentN;
      _restoredSingleBanner = false;
      return;
    }

    if (!_applyingLocalEdit && currentN != _lastObservedNSamples) {
      // External updates (e.g. Agent update_config or metadata import) clear
      // any previous restored confirmation without fabricating a new one.
      _restoredSingleBanner = false;
    }
    _lastObservedNSamples = currentN;
  }

  void _showSaveError() {
    if (!mounted || ScaffoldMessenger.maybeOf(context) == null) return;
    showErrorBar(context, context.tr('n_samples_save_failed'));
  }

  void _captureDialogGuard() {
    _dialogTargetIdentity = viewmodel.captureNSamplesTarget();
  }

  bool _canCommitDialogInput() {
    if (!mounted) return false;
    if (isGenerationBusy(
          commandStatus: viewmodel.commandStatus,
          generation: viewmodel,
        ) ||
        viewmodel.activeBatchTool != null ||
        viewmodel.isSavingNSamples) {
      if (ScaffoldMessenger.maybeOf(context) != null) {
        showWarningBar(context, context.tr('n_samples_locked_generating'));
      }
      return false;
    }
    final current = viewmodel.captureNSamplesTarget();
    if (_dialogTargetIdentity == null || current != _dialogTargetIdentity) {
      if (ScaffoldMessenger.maybeOf(context) != null) {
        showWarningBar(context, context.tr('n_samples_target_changed'));
      }
      return false;
    }
    return true;
  }

  void _handleSliderDragStart() {
    _sliderDragInvalidated = false;
    final session = viewmodel.beginNSamplesDrag();
    _activeSliderDragSession = session;
    if (session == null) {
      _sliderDragInvalidated = true;
    }
  }

  void _handleSliderDragChanged(int nextValue) {
    if (_sliderDragInvalidated) return;
    final session = _activeSliderDragSession;
    if (session == null) return;
    final previous = _lastObservedNSamples;
    final clamped =
        nextValue.clamp(ParamConfig.minNSamples, ParamConfig.maxNSamples);
    _applyingLocalEdit = true;
    try {
      final applied = viewmodel.updateNSamplesDrag(session, clamped);
      if (!applied) {
        _sliderDragInvalidated = true;
        _activeSliderDragSession = null;
        return;
      }
      if (clamped > 1) {
        _restoredSingleBanner = false;
      } else if (previous > 1) {
        _restoredSingleBanner = true;
      }
      _lastObservedNSamples = viewmodel.payloadConfig.paramConfig.nSamples;
      setState(() {});
    } finally {
      _applyingLocalEdit = false;
    }
  }

  void _handleSliderDragEnd(int nextValue) {
    final invalidated = _sliderDragInvalidated;
    final session = _activeSliderDragSession;
    _sliderDragInvalidated = false;
    _activeSliderDragSession = null;
    if (invalidated || session == null) return;
    final previous = _lastObservedNSamples;
    final clamped =
        nextValue.clamp(ParamConfig.minNSamples, ParamConfig.maxNSamples);
    _applyingLocalEdit = true;
    try {
      if (clamped > 1) {
        _restoredSingleBanner = false;
      } else if (previous > 1) {
        _restoredSingleBanner = true;
      }
      setState(() {});
      unawaited(viewmodel.commitNSamplesDrag(
        clamped,
        dragSessionId: session,
        onSaveError: _showSaveError,
      ));
      _lastObservedNSamples = viewmodel.payloadConfig.paramConfig.nSamples;
    } finally {
      _applyingLocalEdit = false;
    }
  }

  void _applyNSamplesEdit(
    int nextValue, {
    required bool save,
    required bool fromDialog,
  }) {
    if (!viewmodel.canEditNSamples) return;
    final previous = _lastObservedNSamples;
    final clamped =
        nextValue.clamp(ParamConfig.minNSamples, ParamConfig.maxNSamples);
    if (clamped > 1) {
      _restoredSingleBanner = false;
    } else if (previous > 1) {
      _restoredSingleBanner = true;
    }
    _applyingLocalEdit = true;
    try {
      setState(() {});
      unawaited(
        viewmodel.setNSamples(
          clamped,
          save: save,
          onSaveError: save ? _showSaveError : null,
        ),
      );
      _lastObservedNSamples = viewmodel.payloadConfig.paramConfig.nSamples;
    } finally {
      _applyingLocalEdit = false;
    }
    if (fromDialog) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final noticeContext = _noticeScrollKey.currentContext;
        if (!mounted || noticeContext == null || !noticeContext.mounted) {
          return;
        }
        final renderObject = noticeContext.findRenderObject();
        final scrollable = Scrollable.maybeOf(noticeContext);
        var fitsInViewport = true;
        if (renderObject is RenderBox &&
            renderObject.hasSize &&
            scrollable != null &&
            scrollable.position.hasViewportDimension) {
          fitsInViewport =
              renderObject.size.height <= scrollable.position.viewportDimension;
        }
        Scrollable.ensureVisible(
          noticeContext,
          alignment: fitsInViewport ? 1.0 : 0.0,
          alignmentPolicy: fitsInViewport
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.explicit,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      });
    }
  }

  Widget? _buildNSamplesSubtitle(
    BuildContext context, {
    required BatchToolSnapshot? tool,
    required bool busy,
  }) {
    if (tool != null) {
      if (tool.kind == BatchToolKind.enhance) {
        return Text(context.tr('n_samples_batch_enhance_hint'));
      }
      return Text(context.tr(
        tool.directorType == 'bg-removal'
            ? 'n_samples_batch_director_bg_removal_hint'
            : 'n_samples_batch_director_hint',
      ));
    }
    if (busy) {
      return Text(context.tr('n_samples_locked_generating'));
    }
    return null;
  }

  Widget? _buildNSamplesNoticeCard(
    BuildContext context, {
    required bool isRandomMode,
    required BigInt cycle,
    required bool oversized,
    required int count,
    required int nSamples,
    required BatchToolSnapshot? tool,
  }) {
    if (tool != null) return null;
    if (nSamples > 1) {
      final splitInpaint = viewmodel.isSplitInpaintActive;
      final pendingSplitCheck = viewmodel.isI2iInpaintPendingSplitResolution;
      final String detailText;
      if (isRandomMode && viewmodel.lockToAllCombinations) {
        if (oversized) {
          detailText = context.tr('n_samples_warning_oversized');
        } else if (splitInpaint) {
          detailText = context.tr(
            'n_samples_warning_split_inpaint_finite',
            namedArgs: {
              'count': cycle.toString(),
              'n': nSamples.toString(),
            },
          );
        } else if (pendingSplitCheck) {
          final total = cycle * BigInt.from(nSamples);
          detailText = context.tr(
            'n_samples_warning_inpaint_split_pending_finite',
            namedArgs: {
              'count': cycle.toString(),
              'n': nSamples.toString(),
              'total': total.toString(),
            },
          );
        } else {
          final total = cycle * BigInt.from(nSamples);
          detailText = context.tr(
            'n_samples_warning_finite',
            namedArgs: {
              'count': cycle.toString(),
              'n': nSamples.toString(),
              'total': total.toString(),
            },
          );
        }
      } else if (splitInpaint) {
        detailText = count > 0
            ? context.tr(
                'n_samples_warning_split_inpaint_finite',
                namedArgs: {
                  'count': count.toString(),
                  'n': nSamples.toString(),
                },
              )
            : context.tr(
                'n_samples_warning_split_inpaint_unlimited',
                namedArgs: {'n': nSamples.toString()},
              );
      } else if (pendingSplitCheck) {
        if (count > 0) {
          final total = BigInt.from(count) * BigInt.from(nSamples);
          detailText = context.tr(
            'n_samples_warning_inpaint_split_pending_finite',
            namedArgs: {
              'count': count.toString(),
              'n': nSamples.toString(),
              'total': total.toString(),
            },
          );
        } else {
          detailText = context.tr(
            'n_samples_warning_inpaint_split_pending_unlimited',
            namedArgs: {'n': nSamples.toString()},
          );
        }
      } else if (count > 0) {
        final total = BigInt.from(count) * BigInt.from(nSamples);
        detailText = context.tr(
          'n_samples_warning_finite',
          namedArgs: {
            'count': count.toString(),
            'n': nSamples.toString(),
            'total': total.toString(),
          },
        );
      } else {
        detailText = context.tr(
          'n_samples_warning_unlimited',
          namedArgs: {'n': nSamples.toString()},
        );
      }
      final theme = Theme.of(context);
      return KeyedSubtree(
        key: _noticeScrollKey,
        child: Card(
          key: const Key('generation-settings-n-samples-notice'),
          color: Colors.amber.withAlpha(42),
          margin: const EdgeInsets.fromLTRB(4, 0, 4, 10),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: Colors.orange.shade700,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        context.tr(
                          'n_samples_warning_title',
                          namedArgs: {'n': nSamples.toString()},
                        ),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(detailText, style: theme.textTheme.bodySmall),
                if (pendingSplitCheck && !splitInpaint) ...[
                  const SizedBox(height: 4),
                  Text(
                    context.tr('n_samples_warning_inpaint_split_note'),
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  context.tr('n_samples_warning_cost_note'),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (!_restoredSingleBanner) return null;
    final theme = Theme.of(context);
    return KeyedSubtree(
      key: _noticeScrollKey,
      child: Card(
        key: const Key('generation-settings-n-samples-notice'),
        color: theme.colorScheme.surfaceContainerHighest,
        margin: const EdgeInsets.fromLTRB(4, 0, 4, 10),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      context.tr('n_samples_restored_single_title'),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                context.tr('n_samples_restored_single_note'),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final isRandomMode =
            viewmodel.payloadConfig.promptMode == PromptMode.random;
        final paramConfig = viewmodel.payloadConfig.paramConfig;
        final settings = viewmodel.payloadConfig.settings;
        final tool = viewmodel.activeBatchTool;
        final enhance = tool?.kind == BatchToolKind.enhance;
        final combinationsAvailable = isRandomMode && (tool == null || enhance);
        final cycle = viewmodel.totalCombinationCycle;
        final oversized = viewmodel.allCombinationsTooLarge;
        final count = viewmodel.generationCount;
        final interval = viewmodel.generationIntervalSec;
        final busy = isGenerationBusy(
          commandStatus: viewmodel.commandStatus,
          generation: viewmodel,
        );
        final savingNSamples = viewmodel.isSavingNSamples;
        final canEditNSamples = !busy && tool == null && !savingNSamples;
        final displayedNSamples = tool != null ? 1 : paramConfig.nSamples;
        final noticeCard = _buildNSamplesNoticeCard(
          context,
          isRandomMode: isRandomMode,
          cycle: cycle,
          oversized: oversized,
          count: count,
          nSamples: paramConfig.nSamples,
          tool: tool,
        );
        final displayedGenerationCount =
            (isRandomMode && viewmodel.lockToAllCombinations)
                ? cycle.toString()
                : count == 0
                    ? '∞'
                    : count.toString();

        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              EditableListTile(
                key: const Key('generation-settings-count'),
                leading: const Icon(Icons.alarm),
                title: context.tr('generation_count'),
                currentValue: displayedGenerationCount,
                editValue: count.toString(),
                notice: (isRandomMode && viewmodel.lockToAllCombinations)
                    ? context.tr('generation_count_locked_to_combinations')
                    : '0 → ∞',
                enabled: !isRandomMode || !viewmodel.lockToAllCombinations,
                keyboardType: TextInputType.number,
                confirmOnSubmit: true,
                onEditComplete: viewmodel.setGenerationCount,
              ),
              if (isRandomMode)
                CheckboxListTile(
                  key: const Key('generation-settings-lock-all-combinations'),
                  secondary: const Icon(Icons.auto_awesome),
                  title: Text(context.tr('run_all_combinations')),
                  subtitle: Text(
                    '${context.tr('total_combinations')}${context.tr('colon')}$cycle${oversized ? '\n${context.tr('generation_count_exceeds_limit')}' : ''}',
                  ),
                  value: viewmodel.lockToAllCombinations,
                  onChanged: combinationsAvailable
                      ? (value) {
                          if (value == null) return;
                          viewmodel.setLockToAllCombinations(value);
                        }
                      : null,
                ),
              SliderListTile(
                key: const Key('generation-settings-n-samples'),
                inputKey: const Key('n-samples-input'),
                leading: const Icon(Icons.collections_outlined),
                trailing: savingNSamples
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                title:
                    '${context.tr('n_samples')}${context.tr('colon')}$displayedNSamples',
                subtitle: _buildNSamplesSubtitle(
                  context,
                  tool: tool,
                  busy: busy,
                ),
                inputTitle: context.tr('n_samples'),
                sliderValue: displayedNSamples.toDouble(),
                min: ParamConfig.minNSamples.toDouble(),
                max: ParamConfig.maxNSamples.toDouble(),
                divisions: ParamConfig.maxNSamples - ParamConfig.minNSamples,
                inputDecimalPlaces: 0,
                strictIntegerInput: true,
                invalidValueText: context.tr(
                  'n_samples_invalid_integer',
                  namedArgs: {
                    'min': '${ParamConfig.minNSamples}',
                    'max': '${ParamConfig.maxNSamples}',
                  },
                ),
                onChangeStart:
                    canEditNSamples ? (_) => _handleSliderDragStart() : null,
                onChanged: canEditNSamples
                    ? (value) => _handleSliderDragChanged(value.round())
                    : null,
                onChangeEnd: canEditNSamples
                    ? (value) => _handleSliderDragEnd(value.round())
                    : null,
                onInputSubmitted: canEditNSamples
                    ? (value) => _applyNSamplesEdit(
                          value.round(),
                          save: true,
                          fromDialog: true,
                        )
                    : null,
                onInputOpen: canEditNSamples ? _captureDialogGuard : null,
                canCommitInput: _canCommitDialogInput,
              ),
              if (noticeCard != null) noticeCard,
              EditableListTile(
                key: const Key('generation-settings-interval'),
                leading: const Icon(Icons.hourglass_empty),
                title: context.tr('generation_interval'),
                currentValue: interval.toString(),
                keyboardType: TextInputType.number,
                confirmOnSubmit: true,
                onEditComplete: viewmodel.setGenerationInterval,
              ),
              ListTile(
                key: const Key('generation-settings-image-size'),
                title: Text(context.tr('generation_image_size')),
                subtitle: Text(
                  tool != null
                      ? '${tool.outputWidth} × ${tool.outputHeight}'
                      : paramConfig.sizes
                          .map((size) => '${size.width} × ${size.height}')
                          .join(' || '),
                ),
                leading: const Icon(Icons.photo_size_select_large),
                trailing: const Icon(Icons.chevron_right),
                onTap: tool == null
                    ? () => _showSizeSelectionDialog(context)
                    : null,
              ),
              if (tool == null || enhance)
                CheckboxListTile(
                  key: const Key('generation-settings-random-seed'),
                  secondary: const Icon(Icons.shuffle),
                  title: Text(context.tr('use_random_seed')),
                  value: enhance || paramConfig.randomSeed,
                  subtitle: enhance ? Text(tr('batch_enhance_seed')) : null,
                  onChanged:
                      tool == null ? viewmodel.setRandomSeedEnabled : null,
                ),
              if (tool == null && !paramConfig.randomSeed)
                Padding(
                  padding: const EdgeInsets.only(left: 20),
                  child: EditableListTile(
                    key: const Key('generation-settings-fixed-seed'),
                    leading: const Icon(Icons.numbers),
                    title: context.tr('fixed_seed'),
                    currentValue: paramConfig.seed?.toString() ?? '',
                    keyboardType: TextInputType.number,
                    confirmOnSubmit: true,
                    onEditComplete: viewmodel.setSeed,
                  ),
                ),
              ListTile(
                key: const Key('generation-settings-display-mode'),
                leading: const Icon(Icons.view_quilt_outlined),
                title: Text(context.tr('result_display_mode')),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8.0),
                  child: SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'classic',
                        icon: const Icon(Icons.grid_on_outlined),
                        label: Text(context.tr('display_mode_classic')),
                      ),
                      ButtonSegment(
                        value: 'waterfall',
                        icon: const Icon(Icons.view_column_outlined),
                        label: Text(context.tr('display_mode_waterfall')),
                      ),
                    ],
                    selected: {
                      settings.resultDisplayMode == 'classic'
                          ? 'classic'
                          : 'waterfall'
                    },
                    onSelectionChanged: (selection) =>
                        viewmodel.setResultDisplayMode(selection.first),
                  ),
                ),
              ),
              SliderListTile(
                key: const Key('generation-settings-column-count'),
                leading: const Icon(Icons.grid_view_outlined),
                title: '${tr('result_column_count')}: ${viewmodel.colNum}',
                sliderValue: viewmodel.colNum.toDouble(),
                min: 1,
                max: 5,
                divisions: 4,
                onChanged: (value) => viewmodel.setCardsPerCol(value.toInt()),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showSizeSelectionDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          '${dialogContext.tr('edit')}${dialogContext.tr('colon')}'
          '${dialogContext.tr('generation_image_size')}',
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 520,
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.7,
          ),
          child: SizeSelectionView(viewmodel: viewmodel),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(dialogContext.tr('confirm')),
          ),
        ],
      ),
    );
  }
}

class SizeSelectionView extends StatefulWidget {
  final GenerationPageViewmodel viewmodel;

  const SizeSelectionView({super.key, required this.viewmodel});

  @override
  State<SizeSelectionView> createState() => _SizeSelectionViewState();
}

class _SizeSelectionViewState extends State<SizeSelectionView> {
  final widthController = TextEditingController();
  final heightController = TextEditingController();
  UserInputError? validationError;

  @override
  void dispose() {
    widthController.dispose();
    heightController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.viewmodel,
      builder: (context, _) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(context.tr('selected_sizes')),
            ),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: widget.viewmodel.payloadConfig.paramConfig.sizes
                  .map(
                    (size) => Chip(
                      label: Text('${size.width} × ${size.height}'),
                      onDeleted: () => widget.viewmodel.removeSize(size),
                    ),
                  )
                  .toList(),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(context.tr('default_sizes')),
            ),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: defaultSizes
                  .map(
                    (size) => OutlinedButton(
                      onPressed: () => widget.viewmodel.addSize(size),
                      child: Text('${size.width} × ${size.height}'),
                    ),
                  )
                  .toList(),
            ),
            const Divider(),
            Text(context.tr('manual_size')),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('manual-size-width'),
                    controller: widthController,
                    keyboardType: const TextInputType.numberWithOptions(),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text('×'),
                ),
                Expanded(
                  child: TextField(
                    key: const Key('manual-size-height'),
                    controller: heightController,
                    keyboardType: const TextInputType.numberWithOptions(),
                  ),
                ),
                const SizedBox(width: 16),
                IconButton(
                  key: const Key('manual-size-add'),
                  onPressed: () {
                    final result = widget.viewmodel.addManualSize(
                      widthController.text,
                      heightController.text,
                    );
                    setState(() => validationError = result.error);
                  },
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
            if (validationError != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _validationMessage(context, validationError!),
                  key: const Key('manual-size-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _validationMessage(BuildContext context, UserInputError error) {
    switch (error) {
      case UserInputError.nonPositiveDimension:
        return context.tr('manual_size_non_positive');
      case UserInputError.dimensionOutOfRange:
        return context.tr('manual_size_out_of_range');
      case UserInputError.invalidDimension:
      case UserInputError.invalidProxyAddress:
      case UserInputError.invalidProxyHost:
      case UserInputError.invalidProxyPort:
        return context.tr('manual_size_invalid');
    }
  }
}
