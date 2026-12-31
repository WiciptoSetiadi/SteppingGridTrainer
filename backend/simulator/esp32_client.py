"""
ESP32 Hardware Client Simulator (Synchronized with Authenticated device-sync Contract)
Simulates ESP32 DevKit V1 behavior using per-device credential (X-Device-Key):
- NO service-role key required in simulator or firmware
- Sends periodic heartbeat to Edge Function device-heartbeat
- Polls assigned waiting sessions via device-sync
- Respects manual session_config (target_tempo_ms, step_timeout_ms, total_targets, mode_parameters.repetitions)
- Records real-format step_log events (target_hit, wrong_step, timeout)
- Completes session to trigger AI pipeline
"""

import os
import time
import random
import argparse
from datetime import datetime, timezone
import httpx

SUPABASE_URL = os.getenv("SUPABASE_URL", "http://localhost:54321")
DEVICE_API_KEY = os.getenv("DEVICE_API_KEY", "")
DEVICE_CODE = os.getenv("DEVICE_CODE", "SGT-01")


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


class ESP32Simulator:
    def __init__(self, base_url: str, device_key: str, device_code: str = "SGT-01"):
        if not device_key or len(device_key.strip()) < 16:
            raise ValueError("DEVICE_API_KEY wajib diisi (>= 16 karakter) — fallback unauthenticated telah dihapus.")
        self.functions_url = f"{base_url.rstrip('/')}/functions/v1"
        self.headers = {
            "X-Device-Key": device_key.strip(),
            "Content-Type": "application/json",
        }
        self.device_code = device_code
        self.firmware_version = "2.0.0-sim"

    def send_heartbeat(self) -> bool:
        """Mengirim heartbeat terautentikasi ke Edge Function device-heartbeat."""
        payload = {
            "device_code": self.device_code,
            "firmware_version": self.firmware_version,
            "status": "online",
        }
        try:
            with httpx.Client(timeout=5.0) as client:
                resp = client.post(
                    f"{self.functions_url}/device-heartbeat",
                    json=payload,
                    headers=self.headers,
                )
                if resp.status_code == 200:
                    print(f"[SIM] Heartbeat OK ({self.device_code}).")
                    return True
                print(f"[SIM] Heartbeat ditolak HTTP {resp.status_code}.")
                return False
        except Exception as exc:
            print(f"[SIM] Gagal mengirim heartbeat ({type(exc).__name__}).")
            return False

    def poll_waiting_session(self):
        """Polling sesi waiting milik perangkat ini via device-sync."""
        with httpx.Client(timeout=8.0) as client:
            resp = client.post(
                f"{self.functions_url}/device-sync",
                json={"action": "poll_session"},
                headers=self.headers,
            )
            if resp.status_code != 200:
                print(f"[SIM] Poll session gagal HTTP {resp.status_code}.")
                return None
            return resp.json().get("session")

    @staticmethod
    def compute_target_sequence(layout: dict, mode_name: str, total_targets: int, mode_parameters: dict):
        positions = layout.get("tile_position") or []
        pos_map = {p["position_code"]: p for p in positions}
        pattern = layout.get("sequential_pattern") or list(pos_map.keys())
        if not pattern or not positions:
            return []

        repetitions = int((mode_parameters or {}).get("repetitions") or 0)
        if mode_name == "Acak Reaksi":
            # Reactive rounds: target_count rounds with explicit home position awareness
            count = total_targets if total_targets > 0 else max(1, repetitions)
            return [random.choice(positions) for _ in range(count)]

        if repetitions > 0:
            full_count = len(pattern) * repetitions
            target_count = total_targets if total_targets == full_count else full_count
        else:
            target_count = total_targets if total_targets > 0 else len(pattern)

        return [pos_map.get(pattern[i % len(pattern)]) or positions[0] for i in range(target_count)]

    def execute_session(self, session: dict, error_rate: float = 0.1, timeout_rate: float = 0.05):
        """Menjalankan simulasi langkah dengan kontrak device-sync yang valid."""
        session_id = session["session_id"]
        config = session.get("session_config") or {}
        layout = config.get("layout") or {}
        mode_info = session.get("training_mode") or {}
        mode_name = mode_info.get("mode_name") or "Sekuensial"
        positions = layout.get("tile_position") or []
        tempo_ms = int(config.get("target_tempo_ms", 1500))
        step_timeout_ms = int(config.get("step_timeout_ms", 10000))
        total_targets = int(config.get("total_targets", 20))
        mode_parameters = config.get("mode_parameters") or {}

        sequence = self.compute_target_sequence(layout, mode_name, total_targets, mode_parameters)
        if not sequence:
            print("[SIM] Error: Tidak ada data posisi ubin atau pola untuk sesi ini.")
            return

        print(
            f"\n[SIM] Sesi #{session_id} | Mode: {mode_name} | Layout: {layout.get('layout_name', '-')}"
            f" | Targets: {len(sequence)} | Tempo: {tempo_ms}ms | Timeout: {step_timeout_ms}ms"
        )

        with httpx.Client(timeout=8.0) as client:
            start_resp = client.post(
                f"{self.functions_url}/device-sync",
                json={"action": "start_session", "session_id": session_id},
                headers=self.headers,
            )
            if start_resp.status_code != 200:
                print(f"[SIM] Gagal start_session HTTP {start_resp.status_code}.")
                return

            for step_number, target_pos in enumerate(sequence, start=1):
                roll = random.random()
                if roll < timeout_rate:
                    event_type = "timeout"
                    is_correct = False
                    actual_pos = target_pos
                    reaction_time = None
                    sleep_s = min(step_timeout_ms, 2000) / 1000.0
                elif roll < timeout_rate + error_rate:
                    others = [p for p in positions if p["position_id"] != target_pos["position_id"]]
                    actual_pos = random.choice(others) if others else target_pos
                    event_type = "wrong_step"
                    is_correct = False
                    reaction_time = None
                    sleep_s = random.uniform(tempo_ms * 0.4, tempo_ms * 0.9) / 1000.0
                else:
                    actual_pos = target_pos
                    event_type = "target_hit"
                    is_correct = True
                    reaction_time = int(min(step_timeout_ms, random.uniform(tempo_ms * 0.5, tempo_ms * 1.1)))
                    sleep_s = reaction_time / 1000.0

                step_resp = client.post(
                    f"{self.functions_url}/device-sync",
                    json={
                        "action": "record_step",
                        "session_id": session_id,
                        "position_id": actual_pos["position_id"],
                        "step_number": step_number,
                        "event_type": event_type,
                        "is_correct": is_correct,
                        "reaction_time_ms": reaction_time,
                        "event_at": _utc_now_iso(),
                    },
                    headers=self.headers,
                )
                print(
                    f"[SIM] Step #{step_number}/{len(sequence)}: {event_type} "
                    f"pos={actual_pos['position_code']} rt={reaction_time}ms http={step_resp.status_code}"
                )
                time.sleep(sleep_s)

            done_resp = client.post(
                f"{self.functions_url}/device-sync",
                json={"action": "complete_session", "session_id": session_id},
                headers=self.headers,
            )
            print(f"[SIM] Sesi #{session_id} selesai (HTTP {done_resp.status_code}).")


