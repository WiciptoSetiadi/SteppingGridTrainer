import 'package:flutter_test/flutter_test.dart';
import 'package:stepping_grid_trainer/models/ai_prediction.dart';
import 'package:stepping_grid_trainer/models/training_config.dart';

void main() {
  group('ManualTrainingConfig (PR-02)', () {
    test('sequential totalTargets = patternTargetCount * repetitions', () {
      const cfg = ManualTrainingConfig(
        layoutId: 1,
        modeId: 1,
        modeName: 'Sekuensial',
        patternTargetCount: 4,
        targetTempoMs: 1500,
        stepTimeoutMs: 10000,
        repetitions: 5,
      );
      expect(cfg.isReactive, isFalse);
      expect(cfg.totalTargets, 20);
      expect(cfg.validate(), isNull);
      final payload = cfg.toSessionConfigPayload(sessionId: 42);
      expect(payload['total_targets'], 20);
      expect(payload['mode_parameters']['repetitions'], 5);
      expect(payload['mode_parameters']['is_manual_override'], isTrue);
    });

    test('reactive rounds map directly to repetitions', () {
      const cfg = ManualTrainingConfig(
        layoutId: 3,
        modeId: 2,
        modeName: 'Acak Reaksi',
        patternTargetCount: 6,
        targetTempoMs: 1200,
        stepTimeoutMs: 8000,
        repetitions: 7,
      );
      expect(cfg.isReactive, isTrue);
      expect(cfg.totalTargets, 7);
      expect(cfg.validate(), isNull);
      expect(cfg.toModeParameters()['reactive_round_includes_home'], isTrue);
    });

    test('validates tempo, timeout, and repetition bounds', () {
      const badTempo = ManualTrainingConfig(
        layoutId: 1,
        modeId: 1,
        modeName: 'Sekuensial',
        patternTargetCount: 4,
        targetTempoMs: 300,
        repetitions: 3,
      );
      expect(badTempo.validate(), isNotNull);

      const badTimeout = ManualTrainingConfig(
        layoutId: 1,
        modeId: 1,
        modeName: 'Sekuensial',
        patternTargetCount: 4,
        stepTimeoutMs: 500,
        repetitions: 3,
      );
      expect(badTimeout.validate(), isNotNull);

      const badReps = ManualTrainingConfig(
        layoutId: 1,
        modeId: 1,
        modeName: 'Sekuensial',
        patternTargetCount: 4,
        repetitions: 0,
      );
      expect(badReps.validate(), isNotNull);
    });
  });

  group('AiPrediction unit (KI-13)', () {
    test('defaults predictionUnit to sessions', () {
      final pred = AiPrediction.fromJson({
        'prediction_id': 1,
        'session_id': 10,
        'predicted_value': 2.0,
        'confidence_score': 0.496,
      });
      expect(pred.predictionUnit, 'sessions');
      expect(pred.predictedValue, 2.0);
    });
  });
}
