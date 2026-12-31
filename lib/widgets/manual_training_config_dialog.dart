import 'package:flutter/material.dart';
import '../models/training_config.dart';
import '../theme/app_palette.dart';

/// PR-02: Dialog konfigurasi latihan manual yang ramah lansia (kontras jelas,
/// tombol besar >=48 dp, responsif tanpa overflow pada layar sempit & teks besar).
class ManualTrainingConfigDialog extends StatefulWidget {
  final ManualTrainingConfig initialConfig;
  final int? recommendedTempoMs;
  final String? recommendedModeName;

  const ManualTrainingConfigDialog({
    super.key,
    required this.initialConfig,
    this.recommendedTempoMs,
    this.recommendedModeName,
  });

  @override
  State<ManualTrainingConfigDialog> createState() =>
      _ManualTrainingConfigDialogState();
}

class _ManualTrainingConfigDialogState
    extends State<ManualTrainingConfigDialog> {
  late ManualTrainingConfig _config;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _config = widget.initialConfig;
  }

  void _update(ManualTrainingConfig next) {
    setState(() {
      _config = next;
      _errorMessage = next.validate();
    });
  }

  String _formatSecondsId(int ms) =>
      (ms / 1000).toStringAsFixed(1).replaceAll('.', ',');

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final cadence = (60000 / _config.targetTempoMs).round();
    final isReactive = _config.isReactive;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      title: const Text(
        'Pengaturan Latihan Manual',
        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20),
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Mode: ${_config.modeName}',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
              ),
              const SizedBox(height: 4),
              Text(
                isReactive
                    ? 'Setiap ronde = kembali ke ubin awal + 1 target acak.'
                    : '1 repetisi = 1 siklus penuh pola (${_config.patternTargetCount} target).',
                style: TextStyle(fontSize: 13, color: palette.textMuted),
              ),
              const SizedBox(height: 16),
              if (widget.recommendedTempoMs != null) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F2E9),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Saran tempo (opsional): ${_formatSecondsId(widget.recommendedTempoMs!)} dtk'
                        '${widget.recommendedModeName != null ? " · ${widget.recommendedModeName}" : ""}',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      TextButton(
                        onPressed: () {
                          final clamped = widget.recommendedTempoMs!.clamp(
                            ManualTrainingConfig.compatMinTempoMs,
                            ManualTrainingConfig.compatMaxTempoMs,
                          );
                          _update(_config.copyWith(targetTempoMs: clamped));
                        },
                        child: const Text('Terapkan Saran Tempo'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              Text(
                'Tempo: ${_formatSecondsId(_config.targetTempoMs)} dtk (~$cadence langkah/menit)',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
              Semantics(
                label: 'Pengatur tempo langkah',
                value: '${_config.targetTempoMs} milidetik',
                child: Slider(
                  min: ManualTrainingConfig.compatMinTempoMs.toDouble(),
                  max: ManualTrainingConfig.compatMaxTempoMs.toDouble(),
                  divisions: 44,
                  value: _config.targetTempoMs.toDouble().clamp(
                        ManualTrainingConfig.compatMinTempoMs.toDouble(),
                        ManualTrainingConfig.compatMaxTempoMs.toDouble(),
                      ),
                  label: '${_formatSecondsId(_config.targetTempoMs)} dtk',
                  onChanged: (v) => _update(_config.copyWith(targetTempoMs: v.round())),
                ),
              ),
              const SizedBox(height: 10),
              // UX-01 Fix: Responsive layout preventing overflow on narrow phones & enlarged fonts
              LayoutBuilder(
                builder: (context, constraints) {
                  final textScale = MediaQuery.textScalerOf(context).scale(1.0);
                  final stackVertically = constraints.maxWidth < 300 || textScale >= 1.25;
                  final label = Text(
                    isReactive ? 'Jumlah Ronde' : 'Jumlah Repetisi Pola',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                  );
                  final stepper = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Semantics(
                        button: true,
                        label: isReactive ? 'Kurangi ronde' : 'Kurangi repetisi',
                        child: IconButton.filledTonal(
                          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                          onPressed: _config.repetitions > ManualTrainingConfig.compatMinRepetitions
                              ? () => _update(_config.copyWith(repetitions: _config.repetitions - 1))
                              : null,
                          icon: const Icon(Icons.remove),
                        ),
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 40),
                        child: Center(
                          child: Text(
                            '${_config.repetitions}',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        label: isReactive ? 'Tambah ronde' : 'Tambah repetisi',
                        child: IconButton.filledTonal(
                          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                          onPressed: _config.repetitions < ManualTrainingConfig.compatMaxRepetitions
                              ? () => _update(_config.copyWith(repetitions: _config.repetitions + 1))
                              : null,
                          icon: const Icon(Icons.add),
                        ),
                      ),
                    ],
                  );

                  if (stackVertically) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        label,
                        const SizedBox(height: 8),
                        stepper,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: label),
                      const SizedBox(width: 8),
                      stepper,
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              Text(
                'Batas Waktu per Langkah: ${(_config.stepTimeoutMs / 1000).toStringAsFixed(0)} detik',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
              Semantics(
                label: 'Pengatur batas waktu per langkah',
                value: '${(_config.stepTimeoutMs / 1000).toStringAsFixed(0)} detik',
                child: Slider(
                  min: ManualTrainingConfig.compatMinTimeoutMs.toDouble(),
                  max: ManualTrainingConfig.compatMaxTimeoutMs.toDouble(),
                  divisions: 28,
                  value: _config.stepTimeoutMs.toDouble().clamp(
                        ManualTrainingConfig.compatMinTimeoutMs.toDouble(),
                        ManualTrainingConfig.compatMaxTimeoutMs.toDouble(),
                      ),
                  label: '${(_config.stepTimeoutMs / 1000).toStringAsFixed(0)} dtk',
                  onChanged: (v) => _update(_config.copyWith(stepTimeoutMs: v.round())),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F3EB),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  isReactive
                      ? 'Total ronde yang akan dijalankan: ${_config.totalTargets}'
                      : 'Total target langkah: ${_config.totalTargets} (${_config.patternTargetCount} × ${_config.repetitions})',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Batas nilai di atas adalah batas kompatibilitas perangkat, bukan resep klinis. '
                'Saran AI tidak akan menimpa pengaturan manual Anda secara otomatis.',
                style: TextStyle(fontSize: 12, color: Color(0xFF586D66)),
              ),
              if (_errorMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  _errorMessage!,
                  style: TextStyle(color: palette.errorFg, fontWeight: FontWeight.w600),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: _errorMessage == null
              ? () => Navigator.of(context).pop(_config)
              : null,
          child: const Text('Gunakan Pengaturan'),
        ),
      ],
    );
  }
}
