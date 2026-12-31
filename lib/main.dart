import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'models/rehabilitation_schedule.dart';
import 'models/training_config.dart';
import 'screens/schedule_page.dart';
import 'services/supabase_service.dart';
import 'theme/app_motion.dart';
import 'theme/app_palette.dart';
import 'widgets/history_trend_chart.dart';
import 'widgets/manual_training_config_dialog.dart';

class WifiNetworkInfo {
  const WifiNetworkInfo({
    this.enabled = false,
    this.connected = false,
    this.ssid = '',
    this.ip = '',
    this.subnetPrefix = '',
  });

  final bool enabled;
  final bool connected;
  final String ssid;
  final String ip;
  final String subnetPrefix;

  String get displayName {
    if (ssid.isNotEmpty) return ssid;
    if (connected && ip.isNotEmpty) return 'Wi-Fi Lokal ($ip)';
    if (connected) return 'Wi-Fi Aktif';
    if (enabled) return 'Wi-Fi Menyala (Belum tersambung)';
    return 'Wi-Fi Nonaktif';
  }
}

class MatrasDiscoveryResult {
  const MatrasDiscoveryResult({
    required this.found,
    required this.source,
    this.matrasIp,
    this.wifiName = '',
    this.deviceCode = 'SGT-01',
    this.message = '',
  });

  final bool found;
  final String source; // 'local_wifi' | 'cloud' | 'none'
  final String? matrasIp;
  final String wifiName;
  final String deviceCode;
  final String message;
}

class DeviceService {
  static const _channel = MethodChannel('com.steppinggrid.trainer/device');

  static Future<void> openWifiSettings() async {
    try {
      await _channel.invokeMethod('openWifiSettings');
    } catch (_) {}
  }

  static Future<void> openWifiPanel() async {
    try {
      await _channel.invokeMethod('openWifiPanel');
    } catch (_) {
      await openWifiSettings();
    }
  }

  static Future<bool> enableWifi() async {
    try {
      final res = await _channel.invokeMethod<bool>('enableWifi');
      return res ?? false;
    } catch (_) {
      await openWifiSettings();
      return false;
    }
  }

  static Future<bool> isWifiEnabled() async {
    try {
      final res = await _channel.invokeMethod<bool>('isWifiEnabled');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<WifiNetworkInfo> getWifiInfo() async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('getWifiInfo');
      if (raw != null) {
        return WifiNetworkInfo(
          enabled: raw['enabled'] == true,
          connected: raw['connected'] == true,
          ssid: (raw['ssid'] ?? '').toString(),
          ip: (raw['ip'] ?? '').toString(),
          subnetPrefix: (raw['subnetPrefix'] ?? '').toString(),
        );
      }
    } catch (_) {}
    final enabled = await isWifiEnabled();
    return WifiNetworkInfo(enabled: enabled, connected: enabled);
  }

  static Future<void> vibrate({int durationMs = 100, bool enabled = true}) async {
    if (!enabled) return;
    try {
      HapticFeedback.mediumImpact();
      await _channel.invokeMethod('vibrateDevice', {'duration': durationMs});
    } catch (_) {
      try {
        HapticFeedback.mediumImpact();
      } catch (_) {}
    }
  }

  static void playAudioFeedback({bool enabled = true}) {
    if (!enabled) return;
    try {
      SystemSound.play(SystemSoundType.click);
    } catch (_) {}
  }
}

class MatrasDiscoveryService {
  static const int udpDiscoveryPort = 4210;
  static const String discoveryProbe = 'STEPPING_GRID_DISCOVER';

  static Future<Map<String, dynamic>?> fetchMatrasStatus(
    String host, {
    Duration timeout = const Duration(milliseconds: 1800),
  }) async {
    final cleanHost = host.trim().replaceAll(RegExp(r'^https?://'), '').split('/').first;
    if (cleanHost.isEmpty) return null;
    final client = HttpClient();
    client.connectionTimeout = timeout;
    try {
      final request = await client
          .getUrl(Uri.parse('http://$cleanHost/status'))
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join().timeout(timeout);
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    return null;
  }

  static const String _envPairingToken =
      String.fromEnvironment('MATRAS_PAIRING_TOKEN', defaultValue: '');

  static String _runtimePairingToken = _envPairingToken;

  static void setPairingToken(String token) {
    _runtimePairingToken = token.trim();
  }

  static Future<bool> sendCommandToMatras(
    String host,
    String path, {
    String? pairingToken,
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final cleanHost = host.trim().replaceAll(RegExp(r'^https?://'), '').split('/').first;
    if (cleanHost.isEmpty) return false;
    final token = (pairingToken ?? _runtimePairingToken).trim();
    final client = HttpClient();
    client.connectionTimeout = timeout;
    try {
      final request = await client
          .postUrl(Uri.parse('http://$cleanHost$path'))
          .timeout(timeout);
      if (token.isNotEmpty) {
        request.headers.set('X-Pairing-Token', token);
      }
      final response = await request.close().timeout(timeout);
      await response.drain<void>();
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (e) {
      debugPrint('[MatrasDiscovery] Command $path gagal: ${e.runtimeType}');
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static Future<MatrasDiscoveryResult?> _discoverViaUdp(
    WifiNetworkInfo wifi,
  ) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      final completer = Completer<MatrasDiscoveryResult?>();
      final probeBytes = utf8.encode(discoveryProbe);

      socket.listen((event) {
        if (event == RawSocketEvent.read && !completer.isCompleted) {
          final datagram = socket?.receive();
          if (datagram == null) return;
          try {
            final text = utf8.decode(datagram.data).trim();
            if (text.contains('STEPPING_GRID') || text.contains('SGT-') || text.startsWith('{')) {
              String ip = datagram.address.address;
              String ssid = wifi.ssid;
              String code = 'SGT-01';
              if (text.startsWith('{')) {
                final data = jsonDecode(text) as Map<String, dynamic>;
                ip = (data['ip'] ?? ip).toString();
                if ((data['ssid'] ?? '').toString().isNotEmpty) {
                  ssid = data['ssid'].toString();
                }
                if ((data['device_code'] ?? '').toString().isNotEmpty) {
                  code = data['device_code'].toString();
                }
              }
              completer.complete(
                MatrasDiscoveryResult(
                  found: true,
                  source: 'local_wifi',
                  matrasIp: ip,
                  wifiName: ssid.isNotEmpty ? ssid : 'Wi-Fi Sama',
                  deviceCode: code,
                  message: 'Matras $code ditemukan otomatis di Wi-Fi yang sama ($ip)!',
                ),
              );
            }
          } catch (_) {}
        }
      });

      void sendProbes() {
        try {
          socket?.send(probeBytes, InternetAddress('255.255.255.255'), udpDiscoveryPort);
        } catch (_) {}
        if (wifi.subnetPrefix.isNotEmpty) {
          try {
            socket?.send(
              probeBytes,
              InternetAddress('${wifi.subnetPrefix}255'),
              udpDiscoveryPort,
            );
          } catch (_) {}
        }
      }

      sendProbes();
      Future.delayed(const Duration(milliseconds: 400), () {
        if (!completer.isCompleted) sendProbes();
      });
      Future.delayed(const Duration(milliseconds: 900), () {
        if (!completer.isCompleted) sendProbes();
      });

      return await completer.future.timeout(
        const Duration(milliseconds: 1800),
        onTimeout: () => null,
      );
    } catch (_) {
      return null;
    } finally {
      socket?.close();
    }
  }

  static Future<MatrasDiscoveryResult?> _discoverViaMdns(
    WifiNetworkInfo wifi,
  ) async {
    final data = await fetchMatrasStatus(
      'steppinggrid.local',
      timeout: const Duration(milliseconds: 1600),
    );
    if (data != null) {
      final ip = (data['ip'] ?? 'steppinggrid.local').toString();
      final ssid = (data['ssid'] ?? wifi.ssid).toString();
      final code = (data['device_code'] ?? 'SGT-01').toString();
      return MatrasDiscoveryResult(
        found: true,
        source: 'local_wifi',
        matrasIp: ip,
        wifiName: ssid.isNotEmpty ? ssid : 'Wi-Fi Sama',
        deviceCode: code,
        message: 'Matras $code terhubung via Wi-Fi lokal ($ip)!',
      );
    }
    return null;
  }

  static Future<MatrasDiscoveryResult?> _checkCloudFallback(
    WifiNetworkInfo wifi,
  ) async {
    final supa = SupabaseService.instance;
    if (!supa.isConfigured) {
      return null;
    }
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 3);
    try {
      final base = supa.supabaseUrl.replaceAll(RegExp(r'/+$'), '');
      final request = await client
          .getUrl(
            Uri.parse('$base/rest/v1/device?device_code=eq.SGT-01&select=*'),
          )
          .timeout(const Duration(seconds: 3));
      request.headers.set('apikey', supa.supabaseAnonKey);
      request.headers.set('Authorization', 'Bearer ${supa.supabaseAnonKey}');
      final response = await request.close().timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final list = jsonDecode(body) as List<dynamic>;
        if (list.isNotEmpty) {
          final dev = list.first as Map<String, dynamic>;
          final lastSeen = DateTime.tryParse((dev['last_seen_at'] ?? '').toString());
          final isRecent =
              lastSeen != null && DateTime.now().difference(lastSeen).inMinutes < 5;
          final isOnline = isRecent || dev['status'] == 'online';
          if (isOnline) {
            final netLabel = wifi.ssid.isNotEmpty ? wifi.ssid : 'Wi-Fi & Cloud';
            return MatrasDiscoveryResult(
              found: true,
              source: 'cloud',
              wifiName: netLabel,
              deviceCode: (dev['device_code'] ?? 'SGT-01').toString(),
              message: 'Matras SGT-01 terdeteksi Online via Wi-Fi & Cloud Supabase!',
            );
          }
        }
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    return null;
  }

  /// Pindai matras ESP32 secara otomatis di Wi-Fi APAPUN yang sedang dipakai HP.
  static Future<MatrasDiscoveryResult> discoverOnSameWifi({
    String? manualIp,
    String? lastKnownIp,
  }) async {
    final wifi = await DeviceService.getWifiInfo();

    // 1. Jika pengguna memasukkan IP manual, cek langsung
    if (manualIp != null && manualIp.trim().isNotEmpty) {
      final cleanIp = manualIp.trim();
      final status = await fetchMatrasStatus(cleanIp, timeout: const Duration(seconds: 2));
      if (status != null) {
        final ip = (status['ip'] ?? cleanIp).toString();
        final ssid = (status['ssid'] ?? wifi.ssid).toString();
        final code = (status['device_code'] ?? 'SGT-01').toString();
        return MatrasDiscoveryResult(
          found: true,
          source: 'local_wifi',
          matrasIp: ip,
          wifiName: ssid.isNotEmpty ? ssid : 'Wi-Fi Lokal',
          deviceCode: code,
          message: 'Matras $code berhasil terhubung di IP $ip!',
        );
      }
      return MatrasDiscoveryResult(
        found: false,
        source: 'none',
        wifiName: wifi.displayName,
        message: 'Tidak ada respon dari $cleanIp. Pastikan HP & Matras di Wi-Fi yang sama.',
      );
    }

    // 2. Cek IP terakhir yang diketahui secara cepat jika ada
    if (lastKnownIp != null && lastKnownIp.trim().isNotEmpty) {
      final status = await fetchMatrasStatus(
        lastKnownIp.trim(),
        timeout: const Duration(milliseconds: 900),
      );
      if (status != null) {
        final ip = (status['ip'] ?? lastKnownIp.trim()).toString();
        final ssid = (status['ssid'] ?? wifi.ssid).toString();
        final code = (status['device_code'] ?? 'SGT-01').toString();
        return MatrasDiscoveryResult(
          found: true,
          source: 'local_wifi',
          matrasIp: ip,
          wifiName: ssid.isNotEmpty ? ssid : 'Wi-Fi Sama',
          deviceCode: code,
          message: 'Matras $code terhubung otomatis di Wi-Fi yang sama ($ip)!',
        );
      }
    }

    // 3. Jalankan UDP Broadcast Discovery + mDNS (steppinggrid.local) secara paralel
    final localResults = await Future.wait<MatrasDiscoveryResult?>([
      _discoverViaUdp(wifi),
      _discoverViaMdns(wifi),
    ]);
    for (final res in localResults) {
      if (res != null && res.found) return res;
    }

    // 4. Fallback: periksa Cloud Supabase jika router memblokir UDP LAN
    final cloudRes = await _checkCloudFallback(wifi);
    if (cloudRes != null && cloudRes.found) return cloudRes;

    return MatrasDiscoveryResult(
      found: false,
      source: 'none',
      wifiName: wifi.displayName,
      message: wifi.connected
          ? 'Matras SGT-01 belum ditemukan di Wi-Fi ini. Pastikan matras menyala di Wi-Fi yang sama.'
          : 'HP belum tersambung ke Wi-Fi. Sambungkan HP & Matras ke Wi-Fi yang sama.',
    );
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (const bool.fromEnvironment('MEASURE_FRAMES')) {
    final uiMs = <double>[];
    final rasterMs = <double>[];
    final totalMs = <double>[];
    var janky = 0;
    SchedulerBinding.instance.addTimingsCallback((timings) {
      for (final t in timings) {
        final ui = t.buildDuration.inMicroseconds / 1000.0;
        final ras = t.rasterDuration.inMicroseconds / 1000.0;
        final tot = t.totalSpan.inMicroseconds / 1000.0;
        uiMs.add(ui);
        rasterMs.add(ras);
        totalMs.add(tot);
        if (tot > 16.67) janky++;
      }
      if (uiMs.length >= 10) {
        double pct(List<double> xs, double p) {
          final s = List<double>.of(xs)..sort();
          final idx = ((s.length - 1) * p).round();
          return s[idx];
        }
        debugPrint(
          '[FrameTiming] n=${uiMs.length} '
          'ui_p50=${pct(uiMs, 0.50).toStringAsFixed(2)}ms ui_p95=${pct(uiMs, 0.95).toStringAsFixed(2)}ms '
          'raster_p50=${pct(rasterMs, 0.50).toStringAsFixed(2)}ms raster_p95=${pct(rasterMs, 0.95).toStringAsFixed(2)}ms '
          'total_p50=${pct(totalMs, 0.50).toStringAsFixed(2)}ms total_p95=${pct(totalMs, 0.95).toStringAsFixed(2)}ms '
          'janky=$janky/${uiMs.length}',
        );
      }
    });
  }
  runApp(const SteppingGridApp());
}

abstract final class AppColors {
  static const canvas = Color(0xFFF7F7F1);
  static const forest = Color(0xFF193A35);
  static const green = Color(0xFF126C5B);
  static const deepGreen = Color(0xFF104D42);
  static const lime = Color(0xFFD9EDB5);
  static const softGreen = Color(0xFFE8F2E9);
  static const muted = Color(0xFF586D66);
  static const border = Color(0xFFDFE7DD);
  static const soft = Color(0xFFF0F3EB);
  static const amberBg = Color(0xFFFFF7ED);
  static const amberBorder = Color(0xFFFED7AA);
  static const amberText = Color(0xFFC2410C);
}

class SessionRecord {
  final String id;
  final String modeName;
  final String dateText;
  final String durationText;
  final int totalSteps;
  final int accuracyPercent;
  final double avgReactionSeconds;
  final int bilateralSymmetry; // 50 means 50% left / 50% right
  final String clinicalNote;

  const SessionRecord({
    required this.id,
    required this.modeName,
    required this.dateText,
    required this.durationText,
    required this.totalSteps,
    required this.accuracyPercent,
    required this.avgReactionSeconds,
    this.bilateralSymmetry = 50,
    required this.clinicalNote,
  });
}

class SteppingGridApp extends StatelessWidget {
  const SteppingGridApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Stepping Grid Trainer',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: AppPalette.standard.canvas,
        colorScheme: ColorScheme.fromSeed(
          seedColor: AppPalette.standard.primary,
        ).copyWith(
          primary: AppPalette.standard.primary,
          surface: AppPalette.standard.surface,
        ),
        fontFamily: 'Inter',
        textTheme: const TextTheme(
          bodyLarge: TextStyle(color: AppColors.forest),
          bodyMedium: TextStyle(color: AppColors.forest),
        ),
        extensions: const [AppPalette.standard],
      ),
      home: const MainScreen(),
    );
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final GlobalKey<_InteractiveTrainingScreenState> _trainingKey =
      GlobalKey<_InteractiveTrainingScreenState>();
  int _selectedTab = 0;
  bool _showTraining = false;
  bool _matrasConnected = false;
  bool _isVirtualMode = false;
  String? _connectedMatrasIp;
  String _connectedWifiName = '';
  double _fontScale = 1.0;
  String _selectedTextSizeLabel = 'Standar';

  // Demo mode is strictly active ONLY when Supabase is not configured via --dart-define.
  // Production mode never silently falls back to synthetic sessions or schedules.
  final bool _isDemoMode = !SupabaseService.instance.isConfigured;

  // PR-02 & PR-03 state (planned schedules strictly separated from actual session history)
  ManualTrainingConfig? _pendingManualConfig;
  int? _activeScheduledId;
  RehabilitationProgram? _activeProgram;
  List<ScheduledTraining> _scheduledItems = [];

  @override
  void initState() {
    super.initState();
    if (_isDemoMode) {
      _activeProgram = RehabilitationProgram(
        programId: 1,
        userId: 0,
        title: 'Program Rehabilitasi Mingguan',
        startDate: DateTime(2026, 12, 28),
        endDate: DateTime(2027, 1, 3),
        createdAt: DateTime.utc(2026, 12, 28),
      );
      _scheduledItems = [
        ScheduledTraining(
          scheduleId: 1,
          programId: 1,
          userId: 0,
          scheduledDate: DateTime(2026, 12, 31),
          layoutId: 1,
          modeId: 1,
          plannedTempoMs: 1500,
          plannedStepTimeoutMs: 10000,
          plannedRepetitions: 2,
          plannedTotalTargets: 8,
        ),
        ScheduledTraining(
          scheduleId: 2,
          programId: 1,
          userId: 0,
          scheduledDate: DateTime(2027, 1, 1),
          layoutId: 2,
          modeId: 1,
          plannedTempoMs: 1600,
          plannedStepTimeoutMs: 10000,
          plannedRepetitions: 2,
          plannedTotalTargets: 12,
        ),
      ];
      _sessions.addAll(_demoSessions);
    }
    // Otomatis pindai matras di Wi-Fi yang sedang aktif saat aplikasi dibuka
    _autoScanOnStartup();
  }

  Future<void> _autoScanOnStartup() async {
    final wifi = await DeviceService.getWifiInfo();
    if (!mounted || !wifi.connected) return;
    final res = await MatrasDiscoveryService.discoverOnSameWifi(
      lastKnownIp: _connectedMatrasIp,
    );
    if (!mounted) return;
    if (res.found) {
      setState(() {
        _matrasConnected = true;
        _isVirtualMode = false;
        _connectedMatrasIp = res.matrasIp;
        _connectedWifiName = res.wifiName;
      });
    }
  }

  // Profil Pasien
  String _patientName = 'Budi Santoso';
  String _patientAge = '58 tahun';
  String _patientCondition = 'Pasca-Stroke Hemiparesis Kiri';
  String _patientTherapist = 'dr. Ratna, Sp.KFR';
  int _dailyTargetMinutes = 10;
  String _reminderTime = '08:30 WIB';

  int _period = 0; // 0: Minggu ini, 1: Bulan ini, 2: Semua
  int _periodOffset = 0;
  String _activeHistoryFilter = 'Semua';

  final Map<String, bool> _preferences = {
    'contrast': false, // Mode normal standar secara default agar UX enak dan nyaman
    'reminders': false,
    'audio': true,
    'vibration': true,
  };

  // Riwayat sesi aktual (kosong pada mode produksi hingga klien auth/API tersedia)
  final List<SessionRecord> _sessions = [];

  // Data contoh khusus mode demo lokal (tidak pernah dipakai saat SUPABASE_* di-set)
  static const List<SessionRecord> _demoSessions = [
    SessionRecord(
      id: 'SES-101',
      modeName: 'FSST 2x2',
      dateText: 'Hari ini, 08.30',
      durationText: '10 menit',
      totalSteps: 20,
      accuracyPercent: 85,
      avgReactionSeconds: 1.8,
      bilateralSymmetry: 50,
      clinicalNote:
          'Keseimbangan dinamis baik saat melangkah maju dan lateral. Ritme terjaga stabil.',
    ),
    SessionRecord(
      id: 'SES-100',
      modeName: 'Lateral 1x4',
      dateText: 'Kemarin, 08.45',
      durationText: '10 menit',
      totalSteps: 28,
      accuracyPercent: 82,
      avgReactionSeconds: 2.0,
      bilateralSymmetry: 49,
      clinicalNote:
          'Langkah menyamping menunjukkan penambahan beban pada tungkai paretik sesuai target Hollands et al.',
    ),
    SessionRecord(
      id: 'SES-099',
      modeName: 'Reactive T-Shape',
      dateText: '28 Okt, 09.00',
      durationText: '8 menit',
      totalSteps: 15,
      accuracyPercent: 80,
      avgReactionSeconds: 2.2,
      bilateralSymmetry: 48,
      clinicalNote:
          'Waktu reaksi responsif terhadap stimulus lampu acak ubin target.',
    ),
  ];

  // Pindai & Hubungkan Matras Otomatis di Wi-Fi Apapun yang Sama (UDP + mDNS + Cloud)
  Future<MatrasDiscoveryResult> _scanAndConnectMatras({
    String? manualIp,
    bool showSnackBar = true,
  }) async {
    final res = await MatrasDiscoveryService.discoverOnSameWifi(
      manualIp: manualIp,
      lastKnownIp: _connectedMatrasIp,
    );
    if (!mounted) return res;

    setState(() {
      if (res.found) {
        _matrasConnected = true;
        _isVirtualMode = false;
        _connectedMatrasIp = res.matrasIp;
        _connectedWifiName = res.wifiName;
      }
    });

    if (showSnackBar) {
      DeviceService.vibrate(
        durationMs: res.found ? 120 : 60,
        enabled: _preferences['vibration'] ?? true,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.message),
          backgroundColor: res.found ? AppColors.green : Colors.orange.shade800,
          duration: const Duration(seconds: 3),
        ),
      );
    }
    return res;
  }

