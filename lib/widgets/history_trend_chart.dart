import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_motion.dart';
import '../theme/app_palette.dart';

class TrendPoint {
  final String id;
  final String label;
  final String modeName;
  final double? accuracyPercent;
  final double? reactionSeconds;

  const TrendPoint({
    required this.id,
    required this.label,
    required this.modeName,
    required this.accuracyPercent,
    required this.reactionSeconds,
  });
}

enum TrendMetric { accuracy, reaction }

/// Shared geometry helper used identically by both rendering and hit-testing.
class ChartGeometry {
  final double padLeft;
  final double padRight;
  final double padTop;
  final double padBottom;
  final Size size;

  const ChartGeometry({
    required this.size,
    this.padLeft = 44.0,
    this.padRight = 16.0,
    this.padTop = 14.0,
    this.padBottom = 28.0,
  });

  double get plotWidth => math.max(1.0, size.width - padLeft - padRight);
  double get plotHeight => math.max(1.0, size.height - padTop - padBottom);

  Offset pointFor({
    required int index,
    required int count,
    required double value,
    required double minVal,
    required double maxVal,
  }) {
    final dx = count <= 1
        ? padLeft + plotWidth / 2
        : padLeft + plotWidth * (index / (count - 1));
    final span = math.max(1e-6, maxVal - minVal);
    final norm = ((value - minVal) / span).clamp(0.0, 1.0);
    final dy = padTop + plotHeight * (1.0 - norm);
    return Offset(dx, dy);
  }

  int indexForDx(double dx, int count) {
    if (count <= 1) return 0;
    final rel = ((dx - padLeft) / plotWidth).clamp(0.0, 1.0);
    return (rel * (count - 1)).round().clamp(0, count - 1);
  }
}

/// Lightweight, dependency-free trend chart for HistoryPage.
/// - Uses identical geometry for painting and touch hit-testing.
/// - Tracks selection stably by session `id` across filter/dataset updates.
/// - Explicitly excludes invalid/non-finite/out-of-range measurements (never clamps silently).
/// - Provides >=48 dp metric buttons and accessible previous/next controls.
/// - Strictly separates incompatible units (Accuracy % vs Reaction time in s).
class HistoryTrendChart extends StatefulWidget {
  final List<TrendPoint> points;

  const HistoryTrendChart({
    super.key,
    required this.points,
  });

  @override
  State<HistoryTrendChart> createState() => _HistoryTrendChartState();
}

class _HistoryTrendChartState extends State<HistoryTrendChart> {
  TrendMetric _metric = TrendMetric.accuracy;
  String? _selectedId;

  String _formatId(double value, int decimals) =>
      value.toStringAsFixed(decimals).replaceAll('.', ',');

