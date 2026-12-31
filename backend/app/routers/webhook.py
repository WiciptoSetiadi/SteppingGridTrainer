import logging
from typing import Optional
import httpx
from fastapi import APIRouter, BackgroundTasks, Depends, Request, status
from app.core.security import verify_webhook_signature
from app.repositories.supabase_repo import SupabaseRepository
from app.services.ai_pipeline import AIPipeline
from app.models.schemas import SessionCompletedWebhook

logger = logging.getLogger(__name__)
router = APIRouter(tags=["Webhooks"])


async def run_pipeline_task(session_id: int, http_client: Optional[httpx.AsyncClient] = None):
    try:
        repo = SupabaseRepository(client=http_client)
        pipeline = AIPipeline(repo=repo)
        await pipeline.run(session_id=session_id)
    except Exception as exc:
        logger.error("Gagal menjalankan AI pipeline untuk session_id=%s (%s)", session_id, type(exc).__name__)


@router.post(
    "/webhook/session-completed",
    status_code=status.HTTP_202_ACCEPTED,
    dependencies=[Depends(verify_webhook_signature)]
)
async def handle_session_completed(
    payload: SessionCompletedWebhook,
    request: Request,
    background_tasks: BackgroundTasks
):
    """
    Webhook receiver dari Supabase Database Webhook (SDD 3.2.8).
    Dipanggil otomatis saat training_session berstatus 'completed'.
    Mereturn status 202 Accepted dan memproses ekstraksi metrik serta AI di background.
    """
    session_id: Optional[int] = None
    if payload.record is not None:
        if payload.record.session_status == "completed":
            session_id = payload.record.session_id
    else:
        if payload.session_status == "completed" and payload.session_id is not None:
            session_id = payload.session_id

    if not session_id or session_id <= 0:
        return {
            "status": "ignored",
            "message": "Payload tidak memuat session_id valid atau status sesi bukan 'completed'."
        }

    http_client: Optional[httpx.AsyncClient] = getattr(request.app.state, "http_client", None)
    background_tasks.add_task(run_pipeline_task, session_id, http_client)

    return {
        "status": "accepted",
        "message": f"Analitik AI untuk session_id={session_id} telah dijadwalkan.",
        "session_id": session_id
    }
