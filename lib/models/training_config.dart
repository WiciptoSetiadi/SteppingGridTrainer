/// PR-02: Manual training pace and repetition configuration.
///
/// Repetition semantics (approved architecture decision):
/// - For sequential patterns, 1 repetition = 1 complete execution of the
///   selected layout's pattern (`totalTargets = patternTargetCount * repetitions`).
/// - For reactive exercises (`Acak Reaksi`), each round consists of returning
///   to the home tile followed by 1 random target event (`totalTargets = repetitions`).
///
/// NOTE: Default bounds below reflect existing software/hardware compatibility
/// limits from `backend/app/core/config.py`, NOT clinically validated prescriptions.
class ManualTrainingConfig {
  static const int compatMinTempoMs = 600;
  static const int compatMaxTempoMs = 5000;
  static const int compatMinTimeoutMs = 2000;
  static const int compatMaxTimeoutMs = 30000;
  static const int compatMinRepetitions = 1;
  static const int compatMaxRepetitions = 20;

  final int layoutId;
  final int modeId;
  final String modeName;
  final int patternTargetCount;
  final int targetTempoMs;
  final int stepTimeoutMs;
  final int repetitions;

  const ManualTrainingConfig({
    required this.layoutId,
    required this.modeId,
    required this.modeName,
    required this.patternTargetCount,
    this.targetTempoMs = 1500,
    this.stepTimeoutMs = 10000,
    this.repetitions = 5,
  });

  bool get isReactive => modeName == 'Acak Reaksi' || modeId == 2;

  int get totalTargets =>
      isReactive ? repetitions : patternTargetCount * repetitions;

  String? validate() {
    if (patternTargetCount <= 0) {
      return 'Jumlah target pola tidak valid.';
    }
    if (repetitions < compatMinRepetitions || repetitions > compatMaxRepetitions) {
      return 'Repetisi harus di antara $compatMinRepetitions dan $compatMaxRepetitions.';
    }
    if (targetTempoMs < compatMinTempoMs || targetTempoMs > compatMaxTempoMs) {
      return 'Tempo harus di antara $compatMinTempoMs ms dan $compatMaxTempoMs ms.';
    }
    if (stepTimeoutMs < compatMinTimeoutMs || stepTimeoutMs > compatMaxTimeoutMs) {
      return 'Timeout langkah harus di antara $compatMinTimeoutMs ms dan $compatMaxTimeoutMs ms.';
    }
    return null;
  }

  Map<String, dynamic> toModeParameters() => {
        'repetitions': repetitions,
        'pattern_target_count': patternTargetCount,
        'is_manual_override': true,
        'reactive_round_includes_home': isReactive,
      };

  Map<String, dynamic> toSessionConfigPayload({required int sessionId}) => {
        'session_id': sessionId,
        'layout_id': layoutId,
        'target_tempo_ms': targetTempoMs,
        'step_timeout_ms': stepTimeoutMs,
        'total_targets': totalTargets,
        'mode_parameters': toModeParameters(),
      };

  ManualTrainingConfig copyWith({
    int? layoutId,
    int? modeId,
    String? modeName,
    int? patternTargetCount,
    int? targetTempoMs,
    int? stepTimeoutMs,
    int? repetitions,
  }) {
    return ManualTrainingConfig(
      layoutId: layoutId ?? this.layoutId,
      modeId: modeId ?? this.modeId,
      modeName: modeName ?? this.modeName,
      patternTargetCount: patternTargetCount ?? this.patternTargetCount,
      targetTempoMs: targetTempoMs ?? this.targetTempoMs,
      stepTimeoutMs: stepTimeoutMs ?? this.stepTimeoutMs,
      repetitions: repetitions ?? this.repetitions,
    );
  }
}