  double? _validValue(TrendPoint p) {
    final raw =
        _metric == TrendMetric.accuracy ? p.accuracyPercent : p.reactionSeconds;
    if (raw == null || !raw.isFinite) return null;
    if (_metric == TrendMetric.accuracy) {
      if (raw < 0.0 || raw > 100.0) return null;
      return raw;
    }
    if (raw < 0.0) return null;
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final chartHeight = (156.0 + (textScale - 1.0).clamp(0.0, 1.0) * 32.0);
    final animDuration = AppMotion.of(context, AppMotion.chartTransition);

    // Filter out duplicate IDs (keep latest occurrence order) and invalid values honestly
    final seenIds = <String>{};
    final validEntries = <(TrendPoint point, double value)>[];
    var skippedInvalid = 0;

    for (final p in widget.points) {
      if (seenIds.contains(p.id)) continue;
      seenIds.add(p.id);
      final v = _validValue(p);
      if (v == null) {
        skippedInvalid++;
      } else {
        validEntries.add((p, v));
      }
    }

    int selectedIdx = validEntries.isEmpty ? -1 : validEntries.length - 1;
    if (_selectedId != null && validEntries.isNotEmpty) {
      final found = validEntries.indexWhere((e) => e.$1.id == _selectedId);
      if (found >= 0) selectedIdx = found;
    }

    final metricLabel = _metric == TrendMetric.accuracy
        ? 'Akurasi (%)'
        : 'Waktu reaksi (dtk)';

    final values = validEntries.map((e) => e.$2).toList();
    final minVal = 0.0;
    final rawMax = values.isEmpty ? 1.0 : values.reduce(math.max);
    final maxVal = _metric == TrendMetric.accuracy
        ? 100.0
        : (rawMax <= 0 ? 1.0 : rawMax * 1.25);

    return Material(
      color: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: palette.border, width: palette.isHighContrast ? 1.5 : 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Tren Performa',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  '${validEntries.length} sesi valid',
                  style: TextStyle(
                    color: palette.textMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final stackMetrics =
                    constraints.maxWidth < 280 || textScale >= 1.75;
                final accBtn = _metricButton(
                  'Akurasi (%)',
                  TrendMetric.accuracy,
                  palette,
                );
                final reactBtn = _metricButton(
                  'Reaksi (dtk)',
                  TrendMetric.reaction,
                  palette,
                );
                return Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: palette.soft,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: palette.border,
                      width: palette.isHighContrast ? 1.5 : 1,
                    ),
                  ),
                  child: stackMetrics
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            accBtn,
                            const SizedBox(height: 4),
                            reactBtn,
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(child: accBtn),
                            const SizedBox(width: 4),
                            Expanded(child: reactBtn),
                          ],
                        ),
                );
              },
            ),
            const SizedBox(height: 12),
            if (validEntries.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Center(
                  child: Text(
                    skippedInvalid > 0
                        ? 'Tidak ada data valid ($skippedInvalid entri tidak valid dilewati).'
                        : 'Belum ada data sesi untuk ditampilkan pada grafik.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: palette.textMuted, fontSize: 13),
                  ),
                ),
              )
            else ...[
              Text(
                'Sumbu horizontal: urutan sesi (bukan jeda waktu kalender)',
                style: TextStyle(color: palette.textMuted, fontSize: 12),
              ),
              const SizedBox(height: 6),
              Semantics(
                label:
                    'Grafik $metricLabel dari ${validEntries.length} sesi valid. Gunakan tombol Sebelumnya atau Berikutnya untuk memilih titik data.',
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final size = Size(constraints.maxWidth, chartHeight);
                    final geo = ChartGeometry(size: size);
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (details) {
                        final idx = geo.indexForDx(
                          details.localPosition.dx,
                          validEntries.length,
                        );
                        setState(() => _selectedId = validEntries[idx].$1.id);
                      },
                      child: SizedBox(
                        width: size.width,
                        height: size.height,
                        child: AnimatedSwitcher(
                          duration: animDuration,
                          switchInCurve: AppMotion.easeOut,
                          child: CustomPaint(
                            key: ValueKey(_metric.name),
                            size: size,
                            painter: _TrendPainter(
                              geometry: geo,
                              values: values,
                              minVal: minVal,
                              maxVal: maxVal,
                              selectedIndex: selectedIdx,
                              lineColor: palette.primary,
                              gridColor: palette.border,
                              labelColor: palette.textMuted,
                              surfaceColor: palette.surface,
                              textScaler: MediaQuery.textScalerOf(context),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (skippedInvalid > 0) ...[
                const SizedBox(height: 6),
                Text(
                  '$skippedInvalid data tidak valid dilewati dari grafik.',
                  style: TextStyle(color: palette.warningFg, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ],
              if (selectedIdx >= 0) ...[
                const SizedBox(height: 8),
                Text(
                  'Ketuk titik pada grafik atau tekan panah untuk detail sesi.',
                  style: TextStyle(color: palette.textMuted, fontSize: 12),
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  decoration: BoxDecoration(
                    color: palette.softGreen,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: palette.isHighContrast
                          ? palette.primary
                          : palette.primary.withValues(alpha: 0.25),
                      width: palette.isHighContrast ? 1.5 : 1.0,
                    ),
                  ),
                  child: Row(
                    children: [
                      Semantics(
                        button: true,
                        label: 'Sesi sebelumnya',
                        child: IconButton(
                          tooltip: 'Sesi sebelumnya',
                          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                          onPressed: selectedIdx > 0
                              ? () => setState(() => _selectedId = validEntries[selectedIdx - 1].$1.id)
                              : null,
                          icon: Icon(Icons.chevron_left_rounded, color: palette.textPrimary),
                        ),
                      ),
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Text(
                                'Sesi ${selectedIdx + 1}/${validEntries.length} · S${selectedIdx + 1}',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: palette.textMuted,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                validEntries[selectedIdx].$1.modeName,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: palette.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                validEntries[selectedIdx].$1.label,
                                textAlign: TextAlign.center,
                                style: TextStyle(color: palette.textMuted, fontSize: 12),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _metric == TrendMetric.accuracy
                                    ? '${_formatId(validEntries[selectedIdx].$2, 0)}%'
                                    : '${_formatId(validEntries[selectedIdx].$2, 1)} dtk',
                                style: TextStyle(
                                  color: palette.primary,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        label: 'Sesi berikutnya',
                        child: IconButton(
                          tooltip: 'Sesi berikutnya',
                          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                          onPressed: selectedIdx < validEntries.length - 1
                              ? () => setState(() => _selectedId = validEntries[selectedIdx + 1].$1.id)
                              : null,
                          icon: Icon(Icons.chevron_right_rounded, color: palette.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _metricButton(String label, TrendMetric metric, AppPalette palette) {
    final active = _metric == metric;
    return Semantics(
      button: true,
      selected: active,
      child: InkWell(
        onTap: () => setState(() => _metric = metric),
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.pressFeedback),
          curve: AppMotion.easeOut,
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? palette.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: active
                ? Border.all(
                    color: palette.isHighContrast
                        ? palette.primary
                        : palette.primary.withValues(alpha: 0.35),
                    width: palette.isHighContrast ? 1.5 : 1.0,
                  )
                : null,
            boxShadow: active && !palette.isHighContrast
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: active ? palette.primary : palette.textMuted,
              fontSize: 13,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

/// Formats chart axis labels with Indonesian decimal separators and
/// renders integer zero / whole values without trailing ".0".
String formatChartAxisValue(double value) {
  if ((value - value.roundToDouble()).abs() < 1e-6) {
    return value.round().toString();
  }
  return value.toStringAsFixed(1).replaceAll('.', ',');
}

class _TrendPainter extends CustomPainter {
  final ChartGeometry geometry;
  final List<double> values;
  final double minVal;
  final double maxVal;
  final int selectedIndex;
  final Color lineColor;
  final Color gridColor;
  final Color labelColor;
  final Color surfaceColor;
  final TextScaler textScaler;

  _TrendPainter({
    required this.geometry,
    required this.values,
    required this.minVal,
    required this.maxVal,
    required this.selectedIndex,
    required this.lineColor,
    required this.gridColor,
    required this.labelColor,
    required this.surfaceColor,
    required this.textScaler,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final g = geometry;
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;

    // Y-axis gridlines & scaled readable labels
    for (int i = 0; i <= 2; i++) {
      final y = g.padTop + g.plotHeight * (i / 2);
      canvas.drawLine(Offset(g.padLeft, y), Offset(g.padLeft + g.plotWidth, y), gridPaint);
      final val = maxVal - (maxVal - minVal) * (i / 2);
      final tp = TextPainter(
        text: TextSpan(
          text: formatChartAxisValue(val),
          style: TextStyle(color: labelColor, fontSize: 11, fontWeight: FontWeight.w600),
        ),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout();
      tp.paint(canvas, Offset(math.max(0, g.padLeft - tp.width - 6), y - tp.height / 2));
    }

    // X-axis sequence labels (avoid overlap by sampling at most 5 ticks)
    final tickStep = math.max(1, (values.length / 4).ceil());
    for (int i = 0; i < values.length; i++) {
      if (i != 0 && i != values.length - 1 && i % tickStep != 0) continue;
      final pt = g.pointFor(
        index: i,
        count: values.length,
        value: values[i],
        minVal: minVal,
        maxVal: maxVal,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: 'S${i + 1}',
          style: TextStyle(
            color: i == selectedIndex ? lineColor : labelColor,
            fontSize: 11,
            fontWeight: i == selectedIndex ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout();
      tp.paint(
        canvas,
        Offset((pt.dx - tp.width / 2).clamp(0.0, size.width - tp.width), g.padTop + g.plotHeight + 6),
      );
    }

    if (values.length >= 2) {
      final path = Path();
      final p0 = g.pointFor(index: 0, count: values.length, value: values[0], minVal: minVal, maxVal: maxVal);
      path.moveTo(p0.dx, p0.dy);
      for (int i = 1; i < values.length; i++) {
        final pi = g.pointFor(index: i, count: values.length, value: values[i], minVal: minVal, maxVal: maxVal);
        path.lineTo(pi.dx, pi.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = lineColor
          ..strokeWidth = 2.5
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    for (int i = 0; i < values.length; i++) {
      final pt = g.pointFor(index: i, count: values.length, value: values[i], minVal: minVal, maxVal: maxVal);
      final isSel = i == selectedIndex;
      if (isSel) {
        canvas.drawCircle(pt, 9.5, Paint()..color = lineColor.withValues(alpha: 0.22));
      }
      canvas.drawCircle(pt, isSel ? 5.5 : 4, Paint()..color = lineColor);
      canvas.drawCircle(pt, isSel ? 2.5 : 1.5, Paint()..color = surfaceColor);
    }
  }

  @override
  bool shouldRepaint(covariant _TrendPainter oldDelegate) =>
      oldDelegate.values != values ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.maxVal != maxVal ||
      oldDelegate.lineColor != lineColor ||
      oldDelegate.gridColor != gridColor ||
      oldDelegate.labelColor != labelColor ||
      oldDelegate.surfaceColor != surfaceColor ||
      oldDelegate.textScaler != textScaler;
}
