import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive/hive.dart';
import 'package:nai_casrand/data/models/character_config.dart';
import 'package:nai_casrand/data/models/generation_profile.dart';
import 'package:nai_casrand/data/models/param_config.dart';
import 'package:nai_casrand/data/models/payload_config.dart';
import 'package:nai_casrand/data/models/prompt_config.dart';
import 'package:nai_casrand/data/models/settings.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

class SavedConfigInfo {
  String title;
  DateTime lastModified;

  SavedConfigInfo({
    required this.title,
    required this.lastModified,
  });

  factory SavedConfigInfo.fromJson(Map<String, dynamic> json) {
    final jsonDate = DateTime.tryParse(json['lastModified'] ?? '');
    return SavedConfigInfo(
      title: json['title'] ?? 'Unnamed',
      lastModified: jsonDate ?? DateTime.fromMicrosecondsSinceEpoch(0),
    );
  }

  factory SavedConfigInfo.fromEmpty() {
    return SavedConfigInfo(
      title: 'Unnamed',
      lastModified: DateTime.fromMicrosecondsSinceEpoch(0),
    );
  }

  Map<String, String> toJson() {
    return {
      'title': title,
      'lastModified': lastModified.toIso8601String(),
    };
  }
}

class ConfigValidationException implements FormatException {
  @override
  final String message;

  const ConfigValidationException(this.message);

  @override
  int? get offset => null;

  @override
  dynamic get source => null;

  @override
  String toString() => 'Invalid configuration: $message';
}

class ConfigSaveStaleException implements Exception {
  const ConfigSaveStaleException();
}

class _PendingSaveGuard {
  _PendingSaveGuard({
    required this.isFresh,
    this.recoverySnapshot,
  });

  final bool Function() isFresh;
  final Map<String, dynamic>? Function()? recoverySnapshot;
  bool consumed = false;
}

class ConfigService {
  late PackageInfo packageInfo;
  late Box saveBox;

  late String currentUuid;
  late Map<String, SavedConfigInfo> configIndex;

  Future<void> _operationTail = Future<void>.value();
  Object? _unreportedPersistenceError;
  StackTrace? _unreportedPersistenceStackTrace;
  final Set<String> _damagedConfigUuids = <String>{};

  Set<String> get damagedConfigUuids => Set.unmodifiable(_damagedConfigUuids);

  Future<String> loadDefaultConfig() async {
    return await rootBundle.loadString('assets/json/example.json');
  }

  Future<Map<String, dynamic>> loadSavedConfig() async {
    if (!kIsWeb) {
      final dir = Platform.isMacOS
          ? await getApplicationSupportDirectory()
          : await getApplicationDocumentsDirectory();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      Hive.init(dir.path);
    }
    final box = await Hive.openBox('savedBox');
    return loadSavedConfigFromBox(box);
  }

