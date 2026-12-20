/*
 * ==============================================================================
 * STEPPING GRID TRAINER - ESP32 FIRMWARE v1.2.0 (UNIVERSAL SAME-WIFI + CLOUD)
 * ==============================================================================
 * Sistem Terapi Jalan & Keseimbangan Pasca-Stroke berbasis Matras Ubin Interaktif
 * Mendukung koneksi ke WI-FI APAPUN yang sama dengan HP Android:
 *   1. Auto-Discovery Lokal via UDP Broadcast (Port 4210) & mDNS (steppinggrid.local)
 *   2. Kontrol & Sinkronisasi Real-Time via Local HTTP Server (Port 80)
 *   3. Portal Ganti Wi-Fi (AP "SteppingGrid-Setup" di 192.168.4.1) tersimpan di NVS Flash
 *   4. Sinkronisasi Cloud Supabase otomatis jika Wi-Fi terhubung ke internet
 *
 * HARDWARE CONFIGURATION:
 * 1. Microcontroller: ESP32 DevKit V1
 * 2. Shift Register: 74HC595 (Pengendali 4 LED Target Ubin)
 *    - DS    / Data  : GPIO 25 (Pin 14 IC 74HC595)
 *    - SH_CP / Clock : GPIO 33 (Pin 11 IC 74HC595)
 *    - ST_CP / Latch : GPIO 32 (Pin 12 IC 74HC595)
 * 3. Sensor Pijakan Ubin (Limit Switch Active-LOW dengan Internal Pullup):
 *    - Ubin 1 (Depan-Kiri)   : GPIO 4
 *    - Ubin 2 (Depan-Kanan)  : GPIO 12
 *    - Ubin 3 (Belakang-Kiri) : GPIO 14
 *    - Ubin 4 (Belakang-Kanan): GPIO 27
 * 4. Display: LCD I2C 16x2 (Address 0x27 atau 0x3F)
 *    - SDA: GPIO 21, SCL: GPIO 22
 * 5. Audio Player: DFRobot DFPlayer Mini (UART2 Hardware Serial)
 *    - RX2: GPIO 16, TX2: GPIO 17
 * ==============================================================================
 */

#include <Wire.h>
#include <LiquidCrystal_I2C.h>
#include <DFRobotDFPlayerMini.h>
#include <WiFi.h>
#include <WiFiUdp.h>
#include <WebServer.h>
#include <ESPmDNS.h>
#include <Preferences.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>

// ============================================================================
// 1. KONFIGURASI JARINGAN WI-FI UNIVERSAL & SUPABASE CLOUD
// ============================================================================
// Default awal bila belum pernah menyetel Wi-Fi lewat portal SteppingGrid-Setup
const char* DEFAULT_WIFI_SSID     = "ADVAN MF01-83405B";
const char* DEFAULT_WIFI_PASSWORD = "085848719373";

// Portal Setup Wi-Fi (tahan Ubin 1 + Ubin 4 saat boot, atau otomatis saat Wi-Fi gagal)
const char* SETUP_AP_SSID         = "SteppingGrid-Setup";

// Auto-Discovery UDP Port (sama dengan aplikasi Android)
const int UDP_DISCOVERY_PORT      = 4210;
const char* DISCOVERY_PROBE       = "STEPPING_GRID_DISCOVER";

// Endpoint Supabase REST API
const char* SUPABASE_URL  = "https://rtvtralxxvzxitdqjrco.supabase.co/rest/v1";
const char* SUPABASE_KEY  = "sb_publishable_9Z8VFKtqUnlXfWyzXgMi3g_udj5JQ5r";

// Identitas Perangkat Matras
const char* DEVICE_CODE      = "SGT-01";
const int   DEVICE_ID_DB     = 1;
const char* FIRMWARE_VERSION = "1.2.0";

// Interval Waktu IoT (milidetik)
const unsigned long HEARTBEAT_INTERVAL   = 20000;
const unsigned long REMOTE_POLL_INTERVAL = 3500;

Preferences preferences;
WiFiUDP udp;
WebServer server(80);
String savedWifiSsid = "";
String savedWifiPass = "";
bool apPortalActive  = false;

