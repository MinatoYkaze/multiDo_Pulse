"""
Authentication, JWT token issuance/refresh, and Google OAuth 2.0 router (`/auth`).

Key flows:
1. Web & mobile Google OAuth login (`/auth/google/login` -> `/auth/google/callback`),
   using short-lived single-use `OAuthExchangeCode` records (`_NATIVE_CODE_TTL = 5m`)
   for deep-link handoff to `multido://` and `obsidiantodo://` native schemes.
2. Direct Google ID-token verification for native mobile clients.
3. Bearer JWT extraction and validation via `get_current_user` dependency.
4. Dev-mode bypass token support (`_DEV_BYPASS_TOKENS`) for local testing only.
"""

import hashlib
import html
import json
import os
import secrets
from datetime import datetime, timedelta, timezone
from typing import Optional
from urllib.parse import quote, urlencode, urlparse

import httpx
from dotenv import load_dotenv
from fastapi import APIRouter, Body, Depends, HTTPException, Request, Response, status
from fastapi.responses import HTMLResponse, RedirectResponse
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from jose import JWTError, jwt
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.Oauth import oauth
from . import database, models, schemas

load_dotenv()

SECRET_KEY = (os.getenv("SECRET_KEY") or "").strip() or "fallback-secret-key-change-in-prod"
ALGORITHM = (os.getenv("ALGORITHM") or "").strip() or "HS256"

_NATIVE_SCHEMES = {"multido", "obsidiantodo"}
_LOCAL_HOSTS = {"localhost", "127.0.0.1", "::1"}
_DEV_BYPASS_TOKENS = {"dev_secret_bypass_token", "DEV2026"}
_NATIVE_CODE_TTL = timedelta(minutes=5)

router = APIRouter(
    prefix="/auth",
    tags=["auth"],
)

security = HTTPBearer(auto_error=False)


def _as_utc(dt: datetime) -> datetime:
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _hash_exchange_code(raw_code: str) -> str:
    return hashlib.sha256(raw_code.encode("utf-8")).hexdigest()


def _is_https_request(request: Request) -> bool:
    proto = request.headers.get("x-forwarded-proto", "").split(",")[0].strip().lower()
    if proto == "https":
        return True
    if request.url.scheme == "https":
        return True
    return "onrender.com" in str(request.base_url).lower()


def _set_auth_cookies(
    request: Request,
    response: Response,
    acc_token: str,
    refresh: str,
) -> None:
    is_https = _is_https_request(request)
    samesite = "none" if is_https else "lax"
    response.set_cookie(
        key="access_token",
        value=acc_token,
        httponly=True,
        secure=is_https,
        samesite=samesite,
        path="/",
        max_age=7 * 24 * 3600,
    )
    response.set_cookie(
        key="refresh_token",
        value=refresh,
        httponly=True,
        secure=is_https,
        samesite=samesite,
        path="/",
        max_age=30 * 24 * 3600,
    )


def _clear_auth_cookies(request: Request, response: Response) -> None:
    is_https = _is_https_request(request)
    samesite = "none" if is_https else "lax"
    for key in ("access_token", "refresh_token"):
        response.delete_cookie(
            key=key,
            path="/",
            httponly=True,
            secure=is_https,
            samesite=samesite,
        )


def access_token(username: str, id: int, expires_delta: timedelta) -> str:
    encode = {"sub": username, "id": id, "type": "access"}
    expires = datetime.now(timezone.utc) + expires_delta
    encode.update({"exp": expires})
    return jwt.encode(encode, SECRET_KEY, algorithm=ALGORITHM)


def create_refresh_token(username: str, id: int, expires_delta: timedelta) -> str:
    encode = {"sub": username, "id": id, "type": "refresh"}
    expires = datetime.now(timezone.utc) + expires_delta
    encode.update({"exp": expires})
    return jwt.encode(encode, SECRET_KEY, algorithm=ALGORITHM)


def _extract_bearer_token(raw_header: Optional[str]) -> Optional[str]:
    if not raw_header:
        return None
    stripped = raw_header.strip()
    if not stripped:
        return None
    if stripped.lower().startswith("bearer "):
        tok = stripped[7:].strip()
        return tok or None
    return stripped