  /// Initializes the service from an already-open box. This is also the
  /// isolated-Hive seam used to verify restart and recovery behavior.
  Future<Map<String, dynamic>> loadSavedConfigFromBox(Box box) async {
    saveBox = box;
    configIndex = loadConfigIndex();
    _damagedConfigUuids.clear();
    final savedUuidValue = saveBox.get('savedUuid');
    final savedUuid = savedUuidValue is String ? savedUuidValue : null;

    if (savedUuid != null) {
      final current = await _tryDecodeOrRecoverSavedConfig(savedUuid);
      if (current != null) {
        currentUuid = savedUuid;
        return current;
      }
      _damagedConfigUuids.add(savedUuid);
    }

    final fallbacks = configIndex.entries.toList()
      ..sort((a, b) => b.value.lastModified.compareTo(a.value.lastModified));
    for (final entry in fallbacks) {
      if (entry.key == savedUuid) continue;
      final recovered = await _tryDecodeOrRecoverSavedConfig(entry.key);
      if (recovered == null) {
        _damagedConfigUuids.add(entry.key);
        continue;
      }
      currentUuid = entry.key;
      await saveBox.put('savedUuid', entry.key);
      return recovered;
    }

    final legacyJson = saveBox.get('savedConfig');
    if (legacyJson is String) {
      try {
        final decoded = json.decode(legacyJson);
        if (decoded is Map<String, dynamic>) {
          final (migrated, repaired) = _decodeWithBoundedLocalRecovery(decoded);
          if (migrated != null) {
            currentUuid = const Uuid().v4();
            final updated = _copyIndex()
              ..[currentUuid] = SavedConfigInfo.fromEmpty();
            await saveBox.putAll({
              'savedUuid': currentUuid,
              'savedConfig-$currentUuid': json.encode(migrated),
              if (repaired &&
                  !saveBox.containsKey('savedConfigBackup-$currentUuid'))
                'savedConfigBackup-$currentUuid': legacyJson,
              'configIndex': _encodeConfigIndex(updated),
            });
            configIndex = updated;
            await _cleanupLegacyConfig();
            return migrated;
          }
        }
      } catch (_) {
        // The legacy entry remains untouched when migration fails.
      }
    }

    final fallback =
        json.decode(await loadDefaultConfig()) as Map<String, dynamic>;
    validateConfigJson(fallback);
    currentUuid = const Uuid().v4();
    final updated = _copyIndex()
      ..[currentUuid] = SavedConfigInfo(
        title: 'Recovered configuration',
        lastModified: DateTime.now(),
      );
    await saveBox.putAll({
      'savedUuid': currentUuid,
      'savedConfig-$currentUuid': json.encode(fallback),
      'configIndex': _encodeConfigIndex(updated),
    });
    configIndex = updated;
    // Never delete unmigrated legacy 'savedConfig' when falling back to default.

    if (kDebugMode) {
      print('Loaded keys:\n${saveBox.keys.toList().join('\n')}');
      print('Config indexes: ${configIndex.toString()}');
      print('Saved UUID: $savedUuid');
    }

    return fallback;
  }

  Future<Map<String, dynamic>?> _tryDecodeOrRecoverSavedConfig(
    String uuid,
  ) async {
    final stored = saveBox.get('savedConfig-$uuid');
    if (stored is! String) return null;
    try {
      final decoded = json.decode(stored);
      if (decoded is! Map<String, dynamic>) return null;
      final (result, repaired) = _decodeWithBoundedLocalRecovery(decoded);
      if (result == null) return null;
      if (repaired) {
        final writes = <String, dynamic>{
          'savedConfig-$uuid': json.encode(result),
        };
        if (!saveBox.containsKey('savedConfigBackup-$uuid')) {
          writes['savedConfigBackup-$uuid'] = stored;
        }
        await saveBox.putAll(writes);
      }
      return result;
    } catch (_) {
      return null;
    }
  }

  /// Validates strictly first; if local Hive data fails strict checks, tries
  /// bounded local recovery on structurally sound entries and re-validates.
  (Map<String, dynamic>?, bool) _decodeWithBoundedLocalRecovery(
    Map<String, dynamic> decoded,
  ) {
    try {
      validateConfigJson(decoded);
      return (decoded, false);
    } on ConfigValidationException {
      final recovered = _tryRecoverLocalConfig(decoded);
      return (recovered, recovered != null);
    }
  }

  Map<String, dynamic>? _tryRecoverLocalConfig(Map<String, dynamic> decoded) {
    final rawPrompt = decoded['prompt_config'];
    final rawSettings = decoded['settings'];
    if (rawPrompt is! Map<String, dynamic> ||
        rawSettings is! Map<String, dynamic>) {
      return null;
    }
    final rawParam = decoded['param_config'];
    if (rawParam != null && rawParam is! Map<String, dynamic>) return null;
    final rawNegative = decoded['negative_prompt_config'];
    if (rawNegative != null && rawNegative is! Map<String, dynamic>) {
      return null;
    }
    final rawSchemes = decoded['prompt_schemes'];
    if (rawSchemes != null && rawSchemes is! List) return null;
    try {
      PromptConfig.fromJson(rawPrompt);
      Settings.fromJson(rawSettings);
      final recovered = PayloadConfig.fromJson(decoded).toJson();
      validateConfigJson(recovered);
      return recovered;
    } catch (_) {
      return null;
    }
  }

