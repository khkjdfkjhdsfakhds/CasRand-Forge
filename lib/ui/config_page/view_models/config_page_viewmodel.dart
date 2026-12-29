import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:get_it/get_it.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/services/config_service.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/parameters_config/view_models/parameters_config_viewmodel.dart';
import 'package:nai_casrand/ui/prompt_tab/view_models/prompt_tab_viewmodel.dart';

class ConfigPageViewmodel extends ChangeNotifier {
  PayloadConfig get payloadConfig => GetIt.I();

  ConfigPageViewmodel() {
    if (GetIt.I.isRegistered<PayloadConfig>()) {
      _lastSeenImportedFixedRevision = payloadConfig.importedFixedRevision;
    }
  }

  /// Follow the active profile; used by the page-level floating buttons.
  late final PromptTabViewmodel activePromptViewmodel =
      PromptTabViewmodel(payloadConfig: payloadConfig);
  late final ParametersConfigViewmodel activeParametersViewmodel =
      ParametersConfigViewmodel();

  Listenable get promptSchemeChanges => Listenable.merge([
        this,
        payloadConfig,
        generationBusyListenable(),
      ]);

  bool get isGenerating => isGenerationBusy();

  bool get isFixedMode => payloadConfig.promptMode == PromptMode.fixed;

  bool get canChangePromptSchemes => !isGenerating;

  bool get canDeletePromptScheme =>
      canChangePromptSchemes && payloadConfig.promptSchemes.length > 1;

  // ---------------------------------------------------------------------------
  // Which cards and tabs are open is view state only; it is keyed by scheme
  // name and tracked alongside ConfigService.currentUuid (plus object identity
  // fallback) so reloads preserve open cards while switching saved configs
  // resets cleanly even when both share identical scheme names.

  Set<String>? _expandedNames;
  Set<String> _knownNames = const {};
  Map<PromptScheme, String> _lastNameByScheme = Map.identity();
  String? _lastConfigUuid;
  bool _hasSyncedConfig = false;
  final Map<String, int> _selectedTabs = {};

  bool _importedFixedExpanded = false;
  int _importedFixedTab = 0;
  int? _lastSeenImportedFixedRevision;
  bool _pendingImportedFixedScroll = false;

  bool get isImportedFixedExpanded => _importedFixedExpanded;
  int get importedFixedTab => _importedFixedTab;

  bool consumePendingImportedFixedScroll() {
    if (!_pendingImportedFixedScroll) return false;
    _pendingImportedFixedScroll = false;
    return true;
  }

  String? get currentConfigUuid => _readConfigUuid();

  String? _readConfigUuid() {
    if (!GetIt.I.isRegistered<ConfigService>()) return null;
    try {
      return GetIt.I<ConfigService>().currentUuid;
    } on Error {
      // Isolated test fakes may leave `late String currentUuid` uninitialized.
      return null;
    }
  }

  void _migrateExternallyRenamedSchemes(List<PromptScheme> schemes) {
    final expanded = _expandedNames;
    if (expanded == null || _lastNameByScheme.isEmpty) return;
    final migratedKnown = Set<String>.from(_knownNames);
    for (final scheme in schemes) {
      final previousName = _lastNameByScheme[scheme];
      if (previousName == null || previousName == scheme.name) continue;
      if (expanded.remove(previousName)) expanded.add(scheme.name);
      final tab = _selectedTabs.remove(previousName);
      if (tab != null) _selectedTabs[scheme.name] = tab;
      migratedKnown.remove(previousName);
      migratedKnown.add(scheme.name);
    }
    _knownNames = migratedKnown;
  }

  /// Synchronizes view-only card expansion, tab selection, and imported-card
  /// auto-reveal with the active configuration.
  void syncPromptSchemeViewState() {
    final schemes = payloadConfig.promptSchemes;
    final names = {for (final s in schemes) s.name};
    final currentUuid = _readConfigUuid();
    final revision = payloadConfig.importedFixedRevision;

    final uuidChanged = _hasSyncedConfig &&
        currentUuid != null &&
        _lastConfigUuid != null &&
        currentUuid != _lastConfigUuid;

    if (!uuidChanged && _hasSyncedConfig) {
      _migrateExternallyRenamedSchemes(schemes);
    }

    final sharedIdentity = _lastNameByScheme.keys.any(
      (old) => schemes.any((s) => identical(s, old)),
    );
    final namesOverlap = names.intersection(_knownNames).isNotEmpty;
    final isNewConfig = !_hasSyncedConfig ||
        _expandedNames == null ||
        uuidChanged ||
        (!sharedIdentity && !namesOverlap);

    if (isNewConfig) {
      final importedWhileDetached = !_hasSyncedConfig &&
          _lastSeenImportedFixedRevision != null &&
          _lastSeenImportedFixedRevision != revision &&
          payloadConfig.usingImportedFixedProfile;
      _expandedNames = payloadConfig.usingImportedFixedProfile
          ? {}
          : {payloadConfig.currentPromptScheme.name};
      _selectedTabs.clear();
      _importedFixedExpanded = payloadConfig.usingImportedFixedProfile;
      _importedFixedTab = 0;
      _pendingImportedFixedScroll = importedWhileDetached;
      _lastSeenImportedFixedRevision = revision;
    } else if (_lastSeenImportedFixedRevision != revision) {
      _lastSeenImportedFixedRevision = revision;
      if (payloadConfig.usingImportedFixedProfile) {
        _importedFixedExpanded = true;
        _pendingImportedFixedScroll = true;
      }
    }

    _hasSyncedConfig = true;
    _lastConfigUuid = currentUuid;
    _knownNames = names;
    _lastNameByScheme = Map<PromptScheme, String>.identity();
    for (final scheme in schemes) {
      _lastNameByScheme[scheme] = scheme.name;
    }
  }

