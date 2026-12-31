import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stepping_grid_trainer/main.dart';
import 'package:stepping_grid_trainer/theme/app_motion.dart';
import 'package:stepping_grid_trainer/theme/app_palette.dart';
import 'package:stepping_grid_trainer/widgets/history_trend_chart.dart';

double _relativeLuminance(Color c) {
  double linearize(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * linearize(c.r) +
      0.7152 * linearize(c.g) +
      0.0722 * linearize(c.b);
}

double _contrastRatio(Color a, Color b) {
  final l1 = _relativeLuminance(a);
  final l2 = _relativeLuminance(b);
  final light = math.max(l1, l2);
  final dark = math.min(l1, l2);
  return (light + 0.05) / (dark + 0.05);
}

void main() {
  group('UX-11 AppPalette WCAG contrast', () {
    test('standard palette meets WCAG AA >= 4.5:1 for normal text pairs', () {
      const p = AppPalette.standard;
      expect(_contrastRatio(p.textPrimary, p.canvas), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.textPrimary, p.surface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.textMuted, p.canvas), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.textMuted, p.surface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.onPrimary, p.primary), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.onHero, p.heroSurface), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.onHeroAccent, p.heroAccent), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.warningFg, p.warningBg), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.errorFg, p.surface), greaterThanOrEqualTo(4.5));
    });

    test('high-contrast palette meets WCAG AAA >= 7.0:1 for normal text pairs', () {
      const p = AppPalette.highContrast;
      expect(_contrastRatio(p.textPrimary, p.canvas), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.textPrimary, p.surface), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.textMuted, p.canvas), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.textMuted, p.surface), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.primary, p.surface), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.onPrimary, p.primary), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.onHero, p.heroSurface), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.onHeroAccent, p.heroAccent), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.warningFg, p.warningBg), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.errorFg, p.surface), greaterThanOrEqualTo(7.0));
      expect(_contrastRatio(p.infoFg, p.infoBg), greaterThanOrEqualTo(7.0));
      // Non-text border contrast >= 3:1
      expect(_contrastRatio(p.border, p.surface), greaterThanOrEqualTo(3.0));
    });
  });

  group('HistoryTrendChart geometry & data integrity', () {
    test('formatChartAxisValue formats zero as 0 and decimals with Indonesian comma', () {
      expect(formatChartAxisValue(0.0), '0');
      expect(formatChartAxisValue(50.0), '50');
      expect(formatChartAxisValue(100.0), '100');
      expect(formatChartAxisValue(1.4), '1,4');
      expect(formatChartAxisValue(2.8), '2,8');
    });

    test('ChartGeometry paint position and hit-test index agree identically', () {
      const geom = ChartGeometry(size: Size(320, 180));
      const count = 5;
      for (var i = 0; i < count; i++) {
        final pt = geom.pointFor(
          index: i,
          count: count,
          value: 70 + i * 5.0,
          minVal: 0,
          maxVal: 100,
        );
        expect(geom.indexForDx(pt.dx, count), i);
      }
    });

    testWidgets('excludes invalid measurements, deduplicates IDs, and keeps stable selection',
        (tester) async {
      final points = [
        const TrendPoint(
          id: 'S1',
          label: 'Hari 1',
          modeName: 'FSST 2x2',
          accuracyPercent: 75,
          reactionSeconds: 2.1,
        ),
        const TrendPoint(
          id: 'S1', // duplicate ID must be skipped
          label: 'Duplikat',
          modeName: 'FSST 2x2',
          accuracyPercent: 99,
          reactionSeconds: 0.9,
        ),
        const TrendPoint(
          id: 'S2',
          label: 'Invalid',
          modeName: 'Lateral 1x4',
          accuracyPercent: 140, // out of [0, 100]
          reactionSeconds: double.nan,
        ),
        const TrendPoint(
          id: 'S3',
          label: 'Hari 2',
          modeName: 'FSST 2x2',
          accuracyPercent: 85,
          reactionSeconds: 1.8,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [AppPalette.standard]),
          home: Scaffold(body: HistoryTrendChart(points: points)),
        ),
      );

      // Default selection is last valid point (S3: 85%)
      expect(find.text('85%'), findsOneWidget);
      // Invalid & duplicate points reported honestly
      expect(find.textContaining('dilewati'), findsOneWidget);

      // Accessible prev button moves to S1 (75%)
      await tester.tap(find.byTooltip('Sesi sebelumnya'));
      await tester.pumpAndSettle();
      expect(find.text('75%'), findsOneWidget);

      // Verify metric buttons sit side-by-side at standard width and meet >=48 dp minHeight
      final accButton = find.text('Akurasi (%)');
      final reactButton = find.text('Reaksi (dtk)');
      final accInk = find.ancestor(of: accButton, matching: find.byType(InkWell)).first;
      final reactInk = find.ancestor(of: reactButton, matching: find.byType(InkWell)).first;
      final accSize = tester.getSize(accInk);
      final reactSize = tester.getSize(reactInk);
      expect(accSize.height, greaterThanOrEqualTo(48.0));
      expect(reactSize.height, greaterThanOrEqualTo(48.0));
      expect(tester.getTopLeft(accInk).dy, equals(tester.getTopLeft(reactInk).dy));
      // Verify discoverability hint & clear sequence index
      expect(find.textContaining('Ketuk titik pada grafik'), findsOneWidget);
      expect(find.text('Sesi 1/2 · S1'), findsOneWidget);

      // Dataset reorder: S1 remains selected by ID, not by list index!
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [AppPalette.standard]),
          home: Scaffold(
            body: HistoryTrendChart(
              points: [
                points[3], // S3 (85%) now first
                points[0], // S1 (75%) now second
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('75%'), findsOneWidget);
    });
  });

  group('UX-12 & UX-13 responsive scaling (1.3x, 1.45x, 2.0x)', () {
    for (final scale in [1.0, 1.3, 1.45, 2.0]) {
      testWidgets('AppBottomNavigation zero overflow at 360x800 scale ${scale}x',
          (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppPalette.standard]),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                bottomNavigationBar: AppBottomNavigation(
                  selected: 3,
                  onSelected: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Pengaturan'), findsOneWidget);
      });

      testWidgets('SettingsPage zero overflow at 360x800 scale ${scale}x',
          (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppPalette.highContrast]),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: SettingsPage(
                  patientName: 'Budi Santoso',
                  patientCondition: 'Pasca-Stroke Hemiparesis Kiri',
                  connected: true,
                  isVirtualMode: false,
                  connectedWifiName: 'Klinik-Rehab-WiFi',
                  connectedMatrasIp: '192.168.100.145',
                  textSizeLabel: 'Besar',
                  reminderTime: '08:30 WIB',
                  preferences: const {
                    'contrast': true,
                    'audio': true,
                    'vibration': true,
                    'led': true,
                  },
                  onEditProfile: () {},
                  onSelectTextSize: () {},
                  onSetReminderTime: () {},
                  onPreferenceChanged: (key, val) {},
                  onManageMat: () {},
                  onShowHelp: () {},
                  onShowSafety: () {},
                  onShowPrivacy: () {},
                  onSignOut: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Firmware'), findsOneWidget);
        expect(find.text('Alamat IP Matras'), findsOneWidget);
      });

      testWidgets('HomePage zero overflow at 360x800 scale ${scale}x',
          (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppPalette.highContrast]),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: HomePage(
                  patientName: 'Budi Santoso',
                  connected: true,
                  isVirtualMode: false,
                  connectedWifiName: 'Klinik-Rehab-WiFi',
                  connectedMatrasIp: '192.168.100.145',
                  onManageMat: () {},
                  onStartTraining: () {},
                  onShowHistory: () {},
                  recentSessions: const [
                    SessionRecord(
                      id: 'SES-101',
                      modeName: 'FSST 2x2',
                      dateText: 'Hari ini, 08.30',
                      durationText: '10 menit',
                      totalSteps: 20,
                      accuracyPercent: 85,
                      avgReactionSeconds: 1.8,
                      clinicalNote: 'Catatan uji.',
                    ),
                  ],
                  onSelectSession: (s) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Matras SGT-01 Terhubung'), findsOneWidget);
      });
    }
  });

  group('UX-14 Android Back / PopScope & reduced motion', () {
    testWidgets('AppMotion honors disableAnimations=true', (tester) async {
      late Duration resolved;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) {
              resolved = AppMotion.of(context, AppMotion.navigation);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(resolved, Duration.zero);
    });

    testWidgets('InteractiveTrainingScreen returns cleanly when idle and guards exit when running',
        (tester) async {
      var backCalled = false;
      var finishedCalled = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [AppPalette.standard]),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: InteractiveTrainingScreen(
                isConnected: false,
                onBack: () => backCalled = true,
                onSessionFinished: (_) => finishedCalled = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Idle back returns immediately
      await tester.tap(find.byTooltip('Kembali'));
      await tester.pumpAndSettle();
      expect(backCalled, isTrue);
      expect(finishedCalled, isFalse);

      // Reset & start active session
      backCalled = false;
      await tester.ensureVisible(find.text('Mulai Latihan Sekarang'));
      await tester.tap(find.text('Mulai Latihan Sekarang'));
      await tester.pump(const Duration(milliseconds: 200));

      // Back while running prompts confirmation with clear hierarchy and does NOT finish session
      await tester.ensureVisible(find.byTooltip('Kembali'));
      await tester.tap(find.byTooltip('Kembali'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Keluar dari sesi latihan?'), findsOneWidget);
      expect(find.text('Lanjutkan Latihan'), findsOneWidget);
      expect(find.text('Selesaikan & Simpan'), findsOneWidget);
      expect(find.text('Batalkan & Keluar'), findsOneWidget);
      expect(backCalled, isFalse);
      expect(finishedCalled, isFalse);

      // Cancel preserves session state
      await tester.tap(find.text('Lanjutkan Latihan'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(backCalled, isFalse);
      expect(find.text('Selesaikan Sesi'), findsOneWidget);

      // Abort exits without marking session completed
      await tester.ensureVisible(find.byTooltip('Kembali'));
      await tester.tap(find.byTooltip('Kembali'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Batalkan & Keluar'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(backCalled, isTrue);
      expect(finishedCalled, isFalse);
    });

    testWidgets('Reactive T Home Base tile shows full non-truncated Standby and Home Base labels',
        (tester) async {
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [AppPalette.standard]),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: InteractiveTrainingScreen(
                isConnected: false,
                onBack: () {},
                onSessionFinished: (s) {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Reactive T'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Standby'), findsOneWidget);
      expect(find.text('Home Base'), findsOneWidget);
    });
  });
}