def get_current_user(
    request: Request,
    auth: Optional[HTTPAuthorizationCredentials] = Depends(security),
    db: Session = Depends(database.get_db),
):
    token = None
    if auth and auth.credentials:
        token = auth.credentials.strip()
    elif "Authorization" in request.headers:
        token = _extract_bearer_token(request.headers.get("Authorization"))
    elif "access_token" in request.cookies:
        token = _extract_bearer_token(request.cookies.get("access_token"))

    if not token:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Missing token")

    disable_dev = (os.getenv("DISABLE_DEV_BYPASS") or "").strip().lower() == "true"
    if not disable_dev and token in _DEV_BYPASS_TOKENS:
        dev_user = (
            db.query(models.Users)
            .filter(models.Users.email == "developer@multido.local")
            .first()
        )
        if not dev_user:
            dev_user = models.Users(
                google_id="dev_bypass_001",
                username="Developer Mode",
                email="developer@multido.local",
            )
            try:
                db.add(dev_user)
                db.commit()
                db.refresh(dev_user)
            except IntegrityError:
                db.rollback()
                dev_user = (
                    db.query(models.Users)
                    .filter(models.Users.email == "developer@multido.local")
                    .first()
                )
                if not dev_user:
                    raise HTTPException(
                        status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                        detail="Could not initialize developer user",
                    )
        return {"username": dev_user.username, "id": dev_user.id}

    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
    except JWTError:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Could not validate user")

    username = payload.get("sub")
    user_id = payload.get("id")
    token_type = payload.get("type")
    if token_type != "access":
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid access token")
    if (
        not isinstance(username, str)
        or not username
        or not isinstance(user_id, int)
        or isinstance(user_id, bool)
    ):
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Could not validate user")

    user = db.query(models.Users).filter(models.Users.id == user_id).first()
    if not user:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="User no longer exists")
    return {"username": user.username, "id": user.id}


def get_google_redirect_uri(
    request: Request,
    route_name: str = "google_callback",
    env_var: str = "GOOGLE_REDIRECT_URI",
) -> str:
    env_redirect = (os.getenv(env_var) or "").strip()
    if env_redirect:
        return env_redirect
    url = str(request.url_for(route_name))
    if _is_https_request(request) and url.startswith("http://"):
        url = "https://" + url[7:]
    return url


def _allowed_web_origins(request: Optional[Request] = None) -> set[str]:
    origins: set[str] = set()
    for env_name in ("ALLOWED_ORIGINS", "ALLOWED_REDIRECT_URLS"):
        raw = (os.getenv(env_name) or "").strip()
        for entry in raw.split(","):
            candidate = entry.strip().rstrip("/")
            if not candidate or candidate == "*":
                continue
            parsed = urlparse(candidate)
            if parsed.scheme in ("http", "https") and parsed.netloc:
                origins.add(f"{parsed.scheme.lower()}://{parsed.netloc.lower()}")
    if request is not None and request.url.netloc:
        scheme = "https" if _is_https_request(request) else request.url.scheme.lower()
        origins.add(f"{scheme}://{request.url.netloc.lower()}")
    return origins


def _is_safe_redirect(
    url: Optional[str],
    request: Optional[Request] = None,
    *,
    native_only: bool = False,
) -> bool:
    if not url:
        return False
    u = url.strip()
    if not u or any(ch in u for ch in ("\r", "\n", "\x00", "\t")):
        return False

    try:
        parsed = urlparse(u)
    except ValueError:
        return False

    scheme = (parsed.scheme or "").lower()
    if scheme in _NATIVE_SCHEMES:
        # Restrict custom schemes to expected app callback hosts/paths and disallow userinfo.
        if "@" in parsed.netloc:
            return False
        host = (parsed.hostname or "").lower()
        return host in {"auth", "callback", ""}

    if native_only:
        return False

    if scheme in ("http", "https"):
        if not parsed.netloc or "@" in parsed.netloc or not parsed.hostname:
            return False
        host = parsed.hostname.lower()
        if host in _LOCAL_HOSTS:
            return True
        origin = f"{scheme}://{parsed.netloc.lower()}"
        return origin in _allowed_web_origins(request)

    return False


def _append_query(url: str, params: dict[str, str]) -> str:
    sep = "&" if "?" in url else "?"
    return f"{url}{sep}{urlencode(params)}"


