import 'dart:math' as math;

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/ui/config_page/view_models/config_page_viewmodel.dart';
import 'package:nai_casrand/ui/core/utils/flushbar.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/core/widgets/prompt_mode_switch_button.dart';
import 'package:nai_casrand/ui/generation_page/view_models/generation_page_viewmodel.dart';
import 'package:nai_casrand/ui/navigation/widgets/image_import_area.dart';
import 'package:nai_casrand/ui/parameters_config/view_models/parameters_config_viewmodel.dart';
import 'package:nai_casrand/ui/parameters_config/widgets/parameters_conifg_view.dart';
import 'package:nai_casrand/ui/prompt_tab/view_models/prompt_tab_viewmodel.dart';
import 'package:nai_casrand/ui/prompt_tab/widgets/prompt_tab_view.dart';

/// Card inner width threshold switching header actions and mode segmented pills
/// to compact layout. With 8 px horizontal padding on each side of the list,
/// 520 px card width corresponds to a 536 px viewport width.
const double _compactCardWidthBreakpoint = 520.0;

/// Card inner width threshold switching header actions (move/delete/save-as)
/// into compact controls so the title and active badge keep readable room.
const double _compactActionButtonsCardWidth = 600.0;

/// Narrow phone card inner width threshold below which the card header wraps
/// action controls onto a second row so the title and active badge stay
/// readable without truncation even under enlarged text scaling.
const double _twoRowPhoneHeaderCardWidth = 440.0;

/// Every user prompt scheme and the dedicated imported fixed-prompt area as
/// cards. Expanding a card only shows it for viewing and editing; the active
/// switch in its header decides which target generates.
class PromptSchemeListView extends StatefulWidget {
  const PromptSchemeListView({super.key, required this.viewmodel});

  final ConfigPageViewmodel viewmodel;

  @override
  State<PromptSchemeListView> createState() => _PromptSchemeListViewState();
}

