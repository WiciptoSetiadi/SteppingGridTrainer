import 'package:flutter/material.dart';
import '../models/rehabilitation_schedule.dart';
import '../theme/app_palette.dart';

/// PR-03: Layar Jadwal Program Rehabilitasi Harian (ramah lansia).
/// Menampilkan rencana latihan terpisah dari riwayat sesi aktual.
class SchedulePage extends StatelessWidget {
  final Widget? header;
  final RehabilitationProgram? activeProgram;
  final List<ScheduledTraining> scheduledItems;
  final DateTime localToday;
  final bool isDemoInMemory;
  final ValueChanged<ScheduledTraining>? onStartScheduled;
  final ValueChanged<ScheduledTraining>? onReschedule;
  final VoidCallback? onCreateProgram;
  final VoidCallback? onAddActivity;

  const SchedulePage({
    super.key,
    this.header,
    this.activeProgram,
    required this.scheduledItems,
    required this.localToday,
    this.isDemoInMemory = true,
    this.onStartScheduled,
    this.onReschedule,
    this.onCreateProgram,
    this.onAddActivity,
  });

  String _formatDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  (String label, IconData icon, Color bg, Color fg) _statusBadge(
    String effectiveStatus,
    AppPalette palette,
  ) {
    switch (effectiveStatus) {
      case ScheduledTraining.statusCompleted:
        return ('Selesai', Icons.check_circle_rounded, palette.softGreen, palette.primary);
      case ScheduledTraining.statusInProgress:
        return ('Berlangsung', Icons.play_circle_rounded, palette.infoBg, palette.infoFg);
      case ScheduledTraining.statusMissed:
        return ('Terlewat', Icons.warning_amber_rounded, palette.errorBg, palette.errorFg);
      case ScheduledTraining.statusCancelled:
        return ('Dibatalkan', Icons.cancel_rounded, palette.neutralBg, palette.neutralFg);
      default:
        return ('Terjadwal', Icons.event_rounded, palette.warningBg, palette.warningFg);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final summary = ProgramProgressSummary.compute(scheduledItems, localToday);
    final sorted = List<ScheduledTraining>.from(scheduledItems)
      ..sort((a, b) => a.scheduledDate.compareTo(b.scheduledDate));
    final progressPct = (summary.completionRatio * 100).round();

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 28),
      children: [
        if (header != null) ...[
          header!,
          const SizedBox(height: 20),
        ],
        Text(
          'Jadwal Rehabilitasi',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: palette.textPrimary),
        ),
        const SizedBox(height: 6),
        Text(
          'Mengatur dan memantau rencana latihan harian (bukan resep medis otomatis).',
          style: TextStyle(fontSize: 14, color: palette.textMuted),
        ),
        if (isDemoInMemory) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: palette.warningBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.warningBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 18, color: palette.warningFg),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Mode demo lokal — perubahan jadwal belum tersimpan ke cloud setelah aplikasi ditutup.',
                    style: TextStyle(fontSize: 12, color: palette.warningFg, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        if (activeProgram == null)
          Material(
            color: palette.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: palette.border, width: palette.isHighContrast ? 1.5 : 1),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Belum ada program latihan',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: palette.textPrimary),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Buat program latihan harian secara manual bersama fisioterapis atau pendamping.',
                    style: TextStyle(fontSize: 14, color: palette.textMuted),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.primary,
                      foregroundColor: palette.onPrimary,
                      minimumSize: const Size(160, 48),
                    ),
                    onPressed: onCreateProgram,
                    icon: const Icon(Icons.add),
                    label: const Text('Buat Program Latihan'),
                  ),
                ],
              ),
            ),
          )
        else ...[
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: palette.heroSurface,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        activeProgram!.title,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: palette.onHero,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.white12,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$progressPct%',
                        style: TextStyle(
                          color: palette.heroAccent,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '${_formatDate(activeProgram!.startDate)} – ${_formatDate(activeProgram!.endDate)} (${activeProgram!.timezone})',
                  style: TextStyle(fontSize: 13, color: palette.heroAccent),
                ),
                const SizedBox(height: 14),
                Semantics(
                  label: 'Progres program $progressPct persen',
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: summary.completionRatio,
                      minHeight: 10,
                      backgroundColor: Colors.white24,
                      color: palette.heroAccent,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Selesai: ${summary.completedCount} · Terjadwal: ${summary.upcomingCount} · Terlewat: ${summary.missedCount}',
                  style: TextStyle(fontSize: 13, color: palette.onHero),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              Text(
                'Daftar Latihan Harian',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: palette.textPrimary),
              ),
              if (onAddActivity != null)
                OutlinedButton.icon(
                  onPressed: onAddActivity,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    foregroundColor: palette.primary,
                    side: BorderSide(color: palette.primary, width: palette.isHighContrast ? 1.5 : 1),
                  ),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Tambah Latihan'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (sorted.isEmpty)
            Material(
              color: palette.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: palette.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  'Belum ada aktivitas terjadwal dalam program ini.',
                  style: TextStyle(fontSize: 14, color: palette.textMuted),
                ),
              ),
            )
          else
            ...sorted.map((item) {
              final eff = item.effectiveStatus(localToday);
              final (label, icon, bg, fg) = _statusBadge(eff, palette);
              final isToday = _isSameDay(item.scheduledDate, localToday);
              final canStart = eff == ScheduledTraining.statusScheduled;
              final canReschedule = eff == ScheduledTraining.statusScheduled ||
                  eff == ScheduledTraining.statusMissed;

              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Material(
                  color: palette.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                    side: BorderSide(
                      color: isToday ? palette.primary : palette.border,
                      width: (isToday || palette.isHighContrast) ? 1.5 : 1,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            Text(
                              isToday
                                  ? 'Hari ini · ${_formatDate(item.scheduledDate)}'
                                  : _formatDate(item.scheduledDate),
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: bg,
                                borderRadius: BorderRadius.circular(999),
                                border: palette.isHighContrast
                                    ? Border.all(color: fg, width: 1)
                                    : null,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(icon, size: 14, color: fg),
                                  const SizedBox(width: 4),
                                  Text(
                                    label,
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Tempo ${(item.plannedTempoMs / 1000).toStringAsFixed(1).replaceAll('.', ',')} dtk · ${item.plannedRepetitions} repetisi · ${item.plannedTotalTargets} target',
                          style: TextStyle(fontSize: 14, color: palette.textPrimary),
                        ),
                        if (item.rescheduledFromDate != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              'Dijadwal ulang dari ${_formatDate(item.rescheduledFromDate!)} (${item.rescheduleCount}×)',
                              style: TextStyle(fontSize: 12, color: palette.textMuted),
                            ),
                          ),
                        if (canStart || canReschedule) ...[
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (canStart)
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(120, 48),
                                    backgroundColor: palette.primary,
                                    foregroundColor: palette.onPrimary,
                                  ),
                                  onPressed: onStartScheduled != null ? () => onStartScheduled!(item) : null,
                                  child: const Text('Mulai Sesi'),
                                ),
                              if (canReschedule)
                                OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(120, 48),
                                    foregroundColor: palette.primary,
                                    side: BorderSide(color: palette.primary),
                                  ),
                                  onPressed: onReschedule != null ? () => onReschedule!(item) : null,
                                  child: const Text('Jadwal Ulang'),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }),
        ],
      ],
    );
  }
}
