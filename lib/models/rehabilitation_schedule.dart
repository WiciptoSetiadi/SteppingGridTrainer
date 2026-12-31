/// PR-03: Rehabilitation Program and Daily Scheduled Training models.
///
/// NOTE: Planned schedules are stored separately from actual `training_session`
/// and `session_result` records. No medical prescription is auto-generated.
class RehabilitationProgram {
  final int programId;
  final int userId;
  final String title;
  final String? description;
  final DateTime startDate;
  final DateTime endDate;
  final String timezone;
  final String status; // 'active' | 'completed' | 'cancelled'
  final DateTime createdAt;

  const RehabilitationProgram({
    required this.programId,
    required this.userId,
    required this.title,
    this.description,
    required this.startDate,
    required this.endDate,
    this.timezone = 'Asia/Jakarta',
    this.status = 'active',
    required this.createdAt,
  });

  factory RehabilitationProgram.fromJson(Map<String, dynamic> json) {
    return RehabilitationProgram(
      programId: json['program_id'] as int,
      userId: json['user_id'] as int,
      title: json['title'] as String? ?? 'Program Latihan',
      description: json['description'] as String?,
      startDate: DateTime.parse(json['start_date'] as String),
      endDate: DateTime.parse(json['end_date'] as String),
      timezone: json['timezone'] as String? ?? 'Asia/Jakarta',
      status: json['status'] as String? ?? 'active',
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'] as String)
          : DateTime.now().toUtc(),
    );
  }
}

class ScheduledTraining {
  static const String statusScheduled = 'scheduled';
  static const String statusInProgress = 'in_progress';
  static const String statusCompleted = 'completed';
  static const String statusMissed = 'missed';
  static const String statusCancelled = 'cancelled';

  final int scheduleId;
  final int programId;
  final int userId;
  final DateTime scheduledDate; // calendar date in `timezone`
  final String timezone;
  final int layoutId;
  final int modeId;
  final int plannedTempoMs;
  final int plannedStepTimeoutMs;
  final int plannedRepetitions;
  final int plannedTotalTargets;
  final String status;
  final int? actualSessionId;
  final DateTime? rescheduledFromDate;
  final int rescheduleCount;
  final String? notes;

  const ScheduledTraining({
    required this.scheduleId,
    required this.programId,
    required this.userId,
    required this.scheduledDate,
    this.timezone = 'Asia/Jakarta',
    required this.layoutId,
    required this.modeId,
    required this.plannedTempoMs,
    this.plannedStepTimeoutMs = 10000,
    required this.plannedRepetitions,
    required this.plannedTotalTargets,
    this.status = statusScheduled,
    this.actualSessionId,
    this.rescheduledFromDate,
    this.rescheduleCount = 0,
    this.notes,
  });

  bool isMissedRelativeTo(DateTime localToday) {
    final today = DateTime(localToday.year, localToday.month, localToday.day);
    final sched = DateTime(scheduledDate.year, scheduledDate.month, scheduledDate.day);
    return status == statusScheduled && sched.isBefore(today);
  }

  String effectiveStatus(DateTime localToday) =>
      isMissedRelativeTo(localToday) ? statusMissed : status;

  ScheduledTraining copyWith({
    DateTime? scheduledDate,
    String? status,
    int? actualSessionId,
    DateTime? rescheduledFromDate,
    int? rescheduleCount,
    String? notes,
  }) {
    return ScheduledTraining(
      scheduleId: scheduleId,
      programId: programId,
      userId: userId,
      scheduledDate: scheduledDate ?? this.scheduledDate,
      timezone: timezone,
      layoutId: layoutId,
      modeId: modeId,
      plannedTempoMs: plannedTempoMs,
      plannedStepTimeoutMs: plannedStepTimeoutMs,
      plannedRepetitions: plannedRepetitions,
      plannedTotalTargets: plannedTotalTargets,
      status: status ?? this.status,
      actualSessionId: actualSessionId ?? this.actualSessionId,
      rescheduledFromDate: rescheduledFromDate ?? this.rescheduledFromDate,
      rescheduleCount: rescheduleCount ?? this.rescheduleCount,
      notes: notes ?? this.notes,
    );
  }

  factory ScheduledTraining.fromJson(Map<String, dynamic> json) {
    return ScheduledTraining(
      scheduleId: json['schedule_id'] as int,
      programId: json['program_id'] as int,
      userId: json['user_id'] as int,
      scheduledDate: DateTime.parse(json['scheduled_date'] as String),
      timezone: json['timezone'] as String? ?? 'Asia/Jakarta',
      layoutId: json['layout_id'] as int,
      modeId: json['mode_id'] as int,
      plannedTempoMs: json['planned_tempo_ms'] as int,
      plannedStepTimeoutMs: json['planned_step_timeout_ms'] as int? ?? 10000,
      plannedRepetitions: json['planned_repetitions'] as int? ?? 1,
      plannedTotalTargets: json['planned_total_targets'] as int,
      status: json['status'] as String? ?? statusScheduled,
      actualSessionId: json['actual_session_id'] as int?,
      rescheduledFromDate: json['rescheduled_from_date'] != null
          ? DateTime.parse(json['rescheduled_from_date'] as String)
          : null,
      rescheduleCount: json['reschedule_count'] as int? ?? 0,
      notes: json['notes'] as String?,
    );
  }
}

class ProgramProgressSummary {
  final int totalPlanned;
  final int completedCount;
  final int missedCount;
  final int upcomingCount;
  final int cancelledCount;

  const ProgramProgressSummary({
    required this.totalPlanned,
    required this.completedCount,
    required this.missedCount,
    required this.upcomingCount,
    required this.cancelledCount,
  });

  double get completionRatio {
    final activeTotal = totalPlanned - cancelledCount;
    if (activeTotal <= 0) return 0.0;
    return (completedCount / activeTotal).clamp(0.0, 1.0);
  }

  static ProgramProgressSummary compute(
    List<ScheduledTraining> items,
    DateTime localToday,
  ) {
    int completed = 0;
    int missed = 0;
    int upcoming = 0;
    int cancelled = 0;

    for (final item in items) {
      final eff = item.effectiveStatus(localToday);
      if (eff == ScheduledTraining.statusCompleted) {
        completed++;
      } else if (eff == ScheduledTraining.statusMissed) {
        missed++;
      } else if (eff == ScheduledTraining.statusCancelled) {
        cancelled++;
      } else {
        upcoming++;
      }
    }

    return ProgramProgressSummary(
      totalPlanned: items.length,
      completedCount: completed,
      missedCount: missed,
      upcomingCount: upcoming,
      cancelledCount: cancelled,
    );
  }
}