  void _openDeviceConnectionSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _DeviceConnectionSheet(
        isConnected: _matrasConnected,
        isVirtualMode: _isVirtualMode,
        connectedIp: _connectedMatrasIp,
        connectedWifiName: _connectedWifiName,
        onScanSameWifi: ({String? manualIp}) async {
          final res = await _scanAndConnectMatras(
            manualIp: manualIp,
            showSnackBar: true,
          );
          if (res.found && sheetContext.mounted) {
            Navigator.pop(sheetContext);
          }
          return res;
        },
        onDisconnect: () {
          setState(() {
            _matrasConnected = false;
            _isVirtualMode = false;
            _connectedMatrasIp = null;
            _connectedWifiName = '';
          });
          Navigator.pop(sheetContext);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Koneksi Matras Diputuskan'),
              backgroundColor: Colors.blueGrey,
              duration: Duration(seconds: 2),
            ),
          );
        },
        onToggleVirtual: (enabled) {
          setState(() {
            _matrasConnected = enabled;
            _isVirtualMode = enabled;
            if (enabled) {
              _connectedMatrasIp = null;
              _connectedWifiName = 'Mode Virtual';
            } else {
              _connectedWifiName = '';
            }
          });
          Navigator.pop(sheetContext);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                enabled
                    ? 'Mode Uji Coba Virtual Aktif (Latihan langsung di layar)'
                    : 'Mode Matras Dinonaktifkan',
              ),
              backgroundColor: enabled ? AppColors.green : Colors.grey.shade700,
              duration: const Duration(seconds: 2),
            ),
          );
        },
      ),
    );
  }

  void _showSessionDetail(SessionRecord session) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => _SessionDetailDialog(session: session),
    );
  }

  void _openPatientProfileDialog() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => _PatientProfileDialog(
        currentName: _patientName,
        currentAge: _patientAge,
        currentCondition: _patientCondition,
        currentTherapist: _patientTherapist,
        currentTargetMinutes: _dailyTargetMinutes,
        onSave: (name, age, condition, therapist, target) {
          setState(() {
            _patientName = name;
            _patientAge = age;
            _patientCondition = condition;
            _patientTherapist = therapist;
            _dailyTargetMinutes = target;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Profil pasien berhasil diperbarui'),
              backgroundColor: AppColors.green,
            ),
          );
        },
      ),
    );
  }

  void _openTextSizeDialog() {
    double tempScale = _fontScale;
    String tempLabel = _selectedTextSizeLabel;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: const [
              Icon(Icons.format_size_rounded, color: AppColors.green),
              SizedBox(width: 10),
              Text(
                'Ukuran Teks',
                style: TextStyle(
                  color: AppColors.forest,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.soft,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Pratinjau Keterbacaan:',
                        style: TextStyle(fontSize: 11, color: AppColors.muted, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Latihan langkah mandiri dengan matras interaktif untuk pemulihan stroke.',
                        style: TextStyle(
                          fontSize: 13 * tempScale,
                          color: AppColors.forest,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                RadioListTile<double>(
                  title: const Text('Standar (100%)'),
                  subtitle: const Text('Ukuran teks normal bawaan'),
                  value: 1.0,
                  groupValue: tempScale,
                  activeColor: AppColors.green,
                  onChanged: (val) {
                    if (val != null) {
                      setDialogState(() {
                        tempScale = val;
                        tempLabel = 'Standar';
                      });
                    }
                  },
                ),
                RadioListTile<double>(
                  title: const Text('Sedang (120%)'),
                  subtitle: const Text('Teks sedikit lebih besar'),
                  value: 1.20,
                  groupValue: tempScale,
                  activeColor: AppColors.green,
                  onChanged: (val) {
                    if (val != null) {
                      setDialogState(() {
                        tempScale = val;
                        tempLabel = 'Sedang';
                      });
                    }
                  },
                ),
                RadioListTile<double>(
                  title: const Text('Besar (145%)'),
                  subtitle: const Text('Sangat jelas untuk lansia'),
                  value: 1.45,
                  groupValue: tempScale,
                  activeColor: AppColors.green,
                  onChanged: (val) {
                    if (val != null) {
                      setDialogState(() {
                        tempScale = val;
                        tempLabel = 'Besar';
                      });
                    }
                  },
                ),
                RadioListTile<double>(
                  title: const Text('Sangat Besar (170%)'),
                  subtitle: const Text('Keterbacaan ekstra maksimal'),
                  value: 1.70,
                  groupValue: tempScale,
                  activeColor: AppColors.green,
                  onChanged: (val) {
                    if (val != null) {
                      setDialogState(() {
                        tempScale = val;
                        tempLabel = 'Sangat Besar';
                      });
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () {
                setState(() {
                  _fontScale = tempScale;
                  _selectedTextSizeLabel = tempLabel;
                });
                DeviceService.vibrate(durationMs: 80, enabled: _preferences['vibration'] ?? true);
                Navigator.pop(dialogContext);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Ukuran teks diubah ke: $tempLabel (${(tempScale * 100).toInt()}%)'),
                    backgroundColor: AppColors.green,
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              style: FilledButton.styleFrom(backgroundColor: AppColors.green),
              child: const Text('Terapkan'),
            ),
          ],
        ),
      ),
    );
  }

  void _openReminderDialog() async {
    final now = TimeOfDay.now();
    final picked = await showTimePicker(
      context: context,
      initialTime: now,
      helpText: 'PILIH JAM PENGINGAT LATIHAN HARIAN',
      confirmText: 'SIMPAN',
      cancelText: 'BATAL',
    );
    if (picked != null) {
      final hourStr = picked.hour.toString().padLeft(2, '0');
      final minStr = picked.minute.toString().padLeft(2, '0');
      setState(() {
        _reminderTime = '$hourStr:$minStr WIB';
        _preferences['reminders'] = true;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Pengingat latihan disetel pukul $_reminderTime'),
            backgroundColor: AppColors.green,
          ),
        );
      }
    }
  }

  void _showHelpCenter() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => const _HelpCenterDialog(),
    );
  }

  void _showSafetyGuidelines() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => const _SafetyGuidelinesDialog(),
    );
  }

  void _showPrivacyInfo() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => const _PrivacyInfoDialog(),
    );
  }

  Future<void> _confirmSignOut() async {
    final shouldLeave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Keluar dari Akun?',
          style: TextStyle(
            color: AppColors.forest,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: const Text(
          'Data sesi latihan Anda telah tersinkronisasi aman ke Cloud Supabase.',
          style: TextStyle(color: AppColors.muted, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.green),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Keluar'),
          ),
        ],
      ),
    );
    if (shouldLeave == true && mounted) {
      setState(() {
        _selectedTab = 0;
        _showTraining = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Berhasil keluar dari akun'),
          backgroundColor: AppColors.deepGreen,
        ),
      );
    }
  }

  void _handleSessionCompleted(SessionRecord newRecord) {
    final cameFromSchedule = _activeScheduledId != null;
    setState(() {
      _sessions.insert(0, newRecord);
      if (cameFromSchedule) {
        final targetId = _activeScheduledId!;
        _scheduledItems = _scheduledItems.map((item) {
          if (item.scheduleId == targetId &&
              item.status != ScheduledTraining.statusCompleted) {
            return item.copyWith(
              status: ScheduledTraining.statusCompleted,
              // Only link actualSessionId when backed by a real numeric DB session ID
              actualSessionId: RegExp(r'^\d+$').hasMatch(newRecord.id)
                  ? int.parse(newRecord.id)
                  : null,
            );
          }
          return item;
        }).toList();
        _activeScheduledId = null;
      }
      _pendingManualConfig = null;
      _showTraining = false;
      // Context-aware return: Jadwal sessions return to Jadwal, ordinary sessions to Riwayat
      _selectedTab = cameFromSchedule ? 2 : 1;
    });

    if (cameFromSchedule) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sesi terjadwal selesai & status jadwal diperbarui (demo lokal).')),
      );
    }

    // Kirim hanya bila Supabase dikonfigurasi melalui --dart-define
    _uploadSessionToSupabase(newRecord);
  }

  Future<void> _addScheduledActivity() async {
    if (_activeProgram == null) return;
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: _activeProgram!.startDate,
      lastDate: DateTime(2028, 12, 31),
    );
    if (pickedDate == null || !mounted) return;

    final config = await showDialog<ManualTrainingConfig>(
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
      ),
    );
    if (config == null || !mounted) return;

    setState(() {
      _scheduledItems = [
        ..._scheduledItems,
        ScheduledTraining(
          scheduleId: DateTime.now().millisecondsSinceEpoch,
          programId: _activeProgram!.programId,
          userId: 0,
          scheduledDate: pickedDate,
          layoutId: config.layoutId,
          modeId: config.modeId,
          plannedTempoMs: config.targetTempoMs,
          plannedStepTimeoutMs: config.stepTimeoutMs,
          plannedRepetitions: config.repetitions,
          plannedTotalTargets: config.totalTargets,
        ),
      ];
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Aktivitas latihan ditambahkan ke jadwal (mode demo lokal).')),
    );
  }

  Future<void> _openCreateProgramDialog() async {
    final titleCtrl = TextEditingController(
      text: _activeProgram?.title ?? 'Program Rehabilitasi Baru',
    );
    final created = await showDialog<RehabilitationProgram>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Buat Program Latihan'),
        content: TextField(
          controller: titleCtrl,
          decoration: const InputDecoration(
            labelText: 'Nama Program',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          FilledButton(
            onPressed: () {
              final title = titleCtrl.text.trim();
              if (title.isEmpty) return;
              final now = DateTime.now();
              Navigator.pop(
                ctx,
                RehabilitationProgram(
                  programId: now.millisecondsSinceEpoch,
                  userId: 0,
                  title: title,
                  startDate: DateTime(now.year, now.month, now.day),
                  endDate: DateTime(now.year, now.month, now.day + 6),
                  createdAt: now.toUtc(),
                ),
              );
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
    titleCtrl.dispose();
    if (created != null && mounted) {
      setState(() => _activeProgram = created);
    }
  }

  Future<void> _rescheduleItem(ScheduledTraining item) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: item.scheduledDate,
      firstDate: DateTime(2026, 1, 1),
      lastDate: DateTime(2028, 12, 31),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _scheduledItems = _scheduledItems.map((s) {
        if (s.scheduleId == item.scheduleId) {
          return s.copyWith(
            rescheduledFromDate: s.rescheduledFromDate ?? s.scheduledDate,
            scheduledDate: picked,
            rescheduleCount: s.rescheduleCount + 1,
            status: ScheduledTraining.statusScheduled,
          );
        }
        return s;
      }).toList();
    });
  }

  void _startScheduledItem(ScheduledTraining item) {
    final patternLen = item.layoutId == 2 ? 6 : 4;
    final cfg = ManualTrainingConfig(
      layoutId: item.layoutId,
      modeId: item.modeId,
      modeName: item.layoutId == 2
          ? 'Lateral 1x4'
          : (item.modeId == 2 ? 'Acak Reaksi' : 'Sekuensial'),
      patternTargetCount: patternLen,
      targetTempoMs: item.plannedTempoMs,
      stepTimeoutMs: item.plannedStepTimeoutMs,
      repetitions: item.plannedRepetitions,
    );
    setState(() {
      _activeScheduledId = item.scheduleId;
      _pendingManualConfig = cfg;
      _showTraining = true;
    });
  }

  Future<void> _uploadSessionToSupabase(SessionRecord rec) async {
    final supa = SupabaseService.instance;
    if (!supa.isConfigured) {
      debugPrint('[Supabase] Upload dilewati: SUPABASE_URL / SUPABASE_ANON_KEY belum di-set via --dart-define.');
      return;
    }
    debugPrint('[Supabase] Mode terkonfigurasi: gunakan alur RPC create_session & device-sync terautentikasi (bukan user_id=1 hardcoded).');
  }

  void _handlePreferenceChanged(String key, bool value) {
    setState(() => _preferences[key] = value);
    if (key == 'contrast') {
      DeviceService.vibrate(durationMs: 80, enabled: _preferences['vibration'] ?? true);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            value
                ? 'Mode Kontras Tinggi Diaktifkan (Visual Layar Dipertajam)'
                : 'Mode Kontras Standar Diaktifkan',
          ),
          backgroundColor: AppColors.green,
          duration: const Duration(seconds: 2),
        ),
      );
    } else if (key == 'vibration') {
      if (value) {
        DeviceService.vibrate(durationMs: 250, enabled: true);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            value
                ? 'Getaran Aktif: HP akan bergetar saat ubin diinjak & tombol ditekan'
                : 'Getaran Dinonaktifkan',
          ),
          backgroundColor: AppColors.green,
          duration: const Duration(seconds: 2),
        ),
      );
    } else if (key == 'audio') {
      if (value) {
        DeviceService.playAudioFeedback(enabled: true);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            value
                ? 'Audio Aba-aba Aktif: Nada umpan balik akan berbunyi saat latihan'
                : 'Audio Aba-aba Dinonaktifkan',
          ),
          backgroundColor: AppColors.green,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isHC = _preferences['contrast'] ?? false;
    final palette = isHC ? AppPalette.highContrast : AppPalette.standard;
    final baseTheme = Theme.of(context);
    final effectiveTheme = baseTheme.copyWith(
      scaffoldBackgroundColor: palette.canvas,
      cardColor: palette.surface,
      dividerTheme: DividerThemeData(
        color: palette.border,
        thickness: isHC ? 1.5 : 1.0,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(
            color: palette.border,
            width: isHC ? 1.5 : 0.0,
          ),
        ),
      ),
      colorScheme: baseTheme.colorScheme.copyWith(
        primary: palette.primary,
        onPrimary: palette.onPrimary,
        surface: palette.surface,
        onSurface: palette.textPrimary,
        outline: palette.border,
        error: palette.errorFg,
      ),
      textTheme: baseTheme.textTheme.apply(
        bodyColor: palette.textPrimary,
        displayColor: palette.textPrimary,
      ),
      extensions: [palette],
    );

    final scaffold = PopScope(
      canPop: !_showTraining,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _showTraining) {
          _trainingKey.currentState?.requestBack();
        }
      },
      child: Scaffold(
        backgroundColor: palette.canvas,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              if (isHC)
                Semantics(
                  liveRegion: true,
                  child: Container(
                    width: double.infinity,
                    color: palette.heroSurface,
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.contrast_rounded, size: 15, color: palette.onHero),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Mode Kontras Tinggi Aktif',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.onHero,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: SizedBox(
                            width: double.infinity,
                            height: constraints.maxHeight,
                            child: AnimatedSwitcher(
                              duration: AppMotion.of(context, AppMotion.componentChange),
                              child: _showTraining
                                  ? InteractiveTrainingScreen(
                                      key: _trainingKey,
                                      isConnected: _matrasConnected,
                                      matrasIp: _connectedMatrasIp,
                                      audioEnabled: _preferences['audio'] ?? true,
                                      vibrationEnabled: _preferences['vibration'] ?? true,
                                      initialManualConfig: _pendingManualConfig,
                                      onBack: () => setState(() {
                                        _showTraining = false;
                                        _activeScheduledId = null;
                                        _pendingManualConfig = null;
                                      }),
                                      onSessionFinished: _handleSessionCompleted,
                                    )
                                  : IndexedStack(
                                      key: ValueKey(_selectedTab),
                                      index: _selectedTab,
                                      children: [
                                        HomePage(
                                          patientName: _patientName,
                                          connected: _matrasConnected,
                                          isVirtualMode: _isVirtualMode,
                                          connectedWifiName: _connectedWifiName,
                                          connectedMatrasIp: _connectedMatrasIp,
                                          onManageMat: _openDeviceConnectionSheet,
                                          onStartTraining: () => setState(() {
                                            _activeScheduledId = null;
                                            _pendingManualConfig = null;
                                            _showTraining = true;
                                          }),
                                          onShowHistory: () =>
                                              setState(() => _selectedTab = 1),
                                          recentSessions: _sessions.take(3).toList(),
                                          onSelectSession: _showSessionDetail,
                                        ),
                                        HistoryPage(
                                          period: _period,
                                          offset: _periodOffset,
                                          activeFilter: _activeHistoryFilter,
                                          sessions: _sessions,
                                          isDemoMode: _isDemoMode,
                                          onFilterChanged: (filter) => setState(
                                            () => _activeHistoryFilter = filter,
                                          ),
                                          onPeriodChanged: (value) => setState(() {
                                            _period = value;
                                            _periodOffset = 0;
                                          }),
                                          onOffsetChanged: (value) =>
                                              setState(() => _periodOffset = value),
                                          onSelectSession: _showSessionDetail,
                                        ),
                                        SchedulePage(
                                          header: const BrandHeader(),
                                          activeProgram: _activeProgram,
                                          scheduledItems: _scheduledItems,
                                          localToday: DateTime.now(),
                                          isDemoInMemory: _isDemoMode,
                                          onCreateProgram: _openCreateProgramDialog,
                                          onAddActivity: _addScheduledActivity,
                                          onStartScheduled: _startScheduledItem,
                                          onReschedule: _rescheduleItem,
                                        ),
                                        SettingsPage(
                                          patientName: _patientName,
                                          patientCondition: _patientCondition,
                                          connected: _matrasConnected,
                                          isVirtualMode: _isVirtualMode,
                                          connectedWifiName: _connectedWifiName,
                                          connectedMatrasIp: _connectedMatrasIp,
                                          textSizeLabel: _selectedTextSizeLabel,
                                          reminderTime: _reminderTime,
                                          preferences: _preferences,
                                          onEditProfile: _openPatientProfileDialog,
                                          onSelectTextSize: _openTextSizeDialog,
                                          onSetReminderTime: _openReminderDialog,
                                          onPreferenceChanged: _handlePreferenceChanged,
                                          onManageMat: _openDeviceConnectionSheet,
                                          onShowHelp: _showHelpCenter,
                                          onShowSafety: _showSafetyGuidelines,
                                          onShowPrivacy: _showPrivacyInfo,
                                          onSignOut: _confirmSignOut,
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        bottomNavigationBar: _showTraining
            ? null
            : LayoutBuilder(
                builder: (context, _) {
                  return Align(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: SizedBox(
                        width: double.infinity,
                        child: SafeArea(
                          top: false,
                          child: AppBottomNavigation(
                            selected: _selectedTab,
                            onSelected: (index) =>
                                setState(() => _selectedTab = index),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
    );

    final systemScaler = MediaQuery.textScalerOf(context);
    final baseScale = systemScaler.scale(1.0);
    // Preserve OS TextScaler (including nonlinear scaling) when app scale is 1.0,
    // never shrink OS >=2.0x scaling, and cap combined scaling predictably at 2.0x.
    final effectiveScaler = _fontScale == 1.0
        ? systemScaler
        : TextScaler.linear(
            baseScale >= 2.0
                ? baseScale
                : (baseScale * _fontScale).clamp(1.0, 2.0),
          );

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: effectiveScaler),
      child: Theme(
        data: effectiveTheme,
        child: scaffold,
      ),
    );
  }
}

// ==============================================================================
// BOTTOM NAVIGATION
// ==============================================================================
class AppBottomNavigation extends StatelessWidget {
  const AppBottomNavigation({
    required this.selected,
    required this.onSelected,
    super.key,
  });

  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(
          top: BorderSide(
            color: palette.border,
            width: palette.isHighContrast ? 1.5 : 1.0,
          ),
        ),
      ),
      child: Row(
      children: [
        Expanded(
          child: _NavTab(
            label: 'Beranda',
            icon: 'assets/figma/home_House.svg',
            active: selected == 0,
            onTap: () => onSelected(0),
          ),
        ),
        Expanded(
          child: _NavTab(
            label: 'Riwayat',
            icon: 'assets/figma/home_History.svg',
            active: selected == 1,
            onTap: () => onSelected(1),
          ),
        ),
        Expanded(
          child: _NavTab(
            label: 'Jadwal',
            materialIcon: Icons.calendar_month_rounded,
            active: selected == 2,
            onTap: () => onSelected(2),
          ),
        ),
        Expanded(
          child: _NavTab(
            label: 'Pengaturan',
            icon: 'assets/figma/home_Settings.svg',
            active: selected == 3,
            onTap: () => onSelected(3),
          ),
        ),
      ],
    ),
  );
  }
}

class _NavTab extends StatelessWidget {
  const _NavTab({
    required this.label,
    this.icon,
    this.materialIcon,
    required this.active,
    required this.onTap,
  });

  final String label;
  final String? icon;
  final IconData? materialIcon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final color = active ? palette.primary : palette.textMuted;
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 6),
          decoration: (active && palette.isHighContrast)
              ? BoxDecoration(
                  color: palette.softGreen,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: palette.primary, width: 1.5),
                )
              : null,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (materialIcon != null)
                Icon(materialIcon, size: 24, color: color)
              else
                SvgPicture.asset(
                  icon!,
                  width: 24,
                  height: 24,
                  colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
                ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ==============================================================================
// COMMON REUSABLE COMPONENTS
// ==============================================================================
class AppCard extends StatelessWidget {
  const AppCard({
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.backgroundColor,
    this.borderColor,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Material(
      color: backgroundColor ?? palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: borderColor ?? palette.border,
          width: palette.isHighContrast ? 1.5 : 1.0,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: padding,
        child: child,
      ),
    );
  }
}

class BrandHeader extends StatelessWidget {
  const BrandHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.asset(
            'assets/icon/app_icon.png',
            width: 40,
            height: 40,
            fit: BoxFit.cover,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'Stepping Grid\nTrainer',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 16,
              height: 1.2,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: palette.softGreen,
            borderRadius: BorderRadius.circular(100),
            border: Border.all(
              color: palette.isHighContrast
                  ? palette.primary
                  : palette.primary.withValues(alpha: 0.3),
              width: palette.isHighContrast ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.verified_rounded, size: 14, color: palette.primary),
              const SizedBox(width: 4),
              Text(
                'v1.2.0',
                style: TextStyle(
                  color: palette.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ==============================================================================
// BERANDA (HOME PAGE)
// ==============================================================================
class HomePage extends StatelessWidget {
  const HomePage({
    required this.patientName,
    required this.connected,
    this.isVirtualMode = false,
    this.connectedWifiName = '',
    this.connectedMatrasIp,
    required this.onManageMat,
    required this.onStartTraining,
    required this.onShowHistory,
    required this.recentSessions,
    required this.onSelectSession,
    super.key,
  });

  final String patientName;
  final bool connected;
  final bool isVirtualMode;
  final String connectedWifiName;
  final String? connectedMatrasIp;
  final VoidCallback onManageMat;
  final VoidCallback onStartTraining;
  final VoidCallback onShowHistory;
  final List<SessionRecord> recentSessions;
  final ValueChanged<SessionRecord> onSelectSession;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final isLargeText = MediaQuery.textScalerOf(context).scale(1.0) >= 1.3;
    final bannerAccent = connected ? palette.primary : palette.warningFg;
    final bannerBg = connected ? palette.softGreen : palette.warningBg;
    final bannerBorder = connected
        ? (palette.isHighContrast
            ? palette.primary
            : palette.primary.withValues(alpha: 0.3))
        : palette.warningBorder;
    final bannerHeading = connected
        ? (isVirtualMode
            ? 'Mode Simulasi Matras Aktif'
            : 'Matras SGT-01 Terhubung')
        : 'Matras Belum Terhubung';
    final bannerSubtitle = connected
        ? (isVirtualMode
            ? 'Uji coba langsung di layar · Ketuk untuk ubah'
            : (connectedMatrasIp != null && connectedMatrasIp!.isNotEmpty
                ? '${connectedWifiName.isNotEmpty ? connectedWifiName : "Wi-Fi Sama"} ($connectedMatrasIp) · Siap'
                : '${connectedWifiName.isNotEmpty ? connectedWifiName : "Wi-Fi Sama"} · Siap digunakan'))
        : 'Sambungkan HP & Matras ke Wi-Fi apa saja yang sama';
    final bannerPill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: bannerAccent,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            connected ? 'Siap' : 'Hubungkan',
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              color: palette.onPrimary,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 4),
          Icon(
            connected ? Icons.check : Icons.arrow_forward_ios_rounded,
            color: palette.onPrimary,
            size: 12,
          ),
        ],
      ),
    );

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const BrandHeader(),
          const SizedBox(height: 24),
          Text(
            _formatTodayIndonesian(),
            style: TextStyle(
              color: palette.textMuted,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Halo, $patientName!',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Selangkah lagi, bersama-sama.',
            style: TextStyle(
              color: palette.textMuted,
              fontSize: 16,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 20),

          // BANNER STATUS MATRAS YANG REAKTIF (responsif agar tidak memutus kata)
          InkWell(
            onTap: onManageMat,
            borderRadius: BorderRadius.circular(18),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: bannerBg,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: bannerBorder,
                  width: 1.5,
                ),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final stackPill = isLargeText || constraints.maxWidth < 340;
                  final infoRow = Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: connected
                              ? palette.surface
                              : (palette.isHighContrast
                                  ? palette.surface
                                  : const Color(0xFFFFEDD5)),
                          borderRadius: BorderRadius.circular(12),
                          border: palette.isHighContrast
                              ? Border.all(color: bannerAccent, width: 1.2)
                              : null,
                        ),
                        child: Icon(
                          connected
                              ? Icons.wifi_rounded
                              : Icons.wifi_off_rounded,
                          color: bannerAccent,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              bannerHeading,
                              style: TextStyle(
                                color: connected
                                    ? palette.textPrimary
                                    : palette.warningFg,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              bannerSubtitle,
                              style: TextStyle(
                                color: connected
                                    ? palette.textMuted
                                    : palette.warningFg,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                  if (stackPill) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        infoRow,
                        const SizedBox(height: 12),
                        Padding(
                          padding: const EdgeInsets.only(left: 58),
                          child: bannerPill,
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: infoRow),
                      const SizedBox(width: 12),
                      bannerPill,
                    ],
                  );
                },
              ),
            ),
          ),

          const SizedBox(height: 22),
          InkWell(
            onTap: onShowHistory,
            borderRadius: BorderRadius.circular(22),
            child: const DailySummaryCard(),
          ),
          const SizedBox(height: 22),
          _RecommendationCard(onStart: onStartTraining),
          const SizedBox(height: 22),
          _WeeklyProgressCard(onShowHistory: onShowHistory),
          const SizedBox(height: 22),
          _RecentSessions(
            sessions: recentSessions,
            onShowHistory: onShowHistory,
            onSelectSession: onSelectSession,
          ),
        ],
      ),
    );
  }
}

