import 'package:flutter/foundation.dart';
import 'package:flutter_command/flutter_command.dart';
import 'package:nai_casrand/data/models/info_card_content.dart';

class GenerationCardProgress {
  const GenerationCardProgress({
    required this.taskNumber,
    required this.totalTaskCount,
    this.sampleIndex,
    this.sampleCount,
  });

  final int taskNumber;
  final int? totalTaskCount;
  final int? sampleIndex;
  final int? sampleCount;
}

class GenerationCardWaiting {
  const GenerationCardWaiting({required this.retryAt, required this.message});
  final DateTime retryAt;
  final String message;
}

enum GenerationOutcomePhase { unknown, receiving, disconnected }

class GenerationCardOutcomeUnknown {
  const GenerationCardOutcomeUnknown(
      {this.message,
      this.phase = GenerationOutcomePhase.unknown,
      this.onRetry,
      this.onDismiss});
  final String? message;
  final GenerationOutcomePhase phase;
  final VoidCallback? onRetry;
  final VoidCallback? onDismiss;
}

class CommandStatus extends ChangeNotifier {
  List<Command<void, InfoCardContent>> commandList = [];
  DateTime generationTimestamp = DateTime.now();

  int currentGenerationCount = 0;

  final Map<Command<void, InfoCardContent>, GenerationCardProgress>
      _generationCardProgress = {};

  final Map<Command<void, InfoCardContent>, Command<void, InfoCardContent>>
      _attempts = {};
  final Map<Command<void, InfoCardContent>, GenerationCardWaiting> _waiting =
      {};
  final Map<Command<void, InfoCardContent>, GenerationCardOutcomeUnknown>
      _unknown = {};
  final Set<Command<void, InfoCardContent>> _queued = {};

  /// The historical command is the stable card identity. A retry command only
  /// supplies live execution state; replacing the card loses scroll identity.
  void bindAttempt(Command<void, InfoCardContent> card,
      Command<void, InfoCardContent> attempt) {
    unbindAttempt(card);
    _queued.remove(card);
    _attempts[card] = attempt;
    attempt.isExecuting.addListener(notifyListeners);
    attempt.addListener(notifyListeners);
    clearState(card);
  }

  void unbindAttempt(Command<void, InfoCardContent> card) {
    final old = _attempts.remove(card);
    if (old == null) return;
    old.isExecuting.removeListener(notifyListeners);
    old.removeListener(notifyListeners);
    notifyListeners();
  }

  bool isQueued(Command<void, InfoCardContent> card) => _queued.contains(card);

  void setQueued(Command<void, InfoCardContent> card) {
    if (_queued.add(card)) {
      notifyListeners();
    }
  }

  void clearQueued(Command<void, InfoCardContent> card) {
    if (_queued.remove(card)) {
      notifyListeners();
    }
  }

  bool isExecuting(Command<void, InfoCardContent> card) =>
      !_queued.contains(card) &&
      !_waiting.containsKey(card) &&
      !_unknown.containsKey(card) &&
      (_attempts[card] ?? card).isExecuting.value;

  String? tokenLabelFor(Command<void, InfoCardContent> card) =>
      _attempts[card]?.value.tokenLabel ?? card.value.tokenLabel;

  GenerationCardWaiting? waitingFor(Command<void, InfoCardContent> card) =>
      _waiting[card];
  GenerationCardOutcomeUnknown? outcomeUnknownFor(
          Command<void, InfoCardContent> card) =>
      _unknown[card];

  void setWaiting(
    Command<void, InfoCardContent> card, {
    required DateTime retryAt,
    required String message,
  }) {
    _unknown.remove(card);
    _waiting[card] = GenerationCardWaiting(retryAt: retryAt, message: message);
    notifyListeners();
  }

