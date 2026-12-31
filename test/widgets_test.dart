import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stepping_grid_trainer/models/rehabilitation_schedule.dart';
import 'package:stepping_grid_trainer/models/training_config.dart';
import 'package:stepping_grid_trainer/screens/schedule_page.dart';
import 'package:stepping_grid_trainer/widgets/history_trend_chart.dart';
import 'package:stepping_grid_trainer/widgets/manual_training_config_dialog.dart';

void main() {
  testWidgets('ManualTrainingConfigDialog updates repetitions without overflow on 360x640 at 1.3x scale',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    ManualTrainingConfig? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  saved = await showDialog<ManualTrainingConfig>(
                    context: context,
                    builder: (_) => const ManualTrainingConfigDialog(
                      initialConfig: ManualTrainingConfig(
                        layoutId: 1,
                        modeId: 1,
                        modeName: 'Sekuensial',
                        patternTargetCount: 4,
                        targetTempoMs: 1500,
                        stepTimeoutMs: 10000,
                        repetitions: 2,
                      ),
                      recommendedTempoMs: 1350,
                      recommendedModeName: 'Sekuensial',
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('Total target langkah: 8 (4 × 2)'), findsOneWidget);
    await tester.ensureVisible(find.byIcon(Icons.add));
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(find.text('Total target langkah: 12 (4 × 3)'), findsOneWidget);

    await tester.ensureVisible(find.text('Terapkan Saran Tempo'));
    await tester.tap(find.text('Terapkan Saran Tempo'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Gunakan Pengaturan'));
    await tester.tap(find.text('Gunakan Pengaturan'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.repetitions, 3);
    expect(saved!.totalTargets, 12);
    expect(saved!.targetTempoMs, 1350);
  });

  testWidgets('SchedulePage renders header, add activity action, and status badges',
      (WidgetTester tester) async {
    var addTapped = false;
    final program = RehabilitationProgram(
      programId: 1,
      userId: 1,
      title: 'Program Jalan Minggu 1',
      startDate: DateTime(2026, 12, 28),
      endDate: DateTime(2027, 1, 3),
      createdAt: DateTime.utc(2026, 12, 28),
    );
    final items = [
      ScheduledTraining(
        scheduleId: 1,
        programId: 1,
        userId: 1,
        scheduledDate: DateTime(2026, 12, 29),
        layoutId: 1,
        modeId: 1,
        plannedTempoMs: 1500,
        plannedRepetitions: 3,
        plannedTotalTargets: 12,
        status: ScheduledTraining.statusCompleted,
        actualSessionId: 10,
      ),
      ScheduledTraining(
        scheduleId: 2,
        programId: 1,
        userId: 1,
        scheduledDate: DateTime(2026, 12, 30),
        layoutId: 1,
        modeId: 1,
        plannedTempoMs: 1500,
        plannedRepetitions: 3,
        plannedTotalTargets: 12,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SchedulePage(
            header: const Text('TEST_HEADER'),
            activeProgram: program,
            scheduledItems: items,
            localToday: DateTime(2026, 12, 31),
            onAddActivity: () => addTapped = true,
          ),
        ),
      ),
    );

    expect(find.text('TEST_HEADER'), findsOneWidget);
    expect(find.text('Program Jalan Minggu 1'), findsOneWidget);
    expect(find.text('Selesai'), findsOneWidget);
    expect(find.text('Terlewat'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);

    await tester.tap(find.text('Tambah Latihan'));
    await tester.pump();
    expect(addTapped, isTrue);
  });

  testWidgets('HistoryTrendChart switches metrics and handles empty dataset honestly',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: HistoryTrendChart(points: []),
        ),
      ),
    );
    expect(find.textContaining('Belum ada data sesi'), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: HistoryTrendChart(
            points: [
              TrendPoint(id: 'S1', label: 'Kemarin', modeName: 'Lateral 1x4', accuracyPercent: 80, reactionSeconds: 2.0),
              TrendPoint(id: 'S2', label: 'Hari ini', modeName: 'FSST 2x2', accuracyPercent: 85, reactionSeconds: 1.8),
            ],
          ),
        ),
      ),
    );
    expect(find.text('85%'), findsOneWidget);
    await tester.tap(find.text('Reaksi (dtk)'));
    await tester.pumpAndSettle();
    expect(find.text('1,8 dtk'), findsOneWidget);
  });
}