class _PromptSchemeListViewState extends State<PromptSchemeListView> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _importedCardKey = GlobalKey();
  int _scrollRevealToken = 0;
  bool _hasActiveReveal = false;
  String? _revealConfigUuid;
  int? _revealRevision;

  @override
  void dispose() {
    _cancelScrollReveal();
    _scrollController.dispose();
    super.dispose();
  }

  void _cancelScrollReveal() {
    _scrollRevealToken++;
    _hasActiveReveal = false;
    _revealConfigUuid = null;
    _revealRevision = null;
  }

  void _scheduleScrollToImportedCard({
    required String? configUuid,
    required int revision,
    int? token,
    int attempts = 0,
    int stalledFrames = 0,
    double? prevMaxExtent,
  }) {
    final activeToken = token ?? ++_scrollRevealToken;
    if (token == null) {
      _hasActiveReveal = true;
      _revealConfigUuid = configUuid;
      _revealRevision = revision;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_hasActiveReveal || activeToken != _scrollRevealToken) {
        return;
      }
      final viewmodel = widget.viewmodel;
      if (viewmodel.currentConfigUuid != _revealConfigUuid ||
          viewmodel.payloadConfig.importedFixedRevision != _revealRevision ||
          !viewmodel.payloadConfig.usingImportedFixedProfile) {
        _cancelScrollReveal();
        return;
      }
      final cardContext = _importedCardKey.currentContext;
      if (cardContext != null && cardContext.mounted) {
        final renderBox = cardContext.findRenderObject() as RenderBox?;
        if (renderBox == null || !renderBox.hasSize) {
          if (attempts >= 64) {
            _cancelScrollReveal();
            return;
          }
          _scheduleScrollToImportedCard(
            configUuid: configUuid,
            revision: revision,
            token: activeToken,
            attempts: attempts + 1,
            stalledFrames: stalledFrames,
            prevMaxExtent: prevMaxExtent,
          );
          return;
        }
        _cancelScrollReveal();
        final scrollable = Scrollable.maybeOf(cardContext);
        final viewportHeight =
            scrollable?.position.viewportDimension ?? double.infinity;
        final tallerThanViewport = renderBox.size.height > viewportHeight;
        Scrollable.ensureVisible(
          cardContext,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutCubic,
          alignment: 0.0,
          alignmentPolicy: tallerThanViewport
              ? ScrollPositionAlignmentPolicy.explicit
              : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
        return;
      }
      if (!_scrollController.hasClients) {
        if (stalledFrames >= 4 || attempts >= 64) {
          _cancelScrollReveal();
          return;
        }
        _scheduleScrollToImportedCard(
          configUuid: configUuid,
          revision: revision,
          token: activeToken,
          attempts: attempts + 1,
          stalledFrames: stalledFrames + 1,
          prevMaxExtent: prevMaxExtent,
        );
        return;
      }
      final position = _scrollController.position;
      if (!position.hasContentDimensions) {
        if (stalledFrames >= 8 || attempts >= 64) {
          _cancelScrollReveal();
          return;
        }
        _scheduleScrollToImportedCard(
          configUuid: configUuid,
          revision: revision,
          token: activeToken,
          attempts: attempts + 1,
          stalledFrames: stalledFrames + 1,
          prevMaxExtent: prevMaxExtent,
        );
        return;
      }
      final maxExtent = position.maxScrollExtent;
      final offset = _scrollController.offset;
      final madeProgress = prevMaxExtent == null ||
          maxExtent > prevMaxExtent + 0.5 ||
          offset < maxExtent - 0.5;
      if (offset < maxExtent) {
        _scrollController.jumpTo(maxExtent);
      }
      final nextStalled = madeProgress ? 0 : stalledFrames + 1;
      if (nextStalled >= 3 || attempts >= 64) {
        _cancelScrollReveal();
        return;
      }
      _scheduleScrollToImportedCard(
        configUuid: configUuid,
        revision: revision,
        token: activeToken,
        attempts: attempts + 1,
        stalledFrames: nextStalled,
        prevMaxExtent: maxExtent,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final viewmodel = widget.viewmodel;
    return Scaffold(
      floatingActionButton: _PageButtons(viewmodel: viewmodel),
      body: ImageImportArea(
        ignoreWhenTextEditing: true,
        child: ListenableBuilder(
          listenable: viewmodel.promptSchemeChanges,
          builder: (context, _) {
            viewmodel.syncPromptSchemeViewState();
            final config = viewmodel.payloadConfig;
            final currentUuid = viewmodel.currentConfigUuid;
            final revision = config.importedFixedRevision;
            if (viewmodel.consumePendingImportedFixedScroll()) {
              _scheduleScrollToImportedCard(
                configUuid: currentUuid,
                revision: revision,
              );
            } else if (_hasActiveReveal &&
                (_revealConfigUuid != currentUuid ||
                    _revealRevision != revision ||
                    !config.usingImportedFixedProfile)) {
              _cancelScrollReveal();
            }
            final schemes = config.promptSchemes;
            return NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (!_hasActiveReveal) return false;
                if (notification is ScrollStartNotification &&
                    notification.dragDetails != null) {
                  _cancelScrollReveal();
                } else if (notification is UserScrollNotification &&
                    notification.direction != ScrollDirection.idle) {
                  _cancelScrollReveal();
                }
                return false;
              },
              child: ListView.builder(
                key: const PageStorageKey('prompt-scheme-list'),
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 232),
                itemCount: schemes.length + 3,
                findChildIndexCallback: (key) {
                  if (key is ObjectKey) {
                    final index = schemes.indexWhere(
                      (scheme) => identical(scheme.profile, key.value),
                    );
                    return index < 0 ? null : index;
                  }
                  if (key == const ValueKey<String>('prompt-scheme-add-item')) {
                    return schemes.length;
                  }
                  if (key ==
                      const ValueKey<String>(
                          'prompt-scheme-imported-divider')) {
                    return schemes.length + 1;
                  }
                  if (key ==
                      const ValueKey<String>('imported-fixed-card-item')) {
                    return schemes.length + 2;
                  }
                  return null;
                },
                itemBuilder: (context, index) {
                  if (index == schemes.length) {
                    return _NewSchemeButton(
                      key: const ValueKey<String>('prompt-scheme-add-item'),
                      viewmodel: viewmodel,
                    );
                  }
                  if (index == schemes.length + 1) {
                    return const _ImportedFixedDivider(
                      key: ValueKey<String>('prompt-scheme-imported-divider'),
                    );
                  }
                  if (index == schemes.length + 2) {
                    return KeyedSubtree(
                      key: const ValueKey<String>('imported-fixed-card-item'),
                      child: _ImportedFixedSchemeCard(
                        cardKey: _importedCardKey,
                        viewmodel: viewmodel,
                        isActive: config.usingImportedFixedProfile,
                        isExpanded: viewmodel.isImportedFixedExpanded,
                        canChange: viewmodel.canChangePromptSchemes,
                      ),
                    );
                  }
                  final scheme = schemes[index];
                  return _PromptSchemeCard(
                    key: ObjectKey(scheme.profile),
                    viewmodel: viewmodel,
                    scheme: scheme,
                    index: index,
                    isLast: index == schemes.length - 1,
                    isActive: !config.usingImportedFixedProfile &&
                        index == config.currentPromptSchemeIndex,
                    isExpanded: viewmodel.isPromptSchemeExpanded(scheme),
                    canChange: viewmodel.canChangePromptSchemes,
                    canDelete: viewmodel.canDeletePromptScheme,
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PageButtons extends StatelessWidget {
  const _PageButtons({required this.viewmodel});

  final ConfigPageViewmodel viewmodel;

  @override
  Widget build(BuildContext context) {
    final generationViewmodel = GetIt.I.isRegistered<GenerationPageViewmodel>()
        ? GetIt.I<GenerationPageViewmodel>()
        : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        PromptModeSwitchButton(
          payloadConfig: viewmodel.payloadConfig,
          onChanged: () {},
          heroTag: 'config-fab-mode',
          generationViewmodel: generationViewmodel,
        ),
        const SizedBox(height: 20),
        FloatingActionButton(
          heroTag: 'config-fab-saved',
          tooltip: tr('manage_saved_configs'),
          onPressed: () => openSavedConfigList(
            context,
            viewmodel.activePromptViewmodel,
            configList: viewmodel.payloadConfig.sharedSavedPromptConfigList,
          ),
          child: const Icon(Icons.format_list_bulleted),
        ),
        const SizedBox(height: 20),
        ListenableBuilder(
          listenable: generationBusyListenable(generation: generationViewmodel),
          builder: (context, _) {
            final locked = isGenerationBusy(generation: generationViewmodel);
            return FloatingActionButton(
              heroTag: 'config-fab-import',
              tooltip: tr(
                locked
                    ? 'prompt_scheme_locked_generating'
                    : 'import_metadata_from_image',
              ),
              onPressed: locked
                  ? null
                  : () => showImportMetadataDialog(
                        context,
                        viewmodel.activeParametersViewmodel,
                      ),
              child: const Icon(Icons.image_outlined),
            );
          },
        ),
      ],
    );
  }
}

class _NewSchemeButton extends StatelessWidget {
  const _NewSchemeButton({super.key, required this.viewmodel});

  final ConfigPageViewmodel viewmodel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Tooltip(
        message: viewmodel.canChangePromptSchemes
            ? context.tr('prompt_scheme_new_hint')
            : context.tr('prompt_scheme_locked_generating'),
        child: OutlinedButton.icon(
          key: const Key('prompt-scheme-add'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(46),
            foregroundColor: colors.primary,
            side: BorderSide(color: colors.outlineVariant),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          onPressed: viewmodel.canChangePromptSchemes
              ? () => viewmodel.createPromptScheme(
                    viewmodel.payloadConfig.nextPromptSchemeName(
                      (number) => tr(
                        'prompt_scheme_default_name',
                        namedArgs: {'number': '$number'},
                      ),
                    ),
                  )
              : null,
          icon: const Icon(Icons.add, size: 20),
          label: Text(context.tr('prompt_scheme_new')),
        ),
      ),
    );
  }
}

class _PromptSchemeCard extends StatefulWidget {
  const _PromptSchemeCard({
    super.key,
    required this.viewmodel,
    required this.scheme,
    required this.index,
    required this.isLast,
    required this.isActive,
    required this.isExpanded,
    required this.canChange,
    required this.canDelete,
  });

  final ConfigPageViewmodel viewmodel;
  final PromptScheme scheme;
  final int index;
  final bool isLast;
  final bool isActive;
  final bool isExpanded;
  final bool canChange;
  final bool canDelete;

  @override
  State<_PromptSchemeCard> createState() => _PromptSchemeCardState();
}

typedef _SchemeSlot = (PromptMode, int);

class _PromptSchemeCardState extends State<_PromptSchemeCard>
    with SingleTickerProviderStateMixin {
  late final PromptTabViewmodel _randomPromptVm;
  late final ParametersConfigViewmodel _randomParamsVm;
  late final PromptTabViewmodel _fixedPromptVm;
  late final ParametersConfigViewmodel _fixedParamsVm;
  late final TextEditingController _nameController;
  late final FocusNode _nameFocus;
  late final TabController _tabController;
  late int _shownTab;
  late String _randomModel;
  late String _fixedModel;

  /// Each `(PromptMode, tabIndex)` slot is created lazily on first display and
  /// kept mounted while the card stays expanded so tab and mode switches
  /// appear on the first frame without losing state.
  final Map<_SchemeSlot, Widget> _cachedSlots = {};

  @override
  void initState() {
    super.initState();
    _randomPromptVm = PromptTabViewmodel(
      payloadConfig: widget.viewmodel.payloadConfig,
      profile: widget.scheme.profile,
      mode: PromptMode.random,
    );
    _randomParamsVm = ParametersConfigViewmodel(
      profile: widget.scheme.profile,
      mode: PromptMode.random,
    );
    _fixedPromptVm = PromptTabViewmodel(
      payloadConfig: widget.viewmodel.payloadConfig,
      profile: widget.scheme.fixedProfile,
      mode: PromptMode.fixed,
      showFixedBanner: false,
    );
    _fixedParamsVm = ParametersConfigViewmodel(
      profile: widget.scheme.fixedProfile,
      mode: PromptMode.fixed,
    );
    _nameController = TextEditingController(text: widget.scheme.name);
    _nameFocus = FocusNode()
      ..addListener(() {
        if (!_nameFocus.hasFocus) _commitName();
      });
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.viewmodel.selectedTab(widget.scheme),
    )..addListener(_onTabChanged);
    _shownTab = _tabController.index;
    _randomModel = widget.scheme.profile.paramConfig.model;
    _fixedModel = widget.scheme.fixedProfile.paramConfig.model;
    _randomParamsVm.addListener(_onRandomParametersChanged);
    _fixedParamsVm.addListener(_onFixedParametersChanged);
  }

  /// The kept prompt tab depends on the model (character limit, notices).
  void _onRandomParametersChanged() {
    final model = widget.scheme.profile.paramConfig.model;
    if (model == _randomModel) return;
    _randomModel = model;
    _randomPromptVm.notifyConfigChanged();
  }

  void _onFixedParametersChanged() {
    final model = widget.scheme.fixedProfile.paramConfig.model;
    if (model == _fixedModel) return;
    _fixedModel = model;
    _fixedPromptVm.notifyConfigChanged();
  }

  /// Runs on the controller's first notification, when the index has already
  /// changed: the content switches at once while the indicator animates.
  void _onTabChanged() {
    final index = _tabController.index;
    if (index == _shownTab) return;
    widget.viewmodel.setSelectedTab(widget.scheme, index);
    setState(() {
      _shownTab = index;
    });
  }

  @override
  void didUpdateWidget(covariant _PromptSchemeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_nameFocus.hasFocus && _nameController.text != widget.scheme.name) {
      _nameController.text = widget.scheme.name;
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _randomParamsVm.removeListener(_onRandomParametersChanged);
    _fixedParamsVm.removeListener(_onFixedParametersChanged);
    _nameController.dispose();
    _nameFocus.dispose();
    _randomPromptVm.dispose();
    _randomParamsVm.dispose();
    _fixedPromptVm.dispose();
    _fixedParamsVm.dispose();
    super.dispose();
  }

  Widget _slotWidget(_SchemeSlot slot) {
    return _cachedSlots.putIfAbsent(slot, () {
      return switch (slot) {
        (PromptMode.random, 0) => PromptTabContent(viewmodel: _randomPromptVm),
        (PromptMode.random, 1) => ParametersConfigView(
            viewmodel: _randomParamsVm,
            embedded: true,
          ),
        (PromptMode.fixed, 0) => PromptTabContent(viewmodel: _fixedPromptVm),
        (PromptMode.fixed, 1) => ParametersConfigView(
            viewmodel: _fixedParamsVm,
            embedded: true,
          ),
        _ => throw StateError('Unsupported scheme slot $slot'),
      };
    });
  }

  void _commitName() {
    final text = _nameController.text;
    if (text.trim() == widget.scheme.name) {
      _nameController.text = widget.scheme.name;
      return;
    }
    final error = widget.viewmodel.validatePromptSchemeName(
      text,
      index: widget.index,
    );
    if (error == null) {
      widget.viewmodel.renamePromptScheme(widget.index, text);
      return;
    }
    _nameController.text = widget.scheme.name;
    showErrorBar(
      context,
      context.tr(
        error == PromptSchemeNameError.empty
            ? 'prompt_scheme_name_empty'
            : 'prompt_scheme_name_duplicate',
      ),
    );
  }

  Future<void> _delete() async {
    if (isGenerationBusy()) {
      showGenerationLockedError(context);
      return;
    }
    final targetScheme = widget.scheme;
    final initialUuid = widget.viewmodel.currentConfigUuid;
    int targetIndex() {
      if (widget.viewmodel.currentConfigUuid != initialUuid) return -1;
      return widget.viewmodel.payloadConfig.promptSchemes.indexWhere(
        (s) => identical(s, targetScheme),
      );
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: Listenable.merge([
          generationBusyListenable(),
          widget.viewmodel.promptSchemeChanges,
        ]),
        builder: (dialogContext, _) {
          final locked = isGenerationBusy();
          final liveIndex = targetIndex();
          final canDeleteNow = liveIndex >= 0 &&
              widget.viewmodel.payloadConfig.promptSchemes.length > 1;
          final targetChanged = !canDeleteNow;
          return AlertDialog(
            title: Text(dialogContext.tr('prompt_scheme_delete')),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text([
                    dialogContext.tr(
                      'prompt_scheme_delete_confirm',
                      namedArgs: {'name': targetScheme.name},
                    ),
                    if (widget.isActive)
                      dialogContext.tr('prompt_scheme_delete_active_note'),
                  ].join('\n')),
                  if (locked) ...[
                    const SizedBox(height: 12),
                    Text(
                      dialogContext.tr('prompt_scheme_locked_generating'),
                      style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error,
                      ),
                    ),
                  ] else if (targetChanged) ...[
                    const SizedBox(height: 12),
                    Text(
                      dialogContext.tr('prompt_mode_target_changed'),
                      style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(dialogContext.tr('cancel')),
              ),
              Tooltip(
                message: dialogContext.tr(
                  locked
                      ? 'prompt_scheme_locked_generating'
                      : targetChanged
                          ? 'prompt_mode_target_changed'
                          : 'delete',
                ),
                child: FilledButton(
                  key: const Key('prompt-scheme-delete-confirm'),
                  onPressed: (locked || targetChanged)
                      ? null
                      : () {
                          if (isGenerationBusy() || targetIndex() < 0) {
                            Navigator.of(dialogContext).pop(false);
                            if (mounted) {
                              showGenerationLockedError(context);
                            }
                            return;
                          }
                          Navigator.of(dialogContext).pop(true);
                        },
                  child: Text(dialogContext.tr('delete')),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true || !mounted) return;
    if (isGenerationBusy()) {
      showGenerationLockedError(context);
      return;
    }
    final liveIndex = targetIndex();
    if (liveIndex < 0 ||
        widget.viewmodel.payloadConfig.promptSchemes.length <= 1) {
      return;
    }
    widget.viewmodel.deletePromptScheme(liveIndex);
  }

  VoidCallback? get _moveUp => widget.canChange && widget.index > 0
      ? () => widget.viewmodel.movePromptScheme(widget.index, widget.index - 1)
      : null;

  VoidCallback? get _moveDown => widget.canChange && !widget.isLast
      ? () => widget.viewmodel.movePromptScheme(widget.index, widget.index + 1)
      : null;

  VoidCallback? get _deleteAction => widget.canDelete ? _delete : null;

  void _toggleExpanded() =>
      widget.viewmodel.togglePromptSchemeExpanded(widget.scheme);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final active = widget.isActive;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        key: Key('prompt-scheme-card-${widget.index}'),
        color: colors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color:
                active ? colors.primary.withAlpha(150) : colors.outlineVariant,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(context),
            if (widget.isExpanded) _buildBody(context),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = widget.isActive;
    final foreground = active ? colors.primary : colors.onSurface;
    return Material(
      // Lighter than the section headers inside the card: the outline, the
      // badge and the icon mark the active scheme, not a block of color.
      color: active ? colors.primary.withAlpha(16) : Colors.transparent,
      child: InkWell(
        key: const Key('prompt-scheme-header'),
        onTap: _toggleExpanded,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compactMode =
                constraints.maxWidth < _compactCardWidthBreakpoint;
            final compactChrome =
                constraints.maxWidth < _compactActionButtonsCardWidth;
            final twoRow = constraints.maxWidth < _twoRowPhoneHeaderCardWidth;
            final titleRow = Row(
              children: [
                Icon(
                  active ? Icons.layers : Icons.layers_outlined,
                  size: compactChrome ? 18 : 20,
                  color: active ? colors.primary : colors.onSurfaceVariant,
                ),
                SizedBox(width: compactChrome ? 4 : 10),
                Expanded(
                  child: _HeaderTitleWithBadge(
                    title: _buildNameField(theme, foreground),
                    isActive: active,
                    compact: compactChrome,
                  ),
                ),
                if (!twoRow) ...[
                  SizedBox(width: compactChrome ? 2 : 8),
                  _buildModeToggle(
                    context,
                    compact: compactMode,
                    dense: compactChrome,
                  ),
                  SizedBox(width: compactChrome ? 2 : 4),
                  if (compactChrome)
                    _buildCompactMenu(context)
                  else ...[
                    _HeaderButton(
                      buttonKey: const Key('prompt-scheme-move-up'),
                      tooltip: 'prompt_scheme_move_up',
                      icon: Icons.arrow_upward,
                      onPressed: _moveUp,
                    ),
                    _HeaderButton(
                      buttonKey: const Key('prompt-scheme-move-down'),
                      tooltip: 'prompt_scheme_move_down',
                      icon: Icons.arrow_downward,
                      onPressed: _moveDown,
                    ),
                  ],
                  _SchemeActiveSwitch(
                    switchKey: const Key('prompt-scheme-active-switch'),
                    isActive: active,
                    canChange: widget.canChange,
                    compact: compactChrome,
                    activeTooltipKey: 'prompt_scheme_active_hint',
                    onActivate: () =>
                        widget.viewmodel.activatePromptScheme(widget.index),
                  ),
                  if (!compactChrome)
                    _HeaderButton(
                      buttonKey: const Key('prompt-scheme-delete'),
                      tooltip: 'delete',
                      icon: Icons.delete_outline,
                      onPressed: _deleteAction,
                    ),
                ],
                _HeaderButton(
                  buttonKey: const Key('prompt-scheme-expand'),
                  tooltip: widget.isExpanded
                      ? 'prompt_scheme_collapse'
                      : 'prompt_scheme_expand',
                  icon:
                      widget.isExpanded ? Icons.expand_less : Icons.expand_more,
                  compact: compactChrome,
                  onPressed: _toggleExpanded,
                ),
              ],
            );
            return Padding(
              padding: EdgeInsets.fromLTRB(
                compactChrome ? 8 : 14,
                6,
                compactChrome ? 4 : 6,
                6,
              ),
              child: IconTheme.merge(
                data: IconThemeData(color: colors.onSurfaceVariant),
                child: !twoRow
                    ? titleRow
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          titleRow,
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              const SizedBox(width: 22),
                              _buildModeToggle(
                                context,
                                compact: true,
                                dense: true,
                              ),
                              const Spacer(),
                              _buildCompactMenu(context),
                              _SchemeActiveSwitch(
                                switchKey: const Key(
                                  'prompt-scheme-active-switch',
                                ),
                                isActive: active,
                                canChange: widget.canChange,
                                compact: true,
                                activeTooltipKey: 'prompt_scheme_active_hint',
                                onActivate: () => widget.viewmodel
                                    .activatePromptScheme(widget.index),
                              ),
                            ],
                          ),
                        ],
                      ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildModeToggle(
    BuildContext context, {
    required bool compact,
    bool dense = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isFixed = widget.scheme.mode == PromptMode.fixed;
    final canChange = widget.canChange;

    if (compact) {
      final accent = isFixed ? colors.tertiary : colors.primary;
      final fg = canChange ? accent : colors.onSurface.withAlpha(97);
      return Tooltip(
        message: context.tr(
          canChange
              ? 'prompt_scheme_mode_switch_tooltip'
              : 'prompt_scheme_locked_generating',
        ),
        child: Material(
          color: accent.withAlpha(canChange ? 18 : 8),
          borderRadius: BorderRadius.circular(999),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const Key('prompt-scheme-mode-toggle'),
            onTap: canChange
                ? () => widget.viewmodel.setPromptSchemeMode(
                      widget.index,
                      isFixed ? PromptMode.random : PromptMode.fixed,
                    )
                : () {},
            splashFactory: canChange ? null : NoSplash.splashFactory,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: accent.withAlpha(canChange ? 85 : 35),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isFixed ? Icons.push_pin_outlined : Icons.shuffle,
                    size: 13,
                    color: fg,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    context.tr(
                      isFixed
                          ? 'prompt_scheme_mode_fixed_short'
                          : 'prompt_scheme_mode_random_short',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: context.tr(
        canChange
            ? 'prompt_scheme_mode_switch_tooltip'
            : 'prompt_scheme_locked_generating',
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withAlpha(90),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: colors.outlineVariant.withAlpha(140)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ModeSegment(
                segmentKey: const Key('prompt-scheme-mode-random'),
                icon: Icons.shuffle,
                label: context.tr('prompt_scheme_mode_random_short'),
                selected: !isFixed,
                accent: colors.primary,
                canChange: canChange,
                dense: dense,
                onTap: () => widget.viewmodel.setPromptSchemeMode(
                  widget.index,
                  PromptMode.random,
                ),
              ),
              _ModeSegment(
                segmentKey: const Key('prompt-scheme-mode-fixed'),
                icon: Icons.push_pin_outlined,
                label: context.tr('prompt_scheme_mode_fixed_short'),
                selected: isFixed,
                accent: colors.tertiary,
                canChange: canChange,
                dense: dense,
                onTap: () => widget.viewmodel.setPromptSchemeMode(
                  widget.index,
                  PromptMode.fixed,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNameField(ThemeData theme, Color foreground) {
    final style = theme.textTheme.titleMedium?.copyWith(
      color: foreground,
      fontWeight: FontWeight.w600,
    );
    return IntrinsicWidth(
      child: TextField(
        key: const Key('prompt-scheme-name-field'),
        controller: _nameController,
        focusNode: _nameFocus,
        readOnly: !widget.canChange,
        style: style,
        maxLines: 1,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _nameFocus.unfocus(),
        decoration: const InputDecoration(
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
          isDense: true,
          contentPadding: EdgeInsets.symmetric(vertical: 8),
        ),
      ),
    );
  }

  Widget _buildCompactMenu(BuildContext context) {
    PopupMenuItem<VoidCallback> item(
      String key,
      String label,
      IconData icon,
      VoidCallback? action,
    ) {
      return PopupMenuItem(
        key: Key(key),
        value: action,
        enabled: action != null,
        child: Row(
          children: [
            Icon(icon, size: 20),
            const SizedBox(width: 12),
            Text(context.tr(label)),
          ],
        ),
      );
    }

    return PopupMenuButton<VoidCallback>(
      key: const Key('prompt-scheme-more'),
      tooltip: context.tr('prompt_scheme_more'),
      icon: const Icon(Icons.more_horiz, size: 20),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        minimumSize: const Size(30, 36),
        fixedSize: const Size(30, 36),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      constraints: const BoxConstraints(minWidth: 160),
      onSelected: (action) => action(),
      itemBuilder: (context) => [
        item('prompt-scheme-move-up', 'prompt_scheme_move_up',
            Icons.arrow_upward, _moveUp),
        item('prompt-scheme-move-down', 'prompt_scheme_move_down',
            Icons.arrow_downward, _moveDown),
        item('prompt-scheme-delete', 'delete', Icons.delete_outline,
            _deleteAction),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    final activeSlot = (widget.scheme.mode, _shownTab);
    _slotWidget(activeSlot);
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CardTabHeader(
            tabController: _tabController,
            compact: constraints.maxWidth < _compactCardWidthBreakpoint,
            showCharacters: _shownTab == 0,
            characterButtonKey: const Key('prompt-scheme-characters'),
            promptViewmodel: widget.scheme.mode == PromptMode.fixed
                ? _fixedPromptVm
                : _randomPromptVm,
          ),
          for (final entry in _cachedSlots.entries)
            Visibility(
              key: ValueKey<_SchemeSlot>(entry.key),
              visible: entry.key == activeSlot,
              maintainState: true,
              child: ExcludeFocus(
                excluding: entry.key != activeSlot,
                child: entry.value,
              ),
            ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

class _ImportedFixedDivider extends StatelessWidget {
  const _ImportedFixedDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 10),
      child: Divider(
        height: 1,
        color: colors.outlineVariant.withAlpha(120),
      ),
    );
  }
}

class _ImportedFixedSchemeCard extends StatelessWidget {
  const _ImportedFixedSchemeCard({
    required this.cardKey,
    required this.viewmodel,
    required this.isActive,
    required this.isExpanded,
    required this.canChange,
  });

  final GlobalKey cardKey;
  final ConfigPageViewmodel viewmodel;
  final bool isActive;
  final bool isExpanded;
  final bool canChange;

  void _saveAsScheme(BuildContext context) {
    if (!canChange) return;
    final nextName = viewmodel.payloadConfig.nextPromptSchemeName(
      (number) => tr(
        'prompt_scheme_default_name',
        namedArgs: {'number': '$number'},
      ),
    );
    final savedName = viewmodel.saveImportedFixedAsScheme(nextName);
    if (savedName != null && context.mounted) {
      showInfoBar(
        context,
        context.tr(
          'prompt_scheme_save_imported_saved',
          namedArgs: {'name': savedName},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final config = viewmodel.payloadConfig;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: KeyedSubtree(
        key: cardKey,
        child: Material(
          key: const Key('imported-fixed-scheme-card'),
          color: colors.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: isActive
                  ? colors.primary.withAlpha(150)
                  : colors.outlineVariant,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(context, theme, colors),
              if (isExpanded)
                _ImportedFixedCardBody(
                  key: ValueKey<int>(config.importedFixedRevision),
                  viewmodel: viewmodel,
                  profile: config.fixedProfile,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ThemeData theme,
    ColorScheme colors,
  ) {
    final foreground = isActive ? colors.primary : colors.onSurface;
    return Material(
      color: isActive ? colors.primary.withAlpha(16) : Colors.transparent,
      child: InkWell(
        key: const Key('imported-fixed-header'),
        onTap: viewmodel.toggleImportedFixedExpanded,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compactChrome =
                constraints.maxWidth < _compactActionButtonsCardWidth;
            final twoRow = constraints.maxWidth < _twoRowPhoneHeaderCardWidth;
            final titleRow = Row(
              children: [
                Icon(
                  isActive ? Icons.push_pin : Icons.push_pin_outlined,
                  size: compactChrome ? 18 : 20,
                  color: isActive ? colors.primary : colors.onSurfaceVariant,
                ),
                SizedBox(width: compactChrome ? 4 : 10),
                Expanded(
                  child: _HeaderTitleWithBadge(
                    title: Text(
                      context.tr('prompt_scheme_imported_fixed_title'),
                      maxLines: compactChrome ? 3 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    isActive: isActive,
                    compact: compactChrome,
                  ),
                ),
                if (!twoRow) ...[
                  SizedBox(width: compactChrome ? 2 : 8),
                  _buildSaveAsSchemeButton(
                    context,
                    compact: compactChrome,
                  ),
                  _SchemeActiveSwitch(
                    switchKey: const Key('imported-fixed-active-switch'),
                    isActive: isActive,
                    canChange: canChange,
                    compact: compactChrome,
                    activeTooltipKey: 'prompt_scheme_imported_active_hint',
                    onActivate: viewmodel.activateImportedFixedProfile,
                  ),
                ],
                _HeaderButton(
                  buttonKey: const Key('imported-fixed-expand'),
                  tooltip: isExpanded
                      ? 'prompt_scheme_collapse'
                      : 'prompt_scheme_expand',
                  icon: isExpanded ? Icons.expand_less : Icons.expand_more,
                  compact: compactChrome,
                  onPressed: viewmodel.toggleImportedFixedExpanded,
                ),
              ],
            );
            return Padding(
              padding: EdgeInsets.fromLTRB(
                compactChrome ? 8 : 14,
                6,
                compactChrome ? 4 : 6,
                6,
              ),
              child: IconTheme.merge(
                data: IconThemeData(color: colors.onSurfaceVariant),
                child: !twoRow
                    ? titleRow
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          titleRow,
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              const SizedBox(width: 22),
                              _buildSaveAsSchemeButton(
                                context,
                                compact: true,
                              ),
                              const Spacer(),
                              _SchemeActiveSwitch(
                                switchKey: const Key(
                                  'imported-fixed-active-switch',
                                ),
                                isActive: isActive,
                                canChange: canChange,
                                compact: true,
                                activeTooltipKey:
                                    'prompt_scheme_imported_active_hint',
                                onActivate:
                                    viewmodel.activateImportedFixedProfile,
                              ),
                            ],
                          ),
                        ],
                      ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSaveAsSchemeButton(
    BuildContext context, {
    required bool compact,
  }) {
    final tooltip = context.tr(
      canChange
          ? 'prompt_scheme_save_as_scheme'
          : 'prompt_scheme_locked_generating',
    );
    final Widget button;
    if (compact) {
      button = IconButton(
        key: const Key('imported-fixed-save-as-scheme'),
        tooltip: tooltip,
        onPressed: canChange ? () => _saveAsScheme(context) : null,
        icon: const Icon(Icons.bookmark_add_outlined, size: 20),
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      );
    } else {
      button = Tooltip(
        message: tooltip,
        child: TextButton.icon(
          key: const Key('imported-fixed-save-as-scheme'),
          onPressed: canChange ? () => _saveAsScheme(context) : null,
          style: TextButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
          ),
          icon: const Icon(Icons.bookmark_add_outlined, size: 18),
          label: Text(context.tr('prompt_scheme_save_as_scheme')),
        ),
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: canChange ? null : () {},
      child: button,
    );
  }
}

class _ImportedFixedCardBody extends StatefulWidget {
  const _ImportedFixedCardBody({
    super.key,
    required this.viewmodel,
    required this.profile,
  });

  final ConfigPageViewmodel viewmodel;
  final GenerationProfile profile;

  @override
  State<_ImportedFixedCardBody> createState() => _ImportedFixedCardBodyState();
}

class _ImportedFixedCardBodyState extends State<_ImportedFixedCardBody>
    with SingleTickerProviderStateMixin {
  late final PromptTabViewmodel _promptViewmodel;
  late final ParametersConfigViewmodel _parametersViewmodel;
  late final TabController _tabController;
  late int _shownTab;
  late String _lastModel;
  final Map<int, Widget> _cachedTabs = {};

  @override
  void initState() {
    super.initState();
    _promptViewmodel = PromptTabViewmodel(
      payloadConfig: widget.viewmodel.payloadConfig,
      profile: widget.profile,
      mode: PromptMode.fixed,
      showFixedBanner: false,
    );
    _parametersViewmodel = ParametersConfigViewmodel(
      profile: widget.profile,
      mode: PromptMode.fixed,
    );
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.viewmodel.importedFixedTab,
    )..addListener(_onTabChanged);
    _shownTab = _tabController.index;
    _lastModel = widget.profile.paramConfig.model;
    _parametersViewmodel.addListener(_onParametersChanged);
  }

  void _onParametersChanged() {
    final model = widget.profile.paramConfig.model;
    if (model == _lastModel) return;
    _lastModel = model;
    _promptViewmodel.notifyConfigChanged();
  }

  void _onTabChanged() {
    final index = _tabController.index;
    if (index == _shownTab) return;
    widget.viewmodel.setSelectedImportedFixedTab(index);
    setState(() {
      _shownTab = index;
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _parametersViewmodel.removeListener(_onParametersChanged);
    _promptViewmodel.dispose();
    _parametersViewmodel.dispose();
    super.dispose();
  }

  Widget _tabWidget(int tab) {
    return _cachedTabs.putIfAbsent(tab, () {
      return tab == 0
          ? PromptTabContent(viewmodel: _promptViewmodel)
          : ParametersConfigView(
              viewmodel: _parametersViewmodel,
              embedded: true,
            );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    _tabWidget(_shownTab);
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
            child: Text(
              context.tr('prompt_scheme_imported_fixed_hint'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
          _CardTabHeader(
            tabController: _tabController,
            compact: constraints.maxWidth < _compactCardWidthBreakpoint,
            showCharacters: _shownTab == 0,
            characterButtonKey: const Key('imported-fixed-characters'),
            promptViewmodel: _promptViewmodel,
          ),
          for (final entry in _cachedTabs.entries)
            Visibility(
              key: ValueKey<int>(entry.key),
              visible: entry.key == _shownTab,
              maintainState: true,
              child: ExcludeFocus(
                excluding: entry.key != _shownTab,
                child: entry.value,
              ),
            ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

class _CardTabHeader extends StatelessWidget {
  const _CardTabHeader({
    required this.tabController,
    required this.compact,
    required this.showCharacters,
    required this.characterButtonKey,
    required this.promptViewmodel,
  });

  final TabController tabController;
  final bool compact;
  final bool showCharacters;
  final Key characterButtonKey;
  final PromptTabViewmodel promptViewmodel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: colors.outlineVariant.withAlpha(120)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: TabBar(
              controller: tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              dividerHeight: 0,
              labelPadding: const EdgeInsets.symmetric(horizontal: 14),
              labelStyle: theme.textTheme.titleSmall,
              tabs: [
                Tab(height: 40, text: tr('generation_prompt_config')),
                Tab(height: 40, text: tr('generation_parameters')),
              ],
            ),
          ),
          if (showCharacters) _buildCharactersButton(context),
          const SizedBox(width: 6),
        ],
      ),
    );
  }

  Widget _buildCharactersButton(BuildContext context) {
    void open() => showCharacterRearrangeDialog(context, promptViewmodel);
    if (compact) {
      return _HeaderButton(
        buttonKey: characterButtonKey,
        tooltip: 'rearrange_characters',
        icon: Icons.group_outlined,
        onPressed: open,
      );
    }
    return TextButton.icon(
      key: characterButtonKey,
      onPressed: open,
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      icon: const Icon(Icons.group_outlined, size: 18),
      label: Text(context.tr('rearrange_characters')),
    );
  }
}

class _ModeSegment extends StatelessWidget {
  const _ModeSegment({
    required this.segmentKey,
    required this.icon,
    required this.label,
    required this.selected,
    required this.accent,
    required this.canChange,
    required this.onTap,
    this.dense = false,
  });

  final Key segmentKey;
  final IconData icon;
  final String label;
  final bool selected;
  final Color accent;
  final bool canChange;
  final VoidCallback onTap;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = !canChange
        ? colors.onSurface.withAlpha(97)
        : selected
            ? accent
            : colors.onSurfaceVariant;
    return Material(
      color:
          selected ? accent.withAlpha(canChange ? 26 : 12) : Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: segmentKey,
        onTap: canChange ? onTap : () {},
        splashFactory: canChange ? null : NoSplash.splashFactory,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: dense ? 5 : 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: foreground),
              SizedBox(width: dense ? 2 : 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: foreground,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    required this.buttonKey,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.compact = false,
  });

  final Key buttonKey;
  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: buttonKey,
      tooltip: context.tr(tooltip),
      onPressed: onPressed,
      icon: Icon(icon, size: 20),
      constraints:
          BoxConstraints.tightFor(width: compact ? 32 : 36, height: 36),
      padding: EdgeInsets.zero,
      color: IconTheme.of(context).color,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

class _HeaderTitleWithBadge extends StatelessWidget {
  const _HeaderTitleWithBadge({
    required this.title,
    required this.isActive,
    required this.compact,
  });

  final Widget title;
  final bool isActive;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: title),
            if (isActive) ...[
              SizedBox(width: compact ? 4 : 8),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth:
                      math.max(0, constraints.maxWidth - (compact ? 4 : 8)),
                ),
                child: _ActiveBadge(compact: compact),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SchemeActiveSwitch extends StatelessWidget {
  const _SchemeActiveSwitch({
    required this.switchKey,
    required this.isActive,
    required this.canChange,
    required this.activeTooltipKey,
    required this.onActivate,
    this.compact = false,
  });

  final Key switchKey;
  final bool isActive;
  final bool canChange;
  final String activeTooltipKey;
  final VoidCallback onActivate;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: context.tr(
        isActive
            ? activeTooltipKey
            : canChange
                ? 'prompt_scheme_activate'
                : 'prompt_scheme_locked_generating',
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 2),
        child: SizedBox(
          width: compact ? 44 : 48,
          height: 32,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Switch(
              key: switchKey,
              value: isActive,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              // One target always stays active: turning off the active switch
              // is a no-op and keeps its full color instead of looking disabled.
              onChanged: isActive
                  ? (_) {}
                  : canChange
                      ? (_) => onActivate()
                      : null,
            ),
          ),
        ),
      ),
    );
  }
}

class _ActiveBadge extends StatelessWidget {
  const _ActiveBadge({this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('prompt-scheme-active-badge'),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 8,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withAlpha(28),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: theme.colorScheme.primary.withAlpha(90)),
      ),
      child: Text(
        context.tr('prompt_scheme_active_badge'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
