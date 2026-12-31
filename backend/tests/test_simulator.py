import pytest
from simulator.esp32_client import ESP32Simulator


def test_simulator_requires_device_key():
    with pytest.raises(ValueError, match="DEVICE_API_KEY"):
        ESP32Simulator("http://localhost:54321", device_key="")
    with pytest.raises(ValueError, match="DEVICE_API_KEY"):
        ESP32Simulator("http://localhost:54321", device_key="short")


def test_simulator_sequential_repetitions_calculate_exact_targets():
    layout = {
        "sequential_pattern": ["FR", "BR", "FL", "BL"],
        "tile_position": [
            {"position_id": 1, "position_code": "FL"},
            {"position_id": 2, "position_code": "FR"},
            {"position_id": 3, "position_code": "BL"},
            {"position_id": 4, "position_code": "BR"},
        ],
    }
    seq = ESP32Simulator.compute_target_sequence(
        layout=layout,
        mode_name="Sekuensial",
        total_targets=12,
        mode_parameters={"repetitions": 3},
    )
    assert len(seq) == 12
    assert [p["position_code"] for p in seq[:4]] == ["FR", "BR", "FL", "BL"]


def test_simulator_reactive_rounds_match_total_targets():
    layout = {
        "sequential_pattern": ["F", "C", "L", "C", "R", "C"],
        "tile_position": [
            {"position_id": 9, "position_code": "F"},
            {"position_id": 10, "position_code": "L"},
            {"position_id": 11, "position_code": "C"},
            {"position_id": 12, "position_code": "R"},
        ],
    }
    seq = ESP32Simulator.compute_target_sequence(
        layout=layout,
        mode_name="Acak Reaksi",
        total_targets=7,
        mode_parameters={"repetitions": 7},
    )
    assert len(seq) == 7
