import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/ui/core/utils/platform_support.dart';
import 'package:nai_casrand/ui/core/utils/flushbar.dart';
import 'package:nai_casrand/ui/core/widgets/slider_list_tile.dart';
import 'package:nai_casrand/ui/precise_reference/view_models/precise_reference_list_viewmodel.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

class PreciseReferenceListView extends StatelessWidget {
  final PreciseReferenceListViewmodel viewmodel;

  const PreciseReferenceListView({super.key, required this.viewmodel});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([viewmodel, viewmodel.payloadConfig]),
      builder: (context, child) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(context),
            if (!viewmodel.isSupported) _buildUnsupportedNotice(context),
            if (viewmodel.estimatedExtraAnlas > 0) _buildCostNotice(context),
            if (viewmodel.enabledCompatibleReferenceCount > 0 &&
                viewmodel.activeVibeCount > 0)
              _buildVibeConflictNotice(context),
            if (viewmodel.isIgnoredByV5Inpainting)
              _buildWarning(context.tr('precise_reference_v5_inpaint_ignored')),
            if (viewmodel.skippedOutfitCount > 0)
              _buildWarning(context.tr(
                'precise_reference_outfit_v5_only_skipped',
                namedArgs: {'count': '${viewmodel.skippedOutfitCount}'},
              )),
            if (viewmodel.exceedsProviderReferenceLimit)
              _buildWarning(context.tr(
                'precise_reference_provider_limit_notice',
                namedArgs: {
                  'max': '${viewmodel.maxReferenceCount}',
                  'current': '${viewmodel.activeReferenceCount}',
                },
              )),
            for (final (index, config) in viewmodel.referenceList.indexed)
              _PreciseReferenceCard(
                config: config,
                viewmodel: viewmodel,
                onDelete: () => viewmodel.removeConfigAtIndex(index),
              ),
            _buildDropArea(context),
          ],
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Card(
      key: const Key('precise-reference-section'),
      margin: const EdgeInsets.fromLTRB(4.0, 16.0, 4.0, 8.0),
      child: ListTile(
        leading: const Icon(Icons.center_focus_strong),
        title: Text(context.tr('precise_reference')),
        subtitle: Text(context.tr('precise_reference_page_tip')),
        trailing: Switch(
          key: const Key('precise-reference-feature-switch'),
          value: viewmodel.featureEnabled,
          onChanged: viewmodel.referenceList.isEmpty || !viewmodel.isSupported
              ? null
              : (value) {
                  final disabledVibe =
                      value && viewmodel.payloadConfig.vibeEnabled;
                  viewmodel.setFeatureEnabled(value);
                  if (disabledVibe) {
                    showInfoBar(
                      context,
                      tr(
                        'advanced_feature_conflict_kept',
                        namedArgs: {
                          'enabled': 'Precise Reference',
                          'disabled': 'Vibe Transfer',
                        },
                      ),
                    );
                  }
                },
        ),
      ),
    );
  }

  Widget _buildUnsupportedNotice(BuildContext context) {
    return Card(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      margin: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 4.0),
      child: ListTile(
        leading: const Icon(Icons.info_outline),
        title: Text(context.tr(viewmodel.isMediumEffortV5
            ? 'precise_reference_v5_medium_unsupported'
            : 'precise_reference_supported_models_only')),
      ),
    );
  }

  Widget _buildWarning(String message) {
    return Card(
      color: Colors.orange.withAlpha(38),
      margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: ListTile(
        leading: const Icon(Icons.warning_amber_outlined),
        title: Text(message),
      ),
    );
  }

  Widget _buildCostNotice(BuildContext context) {
    return Card(
      color: Colors.amber.withAlpha(44),
      margin: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 4.0),
      child: ListTile(
        leading: const Icon(Icons.local_fire_department_outlined),
        title: Text(context.tr(
          'precise_reference_cost_notice',
          namedArgs: {
            'reference_count': viewmodel.activeReferenceCount.toString(),
            'n_samples': viewmodel.nSamples.toString(),
            'anlas': viewmodel.estimatedExtraAnlas.toString(),
          },
        )),
      ),
    );
  }

  Widget _buildVibeConflictNotice(BuildContext context) {
    return Card(
      color: Colors.orange.withAlpha(38),
      margin: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 4.0),
      child: ListTile(
        leading: const Icon(Icons.sync_problem),
        title: Text(context.tr('precise_reference_vibe_conflict_notice')),
      ),
    );
  }

  Widget _buildDropArea(BuildContext context) {
    final content = Opacity(
      opacity: viewmodel.isSupported ? 1.0 : 0.45,
      child: InkWell(
        onTap: viewmodel.isSupported
            ? () => viewmodel.pickAndAddNewReference(context)
            : null,
        child: Card(
          margin: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 4.0),
          child: Padding(
            padding: const EdgeInsets.all(12.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.add_photo_alternate_outlined,
                  size: 100.0,
                  color: Colors.grey.withAlpha(127),
                ),
                Text(context.tr('precise_reference_add')),
              ],
            ),
          ),
        ),
      ),
    );

    if (!supportsSuperNativeExtensions || !viewmodel.isSupported) {
      return content;
    }
    return DropRegion(
      formats: Formats.standardFormats,
      onDropOver: (_) => DropOperation.copy,
      onPerformDrop: (event) =>
          viewmodel.handleReferenceDropEvent(context, event),
      child: content,
    );
  }
}