  Future<void> _cleanupLegacyConfig() async {
    await saveBox.delete('savedConfig');
    await saveBox.compact();
  }

  final Object _writeGuardZoneKey = Object();

  Future<void> saveConfig(Map<String, dynamic> jsonData) {
    final targetUuid = currentUuid;
    final snapshot = json.encode(jsonData);
    final pending = Zone.current[_writeGuardZoneKey];
    _PendingSaveGuard? guard;
    if (pending is _PendingSaveGuard && !pending.consumed) {
      pending.consumed = true;
      guard = pending;
    }
    return _enqueue(() async {
      // Let the initiating UI event finish before writing the config.
      await Future<void>.delayed(Duration.zero);
      if (guard != null && !guard.isFresh()) {
        throw const ConfigSaveStaleException();
      }
      final previousRaw =
          guard != null ? saveBox.get('savedConfig-$targetUuid') : null;
      final previousIndex = guard != null ? saveBox.get('configIndex') : null;
      await _saveConfigByUuid(targetUuid, snapshot);
      if (guard != null && !guard.isFresh()) {
        final recovery = guard.recoverySnapshot?.call();
        if (recovery != null) {
          await _saveConfigByUuid(targetUuid, json.encode(recovery));
        } else {
          await _restorePreviousSavedConfig(
            targetUuid,
            previousRaw: previousRaw,
            previousIndex: previousIndex,
          );
        }
        throw const ConfigSaveStaleException();
      }
    });
  }

  Future<void> _restorePreviousSavedConfig(
    String uuid, {
    required dynamic previousRaw,
    required dynamic previousIndex,
  }) async {
    final writes = <String, dynamic>{
      if (previousRaw is String) 'savedConfig-$uuid': previousRaw,
      if (previousIndex is String) 'configIndex': previousIndex,
    };
    if (previousRaw is! String) {
      await saveBox.delete('savedConfig-$uuid');
    }
    if (previousIndex is! String) {
      await saveBox.delete('configIndex');
    }
    if (writes.isNotEmpty) {
      await saveBox.putAll(writes);
    }
    configIndex = loadConfigIndex();
  }

  /// Persists [jsonData] only when [isFresh] still holds across the write
  /// boundary; otherwise rolls back any intermediate write and throws
  /// [ConfigSaveStaleException].
  Future<void> saveConfigIfFresh(
    Map<String, dynamic> jsonData, {
    required bool Function() isFresh,
    Map<String, dynamic>? Function()? recoverySnapshot,
  }) {
    if (!isFresh()) {
      return Future<void>.error(const ConfigSaveStaleException());
    }
    final pending = _PendingSaveGuard(
      isFresh: isFresh,
      recoverySnapshot: recoverySnapshot,
    );
    return runZoned(
      () => saveConfig(jsonData),
      zoneValues: {_writeGuardZoneKey: pending},
    );
  }