def main():
    parser = argparse.ArgumentParser(description="Simulator Perangkat ESP32 Stepping Grid Trainer (Authenticated)")
    parser.add_argument("--url", default=SUPABASE_URL, help="Supabase Project Base URL")
    parser.add_argument("--device-key", default=DEVICE_API_KEY, help="Per-device API key (X-Device-Key)")
    parser.add_argument("--device", default=DEVICE_CODE, help="Device Code (default: SGT-01)")
    parser.add_argument("--poll-interval", type=int, default=2, help="Interval polling sesi (detik)")
    parser.add_argument("--auto", action="store_true", help="Jalankan loop polling otomatis")
    args = parser.parse_args()

    simulator = ESP32Simulator(args.url, args.device_key, args.device)
    simulator.send_heartbeat()

    if args.auto:
        print(f"[SIM] Polling otomatis tiap {args.poll_interval} detik (Ctrl+C untuk berhenti)...")
        last_hb = time.time()
        try:
            while True:
                if time.time() - last_hb > 30:
                    simulator.send_heartbeat()
                    last_hb = time.time()
                session = simulator.poll_waiting_session()
                if session:
                    simulator.execute_session(session)
                time.sleep(args.poll_interval)
        except KeyboardInterrupt:
            print("\n[SIM] Simulator dihentikan.")
    else:
        session = simulator.poll_waiting_session()
        if session:
            simulator.execute_session(session)
        else:
            print("[SIM] Tidak ada sesi 'waiting' untuk perangkat ini.")


if __name__ == "__main__":
    main()
