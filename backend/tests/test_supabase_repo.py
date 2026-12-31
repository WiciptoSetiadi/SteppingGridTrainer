import httpx
import pytest
from app.repositories.supabase_repo import SupabaseRepository


@pytest.mark.asyncio
@pytest.mark.parametrize("status_code", [401, 404, 500])
async def test_supabase_repo_raises_on_http_error(status_code):
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(status_code=status_code, json={"message": "error"})

    transport = httpx.MockTransport(handler)
    async with httpx.AsyncClient(transport=transport) as client:
        repo = SupabaseRepository(client=client)
        with pytest.raises(httpx.HTTPStatusError):
            await repo.get_session(1)
        with pytest.raises(httpx.HTTPStatusError):
            await repo.check_session_result_exists(1)
        with pytest.raises(httpx.HTTPStatusError):
            await repo.get_session_steps(1)
        with pytest.raises(httpx.HTTPStatusError):
            await repo.get_user_session_history(1)


@pytest.mark.asyncio
async def test_supabase_repo_reuses_shared_client_and_returns_empty_on_200():
    calls = 0

    def handler(request: httpx.Request) -> httpx.Response:
        nonlocal calls
        calls += 1
        return httpx.Response(status_code=200, json=[])

    transport = httpx.MockTransport(handler)
    async with httpx.AsyncClient(transport=transport) as client:
        repo = SupabaseRepository(client=client)
        assert await repo.get_session(1) is None
        assert await repo.check_session_result_exists(1) is False
        assert await repo.get_session_steps(1) == []
        assert await repo.get_user_session_history(1) == []
        assert calls == 4
        assert not client.is_closed
