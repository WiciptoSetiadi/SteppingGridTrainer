import pytest
from app.models.schemas import SessionFeatures
from app.services.recommendation_engine import RecommendationEngine


def _features(session_id: int, accuracy: float, avg_reaction: float = 1100.0) -> SessionFeatures:
    return SessionFeatures(
        session_id=session_id,
        total_steps=20,
        correct_steps=int(round(accuracy / 5)),
        incorrect_steps=max(0, 20 - int(round(accuracy / 5))),
        accuracy_percent=accuracy,
        total_duration_ms=25000,
        average_reaction_ms=avg_reaction,
        left_right_ratio=1.0,
    )


def test_recommendation_high_accuracy_tempo_speedup():
    rec = RecommendationEngine.recommend(
        session_id=1,
        features=_features(1, 95.0),
        current_mode="Sekuensial",
        current_tempo_ms=1500,
    )
    assert rec.recommended_tempo_ms == 1350
    assert rec.recommended_mode == "Sekuensial"
    assert "dipercepat 10%" in rec.recommendation_text


def test_recommendation_advances_mode_after_streak():
    history = [
        {"session_id": 1, "accuracy_percent": 92.0},
        {"session_id": 2, "accuracy_percent": 94.0},
    ]
    rec = RecommendationEngine.recommend(
        session_id=3,
        features=_features(3, 95.0, 1000.0),
        current_mode="Sekuensial",
        current_tempo_ms=1350,
        history_results=history,
    )
    assert rec.recommended_mode == "Acak Reaksi"
    assert "Acak Reaksi" in rec.recommendation_text


def test_recommendation_does_not_double_count_current_session():
    # History already includes session_id=2 (the current session) + 1 prior high session = only 2 distinct!
    history = [
        {"session_id": 1, "accuracy_percent": 92.0},
        {"session_id": 2, "accuracy_percent": 95.0},
    ]
    rec = RecommendationEngine.recommend(
        session_id=2,
        features=_features(2, 95.0, 1000.0),
        current_mode="Sekuensial",
        current_tempo_ms=1500,
        history_results=history,
    )
    assert rec.recommended_mode == "Sekuensial"


def test_recommendation_resets_streak_on_interruption():
    history = [
        {"session_id": 1, "accuracy_percent": 95.0},
        {"session_id": 2, "accuracy_percent": 65.0},
    ]
    rec = RecommendationEngine.recommend(
        session_id=3,
        features=_features(3, 92.0),
        current_mode="Sekuensial",
        current_tempo_ms=1500,
        history_results=history,
    )
    assert rec.recommended_mode == "Sekuensial"


def test_recommendation_final_mode_and_unknown_mode():
    history = [
        {"session_id": 1, "accuracy_percent": 92.0},
        {"session_id": 2, "accuracy_percent": 94.0},
    ]
    final_rec = RecommendationEngine.recommend(
        session_id=3,
        features=_features(3, 95.0),
        current_mode="Tempo Dinamis",
        current_tempo_ms=1000,
        history_results=history,
    )
    assert final_rec.recommended_mode == "Tempo Dinamis"

    unknown_rec = RecommendationEngine.recommend(
        session_id=3,
        features=_features(3, 95.0),
        current_mode="Mode Kustom",
        current_tempo_ms=1000,
        history_results=history,
    )
    assert unknown_rec.recommended_mode == "Acak Reaksi"


@pytest.mark.parametrize(
    "accuracy,expected_tempo",
    [
        (69.99, 1725),
        (70.0, 1500),
        (89.99, 1500),
        (90.0, 1350),
    ],
)
def test_recommendation_accuracy_boundaries(accuracy, expected_tempo):
    rec = RecommendationEngine.recommend(
        session_id=10,
        features=_features(10, accuracy),
        current_mode="Sekuensial",
        current_tempo_ms=1500,
    )
    assert rec.recommended_tempo_ms == expected_tempo


def test_recommendation_tempo_bounds_clamped():
    fast = RecommendationEngine.recommend(
        session_id=11,
        features=_features(11, 95.0),
        current_mode="Sekuensial",
        current_tempo_ms=400,
    )
    assert fast.recommended_tempo_ms == 600

    slow = RecommendationEngine.recommend(
        session_id=12,
        features=_features(12, 50.0),
        current_mode="Sekuensial",
        current_tempo_ms=5500,
    )
    assert slow.recommended_tempo_ms == 5000


def test_recommendation_moderate_accuracy_maintain():
    rec = RecommendationEngine.recommend(
        session_id=1,
        features=_features(1, 80.0, 1250.0),
        current_mode="Sekuensial",
        current_tempo_ms=1500,
    )
    assert rec.recommended_tempo_ms == 1500
    assert rec.recommended_mode == "Sekuensial"
    assert "stabil" in rec.recommendation_text.lower()


def test_recommendation_low_accuracy_slowdown():
    rec = RecommendationEngine.recommend(
        session_id=1,
        features=_features(1, 50.0, 1800.0),
        current_mode="Sekuensial",
        current_tempo_ms=1500,
    )
    assert rec.recommended_tempo_ms == 1725
    assert rec.recommended_mode == "Sekuensial"
    assert "diperlambat 15%" in rec.recommendation_text
