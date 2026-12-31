import logging
import time
from typing import Dict, Optional
import httpx
from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from app.core.config import settings
from app.core.security import AuthenticatedUser, get_current_user
from app.services.ai_pipeline import AIPipeline
from app.repositories.supabase_repo import SupabaseRepository
from app.models.schemas import FullAnalysisResult

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api", tags=["Analytics"])

_LAST_FORCE_RUN: Dict[int, float] = {}


def clear_force_cooldowns() -> None:
    _LAST_FORCE_RUN.clear()


def _build_repo(request: Request) -> SupabaseRepository:
    http_client: Optional[httpx.AsyncClient] = getattr(request.app.state, "http_client", None)
    return SupabaseRepository(client=http_client)


async def _resolve_app_user_id(repo: SupabaseRepository, auth_user: AuthenticatedUser) -> int:
    app_user = await repo.get_user_by_auth_uid(auth_user.auth_uid)
    if not app_user or app_user.get("user_id") is None:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Profil pengguna belum terdaftar atau tidak memiliki akses."
        )
    return int(app_user["user_id"])


@router.post("/sessions/{session_id}/analyze", response_model=FullAnalysisResult)
async def analyze_session(
    session_id: int,
    request: Request,
    force: bool = Query(default=False, description="Paksa perhitungan ulang meskipun sudah ada session_result"),
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """
    Memicu analisis AI secara sinkron untuk sesi milik pengguna terautentikasi.
    Otorisasi: memetakan sub JWT ke app_user.user_id dan memverifikasi kepemilikan sesi.
    """
    try:
        repo = _build_repo(request)
        owner_user_id = await _resolve_app_user_id(repo, current_user)

        session_data = await repo.get_session(session_id)
        if not session_data:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail=f"Sesi dengan ID {session_id} tidak ditemukan."
            )

        if int(session_data.get("user_id", -1)) != owner_user_id:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Anda tidak memiliki izin mengakses sesi ini."
            )

        if force:
            now = time.monotonic()
            last = _LAST_FORCE_RUN.get(session_id)
            if last is not None and (now - last) < settings.FORCE_REANALYZE_COOLDOWN_SECONDS:
                raise HTTPException(
                    status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                    detail="Perhitungan ulang terlalu sering. Tunggu beberapa saat sebelum mencoba lagi."
                )
            _LAST_FORCE_RUN[session_id] = now

        pipeline = AIPipeline(repo=repo)
        result = await pipeline.run(session_id=session_id, force=force)
        return result
    except HTTPException:
        raise
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as exc:
        logger.error("Kesalahan internal saat memproses analisis untuk session_id=%s (%s)", session_id, type(exc).__name__)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Terjadi kesalahan internal saat memproses analisis."
        )


@router.get("/users/{user_id}/insights")
async def get_user_insights(
    user_id: int,
    request: Request,
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """
    Mengambil ringkasan sesi, prediksi AI, dan rekomendasi terbaru milik pengguna terautentikasi.
    Tidak pernah mempercayai user_id dari path sebagai bukti identitas.
    """
    try:
        repo = _build_repo(request)
        owner_user_id = await _resolve_app_user_id(repo, current_user)
        if owner_user_id != user_id:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Anda tidak memiliki izin mengakses data pasien lain."
            )

        history = await repo.get_user_session_history(owner_user_id)
        if not history:
            return {
                "user_id": owner_user_id,
                "has_data": False,
                "message": "Belum ada sesi latihan yang diselesaikan."
            }

        latest = history[-1]
        latest_session_id = latest.get("session_id")
        latest_prediction = None
        latest_recommendation = None
        if latest_session_id is not None:
            latest_prediction = await repo.get_latest_ai_prediction(int(latest_session_id))
            latest_recommendation = await repo.get_latest_ai_recommendation(int(latest_session_id))

        return {
            "user_id": owner_user_id,
            "has_data": True,
            "total_sessions": len(history),
            "latest_session": latest,
            "latest_prediction": latest_prediction,
            "latest_recommendation": latest_recommendation,
        }
    except HTTPException:
        raise
    except Exception as exc:
        logger.error("Kesalahan internal saat mengambil insights untuk user_id=%s (%s)", user_id, type(exc).__name__)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Terjadi kesalahan internal saat mengambil insight pasien."
        )