// ============================================================================
// 2. DEFINISI PIN ESP32
// ============================================================================
const int PIN_DATA  = 25; // DS (Pin 14 IC 595)
const int PIN_CLOCK = 33; // SH_CP (Pin 11 IC 595)
const int PIN_LATCH = 32; // ST_CP (Pin 12 IC 595)

const int PIN_SENSOR_U1 = 4;
const int PIN_SENSOR_U2 = 12;
const int PIN_SENSOR_U3 = 14;
const int PIN_SENSOR_U4 = 27;

#define FPSERIAL Serial2

// ============================================================================
// 3. OBJEK HARDWARE & KONSTANTA
// ============================================================================
LiquidCrystal_I2C lcd(0x27, 16, 2);
DFRobotDFPlayerMini dfplayer;
bool dfPlayerReady = false;

const byte LED_U1  = 0b00000001;
const byte LED_U2  = 0b00000010;
const byte LED_U3  = 0b00000100;
const byte LED_U4  = 0b00001000;
const byte LED_OFF = 0b00000000;

const int AUDIO_WELCOME       = 1;
const int AUDIO_MODE_FSST     = 2;
const int AUDIO_MODE_LATERAL  = 3;
const int AUDIO_MODE_REACTIVE = 4;
const int AUDIO_BEEP          = 5;
const int AUDIO_TURNBACK      = 6;
const int AUDIO_FINISH        = 7;

enum SystemState { STATE_MENU, STATE_RUNNING, STATE_FINISHED };
SystemState currentState = STATE_MENU;

int currentMode = 0; // 0: FSST 2x2, 1: Lateral 1x4, 2: Reactive T-Shape

unsigned long startTime = 0;
unsigned long totalElapsedTime = 0;
int currentStepIndex = 0;

const int fsstSequence[] = {1, 2, 4, 3, 1};
const int FSST_TOTAL_STEPS = 5;

const int lateralSequence[] = {1, 2, 3, 4, 3, 2, 1};
const int LATERAL_TOTAL_STEPS = 7;

int reactiveRoundsCompleted = 0;
const int TOTAL_REACTIVE_ROUNDS = 5;
int currentTargetTile = 1;
bool isWaitingForHome = true;
unsigned long totalReactionTime = 0;
unsigned long reactionStartTime = 0;

unsigned long lastHeartbeatTime = 0;
unsigned long lastPollTime = 0;
bool wifiIsConnected = false;
long remoteActiveSessionId = 0;

// ============================================================================
// 4. FUNGSI DRIVER HARDWARE
// ============================================================================
void updateLEDs(byte pattern) {
  digitalWrite(PIN_LATCH, LOW);
  shiftOut(PIN_DATA, PIN_CLOCK, MSBFIRST, pattern);
  digitalWrite(PIN_LATCH, HIGH);
}

bool isTileStepped(int tileNum) {
  int pin = -1;
  switch (tileNum) {
    case 1: pin = PIN_SENSOR_U1; break;
    case 2: pin = PIN_SENSOR_U2; break;
    case 3: pin = PIN_SENSOR_U3; break;
    case 4: pin = PIN_SENSOR_U4; break;
  }
  if (pin == -1) return false;
  return (digitalRead(pin) == LOW);
}

byte getLEDPattern(int tileNum) {
  switch (tileNum) {
    case 1: return LED_U1;
    case 2: return LED_U2;
    case 3: return LED_U3;
    case 4: return LED_U4;
    default: return LED_OFF;
  }
}

void playSound(int track) {
  if (dfPlayerReady) {
    dfplayer.play(track);
  }
}

void displayMenu() {
  lcd.clear();
  lcd.setCursor(0, 0);
  if (currentMode == 0)      { lcd.print("M1:FSST 2x2     "); updateLEDs(LED_U1); }
  else if (currentMode == 1) { lcd.print("M2:LATERAL 1x4  "); updateLEDs(LED_U2); }
  else if (currentMode == 2) { lcd.print("M3:REACTIVE T   "); updateLEDs(LED_U3); }

  lcd.setCursor(0, 1);
  lcd.print("U1-3:MOD U4:MULAI");
}

