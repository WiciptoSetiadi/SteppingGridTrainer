import logging
from contextlib import asynccontextmanager
import httpx
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from app.core.config import settings
from app.routers import health, webhook, analytics

# Setup logging
logging.basicConfig(
    level=logging.INFO if not settings.DEBUG else logging.DEBUG,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s"
)
logger = logging.getLogger("stepping_grid_backend")


@asynccontextmanager
async def lifespan(app: FastAPI):
    logger.info("Stepping Grid Trainer AI Backend Service v%s dimulai.", settings.APP_VERSION)
    logger.info("Target Supabase: %s", settings.SUPABASE_URL)
    if not (settings.WEBHOOK_SECRET or "").strip():
        logger.warning("WEBHOOK_SECRET belum dikonfigurasi; endpoint webhook akan menolak request (fail-closed).")
    async with httpx.AsyncClient(timeout=10.0) as http_client:
        app.state.http_client = http_client
        yield
    logger.info("Stepping Grid Trainer AI Backend Service dimatikan.")


app = FastAPI(
    title=settings.APP_NAME,
    version=settings.APP_VERSION,
    description="Backend Layanan Sistem Cerdas (AI & Analytics) untuk Stepping Grid Trainer Stroke Rehabilitation",
    docs_url="/docs",
    redoc_url="/redoc",
    lifespan=lifespan
)

# Restrict CORS to explicit origin allowlist (never wildcard with credentials)
allowed_origins = settings.cors_origins_list
app.add_middleware(
    CORSMiddleware,
    allow_origins=allowed_origins,
    allow_credentials=bool(allowed_origins),
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type", "X-Webhook-Secret"],
)

# Register routers
app.include_router(health.router)
app.include_router(webhook.router)
app.include_router(analytics.router)


if __name__ == "__main__":
    import uvicorn
    uvicorn.run(
        "app.main:app",
        host=settings.HOST,
        port=settings.PORT,
        reload=settings.DEBUG
    )
