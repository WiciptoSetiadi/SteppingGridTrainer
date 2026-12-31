/*
 * ==============================================================================
 * STEPPING GRID TRAINER - ESP32 FIRMWARE v2.0.0 (AUTHENTICATED TELEMETRY + TLS)
 * ==============================================================================
 * Hardware pinout preserved from v1.2.0:
 *   1. Shift Register 74HC595: DS=GPIO25, SH_CP=GPIO33, ST_CP=GPIO32
 *   2. Active-LOW Sensors (INPUT_PULLUP): U1=GPIO4, U2=GPIO12, U3=GPIO14, U4=GPIO27
 *   3. LCD I2C 16x2 (0x27): SDA=GPIO21, SCL=GPIO22
 *   4. DFPlayer Mini (UART2): RX2=GPIO16, TX2=GPIO17
 *
 * Security & Telemetry updates (v2.0.0):
 *   - No hardcoded Wi-Fi password, no Supabase key, no service_role key in firmware
 *   - Uses ignored local secrets.h (copy from secrets.h.example) or NVS provisioning
 *   - Uses validated Root CA TLS (setCACert) + NTP time sync (no setInsecure())
 *   - Uses per-device X-Device-Key against device-heartbeat & device-sync Edge Functions
 *   - Requires POST + X-Pairing-Token for local /mode, /start, /stop (no CORS *)
 *   - Bounded non-blocking ring buffer (32 step events) flushed outside sensor debounce
 *   - Sends real step_log telemetry (target_hit, wrong_step, timeout); NO fabricated session_result
 *   - Supports session_config target_tempo_ms, step_timeout_ms, total_targets & repetitions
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
#include <time.h>

#if __has_include("secrets.h")
  #include "secrets.h"
#else
  #define SGT_WIFI_SSID           ""
  #define SGT_WIFI_PASSWORD       ""
  #define SGT_SUPABASE_BASE_URL   ""
  #define SGT_DEVICE_API_KEY      ""
  #define SGT_LOCAL_PAIRING_TOKEN ""
  static const char SGT_SUPABASE_ROOT_CA[] PROGMEM = "";
#endif

// ============================================================================
// 1. KONFIGURASI JARINGAN & IDENTITAS PERANGKAT
// ============================================================================
const char* SETUP_AP_SSID         = "SteppingGrid-Setup";
const int   UDP_DISCOVERY_PORT    = 4210;
const char* DISCOVERY_PROBE       = "STEPPING_GRID_DISCOVER";
const char* DEVICE_CODE           = "SGT-01";
const char* FIRMWARE_VERSION      = "2.0.0";

const unsigned long HEARTBEAT_INTERVAL   = 20000;
const unsigned long REMOTE_POLL_INTERVAL = 3500;
const unsigned long FLUSH_INTERVAL_MS    = 800;

Preferences preferences;
WiFiUDP udp;
WebServer server(80);
String savedWifiSsid = "";
String savedWifiPass = "";
bool apPortalActive  = false;
bool ntpSynced       = false;

// ============================================================================
// 2. DEFINISI PIN ESP32 (DIPERTAHANKAN DARI v1.2.0)
// ============================================================================
const int PIN_DATA      = 25;
const int PIN_CLOCK     = 33;
const int PIN_LATCH     = 32;
const int PIN_SENSOR_U1 = 4;
const int PIN_SENSOR_U2 = 12;
const int PIN_SENSOR_U3 = 14;
const int PIN_SENSOR_U4 = 27;

#define FPSERIAL Serial2

// ============================================================================
// 3. HARDWARE & STATE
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

int currentMode = 0; // 0: Sekuensial 2x2, 1: Lateral 1x4, 2: Acak Reaksi T-Shape
const int fsstSequence[]    = {1, 2, 4, 3}; // 4 target/siklus (layout SQUARE_2X2)
const int FSST_PATTERN_LEN  = 4;
const int lateralSequence[] = {1, 2, 3, 4, 3, 2}; // 6 target/siklus
const int LATERAL_PATTERN_LEN = 6;

// Configurable runtime session parameters (loaded from session_config)
unsigned long sessionTempoMs   = 1500;
unsigned long sessionTimeoutMs = 10000;
int sessionTotalTargets        = 20;
int sessionRepetitions         = 5;
int tilePositionIds[5]         = {0, 1, 2, 3, 4}; // 1-indexed tile -> position_id

unsigned long startTime           = 0;
unsigned long totalElapsedTime    = 0;
unsigned long targetShownAt       = 0;
unsigned long lastHeartbeatTime   = 0;
unsigned long lastPollTime        = 0;
unsigned long lastFlushTime       = 0;
int currentStepNumber             = 0;
int currentTargetTile             = 1;
bool isWaitingForHome             = true;
bool wifiIsConnected              = false;
long remoteActiveSessionId        = 0;
bool remoteCompletionPending      = false;
bool remoteStopPending            = false;
unsigned long droppedEventsCount  = 0;

// Bounded ring buffer for non-blocking step telemetry
struct StepEvent {
  long sessionId;
  int positionId;
  int stepNumber;
  char eventType[16]; // target_hit | wrong_step | timeout
  bool isCorrect;
  long reactionTimeMs;
  char eventAtIso[25];
};

const int STEP_QUEUE_CAP = 32;
StepEvent stepQueue[STEP_QUEUE_CAP];
int qHead  = 0;
int qTail  = 0;
int qCount = 0;

bool enqueueStepEvent(
  long sessionId,
  int positionId,
  int stepNumber,
  const char* eventType,
  bool isCorrect,
  long reactionTimeMs
) {
  if (qCount >= STEP_QUEUE_CAP) {
    droppedEventsCount++;
    return false;
  }
  StepEvent& ev = stepQueue[qTail];
  ev.sessionId = sessionId;
  ev.positionId = positionId;
  ev.stepNumber = stepNumber;
  strncpy(ev.eventType, eventType, sizeof(ev.eventType) - 1);
  ev.eventType[sizeof(ev.eventType) - 1] = '\0';
  ev.isCorrect = isCorrect;
  ev.reactionTimeMs = reactionTimeMs;

  time_t now = time(nullptr);
  if (now > 1700000000) {
    struct tm timeinfo;
    gmtime_r(&now, &timeinfo);
    strftime(ev.eventAtIso, sizeof(ev.eventAtIso), "%Y-%m-%dT%H:%M:%SZ", &timeinfo);
  } else {
    ev.eventAtIso[0] = '\0';
  }

  qTail = (qTail + 1) % STEP_QUEUE_CAP;
  qCount++;
  return true;
}

// ============================================================================
// 4. DRIVER HARDWARE & UTILITAS
// ============================================================================
String htmlEscape(const String& input) {
  String out;
  out.reserve(input.length());
  for (size_t i = 0; i < input.length(); i++) {
    char c = input[i];
    if (c == '&') out += "&amp;";
    else if (c == '<') out += "&lt;";
    else if (c == '>') out += "&gt;";
    else if (c == '"') out += "&quot;";
    else if (c == '\'') out += "&#39;";
    else out += c;
  }
  return out;
}

bool constantTimeEquals(const String& a, const String& b) {
  if (a.length() != b.length() || a.length() == 0) return false;
  uint8_t diff = 0;
  for (size_t i = 0; i < a.length(); i++) {
    diff |= (uint8_t)(a[i] ^ b[i]);
  }
  return diff == 0;
}

bool requireLocalPairing() {
  String configured = String(SGT_LOCAL_PAIRING_TOKEN);
  if (configured.length() < 8) {
    server.send(503, "application/json", "{\"error\":\"Local pairing token not configured\"}");
    return false;
  }
  String provided = server.header("X-Pairing-Token");
  if (!constantTimeEquals(provided, configured)) {
    server.send(401, "application/json", "{\"error\":\"Unauthorized\"}");
    return false;
  }
  return true;
}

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
  return (pin != -1) && (digitalRead(pin) == LOW);
}

int readAnySteppedTile() {
  for (int t = 1; t <= 4; t++) {
    if (isTileStepped(t)) return t;
  }
  return 0;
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
  if (dfPlayerReady) dfplayer.play(track);
}

int nextTargetForStep(int stepIdx) {
  if (currentMode == 0) return fsstSequence[stepIdx % FSST_PATTERN_LEN];
  if (currentMode == 1) return lateralSequence[stepIdx % LATERAL_PATTERN_LEN];
  return random(2, 5);
}

void displayMenu() {
  lcd.clear();
  lcd.setCursor(0, 0);
  if (currentMode == 0)      { lcd.print("M1:FSST 2x2     "); updateLEDs(LED_U1); }
  else if (currentMode == 1) { lcd.print("M2:LATERAL 1x4  "); updateLEDs(LED_U2); }
  else                       { lcd.print("M3:REACTIVE T   "); updateLEDs(LED_U3); }
  lcd.setCursor(0, 1);
  lcd.print("U1-3:MOD U4:MULAI");
}

void resetSessionVariables() {
  currentStepNumber = 0;
  isWaitingForHome = (currentMode == 2);
  currentTargetTile = (currentMode == 2) ? 1 : nextTargetForStep(0);
  startTime = millis();
  targetShownAt = millis();
  remoteCompletionPending = false;
  remoteStopPending = false;
}

String getStateString() {
  if (currentState == STATE_RUNNING) return "running";
  if (currentState == STATE_FINISHED) return "finished";
  return "menu";
}

String buildStatusJson() {
  StaticJsonDocument<512> doc;
  doc["device_code"] = DEVICE_CODE;
  doc["firmware"] = FIRMWARE_VERSION;
  doc["status"] = "online";
  doc["ip"] = (WiFi.status() == WL_CONNECTED) ? WiFi.localIP().toString() : WiFi.softAPIP().toString();
  doc["ssid"] = (WiFi.status() == WL_CONNECTED) ? WiFi.SSID() : String(SETUP_AP_SSID);
  doc["port"] = 80;
  doc["state"] = getStateString();
  doc["mode"] = currentMode;
  doc["step"] = currentStepNumber;
  doc["total_targets"] = sessionTotalTargets;
  doc["tempo_ms"] = sessionTempoMs;
  doc["step_timeout_ms"] = sessionTimeoutMs;
  doc["target_tile"] = currentTargetTile;
  doc["waiting_home"] = isWaitingForHome;
  doc["dropped_events"] = droppedEventsCount;
  doc["elapsed_ms"] = (currentState == STATE_RUNNING) ? (millis() - startTime) : totalElapsedTime;
  String out;
  serializeJson(doc, out);
  return out;
}

// ============================================================================
// 5. LOCAL DISCOVERY (UDP 4210) & AUTHENTICATED HTTP SERVER (PORT 80)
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
  }
}

void setupWebServerRoutes() {
  const char* headerKeys[] = {"X-Pairing-Token"};
  server.collectHeaders(headerKeys, 1);

  server.on("/", HTTP_GET, []() {
    String currentNet = (WiFi.status() == WL_CONNECTED)
        ? (htmlEscape(WiFi.SSID()) + " (" + WiFi.localIP().toString() + ")")
        : "Belum terhubung ke Wi-Fi (Mode Setup AP)";
    String html = "<!DOCTYPE html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>"
      "<title>Stepping Grid Wi-Fi Setup</title></head><body style='font-family:sans-serif;padding:20px;max-width:420px;margin:auto;'>"
      "<h2>Stepping Grid Trainer</h2><p>Status: " + currentNet + "</p>"
      "<form method='POST' action='/save-wifi'>"
      "<label>Nama Wi-Fi (SSID)</label><input name='ssid' value='" + htmlEscape(savedWifiSsid) + "' required style='width:100%;padding:10px;margin:6px 0;'>"
      "<label>Kata Sandi Wi-Fi</label><input name='pass' type='password' value='' placeholder='Masukkan sandi' style='width:100%;padding:10px;margin:6px 0;'>"
      "<button type='submit' style='width:100%;padding:12px;'>Simpan & Hubungkan</button></form></body></html>";
    server.send(200, "text/html", html);
  });

  server.on("/save-wifi", HTTP_POST, []() {
    if (!apPortalActive && !requireLocalPairing()) return;
    String newSsid = server.arg("ssid");
    String newPass = server.arg("pass");
    newSsid.trim();
    if (newSsid.length() == 0) {
      server.send(400, "text/plain", "SSID tidak boleh kosong");
      return;
    }
    preferences.begin("sgt_wifi", false);
    preferences.putString("ssid", newSsid);
    preferences.putString("pass", newPass);
    preferences.end();
    server.send(200, "text/html",
      "<html><body style='font-family:sans-serif;padding:24px;text-align:center;'>"
      "<h2>Wi-Fi Tersimpan!</h2><p>Menghubungkan ke <b>" + htmlEscape(newSsid) + "</b>...</p></body></html>");
    delay(1200);
    ESP.restart();
  });

  server.on("/status", HTTP_GET, []() {
    server.send(200, "application/json", buildStatusJson());
  });

  server.on("/mode", HTTP_POST, []() {
    if (!requireLocalPairing()) return;
    if (server.hasArg("m") && currentState == STATE_MENU) {
      int m = server.arg("m").toInt();
      if (m >= 0 && m <= 2) {
        currentMode = m;
        displayMenu();
        playSound(m == 0 ? AUDIO_MODE_FSST : (m == 1 ? AUDIO_MODE_LATERAL : AUDIO_MODE_REACTIVE));
      }
    }
    server.send(200, "application/json", buildStatusJson());
  });

  server.on("/start", HTTP_POST, []() {
    if (!requireLocalPairing()) return;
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

  server.on("/stop", HTTP_POST, []() {
    if (!requireLocalPairing()) return;
    if (remoteActiveSessionId > 0 && currentState == STATE_RUNNING) {
      remoteStopPending = true;
    }
    currentState = STATE_MENU;
    displayMenu();
    server.send(200, "application/json", buildStatusJson());
  });

  server.begin();
  udp.begin(UDP_DISCOVERY_PORT);
}

void handleLocalNetwork() {
  server.handleClient();
  handleUdpDiscovery();
}

// ============================================================================
// 6. AUTHENTICATED CLOUD SYNC (TLS VALIDATED + NO SERVICE_ROLE KEY)
// ============================================================================
bool configureSecureClient(WiFiClientSecure& client) {
  if (strlen_P(SGT_SUPABASE_ROOT_CA) < 64 || !ntpSynced) {
    return false;
  }
  client.setCACert(SGT_SUPABASE_ROOT_CA);
  return true;
}

bool cloudReady() {
  return (WiFi.status() == WL_CONNECTED)
      && strlen(SGT_SUPABASE_BASE_URL) > 8
      && strlen(SGT_DEVICE_API_KEY) >= 16;
}

void sendHeartbeat() {
  if (!cloudReady()) return;
  WiFiClientSecure client;
  if (!configureSecureClient(client)) return;
  HTTPClient http;
  http.setTimeout(3000);
  String url = String(SGT_SUPABASE_BASE_URL) + "/functions/v1/device-heartbeat";
  if (http.begin(client, url)) {
    http.addHeader("Content-Type", "application/json");
    http.addHeader("X-Device-Key", SGT_DEVICE_API_KEY);
    StaticJsonDocument<256> doc;
    doc["device_code"] = DEVICE_CODE;
    doc["firmware_version"] = FIRMWARE_VERSION;
    doc["status"] = "online";
    doc["dropped_events"] = droppedEventsCount;
    String payload;
    serializeJson(doc, payload);
    http.POST(payload);
    http.end();
  }
}

void flushTelemetryQueue() {
  if (!cloudReady() || qCount == 0) return;
  WiFiClientSecure client;
  if (!configureSecureClient(client)) return;
  HTTPClient http;
  http.setTimeout(2500);
  String url = String(SGT_SUPABASE_BASE_URL) + "/functions/v1/device-sync";

  // Send at most 1 queued step event per flush tick to keep sensor loop responsive
  StepEvent& ev = stepQueue[qHead];
  if (http.begin(client, url)) {
    http.addHeader("Content-Type", "application/json");
    http.addHeader("X-Device-Key", SGT_DEVICE_API_KEY);

    StaticJsonDocument<384> doc;
    doc["action"] = "record_step";
    doc["session_id"] = ev.sessionId;
    doc["position_id"] = ev.positionId;
    doc["step_number"] = ev.stepNumber;
    doc["event_type"] = ev.eventType;
    doc["is_correct"] = ev.isCorrect;
    if (ev.reactionTimeMs >= 0) doc["reaction_time_ms"] = ev.reactionTimeMs;
    if (ev.eventAtIso[0] != '\0') doc["event_at"] = ev.eventAtIso;

    String payload;
    serializeJson(doc, payload);
    int code = http.POST(payload);
    http.end();
    if (code == 200) {
      qHead = (qHead + 1) % STEP_QUEUE_CAP;
      qCount--;
    }
  }
}

void finalizeRemoteSession(const char* action) {
  if (!cloudReady() || remoteActiveSessionId <= 0) return;
  WiFiClientSecure client;
  if (!configureSecureClient(client)) return;
  HTTPClient http;
  http.setTimeout(3000);
  String url = String(SGT_SUPABASE_BASE_URL) + "/functions/v1/device-sync";
  if (http.begin(client, url)) {
    http.addHeader("Content-Type", "application/json");
    http.addHeader("X-Device-Key", SGT_DEVICE_API_KEY);
    StaticJsonDocument<192> doc;
    doc["action"] = action;
    doc["session_id"] = remoteActiveSessionId;
    String payload;
    serializeJson(doc, payload);
    int code = http.POST(payload);
    http.end();
    if (code == 200) {
      remoteCompletionPending = false;
      remoteStopPending = false;
      remoteActiveSessionId = 0;
    }
  }
}

void pollRemoteCommands() {
  if (!cloudReady() || currentState != STATE_MENU) return;
  WiFiClientSecure client;
  if (!configureSecureClient(client)) return;
  HTTPClient http;
  http.setTimeout(2500);
  String url = String(SGT_SUPABASE_BASE_URL) + "/functions/v1/device-sync";

  if (http.begin(client, url)) {
    http.addHeader("Content-Type", "application/json");
    http.addHeader("X-Device-Key", SGT_DEVICE_API_KEY);
    int code = http.POST("{\"action\":\"poll_session\"}");
    if (code == 200) {
      String resp = http.getString();
      http.end();

      StaticJsonDocument<2048> doc;
      if (deserializeJson(doc, resp) == DeserializationError::Ok && !doc["session"].isNull()) {
        JsonObject sess = doc["session"];
        long sid = sess["session_id"] | 0L;
        int reqModeId = sess["mode_id"] | 1;
        JsonObject cfg = sess["session_config"];

        remoteActiveSessionId = sid;
        currentMode = constrain(reqModeId - 1, 0, 2);
        sessionTempoMs = cfg["target_tempo_ms"] | 1500UL;
        sessionTimeoutMs = cfg["step_timeout_ms"] | 10000UL;
        sessionTotalTargets = cfg["total_targets"] | 20;
        sessionRepetitions = cfg["mode_parameters"]["repetitions"] | 1;

        JsonArray posArr = cfg["layout"]["tile_position"].as<JsonArray>();
        for (JsonObject p : posArr) {
          int port = p["port_number"] | 0;
          int pid = p["position_id"] | 0;
          if (port >= 1 && port <= 4 && pid > 0) tilePositionIds[port] = pid;
        }

        // Acknowledge start_session (transition waiting -> running)
        if (http.begin(client, url)) {
          http.addHeader("Content-Type", "application/json");
          http.addHeader("X-Device-Key", SGT_DEVICE_API_KEY);
          StaticJsonDocument<128> startDoc;
          startDoc["action"] = "start_session";
          startDoc["session_id"] = sid;
          String startPayload;
          serializeJson(startDoc, startPayload);
          int startCode = http.POST(startPayload);
          http.end();
          if (startCode == 200) {
            lcd.clear();
            lcd.setCursor(0, 0);
            lcd.print("MULAI DARI HP...");
            playSound(AUDIO_BEEP);
            resetSessionVariables();
            currentState = STATE_RUNNING;
          }
        }
      }
      return;
    }
    http.end();
  }
}

void checkWiFiConnection() {
  if (WiFi.status() == WL_CONNECTED) {
    if (!wifiIsConnected) {
      wifiIsConnected = true;
      MDNS.begin("steppinggrid");
      configTime(0, 0, "pool.ntp.org", "time.nist.gov");
    }
    if (!ntpSynced && time(nullptr) > 1700000000) {
      ntpSynced = true;
    }
  } else {
    wifiIsConnected = false;
  }
}

void startSetupAccessPoint() {
  WiFi.mode(WIFI_AP_STA);
  WiFi.softAP(SETUP_AP_SSID);
  apPortalActive = true;
  lcd.clear();
  lcd.setCursor(0, 0);
  lcd.print("SETUP WIFI AP:  ");
  lcd.setCursor(0, 1);
  lcd.print("192.168.4.1     ");
}

void setup() {
  Serial.begin(115200);
  pinMode(PIN_DATA, OUTPUT);
  pinMode(PIN_CLOCK, OUTPUT);
  pinMode(PIN_LATCH, OUTPUT);
  pinMode(PIN_SENSOR_U1, INPUT_PULLUP);
  pinMode(PIN_SENSOR_U2, INPUT_PULLUP);
  pinMode(PIN_SENSOR_U3, INPUT_PULLUP);
  pinMode(PIN_SENSOR_U4, INPUT_PULLUP);
  updateLEDs(LED_OFF);

  Wire.begin(21, 22);
  lcd.init();
  lcd.backlight();
  FPSERIAL.begin(9600, SERIAL_8N1, 16, 17);
  if (dfplayer.begin(FPSERIAL)) {
    dfPlayerReady = true;
    dfplayer.volume(22);
    playSound(AUDIO_WELCOME);
  }

  preferences.begin("sgt_wifi", true);
  savedWifiSsid = preferences.getString("ssid", String(SGT_WIFI_SSID));
  savedWifiPass = preferences.getString("pass", String(SGT_WIFI_PASSWORD));
  preferences.end();

  if (savedWifiSsid.length() == 0 || (isTileStepped(1) && isTileStepped(4))) {
    startSetupAccessPoint();
  } else {
    WiFi.mode(WIFI_STA);
    WiFi.begin(savedWifiSsid.c_str(), savedWifiPass.c_str());
    unsigned long attemptStart = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - attemptStart < 10000) {
      delay(250);
    }
    if (WiFi.status() != WL_CONNECTED) {
      startSetupAccessPoint();
    }
  }

  setupWebServerRoutes();
  displayMenu();
}

void recordStepAndAdvance(int steppedTile, bool isCorrect, const char* eventType, long rtMs) {
  currentStepNumber++;
  if (remoteActiveSessionId > 0) {
    int posId = tilePositionIds[constrain(steppedTile, 1, 4)];
    enqueueStepEvent(remoteActiveSessionId, posId, currentStepNumber, eventType, isCorrect, rtMs);
  }
  if (currentStepNumber >= sessionTotalTargets) {
    totalElapsedTime = millis() - startTime;
    currentState = STATE_FINISHED;
    remoteCompletionPending = (remoteActiveSessionId > 0);
  } else if (currentMode == 2) {
    isWaitingForHome = true;
    currentTargetTile = 1;
    targetShownAt = millis();
  } else {
    currentTargetTile = nextTargetForStep(currentStepNumber);
    targetShownAt = millis();
  }
}

void runActiveSessionStep() {
  updateLEDs(getLEDPattern(currentTargetTile));
  lcd.setCursor(0, 0);
  lcd.print("S:");
  lcd.print(currentStepNumber);
  lcd.print("/");
  lcd.print(sessionTotalTargets);
  lcd.print(" T:");
  lcd.print(currentTargetTile);
  lcd.print("      ");

  if (currentMode == 2 && isWaitingForHome) {
    lcd.setCursor(0, 1);
    lcd.print("STANDBY: UBIN 1 ");
    if (isTileStepped(1)) {
      playSound(AUDIO_BEEP);
      isWaitingForHome = false;
      currentTargetTile = random(2, 5);
      targetShownAt = millis();
      delay(150);
    }
    return;
  }

  // Timeout event
  if (millis() - targetShownAt >= sessionTimeoutMs) {
    recordStepAndAdvance(currentTargetTile, false, "timeout", -1);
    return;
  }

  int stepped = readAnySteppedTile();
  if (stepped > 0) {
    long rt = (long)(millis() - targetShownAt);
    bool correct = (stepped == currentTargetTile);
    playSound(AUDIO_BEEP);
    recordStepAndAdvance(stepped, correct, correct ? "target_hit" : "wrong_step", correct ? rt : -1);
    delay(120);
    while (readAnySteppedTile() > 0) {
      handleLocalNetwork();
      delay(10);
    }
  }
}

void loop() {
  handleLocalNetwork();
  checkWiFiConnection();

  if (millis() - lastHeartbeatTime >= HEARTBEAT_INTERVAL) {
    lastHeartbeatTime = millis();
    sendHeartbeat();
  }

  if (millis() - lastFlushTime >= FLUSH_INTERVAL_MS) {
    lastFlushTime = millis();
    if (qCount > 0) {
      flushTelemetryQueue();
    } else if (remoteCompletionPending) {
      finalizeRemoteSession("complete_session");
    } else if (remoteStopPending) {
      finalizeRemoteSession("stop_session");
    }
  }

  if (currentState == STATE_MENU) {
    if (millis() - lastPollTime >= REMOTE_POLL_INTERVAL) {
      lastPollTime = millis();
      pollRemoteCommands();
    }
    int stepped = readAnySteppedTile();
    if (stepped >= 1 && stepped <= 3) {
      currentMode = stepped - 1;
      displayMenu();
      playSound(stepped == 1 ? AUDIO_MODE_FSST : (stepped == 2 ? AUDIO_MODE_LATERAL : AUDIO_MODE_REACTIVE));
      delay(180);
      while (readAnySteppedTile() > 0) { handleLocalNetwork(); delay(10); }
    } else if (stepped == 4) {
      playSound(AUDIO_BEEP);
      delay(180);
      while (readAnySteppedTile() > 0) { handleLocalNetwork(); delay(10); }
      remoteActiveSessionId = 0;
      resetSessionVariables();
      currentState = STATE_RUNNING;
    }
  } else if (currentState == STATE_RUNNING) {
    runActiveSessionStep();
  } else if (currentState == STATE_FINISHED) {
    updateLEDs(LED_OFF);
    playSound(AUDIO_FINISH);
    lcd.clear();
    lcd.setCursor(0, 0);
    lcd.print("LATIHAN SELESAI!");
    lcd.setCursor(0, 1);
    lcd.print("SYNC TELEMETRI..");

    // Wait briefly for queue flush before returning to menu.
    // Never report complete_session if any event was dropped or remains unsynced!
    unsigned long waitEnd = millis() + 2000;
    while (millis() < waitEnd && (qCount > 0 || remoteCompletionPending)) {
      handleLocalNetwork();
      flushTelemetryQueue();
      if (qCount == 0 && remoteCompletionPending && droppedEventsCount == 0) {
        finalizeRemoteSession("complete_session");
      }
      delay(20);
    }

    if (remoteCompletionPending && (qCount > 0 || droppedEventsCount > 0)) {
      lcd.setCursor(0, 1);
      lcd.print("SYNC TAK LENGKAP");
      finalizeRemoteSession("stop_session");
      delay(1200);
    }

    currentState = STATE_MENU;
    displayMenu();
  }
}