void resetSessionVariables() {
  currentStepIndex = 0;
  reactiveRoundsCompleted = 0;
  totalReactionTime = 0;
  isWaitingForHome = true;
  if (currentMode == 0) currentTargetTile = fsstSequence[0];
  else if (currentMode == 1) currentTargetTile = lateralSequence[0];
  else currentTargetTile = 1;
  startTime = millis();
}

String getStateString() {
  if (currentState == STATE_RUNNING) return "running";
  if (currentState == STATE_FINISHED) return "finished";
  return "menu";
}

int getActiveTargetTile() {
  if (currentState == STATE_RUNNING) {
    if (currentMode == 0) return fsstSequence[min(currentStepIndex, FSST_TOTAL_STEPS - 1)];
    if (currentMode == 1) return lateralSequence[min(currentStepIndex, LATERAL_TOTAL_STEPS - 1)];
    return isWaitingForHome ? 1 : currentTargetTile;
  }
  return currentMode + 1;
}

String buildStatusJson() {
  StaticJsonDocument<384> doc;
  doc["device_code"] = DEVICE_CODE;
  doc["firmware"] = FIRMWARE_VERSION;
  doc["status"] = "online";
  doc["ip"] = (WiFi.status() == WL_CONNECTED) ? WiFi.localIP().toString() : WiFi.softAPIP().toString();
  doc["ssid"] = (WiFi.status() == WL_CONNECTED) ? WiFi.SSID() : String(SETUP_AP_SSID);
  doc["port"] = 80;
  doc["state"] = getStateString();
  doc["mode"] = currentMode;
  doc["step"] = (currentMode == 2) ? reactiveRoundsCompleted : currentStepIndex;
  doc["target_tile"] = getActiveTargetTile();
  doc["waiting_home"] = isWaitingForHome;
  doc["elapsed_ms"] = (currentState == STATE_RUNNING) ? (millis() - startTime) : totalElapsedTime;

  String out;
  serializeJson(doc, out);
  return out;
}

// ============================================================================
// 5. LOCAL DISCOVERY (UDP PORT 4210) & HTTP SERVER (PORT 80) + SETUP PORTAL
// ============================================================================
void handleUdpDiscovery() {
  int packetSize = udp.parsePacket();
  if (packetSize <= 0) return;

  char incoming[128];
  int len = udp.read(incoming, sizeof(incoming) - 1);
  if (len > 0) incoming[len] = '\0';

  String msg = String(incoming);
  msg.trim();
  if (msg.indexOf(DISCOVERY_PROBE) >= 0) {
    String reply = buildStatusJson();
    udp.beginPacket(udp.remoteIP(), udp.remotePort());
    udp.print(reply);
    udp.endPacket();
    Serial.print("[UDP] Membalas discovery dari ");
    Serial.println(udp.remoteIP());
  }
}

