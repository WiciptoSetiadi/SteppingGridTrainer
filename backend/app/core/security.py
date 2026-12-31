import hmac
import logging
import time
from dataclasses import dataclass
from typing import Any, Dict, Optional
import httpx
import jwt
from fastapi import Depends, HTTPException, Header, Request, status
from app.core.config import settings

logger = logging.getLogger(__name__)

_JWKS_CACHE: Dict[str, Any] = {"keys": None, "fetched_at": 0.0, "url": None}
_JWKS_TTL_SECONDS = 300.0


@dataclass(frozen=True)
class AuthenticatedUser:
    auth_uid: str
    email: Optional[str] = None
    role: str = "authenticated"


def clear_jwks_cache() -> None:
    _JWKS_CACHE["keys"] = None
    _JWKS_CACHE["fetched_at"] = 0.0
    _JWKS_CACHE["url"] = None


def verify_webhook_signature(
    x_webhook_secret: Optional[str] = Header(None, alias="X-Webhook-Secret")
) -> bool:
    """
    Memverifikasi secret webhook dari Supabase Database Webhook atau Edge Function.
    Fail-closed: jika WEBHOOK_SECRET tidak dikonfigurasi, permintaan ditolak.
    """
    configured_secret = (settings.WEBHOOK_SECRET or "").strip()
    if not configured_secret:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Webhook authentication belum dikonfigurasi pada server."
        )

    if not x_webhook_secret:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Header X-Webhook-Secret wajib disertakan."
        )

    if not hmac.compare_digest(x_webhook_secret, configured_secret):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="X-Webhook-Secret tidak valid."
        )
    return True


async def _fetch_jwks(jwks_url: str, force_refresh: bool = False, client: Optional[httpx.AsyncClient] = None) -> Dict[str, Any]:
    now = time.monotonic()
    if (
        not force_refresh
        and _JWKS_CACHE["keys"] is not None
        and _JWKS_CACHE["url"] == jwks_url
        and (now - _JWKS_CACHE["fetched_at"]) < _JWKS_TTL_SECONDS
    ):
        return _JWKS_CACHE["keys"]

    if client is not None:
        resp = await client.get(jwks_url, timeout=5.0)
        resp.raise_for_status()
        jwks_data = resp.json()
    else:
        async with httpx.AsyncClient(timeout=5.0) as tmp_client:
            resp = await tmp_client.get(jwks_url)
            resp.raise_for_status()
            jwks_data = resp.json()

    _JWKS_CACHE["keys"] = jwks_data
    _JWKS_CACHE["fetched_at"] = now
    _JWKS_CACHE["url"] = jwks_url
    return jwks_data


async def _decode_supabase_jwt(token: str, http_client: Optional[httpx.AsyncClient] = None) -> Dict[str, Any]:
    try:
        header = jwt.get_unverified_header(token)
    except jwt.InvalidTokenError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token autentikasi tidak valid."
        )

    alg = header.get("alg", "")
    issuer = settings.resolved_jwt_issuer
    audience = settings.SUPABASE_JWT_AUDIENCE

    if alg == "HS256":
        secret = (settings.SUPABASE_JWT_SECRET or "").strip()
        if not secret:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Verifikasi HS256 JWT belum dikonfigurasi pada server."
            )
        return jwt.decode(
            token,
            secret,
            algorithms=["HS256"],
            audience=audience,
            issuer=issuer,
            options={"require": ["exp", "sub", "aud", "iss"]},
        )

    if alg in ("RS256", "ES256"):
        kid = header.get("kid")
        jwks_url = settings.resolved_jwks_url
        try:
            jwks = await _fetch_jwks(jwks_url, force_refresh=False, client=http_client)
        except Exception:
            logger.error("Gagal mengambil JWKS dari Supabase")
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Layanan verifikasi token sedang tidak tersedia."
            )

        matching = [k for k in jwks.get("keys", []) if (not kid or k.get("kid") == kid)]
        if not matching and kid:
            # Key rotation fallback: refresh JWKS once
            try:
                jwks = await _fetch_jwks(jwks_url, force_refresh=True, client=http_client)
            except Exception:
                logger.error("Gagal menyegarkan JWKS dari Supabase")
                raise HTTPException(
                    status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                    detail="Layanan verifikasi token sedang tidak tersedia."
                )
            matching = [k for k in jwks.get("keys", []) if k.get("kid") == kid]

        if not matching:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Signing key token tidak ditemukan."
            )

        public_key = jwt.algorithms.get_default_algorithms()[alg].from_jwk(matching[0])
        return jwt.decode(
            token,
            public_key,
            algorithms=[alg],
            audience=audience,
            issuer=issuer,
            options={"require": ["exp", "sub", "aud", "iss"]},
        )

    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Algoritma token tidak didukung."
    )


async def get_current_user(
    request: Request,
    authorization: Optional[str] = Header(None, alias="Authorization"),
) -> AuthenticatedUser:
    """
    Validasi langsung Supabase JWT (HS256 via SUPABASE_JWT_SECRET atau RS256/ES256 via JWKS).
    Fail-closed bila konfigurasi verifikasi tidak tersedia.
    """
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Header Authorization: Bearer <token> wajib disertakan."
        )

    token = authorization[7:].strip()
    if not token:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token Bearer tidak boleh kosong."
        )

    http_client: Optional[httpx.AsyncClient] = getattr(request.app.state, "http_client", None)
    try:
        claims = await _decode_supabase_jwt(token, http_client=http_client)
    except HTTPException:
        raise
    except jwt.ExpiredSignatureError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token autentikasi telah kedaluwarsa."
        )
    except jwt.InvalidTokenError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token autentikasi tidak valid."
        )

    auth_uid = str(claims.get("sub") or "").strip()
    if not auth_uid:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Identitas subjek (sub) tidak ditemukan dalam token."
        )

    return AuthenticatedUser(
        auth_uid=auth_uid,
        email=claims.get("email"),
        role=str(claims.get("role") or "authenticated"),
    )
