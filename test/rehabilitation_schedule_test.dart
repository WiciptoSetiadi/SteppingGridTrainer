import 'package:flutter_test/flutter_test.dart';
import 'package:stepping_grid_trainer/models/rehabilitation_schedule.dart';

void main() {
  group('RehabilitationSchedule & ProgressSummary (PR-03)', () {
    test('marks past scheduled item as missed relative to local today', () {
      final yesterday = DateTime(2026, 12, 30);
      final today = DateTime(2026, 12, 31);
      final tomorrow = DateTime(2027, 1, 1);

      final items = [
        ScheduledTraining(
          scheduleId: 1,
          programId: 1,
          userId: 1,
          scheduledDate: yesterday,
          layoutId: 1,
          modeId: 1,
          plannedTempoMs: 1500,
          plannedRepetitions: 3,
          plannedTotalTargets: 12,
          status: ScheduledTraining.statusCompleted,
          actualSessionId: 101,
        ),
        ScheduledTraining(
          scheduleId: 2,
          programId: 1,
          userId: 1,
          scheduledDate: yesterday,
          layoutId: 1,
          modeId: 1,
          plannedTempoMs: 1500,
          plannedRepetitions: 3,
          plannedTotalTargets: 12,
        ),
        ScheduledTraining(
          scheduleId: 3,
          programId: 1,
          userId: 1,
          scheduledDate: tomorrow,
          layoutId: 2,
          modeId: 1,
          plannedTempoMs: 1600,
          plannedRepetitions: 2,
          plannedTotalTargets: 12,
        ),
        ScheduledTraining(
          scheduleId: 4,
          programId: 1,
          userId: 1,
          scheduledDate: today,
          layoutId: 1,
          modeId: 1,
          plannedTempoMs: 1500,
          plannedRepetitions: 2,
          plannedTotalTargets: 8,
          status: ScheduledTraining.statusCancelled,
        ),
      ];

      expect(items[1].effectiveStatus(today), ScheduledTraining.statusMissed);
      expect(items[2].effectiveStatus(today), ScheduledTraining.statusScheduled);

      final summary = ProgramProgressSummary.compute(items, today);
      expect(summary.totalPlanned, 4);
      expect(summary.completedCount, 1);
      expect(summary.missedCount, 1);
      expect(summary.upcomingCount, 1);
      expect(summary.cancelledCount, 1);
      // 1 completed out of 3 non-cancelled planned sessions
      expect(summary.completionRatio, closeTo(1 / 3, 0.001));
    });
  });
}