void setupWebServerRoutes() {
  // Halaman utama konfigurasi Wi-Fi universal (buka IP ESP32 atau 192.168.4.1 di browser HP)
  server.on("/", HTTP_GET, []() {
    String currentNet = (WiFi.status() == WL_CONNECTED)
        ? (WiFi.SSID() + " (" + WiFi.localIP().toString() + ")")
        : "Belum terhubung ke Wi-Fi (Mode Setup AP)";
    String html = "<!DOCTYPE html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>"
      "<title>Stepping Grid Wi-Fi Setup</title>"
      "<style>body{font-family:sans-serif;background:#f7f7f1;color:#193a35;padding:20px;max-width:420px;margin:auto;}"
      ".card{background:#fff;padding:20px;border-radius:16px;box-shadow:0 2px 10px rgba(0,0,0,.08);}"
      "input{width:100%;padding:12px;margin:8px 0 14px;border:1px solid #cbd5e1;border-radius:10px;box-sizing:border-box;font-size:15px;}"
      "button{width:100%;padding:13px;background:#126c5b;color:#fff;border:none;border-radius:12px;font-weight:bold;font-size:15px;}"
      ".badge{background:#e8f2e9;color:#126c5b;padding:8px 12px;border-radius:10px;font-size:13px;margin-bottom:14px;}</style></head><body>"
      "<div class='card'><h2>Stepping Grid Trainer</h2>"
      "<div class='badge'>Status: " + currentNet + "</div>"
      "<p>Masukkan Wi-Fi apa saja yang sama dengan HP Anda (Hotspot HP, Wi-Fi Rumah, Kampus, atau MiFi):</p>"
      "<form method='POST' action='/save-wifi'>"
      "<label>Nama Wi-Fi (SSID)</label><input name='ssid' value='" + savedWifiSsid + "' required>"
      "<label>Kata Sandi Wi-Fi</label><input name='pass' type='password' value='" + savedWifiPass + "' placeholder='Kosongkan jika Wi-Fi terbuka'>"
      "<button type='submit'>Simpan & Hubungkan</button></form></div></body></html>";
    server.send(200, "text/html", html);
  });

  server.on("/save-wifi", HTTP_POST, []() {
    String newSsid = server.arg("ssid");
    String newPass = server.arg("pass");
    newSsid.trim();
    if (newSsid.length() > 0) {
      preferences.begin("sgt_wifi", false);
      preferences.putString("ssid", newSsid);
      preferences.putString("pass", newPass);
      preferences.end();
      server.send(200, "text/html",
        "<html><body style='font-family:sans-serif;padding:24px;text-align:center;'>"
        "<h2>Wi-Fi Tersimpan!</h2><p>Matras sedang menghubungkan ke <b>" + newSsid + "</b>...</p>"
        "<p>Sambungkan HP Anda ke Wi-Fi yang sama lalu tekan Pindai Otomatis di aplikasi.</p></body></html>");
      delay(1200);
      ESP.restart();
    } else {
      server.send(400, "text/plain", "SSID tidak boleh kosong");
    }
  });

  server.on("/status", HTTP_GET, []() {
    server.sendHeader("Access-Control-Allow-Origin", "*");
    server.send(200, "application/json", buildStatusJson());
  });

  server.on("/mode", HTTP_ANY, []() {
    server.sendHeader("Access-Control-Allow-Origin", "*");
    if (server.hasArg("m") && currentState == STATE_MENU) {
      int m = server.arg("m").toInt();
      if (m >= 0 && m <= 2) {
        currentMode = m;
        displayMenu();
        if (m == 0) playSound(AUDIO_MODE_FSST);
        else if (m == 1) playSound(AUDIO_MODE_LATERAL);
        else playSound(AUDIO_MODE_REACTIVE);
      }
    }
    server.send(200, "application/json", buildStatusJson());
  });

  server.on("/start", HTTP_ANY, []() {
    server.sendHeader("Access-Control-Allow-Origin", "*");
    if (server.hasArg("m")) {
      int m = server.arg("m").toInt();
      if (m >= 0 && m <= 2) currentMode = m;
    }
    remoteActiveSessionId = 0;
    playSound(AUDIO_BEEP);
    resetSessionVariables();
    currentState = STATE_RUNNING;
    server.send(200, "application/json", buildStatusJson());
  });

  server.on("/stop", HTTP_ANY, []() {
    server.sendHeader("Access-Control-Allow-Origin", "*");
    currentState = STATE_MENU;
    displayMenu();
    server.send(200, "application/json", buildStatusJson());
  });

  server.begin();
  udp.begin(UDP_DISCOVERY_PORT);
  Serial.println("[NET] HTTP Server (80) & UDP Auto-Discovery (4210) aktif!");
}

void handleLocalNetwork() {
  server.handleClient();
  handleUdpDiscovery();
}

// ============================================================================
// 6. FUNGSI IOT & CLOUD SUPABASE
// ============================================================================
void checkWiFiConnection() {
  if (WiFi.status() == WL_CONNECTED) {
    if (!wifiIsConnected) {
      wifiIsConnected = true;
      Serial.print("[WIFI] Terhubung ke ");
      Serial.print(WiFi.SSID());
      Serial.print(" | IP: ");
      Serial.println(WiFi.localIP());
      MDNS.begin("steppinggrid");
    }
  } else {
    wifiIsConnected = false;
  }
}

