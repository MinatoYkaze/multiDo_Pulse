from datetime import datetime, timedelta, timezone
from urllib.parse import parse_qs, urlparse

from app import auth, models
from app.Oauth import oauth


def test_health_and_openapi_routes(client):
    assert client.get("/").status_code == 200
    assert client.get("/health").json() == {"status": "ok"}
    assert client.get("/auth/health").json() == {"status": "ok"}

    spec = client.get("/openapi.json").json()
    paths = spec["paths"]
    for expected in (
        "/auth/google/login",
        "/auth/google/callback",
        "/auth/google/native/login",
        "/auth/google/native/callback",
        "/auth/google.native/exhange",
        "/auth/google/native/exchange",
        "/auth/google/verify",
        "/auth/refresh",
        "/auth/me",
        "/auth/Logout",
        "/groups/invitations",
        "/groups/invitations/{invitation_id}/respond",
        "/groups/{group_id}/tasks/{task_id}/my-assignment",
    ):
        assert expected in paths


def test_jwt_validation_and_deleted_user_rejected(client, db_session, make_user, auth_headers):
    assert client.get("/auth/me").status_code == 401
    assert client.get("/auth/me", headers={"Authorization": "Bearer bad.jwt.token"}).status_code == 401

    user = make_user("Alice", "alice@example.com")
    # Refresh token must not be accepted as access token.
    ref_tok = auth.create_refresh_token(user.username, user.id, timedelta(days=1))
    assert client.get("/auth/me", headers={"Authorization": f"Bearer {ref_tok}"}).status_code == 401

    res = client.get("/auth/me", headers=auth_headers(user))
    assert res.status_code == 200
    assert res.json()["email"] == "alice@example.com"

    # Deleting user invalidates existing access tokens immediately.
    headers = auth_headers(user)
    db_session.delete(user)
    db_session.commit()
    assert client.get("/auth/me", headers=headers).status_code == 401


def test_dev_bypass_token_works(client):
    res = client.get("/auth/me", headers={"Authorization": "Bearer dev_secret_bypass_token"})
    assert res.status_code == 200
    assert res.json()["email"] == "developer@multido.local"


def test_refresh_token_and_logout_cookies(client, make_user):
    user = make_user("Bob", "bob@example.com")
    ref = auth.create_refresh_token(user.username, user.id, timedelta(days=7))
    acc = auth.access_token(user.username, user.id, timedelta(days=1))

    # Access token rejected on /auth/refresh
    assert client.post("/auth/refresh", json={"refresh_token": acc}).status_code == 401
    # Non-string refresh_token rejected cleanly (no 500)
    assert client.post("/auth/refresh", json={"refresh_token": 12345}).status_code == 401

    res = client.post("/auth/refresh", json={"refresh_token": ref})
    assert res.status_code == 200
    body = res.json()
    assert body["access_token"]
    assert body["refresh_token"]
    assert "access_token" in res.cookies
    assert "refresh_token" in res.cookies

    logout_res = client.post("/auth/Logout")
    assert logout_res.status_code == 200
    set_cookie_hdr = ",".join(logout_res.headers.get_list("set-cookie"))
    assert "access_token=" in set_cookie_hdr
    assert "refresh_token=" in set_cookie_hdr


def test_redirect_allowlist_blocks_open_redirects(client, monkeypatch):
    monkeypatch.setenv("CLIENT_ID", "test-client-id")

    async def fake_authorize_redirect(request, redirect_uri):
        from fastapi.responses import RedirectResponse

        return RedirectResponse(url=f"https://accounts.google.com/mock?redirect_uri={redirect_uri}", status_code=302)

    monkeypatch.setattr(oauth.google, "authorize_redirect", fake_authorize_redirect)

    # Disallowed external redirects must fail with 400
    for bad in (
        "https://evil.com/steal",
        "http://evil.com",
        "javascript:alert(1)",
        "multido://evil.com",
        "https://localhost@evil.com",
        "http://localhost:3000\r\nSet-Cookie: a=b",
    ):
        r = client.get("/auth/google/login", params={"redirect_url": bad}, follow_redirects=False)
        assert r.status_code == 400, f"Expected 400 for {bad!r}, got {r.status_code}"

    # Allowed redirects pass
    for ok in (
        "http://localhost:8080",
        "http://127.0.0.1:5173",
        "obsidiantodo://auth",
        "multido://auth/callback",
    ):
        r = client.get("/auth/google/login", params={"redirect_url": ok}, follow_redirects=False)
        assert r.status_code == 302, f"Expected 302 for {ok!r}, got {r.status_code}"

    # Configured ALLOWED_ORIGINS works too
    monkeypatch.setenv("ALLOWED_ORIGINS", "https://app.multido.dev")
    r_env = client.get("/auth/google/login", params={"redirect_url": "https://app.multido.dev/"}, follow_redirects=False)
    assert r_env.status_code == 302

    # Native login only permits native schemes
    r_nat_bad = client.get(
        "/auth/google/native/login",
        params={"redirect_url": "https://evil.com"},
        follow_redirects=False,
    )
    assert r_nat_bad.status_code == 400


def test_google_callback_escapes_xss_in_error_html(client):
    xss = '<img src=x onerror="alert(1)">'
    res = client.get("/auth/google/callback", params={"error": "access_denied", "error_description": xss})
    assert res.status_code == 200
    assert "<img src=x" not in res.text
    assert 'onerror="alert(1)"' not in res.text
    assert "&lt;img src=x onerror=&quot;alert(1)&quot;&gt;" in res.text


