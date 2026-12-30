import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:nai_casrand/agent_control/agent_generation_port.dart';
import 'package:nai_casrand/agent_control/json_edit.dart';
import 'package:nai_casrand/data/models/displayed_image_size.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/precise_reference_config.dart';
import 'package:nai_casrand/data/models/image_import_capabilities.dart';
import 'package:nai_casrand/data/services/config_service.dart';

/// A failure reported back to the agent. [code] is stable and machine
/// readable; [status] is the HTTP status the REST endpoint uses.
class AgentControlException implements Exception {
  final String code;
  final String message;
  final int status;

  const AgentControlException(this.code, this.message, {this.status = 400});

  @override
  String toString() => '$code: $message';
}

class AgentImage {
  final Uint8List bytes;
  final String mimeType;

  const AgentImage(this.bytes, this.mimeType);
}

class AgentToolResult {
  final Object? data;
  final List<AgentImage> images;

  const AgentToolResult(this.data, {this.images = const []});
}

typedef AgentToolHandler = Future<AgentToolResult> Function(
  Map<String, dynamic> arguments,
);

class AgentTool {
  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  /// Mutating tools are serialized, refused during generation where noted,
  /// and announced in the app so the user can see what an agent changed.
  final bool mutates;
  final AgentToolHandler handler;

  const AgentTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.handler,
    this.mutates = false,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'description': description,
        'inputSchema': inputSchema,
      };
}

/// Settings an agent can never read or change: credentials, and the request
/// destinations that would decide where those credentials are sent.
const protectedSettingKeys = <String>{
  'api_key',
  'api_tokens',
  'parallel_api_enabled',
  'api_base_url',
  'proxy',
};

/// Device-local agent control preferences that never live in saved configs
/// and must be rejected explicitly if an agent attempts to write them.
const _deviceOnlyAgentSettingKeys = <String>{
  'save_output_to_local',
  'agentControlSaveOutputToLocal',
  'agent_control_save_output_to_local',
};