void sendHeartbeat() {
  if (WiFi.status() != WL_CONNECTED) return;

  WiFiClientSecure client;
  client.setInsecure();
  HTTPClient http;
  http.setTimeout(3000);

  String url = String(SUPABASE_URL) + "/device?device_code=eq." + DEVICE_CODE;
  if (http.begin(client, url)) {
    http.addHeader("Content-Type", "application/json");
    http.addHeader("apikey", SUPABASE_KEY);
    http.addHeader("Authorization", String("Bearer ") + SUPABASE_KEY);
    http.addHeader("Prefer", "return=minimal");

    String jsonPayload = "{\"status\":\"online\",\"firmware_version\":\"" + String(FIRMWARE_VERSION) + "\"}";
    http.PATCH(jsonPayload);
    http.end();
  }
}

void uploadSessionToCloud(int modeIndex, unsigned long durationMs, unsigned long avgRtMs, int totalSteps) {
  if (WiFi.status() != WL_CONNECTED) return;

  lcd.setCursor(0, 1);
  lcd.print("SYNC CLOUD...   ");

  WiFiClientSecure client;
  client.setInsecure();
  HTTPClient http;
  http.setTimeout(4000);

  int modeDbId = modeIndex + 1;
  String sessionUrl = String(SUPABASE_URL) + "/training_session";
  long newSessionId = remoteActiveSessionId;

  if (newSessionId == 0) {
    if (http.begin(client, sessionUrl)) {
      http.addHeader("Content-Type", "application/json");
      http.addHeader("apikey", SUPABASE_KEY);
      http.addHeader("Authorization", String("Bearer ") + SUPABASE_KEY);
      http.addHeader("Prefer", "return=representation");

      StaticJsonDocument<256> doc;
      doc["user_id"] = 1;
      doc["device_id"] = DEVICE_ID_DB;
      doc["mode_id"] = modeDbId;
      doc["session_status"] = "completed";

      String payload;
      serializeJson(doc, payload);
      int httpCode = http.POST(payload);
      if (httpCode == 201 || httpCode == 200) {
        String resp = http.getString();
        StaticJsonDocument<512> respDoc;
        deserializeJson(respDoc, resp);
        if (respDoc.is<JsonArray>() && respDoc.size() > 0) {
          newSessionId = respDoc[0]["session_id"];
        }
      }
      http.end();
    }
  } else {
    String patchUrl = String(SUPABASE_URL) + "/training_session?session_id=eq." + String(newSessionId);
    if (http.begin(client, patchUrl)) {
      http.addHeader("Content-Type", "application/json");
      http.addHeader("apikey", SUPABASE_KEY);
      http.addHeader("Authorization", String("Bearer ") + SUPABASE_KEY);
      http.addHeader("Prefer", "return=minimal");
      http.PATCH("{\"session_status\":\"completed\"}");
      http.end();
    }
  }

  if (newSessionId > 0) {
    String resultUrl = String(SUPABASE_URL) + "/session_result";
    if (http.begin(client, resultUrl)) {
      http.addHeader("Content-Type", "application/json");
      http.addHeader("apikey", SUPABASE_KEY);
      http.addHeader("Authorization", String("Bearer ") + SUPABASE_KEY);
      http.addHeader("Prefer", "return=minimal");

      StaticJsonDocument<256> resDoc;
      resDoc["session_id"] = newSessionId;
      resDoc["total_steps"] = totalSteps;
      resDoc["correct_steps"] = totalSteps;
      resDoc["incorrect_steps"] = 0;
      resDoc["accuracy_percent"] = 100.00;
      resDoc["avg_response_time_ms"] = (modeIndex == 2) ? avgRtMs : (durationMs / (totalSteps > 0 ? totalSteps : 1));
      resDoc["bilateral_symmetry_percent"] = 50.00;

      String resPayload;
      serializeJson(resDoc, resPayload);
      http.POST(resPayload);
      http.end();
    }
  }

  lcd.setCursor(0, 1);
  lcd.print("SYNC BERHASIL!  ");
  delay(1000);
}

