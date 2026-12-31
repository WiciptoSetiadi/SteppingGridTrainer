from datetime import datetime, timedelta
from unittest.mock import AsyncMock
import pytest
from app.models.schemas import StepLogItem
from app.services.ai_pipeline import AIPipeline


def _completed_session(session_id: int = 10, mode_name: str = "Acak Reaksi"):
    now = datetime.utcnow()
    return {
        "session_id": session_id,
        "user_id": 1,
        "session_status": "completed",
        "started_at": now,
        "ended_at": now + timedelta(seconds=10),
        "training_mode": {"mode_name": mode_name},
        "session_config": {
            "layout_id": 1,
            "target_tempo_ms": 1500,
            "layout": {"layout_code": "SQUARE_2X2"},
        },
    }


@pytest.mark.asyncio
async def test_pipeline_rejects_non_completed_session():
    repo = AsyncMock()
    repo.get_session.return_value = {
        "session_id": 10,
        "user_id": 1,
        "session_status": "running",
    }
    pipeline = AIPipeline(repo=repo)
    with pytest.raises(ValueError, match="completed"):
        await pipeline.run(session_id=10)
    repo.upsert_session_result.assert_not_awaited()
    repo.insert_ai_prediction.assert_not_awaited()
    repo.insert_ai_recommendation.assert_not_awaited()


@pytest.mark.asyncio
async def test_pipeline_idempotent_returns_existing_without_duplicates():
    repo = AsyncMock()
    repo.get_session.return_value = _completed_session(10)
    repo.get_session_result.return_value = {
        "session_id": 10,
        "total_steps": 4,
        "correct_steps": 4,
        "incorrect_steps": 0,
        "accuracy_percent": 100.0,
        "total_duration_ms": 4000,
        "average_reaction_ms": 900.0,
        "left_right_ratio": 1.0,
    }
    repo.get_latest_ai_prediction.return_value = {
        "session_id": 10,
        "model_version": "linreg-v1",
        "predicted_value": 0.0,
        "prediction_unit": "sessions",
        "confidence_score": 0.5,
        "notes": "Target tercapai",
    }
    repo.get_latest_ai_recommendation.return_value = {
        "session_id": 10,
        "recommended_mode": "Acak Reaksi",
        "recommended_tempo_ms": 1350,
        "recommendation_text": "Luar biasa",
    }

    pipeline = AIPipeline(repo=repo)
    result = await pipeline.run(session_id=10, force=False)
    assert result.session_id == 10
    assert result.features.accuracy_percent == 100.0
    assert result.recommendation.recommended_mode == "Acak Reaksi"
    repo.upsert_session_result.assert_not_awaited()
    repo.insert_ai_prediction.assert_not_awaited()
    repo.insert_ai_recommendation.assert_not_awaited()


@pytest.mark.asyncio
async def test_pipeline_recovers_partial_failure_without_duplicating_result_or_prediction():
    repo = AsyncMock()
    repo.get_session.return_value = _completed_session(10, mode_name="Acak Reaksi")
    repo.get_session_result.return_value = {
        "session_id": 10,
        "total_steps": 4,
        "correct_steps": 4,
        "incorrect_steps": 0,
        "accuracy_percent": 95.0,
        "total_duration_ms": 4000,
        "average_reaction_ms": 900.0,
        "left_right_ratio": 1.0,
    }
    repo.get_latest_ai_prediction.return_value = {
        "session_id": 10,
        "model_version": "linreg-v1",
        "predicted_value": 0.0,
        "prediction_unit": "sessions",
        "confidence_score": 0.5,
        "notes": "Sudah ada",
    }
    repo.get_latest_ai_recommendation.return_value = None
    repo.get_user_session_history.return_value = [
        {"session_id": 8, "accuracy_percent": 92.0},
        {"session_id": 9, "accuracy_percent": 93.0},
        {"session_id": 10, "accuracy_percent": 95.0},
    ]

    pipeline = AIPipeline(repo=repo)
    result = await pipeline.run(session_id=10, force=False)
    repo.upsert_session_result.assert_not_awaited()
    repo.insert_ai_prediction.assert_not_awaited()
    repo.insert_ai_recommendation.assert_awaited_once()
    # 3 distinct sessions >= 90% from Acak Reaksi -> Tempo Dinamis
    assert result.recommendation.recommended_mode == "Tempo Dinamis"


@pytest.mark.asyncio
async def test_pipeline_force_recomputes_even_when_existing():
    now = datetime.utcnow()
    repo = AsyncMock()
    repo.get_session.return_value = _completed_session(10, mode_name="Sekuensial")
    repo.get_session_steps.return_value = [
        StepLogItem(
            session_id=10,
            position_id=1,
            step_number=1,
            event_type="target_hit",
            is_correct=True,
            reaction_time_ms=800,
            event_at=now,
            side="L",
        ),
        StepLogItem(
            session_id=10,
            position_id=2,
            step_number=2,
            event_type="target_hit",
            is_correct=True,
            reaction_time_ms=900,
            event_at=now + timedelta(seconds=1),
            side="R",
        ),
    ]
    repo.get_user_session_history.return_value = [
        {"session_id": 10, "accuracy_percent": 100.0}
    ]

    pipeline = AIPipeline(repo=repo)
    await pipeline.run(session_id=10, force=True)
    repo.upsert_session_result.assert_awaited_once()
    repo.insert_ai_prediction.assert_awaited_once()
    repo.insert_ai_recommendation.assert_awaited_once()