String sniffImageMimeType(Uint8List bytes) {
  bool startsWith(List<int> magic, [int offset = 0]) {
    if (bytes.length < offset + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  if (startsWith(const [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (startsWith(const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (startsWith(const [0x52, 0x49, 0x46, 0x46]) &&
      startsWith(const [0x57, 0x45, 0x42, 0x50], 8)) {
    return 'image/webp';
  }
  return 'application/octet-stream';
}

Uint8List _createJpegPreview((Uint8List, int) request) {
  final (bytes, longestEdge) = request;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const FormatException('The image could not be decoded.');
  }
  final source = img.bakeOrientation(decoded);
  final landscape = source.width >= source.height;
  final needsResize = (landscape ? source.width : source.height) > longestEdge;
  final preview = needsResize
      ? img.copyResize(
          source,
          width: landscape ? longestEdge : null,
          height: landscape ? null : longestEdge,
          interpolation: img.Interpolation.average,
        )
      : source;
  return Uint8List.fromList(img.encodeJpg(preview, quality: 85));
}

Uint8List _createI2iPreview(Uint8List bytes) => _createPngPreview((bytes, 512));

Uint8List _createPngPreview((Uint8List, int) request) {
  final (bytes, longestEdge) = request;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const FormatException('The image could not be decoded.');
  }
  final source = img.bakeOrientation(decoded);
  final landscape = source.width >= source.height;
  final preview = img.copyResize(
    source,
    width: landscape ? longestEdge : null,
    height: landscape ? null : longestEdge,
    interpolation: img.Interpolation.linear,
  );
  return Uint8List.fromList(img.encodePng(preview, level: 3));
}

(int, int) _imageSize(Uint8List bytes) {
  final size = displayedImageSize(bytes);
  return (size.width.round(), size.height.round());
}

typedef _UpdateTouches = ({
  bool promptMode,
  bool useImportedFixed,
  bool schemeMode,
  bool legacyFixedInOps,
  bool importedFixedInOps,
  bool legacyFixedInPartialPatch,
  bool importedFixedInPartialPatch,
  bool legacyFixedSavedConfigTouched,
  bool replacedSchemesInPatchOrOps,
  bool replacedSchemeEntryInOps,
  bool removedFixedProfileInOps,
});

@immutable
class _AgentRunState {
  const _AgentRunState({
    required this.runId,
    required this.baselineIds,
    required this.saveOutputToLocal,
    this.ownedIds,
    this.observedIds = const {},
    this.totalProducedCards,
    this.completedCount,
    this.settling = false,
    this.memoryCapacityReached = false,
  });

  final int runId;
  final Set<int> baselineIds;
  final bool saveOutputToLocal;
  final Set<int>? ownedIds;
  final Set<int> observedIds;
  final int? totalProducedCards;
  final int? completedCount;
  final bool settling;
  final bool memoryCapacityReached;

  bool get isFrozen => ownedIds != null;

  _AgentRunState withObserved(Iterable<int> nonBaselineIds) {
    if (isFrozen) return this;
    final merged = {...observedIds, ...nonBaselineIds};
    if (merged.length == observedIds.length) return this;
    return _AgentRunState(
      runId: runId,
      baselineIds: baselineIds,
      saveOutputToLocal: saveOutputToLocal,
      ownedIds: null,
      observedIds: Set<int>.unmodifiable(merged),
      totalProducedCards: totalProducedCards,
      completedCount: completedCount,
      settling: settling,
      memoryCapacityReached: memoryCapacityReached,
    );
  }

  _AgentRunState freeze({
    required Set<int> ownedIds,
    required int totalProducedCards,
    required int completedCount,
    required bool settling,
    required bool memoryCapacityReached,
  }) {
    return _AgentRunState(
      runId: runId,
      baselineIds: baselineIds,
      saveOutputToLocal: saveOutputToLocal,
      ownedIds: Set<int>.unmodifiable(ownedIds),
      observedIds: const {},
      totalProducedCards: totalProducedCards,
      completedCount: completedCount,
      settling: settling,
      memoryCapacityReached: memoryCapacityReached,
    );
  }

  _AgentRunState withSettling(bool nextSettling) {
    if (settling == nextSettling) return this;
    return _AgentRunState(
      runId: runId,
      baselineIds: baselineIds,
      saveOutputToLocal: saveOutputToLocal,
      ownedIds: ownedIds,
      observedIds: observedIds,
      totalProducedCards: totalProducedCards,
      completedCount: completedCount,
      settling: nextSettling,
      memoryCapacityReached: memoryCapacityReached,
    );
  }
}

/// Every operation an agent can perform. The MCP and REST endpoints are thin
/// transports over [tools]; all edits go through [PayloadConfig] and
/// [ConfigService] exactly like the app's own pages.
class AgentControlService {
  AgentControlService({
    required PayloadConfig Function() payloadConfig,
    required ConfigService Function() configService,
    required AgentGenerationPort Function() generation,
    void Function(String action)? onActivity,
    VoidCallback? onConfigReplaced,
    bool Function()? saveOutputToLocal,
    Future<bool> Function()? resolveSaveOutputToLocal,
    Duration pollInterval = const Duration(milliseconds: 250),
    Future<void> Function(Duration)? waitDelay,
  })  : _payloadConfig = payloadConfig,
        _configService = configService,
        _generation = generation,
        _onActivity = onActivity,
        _onConfigReplaced = onConfigReplaced,
        _saveOutputToLocal = saveOutputToLocal ?? _defaultSaveOutputToLocal,
        _resolveSaveOutputToLocal = resolveSaveOutputToLocal,
        _pollInterval = pollInterval,
        _waitDelay = waitDelay ?? Future<void>.delayed;

  static bool _defaultSaveOutputToLocal() => false;

  final PayloadConfig Function() _payloadConfig;
  final ConfigService Function() _configService;
  final AgentGenerationPort Function() _generation;
  final void Function(String action)? _onActivity;
  final VoidCallback? _onConfigReplaced;
  final bool Function() _saveOutputToLocal;
  final Future<bool> Function()? _resolveSaveOutputToLocal;
  final Duration _pollInterval;
  final Future<void> Function(Duration) _waitDelay;

  final Expando<int> _resultIds = Expando('agentResultId');
  final Map<Object, int> _valueResultIds = {};
  int _nextResultId = 1;
  int _nextRunId = 1;
  int _runEpoch = 0;
  final Map<int, _AgentRunState> _runStatesById = {};
  final Map<int, int> _runWaiters = {};
  _AgentRunState? _activeRun;
  _AgentRunState? _lastCompletedRun;
  Listenable? _attachedStatusListenable;
  bool get _starting => _activeStartAttempt != null;
  int _startAttemptSeq = 0;
  int? _activeStartAttempt;
  int? _cancelledStartAttempt;
  int? _lastStartedRunAttemptId;
  int? _lastStartedRunId;
  int _mutatingConfigDepth = 0;
  Future<void> _mutationTail = Future<void>.value();

  @visibleForTesting
  int get debugValueResultIdCount => _valueResultIds.length;

  @visibleForTesting
  int get debugStoredRunCount => _runStatesById.length;

  void dispose() {
    _detachPortListener();
    _cancelledStartAttempt = _activeStartAttempt;
    _runStatesById.clear();
    _runWaiters.clear();
    _valueResultIds.clear();
  }

  void _attachPortListener() {
    final listenable = _port.statusListenable;
    if (listenable == null ||
        identical(_attachedStatusListenable, listenable)) {
      return;
    }
    _detachPortListener();
    listenable.addListener(_onPortStatusChanged);
    _attachedStatusListenable = listenable;
  }

  void _detachPortListener() {
    final listenable = _attachedStatusListenable;
    if (listenable == null) return;
    listenable.removeListener(_onPortStatusChanged);
    _attachedStatusListenable = null;
  }

  void _onPortStatusChanged() {
    _syncActiveRun();
  }

  PayloadConfig get _config => _payloadConfig();
  ConfigService get _store => _configService();
  AgentGenerationPort get _port => _generation();

  late final List<AgentTool> tools = _buildTools();
  late final Map<String, AgentTool> _toolsByName = {
    for (final tool in tools) tool.name: tool,
  };

  /// Runs [name] with [arguments]. Mutating tools run one at a time.
  Future<AgentToolResult> call(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    final tool = _toolsByName[name];
    if (tool == null) {
      throw AgentControlException(
        'unknown_tool',
        "Unknown tool '$name'.",
        status: 404,
      );
    }
    if (!tool.mutates) return tool.handler(arguments);
    final completer = Completer<AgentToolResult>();
    final previous = _mutationTail;
    _mutationTail = completer.future.then<void>((_) {}, onError: (_) {});
    await previous;
    try {
      final result = await tool.handler(arguments);
      _onActivity?.call(name);
      completer.complete(result);
    } catch (error, stackTrace) {
      completer.completeError(error, stackTrace);
    }
    return completer.future;
  }

  // ---------------------------------------------------------------------------
  // Shared helpers

  bool get _generatorOccupied =>
      _starting || _port.isActive || _port.isStopping || _port.isBusy;

  bool get _mutatingConfig => _mutatingConfigDepth > 0;

  void _requireIdle() {
    if (_generatorOccupied) {
      throw const AgentControlException(
        'generation_in_progress',
        'Generation is running. Call stop_generation (or wait_for_generation) '
            'before changing the configuration.',
        status: 409,
      );
    }
  }

  Future<T> _withConfigMutationLock<T>(Future<T> Function() action) async {
    var enteredPort = false;
    _mutatingConfigDepth++;
    try {
      _port.beginConfigMutation();
      enteredPort = true;
      return await action();
    } finally {
      if (enteredPort) _port.endConfigMutation();
      _mutatingConfigDepth--;
    }
  }

  static Map<String, dynamic> _object(Object? value, String name) {
    if (value is Map) {
      return value.map((key, item) => MapEntry(key.toString(), item));
    }
    throw AgentControlException('invalid_argument', '$name must be an object.');
  }

  static String _string(Map<String, dynamic> args, String name) {
    final value = args[name];
    if (value is String && value.trim().isNotEmpty) return value;
    throw AgentControlException(
      'invalid_argument',
      '$name must be a non-empty string.',
    );
  }

  static int? _optionalInt(Map<String, dynamic> args, String name,
      {int min = 0, int? max}) {
    final value = args[name];
    if (value == null) return null;
    final number = value is num ? value : num.tryParse(value.toString());
    if (number == null || number != number.roundToDouble()) {
      throw AgentControlException(
          'invalid_argument', '$name must be an integer.');
    }
    final integer = number.toInt();
    if (integer < min || (max != null && integer > max)) {
      throw AgentControlException(
        'invalid_argument',
        '$name must be between $min and ${max ?? 'unbounded'}.',
      );
    }
    return integer;
  }

  static double? _optionalDouble(Map<String, dynamic> args, String name) {
    final value = args[name];
    if (value == null) return null;
    final number = value is num ? value : num.tryParse(value.toString());
    if (number == null) {
      throw AgentControlException(
          'invalid_argument', '$name must be a number.');
    }
    return number.toDouble();
  }

  /// The current configuration without credentials or request destinations.
  Map<String, dynamic> _shareableConfig([Map<String, dynamic>? source]) {
    final json = source == null
        ? _config.toShareableJson()
        : PayloadConfig.fromJson(source).toShareableJson();
    for (final key in _deviceOnlyAgentSettingKeys) {
      json.remove(key);
    }
    final settings = json['settings'];
    if (settings is Map) {
      for (final key in protectedSettingKeys) {
        settings.remove(key);
      }
      for (final key in _deviceOnlyAgentSettingKeys) {
        settings.remove(key);
      }
    }
    return Map<String, dynamic>.from(deepCopyJson(json) as Map);
  }

  void _rejectProtectedKeys(Map<String, dynamic> edited) {
    final touched = <String>[
      for (final key in _deviceOnlyAgentSettingKeys)
        if (edited.containsKey(key)) key,
    ];
    final settings = edited['settings'];
    if (settings is Map) {
      for (final key in protectedSettingKeys) {
        if (settings.containsKey(key)) touched.add(key);
      }
      for (final key in _deviceOnlyAgentSettingKeys) {
        if (settings.containsKey(key)) touched.add(key);
      }
    }
    if (touched.isNotEmpty) {
      throw AgentControlException(
        'protected_setting',
        'These settings can only be changed in the app: '
            '${touched.toSet().join(', ')}.',
        status: 403,
      );
    }
  }

  void _rejectRawDeviceOnlyUpdateInputs(
    Map<String, dynamic>? patchMap,
    List<dynamic>? operations,
  ) {
    if (patchMap != null) {
      _rejectProtectedKeys(patchMap);
    }
    if (operations == null) return;
    for (final raw in operations) {
      if (raw is! Map) continue;
      final path = raw['path'];
      if (path is! String) continue;
      final tokens = parseJsonPointer(path);
      final touchesRootKey =
          tokens.length == 1 && _deviceOnlyAgentSettingKeys.contains(tokens[0]);
      final touchesSettingsKey = tokens.length == 2 &&
          tokens[0] == 'settings' &&
          _deviceOnlyAgentSettingKeys.contains(tokens[1]);
      if (touchesRootKey || touchesSettingsKey) {
        throw AgentControlException(
          'protected_setting',
          'These settings can only be changed in the app: ${tokens.last}.',
          status: 403,
        );
      }
    }
  }

  /// Builds a full candidate from an agent-edited shareable document while
  /// keeping this device's credentials and request destinations.
  Map<String, dynamic> _candidateFrom(Map<String, dynamic> edited) {
    _rejectProtectedKeys(edited);
    try {
      _store.validateConfigJson(edited);
      final live = _config.settings;
      final candidate = PayloadConfig.fromJson(_config.toJson())
        ..loadShareableJson(edited);
      candidate.settings
        ..apiBaseUrl = live.apiBaseUrl
        ..proxy = live.proxy;
      final candidateJson = candidate.toJson();
      _store.validateConfigJson(candidateJson);
      return candidateJson;
    } on ConfigValidationException catch (error) {
      throw AgentControlException('invalid_config', error.message);
    } on AgentControlException {
      rethrow;
    } catch (error) {
      throw AgentControlException('invalid_config', '$error');
    }
  }

  bool _isCommitFresh({
    required PayloadConfig startConfig,
    required String startUuid,
    required String startSnapshot,
  }) =>
      identical(_config, startConfig) &&
      _store.currentUuid == startUuid &&
      jsonEncode(_config.toJson()) == startSnapshot;

  Future<void> _commitCandidate(
    Map<String, dynamic> candidateJson, {
    required PayloadConfig startConfig,
    required String startUuid,
    required String startSnapshot,
    void Function(PayloadConfig live)? applyInMemory,
    bool preserveBatchTools = false,
  }) async {
    bool isFresh() => _isCommitFresh(
          startConfig: startConfig,
          startUuid: startUuid,
          startSnapshot: startSnapshot,
        );
    Map<String, dynamic>? recoverySnapshot() =>
        identical(_config, startConfig) && _store.currentUuid == startUuid
            ? _config.toJson()
            : null;
    try {
      await _store.saveConfigIfFresh(
        candidateJson,
        isFresh: isFresh,
        recoverySnapshot: recoverySnapshot,
      );
    } on ConfigSaveStaleException {
      throw const AgentControlException(
        'config_changed',
        'Configuration changed while saving.',
        status: 409,
      );
    }
    if (!isFresh()) {
      if (identical(_config, startConfig) && _store.currentUuid == startUuid) {
        await _store.saveConfig(_config.toJson());
      }
      throw const AgentControlException(
        'config_changed',
        'Configuration changed while saving.',
        status: 409,
      );
    }
    if (applyInMemory != null) {
      applyInMemory(_config);
    } else {
      _config.loadJson(candidateJson, preserveBatchTools: preserveBatchTools);
    }
    _config.notifyExternalChange();
    _onConfigReplaced?.call();
  }

  Future<void> _applyCandidate(
    Map<String, dynamic> candidate, {
    bool preserveBatchTools = false,
  }) {
    final startConfig = _config;
    final startUuid = _store.currentUuid;
    final startSnapshot = jsonEncode(startConfig.toJson());
    return _commitCandidate(
      candidate,
      startConfig: startConfig,
      startUuid: startUuid,
      startSnapshot: startSnapshot,
      preserveBatchTools: preserveBatchTools,
    );
  }

  Map<String, dynamic> _currentSchemeInfo() => {
        'index': _config.currentPromptSchemeIndex,
        'name': _config.currentPromptScheme.name,
        'count': _config.promptSchemes.length,
      };

  /// The scheme list and selection must keep matching the top-level document,
  /// which is always the current scheme, so a generic edit cannot change them.
  void _requireSchemesUntouched(
    Map<String, dynamic> before,
    Map<String, dynamic> after, {
    required _UpdateTouches touches,
  }) {
    final currentIndex = before['current_prompt_scheme'] as int;
    final beforeSchemes = before['prompt_schemes'] as List;
    final afterSchemes = after['prompt_schemes'];
    const allowedCurrentKeys = {'name', 'mode', 'fixed_profile'};

    bool isIntact() {
      if (touches.replacedSchemesInPatchOrOps ||
          touches.replacedSchemeEntryInOps ||
          touches.removedFixedProfileInOps) {
        return false;
      }
      if (after['current_prompt_scheme'] != currentIndex) return false;
      if (afterSchemes is! List ||
          afterSchemes.length != beforeSchemes.length) {
        return false;
      }
      for (var i = 0; i < beforeSchemes.length; i++) {
        final beforeEntry = beforeSchemes[i] as Map;
        final afterEntry = afterSchemes[i];
        if (afterEntry is! Map) return false;
        if (afterEntry['name'] != beforeEntry['name']) return false;
        if (!beforeEntry.keys.every(afterEntry.containsKey)) return false;
        final beforeFixed = beforeEntry['fixed_profile'];
        final afterFixed = afterEntry['fixed_profile'];
        if (afterFixed is! Map) return false;
        const requiredProfileMaps = [
          'prompt_config',
          'negative_prompt_config',
          'param_config',
        ];
        if (beforeFixed is Map) {
          for (final key in requiredProfileMaps) {
            if (beforeFixed.containsKey(key) && afterFixed[key] is! Map) {
              return false;
            }
          }
          if (!beforeFixed.keys.every(afterFixed.containsKey)) return false;
        }
        if (i == currentIndex) {
          if (!afterEntry.keys.every(allowedCurrentKeys.contains)) return false;
        } else {
          for (final key in requiredProfileMaps) {
            if (afterEntry[key] is! Map) return false;
          }
        }
      }
      return true;
    }

    if (!isIntact()) {
      throw const AgentControlException(
        'use_scheme_tools',
        'Use switch_prompt_scheme, create_prompt_scheme, rename_prompt_scheme '
            'or delete_prompt_scheme to change schemes. The current scheme is '
            'edited at the top level of the document; its fixed profile is '
            'under /prompt_schemes/<index>/fixed_profile, and other schemes '
            'are under /prompt_schemes/<index>.',
      );
    }
  }

  static bool _semanticJsonEquals(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      final keys = <Object?>{
        for (final entry in a.entries)
          if (entry.value != null) entry.key,
        for (final entry in b.entries)
          if (entry.value != null) entry.key,
      };
      for (final key in keys) {
        if (!_semanticJsonEquals(a[key], b[key])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_semanticJsonEquals(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  _UpdateTouches _inspectUpdateTouches(
    Map<String, dynamic>? patchMap,
    List<dynamic>? operations,
    int currentIndex,
  ) {
    var promptMode = false;
    var useImportedFixed = false;
    var schemeMode = false;
    var legacyFixedInOps = false;
    var importedFixedInOps = false;
    var legacyFixedInPartialPatch = false;
    var importedFixedInPartialPatch = false;
    var legacyFixedSavedConfigTouched = false;
    var replacedSchemesInPatchOrOps = false;
    var replacedSchemeEntryInOps = false;
    var removedFixedProfileInOps = false;

    bool listSetsCurrentSchemeMode(Object? schemes) =>
        schemes is List &&
        currentIndex < schemes.length &&
        schemes[currentIndex] is Map &&
        (schemes[currentIndex] as Map).containsKey('mode');

    if (patchMap != null) {
      promptMode = patchMap.containsKey('prompt_mode');
      useImportedFixed = patchMap.containsKey('use_imported_fixed');
      legacyFixedInPartialPatch = patchMap.containsKey('fixed_profile');
      if (patchMap['fixed_profile'] is Map &&
          (patchMap['fixed_profile'] as Map).containsKey('saved_config')) {
        legacyFixedSavedConfigTouched = true;
      }
      importedFixedInPartialPatch =
          patchMap.containsKey('imported_fixed_profile');
    }

    if (operations != null) {
      for (final raw in operations) {
        if (raw is! Map) continue;
        final path = raw['path'];
        if (path is! String) continue;
        final tokens = parseJsonPointer(path);
        if (tokens.isEmpty) continue;
        switch (tokens.first) {
          case 'prompt_mode':
            if (tokens.length == 1) promptMode = true;
          case 'use_imported_fixed':
            if (tokens.length == 1) useImportedFixed = true;
          case 'fixed_profile':
            legacyFixedInOps = true;
            if ((tokens.length >= 2 && tokens[1] == 'saved_config') ||
                (tokens.length == 1 &&
                    raw['value'] is Map &&
                    (raw['value'] as Map).containsKey('saved_config'))) {
              legacyFixedSavedConfigTouched = true;
            }
          case 'imported_fixed_profile':
            importedFixedInOps = true;
          case 'prompt_schemes':
            if (tokens.length == 1) {
              replacedSchemesInPatchOrOps = true;
              if (listSetsCurrentSchemeMode(raw['value'])) {
                schemeMode = true;
              }
            } else if (tokens.length == 2) {
              replacedSchemeEntryInOps = true;
              if (tokens[1] == '$currentIndex' &&
                  raw['value'] is Map &&
                  (raw['value'] as Map).containsKey('mode')) {
                schemeMode = true;
              }
            } else if (tokens.length == 3 &&
                tokens[2] == 'fixed_profile' &&
                (raw['op'] ?? 'set').toString() == 'remove') {
              removedFixedProfileInOps = true;
            } else if (tokens.length >= 3 &&
                tokens[1] == '$currentIndex' &&
                tokens[2] == 'mode') {
              schemeMode = true;
            }
        }
      }
    }

    return (
      promptMode: promptMode,
      useImportedFixed: useImportedFixed,
      schemeMode: schemeMode,
      legacyFixedInOps: legacyFixedInOps,
      importedFixedInOps: importedFixedInOps,
      legacyFixedInPartialPatch: legacyFixedInPartialPatch,
      importedFixedInPartialPatch: importedFixedInPartialPatch,
      legacyFixedSavedConfigTouched: legacyFixedSavedConfigTouched,
      replacedSchemesInPatchOrOps: replacedSchemesInPatchOrOps,
      replacedSchemeEntryInOps: replacedSchemeEntryInOps,
      removedFixedProfileInOps: removedFixedProfileInOps,
    );
  }

  void _validateDualModeTypes(Map<String, dynamic> edited) {
    if (edited['use_imported_fixed'] is! bool) {
      throw const AgentControlException(
        'invalid_edit',
        'use_imported_fixed must be a boolean.',
      );
    }
    final editedPromptMode = edited['prompt_mode'];
    if (editedPromptMode != PromptMode.random.name &&
        editedPromptMode != PromptMode.fixed.name) {
      throw const AgentControlException(
        'invalid_edit',
        'prompt_mode must be "random" or "fixed".',
      );
    }
    for (final entry in edited['prompt_schemes'] as List) {
      final mode = (entry as Map)['mode'];
      if (mode != PromptMode.random.name && mode != PromptMode.fixed.name) {
        throw const AgentControlException(
          'invalid_edit',
          'Each scheme mode must be "random" or "fixed".',
        );
      }
    }
    if (edited['imported_fixed_profile'] is! Map) {
      throw const AgentControlException(
        'invalid_edit',
        'imported_fixed_profile must be an object.',
      );
    }
    if (edited['fixed_profile'] is! Map) {
      throw const AgentControlException(
        'invalid_edit',
        'fixed_profile must be an object.',
      );
    }
  }

  /// Validates mode/target invariants and translates incremental legacy
  /// `prompt_mode` / `/fixed_profile` edits onto authoritative vNext fields.
  void _translateAndValidateDualModeUpdate({
    required Map<String, dynamic> before,
    required Map<String, dynamic> edited,
    required _UpdateTouches touches,
  }) {
    _validateDualModeTypes(edited);
    final currentIndex = before['current_prompt_scheme'] as int;
    final beforeScheme =
        (before['prompt_schemes'] as List)[currentIndex] as Map;
    final editedScheme =
        (edited['prompt_schemes'] as List)[currentIndex] as Map;
    final editedPromptMode = edited['prompt_mode'];

    final useImportedFixedChanged =
        edited['use_imported_fixed'] != before['use_imported_fixed'];
    final schemeModeChanged = editedScheme['mode'] != beforeScheme['mode'];
    final vNextEffectiveMode = (edited['use_imported_fixed'] == true ||
            editedScheme['mode'] == PromptMode.fixed.name)
        ? PromptMode.fixed.name
        : PromptMode.random.name;

    if (touches.promptMode &&
        (touches.useImportedFixed || touches.schemeMode) &&
        editedPromptMode != vNextEffectiveMode) {
      throw const AgentControlException(
        'invalid_edit',
        'Conflicting mode edits: prompt_mode disagrees with '
            'use_imported_fixed or the current scheme mode.',
      );
    }

    if (touches.promptMode &&
        !touches.useImportedFixed &&
        !touches.schemeMode &&
        !useImportedFixedChanged &&
        !schemeModeChanged) {
      if (editedPromptMode == PromptMode.random.name) {
        edited['use_imported_fixed'] = false;
        editedScheme['mode'] = PromptMode.random.name;
      } else {
        edited['use_imported_fixed'] = true;
      }
    }

    final legacyFixedChanged =
        !_semanticJsonEquals(edited['fixed_profile'], before['fixed_profile']);
    final importedFixedChanged = !_semanticJsonEquals(
        edited['imported_fixed_profile'], before['imported_fixed_profile']);
    final comparableImported = Map<String, dynamic>.from(
      deepCopyJson(edited['imported_fixed_profile']) as Map,
    );
    if (!touches.legacyFixedSavedConfigTouched) {
      comparableImported.remove('saved_config');
    }
    final touchedBothDifferently =
        ((legacyFixedChanged && importedFixedChanged) ||
                (touches.legacyFixedInOps && touches.importedFixedInOps) ||
                (touches.legacyFixedInPartialPatch &&
                    touches.importedFixedInPartialPatch)) &&
            !_semanticJsonEquals(edited['fixed_profile'], comparableImported);
    if (touchedBothDifferently) {
      throw const AgentControlException(
        'invalid_edit',
        'Conflicting edits to /fixed_profile and /imported_fixed_profile.',
      );
    }

    final legacyFixedTargeted = (legacyFixedChanged && !importedFixedChanged) ||
        (touches.legacyFixedInOps && !touches.importedFixedInOps) ||
        (touches.legacyFixedInPartialPatch &&
            !touches.importedFixedInPartialPatch);
    if (legacyFixedTargeted) {
      final beforeSchemeFixed = before['use_imported_fixed'] != true &&
          beforeScheme['mode'] == PromptMode.fixed.name;
      final afterSchemeFixed = edited['use_imported_fixed'] != true &&
          editedScheme['mode'] == PromptMode.fixed.name;
      if (beforeSchemeFixed || afterSchemeFixed) {
        throw _ambiguousLegacyFixedEditError();
      }
      if (legacyFixedChanged) {
        final merged = Map<String, dynamic>.from(
          deepCopyJson(edited['fixed_profile']) as Map,
        );
        final beforeImported = before['imported_fixed_profile'];
        if (!touches.legacyFixedSavedConfigTouched &&
            !merged.containsKey('saved_config') &&
            beforeImported is Map &&
            beforeImported['saved_config'] != null) {
          merged['saved_config'] = deepCopyJson(beforeImported['saved_config']);
        }
        edited['imported_fixed_profile'] = merged;
      }
    }
  }

  int _schemeIndex(Map<String, dynamic> args) {
    final schemes = _config.promptSchemes;
    final index = _optionalInt(args, 'index');
    final rawName = args['name'];
    if (index != null && rawName != null) {
      throw const AgentControlException(
        'invalid_argument',
        'Pass either "index" or "name", not both.',
      );
    }
    if (index != null) {
      if (index >= schemes.length) {
        throw AgentControlException(
          'not_found',
          'There is no prompt scheme at index $index.',
          status: 404,
        );
      }
      return index;
    }
    final name = _string(args, 'name').trim();
    final matches = [
      for (final (i, scheme) in schemes.indexed)
        if (scheme.name == name) i,
    ];
    if (matches.isEmpty) {
      throw AgentControlException(
        'not_found',
        "No prompt scheme is named '$name'.",
        status: 404,
      );
    }
    if (matches.length > 1) {
      throw AgentControlException(
        'ambiguous',
        "Several prompt schemes are named '$name'; pass index instead.",
      );
    }
    return matches.single;
  }

  void _requireSchemeName(String name, {int? ignoreIndex}) {
    final error = _config.validatePromptSchemeName(
      name,
      ignoreIndex: ignoreIndex,
    );
    if (error == null) return;
    throw AgentControlException(
      'invalid_argument',
      error == PromptSchemeNameError.empty
          ? 'The scheme name must not be empty.'
          : "A prompt scheme named '${name.trim()}' already exists.",
    );
  }

  Future<AgentToolResult> _runSchemeChange(
    void Function(PayloadConfig target) mutate,
  ) async {
    _requireIdle();
    return _withConfigMutationLock(() async {
      _requireIdle();
      final startConfig = _config;
      final startUuid = _store.currentUuid;
      final startSnapshot = jsonEncode(startConfig.toJson());
      final candidate = PayloadConfig.fromJson(startConfig.toJson());
      mutate(candidate);
      final candidateJson = candidate.toJson();
      _store.validateConfigJson(candidateJson);
      await _commitCandidate(
        candidateJson,
        startConfig: startConfig,
        startUuid: startUuid,
        startSnapshot: startSnapshot,
        applyInMemory: mutate,
      );
      return AgentToolResult({'updated': true, ..._schemeList()});
    });
  }

  String _activeProfilePointer() {
    final config = _config;
    return switch (config.generationTarget) {
      GenerationTarget.importedFixed => '/imported_fixed_profile',
      GenerationTarget.schemeFixed =>
        '/prompt_schemes/${config.currentPromptSchemeIndex}/fixed_profile',
      GenerationTarget.schemeRandom => '',
    };
  }

  Map<String, dynamic> _schemeList() {
    final current = _config.currentPromptSchemeIndex;
    final usingImportedFixed = _config.usingImportedFixedProfile;
    return {
      'prompt_mode': _config.promptMode.name,
      'using_imported_fixed': usingImportedFixed,
      'imported_fixed_pointer': '/imported_fixed_profile',
      'current_index': current,
      'schemes': [
        for (final (index, scheme) in _config.promptSchemes.indexed)
          {
            'index': index,
            'name': scheme.name,
            'mode': scheme.mode.name,
            'current': !usingImportedFixed && index == current,
            'pointer': index == current ? '' : '/prompt_schemes/$index',
            'fixed_pointer': '/prompt_schemes/$index/fixed_profile',
            'random_model': scheme.profile.paramConfig.model,
            'fixed_model': scheme.fixedProfile.paramConfig.model,
            'model': scheme.activeProfile.paramConfig.model,
            'character_count': scheme.activeProfile.characterConfigList.length,
          },
      ],
    };
  }

  Future<AgentToolResult> _listPromptSchemes(Map<String, dynamic> _) async =>
      AgentToolResult(_schemeList());

  static bool? _optionalBool(Map<String, dynamic> args, String name) {
    final value = args[name];
    if (value == null) return null;
    if (value is bool) return value;
    throw AgentControlException(
      'invalid_argument',
      '$name must be a boolean.',
    );
  }

  static PromptMode? _optionalPromptMode(Map<String, dynamic> args) {
    final raw = args['mode'];
    if (raw == null) return null;
    if (raw == PromptMode.random.name) return PromptMode.random;
    if (raw == PromptMode.fixed.name) return PromptMode.fixed;
    throw const AgentControlException(
      'invalid_argument',
      "mode must be 'random' or 'fixed'.",
    );
  }

  Future<AgentToolResult> _switchPromptScheme(
    Map<String, dynamic> args,
  ) async {
    _requireIdle();
    final importedFixed = _optionalBool(args, 'imported_fixed');
    if (importedFixed == true) {
      if (args['index'] != null ||
          args['name'] != null ||
          args['mode'] != null) {
        throw const AgentControlException(
          'invalid_argument',
          'imported_fixed=true cannot be combined with index, name, or mode.',
        );
      }
      return _runSchemeChange(
          (target) => target.activateImportedFixedProfile());
    }
    final mode = _optionalPromptMode(args);
    final index = _schemeIndex(args);
    return _runSchemeChange((target) {
      if (mode != null) {
        target.setPromptSchemeMode(index, mode);
      }
      target.selectPromptScheme(index);
    });
  }

  Future<AgentToolResult> _createPromptScheme(
    Map<String, dynamic> args,
  ) async {
    _requireIdle();
    final activate = _optionalBool(args, 'activate') ?? true;
    final name = args['name'] == null
        ? _config.nextPromptSchemeName()
        : _string(args, 'name');
    _requireSchemeName(name);
    return _runSchemeChange((target) {
      if (target.usingImportedFixedProfile) {
        target.saveImportedFixedAsScheme(name, activate: activate);
      } else {
        target.createPromptSchemeFromCurrent(name, activate: activate);
      }
    });
  }

  Future<AgentToolResult> _renamePromptScheme(
    Map<String, dynamic> args,
  ) async {
    _requireIdle();
    final index = _schemeIndex(args);
    final newName = _string(args, 'new_name');
    _requireSchemeName(newName, ignoreIndex: index);
    return _runSchemeChange(
        (target) => target.renamePromptScheme(index, newName));
  }

  Future<AgentToolResult> _movePromptScheme(
    Map<String, dynamic> args,
  ) async {
    _requireIdle();
    final from = _schemeIndex(args);
    final to = _optionalInt(
      args,
      'to',
      max: _config.promptSchemes.length - 1,
    );
    if (to == null) {
      throw const AgentControlException(
        'invalid_argument',
        'to must be the target zero-based index.',
      );
    }
    return _runSchemeChange((target) => target.movePromptScheme(from, to));
  }

  Future<AgentToolResult> _deletePromptScheme(
    Map<String, dynamic> args,
  ) async {
    _requireIdle();
    final index = _schemeIndex(args);
    if (_config.promptSchemes.length == 1) {
      throw const AgentControlException(
        'last_scheme',
        'The last prompt scheme cannot be deleted.',
        status: 409,
      );
    }
    return _runSchemeChange((target) => target.deletePromptScheme(index));
  }

  Map<String, dynamic> _currentConfigInfo() {
    final uuid = _store.currentUuid;
    return {
      'uuid': uuid,
      'title': _store.configIndex[uuid]?.title,
    };
  }

  // ---------------------------------------------------------------------------
  // Results

  bool _isValueIdentity(Object identity) =>
      identity is String ||
      identity is num ||
      identity is bool ||
      identity is Record;

  int _resultId(Object identity) {
    if (_isValueIdentity(identity)) {
      return _valueResultIds[identity] ??= _nextResultId++;
    }
    return _resultIds[identity] ??= _nextResultId++;
  }

  Map<String, dynamic> _resultJson(AgentResultView view) {
    return {
      'id': _resultId(view.identity),
      'status': view.status,
      'title': view.title,
      if (view.info.isNotEmpty) 'info': view.info,
      if (view.message != null) 'message': view.message,
      'has_image': view.imageBytes != null && view.imageBytes!.isNotEmpty,
      if (view.currentFilePath != null) 'file_path': view.currentFilePath,
      if (view.savedFilePaths.isNotEmpty)
        'saved_file_paths': view.savedFilePaths,
      if (view.storageStatus != null) 'storage_status': view.storageStatus,
      if (view.storageError != null) 'storage_error': view.storageError,
      if (view.anlasCost != null) 'anlas_cost': view.anlasCost,
      if (view.anlasRemaining != null) 'anlas_remaining': view.anlasRemaining,
      if (view.details.isNotEmpty) 'details': _jsonSafe(view.details),
    };
  }

  static Object? _jsonSafe(Object? value) {
    if (value == null || value is bool || value is num) return value;
    if (value is String) {
      return value.length > 4000
          ? '${value.substring(0, 200)}… (${value.length} characters omitted)'
          : value;
    }
    if (value is Map) {
      return value.map(
        (key, item) => MapEntry(key.toString(), _jsonSafe(item)),
      );
    }
    if (value is Iterable) return value.map(_jsonSafe).toList();
    if (value is Uint8List) return '<${value.length} bytes>';
    return value.toString();
  }

  List<AgentResultView> _runResults(_AgentRunState? run) {
    if (run == null) return const [];
    final all = _port.results;
    final owned = run.ownedIds;
    if (owned != null) {
      return all
          .where((view) => owned.contains(_resultId(view.identity)))
          .toList();
    }
    return all
        .where((view) => !run.baselineIds.contains(_resultId(view.identity)))
        .toList();
  }

  void _pruneValueResultIds() {
    if (_valueResultIds.isEmpty) return;
    final retained = <int>{};
    for (final view in _port.results) {
      final identity = view.identity;
      if (_isValueIdentity(identity)) {
        final id = _valueResultIds[identity];
        if (id != null) retained.add(id);
      }
    }
    for (final run in _runStatesById.values) {
      retained
        ..addAll(run.baselineIds)
        ..addAll(run.observedIds);
      if (run.ownedIds != null) {
        retained.addAll(run.ownedIds!);
      }
    }
    _valueResultIds.removeWhere((_, id) => !retained.contains(id));
  }

  void _pruneStoredRunStates() {
    final activeId = _activeRun?.runId;
    final completedId = _lastCompletedRun?.runId;
    if (_runStatesById.length > 8) {
      final sortedIds = _runStatesById.keys.toList()..sort();
      for (final id in sortedIds) {
        if (_runStatesById.length <= 8) break;
        if (id == activeId || id == completedId || (_runWaiters[id] ?? 0) > 0) {
          continue;
        }
        _runStatesById.remove(id);
      }
    }
    _pruneValueResultIds();
  }

  _AgentRunState _recordRunTransition(
    _AgentRunState run, {
    required bool isSettling,
  }) {
    _runStatesById[run.runId] = run;
    if (!isSettling) {
      if (_activeRun?.runId == run.runId) {
        _detachPortListener();
        _activeRun = null;
      }
    } else if (_activeRun?.runId == run.runId) {
      _activeRun = run;
    }
    if (_lastCompletedRun?.runId == run.runId ||
        _activeRun?.runId == run.runId) {
      _lastCompletedRun = run;
    }
    _pruneStoredRunStates();
    return run;
  }

  _AgentRunState? _syncRunById(int? runId) {
    if (runId == null) return null;
    var run = _runStatesById[runId];
    if (run == null) return null;
    final results = _port.results;
    if (!run.isFrozen) {
      final nonBaselineIds = <int>[
        for (final view in results)
          if (!run.baselineIds.contains(_resultId(view.identity)))
            _resultId(view.identity),
      ];
      run = run.withObserved(nonBaselineIds);
      _runStatesById[run.runId] = run;
      if (!_starting && !_port.isActive && !_port.isStopping && !_port.isBusy) {
        final ownedIds = Set<int>.of(nonBaselineIds);
        final isSettling = results.any(
          (view) =>
              ownedIds.contains(_resultId(view.identity)) &&
              _isResultSettling(view),
        );
        final portProduced = _port.currentRunProducedCardCount;
        final totalProduced = portProduced ?? run.observedIds.length;
        run = run.freeze(
          ownedIds: ownedIds,
          totalProducedCards: totalProduced,
          completedCount: _port.completedCount,
          settling: isSettling,
          memoryCapacityReached: _port.memoryCapacityReached,
        );
        return _recordRunTransition(run, isSettling: isSettling);
      }
      if (_activeRun?.runId == run.runId) {
        _activeRun = run;
      }
      if (_lastCompletedRun?.runId == run.runId) {
        _lastCompletedRun = run;
      }
      return run;
    }

    final owned = run.ownedIds!;
    final isSettling = results.any(
      (view) =>
          owned.contains(_resultId(view.identity)) && _isResultSettling(view),
    );
    return _recordRunTransition(
      run.withSettling(isSettling),
      isSettling: isSettling,
    );
  }

  _AgentRunState? _syncActiveRun() {
    final activeId = _activeRun?.runId;
    if (activeId == null) return null;
    _syncRunById(activeId);
    return _activeRun;
  }

  AgentResultView _findResult(Map<String, dynamic> args) {
    final id = _optionalInt(args, 'id', min: 1);
    final results = _port.results;
    if (results.isEmpty) {
      throw const AgentControlException(
        'not_found',
        'There are no results yet.',
        status: 404,
      );
    }
    if (id == null) {
      return results.lastWhere(
        (view) => view.imageBytes != null,
        orElse: () => results.last,
      );
    }
    for (final view in results) {
      if (_resultId(view.identity) == id) return view;
    }
    throw AgentControlException(
      'not_found',
      'Result $id is no longer on the generation page.',
      status: 404,
    );
  }

  bool _isResultSettling(AgentResultView view) {
    if (view.status == 'running') return true;
    return view.isStorageSettling;
  }

  _AgentRunState _frozenFallback(_AgentRunState state) {
    if (state.isFrozen) return state;
    return state.freeze(
      ownedIds: const {},
      totalProducedCards: 0,
      completedCount: 0,
      settling: false,
      memoryCapacityReached: false,
    );
  }

  Future<_AgentRunState?> _waitUntilIdle(
    Duration timeout,
    int? runId,
  ) async {
    final deadline = DateTime.now().add(timeout);
    if (runId == null) {
      while (_generatorOccupied) {
        if (DateTime.now().isAfter(deadline)) return null;
        await _waitDelay(_pollInterval);
      }
      return null;
    }
    _runWaiters[runId] = (_runWaiters[runId] ?? 0) + 1;
    try {
      var current = _syncRunById(runId) ?? _runStatesById[runId];
      if (current == null) return null;
      while (!current!.isFrozen && _generatorOccupied) {
        if (DateTime.now().isAfter(deadline)) {
          return _syncRunById(runId) ??
              _runStatesById[runId] ??
              _frozenFallback(current);
        }
        await _waitDelay(_pollInterval);
        final next = _syncRunById(runId) ?? _runStatesById[runId];
        if (next == null) return _frozenFallback(current);
        current = next;
      }
      current = _syncRunById(runId) ??
          _runStatesById[runId] ??
          _frozenFallback(current);
      // Let the run's result cards finish saving (e.g. JPG conversion) so the
      // returned file paths are the final ones.
      final settleDeadline = DateTime.now().add(const Duration(seconds: 30));
      while (current!.settling || _runResults(current).any(_isResultSettling)) {
        if (DateTime.now().isAfter(settleDeadline) ||
            DateTime.now().isAfter(deadline)) {
          return _syncRunById(runId) ??
              _runStatesById[runId] ??
              _frozenFallback(current);
        }
        await _waitDelay(_pollInterval);
        final next = _syncRunById(runId) ?? _runStatesById[runId];
        if (next == null) return _frozenFallback(current);
        current = next;
      }
      return _syncRunById(runId) ??
          _runStatesById[runId] ??
          _frozenFallback(current);
    } finally {
      final remaining = (_runWaiters[runId] ?? 0) - 1;
      if (remaining <= 0) {
        _runWaiters.remove(runId);
      } else {
        _runWaiters[runId] = remaining;
      }
      _pruneStoredRunStates();
    }
  }

  Future<bool> _waitUntilManualIdle(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    final startEpoch = _runEpoch;
    var observedIdle = !_generatorOccupied;
    final listenable = _port.statusListenable;
    void onStatus() {
      if (!_port.isActive && !_port.isStopping) {
        observedIdle = true;
      }
    }

    if (!observedIdle && listenable != null) {
      listenable.addListener(onStatus);
    }
    try {
      while (!observedIdle && _runEpoch == startEpoch && _generatorOccupied) {
        if (DateTime.now().isAfter(deadline)) {
          return false;
        }
        await _waitDelay(_pollInterval);
      }
      return true;
    } finally {
      if (listenable != null) {
        listenable.removeListener(onStatus);
      }
    }
  }

  Map<String, dynamic> _emptyRunSummary({
    bool timedOut = false,
    bool generating = false,
  }) =>
      {
        'generating': generating,
        if (timedOut) 'timed_out': true,
        'completed_count': 0,
        'retained_count': 0,
        'evicted_count': 0,
        'memory_capacity_reached': false,
        'results': const <Map<String, dynamic>>[],
      };

  Map<String, dynamic> _runSummary(
    _AgentRunState? run, {
    bool timedOut = false,
  }) {
    final latestRun = run == null ? null : (_runStatesById[run.runId] ?? run);
    final results = _runResults(latestRun);
    final retainedCount = results.length;
    final totalProduced = latestRun == null
        ? retainedCount
        : max(
            retainedCount,
            latestRun.totalProducedCards ??
                (_port.currentRunProducedCardCount ??
                    latestRun.observedIds.length),
          );
    final evictedCount = max(0, totalProduced - retainedCount);
    final memoryCapacityReached = latestRun == null
        ? false
        : (latestRun.isFrozen
            ? latestRun.memoryCapacityReached
            : _port.memoryCapacityReached);
    return {
      'generating':
          latestRun != null && latestRun.isFrozen ? false : _port.isActive,
      if (timedOut) 'timed_out': true,
      'completed_count': latestRun?.completedCount ?? _port.completedCount,
      'retained_count': retainedCount,
      'evicted_count': evictedCount,
      'memory_capacity_reached': memoryCapacityReached,
      'results': results.map(_resultJson).toList(),
    };
  }

  // ---------------------------------------------------------------------------
  // Prompt tree

  AgentControlException _ambiguousLegacyFixedEditError() {
    final cur = _config.currentPromptSchemeIndex;
    return AgentControlException(
      'invalid_edit',
      '/fixed_profile is a legacy compatibility projection and is ambiguous '
          'while a scheme is in fixed mode. Edit /imported_fixed_profile or '
          '/prompt_schemes/$cur/fixed_profile instead.',
    );
  }

  List<Map<String, dynamic>> _promptRoots(Map<String, dynamic> config) {
    final roots = <Map<String, dynamic>>[];
    void add(String pointer, String label) {
      try {
        final node = getAtJsonPointer(config, pointer);
        if (node is Map) roots.add({'pointer': pointer, 'label': label});
      } on JsonEditException {
        // Absent optional roots are simply not listed.
      }
    }

    final currentIndex = config['current_prompt_scheme'];
    final prefixes = <(String, String)>[
      ('', 'random'),
      if (currentIndex is int)
        ('/prompt_schemes/$currentIndex/fixed_profile', 'scheme fixed'),
      ('/imported_fixed_profile', 'imported fixed'),
    ];
    for (final (prefix, profile) in prefixes) {
      add('$prefix/prompt_config', '$profile: prompt');
      add('$prefix/negative_prompt_config', '$profile: negative prompt');
      dynamic characters;
      try {
        characters = getAtJsonPointer(config, '$prefix/character_config');
      } on JsonEditException {
        characters = null;
      }
      if (characters is List) {
        for (var i = 0; i < characters.length; i++) {
          add('$prefix/character_config/$i/positivePromptConfig',
              '$profile: character ${i + 1} prompt');
          add('$prefix/character_config/$i/negativePromptConfig',
              '$profile: character ${i + 1} negative prompt');
        }
      }
    }
    return roots;
  }

  List<Map<String, dynamic>> _flattenPromptTree(
    Map<String, dynamic> config,
    String rootPointer, {
    bool includeStrings = true,
  }) {
    final nodes = <Map<String, dynamic>>[];
    void visit(dynamic node, List<Object> segments, List<String> names) {
      if (node is! Map) return;
      final comment = (node['comment'] ?? '').toString();
      final path = [
        ...names,
        if (names.isNotEmpty || comment.isNotEmpty) comment
      ];
      final children = node['prompts'];
      final strs = node['strs'];
      nodes.add({
        'pointer': '$rootPointer${encodeJsonPointer(segments)}',
        'path': path.join('/'),
        'comment': comment,
        'type': node['type'],
        'selectionMethod': node['selectionMethod'],
        'enabled': node['enabled'],
        'prob': node['prob'],
        'num': node['num'],
        if (node['type'] == 'str' && strs is List) ...{
          'string_count': strs.length,
          if (includeStrings) 'strs': strs,
        },
        if (node['type'] == 'config' && children is List)
          'child_count': children.length,
      });
      if (node['type'] == 'config' && children is List) {
        for (var i = 0; i < children.length; i++) {
          visit(children[i], [...segments, 'prompts', i], path);
        }
      }
    }

    visit(getAtJsonPointer(config, rootPointer), [], []);
    return nodes;
  }

  String _resolvePromptNode(Map<String, dynamic> config, String node) {
    final trimmed = node.trim();
    if (trimmed.startsWith('/')) {
      final tokens = parseJsonPointer(trimmed);
      var pointer = trimmed;
      if (tokens.isNotEmpty && tokens.first == 'fixed_profile') {
        if (_config.generationTarget == GenerationTarget.schemeFixed) {
          throw _ambiguousLegacyFixedEditError();
        }
        pointer = encodeJsonPointer([
          'imported_fixed_profile',
          ...tokens.skip(1),
        ]);
      }
      final dynamic value;
      try {
        value = getAtJsonPointer(config, pointer);
      } on JsonEditException catch (error) {
        throw AgentControlException('not_found', error.message, status: 404);
      }
      if (value is! Map || !value.containsKey('strs')) {
        throw AgentControlException(
          'invalid_argument',
          "'$node' does not point to a prompt node.",
        );
      }
      return pointer;
    }
    final wanted = node.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final matches = <String>[];
    for (final root in _promptRoots(config)) {
      for (final entry in _flattenPromptTree(
        config,
        root['pointer'] as String,
        includeStrings: false,
      )) {
        final path = entry['path'] as String;
        if (path == wanted || path.endsWith('/$wanted')) {
          matches.add(entry['pointer'] as String);
        }
      }
    }
    if (matches.isEmpty) {
      throw AgentControlException(
        'not_found',
        "No prompt node is named '$node'. Use get_prompt_tree to list paths.",
        status: 404,
      );
    }
    if (matches.length > 1) {
      throw AgentControlException(
        'ambiguous',
        "'$node' matches several nodes; pass one of these pointers instead: "
            '${matches.join(', ')}',
      );
    }
    return matches.single;
  }

  ({int nSamples, int? effectiveNSamples, int? expectedImageCount})
      _effectiveImageExpectation(PayloadConfig config) {
    final configured = config.paramConfig.nSamples;
    if (_port.isSplitInpaintPending) {
      return (
        nSamples: configured,
        effectiveNSamples: null,
        expectedImageCount: null,
      );
    }
    final effective = max(1, _port.effectiveNSamples ?? configured);
    final int? taskCount = config.isEffectiveLockToAllCombinations
        ? config.totalCombinationTaskCount
        : (config.generationCount == 0 ? null : config.generationCount);
    int? expectedImages;
    if (taskCount != null) {
      final total = BigInt.from(taskCount) * BigInt.from(effective);
      if (total <= BigInt.from(0x7fffffffffffffff)) {
        expectedImages = total.toInt();
      }
    }
    return (
      nSamples: configured,
      effectiveNSamples: effective,
      expectedImageCount: expectedImages,
    );
  }

  // ---------------------------------------------------------------------------
  // Tool handlers

  Future<AgentToolResult> _getStatus(Map<String, dynamic> _) async {
    final activeRun = _syncActiveRun();
    final config = _config;
    int? combinations;
    try {
      combinations = config.totalCombinationTaskCount;
    } catch (_) {
      combinations = null;
    }
    final imageExpectation = _effectiveImageExpectation(config);
    final results = _port.results;
    return AgentToolResult({
      'generating': _port.isActive,
      'starting': _starting,
      'stopping': _port.isStopping,
      'busy': _port.isBusy || _starting,
      'split_inpaint_pending': _port.isSplitInpaintPending,
      'completed_count': _port.completedCount,
      'generation_count': config.generationCount,
      'n_samples': imageExpectation.nSamples,
      'effective_n_samples': imageExpectation.effectiveNSamples,
      'expected_image_count': imageExpectation.expectedImageCount,
      'lock_to_all_combinations': config.isEffectiveLockToAllCombinations,
      if (combinations != null) 'total_combinations': combinations,
      'prompt_mode': config.promptMode.name,
      'using_imported_fixed': config.usingImportedFixedProfile,
      'prompt_scheme_mode': config.currentPromptScheme.mode.name,
      'prompt_scheme': _currentSchemeInfo(),
      'active_profile_pointer': _activeProfilePointer(),
      'model': config.paramConfig.model,
      'current_config': _currentConfigInfo(),
      'save_output_to_local': _saveOutputToLocal(),
      'active_run_save_output_to_local': activeRun?.saveOutputToLocal,
      'has_api_token': config.settings.effectiveApiTokens.isNotEmpty ||
          config.settings.apiKey.isNotEmpty,
      'references': {
        'i2i': {
          'enabled': config.i2iEnabled,
          'has_image': config.i2iConfig.hasImage,
        },
        'vibe': {
          'enabled': config.vibeEnabled,
          'count':
              config.vibeConfigListV4.length + config.vibeConfigList.length,
        },
        'precise_reference': {
          'enabled': config.preciseReferenceEnabled,
          'count': config.preciseReferenceConfigList.length,
        },
      },
      'result_count': results.length,
      if (results.isNotEmpty)
        'latest_result_id': _resultId(results.last.identity),
    });
  }

  Future<AgentToolResult> _getConfig(Map<String, dynamic> args) async {
    final config = _shareableConfig();
    final pointer = args['pointer'];
    if (pointer is String && pointer.trim().isNotEmpty) {
      try {
        return AgentToolResult(getAtJsonPointer(config, pointer));
      } on JsonEditException catch (error) {
        throw AgentControlException('not_found', error.message, status: 404);
      }
    }
    return AgentToolResult(config);
  }

  Future<AgentToolResult> _updateConfig(Map<String, dynamic> args) async {
    _requireIdle();
    final patch = args['patch'];
    final operations = args['operations'];
    if (patch == null && operations == null) {
      throw const AgentControlException(
        'invalid_argument',
        'Pass "patch" (JSON Merge Patch) and/or "operations".',
      );
    }
    final patchMap = patch == null ? null : _object(patch, 'patch');
    if (operations != null && operations is! List) {
      throw const AgentControlException(
        'invalid_argument',
        'operations must be a list.',
      );
    }
    final operationList = operations as List?;
    return _withConfigMutationLock(() async {
      _requireIdle();
      final before = _shareableConfig();
      var edited = _shareableConfig();
      _rejectRawDeviceOnlyUpdateInputs(patchMap, operationList);
      if (patchMap != null && patchMap.containsKey('prompt_schemes')) {
        throw const AgentControlException(
          'use_scheme_tools',
          'Never feed back prompt_schemes or a full get_config snapshot into '
              'update_config.patch. Use switch_prompt_scheme, '
              'create_prompt_scheme, rename_prompt_scheme or '
              'delete_prompt_scheme to change schemes, and pass minimal '
              'incremental patches (without prompt_schemes) or JSON Pointer '
              'operations (/prompt_schemes/<index>/...) instead.',
        );
      }
      try {
        if (patchMap != null) {
          edited = Map<String, dynamic>.from(
            applyJsonMergePatch(edited, patchMap) as Map,
          );
        }
        if (operationList != null && operationList.isNotEmpty) {
          applyJsonOperations(edited, operationList);
        }
      } on JsonEditException catch (error) {
        throw AgentControlException('invalid_edit', error.message);
      }
      final touches = _inspectUpdateTouches(
        patchMap,
        operationList,
        before['current_prompt_scheme'] as int,
      );
      _requireSchemesUntouched(
        before,
        edited,
        touches: touches,
      );
      _translateAndValidateDualModeUpdate(
        before: before,
        edited: edited,
        touches: touches,
      );
      await _applyCandidate(
        _candidateFrom(edited),
        preserveBatchTools: true,
      );
      return AgentToolResult({
        'updated': true,
        'current_config': _currentConfigInfo(),
      });
    });
  }

  Future<AgentToolResult> _getPromptTree(Map<String, dynamic> args) async {
    final config = _shareableConfig();
    final root = args['root'];
    final includeStrings = args['include_strings'] != false;
    final roots = root is String && root.trim().isNotEmpty
        ? [
            {'pointer': root.trim(), 'label': root.trim()}
          ]
        : _promptRoots(config);
    try {
      return AgentToolResult({
        'prompt_mode': _config.promptMode.name,
        'using_imported_fixed': _config.usingImportedFixedProfile,
        'prompt_scheme_mode': _config.currentPromptScheme.mode.name,
        'prompt_scheme': _currentSchemeInfo(),
        'active_profile_pointer': _activeProfilePointer(),
        'roots': [
          for (final entry in roots)
            {
              ...entry,
              'nodes': _flattenPromptTree(
                config,
                entry['pointer'] as String,
                includeStrings: includeStrings,
              ),
            },
        ],
      });
    } on JsonEditException catch (error) {
      throw AgentControlException('not_found', error.message, status: 404);
    }
  }

  static const _promptNodeFields = <String>{
    'strs',
    'enabled',
    'selectionMethod',
    'shuffled',
    'prob',
    'num',
    'randomBracketsUpper',
    'randomBracketsLower',
    'comment',
    'filter',
    'useAsFileNamePrefix',
    'type',
    'prompts',
  };

  Future<AgentToolResult> _setPromptNode(Map<String, dynamic> args) async {
    _requireIdle();
    final changes = _object(args['changes'], 'changes');
    final unknown =
        changes.keys.where((key) => !_promptNodeFields.contains(key)).toList();
    if (unknown.isNotEmpty) {
      throw AgentControlException(
        'invalid_argument',
        'Unknown prompt node fields: ${unknown.join(', ')}. '
            'Allowed: ${_promptNodeFields.join(', ')}.',
      );
    }
    final strs = changes['strs'];
    if (strs is String) changes['strs'] = strs.split('\n');
    final nodeName = _string(args, 'node');
    return _withConfigMutationLock(() async {
      _requireIdle();
      final edited = _shareableConfig();
      final pointer = _resolvePromptNode(edited, nodeName);
      final node = getAtJsonPointer(edited, pointer) as Map;
      node.addAll(deepCopyJson(changes) as Map);
      await _applyCandidate(
        _candidateFrom(edited),
        preserveBatchTools: true,
      );
      final updated = getAtJsonPointer(_shareableConfig(), pointer) as Map;
      return AgentToolResult({
        'updated': true,
        'pointer': pointer,
        'node': {
          for (final key in _promptNodeFields)
            if (key != 'prompts') key: updated[key],
        },
      });
    });
  }

  Future<AgentToolResult> _listConfigs(Map<String, dynamic> _) async {
    final entries = _store.configIndex.entries.toList()
      ..sort((a, b) => b.value.lastModified.compareTo(a.value.lastModified));
    return AgentToolResult({
      'current_uuid': _store.currentUuid,
      'configs': [
        for (final entry in entries)
          {
            'uuid': entry.key,
            'title': entry.value.title,
            'last_modified': entry.value.lastModified.toIso8601String(),
            'current': entry.key == _store.currentUuid,
          },
      ],
    });
  }

  String _resolveConfigUuid(Map<String, dynamic> args) {
    final uuid = args['uuid'];
    if (uuid is String && uuid.isNotEmpty) {
      if (!_store.configIndex.containsKey(uuid)) {
        throw AgentControlException(
          'not_found',
          'No saved configuration has uuid $uuid.',
          status: 404,
        );
      }
      return uuid;
    }
    final title = args['title'];
    if (title is String && title.isNotEmpty) {
      final matches = _store.configIndex.entries
          .where((entry) => entry.value.title == title)
          .map((entry) => entry.key)
          .toList();
      if (matches.length == 1) return matches.single;
      throw AgentControlException(
        matches.isEmpty ? 'not_found' : 'ambiguous',
        matches.isEmpty
            ? "No saved configuration is titled '$title'."
            : "Several configurations are titled '$title'; pass a uuid.",
        status: matches.isEmpty ? 404 : 400,
      );
    }
    throw const AgentControlException(
      'invalid_argument',
      'Pass "uuid" or "title".',
    );
  }

  Future<AgentToolResult> _switchConfig(Map<String, dynamic> args) async {
    _requireIdle();
    return _withConfigMutationLock(() async {
      _requireIdle();
      final uuid = _resolveConfigUuid(args);
      if (uuid == _store.currentUuid) {
        return AgentToolResult(
            {'switched': false, 'current_config': _currentConfigInfo()});
      }
      final selected = await _store.selectConfig(
        uuid,
        currentConfig: _config.toJson(),
      );
      _config.loadJson(selected);
      _config.notifyExternalChange();
      _onConfigReplaced?.call();
      return AgentToolResult({
        'switched': true,
        'current_config': _currentConfigInfo(),
      });
    });
  }

  Future<AgentToolResult> _saveConfigAs(Map<String, dynamic> args) async {
    final title = _string(args, 'title');
    final makeCurrent = args['switch'] == true;
    if (makeCurrent) _requireIdle();
    Future<AgentToolResult> run() async {
      await _store.saveConfig(_config.toJson());
      final uuid = await _store.saveNewConfig(
        _config.toJson(),
        title: title,
        makeCurrent: makeCurrent,
      );
      return AgentToolResult({
        'uuid': uuid,
        'title': title,
        'current_config': _currentConfigInfo(),
      });
    }

    return makeCurrent ? _withConfigMutationLock(run) : run();
  }

  Future<AgentToolResult> _renameConfig(Map<String, dynamic> args) async {
    final uuid = _resolveConfigUuid(args);
    final newTitle = _string(args, 'new_title');
    await _store.renameConfigByUuid(uuid, newTitle);
    return AgentToolResult({'uuid': uuid, 'title': newTitle});
  }

  Future<AgentToolResult> _deleteConfig(Map<String, dynamic> args) async {
    final uuid = _resolveConfigUuid(args);
    if (uuid == _store.currentUuid) {
      throw const AgentControlException(
        'invalid_argument',
        'The current configuration cannot be deleted; switch first.',
      );
    }
    await _store.deleteConfigByUuid(uuid);
    return AgentToolResult({'deleted': uuid});
  }

  Future<AgentToolResult> _exportConfig(Map<String, dynamic> args) async {
    if (args['uuid'] == null && args['title'] == null) {
      return AgentToolResult(_shareableConfig());
    }
    final uuid = _resolveConfigUuid(args);
    final saved = uuid == _store.currentUuid
        ? _config.toJson()
        : _store.loadConfigByUuid(uuid);
    if (saved == null) {
      throw const AgentControlException(
        'not_found',
        'The saved configuration could not be read.',
        status: 404,
      );
    }
    return AgentToolResult(_shareableConfig(saved));
  }

  Future<AgentToolResult> _importConfig(Map<String, dynamic> args) async {
    final config = _object(args['config'], 'config');
    final mode = (args['mode'] ?? 'replace_current').toString();
    switch (mode) {
      case 'replace_current':
        _requireIdle();
        return _withConfigMutationLock(() async {
          _requireIdle();
          await _applyCandidate(_candidateFrom(config));
          return AgentToolResult({
            'imported': true,
            'mode': mode,
            'current_config': _currentConfigInfo(),
          });
        });
      case 'save_as_new':
        final candidate = _candidateFrom(config);
        final title = (args['title'] as String?)?.trim();
        final uuid = await _store.saveImportedConfig(
          candidate,
          title: title == null || title.isEmpty ? 'Imported by agent' : title,
        );
        return AgentToolResult({'imported': true, 'mode': mode, 'uuid': uuid});
      default:
        throw AgentControlException(
          'invalid_argument',
          "mode must be 'replace_current' or 'save_as_new', not '$mode'.",
        );
    }
  }

  Future<Uint8List> _readImageFile(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw AgentControlException(
        'not_found',
        'File does not exist: $path',
        status: 404,
      );
    }
    return file.readAsBytes();
  }

  Future<AgentToolResult> _addReferenceImage(Map<String, dynamic> args) async {
    _requireIdle();
    final kind = _string(args, 'kind');
    final path = _string(args, 'path');
    return _withConfigMutationLock(() async {
      _requireIdle();
      final startUuid = _store.currentUuid;
      final startConfig = _config;
      final startSnapshot = jsonEncode(startConfig.toJson());
      final bytes = await _readImageFile(path);
      final fileName = path.split(Platform.pathSeparator).last;
      bool canCommit() =>
          !_generatorOccupied &&
          identical(_config, startConfig) &&
          _store.currentUuid == startUuid &&
          jsonEncode(_config.toJson()) == startSnapshot;
      if (!canCommit()) {
        throw const AgentControlException(
          'generation_in_progress',
          'State changed while reading image.',
          status: 409,
        );
      }
      final config = _config;
      switch (kind) {
        case 'vibe':
          config.addVibeImage(
            bytes,
            fileName,
            referenceStrength: _optionalDouble(args, 'strength') ?? 0.6,
            informationExtracted:
                _optionalDouble(args, 'information_extracted') ?? 0.7,
          );
        case 'precise_reference':
          final typeName = args['reference_type']?.toString();
          final type = switch (typeName) {
            null ||
            'characterAndStyle' =>
              PreciseReferenceType.characterAndStyle,
            'character' => PreciseReferenceType.character,
            'style' => PreciseReferenceType.style,
            'outfit' || 'costume' => PreciseReferenceType.outfit,
            _ => throw const AgentControlException(
                'invalid_argument',
                'reference_type must be character, style, characterAndStyle, outfit or costume.',
              ),
          };
          final strength = _optionalDouble(args, 'strength') ?? 1.0;
          if (!strength.isFinite) {
            throw const AgentControlException(
              'invalid_argument',
              'strength must be finite.',
            );
          }
          final preferSameOutfit = args['prefer_same_outfit'];
          if (preferSameOutfit != null && preferSameOutfit is! bool) {
            throw const AgentControlException(
              'invalid_argument',
              'prefer_same_outfit must be a boolean.',
            );
          }
          final added = await config.addPreciseReferenceImage(
            bytes,
            fileName,
            type: type,
            strength: strength,
            fidelity: _optionalDouble(args, 'fidelity') ?? 1.0,
            preferSameOutfit: preferSameOutfit as bool?,
            canCommit: canCommit,
          );
          if (!added) {
            throw const AgentControlException(
              'generation_in_progress',
              'State changed while preparing image.',
              status: 409,
            );
          }
        case 'i2i_base':
          final (width, height) = await compute(_imageSize, bytes);
          if (width <= 0 || height <= 0) {
            throw const AgentControlException(
              'invalid_image',
              'Image dimensions are unavailable.',
            );
          }
          final preview = width <= 512 && height <= 512
              ? bytes
              : await compute(_createI2iPreview, bytes);
          if (!canCommit()) {
            throw const AgentControlException(
              'generation_in_progress',
              'State changed while preparing image.',
              status: 409,
            );
          }
          if (config.batchToolKind != null) config.deactivateBatchTool();
          final replacing = config.i2iConfig.hasImage;
          config.i2iConfig.setPreparedImage(
            bytes,
            width: width,
            height: height,
            previewBytes: preview,
          );
          config.noteI2iImported(replacing: replacing, explicitUse: true);
          final strength = _optionalDouble(args, 'strength');
          final noise = _optionalDouble(args, 'noise');
          if (strength != null) config.i2iConfig.setStrength(strength);
          if (noise != null) config.i2iConfig.setNoise(noise);
        default:
          throw const AgentControlException(
            'invalid_argument',
            "kind must be 'vibe', 'precise_reference' or 'i2i_base'.",
          );
      }
      config.notifyExternalChange();
      return AgentToolResult(_referenceSummary());
    });
  }

  Map<String, dynamic> _referenceSummary() {
    final config = _config;
    final capabilities =
        ImageImportCapabilities.forModel(config.paramConfig.model);
    return {
      'i2i': {
        'enabled': config.i2iEnabled,
        'has_image': config.i2iConfig.hasImage,
        'strength': config.i2iConfig.strength,
        'noise': config.i2iConfig.noise,
      },
      'vibe': {
        'enabled': config.vibeEnabled,
        'items': [
          for (final vibe in config.vibeConfigListV4)
            {
              'file_name': vibe.fileName,
              'strength': vibe.referenceStrength,
              'information_extracted': vibe.informationExtracted,
            },
          for (final vibe in config.vibeConfigList)
            {
              'file_name': vibe.fileName,
              'strength': vibe.referenceStrength,
              'information_extracted': vibe.infoExtracted,
              'legacy': true,
            },
        ],
      },
      'precise_reference': {
        'enabled': config.preciseReferenceEnabled,
        'items': [
          for (final reference in config.preciseReferenceConfigList)
            {
              'file_name': reference.fileName,
              'type': reference.type.name,
              'prefer_same_outfit': reference.preferSameOutfit,
              'effective_caption': reference.resolvedPayloadCaption(
                supportsOutfits: capabilities.supportsPreciseReferenceOutfits,
              ),
              'strength': reference.strength,
              'fidelity': reference.fidelity,
              'enabled': reference.enabled,
            },
        ],
      },
    };
  }

  Future<AgentToolResult> _clearReferenceImages(
    Map<String, dynamic> args,
  ) async {
    _requireIdle();
    final kind = _string(args, 'kind');
    final config = _config;
    switch (kind) {
      case 'vibe':
        config.vibeConfigListV4.clear();
        config.vibeConfigList.clear();
        config.clearVibeResourceState();
      case 'precise_reference':
        config.preciseReferenceConfigList.clear();
        config.clearPreciseReferenceResourceState();
      case 'i2i_base':
        config.i2iConfig.removeImage();
        config.clearI2iResourceState();
      default:
        throw const AgentControlException(
          'invalid_argument',
          "kind must be 'vibe', 'precise_reference' or 'i2i_base'.",
        );
    }
    config.notifyExternalChange();
    return AgentToolResult(_referenceSummary());
  }

  Future<AgentToolResult> _setReferenceFeature(
    Map<String, dynamic> args,
  ) async {
    _requireIdle();
    final feature = _string(args, 'feature');
    final enabled = args['enabled'];
    if (enabled is! bool) {
      throw const AgentControlException(
        'invalid_argument',
        'enabled must be true or false.',
      );
    }
    final config = _config;
    switch (feature) {
      case 'i2i':
        config.setI2iEnabled(enabled);
      case 'vibe':
        config.setVibeEnabled(enabled);
      case 'precise_reference':
        config.setPreciseReferenceEnabled(enabled);
      default:
        throw const AgentControlException(
          'invalid_argument',
          "feature must be 'i2i', 'vibe' or 'precise_reference'.",
        );
    }
    config.notifyExternalChange();
    return AgentToolResult(_referenceSummary());
  }

  void _requirePortIdle() {
    if (_port.isActive || _port.isStopping || _port.isBusy) {
      throw const AgentControlException(
        'generation_in_progress',
        'Generation is already running.',
        status: 409,
      );
    }
  }

  void _requireApiToken(PayloadConfig config) {
    if (config.settings.effectiveApiTokens.isEmpty &&
        config.settings.apiKey.isEmpty &&
        !config.settings.debugApiEnabled) {
      throw const AgentControlException(
        'no_api_token',
        'No NovelAI token is configured. The user must add one in the app.',
        status: 412,
      );
    }
  }

  void _validateAllCombinationsCount(PayloadConfig config, int? count) {
    if (!config.isEffectiveLockToAllCombinations) return;
    final cycleCount = config.totalCombinationTaskCount;
    if (cycleCount == null) {
      throw const AgentControlException(
        'start_failed',
        'The prompt combination cycle is too large for "lock to all combinations".',
        status: 409,
      );
    }
    if (count != null && count != cycleCount) {
      final imageExpectation = _effectiveImageExpectation(config);
      throw AgentControlException(
        'all_combinations_conflict',
        'Cannot start with count=$count while lock_to_all_combinations is enabled '
            '(combination cycle is $cycleCount task(s), '
            'effective_n_samples=${imageExpectation.effectiveNSamples}, '
            'expected_image_count=${imageExpectation.expectedImageCount}). '
            'Pass count=$cycleCount, omit count, or disable '
            'lock_to_all_combinations via update_config first.',
        status: 409,
      );
    }
  }

  Future<AgentToolResult> _startGeneration(Map<String, dynamic> args) async {
    final existingRun = _syncActiveRun();
    if (_generatorOccupied || _mutatingConfig || existingRun != null) {
      throw const AgentControlException(
        'generation_in_progress',
        'Generation is already running.',
        status: 409,
      );
    }
    _requireApiToken(_config);
    final count = _optionalInt(args, 'count', min: 0);
    final timeout = Duration(
      seconds: _optionalInt(args, 'timeout_sec', min: 1, max: 3600) ?? 300,
    );
    // Not queued with the other edits: a waiting run must not block
    // stop_generation. [_activeStartAttempt] closes the gap until the port is active.
    final attemptId = ++_startAttemptSeq;
    _activeStartAttempt = attemptId;
    if (_cancelledStartAttempt == attemptId) {
      _cancelledStartAttempt = null;
    }
    void checkNotCancelled() {
      if (_cancelledStartAttempt == attemptId ||
          _activeStartAttempt != attemptId) {
        throw const AgentControlException(
          'start_cancelled',
          'Generation start was cancelled by stop_generation before launching.',
          status: 409,
        );
      }
    }

    var saveOutputToLocal = false;
    late final _AgentRunState run;
    try {
      // Let earlier accepted edits finish before the run reads the config.
      await _mutationTail;
      checkNotCancelled();
      _requirePortIdle();
      final liveBeforeCount = _config;
      _requireApiToken(liveBeforeCount);
      _validateAllCombinationsCount(liveBeforeCount, count);
      if (count != null && count != liveBeforeCount.generationCount) {
        await _withConfigMutationLock(() async {
          checkNotCancelled();
          _requirePortIdle();
          final startConfig = _config;
          _validateAllCombinationsCount(startConfig, count);
          final startUuid = _store.currentUuid;
          final startSnapshot = jsonEncode(startConfig.toJson());
          final candidate = PayloadConfig.fromJson(startConfig.toJson())
            ..generationCount = count;
          final candidateJson = candidate.toJson();
          _store.validateConfigJson(candidateJson);
          await _commitCandidate(
            candidateJson,
            startConfig: startConfig,
            startUuid: startUuid,
            startSnapshot: startSnapshot,
            applyInMemory: (live) => live.generationCount = count,
          );
        });
      }
      checkNotCancelled();
      final resolveSave = _resolveSaveOutputToLocal;
      saveOutputToLocal =
          resolveSave != null ? await resolveSave() : _saveOutputToLocal();
      checkNotCancelled();
      for (var attempt = 0; attempt < 3; attempt++) {
        await _mutationTail;
        checkNotCancelled();
        _requirePortIdle();
        if (attempt > 0 && !_port.isSplitInpaintPending) {
          break;
        }
        try {
          await _port.prepareForStart();
        } on AgentControlException {
          rethrow;
        } catch (error) {
          throw AgentControlException(
            'start_failed',
            error.toString(),
            status: 409,
          );
        }
        checkNotCancelled();
        if (!_port.isSplitInpaintPending) {
          break;
        }
      }
      checkNotCancelled();
      _requirePortIdle();
      if (_port.isSplitInpaintPending) {
        throw const AgentControlException(
          'start_failed',
          'Img2Img split-inpaint plan remained unresolved or kept changing before generation started.',
          status: 409,
        );
      }
      final liveBeforeStart = _config;
      _requireApiToken(liveBeforeStart);
      _validateAllCombinationsCount(liveBeforeStart, count);
      if (count != null &&
          !liveBeforeStart.isEffectiveLockToAllCombinations &&
          liveBeforeStart.generationCount != count) {
        throw AgentControlException(
          'start_failed',
          'Generation count changed from $count to '
              '${liveBeforeStart.generationCount} before generation started.',
          status: 409,
        );
      }
      if (_syncActiveRun() != null) {
        throw const AgentControlException(
          'generation_in_progress',
          'Generation is already running.',
          status: 409,
        );
      }
      run = _AgentRunState(
        runId: _nextRunId++,
        baselineIds: Set<int>.unmodifiable(
          _port.results.map((view) => _resultId(view.identity)),
        ),
        saveOutputToLocal: saveOutputToLocal,
      );
      _runStatesById[run.runId] = run;
      _activeRun = run;
      _runEpoch++;
      _attachPortListener();
      _port.start(saveToLocalOutput: saveOutputToLocal);
    } catch (error) {
      if (_activeRun != null && !_port.isActive) {
        _detachPortListener();
        _runStatesById.remove(_activeRun!.runId);
        _activeRun = null;
      }
      rethrow;
    } finally {
      if (_activeStartAttempt == attemptId) {
        _activeStartAttempt = null;
      }
      if (_cancelledStartAttempt == attemptId) {
        _cancelledStartAttempt = null;
      }
    }
    if (!_port.isActive) {
      final failedRun = _runStatesById[run.runId] ?? run;
      if (_activeRun?.runId == run.runId) {
        _detachPortListener();
        _activeRun = null;
      }
      _runStatesById.remove(run.runId);
      final added = _runResults(failedRun);
      final reason = added.isEmpty
          ? 'The generator did not start. The prompt combination cycle may be '
              'too large for "lock to all combinations", or no account is '
              'currently eligible.'
          : '${added.last.title}\n${added.last.info}'.trim();
      throw AgentControlException('start_failed', reason, status: 409);
    }
    _lastStartedRunAttemptId = attemptId;
    _lastStartedRunId = run.runId;
    _lastCompletedRun = _syncRunById(run.runId) ?? run;
    _onActivity?.call('start_generation');
    final effectiveCount = _config.generationCount;
    final imageExpectation = _effectiveImageExpectation(_config);
    if (args['wait'] == true) {
      final settledRun = await _waitUntilIdle(timeout, run.runId) ??
          _runStatesById[run.runId] ??
          run;
      final timedOut =
          (!settledRun.isFrozen && _generatorOccupied) || settledRun.settling;
      return AgentToolResult({
        'started': true,
        'count': effectiveCount,
        'n_samples': imageExpectation.nSamples,
        'effective_n_samples': imageExpectation.effectiveNSamples,
        'expected_image_count': imageExpectation.expectedImageCount,
        'save_output_to_local': settledRun.saveOutputToLocal,
        ..._runSummary(settledRun, timedOut: timedOut),
      });
    }
    return AgentToolResult({
      'started': true,
      'count': effectiveCount,
      'n_samples': imageExpectation.nSamples,
      'effective_n_samples': imageExpectation.effectiveNSamples,
      'expected_image_count': imageExpectation.expectedImageCount,
      'unlimited': effectiveCount == 0,
      'save_output_to_local': saveOutputToLocal,
    });
  }

  Future<AgentToolResult> _stopGeneration(Map<String, dynamic> args) async {
    final originalRun = _syncActiveRun();
    final originalStartAttempt = _activeStartAttempt;
    final wasStarting = originalStartAttempt != null;
    final wasActive = _port.isActive;
    if (wasStarting) {
      _cancelledStartAttempt = originalStartAttempt;
    }
    if (wasActive) {
      _port.stop();
    }
    if (wasActive || wasStarting) {
      _onActivity?.call('stop_generation');
    }
    final waitRequested = args['wait'] != false;
    if (waitRequested && originalStartAttempt != null) {
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (_activeStartAttempt == originalStartAttempt &&
          DateTime.now().isBefore(deadline)) {
        await _waitDelay(_pollInterval);
      }
    }
    final startedByOriginalAttempt = originalStartAttempt != null &&
            _lastStartedRunAttemptId == originalStartAttempt
        ? _lastStartedRunId
        : null;
    final targetRunId = originalRun?.runId ?? startedByOriginalAttempt;
    if (wasStarting && !wasActive && targetRunId == null) {
      return AgentToolResult({
        'was_generating': true,
        'cancelled_pending_start': true,
        ..._emptyRunSummary(),
      });
    }
    if (waitRequested && (wasActive || targetRunId != null)) {
      if (targetRunId == null) {
        final stopped = await _waitUntilManualIdle(
          const Duration(seconds: 120),
        );
        return AgentToolResult({
          'was_generating': wasActive || wasStarting,
          ..._emptyRunSummary(
            timedOut: !stopped,
            generating: !stopped,
          ),
        });
      }
      final settled = await _waitUntilIdle(
        const Duration(seconds: 120),
        targetRunId,
      );
      final targetSummary = _syncRunById(targetRunId) ?? settled;
      return AgentToolResult({
        'was_generating': wasActive || wasStarting,
        if (wasStarting && !wasActive) 'cancelled_pending_start': true,
        ...(targetSummary != null
            ? _runSummary(targetSummary)
            : _emptyRunSummary()),
      });
    }
    if (targetRunId != null) {
      final targetSummary = _syncRunById(targetRunId);
      return AgentToolResult({
        'was_generating': wasActive || wasStarting,
        if (wasStarting && !wasActive) 'cancelled_pending_start': true,
        ...(targetSummary != null
            ? _runSummary(targetSummary)
            : _emptyRunSummary()),
      });
    }
    if (wasActive) {
      return AgentToolResult({
        'was_generating': true,
        ..._emptyRunSummary(generating: _port.isActive),
      });
    }
    return AgentToolResult({
      'was_generating': false,
      ..._runSummary(_lastCompletedRun),
    });
  }

  Future<AgentToolResult> _waitForGeneration(Map<String, dynamic> args) async {
    final timeout = Duration(
      seconds: _optionalInt(args, 'timeout_sec', min: 1, max: 3600) ?? 300,
    );
    final activeRun = _syncActiveRun();
    if (activeRun != null) {
      final settled = await _waitUntilIdle(timeout, activeRun.runId) ??
          _runStatesById[activeRun.runId] ??
          activeRun;
      final timedOut =
          (!settled.isFrozen && _generatorOccupied) || settled.settling;
      return AgentToolResult(_runSummary(settled, timedOut: timedOut));
    }
    if (_generatorOccupied) {
      final stopped = await _waitUntilManualIdle(timeout);
      return AgentToolResult(
        _emptyRunSummary(timedOut: !stopped, generating: !stopped),
      );
    }
    return AgentToolResult(_runSummary(_lastCompletedRun));
  }

  Future<AgentToolResult> _listResults(Map<String, dynamic> args) async {
    final limit = _optionalInt(args, 'limit', min: 1, max: 200) ?? 20;
    final sinceId = _optionalInt(args, 'since_id', min: 0) ?? 0;
    final views = _port.results
        .where((view) => _resultId(view.identity) > sinceId)
        .toList();
    final selected =
        views.length > limit ? views.sublist(views.length - limit) : views;
    return AgentToolResult({
      'results': selected.map(_resultJson).toList(),
      'total_on_page': _port.results.length,
    });
  }

  Future<AgentToolResult> _getResultImage(Map<String, dynamic> args) async {
    final view = _findResult(args);
    final bytes = view.imageBytes;
    if (bytes == null || bytes.isEmpty) {
      throw AgentControlException(
        'no_image',
        'Result ${_resultId(view.identity)} has no image.',
        status: 404,
      );
    }
    final size = (args['size'] ?? 'preview').toString();
    final AgentImage image;
    if (size == 'full') {
      image = AgentImage(bytes, sniffImageMimeType(bytes));
    } else {
      final edge = _optionalInt(args, 'max_edge', min: 64, max: 2048) ?? 768;
      image = AgentImage(
        await compute(_createJpegPreview, (bytes, edge)),
        'image/jpeg',
      );
    }
    return AgentToolResult(
      _resultJson(view)..remove('details'),
      images: [image],
    );
  }

  /// Raw image bytes for the REST image endpoint.
  Future<AgentImage> resultImageBytes(int id, {bool full = true}) async {
    final result = await _getResultImage({
      'id': id,
      'size': full ? 'full' : 'preview',
    });
    return result.images.single;
  }

  // ---------------------------------------------------------------------------
  // Tool catalogue

  List<AgentTool> _buildTools() {
    const empty = {'type': 'object', 'properties': {}};
    Map<String, dynamic> schema(
      Map<String, dynamic> properties, {
      List<String> required = const [],
    }) =>
        {
          'type': 'object',
          'properties': properties,
          if (required.isNotEmpty) 'required': required,
        };
    const configSelector = {
      'uuid': {'type': 'string', 'description': 'Saved configuration uuid.'},
      'title': {
        'type': 'string',
        'description': 'Saved configuration title (must be unique).',
      },
    };
    const schemeSelector = {
      'index': {'type': 'integer', 'description': 'Zero-based scheme index.'},
      'name': {'type': 'string', 'description': 'Unique scheme name.'},
    };
    const referenceKind = {
      'type': 'string',
      'enum': ['vibe', 'precise_reference', 'i2i_base'],
    };
    return [
      AgentTool(
        name: 'get_status',
        description: 'Generation state, progress, current configuration, '
            'effective model, prompt_mode, using_imported_fixed, '
            'prompt_scheme, prompt_scheme_mode, active_profile_pointer, '
            'save_output_to_local, active_run_save_output_to_local, and '
            'reference-image state.',
        inputSchema: empty,
        handler: _getStatus,
      ),
      AgentTool(
        name: 'get_config',
        description: 'Return the whole current configuration as JSON (the '
            'same document the app exports, without credentials), or the '
            'part at "pointer" (RFC 6901, e.g. /param_config/steps). The '
            'remembered current scheme\'s random profile lives at the top '
            'level; other schemes\' random profiles under '
            '/prompt_schemes/<index>; each scheme\'s fixed profile under '
            '/prompt_schemes/<index>/fixed_profile (and mode under '
            '/prompt_schemes/<index>/mode); and the independent imported '
            'fixed area under /imported_fixed_profile (activated by '
            'use_imported_fixed). Top-level /fixed_profile is a legacy '
            'v1.06 compatibility projection.',
        inputSchema: schema({
          'pointer': {'type': 'string'},
        }),
        handler: _getConfig,
      ),
      AgentTool(
        name: 'update_config',
        description: 'Edit any part of the current configuration, exactly '
            'what a user can change in the app (random or fixed prompts, '
            'characters, model, sizes, steps, scale, sampler, seed, counts, '
            'use_imported_fixed, /prompt_schemes/<index>/mode, '
            '/prompt_schemes/<index>/fixed_profile, /imported_fixed_profile, '
            'and settings such as output_folder or image_save_format). Pass a '
            'JSON Merge Patch in "patch" and/or pointer edits in '
            '"operations" ([{"op":"set","path":"/param_config/steps",'
            '"value":28}], op is set or remove; "-" appends to a list). '
            'Conflicting mode/profile edits in one call are rejected. '
            'Legacy prompt_mode-only edits translate to random/imported_fixed; '
            'editing legacy /fixed_profile is redirected to '
            '/imported_fixed_profile except while a scheme is in fixed mode, '
            'where /fixed_profile is rejected as ambiguous. Credentials, API '
            'base URL and proxy cannot be changed. Scheme list structure and '
            'selection are changed with *_prompt_scheme tools; never feed back '
            'a full get_config document into update_config.patch (any '
            'patch.prompt_schemes is always rejected). Always send minimal '
            'incremental patches without prompt_schemes, or use JSON Pointer '
            'operations (/prompt_schemes/<index>/...) to edit inside '
            'prompt_schemes. Refused while generating.',
        inputSchema: schema({
          'patch': {'type': 'object'},
          'operations': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'op': {
                  'type': 'string',
                  'enum': ['set', 'remove'],
                },
                'path': {'type': 'string'},
                'value': {},
              },
              'required': ['path'],
            },
          },
        }),
        mutates: true,
        handler: _updateConfig,
      ),
      AgentTool(
        name: 'get_prompt_tree',
        description: 'List the cascading prompt nodes across the top-level '
            'random scheme (""), the current scheme\'s fixed profile '
            '(/prompt_schemes/<cur>/fixed_profile), and the independent '
            'imported fixed area (/imported_fixed_profile), including negative '
            'prompts and characters, with their JSON pointer, comment path '
            '(e.g. "测试用/画师"), type, selectionMethod, enabled and strings. '
            'Use "root" to limit the listing to one pointer (e.g. '
            '/prompt_schemes/<index>/prompt_config, '
            '/prompt_schemes/<index>/fixed_profile/prompt_config, or '
            '/imported_fixed_profile/prompt_config) and include_strings=false '
            'to omit strings.',
        inputSchema: schema({
          'root': {'type': 'string'},
          'include_strings': {'type': 'boolean'},
        }),
        handler: _getPromptTree,
      ),
      AgentTool(
        name: 'set_prompt_node',
        description: 'Change one prompt node, addressed by its comment path '
            '(as listed by get_prompt_tree, e.g. "测试用/画师"; a unique '
            'suffix is enough, and collisions across random/scheme-fixed/'
            'imported-fixed return candidate pointers) or by its JSON '
            'pointer. "changes" may set strs (list, or one string split on '
            'newlines), enabled, selectionMethod (single, all, multiple_num, '
            'multiple_prob, single_sequential), num, prob, shuffled, comment, '
            'filter, randomBracketsLower/Upper, useAsFileNamePrefix, type, '
            'prompts. Refused while generating.',
        inputSchema: schema({
          'node': {'type': 'string'},
          'changes': {'type': 'object'},
        }, required: [
          'node',
          'changes'
        ]),
        mutates: true,
        handler: _setPromptNode,
      ),
      AgentTool(
        name: 'list_prompt_schemes',
        description: 'List all dual-mode prompt schemes and the independent '
            'imported fixed area (using_imported_fixed, '
            'imported_fixed_pointer). Each scheme owns independent random '
            'and fixed profiles plus its remembered mode ("random" or '
            '"fixed"), and reports index, name, mode, current, random '
            'pointer ("" for the remembered current scheme), fixed_pointer, '
            'random_model, fixed_model, effective model, and character_count. '
            'Saved configs, Vibe and reference images are shared.',
        inputSchema: empty,
        handler: _listPromptSchemes,
      ),
      AgentTool(
        name: 'switch_prompt_scheme',
        description: 'Switch the active generation target: pass "index" or '
            '"name" (with optional "mode": "random" or "fixed") to select a '
            'scheme, OR pass imported_fixed=true to activate the independent '
            'imported fixed area. Mixing imported_fixed=true with index, '
            'name, or mode is rejected. Refused while generating.',
        inputSchema: schema({
          ...schemeSelector,
          'mode': {
            'type': 'string',
            'enum': ['random', 'fixed'],
            'description': 'Optional mode to set on the selected scheme.',
          },
          'imported_fixed': {
            'type': 'boolean',
            'description': 'Set true to activate /imported_fixed_profile '
                'instead of a user scheme (exclusive with index, name, and '
                'mode).',
          },
        }),
        handler: _switchPromptScheme,
        mutates: true,
      ),
      AgentTool(
        name: 'create_prompt_scheme',
        description: 'Append a new prompt scheme and activate it by default '
            '(activate=false keeps the current target active). When a user '
            'scheme is active, copies both its random and fixed sides and '
            'mode; when imported_fixed is active, creates a fixed-mode scheme '
            'copying /imported_fixed_profile into its fixed_profile with a '
            'clean random profile. "name" is optional and must be unique. '
            'Refused while generating.',
        inputSchema: schema({
          'name': {'type': 'string'},
          'activate': {'type': 'boolean'},
        }),
        handler: _createPromptScheme,
        mutates: true,
      ),
      AgentTool(
        name: 'rename_prompt_scheme',
        description: 'Rename the scheme chosen by "index" or "name" to '
            '"new_name", which must be unique. Refused while generating.',
        inputSchema: schema({
          ...schemeSelector,
          'new_name': {'type': 'string'},
        }, required: const [
          'new_name'
        ]),
        handler: _renamePromptScheme,
        mutates: true,
      ),
      AgentTool(
        name: 'move_prompt_scheme',
        description: 'Move the scheme chosen by "index" or "name" to the '
            'zero-based position "to". The current scheme stays current. '
            'Refused while generating.',
        inputSchema: schema({
          ...schemeSelector,
          'to': {'type': 'integer'},
        }, required: const [
          'to'
        ]),
        handler: _movePromptScheme,
        mutates: true,
      ),
      AgentTool(
        name: 'delete_prompt_scheme',
        description: 'Delete the scheme chosen by "index" or "name". The '
            'last scheme cannot be deleted. Refused while generating.',
        inputSchema: schema(schemeSelector),
        handler: _deletePromptScheme,
        mutates: true,
      ),
      AgentTool(
        name: 'list_configs',
        description: 'List saved configurations (uuid, title, last modified, '
            'which one is current).',
        inputSchema: empty,
        handler: _listConfigs,
      ),
      AgentTool(
        name: 'switch_config',
        description: 'Make a saved configuration current (by uuid or unique '
            'title). The outgoing one is saved first. Refused while '
            'generating.',
        inputSchema: schema(configSelector),
        mutates: true,
        handler: _switchConfig,
      ),
      AgentTool(
        name: 'save_config_as',
        description: 'Save a copy of the current configuration under a new '
            'title; with switch=true the copy becomes current.',
        inputSchema: schema({
          'title': {'type': 'string'},
          'switch': {'type': 'boolean'},
        }, required: [
          'title'
        ]),
        mutates: true,
        handler: _saveConfigAs,
      ),
      AgentTool(
        name: 'rename_config',
        description: 'Rename a saved configuration (select by uuid or title).',
        inputSchema: schema({
          ...configSelector,
          'new_title': {'type': 'string'},
        }, required: [
          'new_title'
        ]),
        mutates: true,
        handler: _renameConfig,
      ),
      AgentTool(
        name: 'delete_config',
        description: 'Delete a saved configuration that is not current.',
        inputSchema: schema(configSelector),
        mutates: true,
        handler: _deleteConfig,
      ),
      AgentTool(
        name: 'export_config',
        description: 'Return a saved configuration (or the current one when '
            'no uuid/title is given) as importable JSON without credentials.',
        inputSchema: schema(configSelector),
        handler: _exportConfig,
      ),
      AgentTool(
        name: 'import_config',
        description: 'Import a whole configuration JSON (as produced by '
            'export_config or the app). mode=replace_current (default) loads '
            'it into the current configuration; mode=save_as_new stores it '
            'as a new saved configuration with "title".',
        inputSchema: schema({
          'config': {'type': 'object'},
          'mode': {
            'type': 'string',
            'enum': ['replace_current', 'save_as_new'],
          },
          'title': {'type': 'string'},
        }, required: [
          'config'
        ]),
        mutates: true,
        handler: _importConfig,
      ),
      AgentTool(
        name: 'list_reference_images',
        description: 'Show the image-to-image base image, Vibe Transfer and '
            'Precise Reference images currently loaded (these are not saved '
            'in configurations).',
        inputSchema: empty,
        handler: (_) async => AgentToolResult(_referenceSummary()),
      ),
      AgentTool(
        name: 'add_reference_image',
        description: 'Load a local image file as a reference. kind=vibe '
            '(strength, information_extracted), precise_reference '
            '(reference_type: character, style, characterAndStyle, outfit '
            'or costume; prefer_same_outfit; finite V5 strength; fidelity on '
            'V4.5) or i2i_base (image-to-image base image; strength, '
            'noise). The feature is enabled like an import in the app.',
        inputSchema: schema({
          'kind': referenceKind,
          'path': {'type': 'string', 'description': 'Absolute file path.'},
          'strength': {
            'type': 'number',
            'description':
                'Precise Reference accepts any finite strength on V5. V4.5 clamps it to 0–1 when generating.',
          },
          'information_extracted': {'type': 'number'},
          'fidelity': {'type': 'number'},
          'noise': {'type': 'number'},
          'reference_type': {
            'type': 'string',
            'enum': [
              'character',
              'style',
              'characterAndStyle',
              'outfit',
              'costume'
            ],
          },
          'prefer_same_outfit': {
            'type': 'boolean',
            'description':
                'V5 character outfit preference. Defaults to true for characterAndStyle and false otherwise.',
          },
        }, required: [
          'kind',
          'path'
        ]),
        mutates: true,
        handler: _addReferenceImage,
      ),
      AgentTool(
        name: 'clear_reference_images',
        description: 'Remove every reference image of one kind.',
        inputSchema: schema({'kind': referenceKind}, required: ['kind']),
        mutates: true,
        handler: _clearReferenceImages,
      ),
      AgentTool(
        name: 'set_reference_feature',
        description: 'Turn image-to-image, Vibe Transfer or Precise '
            'Reference on or off without removing the images.',
        inputSchema: schema({
          'feature': {
            'type': 'string',
            'enum': ['i2i', 'vibe', 'precise_reference'],
          },
          'enabled': {'type': 'boolean'},
        }, required: [
          'feature',
          'enabled'
        ]),
        mutates: true,
        handler: _setReferenceFeature,
      ),
      AgentTool(
        name: 'start_generation',
        description: 'Press Generate. "count" sets how many generation tasks '
            '(prompt groups) to run (0 = until stopped; omitted = the '
            'If lock_to_all_combinations is active, passing a conflicting count '
            'is rejected with 409 all_combinations_conflict instead of silently '
            'overriding it. In regular generation each group rolls one '
            'prompt/seed template and dispatches n_samples independent '
            'n_samples=1 requests with consecutive seeds (so total images = '
            'count × n_samples; check effective_n_samples and '
            'expected_image_count in get_status first; null means split-inpaint '
            'first; null means split-inpaint check is still pending or count is '
            'unlimited/oversized). Split-mask Inpaint pins 1 image per tile and '
            'produces 1 composite image per task; Enhance produces 1 per task; '
            'Director Tools bg-removal returns 3 variant images per task. With '
            'wait=true the call returns when the run ends (timeout_sec, default '
            '300) together with its results. Writing results to the local output '
            'folder follows the app\'s Agent control setting '
            '(save_output_to_local, off by default, captured at run start; '
            'changes take effect from the next run). Memory-only runs retain '
            'up to 200 cards on the generation page (lost on app exit or '
            'clearing), stop automatically before exceeding the 200-card limit, '
            'and report retained_count, evicted_count, and '
            'memory_capacity_reached; images remain readable via '
            'get_result_image. Otherwise poll get_status or call '
            'wait_for_generation. This spends the user\'s NovelAI Anlas exactly '
            'like the app\'s button.',
        inputSchema: schema({
          'count': {'type': 'integer', 'minimum': 0},
          'wait': {'type': 'boolean'},
          'timeout_sec': {'type': 'integer', 'minimum': 1},
        }),
        handler: _startGeneration,
      ),
      AgentTool(
        name: 'stop_generation',
        description: 'Stop the running generation (requests already sent '
            'still finish). Waits until stopped unless wait=false.',
        inputSchema: schema({
          'wait': {'type': 'boolean'},
        }),
        handler: _stopGeneration,
      ),
      AgentTool(
        name: 'wait_for_generation',
        description: 'Wait until the current run finishes (timeout_sec, '
            'default 300) and return the results it produced along with '
            'retained_count, evicted_count, and memory_capacity_reached.',
        inputSchema: schema({
          'timeout_sec': {'type': 'integer', 'minimum': 1},
        }),
        handler: _waitForGeneration,
      ),
      AgentTool(
        name: 'list_results',
        description: 'List result cards on the generation page, newest '
            'last: id, status, saved file paths, prompt and parameters. '
            'Use since_id to get only newer results.',
        inputSchema: schema({
          'limit': {'type': 'integer', 'minimum': 1},
          'since_id': {'type': 'integer', 'minimum': 0},
        }),
        handler: _listResults,
      ),
      AgentTool(
        name: 'get_result_image',
        description: 'Return a result image (the latest when id is '
            'omitted). size=preview (default) is a JPEG scaled to max_edge '
            '(default 768); size=full is the original image bytes (from memory '
            'or disk). Results remain available while retained on the '
            'generation page (up to 200 cards, lost on exit/clearing); the '
            'saved file path is included when written to the local output '
            'folder.',
        inputSchema: schema({
          'id': {'type': 'integer', 'minimum': 1},
          'size': {
            'type': 'string',
            'enum': ['preview', 'full'],
          },
          'max_edge': {'type': 'integer', 'minimum': 64},
        }),
        handler: _getResultImage,
      ),
    ];
  }
}