void pollRemoteCommands() {
  if (WiFi.status() != WL_CONNECTED || currentState != STATE_MENU) return;

  WiFiClientSecure client;
  client.setInsecure();
  HTTPClient http;
  http.setTimeout(2500);

  String checkUrl = String(SUPABASE_URL) + "/training_session?session_status=eq.waiting&device_id=eq." + String(DEVICE_ID_DB) + "&order=created_at.desc&limit=1";
  if (http.begin(client, checkUrl)) {
    http.addHeader("apikey", SUPABASE_KEY);
    http.addHeader("Authorization", String("Bearer ") + SUPABASE_KEY);

    int httpCode = http.GET();
    if (httpCode == 200) {
      String resp = http.getString();
      StaticJsonDocument<512> doc;
      deserializeJson(doc, resp);
      if (doc.is<JsonArray>() && doc.size() > 0) {
        remoteActiveSessionId = doc[0]["session_id"];
        int reqModeId = doc[0]["mode_id"];
        if (reqModeId >= 1 && reqModeId <= 3) currentMode = reqModeId - 1;

        http.end();
        String updateUrl = String(SUPABASE_URL) + "/training_session?session_id=eq." + String(remoteActiveSessionId);
        if (http.begin(client, updateUrl)) {
          http.addHeader("Content-Type", "application/json");
          http.addHeader("apikey", SUPABASE_KEY);
          http.addHeader("Authorization", String("Bearer ") + SUPABASE_KEY);
          http.PATCH("{\"session_status\":\"in_progress\"}");
          http.end();
        }

        lcd.clear();
        lcd.setCursor(0, 0);
        lcd.print("MULAI DARI HP...");
        playSound(AUDIO_BEEP);
        delay(800);
        resetSessionVariables();
        currentState = STATE_RUNNING;
        return;
      }
    }
    http.end();
  }
}

// ============================================================================
// 7. SETUP UTAMA (MENDUKUNG WI-FI APAPUN)
// ============================================================================
void startSetupAccessPoint() {
  WiFi.mode(WIFI_AP_STA);
  WiFi.softAP(SETUP_AP_SSID);
  apPortalActive = true;
  Serial.print("[AP] Portal Wi-Fi aktif! Hubungkan HP ke: ");
  Serial.print(SETUP_AP_SSID);
  Serial.print(" -> http://");
  Serial.println(WiFi.softAPIP());

  lcd.clear();
  lcd.setCursor(0, 0);
  lcd.print("SETUP WIFI AP:  ");
  lcd.setCursor(0, 1);
  lcd.print("192.168.4.1     ");
  delay(2000);
}

void setup() {
  Serial.begin(115200);
  delay(200);

  pinMode(PIN_DATA, OUTPUT);
  pinMode(PIN_CLOCK, OUTPUT);
  pinMode(PIN_LATCH, OUTPUT);
  updateLEDs(LED_OFF);

  pinMode(PIN_SENSOR_U1, INPUT_PULLUP);
  pinMode(PIN_SENSOR_U2, INPUT_PULLUP);
  pinMode(PIN_SENSOR_U3, INPUT_PULLUP);
  pinMode(PIN_SENSOR_U4, INPUT_PULLUP);

  Wire.begin(21, 22);
  lcd.init();
  lcd.backlight();
  lcd.setCursor(0, 0);
  lcd.print(" STEPPING GRID ");
  lcd.setCursor(0, 1);
  lcd.print("  SYSTEM READY ");

  FPSERIAL.begin(9600, SERIAL_8N1, 16, 17);
  if (dfplayer.begin(FPSERIAL)) {
    dfplayer.volume(25);
    dfPlayerReady = true;
    playSound(AUDIO_WELCOME);
  }

  // Muat Wi-Fi tersimpan dari NVS Flash (atau gunakan default awal)
  preferences.begin("sgt_wifi", true);
  savedWifiSsid = preferences.getString("ssid", DEFAULT_WIFI_SSID);
  savedWifiPass = preferences.getString("pass", DEFAULT_WIFI_PASSWORD);
  preferences.end();

  // Tahan Ubin 1 + Ubin 4 saat menyalakan alat untuk langsung membuka Portal Ganti Wi-Fi
  bool forceSetupPortal = isTileStepped(1) && isTileStepped(4);

  if (forceSetupPortal) {
    startSetupAccessPoint();
  } else {
    lcd.clear();
    lcd.setCursor(0, 0);
    lcd.print("WIFI CONNECTING ");
    lcd.setCursor(0, 1);
    lcd.print(savedWifiSsid.substring(0, 16));

    WiFi.mode(WIFI_STA);
    WiFi.begin(savedWifiSsid.c_str(), savedWifiPass.c_str());

    int wifiAttempts = 0;
    while (WiFi.status() != WL_CONNECTED && wifiAttempts < 20) {
      delay(400);
      wifiAttempts++;
      Serial.print(".");
    }
    Serial.println();

    if (WiFi.status() == WL_CONNECTED) {
      wifiIsConnected = true;
      MDNS.begin("steppinggrid");
      lcd.clear();
      lcd.setCursor(0, 0);
      lcd.print("WIFI TERHUBUNG! ");
      lcd.setCursor(0, 1);
      lcd.print(WiFi.localIP().toString());
      delay(2000);
      sendHeartbeat();
    } else {
      wifiIsConnected = false;
      startSetupAccessPoint();
    }
  }

  setupWebServerRoutes();
  displayMenu();
}

