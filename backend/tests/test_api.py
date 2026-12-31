from datetime import datetime, timedelta, timezone
from unittest.mock import AsyncMock, patch
import jwt
import pytest
from fastapi.testclient import TestClient
from app.main import app
from app.core.config import settings
from app.routers.analytics import clear_force_cooldowns

TEST_JWT_SECRET = "synthetic-test-hs256-secret-key-min-32-bytes"
TEST_ISSUER = "http://localhost:54321/auth/v1"

client = TestClient(app)


def _make_jwt(
    sub: str = "11111111-1111-1111-1111-111111111111",
    secret: str = TEST_JWT_SECRET,
    issuer: str = TEST_ISSUER,
    audience: str = "authenticated",
    expires_delta: timedelta = timedelta(minutes=15),
) -> str:
    now = datetime.now(timezone.utc)
    payload = {
        "sub": sub,
        "iss": issuer,
        "aud": audience,
        "role": "authenticated",
        "iat": int(now.timestamp()),
        "exp": int((now + expires_delta).timestamp()),
    }
    return jwt.encode(payload, secret, algorithm="HS256")


@pytest.fixture(autouse=True)
def _reset_auth_and_cooldown(monkeypatch):
    clear_force_cooldowns()
    monkeypatch.setattr(settings, "SUPABASE_URL", "http://localhost:54321")
    monkeypatch.setattr(settings, "SUPABASE_JWT_SECRET", TEST_JWT_SECRET)
    monkeypatch.setattr(settings, "SUPABASE_JWT_ISSUER", TEST_ISSUER)
    monkeypatch.setattr(settings, "SUPABASE_JWT_AUDIENCE", "authenticated")


def test_health_check_endpoint():
    response = client.get("/health")
    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "healthy"
    assert "version" in data


def test_webhook_fails_closed_when_secret_unset(monkeypatch):
    monkeypatch.setattr(settings, "WEBHOOK_SECRET", None)
    payload = {
        "type": "UPDATE",
        "table": "training_session",
        "record": {"session_id": 9999, "session_status": "completed", "user_id": 1},
    }
    response = client.post("/webhook/session-completed", json=payload)
    assert response.status_code == 503


def test_webhook_rejects_missing_or_wrong_secret(monkeypatch):
    monkeypatch.setattr(settings, "WEBHOOK_SECRET", "test-secret-value")
    payload = {
        "type": "UPDATE",
        "table": "training_session",
        "record": {"session_id": 9999, "session_status": "completed", "user_id": 1},
    }
    assert client.post("/webhook/session-completed", json=payload).status_code == 401
    assert (
        client.post(
            "/webhook/session-completed",
            json=payload,
            headers={"X-Webhook-Secret": "wrong-secret"},
        ).status_code
        == 401
    )


def test_webhook_session_completed_accepts_background_task(monkeypatch):
    monkeypatch.setattr(settings, "WEBHOOK_SECRET", "test-secret-value")
    payload = {
        "type": "UPDATE",
        "table": "training_session",
        "record": {"session_id": 9999, "session_status": "completed", "user_id": 1},
    }
    with patch("app.routers.webhook.run_pipeline_task", new_callable=AsyncMock) as mock_task:
        response = client.post(
            "/webhook/session-completed",
            json=payload,
            headers={"X-Webhook-Secret": "test-secret-value"},
        )
    assert response.status_code == 202
    data = response.json()
    assert data["status"] == "accepted"
    assert data["session_id"] == 9999
    mock_task.assert_called_once()


def test_webhook_ignores_non_completed_record_and_direct_payload(monkeypatch):
    monkeypatch.setattr(settings, "WEBHOOK_SECRET", "test-secret-value")
    headers = {"X-Webhook-Secret": "test-secret-value"}
    for body in (
        {"record": {"session_id": 9999, "session_status": "running"}},
        {"session_id": 9999, "session_status": "running"},
        {"session_id": 9999},
    ):
        resp = client.post("/webhook/session-completed", json=body, headers=headers)
        assert resp.status_code == 202
        assert resp.json()["status"] == "ignored"