  bool isPromptSchemeExpanded(PromptScheme scheme) =>
      _expandedNames?.contains(scheme.name) ?? false;

  void togglePromptSchemeExpanded(PromptScheme scheme) {
    final expanded = _expandedNames ??= {};
    if (!expanded.remove(scheme.name)) expanded.add(scheme.name);
    notifyListeners();
  }

  int selectedTab(PromptScheme scheme) => _selectedTabs[scheme.name] ?? 0;

  void setSelectedTab(PromptScheme scheme, int tab) {
    _selectedTabs[scheme.name] = tab;
  }

  void toggleImportedFixedExpanded() {
    _importedFixedExpanded = !_importedFixedExpanded;
    notifyListeners();
  }

  void setSelectedImportedFixedTab(int tab) {
    _importedFixedTab = tab;
  }

  // ---------------------------------------------------------------------------
  // Scheme list and target changes

  bool activatePromptScheme(int index) {
    if (!canChangePromptSchemes) return false;
    if (!payloadConfig.selectPromptScheme(index)) return false;
    _saveAfterFrame();
    return true;
  }

  bool setPromptSchemeMode(int index, PromptMode mode) {
    if (!canChangePromptSchemes) return false;
    if (!payloadConfig.setPromptSchemeMode(index, mode)) return false;
    _saveAfterFrame();
    return true;
  }

  bool activateImportedFixedProfile() {
    if (!canChangePromptSchemes) return false;
    if (!payloadConfig.activateImportedFixedProfile()) return false;
    _saveAfterFrame();
    return true;
  }

  /// Appends a copy of the active scheme, collapsed and not yet active.
  void createPromptScheme(String name) {
    if (!canChangePromptSchemes) return;
    payloadConfig.createPromptSchemeFromCurrent(name, activate: false);
    _saveAfterFrame();
  }

  /// Saves the independent imported fixed area as a collapsed, inactive
  /// fixed-mode user scheme and returns its saved name, or null if locked.
  String? saveImportedFixedAsScheme(String name) {
    if (!canChangePromptSchemes) return null;
    payloadConfig.saveImportedFixedAsScheme(name, activate: false);
    _saveAfterFrame();
    return payloadConfig.promptSchemes.last.name;
  }

  bool renamePromptScheme(int index, String name) {
    if (!canChangePromptSchemes) return false;
    final scheme = payloadConfig.promptSchemes[index];
    final previous = scheme.name;
    if (!payloadConfig.renamePromptScheme(index, name)) return false;
    final renamed = scheme.name;
    if (_expandedNames?.remove(previous) ?? false) {
      _expandedNames!.add(renamed);
    }
    final tab = _selectedTabs.remove(previous);
    if (tab != null) _selectedTabs[renamed] = tab;
    if (_knownNames.contains(previous)) {
      _knownNames = (Set<String>.from(_knownNames)..remove(previous))
        ..add(renamed);
    }
    _lastNameByScheme[scheme] = renamed;
    _saveAfterFrame();
    return true;
  }

  bool movePromptScheme(int from, int to) {
    if (!canChangePromptSchemes) return false;
    if (!payloadConfig.movePromptScheme(from, to)) return false;
    _saveAfterFrame();
    return true;
  }

  bool deletePromptScheme(int index) {
    if (!canDeletePromptScheme ||
        index < 0 ||
        index >= payloadConfig.promptSchemes.length) {
      return false;
    }
    final scheme = payloadConfig.promptSchemes[index];
    final removed = scheme.name;
    payloadConfig.deletePromptScheme(index);
    _expandedNames?.remove(removed);
    _selectedTabs.remove(removed);
    _lastNameByScheme.remove(scheme);
    _knownNames = Set<String>.from(_knownNames)..remove(removed);
    _saveAfterFrame();
    return true;
  }

  PromptSchemeNameError? validatePromptSchemeName(
    String name, {
    required int index,
  }) {
    return payloadConfig.validatePromptSchemeName(name, ignoreIndex: index);
  }

  /// Serializing the whole configuration is left until the changed page has
  /// been painted, so a large configuration cannot delay the visible change.
  Future<void> _saveAfterFrame() async {
    await SchedulerBinding.instance.endOfFrame;
    if (GetIt.I.isRegistered<ConfigService>()) {
      await GetIt.I<ConfigService>().saveConfig(payloadConfig.toJson());
    }
  }
}