class _PreciseReferenceCard extends StatelessWidget {
  final PreciseReferenceConfig config;
  final PreciseReferenceListViewmodel viewmodel;
  final VoidCallback onDelete;

  const _PreciseReferenceCard({
    required this.config,
    required this.viewmodel,
    required this.onDelete,
  });

  static const _typeLabels = {
    PreciseReferenceType.characterAndStyle:
        'precise_reference_type_character_and_style',
    PreciseReferenceType.character: 'precise_reference_type_character',
    PreciseReferenceType.style: 'precise_reference_type_style',
    PreciseReferenceType.outfit: 'precise_reference_type_outfit',
  };

  @override
  Widget build(BuildContext context) {
    final enabled = viewmodel.isSupported;
    final thumbnail = Image.memory(
      config.previewBytes,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
    );

    return Opacity(
      opacity: enabled && config.enabled ? 1.0 : 0.55,
      child: Card(
        margin: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 4.0),
        child: Padding(
          padding: const EdgeInsets.all(12.0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 120.0,
                width: 120.0,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8.0),
                  child: thumbnail,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            config.fileName,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Switch(
                          value: config.enabled,
                          onChanged: enabled
                              ? (value) => viewmodel.setEnabled(config, value)
                              : null,
                        ),
                      ],
                    ),
                    DropdownButton<PreciseReferenceType>(
                      value: config.type,
                      isExpanded: true,
                      onChanged: enabled
                          ? (value) {
                              if (value != null) {
                                viewmodel.setType(config, value);
                              }
                            }
                          : null,
                      items: [
                        for (final entry in _typeLabels.entries)
                          if (entry.key != PreciseReferenceType.outfit ||
                              viewmodel.supportsOutfits)
                            DropdownMenuItem(
                              value: entry.key,
                              child: Text(context.tr(entry.value)),
                            ),
                        if (!viewmodel.supportsOutfits &&
                            config.type == PreciseReferenceType.outfit)
                          DropdownMenuItem(
                            value: PreciseReferenceType.outfit,
                            enabled: false,
                            child: Text(context
                                .tr('precise_reference_outfit_v5_only_item')),
                          ),
                      ],
                    ),
                    if (viewmodel.supportsOutfits &&
                        config.supportsPreferSameOutfit)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                            context.tr('precise_reference_prefer_same_outfit')),
                        value: config.preferSameOutfit,
                        onChanged: (value) =>
                            viewmodel.setPreferSameOutfit(config, value!),
                        controlAffinity: ListTileControlAffinity.leading,
                      ),
                    _buildSliderRow(
                      context: context,
                      title: context.tr('precise_reference_strength'),
                      value: config.strength,
                      v5Strength: viewmodel.strengthMax > 1,
                      onChanged: enabled
                          ? (value) => viewmodel.setStrength(config, value)
                          : null,
                    ),
                    if (viewmodel.supportsFidelity)
                      _buildSliderRow(
                        context: context,
                        title: context.tr('precise_reference_fidelity'),
                        value: config.fidelity,
                        onChanged: (value) =>
                            viewmodel.setFidelity(config, value),
                      ),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(Icons.delete_outline, color: Colors.red[700]),
                tooltip: context.tr('precise_reference_delete'),
                onPressed: onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSliderRow({
    required BuildContext context,
    required String title,
    required double value,
    required ValueChanged<double>? onChanged,
    bool v5Strength = false,
  }) {
    final max = v5Strength ? 5.0 : 1.0;
    final visualValue = value.clamp(0.0, max);
    final displayed = value.toStringAsFixed(2);
    final appliedValue = !v5Strength && visualValue != value
        ? visualValue.toStringAsFixed(2)
        : displayed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$title: $displayed'),
        if (onChanged != null && value != visualValue)
          Text(
            v5Strength
                ? context.tr('precise_reference_outside_slider_range')
                : context.tr('precise_reference_clamped_strength',
                    namedArgs: {'value': appliedValue}),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        Row(
          children: [
            Expanded(
              child: Slider(
                value: v5Strength
                    ? PreciseReferenceListViewmodel.strengthToV5SliderPosition(
                        value)
                    : visualValue,
                min: 0.0,
                max: v5Strength ? 200.0 : 1.0,
                divisions: v5Strength ? 200 : 100,
                label: appliedValue,
                onChanged: onChanged == null
                    ? null
                    : v5Strength
                        ? (position) => onChanged(PreciseReferenceListViewmodel
                            .v5SliderPositionToStrength(position))
                        : onChanged,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.edit_note),
              tooltip: title,
              onPressed: onChanged == null
                  ? null
                  : () => showSliderValueInputDialog(
                        context: context,
                        title: title,
                        value: v5Strength ? value : visualValue,
                        min: 0,
                        max: max,
                        divisions: 100,
                        decimalPlaces: 2,
                        unboundedHelperText: v5Strength
                            ? context
                                .tr('precise_reference_unbounded_value_helper')
                            : null,
                        invalidValueText: v5Strength
                            ? context
                                .tr('precise_reference_invalid_finite_value')
                            : null,
                        onChanged: onChanged,
                      ),
            ),
          ],
        ),
      ],
    );
  }
}