def test_webhook_rejects_malformed_session_id_type(monkeypatch):
    monkeypatch.setattr(settings, "WEBHOOK_SECRET", "test-secret-value")
    response = client.post(
        "/webhook/session-completed",
        json={"session_id": "not-an-int", "session_status": "completed"},
        headers={"X-Webhook-Secret": "test-secret-value"},
    )
    assert response.status_code == 422


def test_analytics_rejects_missing_expired_and_invalid_jwt():
    assert client.get("/api/users/1/insights").status_code == 401
    assert client.post("/api/sessions/10/analyze").status_code == 401

    expired = _make_jwt(expires_delta=timedelta(minutes=-5))
    assert (
        client.get("/api/users/1/insights", headers={"Authorization": f"Bearer {expired}"}).status_code
        == 401
    )

    bad_sig = _make_jwt(secret="wrong-secret-key-at-least-32-bytes-long")
    assert (
        client.get("/api/users/1/insights", headers={"Authorization": f"Bearer {bad_sig}"}).status_code
        == 401
    )


def test_analytics_blocks_cross_user_access_idor():
    token = _make_jwt(sub="11111111-1111-1111-1111-111111111111")
    mock_repo = AsyncMock()
    mock_repo.get_user_by_auth_uid.return_value = {"user_id": 1}
    mock_repo.get_session.return_value = {"session_id": 99, "user_id": 2, "session_status": "completed"}

    with patch("app.routers.analytics._build_repo", return_value=mock_repo):
        ins_resp = client.get("/api/users/2/insights", headers={"Authorization": f"Bearer {token}"})
        an_resp = client.post("/api/sessions/99/analyze", headers={"Authorization": f"Bearer {token}"})

    assert ins_resp.status_code == 403
    assert an_resp.status_code == 403


def test_analyze_sanitizes_internal_errors_and_rate_limits_force():
    token = _make_jwt(sub="11111111-1111-1111-1111-111111111111")
    mock_repo = AsyncMock()
    mock_repo.get_user_by_auth_uid.return_value = {"user_id": 1}
    mock_repo.get_session.return_value = {"session_id": 42, "user_id": 1, "session_status": "completed"}

    with patch("app.routers.analytics._build_repo", return_value=mock_repo), patch(
        "app.routers.analytics.AIPipeline.run", new_callable=AsyncMock
    ) as mock_run:
        mock_run.side_effect = RuntimeError("sensitive internal db connection string")
        first = client.post("/api/sessions/42/analyze?force=true", headers={"Authorization": f"Bearer {token}"})
        second = client.post("/api/sessions/42/analyze?force=true", headers={"Authorization": f"Bearer {token}"})

    assert first.status_code == 500
    assert "sensitive" not in first.text
    assert first.json()["detail"] == "Terjadi kesalahan internal saat memproses analisis."
    assert second.status_code == 429


def test_user_insights_returns_owner_prediction_and_recommendation():
    token = _make_jwt(sub="11111111-1111-1111-1111-111111111111")
    mock_repo = AsyncMock()
    mock_repo.get_user_by_auth_uid.return_value = {"user_id": 1}
    mock_repo.get_user_session_history.return_value = [{"session_id": 10, "accuracy_percent": 82.0}]
    mock_repo.get_latest_ai_prediction.return_value = {
        "session_id": 10,
        "predicted_value": 2.0,
        "prediction_unit": "sessions",
    }
    mock_repo.get_latest_ai_recommendation.return_value = {
        "session_id": 10,
        "recommended_mode": "Sekuensial",
        "recommended_tempo_ms": 1500,
    }
    with patch("app.routers.analytics._build_repo", return_value=mock_repo):
        response = client.get("/api/users/1/insights", headers={"Authorization": f"Bearer {token}"})
    assert response.status_code == 200
    data = response.json()
    assert data["has_data"] is True
    assert data["total_sessions"] == 1
    assert data["latest_prediction"]["prediction_unit"] == "sessions"
    assert data["latest_recommendation"]["recommended_mode"] == "Sekuensial"