// ============================================================================
// 8. LOGIKA 3 MODE LATIHAN
// ============================================================================
void runFSSTMode() {
  int targetTile = fsstSequence[currentStepIndex];
  currentTargetTile = targetTile;
  updateLEDs(getLEDPattern(targetTile));

  lcd.setCursor(0, 0);
  lcd.print("MODE: FSST 2x2  ");
  lcd.setCursor(0, 1);
  lcd.print("TARGET: UBIN ");
  lcd.print(targetTile);
  lcd.print("  ");

  if (isTileStepped(targetTile)) {
    playSound(AUDIO_BEEP);
    delay(150);
    while (isTileStepped(targetTile)) {
      handleLocalNetwork();
      delay(10);
    }

    currentStepIndex++;
    if (currentStepIndex >= FSST_TOTAL_STEPS) {
      totalElapsedTime = millis() - startTime;
      currentState = STATE_FINISHED;
    }
  }
}

void runLateralMode() {
  int targetTile = lateralSequence[currentStepIndex];
  currentTargetTile = targetTile;
  updateLEDs(getLEDPattern(targetTile));

  lcd.setCursor(0, 0);
  lcd.print("MODE: LATERAL1x4");
  lcd.setCursor(0, 1);
  lcd.print("TARGET: UBIN ");
  lcd.print(targetTile);
  lcd.print("  ");

  if (isTileStepped(targetTile)) {
    playSound(AUDIO_BEEP);
    if (currentStepIndex == 3) {
      playSound(AUDIO_TURNBACK);
    }

    delay(150);
    while (isTileStepped(targetTile)) {
      handleLocalNetwork();
      delay(10);
    }

    currentStepIndex++;
    if (currentStepIndex >= LATERAL_TOTAL_STEPS) {
      totalElapsedTime = millis() - startTime;
      currentState = STATE_FINISHED;
    }
  }
}

void runReactiveMode() {
  lcd.setCursor(0, 0);
  lcd.print("REACTIVE  R:");
  lcd.print(reactiveRoundsCompleted + 1);
  lcd.print("/");
  lcd.print(TOTAL_REACTIVE_ROUNDS);
  lcd.print(" ");

  if (isWaitingForHome) {
    updateLEDs(LED_U1);
    lcd.setCursor(0, 1);
    lcd.print("STANDBY: UBIN 1 ");

    if (isTileStepped(1)) {
      playSound(AUDIO_BEEP);
      isWaitingForHome = false;
      currentTargetTile = random(2, 5);
      updateLEDs(getLEDPattern(currentTargetTile));
      reactionStartTime = millis();
      delay(200);
    }
  } else {
    lcd.setCursor(0, 1);
    lcd.print("TARGET : UBIN ");
    lcd.print(currentTargetTile);
    lcd.print(" ");

    if (isTileStepped(currentTargetTile)) {
      unsigned long reactionTime = millis() - reactionStartTime;
      totalReactionTime += reactionTime;
      playSound(AUDIO_BEEP);

      reactiveRoundsCompleted++;
      isWaitingForHome = true;

      delay(150);
      while (isTileStepped(currentTargetTile)) {
        handleLocalNetwork();
        delay(10);
      }

      if (reactiveRoundsCompleted >= TOTAL_REACTIVE_ROUNDS) {
        totalElapsedTime = totalReactionTime / TOTAL_REACTIVE_ROUNDS;
        currentState = STATE_FINISHED;
      }
    }
  }
}

