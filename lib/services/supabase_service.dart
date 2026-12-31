import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/layout.dart';
import '../models/tile_position.dart';
import '../models/step_log.dart';
import '../models/training_config.dart';

/// Konfigurasi dan klien layanan Supabase untuk Stepping Grid Trainer.
///
/// Seluruh konfigurasi harus disuntikkan melalui `--dart-define`:
///   --dart-define=SUPABASE_URL=https://YOUR_PROJECT.supabase.co
///   --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY
///
/// TIDAK ADA fallback kredensial hardcoded atau service_role key di klien.
class SupabaseService {
  static final SupabaseService instance = SupabaseService._internal();
  SupabaseService._internal();

  final String supabaseUrl = const String.fromEnvironment('SUPABASE_URL', defaultValue: '');
  final String supabaseAnonKey = const String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');

  bool get isConfigured => supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;

  /// Daftar blocker integrasi cloud/persistensi terverifikasi pada klien Flutter saat ini.
  /// Dependency seperti `supabase_flutter`, `shared_preferences`, atau `flutter_secure_storage`
  /// belum terpasang di `pubspec.yaml`, sehingga klien ini tidak melakukan panggilan jaringan
  /// atau menyimpan data pasien secara tidak aman di penyimpanan lokal tanpa enkripsi.
  static const List<String> missingIntegrationBlockers = [
    'Supabase Auth SDK / alur login, refresh token, dan pemetaan app_user.auth_uid belum terpasang.',
    'Klien HTTP/PostgREST untuk CRUD rehabilitation_program dan scheduled_training belum tersedia.',
    'Eksekusi RPC create_session dan pembacaan training_session/session_result/ai_prediction/ai_recommendation belum tersedia.',
    'Penautan transaksi scheduled_training.actual_session_id ke session_id nyata dari server belum tersedia.',
    'Migrasi 20261231000000_security_idempotency_and_features.sql belum diterapkan ke database produksi.',
  ];

  final _stepStreamController = StreamController<StepLog>.broadcast();
  Stream<StepLog> get onStepReceived => _stepStreamController.stream;

  final _sessionStatusController = StreamController<String>.broadcast();
  Stream<String> get onSessionStatusChanged => _sessionStatusController.stream;

  List<TrainingLayout> _cachedLayouts = [];
  final Map<int, List<TilePosition>> _cachedPositions = {};

  /// Mengambil daftar layout master bawaan (sinkron dengan seed `public.layout`).
  Future<List<TrainingLayout>> fetchLayouts() async {
    if (_cachedLayouts.isNotEmpty) return _cachedLayouts;
    _cachedLayouts = const [
      TrainingLayout(
        layoutId: 1,
        layoutCode: 'SQUARE_2X2',
        layoutName: 'Layout 2×2',
        tileCount: 4,
        startPositions: ['BL', 'BR'],
        sequentialPattern: ['FR', 'BR', 'FL', 'BL'],
      ),
      TrainingLayout(
        layoutId: 2,
        layoutCode: 'HORIZONTAL_1X4',
        layoutName: 'Layout Horizontal',
        tileCount: 4,
        startPositions: ['H2', 'H3'],
        sequentialPattern: ['H4', 'H3', 'H1', 'H2'],
      ),
      TrainingLayout(
        layoutId: 3,
        layoutCode: 'T_SHAPE',
        layoutName: 'Layout T',
        tileCount: 4,
        startPositions: ['C'],
        sequentialPattern: ['F', 'C', 'L', 'C', 'R', 'C'],
      ),
    ];
    return _cachedLayouts;
  }

  /// Mengambil data posisi ubin (sinkron dengan seed `public.tile_position`).
  Future<List<TilePosition>> fetchPositionsForLayout(int layoutId) async {
    if (_cachedPositions.containsKey(layoutId)) {
      return _cachedPositions[layoutId]!;
    }
    const allPositions = [
      TilePosition(positionId: 1, layoutId: 1, positionCode: 'FL', positionLabel: 'Depan Kiri', portNumber: 1, side: 'L', gridX: 0, gridY: 0),
      TilePosition(positionId: 2, layoutId: 1, positionCode: 'FR', positionLabel: 'Depan Kanan', portNumber: 2, side: 'R', gridX: 1, gridY: 0),
      TilePosition(positionId: 3, layoutId: 1, positionCode: 'BL', positionLabel: 'Belakang Kiri', portNumber: 3, side: 'L', gridX: 0, gridY: 1),
      TilePosition(positionId: 4, layoutId: 1, positionCode: 'BR', positionLabel: 'Belakang Kanan', portNumber: 4, side: 'R', gridX: 1, gridY: 1),
      TilePosition(positionId: 5, layoutId: 2, positionCode: 'H1', positionLabel: 'Kiri Luar', portNumber: 1, side: 'L', gridX: 0, gridY: 0),
      TilePosition(positionId: 6, layoutId: 2, positionCode: 'H2', positionLabel: 'Kiri Dalam', portNumber: 2, side: 'L', gridX: 1, gridY: 0),
      TilePosition(positionId: 7, layoutId: 2, positionCode: 'H3', positionLabel: 'Kanan Dalam', portNumber: 3, side: 'R', gridX: 2, gridY: 0),
      TilePosition(positionId: 8, layoutId: 2, positionCode: 'H4', positionLabel: 'Kanan Luar', portNumber: 4, side: 'R', gridX: 3, gridY: 0),
      TilePosition(positionId: 9, layoutId: 3, positionCode: 'F', positionLabel: 'Depan', portNumber: 1, side: 'C', gridX: 1, gridY: 0),
      TilePosition(positionId: 10, layoutId: 3, positionCode: 'L', positionLabel: 'Kiri', portNumber: 2, side: 'L', gridX: 0, gridY: 1),
      TilePosition(positionId: 11, layoutId: 3, positionCode: 'C', positionLabel: 'Tengah', portNumber: 3, side: 'C', gridX: 1, gridY: 1),
      TilePosition(positionId: 12, layoutId: 3, positionCode: 'R', positionLabel: 'Kanan', portNumber: 4, side: 'R', gridX: 2, gridY: 1),
    ];
    final filtered = allPositions.where((p) => p.layoutId == layoutId).toList();
    _cachedPositions[layoutId] = filtered;
    return filtered;
  }

  /// Validasi dan persiapan payload pembuatan sesi via RPC `create_session`.
  /// Menolak pembuatan sesi palsu dengan ID acak di jalur produksi.
  Map<String, dynamic> buildCreateSessionRpcPayload({
    required int deviceId,
    required ManualTrainingConfig config,
  }) {
    final validationError = config.validate();
    if (validationError != null) {
      throw ArgumentError(validationError);
    }
    return {
      'p_device_id': deviceId,
      'p_mode_id': config.modeId,
      'p_layout_id': config.layoutId,
      'p_target_tempo_ms': config.targetTempoMs,
      'p_step_timeout_ms': config.stepTimeoutMs,
      'p_total_targets': config.totalTargets,
      'p_mode_parameters': config.toModeParameters(),
    };
  }

  void notifyStep(StepLog step) {
    if (!_stepStreamController.isClosed) {
      _stepStreamController.add(step);
    }
  }

  void notifySessionStatus(String status) {
    if (!_sessionStatusController.isClosed) {
      _sessionStatusController.add(status);
    }
    debugPrint('[SupabaseService] status -> $status');
  }

  void dispose() {
    _stepStreamController.close();
    _sessionStatusController.close();
  }
}