  void setOutcomeUnknown(Command<void, InfoCardContent> card,
      {String? message,
      GenerationOutcomePhase phase = GenerationOutcomePhase.unknown,
      VoidCallback? onRetry,
      VoidCallback? onDismiss}) {
    _waiting.remove(card);
    _unknown[card] = GenerationCardOutcomeUnknown(
        message: message, phase: phase, onRetry: onRetry, onDismiss: onDismiss);
    notifyListeners();
  }

  void clearState(Command<void, InfoCardContent> card) {
    _waiting.remove(card);
    _unknown.remove(card)?.onDismiss?.call();
    notifyListeners();
  }

  GenerationCardProgress? progressFor(
    Command<void, InfoCardContent> command,
  ) =>
      _generationCardProgress[command];

  String requestingLabel(
    Command<void, InfoCardContent> command, {
    required int configuredTotal,
  }) {
    final progress = progressFor(command);
    final current = progress?.taskNumber ?? currentGenerationCount;
    final total = progress?.totalTaskCount ??
        (configuredTotal != 0 && progress == null ? configuredTotal : null);
    final sampleCount = progress?.sampleCount;
    final sampleIndex = progress?.sampleIndex;
    if (sampleCount != null && sampleCount > 1 && sampleIndex != null) {
      return 'Requesting $current/${total ?? '∞'} '
          '(${sampleIndex + 1}/$sampleCount) ...';
    }
    return 'Requesting $current/${total ?? '∞'} ...';
  }

  String queuedLabel(
    Command<void, InfoCardContent> command, {
    required int configuredTotal,
  }) {
    final progress = progressFor(command);
    final current = progress?.taskNumber ?? currentGenerationCount;
    final total = progress?.totalTaskCount ??
        (configuredTotal != 0 && progress == null ? configuredTotal : null);
    final sampleCount = progress?.sampleCount;
    final sampleIndex = progress?.sampleIndex;
    if (sampleCount != null && sampleCount > 1 && sampleIndex != null) {
      return 'Queued $current/${total ?? '∞'} '
          '(${sampleIndex + 1}/$sampleCount) ...';
    }
    return 'Queued $current/${total ?? '∞'} ...';
  }

  void setProgress(
    Command<void, InfoCardContent> command, {
    required int taskNumber,
    required int? totalTaskCount,
    int? sampleIndex,
    int? sampleCount,
  }) {
    _generationCardProgress[command] = GenerationCardProgress(
      taskNumber: taskNumber,
      totalTaskCount: totalTaskCount,
      sampleIndex: sampleIndex,
      sampleCount: sampleCount,
    );
  }

  void removeProgress(Command<void, InfoCardContent> command) {
    _generationCardProgress.remove(command);
    _queued.remove(command);
    unbindAttempt(command);
    clearState(command);
  }

  @override
  void dispose() {
    for (final attempt in _attempts.values) {
      attempt.isExecuting.removeListener(notifyListeners);
      attempt.removeListener(notifyListeners);
    }
    _attempts.clear();
    _queued.clear();
    _waiting.clear();
    for (final state in _unknown.values.toList()) {
      state.onDismiss?.call();
    }
    _unknown.clear();
    _generationCardProgress.clear();
    super.dispose();
  }

  ValueNotifier<bool> isGenerationActive = ValueNotifier(false);
  ValueNotifier<bool> isStopping = ValueNotifier(false);
  ValueNotifier<bool> isWaitingForNextGeneration = ValueNotifier(false);
  ValueNotifier<bool> isMutatingConfig = ValueNotifier(false);
  int _configMutationDepth = 0;

  void beginConfigMutation() {
    _configMutationDepth++;
    if (!isMutatingConfig.value) {
      isMutatingConfig.value = true;
    }
  }

  void endConfigMutation() {
    if (_configMutationDepth > 0) {
      _configMutationDepth--;
    }
    final active = _configMutationDepth > 0;
    if (isMutatingConfig.value != active) {
      isMutatingConfig.value = active;
    }
  }
}