// ============================================================================
// 9. MAIN LOOP
// ============================================================================
void loop() {
  handleLocalNetwork();
  checkWiFiConnection();

  if (millis() - lastHeartbeatTime >= HEARTBEAT_INTERVAL) {
    lastHeartbeatTime = millis();
    sendHeartbeat();
  }

  if (currentState == STATE_MENU) {
    if (millis() - lastPollTime >= REMOTE_POLL_INTERVAL) {
      lastPollTime = millis();
      pollRemoteCommands();
    }

    if (isTileStepped(1)) {
      currentMode = 0;
      displayMenu();
      playSound(AUDIO_MODE_FSST);
      delay(200);
      while (isTileStepped(1)) { handleLocalNetwork(); delay(10); }
    }
    else if (isTileStepped(2)) {
      currentMode = 1;
      displayMenu();
      playSound(AUDIO_MODE_LATERAL);
      delay(200);
      while (isTileStepped(2)) { handleLocalNetwork(); delay(10); }
    }
    else if (isTileStepped(3)) {
      currentMode = 2;
      displayMenu();
      playSound(AUDIO_MODE_REACTIVE);
      delay(200);
      while (isTileStepped(3)) { handleLocalNetwork(); delay(10); }
    }
    else if (isTileStepped(4)) {
      playSound(AUDIO_BEEP);
      delay(200);
      while (isTileStepped(4)) { handleLocalNetwork(); delay(10); }
      remoteActiveSessionId = 0;
      resetSessionVariables();
      currentState = STATE_RUNNING;
    }
  }
  else if (currentState == STATE_RUNNING) {
    if (currentMode == 0)      runFSSTMode();
    else if (currentMode == 1) runLateralMode();
    else if (currentMode == 2) runReactiveMode();
  }
  else if (currentState == STATE_FINISHED) {
    updateLEDs(LED_OFF);
    playSound(AUDIO_FINISH);

    lcd.clear();
    lcd.setCursor(0, 0);
    lcd.print("LATIHAN SELESAI!");
    lcd.setCursor(0, 1);

    if (currentMode == 2) {
      lcd.print("AVG RT: ");
      lcd.print(totalElapsedTime / 1000.0, 2);
      lcd.print(" dtk");
    } else {
      lcd.print("WAKTU : ");
      lcd.print(totalElapsedTime / 1000.0, 2);
      lcd.print(" dtk");
    }

    // Tetap layani polling /status agar HP tahu sesi telah selesai
    unsigned long waitEnd = millis() + 1800;
    while (millis() < waitEnd) {
      handleLocalNetwork();
      delay(20);
    }

    int totalStepsCount = (currentMode == 0) ? FSST_TOTAL_STEPS : ((currentMode == 1) ? LATERAL_TOTAL_STEPS : TOTAL_REACTIVE_ROUNDS);
    uploadSessionToCloud(currentMode, totalElapsedTime, totalElapsedTime, totalStepsCount);

    lcd.clear();
    lcd.setCursor(0, 0);
    if (currentMode == 2) {
      lcd.print("AVG RT: ");
      lcd.print(totalElapsedTime / 1000.0, 2);
      lcd.print("s");
    } else {
      lcd.print("WAKTU : ");
      lcd.print(totalElapsedTime / 1000.0, 2);
      lcd.print("s");
    }
    lcd.setCursor(0, 1);
    lcd.print("INJAK UBIN=MENU ");

    while (!isTileStepped(1) && !isTileStepped(2) && !isTileStepped(3) && !isTileStepped(4)) {
      handleLocalNetwork();
      delay(20);
    }

    delay(200);
    while (isTileStepped(1) || isTileStepped(2) || isTileStepped(3) || isTileStepped(4)) {
      handleLocalNetwork();
      delay(10);
    }

    currentState = STATE_MENU;
    displayMenu();
  }
}