def test_native_oauth_callback_and_single_use_exchange(client, monkeypatch):
    monkeypatch.setenv("CLIENT_ID", "test-client-id")
    monkeypatch.setenv("CLIENT_SECRET", "test-client-secret")

    async def fake_authorize_access_token(request):
        return {
            "userinfo": {
                "sub": "native-google-sub-1",
                "email": "NativeUser@Example.com",
                "name": "Native User",
                "email_verified": True,
            }
        }

    monkeypatch.setattr(oauth.google, "authorize_access_token", fake_authorize_access_token)

    cb = client.get("/auth/google/native/callback", params={"code": "google-auth-code"})
    assert cb.status_code == 200
    assert "multido://auth/callback?code=" in cb.text

    # Extract one-time code from HTML href
    marker = 'href="multido://auth/callback?code='
    start = cb.text.index(marker) + len(marker)
    end = cb.text.index('"', start)
    one_time_code = cb.text[start:end]

    ex = client.post("/auth/google.native/exhange", json={"code": one_time_code})
    assert ex.status_code == 200
    data = ex.json()
    assert data["access_token"]
    assert data["refresh_token"]
    assert data["user"]["email"] == "nativeuser@example.com"

    # Replay must fail on both typos & alias endpoint
    replay1 = client.post("/auth/google.native/exhange", json={"code": one_time_code})
    assert replay1.status_code == 401
    replay2 = client.post("/auth/google/native/exchange", json={"code": one_time_code})
    assert replay2.status_code == 401


def test_native_exchange_alias_and_expired_code(client, db_session, make_user):
    user = make_user("Alias", "alias@example.com")
    expired_raw = "expired-raw-code"
    db_session.add(
        models.OAuthExchangeCode(
            code_hash=auth._hash_exchange_code(expired_raw),
            user_id=user.id,
            expires_at=datetime.now(timezone.utc) - timedelta(minutes=1),
            used=False,
        )
    )
    valid_raw = "valid-raw-code"
    db_session.add(
        models.OAuthExchangeCode(
            code_hash=auth._hash_exchange_code(valid_raw),
            user_id=user.id,
            expires_at=datetime.now(timezone.utc) + timedelta(minutes=5),
            used=False,
        )
    )
    db_session.commit()

    assert client.post("/auth/google/native/exchange", json={"code": expired_raw}).status_code == 401
    ok = client.post("/auth/google/native/exchange", json={"code": valid_raw})
    assert ok.status_code == 200
    assert ok.json()["user"]["id"] == user.id


def test_google_verify_validates_audience_and_email_verified(client, monkeypatch):
    monkeypatch.setenv("CLIENT_ID", "expected-client-id")

    class FakeResponse:
        def __init__(self, status_code, payload):
            self.status_code = status_code
            self._payload = payload

        def json(self):
            return self._payload

    class FakeAsyncClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def get(self, url, params=None, headers=None):
            tok = (params or {}).get("id_token")
            if tok == "wrong-aud":
                return FakeResponse(
                    200,
                    {
                        "iss": "https://accounts.google.com",
                        "aud": "evil-client-id",
                        "sub": "123",
                        "email": "victim@example.com",
                        "email_verified": "true",
                    },
                )
            if tok == "unverified":
                return FakeResponse(
                    200,
                    {
                        "iss": "https://accounts.google.com",
                        "aud": "expected-client-id",
                        "sub": "123",
                        "email": "victim@example.com",
                        "email_verified": "false",
                    },
                )
            if tok == "good":
                return FakeResponse(
                    200,
                    {
                        "iss": "https://accounts.google.com",
                        "aud": "expected-client-id",
                        "sub": "sub-good-1",
                        "email": "good@example.com",
                        "name": "Good User",
                        "email_verified": "true",
                    },
                )
            return FakeResponse(400, {"error": "invalid_token"})

    monkeypatch.setattr(auth.httpx, "AsyncClient", FakeAsyncClient)

    assert client.post("/auth/google/verify", json={}).status_code == 400
    assert client.post("/auth/google/verify", json={"id_token": "wrong-aud"}).status_code == 401
    assert client.post("/auth/google/verify", json={"id_token": "unverified"}).status_code == 401

    ok = client.post("/auth/google/verify", json={"id_token": "good"})
    assert ok.status_code == 200
    assert ok.json()["user"]["email"] == "good@example.com"
    assert ok.json()["access_token"]


def test_google_callback_fallback_exchange_and_https_cookies(client, monkeypatch):
    monkeypatch.setenv("CLIENT_ID", "test-client-id")
    monkeypatch.setenv("CLIENT_SECRET", "test-client-secret")

    async def fail_authlib(request):
        raise RuntimeError("session state lost")

    monkeypatch.setattr(oauth.google, "authorize_access_token", fail_authlib)

    class FakeResp:
        def __init__(self, status_code, data):
            self.status_code = status_code
            self._data = data
            self.text = str(data)

        def json(self):
            return self._data

    class FakeAsyncClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def post(self, url, data=None, headers=None):
            assert data["code"] == "fallback-code"
            return FakeResp(200, {"access_token": "google-acc-tok"})

        async def get(self, url, headers=None):
            return FakeResp(
                200,
                {
                    "sub": "fallback-sub-1",
                    "email": "fallback@example.com",
                    "name": "Fallback User",
                    "email_verified": True,
                },
            )

    monkeypatch.setattr(auth.httpx, "AsyncClient", FakeAsyncClient)

    res = client.get(
        "/auth/google/callback",
        params={"code": "fallback-code"},
        headers={"x-forwarded-proto": "https"},
    )
    assert res.status_code == 200
    assert "obsidiantodo://auth?access_token=" in res.text
    set_cookies = ";".join(res.headers.get_list("set-cookie")).lower()
    assert "samesite=none" in set_cookies
    assert "secure" in set_cookies