  /// Waits until every persistence operation accepted before this call has
  /// finished. The latest write failure is surfaced to exit and other callers.
  Future<void> flush() async {
    await _operationTail;
    final error = _unreportedPersistenceError;
    final stackTrace = _unreportedPersistenceStackTrace;
    _unreportedPersistenceError = null;
    _unreportedPersistenceStackTrace = null;
    if (error != null) Error.throwWithStackTrace(error, stackTrace!);
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final accepted = _operationTail.then((_) => operation());
    _operationTail = accepted.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (error is ConfigSaveStaleException) return;
        _unreportedPersistenceError = error;
        _unreportedPersistenceStackTrace = stackTrace;
      },
    );
    return accepted;
  }

  /// Returns
  ///
  /// {'uuid1': {'title': 'title1', 'lastModified': 'timestamp1'}, 'uuid2': ..., ...}
  Map<String, SavedConfigInfo> loadConfigIndex() {
    final jsonString = saveBox.get('configIndex');
    if (jsonString == null) {
      return {};
    }
    try {
      final jsonData = json.decode(jsonString) as Map<String, dynamic>;
      final validEntries = <String, SavedConfigInfo>{};
      for (final entry in jsonData.entries) {
        try {
          final value = entry.value;
          if (value is! Map<String, dynamic>) continue;
          validEntries[entry.key] = SavedConfigInfo.fromJson(value);
        } catch (_) {
          // A damaged index item must not hide unrelated healthy archives.
          // Keep the original box entry intact for later recovery.
        }
      }
      return validEntries;
    } catch (e) {
      if (kDebugMode) {
        print('Error loading config indexes: $e');
      }
      return {};
    }
  }

  Future<void> saveConfigIndex() async {
    final encodedIndex = _encodeConfigIndex(configIndex);
    return _enqueue(() => saveBox.put('configIndex', encodedIndex));
  }

  String _encodeConfigIndex(Map<String, SavedConfigInfo> index) {
    final encodedIndex = index.map(
      (uuid, savedConfigInfo) => MapEntry(
        uuid,
        savedConfigInfo.toJson(),
      ),
    );
    return json.encode(encodedIndex);
  }

  Map<String, dynamic>? loadConfigByUuid(String uuid) {
    final configJsonString = saveBox.get('savedConfig-$uuid');
    if (configJsonString == null) {
      return null;
    }
    return json.decode(configJsonString);
  }

  /// Makes [uuid] the durable current selection. When [currentConfig] is
  /// supplied, the outgoing configuration and the new selection are committed
  /// together from the caller's perspective.
  /// The proxy belongs to this device, not to a configuration: only the current
  /// entry stores it, so it is needed again after a restart.
  static Map<String, dynamic> _withoutProxy(Map<String, dynamic> jsonData) {
    final settings = jsonData['settings'];
    if (settings is! Map<String, dynamic>) return jsonData;
    return {
      ...jsonData,
      'settings': Map<String, dynamic>.from(settings)..remove('proxy'),
    };
  }

  Future<Map<String, dynamic>> selectConfig(
    String uuid, {
    Map<String, dynamic>? currentConfig,
  }) {
    final outgoingUuid = currentUuid;
    final outgoingSnapshot = currentConfig == null
        ? null
        : json.encode(_withoutProxy(currentConfig));
    final currentSettings = currentConfig?['settings'];
    final deviceProxy = currentSettings is Map<String, dynamic>
        ? currentSettings['proxy']
        : null;
    return _enqueue(() async {
      final selectedJson = saveBox.get('savedConfig-$uuid');
      if (selectedJson is! String) {
        throw StateError('Saved configuration $uuid does not exist.');
      }
      final decoded = json.decode(selectedJson) as Map<String, dynamic>;
      final (recovered, repaired) = _decodeWithBoundedLocalRecovery(decoded);
      if (recovered == null) {
        validateConfigJson(decoded);
      }
      final selected = recovered!;
      final updated = _copyIndex();
      final writes = <String, dynamic>{'savedUuid': uuid};
      if (repaired) {
        writes['savedConfig-$uuid'] = json.encode(selected);
        if (!saveBox.containsKey('savedConfigBackup-$uuid')) {
          writes['savedConfigBackup-$uuid'] = selectedJson;
        }
      }
      final selectedSettings = selected['settings'];
      if (deviceProxy != null && selectedSettings is Map<String, dynamic>) {
        selectedSettings['proxy'] = deviceProxy;
        writes['savedConfig-$uuid'] = json.encode(selected);
      }
      if (outgoingSnapshot != null) {
        writes['savedConfig-$outgoingUuid'] = outgoingSnapshot;
        final outgoingInfo = updated[outgoingUuid];
        if (outgoingInfo != null) {
          updated[outgoingUuid] = SavedConfigInfo(
            title: outgoingInfo.title,
            lastModified: DateTime.now(),
          );
          writes['configIndex'] = _encodeConfigIndex(updated);
        }
      }
      await saveBox.putAll(writes);
      configIndex = updated;
      currentUuid = uuid;
      return selected;
    });
  }

  Future<void> renameConfigByUuid(String uuid, String title) {
    return _enqueue(() async {
      final current = configIndex[uuid];
      if (current == null) return;
      final updated = _copyIndex();
      updated[uuid] = SavedConfigInfo(
        title: title,
        lastModified: current.lastModified,
      );
      await saveBox.put('configIndex', _encodeConfigIndex(updated));
      configIndex = updated;
    });
  }

  Future<void> saveConfigByUuid(
    String uuid,
    Map<String, dynamic> jsonData,
  ) {
    final snapshot = json.encode(jsonData);
    return _enqueue(() => _saveConfigByUuid(uuid, snapshot));
  }

  Future<void> _saveConfigByUuid(String uuid, String encodedConfig) async {
    if (kDebugMode) {
      print('Saving config: $uuid');
    }
    final updated = _copyIndex();
    final previous = updated[uuid] ?? SavedConfigInfo.fromEmpty();
    updated[uuid] = SavedConfigInfo(
      title: previous.title,
      lastModified: DateTime.now(),
    );
    await saveBox.putAll({
      'savedConfig-$uuid': encodedConfig,
      'configIndex': _encodeConfigIndex(updated),
    });
    configIndex = updated;
  }

  Future<String> saveNewConfig(
    Map<String, dynamic> jsonData, {
    required String title,
    bool makeCurrent = false,
  }) {
    final uuid = const Uuid().v4();
    final snapshot =
        json.encode(makeCurrent ? jsonData : _withoutProxy(jsonData));
    return _enqueue(() async {
      final updated = _copyIndex()
        ..[uuid] = SavedConfigInfo(
          title: title,
          lastModified: DateTime.now(),
        );
      await saveBox.putAll({
        'savedConfig-$uuid': snapshot,
        'configIndex': _encodeConfigIndex(updated),
        if (makeCurrent) 'savedUuid': uuid,
      });
      configIndex = updated;
      if (makeCurrent) currentUuid = uuid;
      return uuid;
    });
  }

  Future<String> saveImportedConfig(
    Map<String, dynamic> jsonData, {
    required String title,
    bool makeCurrent = false,
  }) {
    validateConfigJson(jsonData);
    return saveNewConfig(
      jsonData,
      title: title,
      makeCurrent: makeCurrent,
    );
  }

  void validateConfigJson(Map<String, dynamic> jsonData) {
    _validateProfileMap(jsonData, '', requirePromptConfig: true);
    _requireMap(jsonData, 'settings', 'settings');
    final rawSettings = jsonData['settings'];
    if (rawSettings is Map<String, dynamic>) {
      _validateSchedulingFields(rawSettings, 'settings');
    }
    _requireBool(jsonData, 'use_imported_fixed', 'use_imported_fixed');
    if (jsonData.containsKey('prompt_mode')) {
      final mode = jsonData['prompt_mode'];
      if (mode != 'random' && mode != 'fixed') {
        throw const ConfigValidationException(
          'prompt_mode must be random or fixed.',
        );
      }
    }
    _requireMap(jsonData, 'imported_fixed_profile', 'imported_fixed_profile');
    final importedFixed = jsonData['imported_fixed_profile'];
    if (importedFixed is Map<String, dynamic>) {
      _validateProfileMap(
        importedFixed,
        'imported_fixed_profile',
        requirePromptConfig: false,
      );
    }
    _requireMap(jsonData, 'fixed_profile', 'fixed_profile');
    final compatFixed = jsonData['fixed_profile'];
    if (compatFixed is Map<String, dynamic>) {
      _validateProfileMap(
        compatFixed,
        'fixed_profile',
        requirePromptConfig: false,
      );
    }
    _requireMap(jsonData, 'i2i_request_size', 'i2i_request_size');
    _requireList(jsonData, 'prompt_schemes', 'prompt_schemes');
    _validatePromptSchemes(jsonData);
    try {
      PayloadConfig.fromJson(jsonData);
    } catch (error) {
      throw ConfigValidationException(error.toString());
    }
  }

  static String _joinPath(String prefix, String key) =>
      prefix.isEmpty ? key : '$prefix/$key';

  void _requireMap(
    Map<String, dynamic> obj,
    String key,
    String path, {
    bool required = false,
  }) {
    if (!required && !obj.containsKey(key)) return;
    if (obj[key] is! Map<String, dynamic>) {
      throw ConfigValidationException('$path must be an object.');
    }
  }

  void _requireList(Map<String, dynamic> obj, String key, String path) {
    if (!obj.containsKey(key)) return;
    if (obj[key] is! List<dynamic>) {
      throw ConfigValidationException('$path must be a list.');
    }
  }

  void _requireBool(Map<String, dynamic> obj, String key, String path) {
    if (!obj.containsKey(key)) return;
    if (obj[key] is! bool) {
      throw ConfigValidationException('$path must be a boolean.');
    }
  }

  void _requireNonNegativeInt(
    Map<String, dynamic> obj,
    String key,
    String path,
  ) {
    if (!obj.containsKey(key)) return;
    final value = obj[key];
    if (value is! int || value < 0) {
      throw ConfigValidationException(
        '$path must be a non-negative integer.',
      );
    }
  }

  void _validateSchedulingFields(Map<String, dynamic> obj, String prefix) {
    _requireNonNegativeInt(
      obj,
      'generation_count',
      _joinPath(prefix, 'generation_count'),
    );
    _requireNonNegativeInt(
      obj,
      'generation_interval',
      _joinPath(prefix, 'generation_interval'),
    );
    _requireBool(
      obj,
      'lock_to_all_combinations',
      _joinPath(prefix, 'lock_to_all_combinations'),
    );
  }

  void _validateProfileMap(
    Map<String, dynamic> obj,
    String prefix, {
    required bool requirePromptConfig,
  }) {
    _requireMap(
      obj,
      'prompt_config',
      _joinPath(prefix, 'prompt_config'),
      required: requirePromptConfig,
    );
    _requireMap(
      obj,
      'negative_prompt_config',
      _joinPath(prefix, 'negative_prompt_config'),
    );
    final paramPath = _joinPath(prefix, 'param_config');
    _requireMap(obj, 'param_config', paramPath);
    final rawParam = obj['param_config'];
    if (rawParam is Map<String, dynamic>) {
      _validateParamConfigMap(rawParam, paramPath);
    }
    final charPath = _joinPath(prefix, 'character_config');
    _requireList(obj, 'character_config', charPath);
    final chars = obj['character_config'];
    if (chars is List<dynamic>) {
      for (final (i, item) in chars.indexed) {
        if (item is! Map<String, dynamic>) {
          throw ConfigValidationException('$charPath/$i must be an object.');
        }
        try {
          CharacterConfig.fromJson(item);
        } catch (error) {
          throw ConfigValidationException('$charPath/$i: $error');
        }
      }
    }
    final savedPath = _joinPath(prefix, 'saved_config');
    _requireList(obj, 'saved_config', savedPath);
    final saved = obj['saved_config'];
    if (saved is List<dynamic>) {
      for (final (i, item) in saved.indexed) {
        if (item is! Map<String, dynamic>) {
          throw ConfigValidationException('$savedPath/$i must be an object.');
        }
        try {
          PromptConfig.fromJson(item);
        } catch (error) {
          throw ConfigValidationException('$savedPath/$i: $error');
        }
      }
    }
    _validateSchedulingFields(obj, prefix);
    if (obj.containsKey('prompt_config') ||
        obj.containsKey('negative_prompt_config') ||
        obj.containsKey('param_config')) {
      try {
        GenerationProfile.fromJson(obj);
      } catch (error) {
        throw ConfigValidationException(
          prefix.isEmpty ? '$error' : '$prefix: $error',
        );
      }
    }
  }

  void _validateParamConfigMap(Map<String, dynamic> obj, String path) {
    if (!obj.containsKey('n_samples')) return;
    final value = obj['n_samples'];
    if (value is! int ||
        value < ParamConfig.minNSamples ||
        value > ParamConfig.maxNSamples) {
      throw ConfigValidationException(
        '$path/n_samples must be an integer between '
        '${ParamConfig.minNSamples} and ${ParamConfig.maxNSamples}.',
      );
    }
  }

  void _validatePromptSchemes(Map<String, dynamic> jsonData) {
    final schemes = jsonData['prompt_schemes'];
    if (schemes is! List<dynamic>) return;
    if (schemes.isEmpty) {
      throw const ConfigValidationException(
        'prompt_schemes must not be empty.',
      );
    }
    final currentIndex = jsonData.containsKey('current_prompt_scheme')
        ? jsonData['current_prompt_scheme']
        : 0;
    if (currentIndex is! int ||
        currentIndex < 0 ||
        currentIndex >= schemes.length) {
      throw const ConfigValidationException(
        'current_prompt_scheme must be an index into prompt_schemes.',
      );
    }
    final seenNames = <String>{};
    const conflictingCurrentKeys = {
      'prompt_config',
      'negative_prompt_config',
      'character_config',
      'saved_config',
      'param_config',
      'generation_count',
      'generation_interval',
      'lock_to_all_combinations',
    };
    for (final (index, scheme) in schemes.indexed) {
      if (scheme is! Map<String, dynamic>) {
        throw ConfigValidationException(
          'prompt_schemes/$index must be an object.',
        );
      }
      final rawName = scheme['name'];
      if (rawName is! String || rawName.trim().isEmpty) {
        throw ConfigValidationException(
          'prompt_schemes/$index/name must be a non-empty string.',
        );
      }
      final trimmedName = rawName.trim();
      if (!seenNames.add(trimmedName)) {
        throw ConfigValidationException(
          'Duplicate prompt scheme name: $trimmedName.',
        );
      }
      if (scheme.containsKey('mode')) {
        final mode = scheme['mode'];
        if (mode != 'random' && mode != 'fixed') {
          throw ConfigValidationException(
            'prompt_schemes/$index/mode must be random or fixed.',
          );
        }
      }
      if (scheme.containsKey('fixed_profile')) {
        _requireMap(
          scheme,
          'fixed_profile',
          'prompt_schemes/$index/fixed_profile',
        );
        _validateProfileMap(
          scheme['fixed_profile'] as Map<String, dynamic>,
          'prompt_schemes/$index/fixed_profile',
          requirePromptConfig: false,
        );
      }
      if (index == currentIndex) {
        for (final key in conflictingCurrentKeys) {
          if (scheme.containsKey(key)) {
            throw ConfigValidationException(
              'prompt_schemes/$index must not duplicate top-level $key.',
            );
          }
        }
      } else {
        _validateProfileMap(
          scheme,
          'prompt_schemes/$index',
          requirePromptConfig: true,
        );
      }
    }
  }

  Future<void> deleteConfigByUuid(String uuid) {
    return _enqueue(() async {
      if (uuid == currentUuid || !configIndex.containsKey(uuid)) return;
      final previousEntity = saveBox.get('savedConfig-$uuid');
      final previousIndex = configIndex;
      final updated = _copyIndex()..remove(uuid);
      try {
        await saveBox.put('configIndex', _encodeConfigIndex(updated));
        await saveBox.delete('savedConfig-$uuid');
        configIndex = updated;
      } catch (_) {
        await saveBox.put('configIndex', _encodeConfigIndex(previousIndex));
        if (previousEntity != null) {
          await saveBox.put('savedConfig-$uuid', previousEntity);
        }
        rethrow;
      }
    });
  }

  Map<String, SavedConfigInfo> _copyIndex() {
    return configIndex.map(
      (uuid, info) => MapEntry(
        uuid,
        SavedConfigInfo(title: info.title, lastModified: info.lastModified),
      ),
    );
  }
}