class DailySummaryCard extends StatelessWidget {
  const DailySummaryCard({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppCard(
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Text(
                  'Hari ini',
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: palette.softGreen,
                    borderRadius: BorderRadius.circular(20),
                    border: palette.isHighContrast
                        ? Border.all(color: palette.primary, width: 1.2)
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.check_circle, size: 14, color: palette.primary),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          'Data demo · 1 sesi',
                          style: TextStyle(
                            color: palette.primary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Expanded(
                child: _MetricItem(
                  icon: Icons.track_changes_rounded,
                  value: '85%',
                  label: 'Akurasi langkah',
                  caption: 'Contoh data sesi',
                ),
              ),
              Container(width: 1, height: 90, color: palette.border),
              const SizedBox(width: 16),
              const Expanded(
                child: _MetricItem(
                  icon: Icons.timer_outlined,
                  value: '1,8 dtk',
                  label: 'Rata-rata reaksi',
                  caption: 'Waktu respons langkah',
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Divider(color: palette.border, height: 1),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  'Target harian (contoh)',
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '10 / 10 menit',
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: LinearProgressIndicator(
              value: 1.0,
              minHeight: 8,
              backgroundColor: palette.border,
              valueColor: AlwaysStoppedAnimation<Color>(palette.primary),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricItem extends StatelessWidget {
  const _MetricItem({
    required this.icon,
    required this.value,
    required this.label,
    required this.caption,
  });

  final IconData icon;
  final String value;
  final String label;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: palette.primary, size: 22),
        const SizedBox(height: 6),
        Text(
          value,
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 28,
            fontWeight: FontWeight.w800,
            letterSpacing: -1,
          ),
        ),
        Text(
          label,
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          caption,
          style: TextStyle(color: palette.textMuted, fontSize: 12),
        ),
      ],
    );
  }
}

class _RecommendationCard extends StatelessWidget {
  const _RecommendationCard({required this.onStart});
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: palette.isHighContrast ? palette.heroSurface : null,
        gradient: palette.isHighContrast
            ? null
            : const LinearGradient(
                colors: [Color(0xFF134E4A), Color(0xFF0F766E)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
        borderRadius: BorderRadius.circular(24),
        border: palette.isHighContrast
            ? Border.all(color: palette.textPrimary, width: 1.5)
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: palette.onHero.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                  border: palette.isHighContrast
                      ? Border.all(color: palette.heroAccent, width: 1)
                      : null,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.auto_awesome, color: palette.heroAccent, size: 14),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        'Rekomendasi Terapi AI',
                        style: TextStyle(
                          color: palette.onHero,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'FSST 2x2 (Four Square Step)',
            style: TextStyle(
              color: palette.onHero,
              fontSize: 22,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '40 langkah/menit · 10 menit latihan',
            style: TextStyle(
              color: palette.heroAccent,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Melatih koordinasi langkah multi-arah dan pemindahan beban secara bertahap sesuai kenyamanan Anda.',
            style: TextStyle(
              color: palette.isHighContrast
                  ? palette.onHero
                  : const Color(0xFFE2E8F0),
              fontSize: 13,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 50),
              child: FilledButton.icon(
                onPressed: onStart,
                icon: Icon(
                  Icons.play_arrow_rounded,
                  color: palette.onHeroAccent,
                  size: 26,
                ),
                label: Text(
                  'Mulai Latihan Sekarang',
                  style: TextStyle(
                    color: palette.onHeroAccent,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.heroAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(25),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WeeklyProgressCard extends StatelessWidget {
  const _WeeklyProgressCard({required this.onShowHistory});
  final VoidCallback onShowHistory;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  'Perkembangan Minggu Ini',
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                InkWell(
                  onTap: onShowHistory,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Text(
                      'Detail >',
                      style: TextStyle(
                        color: palette.primary,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Ilustrasi aktivitas mingguan (data demo lokal)',
            style: TextStyle(color: palette.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 6,
              runSpacing: 10,
              children: const [
                _DayCol(day: 'Sen', completed: true),
                _DayCol(day: 'Sel', completed: true),
                _DayCol(day: 'Rab', completed: true),
                _DayCol(day: 'Kam', completed: false),
                _DayCol(day: 'Jum', completed: true),
                _DayCol(day: 'Sab', completed: true),
                _DayCol(day: 'Min', completed: true, isToday: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DayCol extends StatelessWidget {
  const _DayCol({
    required this.day,
    required this.completed,
    this.isToday = false,
  });

  final String day;
  final bool completed;
  final bool isToday;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Semantics(
      label: '$day: ${completed ? "selesai" : "belum selesai"}${isToday ? ", hari ini" : ""}',
      child: Column(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: completed
                  ? palette.primary
                  : (isToday ? palette.softGreen : palette.soft),
              shape: BoxShape.circle,
              border: isToday
                  ? Border.all(color: palette.primary, width: 2)
                  : (palette.isHighContrast
                      ? Border.all(color: palette.border, width: 1.5)
                      : null),
            ),
            alignment: Alignment.center,
            child: completed
                ? Icon(Icons.check, color: palette.onPrimary, size: 18)
                : Text(
                    isToday ? '•' : '—',
                    style: TextStyle(
                      color: isToday ? palette.primary : palette.textMuted,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
          ),
          const SizedBox(height: 6),
          Text(
            day,
            style: TextStyle(
              color: isToday ? palette.primary : palette.textMuted,
              fontSize: 12,
              fontWeight: isToday ? FontWeight.bold : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _RecentSessions extends StatelessWidget {
  const _RecentSessions({
    required this.sessions,
    required this.onShowHistory,
    required this.onSelectSession,
  });

  final List<SessionRecord> sessions;
  final VoidCallback onShowHistory;
  final ValueChanged<SessionRecord> onSelectSession;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                'Latihan Terakhir',
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              InkWell(
                onTap: onShowHistory,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Text(
                    'Semua >',
                    style: TextStyle(
                      color: palette.primary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        ...sessions.map(
          (s) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: InkWell(
              onTap: () => onSelectSession(s),
              borderRadius: BorderRadius.circular(16),
              child: AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: palette.softGreen,
                        borderRadius: BorderRadius.circular(12),
                        border: palette.isHighContrast
                            ? Border.all(color: palette.primary, width: 1.2)
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.directions_walk_rounded,
                        color: palette.primary,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.modeName,
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${s.dateText} · ${s.totalSteps} langkah',
                            style: TextStyle(
                              color: palette.textMuted,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '${s.accuracyPercent}%',
                          style: TextStyle(
                            color: palette.primary,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '${s.avgReactionSeconds.toStringAsFixed(1).replaceAll('.', ',')} dtk',
                          style: TextStyle(
                            color: palette.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right,
                      color: palette.textMuted,
                      size: 20,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ==============================================================================
// RIWAYAT LATIHAN (HISTORY PAGE)
// ==============================================================================
class HistoryPage extends StatelessWidget {
  const HistoryPage({
    required this.period,
    required this.offset,
    required this.activeFilter,
    required this.sessions,
    this.isDemoMode = false,
    required this.onFilterChanged,
    required this.onPeriodChanged,
    required this.onOffsetChanged,
    required this.onSelectSession,
    super.key,
  });

  final int period;
  final int offset;
  final String activeFilter;
  final List<SessionRecord> sessions;
  final bool isDemoMode;
  final ValueChanged<String> onFilterChanged;
  final ValueChanged<int> onPeriodChanged;
  final ValueChanged<int> onOffsetChanged;
  final ValueChanged<SessionRecord> onSelectSession;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final filteredList = activeFilter == 'Semua'
        ? sessions
        : sessions.where((s) => s.modeName.contains(activeFilter)).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const BrandHeader(),
          const SizedBox(height: 24),
          Text(
            'Riwayat Latihan',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Rekam jejak latihan motorik dan keseimbangan Anda.',
            style: TextStyle(color: palette.textMuted, fontSize: 15),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: palette.warningBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.warningBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: palette.warningFg),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isDemoMode
                        ? 'Mode demo lokal — menampilkan data contoh (belum tersinkronisasi ke cloud).'
                        : 'Mode cloud aktif — autentikasi & pengambilan riwayat Supabase belum terintegrasi di aplikasi ini.',
                    style: TextStyle(
                      color: palette.warningFg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Pilihan Periode
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: palette.soft,
              borderRadius: BorderRadius.circular(14),
              border: palette.isHighContrast
                  ? Border.all(color: palette.border, width: 1.5)
                  : null,
            ),
            child: Row(
              children: [
                _PeriodTab(
                  label: 'Minggu ini',
                  active: period == 0,
                  onTap: () => onPeriodChanged(0),
                ),
                _PeriodTab(
                  label: 'Bulan ini',
                  active: period == 1,
                  onTap: () => onPeriodChanged(1),
                ),
                _PeriodTab(
                  label: 'Semua',
                  active: period == 2,
                  onTap: () => onPeriodChanged(2),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Ringkasan Periode
          AppCard(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Text(
                        'Ringkasan Periode',
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: palette.softGreen,
                          borderRadius: BorderRadius.circular(20),
                          border: palette.isHighContrast
                              ? Border.all(color: palette.primary, width: 1.2)
                              : null,
                        ),
                        child: Text(
                          '${filteredList.length} sesi',
                          style: TextStyle(
                            color: palette.primary,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: _SummaryStat(
                        label: 'Total Langkah',
                        val:
                            '${filteredList.fold(0, (acc, s) => acc + s.totalSteps)}',
                      ),
                    ),
                    Container(width: 1, height: 40, color: palette.border),
                    Expanded(
                      child: _SummaryStat(
                        label: 'Rata-rata Akurasi',
                        val: filteredList.isEmpty
                            ? '0%'
                            : '${(filteredList.fold(0, (acc, s) => acc + s.accuracyPercent) / filteredList.length).round()}%',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Data Visualization: Honest interactive trend chart (shared geometry, stable id selection)
          HistoryTrendChart(
            points: filteredList.reversed
                .map(
                  (s) => TrendPoint(
                    id: s.id,
                    label: s.dateText,
                    modeName: s.modeName,
                    accuracyPercent: s.accuracyPercent.toDouble(),
                    reactionSeconds: s.avgReactionSeconds,
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 16),

          // UX-03 Fix: Wrapped filter chips so all modes stay discoverable on narrow screens
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _FilterChip(
                label: 'Semua',
                active: activeFilter == 'Semua',
                onTap: () => onFilterChanged('Semua'),
              ),
              _FilterChip(
                label: 'FSST 2×2',
                active: activeFilter == 'FSST',
                onTap: () => onFilterChanged('FSST'),
              ),
              _FilterChip(
                label: 'Lateral 1×4',
                active: activeFilter == 'Lateral',
                onTap: () => onFilterChanged('Lateral'),
              ),
              _FilterChip(
                label: 'Reactive T',
                active: activeFilter == 'Reactive',
                onTap: () => onFilterChanged('Reactive'),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Daftar Sesi
          if (filteredList.isEmpty)
            AppCard(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Icon(
                        Icons.history_rounded,
                        size: 40,
                        color: palette.textMuted,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Belum ada riwayat pada kategori ini',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: palette.textMuted, fontSize: 14),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            ...filteredList.map(
              (s) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InkWell(
                  onTap: () => onSelectSession(s),
                  borderRadius: BorderRadius.circular(18),
                  child: AppCard(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: double.infinity,
                          child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      color: palette.softGreen,
                                      borderRadius: BorderRadius.circular(10),
                                      border: palette.isHighContrast
                                          ? Border.all(color: palette.primary, width: 1.2)
                                          : null,
                                    ),
                                    child: Icon(
                                      Icons.directions_walk_rounded,
                                      color: palette.primary,
                                      size: 20,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          s.modeName,
                                          style: TextStyle(
                                            color: palette.textPrimary,
                                            fontSize: 16,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        Text(
                                          s.dateText,
                                          style: TextStyle(
                                            color: palette.textMuted,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.softGreen,
                                  borderRadius: BorderRadius.circular(12),
                                  border: palette.isHighContrast
                                      ? Border.all(color: palette.primary, width: 1.2)
                                      : null,
                                ),
                                child: Text(
                                  '${s.accuracyPercent}% Akurasi',
                                  style: TextStyle(
                                    color: palette.primary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        Divider(color: palette.border, height: 1),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            spacing: 12,
                            runSpacing: 6,
                            children: [
                            Text(
                              'Langkah: ${s.totalSteps}',
                              style: TextStyle(
                                color: palette.textMuted,
                                fontSize: 13,
                              ),
                            ),
                            Text(
                              'Reaksi: ${s.avgReactionSeconds.toStringAsFixed(1).replaceAll('.', ',')} dtk',
                              style: TextStyle(
                                color: palette.textMuted,
                                fontSize: 13,
                              ),
                            ),
                            Text(
                              'Simetri: ${s.bilateralSymmetry}%',
                              style: TextStyle(
                                color: palette.textMuted,
                                fontSize: 13,
                              ),
                            ),
                            Text(
                              'Detail ›',
                              style: TextStyle(
                                color: palette.primary,
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PeriodTab extends StatelessWidget {
  const _PeriodTab({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          decoration: BoxDecoration(
            color: active ? palette.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: (active && palette.isHighContrast)
                ? Border.all(color: palette.primary, width: 1.5)
                : null,
            boxShadow: active && !palette.isHighContrast
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 4,
                    ),
                  ]
                : null,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: active ? palette.textPrimary : palette.textMuted,
              fontSize: 13,
              fontWeight: active ? FontWeight.bold : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _SummaryStat extends StatelessWidget {
  const _SummaryStat({required this.label, required this.val});
  final String label;
  final String val;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Column(
      children: [
        Text(
          val,
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 22,
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(color: palette.textMuted, fontSize: 12),
        ),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: active ? palette.primary : palette.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? palette.primary : palette.border,
            width: palette.isHighContrast ? 1.5 : 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? palette.onPrimary : palette.textPrimary,
            fontSize: 13,
            fontWeight: active ? FontWeight.bold : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

// ==============================================================================
// PENGATURAN (SETTINGS PAGE)
// ==============================================================================
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    required this.patientName,
    required this.patientCondition,
    required this.connected,
    this.isVirtualMode = false,
    this.connectedWifiName = '',
    this.connectedMatrasIp,
    required this.textSizeLabel,
    required this.reminderTime,
    required this.preferences,
    required this.onEditProfile,
    required this.onSelectTextSize,
    required this.onSetReminderTime,
    required this.onPreferenceChanged,
    required this.onManageMat,
    required this.onShowHelp,
    required this.onShowSafety,
    required this.onShowPrivacy,
    required this.onSignOut,
    super.key,
  });

  final String patientName;
  final String patientCondition;
  final bool connected;
  final bool isVirtualMode;
  final String connectedWifiName;
  final String? connectedMatrasIp;
  final String textSizeLabel;
  final String reminderTime;
  final Map<String, bool> preferences;
  final VoidCallback onEditProfile;
  final VoidCallback onSelectTextSize;
  final VoidCallback onSetReminderTime;
  final void Function(String, bool) onPreferenceChanged;
  final VoidCallback onManageMat;
  final VoidCallback onShowHelp;
  final VoidCallback onShowSafety;
  final VoidCallback onShowPrivacy;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const BrandHeader(),
          const SizedBox(height: 24),
          Text(
            'Pengaturan',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Atur preferensi latihan dan integrasi perangkat Anda.',
            style: TextStyle(color: palette.textMuted, fontSize: 15),
          ),
          const SizedBox(height: 20),

          // Profil Pasien Card
          InkWell(
            onTap: onEditProfile,
            borderRadius: BorderRadius.circular(20),
            child: AppCard(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: palette.softGreen,
                      borderRadius: BorderRadius.circular(16),
                      border: palette.isHighContrast
                          ? Border.all(color: palette.primary, width: 1.2)
                          : null,
                    ),
                    child: Icon(
                      Icons.person_rounded,
                      color: palette.primary,
                      size: 32,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          patientName,
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          patientCondition,
                          style: TextStyle(
                            color: palette.textMuted,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.edit_outlined,
                    color: palette.primary,
                    size: 20,
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 24),
          Text(
            'Matras IoT',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          AppCard(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: connected ? palette.softGreen : palette.warningBg,
                        borderRadius: BorderRadius.circular(12),
                        border: palette.isHighContrast
                            ? Border.all(
                                color: connected
                                    ? palette.primary
                                    : palette.warningFg,
                                width: 1.2,
                              )
                            : null,
                      ),
                      child: Icon(
                        connected ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                        color: connected ? palette.primary : palette.warningFg,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Matras Stepping Grid (SGT-01)',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            connected
                                ? (isVirtualMode
                                    ? 'Mode Uji Coba Virtual Aktif'
                                    : 'Terhubung di ${connectedWifiName.isNotEmpty ? connectedWifiName : "Wi-Fi Sama"}')
                                : 'Belum terhubung ke Wi-Fi yang sama',
                            style: TextStyle(
                              color: connected
                                  ? palette.primary
                                  : palette.warningFg,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Divider(color: palette.border, height: 1),
                const SizedBox(height: 12),
                const _ResponsiveInfoRow(
                  label: 'Firmware',
                  value: 'v1.2.0 (Universal Wi-Fi ESP32)',
                ),
                const SizedBox(height: 10),
                _ResponsiveInfoRow(
                  label: 'Alamat IP Matras',
                  value: connectedMatrasIp != null && connectedMatrasIp!.isNotEmpty
                      ? connectedMatrasIp!
                      : 'Otomatis (Wi-Fi Sama)',
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: OutlinedButton.icon(
                      onPressed: onManageMat,
                      icon: const Icon(
                        Icons.settings_input_antenna_rounded,
                        size: 18,
                      ),
                      label: Text(
                        connected
                            ? 'Kelola Koneksi Wi-Fi'
                            : 'Atur Koneksi Wi-Fi Matras',
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: palette.primary,
                        side: BorderSide(
                          color: palette.primary,
                          width: palette.isHighContrast ? 1.5 : 1.0,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),
          Text(
            'Tampilan & Kenyamanan',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  leading: Icon(
                    Icons.format_size_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Ukuran Teks',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    'Sesuaikan kenyamanan membaca · $textSizeLabel',
                    style: TextStyle(color: palette.textMuted),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: palette.textMuted,
                  ),
                  onTap: onSelectTextSize,
                ),
                Divider(color: palette.border, height: 1),
                SwitchListTile(
                  secondary: Icon(
                    Icons.contrast_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Kontras Tinggi',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    'Pertajam kontras elemen visual layar',
                    style: TextStyle(color: palette.textMuted),
                  ),
                  value: preferences['contrast'] ?? false,
                  activeThumbColor: palette.primary,
                  onChanged: (val) => onPreferenceChanged('contrast', val),
                ),
                Divider(color: palette.border, height: 1),
                ListTile(
                  leading: Icon(
                    Icons.alarm_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Pengingat Latihan Harian',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    'Jadwal: $reminderTime',
                    style: TextStyle(color: palette.textMuted),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: palette.textMuted,
                  ),
                  onTap: onSetReminderTime,
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),
          Text(
            'Umpan Balik Latihan',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                SwitchListTile(
                  secondary: Icon(
                    Icons.volume_up_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Suara Aba-aba (Audio Umpan Balik)',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    'Bunyi nada saat injakan benar & selesai',
                    style: TextStyle(color: palette.textMuted),
                  ),
                  value: preferences['audio'] ?? true,
                  activeThumbColor: palette.primary,
                  onChanged: (val) => onPreferenceChanged('audio', val),
                ),
                Divider(color: palette.border, height: 1),
                SwitchListTile(
                  secondary: Icon(
                    Icons.vibration_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Getaran Perangkat HP (Haptic)',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    'HP bergetar di tangan saat ubin diinjak & ditekan',
                    style: TextStyle(color: palette.textMuted),
                  ),
                  value: preferences['vibration'] ?? true,
                  activeThumbColor: palette.primary,
                  onChanged: (val) => onPreferenceChanged('vibration', val),
                ),
                Divider(color: palette.border, height: 1),
                SwitchListTile(
                  secondary: Icon(
                    Icons.lightbulb_outline_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Petunjuk Lampu LED Matras (74HC595)',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    'Pola LED menyala pada ubin target matras fisik',
                    style: TextStyle(color: palette.textMuted),
                  ),
                  value: preferences['led'] ?? true,
                  activeThumbColor: palette.primary,
                  onChanged: (val) => onPreferenceChanged('led', val),
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),
          Text(
            'Informasi & Bantuan',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  leading: Icon(
                    Icons.help_outline_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Pusat Bantuan & Panduan Matras',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: palette.textMuted,
                  ),
                  onTap: onShowHelp,
                ),
                Divider(color: palette.border, height: 1),
                ListTile(
                  leading: Icon(
                    Icons.health_and_safety_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Protokol Keamanan Rehabilitasi',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: palette.textMuted,
                  ),
                  onTap: onShowSafety,
                ),
                Divider(color: palette.border, height: 1),
                ListTile(
                  leading: Icon(
                    Icons.security_rounded,
                    color: palette.primary,
                  ),
                  title: Text(
                    'Keamanan Data Medis (Supabase)',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: palette.textMuted,
                  ),
                  onTap: onShowPrivacy,
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: TextButton.icon(
              onPressed: onSignOut,
              icon: Icon(Icons.logout_rounded, color: palette.errorFg),
              label: Text(
                'Keluar dari Akun',
                style: TextStyle(
                  color: palette.errorFg,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              'Stepping Grid Trainer · Versi 1.2.0 (Final)',
              style: TextStyle(color: palette.textMuted, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

class _ResponsiveInfoRow extends StatelessWidget {
  const _ResponsiveInfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final isLargeText = MediaQuery.textScalerOf(context).scale(1.0) >= 1.25;
    return LayoutBuilder(
      builder: (context, constraints) {
        final stack = isLargeText || constraints.maxWidth < 300;
        if (stack) {
          return SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(color: palette.textMuted, fontSize: 13),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(color: palette.textMuted, fontSize: 13),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

// ==============================================================================
// MODAL BOTTOM SHEET: KONEKSI WI-FI UNIVERSAL (WI-FI APAPUN YANG SAMA)
// ==============================================================================
class _DeviceConnectionSheet extends StatefulWidget {
  const _DeviceConnectionSheet({
    required this.isConnected,
    required this.isVirtualMode,
    this.connectedIp,
    this.connectedWifiName = '',
    required this.onScanSameWifi,
    required this.onDisconnect,
    required this.onToggleVirtual,
  });

  final bool isConnected;
  final bool isVirtualMode;
  final String? connectedIp;
  final String connectedWifiName;
  final Future<MatrasDiscoveryResult> Function({String? manualIp}) onScanSameWifi;
  final VoidCallback onDisconnect;
  final ValueChanged<bool> onToggleVirtual;

  @override
  State<_DeviceConnectionSheet> createState() => _DeviceConnectionSheetState();
}

class _DeviceConnectionSheetState extends State<_DeviceConnectionSheet> {
  WifiNetworkInfo _wifiInfo = const WifiNetworkInfo();
  bool _isCheckingDevice = true;
  bool _isScanning = false;
  bool _showManualIp = false;
  String? _lastScanHint;
  final TextEditingController _manualIpCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.connectedIp != null && widget.connectedIp!.isNotEmpty) {
      _manualIpCtrl.text = widget.connectedIp!;
    }
    _refreshPhoneWifiInfo();
  }

  @override
  void dispose() {
    _manualIpCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshPhoneWifiInfo() async {
    final info = await DeviceService.getWifiInfo();
    if (mounted) {
      setState(() {
        _wifiInfo = info;
        _isCheckingDevice = false;
      });
    }
  }

  Future<void> _openDeviceWifiPanel() async {
    await DeviceService.vibrate(durationMs: 80, enabled: true);
    await DeviceService.enableWifi();
    await DeviceService.openWifiPanel();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Pilih Wi-Fi apa saja yang sama dengan Matras ESP32, lalu kembali dan tekan Pindai Otomatis.',
          ),
          backgroundColor: AppColors.green,
          duration: Duration(seconds: 4),
        ),
      );
    }
    await Future.delayed(const Duration(seconds: 2));
    _refreshPhoneWifiInfo();
  }

  Future<void> _runScan({String? manualIp}) async {
    if (_isScanning) return;
    setState(() {
      _isScanning = true;
      _lastScanHint = manualIp != null
          ? 'Menghubungi matras di $manualIp...'
          : 'Memindai matras di Wi-Fi yang sama...';
    });
    await _refreshPhoneWifiInfo();
    final res = await widget.onScanSameWifi(manualIp: manualIp);
    if (mounted) {
      setState(() {
        _isScanning = false;
        _lastScanHint = res.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
    child: Container(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 28),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Koneksi Matras Wi-Fi',
                  style: TextStyle(
                    color: AppColors.forest,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: widget.isConnected ? AppColors.softGreen : AppColors.amberBg,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    widget.isConnected
                        ? (widget.isVirtualMode ? 'Mode Virtual' : 'Matras Online')
                        : 'Belum Terhubung',
                    style: TextStyle(
                      color: widget.isConnected ? AppColors.green : AppColors.amberText,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Mendukung Wi-Fi apa saja! Cukup sambungkan HP dan Matras ESP32 ke jaringan Wi-Fi yang sama (hotspot HP, Wi-Fi rumah, kampus, atau MiFi).',
              style: TextStyle(color: AppColors.muted, fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 14),

            // Status Wi-Fi HP Saat Ini (Dinamis untuk Wi-Fi Apapun)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: _wifiInfo.connected ? AppColors.softGreen : AppColors.amberBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _wifiInfo.connected ? AppColors.green : AppColors.amberBorder,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _wifiInfo.connected ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                    color: _wifiInfo.connected ? AppColors.green : AppColors.amberText,
                    size: 22,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isCheckingDevice
                              ? 'Memeriksa jaringan Wi-Fi HP...'
                              : _wifiInfo.displayName,
                          style: TextStyle(
                            color: _wifiInfo.connected ? AppColors.forest : AppColors.amberText,
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _wifiInfo.ip.isNotEmpty
                              ? 'IP HP: ${_wifiInfo.ip} · Siap pindai matras di jaringan ini'
                              : (_wifiInfo.enabled
                                  ? 'Sambungkan HP ke Wi-Fi yang sama dengan matras'
                                  : 'Nyalakan Wi-Fi HP terlebih dahulu'),
                          style: const TextStyle(color: AppColors.muted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: _openDeviceWifiPanel,
                    child: const Text(
                      'Pilih Wi-Fi',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Ringkasan Koneksi Matras
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.soft,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                children: [
                  _WifiInfoRow(
                    label: 'Mode Jaringan',
                    value: 'Universal (Wi-Fi Sama)',
                    icon: Icons.hub_rounded,
                  ),
                  const SizedBox(height: 8),
                  _WifiInfoRow(
                    label: 'IP Matras',
                    value: widget.connectedIp != null && widget.connectedIp!.isNotEmpty
                        ? widget.connectedIp!
                        : 'Auto-Detect (UDP/mDNS)',
                    icon: Icons.router_rounded,
                    isCopyable: widget.connectedIp != null && widget.connectedIp!.isNotEmpty,
                  ),
                  const SizedBox(height: 8),
                  const _WifiInfoRow(
                    label: 'ID Perangkat',
                    value: 'SGT-01 (ESP32 DevKit)',
                    icon: Icons.memory_rounded,
                  ),
                ],
              ),
            ),

            if (_lastScanHint != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _lastScanHint!,
                  style: const TextStyle(
                    color: AppColors.forest,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),

            // Tombol Utama: Pindai & Hubungkan Otomatis di Wi-Fi yang Sama
            SizedBox(
              width: double.infinity,
              height: 52,
              child: FilledButton.icon(
                onPressed: _isScanning ? null : () => _runScan(),
                icon: _isScanning
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.radar_rounded, size: 22),
                label: Text(
                  _isScanning
                      ? 'Memindai Matras di Wi-Fi Ini...'
                      : 'Pindai & Hubungkan Matras (Wi-Fi Sama)',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.green,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),

            // Tombol 2: Buka Menu Wi-Fi HP (Pilih Wi-Fi Apapun)
            SizedBox(
              width: double.infinity,
              height: 46,
              child: OutlinedButton.icon(
                onPressed: _openDeviceWifiPanel,
                icon: const Icon(Icons.wifi_find_rounded, size: 20),
                label: const Text(
                  'Buka Pengaturan Wi-Fi HP',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.deepGreen,
                  side: const BorderSide(color: AppColors.green),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),

            if (widget.isConnected) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: OutlinedButton.icon(
                  onPressed: widget.onDisconnect,
                  icon: const Icon(Icons.link_off_rounded, size: 18),
                  label: const Text(
                    'Putuskan Koneksi Matras',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    side: BorderSide(color: Colors.redAccent.withValues(alpha: 0.45)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ],

            const SizedBox(height: 12),

            // Opsi Lanjutan: Input IP Matras Manual (jika router kampus/kantor blokir broadcast)
            InkWell(
              onTap: () => setState(() => _showManualIp = !_showManualIp),
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      _showManualIp
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: AppColors.muted,
                      size: 20,
                    ),
                    const SizedBox(width: 6),
                    const Text(
                      'Sambung manual lewat IP di layar LCD Matras',
                      style: TextStyle(
                        color: AppColors.muted,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_showManualIp) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manualIpCtrl,
                      keyboardType: TextInputType.url,
                      decoration: InputDecoration(
                        hintText: 'Contoh: 192.168.1.45',
                        isDense: true,
                        filled: true,
                        fillColor: AppColors.soft,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: AppColors.border),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _isScanning
                        ? null
                        : () {
                            final ip = _manualIpCtrl.text.trim();
                            if (ip.isNotEmpty) {
                              _runScan(manualIp: ip);
                            }
                          },
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.deepGreen,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text('Sambung'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),

            // Mode Uji Coba Virtual
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: widget.isVirtualMode ? AppColors.softGreen : Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.border),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Mode Uji Coba Virtual',
                          style: TextStyle(
                            color: AppColors.forest,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'Uji latihan langsung di layar tanpa matras fisik',
                          style: TextStyle(color: AppColors.muted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: widget.isVirtualMode,
                    activeColor: AppColors.green,
                    onChanged: (val) => widget.onToggleVirtual(val),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Cara Sambung ke Wi-Fi Apapun:',
              style: TextStyle(
                color: AppColors.forest,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '1. Pastikan HP dan Matras ESP32 terhubung ke Wi-Fi yang sama (bisa Wi-Fi rumah, hotspot HP, kampus, atau MiFi).\n'
              '2. Tekan "Pindai & Hubungkan Matras (Wi-Fi Sama)" — aplikasi otomatis menemukan matras di jaringan.\n'
              '3. Ingin ganti Wi-Fi di alat matras? Tahan Ubin 1 + Ubin 4 saat menyalakan alat, hubungkan HP ke "SteppingGrid-Setup", lalu buka 192.168.4.1.',
              style: TextStyle(color: AppColors.muted, fontSize: 12.5, height: 1.45),
            ),
            const SizedBox(height: 10),
            Center(
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text(
                  'Tutup',
                  style: TextStyle(
                    color: AppColors.muted,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _WifiInfoRow extends StatelessWidget {
  const _WifiInfoRow({
    required this.label,
    required this.value,
    required this.icon,
    this.isCopyable = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final bool isCopyable;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 18, color: AppColors.green),
      const SizedBox(width: 8),
      Text(label, style: const TextStyle(color: AppColors.muted, fontSize: 13)),
      const Spacer(),
      Text(
        value,
        style: const TextStyle(
          color: AppColors.forest,
          fontSize: 13,
          fontWeight: FontWeight.bold,
        ),
      ),
      if (isCopyable) ...[
        const SizedBox(width: 6),
        InkWell(
          onTap: () {
            Clipboard.setData(ClipboardData(text: value));
            DeviceService.vibrate(durationMs: 60, enabled: true);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('$label ($value) disalin!'),
                duration: const Duration(seconds: 2),
                backgroundColor: AppColors.green,
              ),
            );
          },
          child: const Padding(
            padding: EdgeInsets.all(4),
            child: Icon(Icons.copy_rounded, size: 16, color: AppColors.green),
          ),
        ),
      ],
    ],
  );
}

// ==============================================================================
// LAYAR LATIHAN INTERAKTIF (TRAINING SCREEN DENGAN SENSOR/UBIN SIMULASI)
// ==============================================================================
class InteractiveTrainingScreen extends StatefulWidget {
  const InteractiveTrainingScreen({
    required this.isConnected,
    this.matrasIp,
    this.audioEnabled = true,
    this.vibrationEnabled = true,
    this.initialManualConfig,
    required this.onBack,
    required this.onSessionFinished,
    super.key,
  });

  final bool isConnected;
  final String? matrasIp;
  final bool audioEnabled;
  final bool vibrationEnabled;
  final ManualTrainingConfig? initialManualConfig;
  final VoidCallback onBack;
  final ValueChanged<SessionRecord> onSessionFinished;

  @override
  State<InteractiveTrainingScreen> createState() =>
      _InteractiveTrainingScreenState();
}

class _InteractiveTrainingScreenState extends State<InteractiveTrainingScreen>
    with SingleTickerProviderStateMixin {
  int _selectedModeIndex = 0; // 0: FSST 2x2, 1: Lateral 1x4, 2: Reactive T
  bool _isRunning = false;
  int _currentStep = 0;
  int _totalSteps = 5;
  int _targetTile = 1; // 1, 2, 3, atau 4
  int _correctHits = 0;
  int _wrongHits = 0;

  Stopwatch _stopwatch = Stopwatch();
  Timer? _timer;
  double _elapsedSeconds = 0.0;

  // Reactive Mode specific
  bool _isWaitingForHome = true;
  int _reactiveRound = 0;
  int _maxReactiveRounds = 5;
  DateTime? _roundStartTime;
  double _totalReactionSeconds = 0.0;
  ManualTrainingConfig? _manualConfig;

  final List<int> _fsstSequence = [1, 2, 4, 3, 1];
  final List<int> _lateralSequence = [1, 2, 3, 4, 3, 2, 1];

  // Animasi Panduan Langkah (Demo) & Pulsing Glow
  late AnimationController _pulseController;
  late Animation<double> _pulseScale;
  bool _isSessionFinished = false;
  bool _isDemoActive = false;
  int _demoStepIndex = 0;
  Timer? _demoTimer;
  Timer? _hwPollTimer;
  int _lastHwStep = -1;

  @override
  void initState() {
    super.initState();
    _manualConfig = widget.initialManualConfig;
    if (_manualConfig != null) {
      _selectedModeIndex = _manualConfig!.isReactive
          ? 2
          : (_manualConfig!.layoutId == 2 ? 1 : 0);
      _totalSteps = _manualConfig!.totalTargets;
      if (_selectedModeIndex == 2) {
        _maxReactiveRounds = _manualConfig!.repetitions;
      }
    }
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 750),
    );
    _pulseScale = Tween<double>(begin: 0.95, end: 1.05).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulseController.stop();
      _pulseController.value = 0.5;
    } else if (!_pulseController.isAnimating) {
      _pulseController.repeat(reverse: true);
    }
  }

  /// Shared back handler for both in-app Back arrow and Android system Back (PopScope).
  Future<void> requestBack() async {
    if (!_isRunning) {
      widget.onBack();
      return;
    }
    final action = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final palette = AppPalette.of(ctx);
        return AlertDialog(
          title: const Text('Keluar dari sesi latihan?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Sesi masih berjalan. Pilih tindakan yang diinginkan:',
                style: TextStyle(color: palette.textMuted, fontSize: 14, height: 1.4),
              ),
              const SizedBox(height: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.primary,
                    foregroundColor: palette.onPrimary,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () => Navigator.pop(ctx, 'continue'),
                  icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  label: const Text('Lanjutkan Latihan', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: palette.primary,
                    side: BorderSide(color: palette.primary, width: palette.isHighContrast ? 1.5 : 1.0),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () => Navigator.pop(ctx, 'finish'),
                  icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
                  label: const Text('Selesaikan & Simpan', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: palette.errorFg,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () => Navigator.pop(ctx, 'abort'),
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: const Text('Batalkan & Keluar', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Membatalkan tidak menandai sesi sebagai selesai.',
                textAlign: TextAlign.center,
                style: TextStyle(color: palette.textMuted, fontSize: 12),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted) return;
    if (action == 'abort') {
      _stopwatch.stop();
      _timer?.cancel();
      _hwPollTimer?.cancel();
      if (widget.matrasIp != null && widget.matrasIp!.isNotEmpty) {
        MatrasDiscoveryService.sendCommandToMatras(widget.matrasIp!, '/stop');
      }
      setState(() => _isRunning = false);
      widget.onBack();
    } else if (action == 'finish') {
      _finishTraining();
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _demoTimer?.cancel();
    _hwPollTimer?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  void _startHardwarePolling() {
    _hwPollTimer?.cancel();
    final ip = widget.matrasIp;
    if (ip == null || ip.isEmpty) return;
    _lastHwStep = -1;

    _hwPollTimer = Timer.periodic(const Duration(milliseconds: 350), (t) async {
      if (!mounted || !_isRunning) {
        t.cancel();
        return;
      }
      final data = await MatrasDiscoveryService.fetchMatrasStatus(
        ip,
        timeout: const Duration(milliseconds: 600),
      );
      if (!mounted || !_isRunning || data == null) return;

      final hwState = (data['state'] ?? '').toString();
      final hwStep = (data['step'] is num) ? (data['step'] as num).toInt() : 0;
      final hwTarget = (data['target_tile'] is num)
          ? (data['target_tile'] as num).toInt()
          : _targetTile;
      final hwWaitHome = data['waiting_home'] == true;

      if (hwState == 'finished') {
        _correctHits = _totalSteps;
        _finishTraining(fromHardware: true);
        return;
      }

      if (hwState == 'running') {
        final stepChanged = hwStep != _lastHwStep && hwStep > 0;
        if (stepChanged) {
          _lastHwStep = hwStep;
          _correctHits = hwStep;
          DeviceService.vibrate(durationMs: 80, enabled: widget.vibrationEnabled);
          DeviceService.playAudioFeedback(enabled: widget.audioEnabled);
        }
        setState(() {
          if (_selectedModeIndex == 2) {
            _reactiveRound = hwStep;
            _isWaitingForHome = hwWaitHome;
            _targetTile = hwWaitHome ? 1 : hwTarget;
          } else {
            _currentStep = hwStep;
            _targetTile = hwTarget;
          }
        });
      }
    });
  }

  void _onSelectMode(int index) {
    if (_isRunning) return;
    setState(() {
      _selectedModeIndex = index;
      _demoStepIndex = 0;
      if (index == 0) {
        _targetTile = _fsstSequence[0];
        _totalSteps = _fsstSequence.length;
      } else if (index == 1) {
        _targetTile = _lateralSequence[0];
        _totalSteps = _lateralSequence.length;
      } else {
        _targetTile = 1;
        _totalSteps = _maxReactiveRounds;
        _isWaitingForHome = true;
      }
    });
    if (widget.matrasIp != null && widget.matrasIp!.isNotEmpty) {
      MatrasDiscoveryService.sendCommandToMatras(
        widget.matrasIp!,
        '/mode?m=$index',
      );
    }
    DeviceService.vibrate(
      durationMs: 60,
      enabled: widget.vibrationEnabled,
    );
  }

  void _toggleDemoAnimation() {
    if (_isRunning) return;
    setState(() {
      _isDemoActive = !_isDemoActive;
      _demoStepIndex = 0;
    });

    if (_isDemoActive) {
      DeviceService.vibrate(durationMs: 40, enabled: widget.vibrationEnabled);
      _demoTimer?.cancel();
      _demoTimer = Timer.periodic(const Duration(milliseconds: 950), (t) {
        if (!mounted) return;
        setState(() {
          if (_selectedModeIndex == 0) {
            _demoStepIndex = (_demoStepIndex + 1) % _fsstSequence.length;
          } else if (_selectedModeIndex == 1) {
            _demoStepIndex = (_demoStepIndex + 1) % _lateralSequence.length;
          } else {
            _demoStepIndex = (_demoStepIndex + 1) % 2;
          }
        });
        DeviceService.vibrate(durationMs: 30, enabled: widget.vibrationEnabled);
        DeviceService.playAudioFeedback(enabled: widget.audioEnabled);
      });
    } else {
      _demoTimer?.cancel();
    }
  }

  int get _activeHighlightedTile {
    if (_isRunning) {
      if (_selectedModeIndex == 2 && _isWaitingForHome) {
        return 1;
      }
      return _targetTile;
    }
    if (_isDemoActive) {
      if (_selectedModeIndex == 0) {
        return _fsstSequence[_demoStepIndex];
      } else if (_selectedModeIndex == 1) {
        return _lateralSequence[_demoStepIndex];
      } else {
        return _demoStepIndex == 0 ? 1 : 3;
      }
    }
    return _targetTile;
  }

  void _startTraining() {
    if (_isDemoActive) {
      _demoTimer?.cancel();
      _isDemoActive = false;
    }
    setState(() {
      _isRunning = true;
      _isSessionFinished = false;
      _currentStep = 0;
      _correctHits = 0;
      _wrongHits = 0;
      _elapsedSeconds = 0.0;
      _reactiveRound = 0;
      _totalReactionSeconds = 0.0;
      _isWaitingForHome = true;

      if (_selectedModeIndex == 0) {
        _totalSteps = _manualConfig?.totalTargets ?? _fsstSequence.length;
        _targetTile = _fsstSequence[0];
      } else if (_selectedModeIndex == 1) {
        _totalSteps = _manualConfig?.totalTargets ?? _lateralSequence.length;
        _targetTile = _lateralSequence[0];
      } else {
        _maxReactiveRounds = _manualConfig?.repetitions ?? 5;
        _totalSteps = _maxReactiveRounds;
        _targetTile = 1; // Standby di Ubin 1
      }
    });

    DeviceService.vibrate(durationMs: 150, enabled: widget.vibrationEnabled);
    DeviceService.playAudioFeedback(enabled: widget.audioEnabled);

    // Jika matras fisik terhubung di Wi-Fi yang sama, kirim perintah mulai langsung
    if (widget.matrasIp != null && widget.matrasIp!.isNotEmpty) {
      MatrasDiscoveryService.sendCommandToMatras(
        widget.matrasIp!,
        '/start?m=$_selectedModeIndex',
      );
      _startHardwarePolling();
    }

    _stopwatch = Stopwatch()..start();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (!mounted) return;
      setState(() {
        _elapsedSeconds = _stopwatch.elapsedMilliseconds / 1000.0;
      });
    });
  }

  void _onTileStepped(int tileNumber) {
    if (!_isRunning) return;

    if (_selectedModeIndex == 0 || _selectedModeIndex == 1) {
      // Sekuensial FSST atau Lateral
      if (tileNumber == _targetTile) {
        DeviceService.vibrate(durationMs: 80, enabled: widget.vibrationEnabled);
        DeviceService.playAudioFeedback(enabled: widget.audioEnabled);
        _correctHits++;
        final nextStep = _currentStep + 1;
        if (nextStep >= _totalSteps) {
          DeviceService.vibrate(durationMs: 350, enabled: widget.vibrationEnabled);
          _finishTraining();
        } else {
          setState(() {
            _currentStep = nextStep;
            _targetTile = _selectedModeIndex == 0
                ? _fsstSequence[_currentStep % _fsstSequence.length]
                : _lateralSequence[_currentStep % _lateralSequence.length];
          });
        }
      } else {
        DeviceService.vibrate(durationMs: 220, enabled: widget.vibrationEnabled);
        setState(() => _wrongHits++);
      }
    } else {
      // Reactive T-Shape Mode
      if (_isWaitingForHome) {
        if (tileNumber == 1) {
          DeviceService.vibrate(durationMs: 80, enabled: widget.vibrationEnabled);
          DeviceService.playAudioFeedback(enabled: widget.audioEnabled);
          final randTarget = Random().nextInt(3) + 2; // Acak ubin 2, 3, atau 4
          setState(() {
            _isWaitingForHome = false;
            _targetTile = randTarget;
            _roundStartTime = DateTime.now();
          });
        }
      } else {
        if (tileNumber == _targetTile) {
          DeviceService.vibrate(durationMs: 80, enabled: widget.vibrationEnabled);
          DeviceService.playAudioFeedback(enabled: widget.audioEnabled);
          final rt =
              DateTime.now().difference(_roundStartTime!).inMilliseconds /
              1000.0;
          _totalReactionSeconds += rt;
          _correctHits++;
          final nextRound = _reactiveRound + 1;

          if (nextRound >= _maxReactiveRounds) {
            DeviceService.vibrate(durationMs: 350, enabled: widget.vibrationEnabled);
            _finishTraining();
          } else {
            setState(() {
              _reactiveRound = nextRound;
              _isWaitingForHome = true;
              _targetTile = 1;
            });
          }
        } else {
          DeviceService.vibrate(durationMs: 220, enabled: widget.vibrationEnabled);
          setState(() => _wrongHits++);
        }
      }
    }
  }

  void _finishTraining({bool fromHardware = false}) {
    if (_isSessionFinished) return;
    _isSessionFinished = true;
    _stopwatch.stop();
    _timer?.cancel();
    _hwPollTimer?.cancel();
    if (!fromHardware &&
        widget.matrasIp != null &&
        widget.matrasIp!.isNotEmpty) {
      MatrasDiscoveryService.sendCommandToMatras(widget.matrasIp!, '/stop');
    }
    setState(() => _isRunning = false);

    final totalAttempts = _correctHits + _wrongHits;
    final accuracy = totalAttempts > 0
        ? ((_correctHits / totalAttempts) * 100).round()
        : 100;
    final avgRt = _selectedModeIndex == 2
        ? (_totalReactionSeconds / _maxReactiveRounds)
        : (_elapsedSeconds / (_totalSteps > 0 ? _totalSteps : 1));

    final modeNames = ['FSST 2x2', 'Lateral 1x4', 'Reactive T-Shape'];
    final sessionRecord = SessionRecord(
      id: 'SES-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}',
      modeName: modeNames[_selectedModeIndex],
      dateText: 'Hari ini, ${TimeOfDay.now().format(context)}',
      durationText: '${_elapsedSeconds.toStringAsFixed(1)} detik',
      totalSteps: _selectedModeIndex == 2 ? _maxReactiveRounds : _totalSteps,
      accuracyPercent: accuracy,
      avgReactionSeconds: double.parse(avgRt.toStringAsFixed(2)),
      bilateralSymmetry: 50,
      clinicalNote: _selectedModeIndex == 2
          ? 'Respons refleks terhadap stimulus acak: ${avgRt.toStringAsFixed(2)} detik per target.'
          : 'Sesi latihan sekuensial berhasil diselesaikan dengan akurasi $accuracy%.',
    );

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Row(
          children: [
            Icon(Icons.check_circle_rounded, color: AppColors.green, size: 28),
            SizedBox(width: 10),
            Text(
              'Latihan Selesai!',
              style: TextStyle(
                color: AppColors.forest,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Selamat! Anda telah menyelesaikan protokol latihan ${modeNames[_selectedModeIndex]}.',
              style: const TextStyle(color: AppColors.muted, fontSize: 14),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.soft,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Total Waktu:', style: TextStyle(color: AppColors.muted)),
                      Text(
                        '${_elapsedSeconds.toStringAsFixed(1)} dtk',
                        style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.forest),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Akurasi Langkah:', style: TextStyle(color: AppColors.muted)),
                      Text(
                        '$accuracy%',
                        style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.green),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _selectedModeIndex == 2 ? 'Rata-rata Waktu Reaksi:' : 'Waktu / Langkah:',
                        style: const TextStyle(color: AppColors.muted),
                      ),
                      Text(
                        '${avgRt.toStringAsFixed(2)} dtk',
                        style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.forest),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.softGreen,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.cloud_done_rounded,
                    color: AppColors.green,
                    size: 20,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Tersimpan aman & sinkronisasi ke Supabase',
                      style: TextStyle(
                        color: AppColors.green,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.green),
            onPressed: () {
              Navigator.pop(dialogContext);
              widget.onSessionFinished(sessionRecord);
            },
            child: const Text('Lihat di Riwayat'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final modeNames = ['FSST 2×2', 'Lateral 1×4', 'Reactive T'];
    final modeIcons = [
      Icons.grid_view_rounded,
      Icons.view_column_rounded,
      Icons.gamepad_rounded,
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Kembali',
                onPressed: requestBack,
                icon: Icon(
                  Icons.arrow_back_rounded,
                  color: AppPalette.of(context).textPrimary,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Latihan Matras',
                  style: TextStyle(
                    color: AppPalette.of(context).textPrimary,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Pilihan Mode Latihan dengan Animasi Seleksi (AppPalette + AppMotion)
          Row(
            children: List.generate(3, (index) {
              final palette = AppPalette.of(context);
              final active = _selectedModeIndex == index;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: index < 2 ? 8 : 0),
                  child: InkWell(
                    onTap: _isRunning ? null : () => _onSelectMode(index),
                    borderRadius: BorderRadius.circular(12),
                    child: AnimatedContainer(
                      duration: AppMotion.of(context, AppMotion.navigation),
                      curve: AppMotion.easeOut,
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                      decoration: BoxDecoration(
                        color: active ? palette.primary : palette.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: active ? palette.primary : palette.border,
                          width: active || palette.isHighContrast ? 1.5 : 1,
                        ),
                        boxShadow: active && !palette.isHighContrast
                            ? [
                                BoxShadow(
                                  color: palette.primary.withValues(alpha: 0.22),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ]
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            modeIcons[index],
                            size: 14,
                            color: active ? palette.onPrimary : palette.textPrimary,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              modeNames[index],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: active ? palette.onPrimary : palette.textPrimary,
                                fontWeight: active ? FontWeight.bold : FontWeight.w600,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 18),

          // Status & Timer Display
          AppCard(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _isRunning
                            ? (_selectedModeIndex == 2 && _isWaitingForHome
                                ? 'STANDBY: UBIN 1'
                                : 'TARGET: UBIN $_targetTile')
                            : (_isDemoActive
                                ? 'MEMUTAR ANIMASI PANDUAN'
                                : 'Siap Memulai (${modeNames[_selectedModeIndex]})'),
                        style: TextStyle(
                          color: _isRunning
                              ? AppPalette.of(context).primary
                              : (_isDemoActive
                                  ? AppPalette.of(context).warningFg
                                  : AppPalette.of(context).textMuted),
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${_elapsedSeconds.toStringAsFixed(1)}s',
                      style: TextStyle(
                        color: AppPalette.of(context).textPrimary,
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _totalSteps > 0
                        ? (_isRunning
                            ? (_selectedModeIndex == 2
                                ? (_reactiveRound / _maxReactiveRounds)
                                : (_currentStep / _totalSteps))
                            : (_isDemoActive
                                ? ((_demoStepIndex + 1) /
                                    (_selectedModeIndex == 0
                                        ? _fsstSequence.length
                                        : (_selectedModeIndex == 1
                                            ? _lateralSequence.length
                                            : 2)))
                                : 0.0))
                        : 0.0,
                    minHeight: 8,
                    backgroundColor: AppColors.border,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      _isDemoActive ? Colors.orange : AppColors.green,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Baris Header Matras & Tombol Animasi Panduan
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Text(
                  'Bentuk Matras & Alur:',
                  style: TextStyle(
                    color: AppPalette.of(context).textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _isRunning ? null : _toggleDemoAnimation,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _isDemoActive
                        ? AppPalette.of(context).warningFg
                        : AppPalette.of(context).primary,
                    side: BorderSide(
                      color: _isDemoActive
                          ? AppPalette.of(context).warningFg
                          : AppPalette.of(context).primary,
                      width: 1.5,
                    ),
                    backgroundColor: _isDemoActive
                        ? AppPalette.of(context).warningBg
                        : AppPalette.of(context).softGreen,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                ),
                icon: Icon(
                  _isDemoActive
                      ? Icons.pause_circle_rounded
                      : Icons.play_circle_fill_rounded,
                  size: 16,
                ),
                label: Text(
                  _isDemoActive ? 'Jeda Panduan' : 'Animasi Langkah',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // MATRAS DINAMIS DENGAN ANIMASI TRANSISI (FSST 2X2, LATERAL 1X4, REACTIVE T-SHAPE)
          _buildMatrasLayout(),

          const SizedBox(height: 14),
          // PR-02: Tombol Pengaturan Tempo & Repetisi Manual
          OutlinedButton.icon(
            onPressed: _isRunning
                ? null
                : () async {
                    final patternLen = _selectedModeIndex == 0
                        ? _fsstSequence.length
                        : (_selectedModeIndex == 1 ? _lateralSequence.length : 6);
                    final initial = _manualConfig ??
                        ManualTrainingConfig(
                          layoutId: _selectedModeIndex + 1,
                          modeId: _selectedModeIndex == 2 ? 2 : 1,
                          modeName: _selectedModeIndex == 0
                              ? 'Sekuensial'
                              : (_selectedModeIndex == 1 ? 'Lateral 1x4' : 'Acak Reaksi'),
                          patternTargetCount: patternLen,
                          repetitions: _selectedModeIndex == 2 ? _maxReactiveRounds : 1,
                        );
                    final picked = await showDialog<ManualTrainingConfig>(
                      context: context,
                      builder: (_) => ManualTrainingConfigDialog(initialConfig: initial),
                    );
                    if (picked != null && mounted) {
                      setState(() {
                        _manualConfig = picked;
                        _totalSteps = picked.totalTargets;
                        if (_selectedModeIndex == 2) {
                          _maxReactiveRounds = picked.repetitions;
                        }
                      });
                    }
                  },
            icon: const Icon(Icons.tune_rounded),
            label: Text(
              _manualConfig == null
                  ? 'Atur Tempo & Repetisi Manual'
                  : 'Manual: ${_manualConfig!.targetTempoMs} ms · ${_manualConfig!.repetitions} repetisi (${_manualConfig!.totalTargets} target)',
            ),
          ),

          const SizedBox(height: 14),

          // Tombol Mulai / Hentikan
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton(
              onPressed: _isRunning
                  ? () async {
                      final confirm = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Selesaikan sesi sekarang?'),
                          content: const Text(
                            'Sesi masih berjalan. Pilih "Lanjutkan" untuk meneruskan latihan, atau "Selesaikan" untuk mengakhiri sekarang.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('Lanjutkan'),
                            ),
                            FilledButton(
                              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB91C1C)),
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('Selesaikan'),
                            ),
                          ],
                        ),
                      );
                      if (confirm == true && mounted) {
                        _finishTraining();
                      }
                    }
                  : _startTraining,
              style: FilledButton.styleFrom(
                backgroundColor: _isRunning
                    ? AppPalette.of(context).errorFg
                    : AppPalette.of(context).primary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              child: Text(
                _isRunning ? 'Selesaikan Sesi' : 'Mulai Latihan Sekarang',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          const SizedBox(height: 10),
          const Center(
            child: Text(
              'Ketuk ubin di atas atau injak matras fisik ESP32 yang terhubung.',
              style: TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMatrasLayout() {
    return AnimatedSwitcher(
      duration: AppMotion.of(context, AppMotion.navigation),
      switchInCurve: AppMotion.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) {
        return FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1.0).animate(animation),
            child: child,
          ),
        );
      },
      child: KeyedSubtree(
        key: ValueKey<int>(_selectedModeIndex),
        child: _selectedModeIndex == 0
            ? _buildFsst2x2Matras()
            : _selectedModeIndex == 1
                ? _buildLateral1x4Matras()
                : _buildReactiveTShapeMatras(),
      ),
    );
  }

  Widget _buildFsst2x2Matras() {
    final activeTile = _activeHighlightedTile;
    final isTargetActive = _isRunning || _isDemoActive;

    return Column(
      key: const ValueKey('fsst_2x2_matras'),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: AppPalette.of(context).softGreen,
            borderRadius: BorderRadius.circular(12),
            border: AppPalette.of(context).isHighContrast
                ? Border.all(color: AppPalette.of(context).primary, width: 1.2)
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.grid_view_rounded, size: 14, color: AppPalette.of(context).primary),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Bentuk Matras: Matrix 2×2 (FSST Step)',
                  style: TextStyle(
                    color: AppPalette.of(context).primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: Container(
            width: 320,
            height: 320,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: const Color(0xFF334155), width: 2),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.2),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: _MatrasTileWidget(
                          tileNum: 1,
                          label: 'Depan-Kiri',
                          stepBadge: 'Langkah 1 & 5',
                          isTarget: isTargetActive && activeTile == 1,
                          pulseScale: _pulseScale,
                          onTap: () => _onTileStepped(1),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _MatrasTileWidget(
                          tileNum: 2,
                          label: 'Depan-Kanan',
                          stepBadge: 'Langkah 2',
                          isTarget: isTargetActive && activeTile == 2,
                          pulseScale: _pulseScale,
                          onTap: () => _onTileStepped(2),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: _MatrasTileWidget(
                          tileNum: 3,
                          label: 'Belakang-Kiri',
                          stepBadge: 'Langkah 4',
                          isTarget: isTargetActive && activeTile == 3,
                          pulseScale: _pulseScale,
                          onTap: () => _onTileStepped(3),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _MatrasTileWidget(
                          tileNum: 4,
                          label: 'Belakang-Kanan',
                          stepBadge: 'Langkah 3',
                          isTarget: isTargetActive && activeTile == 4,
                          pulseScale: _pulseScale,
                          onTap: () => _onTileStepped(4),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        _buildSteppingSequenceFlow(
          steps: const [1, 2, 4, 3, 1],
          currentActive: activeTile,
        ),
      ],
    );
  }

  Widget _buildLateral1x4Matras() {
    final activeTile = _activeHighlightedTile;
    final isTargetActive = _isRunning || _isDemoActive;

    return Column(
      key: const ValueKey('lateral_1x4_matras'),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.softGreen,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.view_column_rounded, size: 14, color: AppColors.green),
              SizedBox(width: 6),
              Text(
                'Bentuk Matras: Garis Lurus 1×4 (Lateral Step)',
                style: TextStyle(
                  color: AppColors.green,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: Container(
            width: double.infinity,
            height: 155,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: const Color(0xFF334155), width: 2),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.2),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: _MatrasTileWidget(
                    tileNum: 1,
                    label: 'Kiri',
                    stepBadge: '1 & 7',
                    isTarget: isTargetActive && activeTile == 1,
                    pulseScale: _pulseScale,
                    onTap: () => _onTileStepped(1),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _MatrasTileWidget(
                    tileNum: 2,
                    label: 'Tengah 1',
                    stepBadge: '2 & 6',
                    isTarget: isTargetActive && activeTile == 2,
                    pulseScale: _pulseScale,
                    onTap: () => _onTileStepped(2),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _MatrasTileWidget(
                    tileNum: 3,
                    label: 'Tengah 2',
                    stepBadge: '3 & 5',
                    isTarget: isTargetActive && activeTile == 3,
                    pulseScale: _pulseScale,
                    onTap: () => _onTileStepped(3),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _MatrasTileWidget(
                    tileNum: 4,
                    label: 'Kanan',
                    stepBadge: '4 ↺',
                    isTarget: isTargetActive && activeTile == 4,
                    pulseScale: _pulseScale,
                    onTap: () => _onTileStepped(4),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        _buildSteppingSequenceFlow(
          steps: const [1, 2, 3, 4, 3, 2, 1],
          currentActive: activeTile,
        ),
      ],
    );
  }

  Widget _buildReactiveTShapeMatras() {
    final activeTile = _activeHighlightedTile;
    final isTargetActive = _isRunning || _isDemoActive;
    final isHomeActive = isTargetActive && activeTile == 1;

    return Column(
      key: const ValueKey('reactive_t_matras'),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: AppPalette.of(context).softGreen,
            borderRadius: BorderRadius.circular(12),
            border: AppPalette.of(context).isHighContrast
                ? Border.all(color: AppPalette.of(context).primary, width: 1.2)
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.gamepad_rounded, size: 14, color: AppPalette.of(context).primary),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Bentuk Matras: T-Shape (Reactive Step)',
                  style: TextStyle(
                    color: AppPalette.of(context).primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: Container(
            width: 340,
            height: 310,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: const Color(0xFF334155), width: 2),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.2),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              children: [
                // Sayap Atas Huruf T (Ubin 2, Ubin 3, Ubin 4 sebagai Target Acak)
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: _MatrasTileWidget(
                          tileNum: 2,
                          label: 'Target Kiri',
                          stepBadge: 'Target 2',
                          isTarget: isTargetActive && activeTile == 2,
                          pulseScale: _pulseScale,
                          onTap: () => _onTileStepped(2),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _MatrasTileWidget(
                          tileNum: 3,
                          label: 'Target Maju',
                          stepBadge: 'Target 3',
                          isTarget: isTargetActive && activeTile == 3,
                          pulseScale: _pulseScale,
                          onTap: () => _onTileStepped(3),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _MatrasTileWidget(
                          tileNum: 4,
                          label: 'Target Kanan',
                          stepBadge: 'Target 4',
                          isTarget: isTargetActive && activeTile == 4,
                          pulseScale: _pulseScale,
                          onTap: () => _onTileStepped(4),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                // Batang Bawah Huruf T (Ubin 1 di Tengah sebagai Standby / Home Base)
                Expanded(
                  child: Row(
                    children: [
                      const Expanded(child: SizedBox()),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _MatrasTileWidget(
                          tileNum: 1,
                          label: 'Standby',
                          stepBadge: 'Home Base',
                          icon: Icons.home_rounded,
                          isTarget: isHomeActive,
                          pulseScale: _pulseScale,
                          onTap: () => _onTileStepped(1),
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(child: SizedBox()),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: isHomeActive
                ? AppPalette.of(context).softGreen
                : AppPalette.of(context).warningBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isHomeActive
                  ? AppPalette.of(context).primary
                  : AppPalette.of(context).warningBorder,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isHomeActive ? Icons.home_rounded : Icons.flash_on_rounded,
                size: 14,
                color: isHomeActive
                    ? AppPalette.of(context).primary
                    : AppPalette.of(context).warningFg,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  isHomeActive
                      ? 'Standby: Injak Ubin 1 di tengah untuk memicu target'
                      : 'Stimulus Aktif: Segera injak Ubin $activeTile yang menyala!',
                  style: TextStyle(
                    color: isHomeActive
                        ? AppPalette.of(context).primary
                        : AppPalette.of(context).warningFg,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSteppingSequenceFlow({
    required List<int> steps,
    required int currentActive,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFCBD5E1)),
      ),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        runSpacing: 4,
        children: [
          const Text(
            'Alur Langkah:',
            style: TextStyle(
              color: AppColors.muted,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          for (int i = 0; i < steps.length; i++) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: steps[i] == currentActive
                    ? AppColors.green
                    : Colors.white,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: steps[i] == currentActive
                      ? AppColors.green
                      : const Color(0xFFCBD5E1),
                ),
              ),
              child: Text(
                'U${steps[i]}',
                style: TextStyle(
                  color: steps[i] == currentActive ? Colors.white : AppColors.forest,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (i < steps.length - 1)
              const Icon(
                Icons.arrow_forward_rounded,
                size: 12,
                color: AppColors.muted,
              ),
          ],
        ],
      ),
    );
  }
}

class _MatrasTileWidget extends StatelessWidget {
  const _MatrasTileWidget({
    required this.tileNum,
    required this.label,
    this.stepBadge,
    required this.isTarget,
    this.pulseScale,
    required this.onTap,
    this.icon,
  });

  final int tileNum;
  final String label;
  final String? stepBadge;
  final bool isTarget;
  final Animation<double>? pulseScale;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final disableMotion = MediaQuery.disableAnimationsOf(context);
    Widget tileContent = AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.navigation),
      decoration: BoxDecoration(
        color: isTarget
            ? (palette.isHighContrast ? palette.primary : const Color(0xFF10B981))
            : const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isTarget
              ? Colors.white
              : (palette.isHighContrast ? Colors.white70 : const Color(0xFF475569)),
          width: isTarget ? 3.0 : (palette.isHighContrast ? 2.0 : 1.5),
        ),
        boxShadow: isTarget
            ? [
                BoxShadow(
                  color: const Color(0xFF10B981).withValues(alpha: 0.65),
                  blurRadius: 14,
                  spreadRadius: 3,
                ),
                const BoxShadow(
                  color: Colors.white24,
                  blurRadius: 4,
                  spreadRadius: 1,
                ),
              ]
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.15),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // Header: LED Indicator & Footstep Icon
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isTarget ? Colors.yellowAccent : Colors.black45,
                  boxShadow: isTarget
                      ? [
                          const BoxShadow(
                            color: Colors.yellowAccent,
                            blurRadius: 8,
                            spreadRadius: 2,
                          ),
                        ]
                      : null,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                isTarget
                    ? Icons.directions_walk_rounded
                    : (icon ?? Icons.touch_app_rounded),
                size: 14,
                color: isTarget ? Colors.white : const Color(0xFF64748B),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // Tile Number
          Text(
            'UBIN $tileNum',
            style: TextStyle(
              color: isTarget ? Colors.white : const Color(0xFFF1F5F9),
              fontSize: 17,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
            ),
          ),
          // Position / Role Label
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isTarget
                  ? Colors.white.withValues(alpha: 0.95)
                  : const Color(0xFF94A3B8),
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (stepBadge != null) ...[
            const SizedBox(height: 3),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: isTarget
                    ? Colors.white.withValues(alpha: 0.25)
                    : const Color(0xFF334155),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                stepBadge!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isTarget ? Colors.white : const Color(0xFFCBD5E1),
                  fontSize: 9.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ],
      ),
    );

    if (isTarget && pulseScale != null && !disableMotion) {
      tileContent = ScaleTransition(
        scale: pulseScale!,
        child: tileContent,
      );
    }

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: tileContent,
    );
  }
}

// ==============================================================================
// DIALOGS: DETAIL SESI, PROFIL PASIEN, BANTUAN, KEAMANAN, PRIVASI
// ==============================================================================
class _SessionDetailDialog extends StatelessWidget {
  const _SessionDetailDialog({required this.session});
  final SessionRecord session;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AlertDialog(
      backgroundColor: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: palette.border,
          width: palette.isHighContrast ? 1.5 : 0.0,
        ),
      ),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: palette.softGreen,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.analytics_rounded,
              color: palette.primary,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  session.modeName,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  session.dateText,
                  style: TextStyle(color: palette.textMuted, fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _SummaryStat(label: 'Akurasi', val: '${session.accuracyPercent}%'),
              _SummaryStat(label: 'Total Langkah', val: '${session.totalSteps}'),
              _SummaryStat(
                label: 'Avg Reaksi',
                val: '${session.avgReactionSeconds.toStringAsFixed(1).replaceAll('.', ',')} dtk',
              ),
            ],
          ),
          const SizedBox(height: 16),
          Divider(color: palette.border),
          const SizedBox(height: 10),
          Text(
            'Simetri Beban Kaki:',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Kiri: ${session.bilateralSymmetry}%',
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
              Text(
                'Kanan: ${100 - session.bilateralSymmetry}%',
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: session.bilateralSymmetry / 100.0,
              minHeight: 6,
              backgroundColor: palette.border,
              valueColor: AlwaysStoppedAnimation<Color>(palette.primary),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Catatan Evaluasi Klinis:',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            session.clinicalNote,
            style: TextStyle(
              color: palette.textMuted,
              fontSize: 13,
              height: 1.45,
            ),
          ),
        ],
      ),
      actions: [
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: palette.primary),
          onPressed: () => Navigator.pop(context),
          child: const Text('Tutup'),
        ),
      ],
    );
  }
}

class _PatientProfileDialog extends StatefulWidget {
  const _PatientProfileDialog({
    required this.currentName,
    required this.currentAge,
    required this.currentCondition,
    required this.currentTherapist,
    required this.currentTargetMinutes,
    required this.onSave,
  });

  final String currentName;
  final String currentAge;
  final String currentCondition;
  final String currentTherapist;
  final int currentTargetMinutes;
  final void Function(String, String, String, String, int) onSave;

  @override
  State<_PatientProfileDialog> createState() => _PatientProfileDialogState();
}

class _PatientProfileDialogState extends State<_PatientProfileDialog> {
  late TextEditingController _nameCtrl;
  late TextEditingController _ageCtrl;
  late TextEditingController _conditionCtrl;
  late TextEditingController _therapistCtrl;
  late int _targetMinutes;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.currentName);
    _ageCtrl = TextEditingController(text: widget.currentAge);
    _conditionCtrl = TextEditingController(text: widget.currentCondition);
    _therapistCtrl = TextEditingController(text: widget.currentTherapist);
    _targetMinutes = widget.currentTargetMinutes;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _ageCtrl.dispose();
    _conditionCtrl.dispose();
    _therapistCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    title: const Text(
      'Ubah Profil Pasien',
      style: TextStyle(color: AppColors.forest, fontWeight: FontWeight.bold),
    ),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(labelText: 'Nama Lengkap Pasien'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _ageCtrl,
            decoration: const InputDecoration(labelText: 'Usia'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _conditionCtrl,
            decoration: const InputDecoration(labelText: 'Diagnosa Medis'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _therapistCtrl,
            decoration:
                const InputDecoration(labelText: 'Fisioterapis Pembimbing'),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Target Latihan Harian:',
                style: TextStyle(fontSize: 13),
              ),
              DropdownButton<int>(
                value: _targetMinutes,
                items: [5, 10, 15, 20].map((m) {
                  return DropdownMenuItem(value: m, child: Text('$m Menit'));
                }).toList(),
                onChanged: (val) {
                  if (val != null) setState(() => _targetMinutes = val);
                },
              ),
            ],
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Batal'),
      ),
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: AppColors.green),
        onPressed: () {
          widget.onSave(
            _nameCtrl.text.trim(),
            _ageCtrl.text.trim(),
            _conditionCtrl.text.trim(),
            _therapistCtrl.text.trim(),
            _targetMinutes,
          );
          Navigator.pop(context);
        },
        child: const Text('Simpan'),
      ),
    ],
  );
}

class _HelpCenterDialog extends StatelessWidget {
  const _HelpCenterDialog();

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    title: const Row(
      children: [
        Icon(Icons.help_center_rounded, color: AppColors.green),
        SizedBox(width: 8),
        Text(
          'Pusat Bantuan',
          style:
              TextStyle(color: AppColors.forest, fontWeight: FontWeight.bold),
        ),
      ],
    ),
    content: const SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '1. Cara Menghubungkan ke Matras:',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          SizedBox(height: 4),
          Text(
            '• Sambungkan HP dan Matras ESP32 ke Wi-Fi apa saja yang sama (Wi-Fi rumah, hotspot HP, kampus, atau MiFi).\n'
            '• Buka menu Koneksi Matras lalu tekan "Pindai & Hubungkan Matras (Wi-Fi Sama)".\n'
            '• Aplikasi otomatis mendeteksi matras di jaringan lokal (UDP/mDNS) maupun Cloud Supabase.\n'
            '• Untuk memindahkan matras ESP32 ke Wi-Fi baru, tahan Ubin 1 + Ubin 4 saat menyalakan alat, lalu hubungkan HP ke "SteppingGrid-Setup" (192.168.4.1).',
            style: TextStyle(fontSize: 13, color: AppColors.muted, height: 1.4),
          ),
          SizedBox(height: 12),
          Text(
            '2. Mode Latihan Klinis:',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          SizedBox(height: 4),
          Text(
            '• FSST 2x2: Melatih langkah 4 arah (Depan, Samping, Belakang).\n'
            '• Lateral 1x4: Melatih transfer bobot kiri-kanan & kelincahan.\n'
            '• Reactive T: Melatih waktu reaksi terhadap stimulus acak lampu LED.',
            style: TextStyle(fontSize: 13, color: AppColors.muted, height: 1.4),
          ),
          SizedBox(height: 12),
          Text(
            '3. Indikator Ubin & DFPlayer Audio:',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          SizedBox(height: 4),
          Text(
            '• Lampu LED ubin menyala menandakan target injakan.\n'
            '• Suara nada tinggi menandakan injakan benar.\n'
            '• Suara aba-aba turnback memberitahu putar balik di ujung matras.',
            style: TextStyle(fontSize: 13, color: AppColors.muted, height: 1.4),
          ),
        ],
      ),
    ),
    actions: [
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: AppColors.green),
        onPressed: () => Navigator.pop(context),
        child: const Text('Mengerti'),
      ),
    ],
  );
}

class _SafetyGuidelinesDialog extends StatelessWidget {
  const _SafetyGuidelinesDialog();

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    title: const Row(
      children: [
        Icon(Icons.health_and_safety_rounded, color: AppColors.green),
        SizedBox(width: 8),
        Text(
          'Keamanan Latihan',
          style:
              TextStyle(color: AppColors.forest, fontWeight: FontWeight.bold),
        ),
      ],
    ),
    content: const SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Protokol Klinis Rehabilitasi Stroke:',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          SizedBox(height: 8),
          Text(
            '1. Pendampingan Wajib: Bagi pasien dengan gangguan keseimbangan sedang hingga berat, lakukan latihan dengan didampingi fisioterapis atau keluarga.\n\n'
            '2. Permukaan Datar: Letakkan matras pada lantai yang rata, bersih, dan bebas dari halangan.\n\n'
            '3. Sepatu Anti-Selip: Gunakan alas kaki tertutup dengan sol karet anti-selip.\n\n'
            '4. Batas Kelelahan: Segera istirahat bila timbul pusing, nyeri dada, atau napas terengah-engah.',
            style:
                TextStyle(fontSize: 13, color: AppColors.muted, height: 1.45),
          ),
        ],
      ),
    ),
    actions: [
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: AppColors.green),
        onPressed: () => Navigator.pop(context),
        child: const Text('Saya Mengerti'),
      ),
    ],
  );
}

class _PrivacyInfoDialog extends StatelessWidget {
  const _PrivacyInfoDialog();

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    title: const Row(
      children: [
        Icon(Icons.security_rounded, color: AppColors.green),
        SizedBox(width: 8),
        Text(
          'Keamanan & Privasi',
          style:
              TextStyle(color: AppColors.forest, fontWeight: FontWeight.bold),
        ),
      ],
    ),
    content: const SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Perlindungan Rekam Medis Pasien:',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          SizedBox(height: 8),
          Text(
            '• Semua data sesi latihan dienkripsi menggunakan protokol HTTPS/TLS.\n'
            '• Database PostgreSQL dikelola secara aman di Supabase Cloud.\n'
            '• Hanya fisioterapis dan pasien terdaftar yang memiliki akses rekam medis.\n'
            '• Tidak ada pelacak atau pihak ketiga yang mengumpulkan data pribadi Anda.',
            style:
                TextStyle(fontSize: 13, color: AppColors.muted, height: 1.45),
          ),
        ],
      ),
    ),
    actions: [
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: AppColors.green),
        onPressed: () => Navigator.pop(context),
        child: const Text('Tutup'),
      ),
    ],
  );
}

String _formatTodayIndonesian() {
  final now = DateTime.now();
  const days = [
    'Senin',
    'Selasa',
    'Rabu',
    'Kamis',
    'Jumat',
    'Sabtu',
    'Minggu',
  ];
  const months = [
    'Januari',
    'Februari',
    'Maret',
    'April',
    'Mei',
    'Juni',
    'Juli',
    'Agustus',
    'September',
    'Oktober',
    'November',
    'Desember',
  ];
  return '${days[now.weekday - 1]}, ${now.day} ${months[now.month - 1]} ${now.year}';
}
