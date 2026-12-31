# Stepping Grid Trainer

Sistem Terapi Jalan Interaktif Berbasis ESP32 dengan *Interactive Visual-Auditory Feedback* untuk Rehabilitasi Penyintas Stroke.

> **Proyek Capstone Computing Project**  
> Program Studi S-1 Informatika, Direktorat Kampus Surabaya, Universitas Telkom (2026)  
> Di bawah naungan *Center of Excellence Mobile and Smart Health Ecosystem (CoE MOSHEE)*.

---

## 📥 Download & Install APK Android (Versi Final v1.2.0)

Installer Android resmi (dengan ikon aplikasi kustom, **koneksi Wi-Fi apapun yang sama** secara otomatis, animasi 3 mode matras, dan tampilan normal nyaman) tersedia langsung di halaman **GitHub Releases**:

- 👉 **[Unduh Installer APK Terbaru (GitHub Releases Latest)](https://github.com/WiciptoSetiadi/SteppingGridTrainer/releases/latest)**
- 👉 **[Direct Download `SteppingGridTrainer-v1.2.0-final.apk`](https://github.com/WiciptoSetiadi/SteppingGridTrainer/releases/latest/download/SteppingGridTrainer-v1.2.0-final.apk)**

**Cara Install di HP Android:**
1. Unduh file APK melalui tautan di atas menggunakan browser HP.
2. Ketuk file `.apk` hasil unduhan.
3. Aktifkan izin *Install unknown apps / Izinkan dari sumber ini* bila diminta.
4. Tekan **Install / Perbarui** dan buka aplikasi **Stepping Grid Trainer**.

---

## 🏛️ Arsitektur Sistem

Sistem terdiri dari empat subsistem terintegrasi:

1. **Frontend Pasien (Flutter)**:
   - Aplikasi seluler lintas platform (Android, iOS, Web) dengan antarmuka ramah lansia (*high-contrast*, teks besar, WCAG 2.1).
   - Pemilihan 3 layout modular (2×2, Horizontal 1×4, T-Shape) dan panduan posisi awal.
   - Pemantauan langkah langsung (*Live Feedback*), statistik latihan harian, dan wawasan AI (*Saran AI & Estimasi AI*).

2. **Backend Cloud (Supabase)**:
   - **PostgreSQL**: Skema lengkap 11 tabel relasional (`app_user`, `device`, `training_mode`, `layout`, `tile_position`, `training_session`, `session_config`, `step_log`, `session_result`, `ai_prediction`, `ai_recommendation`).
   - **Row Level Security (RLS)**: Pembatasan ketat data pasien sesuai UU PDP.
   - **Supabase Realtime (WebSocket)**: Sinkronisasi status sesi dan injakan kaki seketika (<1 detik).
   - **Stored Procedures (RPC)**: `create_session`, `update_device_heartbeat`, `get_daily_summary`.
   - **Edge Functions**: `device-heartbeat` untuk pemeliharaan status hardware.

3. **Layanan Sistem Cerdas AI & Analitik (Python, FastAPI, scikit-learn)**:
   - **Ekstraksi Fitur (M-08)**: Akurasi langkah, rata-rata waktu inisiasi (ms), total durasi, dan rasio transfer berat badan kiri-kanan (*weight shifting*).
   - **Estimasi Capai Target (M-09)**: Model regresi linear dengan regularisasi (*Ridge Regression* `linreg-v1`) untuk memprediksi hari pencapaian target akurasi 90%.
   - **Rekomendasi Adaptif (M-10)**: Penyesuaian tempo otomatis (-10% atau +15%) dan eskalasi mode latihan berdasarkan performa riwayat pasien.
   - Dipicu otomatis lewat *Database Webhook* saat sesi selesai (`completed`).

4. **Hardware & Firmware IoT (ESP32 DevKit V1 & Ubin Modular)**:
   - 4 ubin injak modular dengan pelat akrilik 5 mm, stopper beban hingga 120 kg, busa EVA, dan sensor microswitch.
   - Rangkaian 32 LED RGB WS2812B (8 LED per ubin) dan buzzer aktif untuk pemanduan visual-auditori seketika (<100 ms).
   - Klien & simulator pengujian di `backend/simulator/esp32_client.py`.

---

## 📂 Struktur Repositori

```
├── android/               # Konfigurasi native Android
├── assets/                # Aset ikon dan grafis antarmuka
├── backend/               # Layanan Sistem Cerdas Python & Simulator
│   ├── app/
│   │   ├── core/          # Konfigurasi Pydantic & validasi keamanan
│   │   ├── models/        # Skema Pydantic data sesi, AI, dan webhook
│   │   ├── repositories/  # Klien Supabase PostgREST
│   │   ├── services/      # Ekstraksi fitur, Ridge regression, rekomendasi adaptif
│   │   └── routers/       # Endpoint /health, /webhook, /api/analytics
│   ├── simulator/         # Simulator hardware ESP32 DevKit V1
│   ├── tests/             # Pengujian otomatis pytest
│   ├── Dockerfile         # Kontainerisasi layanan AI
│   ├── docker-compose.yml # Orkestrasi kontainer
│   └── requirements.txt   # Dependensi pustaka Python
├── docs/                  # Dokumentasi teknis & rencana database
│   └── database-plan.md
├── fonts/                 # Tipografi Inter
├── ios/                   # Konfigurasi native iOS
├── lib/                   # Kode aplikasi Flutter
│   ├── models/            # Model data domain Dart (Session, Layout, AI, dll)
│   ├── services/          # Integrasi klien Supabase & Realtime
│   └── main.dart          # Antarmuka utama aplikasi
├── supabase/              # Artefak Backend Supabase
│   ├── functions/         # Edge Functions (device-heartbeat, session-webhook)
│   ├── migrations/        # Migrasi SQL PostgreSQL
│   └── schema.sql         # Skema DDL lengkap, RLS, seed data & RPC
├── pubspec.yaml           # Manajemen dependensi Flutter
└── README.md
```

---

## 🛠️ Panduan Memulai Cepat

### 1. Inisialisasi Database Supabase
1. Buat proyek baru di [Supabase Dashboard](https://supabase.com).
2. Buka menu **SQL Editor** pada proyek Anda.
3. Jalankan seluruh isi script [supabase/schema.sql](file:///f:/computing%20project/supabase/schema.sql).
4. Catat `Project URL`, `anon public key`, dan `service_role key` dari menu **Project Settings -> API**.

### 2. Menjalankan Backend AI & Analytics
```bash
cd backend
python -m venv venv
.\venv\Scripts\activate      # Windows
# source venv/bin/activate  # Linux/macOS

pip install -r requirements.txt
cp .env.example .env
# Edit .env dan masukkan SUPABASE_URL & SUPABASE_SERVICE_ROLE_KEY

# Jalankan server API
uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```
Akses dokumentasi interaktif API di `http://localhost:8000/docs`.

### 3. Menjalankan Simulator ESP32 (Uji Alur Sesi)
Untuk menguji aliran data real-time tanpa alat fisik:
```bash
python backend/simulator/esp32_client.py --device SGT-01 --auto
```

### 4. Menjalankan Aplikasi Flutter
```bash
flutter pub get
flutter run
```
Untuk menjalankan versi Web:
```bash
flutter run -d chrome
```

---

## Engineering & Product Improvements

*Branch `ux-polish` — hardening, scheduling/manual configuration, and UI/UX refinements. Status: UI/UX ready for team review; mobile app ready for local demo; not ready for production.*

### Security & Code Review
- Replaced hardcoded Wi-Fi credentials with AP provisioning and ignored `secrets.h` (`secrets.h.example`).
- Added direct Supabase JWT auth (HS256/JWKS, ownership checks), fail-closed webhooks, `CORS_ORIGINS` allowlist, and sanitized errors.
- Added forward migration `20261231000000_security_idempotency_and_features.sql` (RLS isolation, RPC hardening, `device_credential`, DB-level AI idempotency).
- Previously committed Wi-Fi credentials require owner rotation; production migration deployment and hardware `X-Pairing-Token` validation remain pending.

### Architecture & Code Quality
- Reused a shared `httpx.AsyncClient` and improved Supabase HTTP error handling in FastAPI.
- Extracted Flutter tokens (`AppPalette`, `AppMotion`), `HistoryTrendChart`, `ManualTrainingConfigDialog`, `SchedulePage`, and domain models with zero new UI dependencies.

### Docker & Development Environment
- Multi-stage non-root `backend/Dockerfile` (`appuser`, UID `10001`), pinned dependencies, `.dockerignore`, and `HEALTHCHECK`.
- `backend/docker-compose.yml` requires secrets explicitly (`docker compose -f backend/docker-compose.yml config --quiet`).

### New Features
- **Manual training controls**: tempo, pattern repetitions, and step timeout (`ManualTrainingConfigDialog`); AI never overrides manual values.
- **Rehabilitation scheduling**: program creation, daily activities, rescheduling, missed-day status, and progress (`SchedulePage`, local demo only).

### UI/UX & Interaction Design
- Preserved the forest-green/cream palette, Inter font, logo, and 4-tab navigation (`Beranda`, `Riwayat`, `Jadwal`, `Pengaturan`).
- Replaced global `ColorFiltered` with `AppPalette.highContrast` (WCAG AAA `8.49:1–18.72:1` text; `12.37:1` borders).
- Fixed large-text wrapping/overflow (`1.0x–2.0x`), `Reactive T` `Standby` / `Home Base` truncation, and `PopScope` Back confirmation (`Lanjutkan Latihan`, `Selesaikan & Simpan`, `Batalkan & Keluar`).
- Upgraded `HistoryTrendChart` (shared geometry, ID selection, Indonesian axis labels `0`/`1,4`/`2,8`, `48 dp` segmented selector, `<`/`>` controls, invalid/duplicate filtering).
- Unified motion via `AppMotion` with `disableAnimations` honored across all 7 animation sites.

### Testing & Performance
- **Flutter**: `flutter analyze --no-fatal-infos` (`0` errors, `0` warnings, `17` infos on Flutter `3.50.4`); `flutter test` (`28/28` passed).
- **Backend**: `40/40` pytest tests previously passed in Docker `python:3.11-slim` (unchanged); non-root runtime image (`uid=10001`); `compose config` valid; migration verified on `postgres:17-alpine`.
- **Android clean builds** (Flutter `3.50.4`, JDK `21`, debug signing): debug `152.19 MB`, profile `74.26 MB`.
- **Emulator profile** (`Pixel_7_API_35`): cold start `474 ms`; `FrameTiming` (`n=420`) UI P50/P95 `0.41/1.57 ms`, raster `16.54/17.29 ms` (EGL vsync-paced; not physical GPU evidence).

### Current Limitations
- Flutter Supabase auth, real-data persistence, and session linking remain unimplemented; demo mode is explicitly separated from production (`--dart-define=SUPABASE_*`).
- Physical ESP32/sensor/firmware validation, TalkBack testing, and clinical validation remain pending.
- Release signing uses debug keys (`com.example.*`); Flutter SDK drifts across environments (`3.29.0` CI, `3.41.6` Vercel, `3.50.4` local).