def _render_mobile_redirect_html(
    target_url: str,
    title: str = "Connecting to MultiDO...",
    subtitle: str = "Returning you to the MultiDO app...",
    button_text: str = "Open MultiDO App",
    extra_note: Optional[str] = None,
) -> str:
    if not _is_safe_redirect(target_url):
        target_url = "obsidiantodo://auth?error=invalid_redirect"

    safe_title = html.escape(title, quote=True)
    safe_subtitle = html.escape(subtitle, quote=True)
    if extra_note:
        safe_subtitle = f"{safe_subtitle}<br><br>{html.escape(extra_note, quote=True)}"
    safe_button = html.escape(button_text, quote=True)
    safe_href = html.escape(target_url, quote=True)
    safe_js_url = (
        json.dumps(target_url)
        .replace("<", "\\u003c")
        .replace(">", "\\u003e")
        .replace("&", "\\u0026")
    )

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>{safe_title}</title>
    <style>
        * {{ box-sizing: border-box; }}
        body {{
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
            background-color: #0B0F19;
            color: #F8FAFC;
            display: flex;
            align-items: center;
            justify-content: center;
            min-height: 100vh;
            margin: 0;
            padding: 24px;
            text-align: center;
        }}
        .card {{
            background: #141B2D;
            border: 1px solid rgba(255, 255, 255, 0.08);
            border-radius: 20px;
            padding: 36px 24px;
            max-width: 400px;
            width: 100%;
            box-shadow: 0 12px 32px rgba(0, 0, 0, 0.6);
        }}
        h2 {{ margin: 0 0 12px; font-size: 22px; font-weight: 700; }}
        p {{ color: #94A3B8; font-size: 14px; margin: 0 0 24px; line-height: 1.5; }}
        .btn {{
            display: inline-block;
            background: linear-gradient(135deg, #6366F1, #8B5CF6);
            color: #FFFFFF !important;
            text-decoration: none;
            font-weight: 600;
            font-size: 16px;
            padding: 14px 32px;
            border-radius: 14px;
            box-shadow: 0 4px 16px rgba(99, 102, 241, 0.4);
            cursor: pointer;
        }}
        .spinner {{
            width: 40px;
            height: 40px;
            border: 3px solid rgba(99, 102, 241, 0.2);
            border-top-color: #6366F1;
            border-radius: 50%;
            animation: spin 0.8s linear infinite;
            margin: 0 auto 20px;
        }}
        @keyframes spin {{ to {{ transform: rotate(360deg); }} }}
    </style>
    <script>
        function launch() {{
            window.location.href = {safe_js_url};
        }}
        launch();
        setTimeout(launch, 300);
    </script>
</head>
<body>
    <div class="card">
        <div class="spinner"></div>
        <h2>{safe_title}</h2>
        <p>{safe_subtitle}</p>
        <a class="btn" href="{safe_href}" onclick="launch()">{safe_button}</a>
    </div>
</body>
</html>"""


def _allowed_google_client_ids() -> set[str]:
    ids: set[str] = set()
    primary = (os.getenv("CLIENT_ID") or "").strip()
    if primary:
        ids.add(primary)
    extra = (os.getenv("GOOGLE_CLIENT_IDS") or "").strip()
    for item in extra.split(","):
        cleaned = item.strip()
        if cleaned:
            ids.add(cleaned)
    return ids


def _is_email_verified(user_info: dict) -> bool:
    val = user_info.get("email_verified")
    if val is None:
        return True
    if isinstance(val, bool):
        return val
    return str(val).strip().lower() == "true"


async def _exchange_google_code_for_userinfo(
    request: Request,
    code: str,
    redirect_uri: str,
) -> tuple[Optional[dict], Optional[str]]:
    client_id = (os.getenv("CLIENT_ID") or "").strip()
    client_secret = (os.getenv("CLIENT_SECRET") or "").strip()
    if not client_id or not client_secret:
        return None, "CLIENT_ID or CLIENT_SECRET is not configured on the server."

    user_info = None

    # Step 1: Attempt standard Authlib authorization (if session state/cookie is present)
    try:
        token = await oauth.google.authorize_access_token(request)
        if token:
            user_info = token.get("userinfo")
            if not user_info and token.get("access_token"):
                async with httpx.AsyncClient(timeout=10.0) as client:
                    ui_resp = await client.get(
                        "https://www.googleapis.com/oauth2/v3/userinfo",
                        headers={"Authorization": f"Bearer {token['access_token']}"},
                    )
                    if ui_resp.status_code == 200:
                        user_info = ui_resp.json()
    except Exception as e:
        print(f"[Google Auth Notice] Authlib token exchange returned {type(e).__name__}: {e}. Falling back to direct exchange...")

    # Step 2: Fallback direct token exchange with Google (handles mobile Custom Tab session loss)
    if not user_info:
        try:
            async with httpx.AsyncClient(timeout=10.0) as client:
                token_resp = await client.post(
                    "https://oauth2.googleapis.com/token",
                    data={
                        "code": code,
                        "client_id": client_id,
                        "client_secret": client_secret,
                        "redirect_uri": redirect_uri,
                        "grant_type": "authorization_code",
                    },
                    headers={"Accept": "application/json"},
                )
                try:
                    token_data = token_resp.json()
                except ValueError:
                    token_data = {"error_description": token_resp.text}
                if token_resp.status_code != 200:
                    err_detail = (
                        token_data.get("error_description")
                        or token_data.get("error")
                        or str(token_data)
                    )
                    return None, f"Google token exchange failed ({token_resp.status_code}): {err_detail}"

                access_tok = token_data.get("access_token")
                if not access_tok:
                    return None, "No access token returned by Google."

                ui_resp = await client.get(
                    "https://www.googleapis.com/oauth2/v3/userinfo",
                    headers={"Authorization": f"Bearer {access_tok}"},
                )
                if ui_resp.status_code != 200:
                    return None, f"Failed to fetch user profile from Google ({ui_resp.status_code})."
                user_info = ui_resp.json()
        except Exception as ex:
            return None, f"Connection error exchanging Google token: {str(ex)}"

    if not user_info or not user_info.get("email") or not user_info.get("sub"):
        return None, "Could not retrieve verified profile from Google."
    if not _is_email_verified(user_info):
        return None, "Google account email is not verified."

    return user_info, None


def _upsert_google_user(db: Session, user_info: dict) -> models.Users:
    google_id = str(user_info.get("sub") or "").strip()
    email = str(user_info.get("email") or "").strip().lower()
    raw_name = str(user_info.get("name") or "").strip()
    name = raw_name or (email.split("@")[0] if email else "User")

    if not google_id or not email:
        raise ValueError("Missing Google account subject or email")

    user = (
        db.query(models.Users)
        .filter((models.Users.google_id == google_id) | (models.Users.email == email))
        .first()
    )
    if not user:
        user = models.Users(
            google_id=google_id,
            username=name,
            email=email,
        )
        db.add(user)
        db.commit()
        db.refresh(user)
        return user

    changed = False
    if not user.google_id or user.google_id != google_id:
        user.google_id = google_id
        changed = True
    if name and (not user.username or user.username == user.email):
        user.username = name
        changed = True
    if changed:
        db.commit()
        db.refresh(user)
    return user


def _issue_token_pair(user: models.Users) -> tuple[str, str]:
    acc = access_token(username=user.username, id=user.id, expires_delta=timedelta(days=7))
    ref = create_refresh_token(username=user.username, id=user.id, expires_delta=timedelta(days=30))
    return acc, ref


@router.get("/health")
def auth_health():
    return {"status": "ok"}


@router.get("/google/login")
async def google_login(request: Request, redirect_url: Optional[str] = None):
    client_id = (os.getenv("CLIENT_ID") or "").strip()
    if not client_id:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="CLIENT_ID environment variable is missing. Please configure CLIENT_ID.",
        )

    if redirect_url is not None and redirect_url.strip():
        if not _is_safe_redirect(redirect_url, request):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid or disallowed redirect_url",
            )
        request.session["oauth_redirect_url"] = redirect_url.strip()
    else:
        request.session.pop("oauth_redirect_url", None)

    redirect_uri = get_google_redirect_uri(request)
    return await oauth.google.authorize_redirect(request, redirect_uri)


@router.get("/google/callback")
async def google_callback(
    request: Request,
    db: Session = Depends(database.get_db),
):
    code = request.query_params.get("code")
    error = request.query_params.get("error")
    error_desc = request.query_params.get("error_description") or error
    saved_redirect = request.session.pop("oauth_redirect_url", None)
    if saved_redirect and not _is_safe_redirect(saved_redirect, request):
        saved_redirect = None

    def _error_response(message: str, error_code: Optional[str] = None):
        print(f"[Google Auth ERROR] {message}")
        err_param = error_code or message
        if saved_redirect and saved_redirect.startswith(("http://", "https://")):
            return RedirectResponse(
                url=_append_query(saved_redirect, {"error": err_param}),
                status_code=302,
            )
        base_mobile = (
            saved_redirect
            if saved_redirect and saved_redirect.startswith(("obsidiantodo://", "multido://"))
            else "obsidiantodo://auth"
        )
        mobile_redirect = _append_query(base_mobile, {"error": err_param})
        html_body = _render_mobile_redirect_html(
            target_url=mobile_redirect,
            title="Authentication Error",
            subtitle=message,
            button_text="Return to MultiDO",
            extra_note="Tap below to return to the app:",
        )
        return HTMLResponse(content=html_body, status_code=200)

    if error:
        return _error_response(f"Google sign-in error: {error_desc}", error_code=error)

    if not code:
        return _error_response("Missing authorization code from Google.", error_code="missing_code")

    redirect_uri = get_google_redirect_uri(request)
    user_info, exchange_err = await _exchange_google_code_for_userinfo(request, code, redirect_uri)
    if exchange_err or not user_info:
        return _error_response(exchange_err or "Google authentication failed.", error_code="google_auth_failed")

    try:
        user = _upsert_google_user(db, user_info)
    except Exception as db_err:
        db.rollback()
        return _error_response(f"Database error registering user: {str(db_err)}", error_code="server_error")

    acc_token, refresh = _issue_token_pair(user)

    if saved_redirect and saved_redirect.startswith(("http://", "https://")):
        res: Response = RedirectResponse(
            url=_append_query(saved_redirect, {"access_token": acc_token, "refresh_token": refresh}),
            status_code=302,
        )
    else:
        base_mobile = (
            saved_redirect
            if saved_redirect and saved_redirect.startswith(("obsidiantodo://", "multido://"))
            else "obsidiantodo://auth"
        )
        mobile_redirect = _append_query(
            base_mobile,
            {"access_token": acc_token, "refresh_token": refresh},
        )
        html_body = _render_mobile_redirect_html(
            target_url=mobile_redirect,
            title="Welcome to MultiDO!",
            subtitle="Sign-in successful. Returning you to the app... If it does not open automatically, tap below:",
            button_text="Open MultiDO App",
        )
        res = HTMLResponse(content=html_body, status_code=200)

    _set_auth_cookies(request, res, acc_token, refresh)
    return res


@router.get("/google/native/login")
async def google_native_login(request: Request, redirect_url: Optional[str] = None):
    client_id = (os.getenv("CLIENT_ID") or "").strip()
    if not client_id:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="CLIENT_ID environment variable is missing. Please configure CLIENT_ID.",
        )

    if redirect_url is not None and redirect_url.strip():
        if not _is_safe_redirect(redirect_url, request, native_only=True):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid or disallowed native redirect_url",
            )
        request.session["oauth_native_redirect_url"] = redirect_url.strip()
    else:
        request.session["oauth_native_redirect_url"] = "multido://auth/callback"

    redirect_uri = get_google_redirect_uri(
        request,
        route_name="google_native_callback",
        env_var="GOOGLE_NATIVE_REDIRECT_URI",
    )
    return await oauth.google.authorize_redirect(request, redirect_uri)


@router.get("/google/native/callback")
async def google_native_callback(
    request: Request,
    db: Session = Depends(database.get_db),
):
    code = request.query_params.get("code")
    error = request.query_params.get("error")
    target_base = request.session.pop("oauth_native_redirect_url", None)
    if not target_base or not _is_safe_redirect(target_base, request, native_only=True):
        target_base = "multido://auth/callback"

    def _native_error(error_code: str, message: str):
        print(f"[Google Native Auth ERROR] {message}")
        target = _append_query(target_base, {"error": error_code})
        html_body = _render_mobile_redirect_html(
            target_url=target,
            title="Authentication Error",
            subtitle=message,
            button_text="Return to MultiDO",
            extra_note="Tap below to return to the app:",
        )
        return HTMLResponse(content=html_body, status_code=200)

    if error:
        err_code = "access_denied" if error == "access_denied" else "google_auth_failed"
        return _native_error(err_code, f"Google sign-in error: {error}")

    if not code:
        return _native_error("google_auth_failed", "Missing authorization code from Google.")

    redirect_uri = get_google_redirect_uri(
        request,
        route_name="google_native_callback",
        env_var="GOOGLE_NATIVE_REDIRECT_URI",
    )
    user_info, exchange_err = await _exchange_google_code_for_userinfo(request, code, redirect_uri)
    if exchange_err or not user_info:
        err_code = (
            "invalid_google_user"
            if exchange_err and "profile" in exchange_err.lower()
            else "google_auth_failed"
        )
        return _native_error(err_code, exchange_err or "Google authentication failed.")

    try:
        user = _upsert_google_user(db, user_info)
        one_time_code = secrets.token_urlsafe(32)
        code_record = models.OAuthExchangeCode(
            code_hash=_hash_exchange_code(one_time_code),
            user_id=user.id,
            expires_at=datetime.now(timezone.utc) + _NATIVE_CODE_TTL,
            used=False,
        )
        db.add(code_record)
        db.commit()
    except Exception as db_err:
        db.rollback()
        return _native_error("google_auth_failed", f"Failed to complete sign-in: {str(db_err)}")

    target = _append_query(target_base, {"code": one_time_code})
    html_body = _render_mobile_redirect_html(
        target_url=target,
        title="Welcome to MultiDO!",
        subtitle="Sign-in successful. Returning you to the app... If it does not open automatically, tap below:",
        button_text="Open MultiDO App",
    )
    return HTMLResponse(content=html_body, status_code=200)


def _exchange_native_code_impl(
    payload: schemas.NativeExchangeRequest,
    request: Request,
    response: Response,
    db: Session,
) -> dict:
    code_hash = _hash_exchange_code(payload.code)
    record = (
        db.query(models.OAuthExchangeCode)
        .filter(models.OAuthExchangeCode.code_hash == code_hash)
        .first()
    )
    now = datetime.now(timezone.utc)
    if not record or record.used or _as_utc(record.expires_at) <= now:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired login code",
        )

    # Atomically claim the one-time code to prevent concurrent replay.
    claimed = (
        db.query(models.OAuthExchangeCode)
        .filter(
            models.OAuthExchangeCode.id == record.id,
            models.OAuthExchangeCode.used.is_(False),
        )
        .update({"used": True}, synchronize_session=False)
    )
    db.commit()
    if claimed != 1:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired login code",
        )

    user = db.query(models.Users).filter(models.Users.id == record.user_id).first()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User no longer exists",
        )

    acc_token, refresh = _issue_token_pair(user)
    _set_auth_cookies(request, response, acc_token, refresh)

    return {
        "access_token": acc_token,
        "refresh_token": refresh,
        "token_type": "bearer",
        "user": {
            "id": user.id,
            "username": user.username,
            "email": user.email,
            "name": user.username,
        },
    }


@router.post("/google.native/exhange", response_model=schemas.TokenResponse)
def exhange_native_login_code(
    payload: schemas.NativeExchangeRequest,
    request: Request,
    response: Response,
    db: Session = Depends(database.get_db),
):
    return _exchange_native_code_impl(payload, request, response, db)


@router.post("/google/native/exchange", response_model=schemas.TokenResponse)
def exchange_native_login_code_alias(
    payload: schemas.NativeExchangeRequest,
    request: Request,
    response: Response,
    db: Session = Depends(database.get_db),
):
    return _exchange_native_code_impl(payload, request, response, db)


@router.post("/google/verify", response_model=schemas.TokenResponse)
async def google_verify(
    payload: schemas.GoogleTokenVerify,
    request: Request,
    response: Response,
    db: Session = Depends(database.get_db),
):
    """
    Direct verification of Google tokens obtained natively from mobile GoogleSignIn SDK.
    """
    if not payload.id_token and not payload.access_token:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="id_token or access_token is required",
        )

    user_info = None
    allowed_ids = _allowed_google_client_ids()

    if payload.id_token:
        try:
            async with httpx.AsyncClient(timeout=10.0) as client:
                res = await client.get(
                    "https://oauth2.googleapis.com/tokeninfo",
                    params={"id_token": payload.id_token},
                )
                if res.status_code == 200:
                    data = res.json()
                    iss = str(data.get("iss") or "")
                    aud = str(data.get("aud") or "")
                    azp = str(data.get("azp") or "")
                    if iss and iss not in ("accounts.google.com", "https://accounts.google.com"):
                        raise HTTPException(
                            status_code=status.HTTP_401_UNAUTHORIZED,
                            detail="Invalid Google token issuer",
                        )
                    if allowed_ids and aud not in allowed_ids and azp not in allowed_ids:
                        raise HTTPException(
                            status_code=status.HTTP_401_UNAUTHORIZED,
                            detail="Google token audience mismatch",
                        )
                    user_info = data
        except HTTPException:
            raise
        except Exception as e:
            print(f"[Google Verify] tokeninfo request failed: {e}")

        if not user_info:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid Google ID token",
            )

    if not user_info and payload.access_token:
        try:
            async with httpx.AsyncClient(timeout=10.0) as client:
                if allowed_ids:
                    ti = await client.get(
                        "https://oauth2.googleapis.com/tokeninfo",
                        params={"access_token": payload.access_token},
                    )
                    if ti.status_code != 200:
                        raise HTTPException(
                            status_code=status.HTTP_401_UNAUTHORIZED,
                            detail="Invalid Google access token",
                        )
                    ti_data = ti.json()
                    aud = str(ti_data.get("aud") or "")
                    azp = str(ti_data.get("azp") or "")
                    if aud and aud not in allowed_ids and azp not in allowed_ids:
                        raise HTTPException(
                            status_code=status.HTTP_401_UNAUTHORIZED,
                            detail="Google token audience mismatch",
                        )

                res = await client.get(
                    "https://www.googleapis.com/oauth2/v3/userinfo",
                    headers={"Authorization": f"Bearer {payload.access_token}"},
                )
                if res.status_code == 200:
                    user_info = res.json()
        except HTTPException:
            raise
        except Exception as e:
            print(f"[Google Verify] userinfo request failed: {e}")

    if (
        not user_info
        or not user_info.get("email")
        or not user_info.get("sub")
        or not _is_email_verified(user_info)
    ):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid Google credentials or unable to retrieve verified email profile",
        )

    try:
        user = _upsert_google_user(db, user_info)
    except Exception as db_err:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Database error registering user: {str(db_err)}",
        )

    acc_token, refresh = _issue_token_pair(user)
    _set_auth_cookies(request, response, acc_token, refresh)

    return {
        "access_token": acc_token,
        "refresh_token": refresh,
        "token_type": "bearer",
        "user": {
            "id": user.id,
            "username": user.username,
            "email": user.email,
            "name": user.username,
        },
    }


@router.get("/me", response_model=schemas.UserPost)
def get_login(current_user=Depends(get_current_user), db: Session = Depends(database.get_db)):
    user = db.query(models.Users).filter(models.Users.id == current_user["id"]).first()
    if not user:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Not authorized")
    return schemas.UserPost(
        id=user.id,
        email=user.email,
        name=user.username,
        username=user.username,
    )


@router.post("/refresh")
async def refresh_token(
    request: Request,
    response: Response,
    body: Optional[dict] = Body(default=None),
    db: Session = Depends(database.get_db),
):
    refresh = None
    if body is not None:
        if not isinstance(body, dict):
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid request body")
        candidate = body.get("refresh_token")
        if candidate is not None:
            if not isinstance(candidate, str):
                raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid refresh token")
            refresh = candidate.strip() or None

    if not refresh and "Authorization" in request.headers:
        refresh = _extract_bearer_token(request.headers.get("Authorization"))
    if not refresh:
        refresh = _extract_bearer_token(request.cookies.get("refresh_token"))

    if not refresh:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Missing refresh token")

    try:
        payload = jwt.decode(refresh, SECRET_KEY, algorithms=[ALGORITHM])
    except JWTError:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Could not validate user")

    username = payload.get("sub")
    user_id = payload.get("id")
    token_type = payload.get("type")
    if token_type != "refresh":
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid refresh token")
    if (
        not isinstance(username, str)
        or not username
        or not isinstance(user_id, int)
        or isinstance(user_id, bool)
    ):
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Could not validate user")

    user_row = (
        db.query(models.Users.id, models.Users.username)
        .filter(models.Users.id == user_id)
        .first()
    )
    if not user_row:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="User no longer exists")

    new_access = access_token(username=user_row.username, id=user_row.id, expires_delta=timedelta(days=7))
    new_refresh = create_refresh_token(username=user_row.username, id=user_row.id, expires_delta=timedelta(days=30))

    _set_auth_cookies(request, response, new_access, new_refresh)
    return {
        "access_token": new_access,
        "refresh_token": new_refresh,
        "token_type": "bearer",
        "message": "Access token refreshed successfully",
    }


@router.post("/Logout")
def logout(request: Request, response: Response):
    _clear_auth_cookies(request, response)
    return {"message": "Logged out successfully"}
