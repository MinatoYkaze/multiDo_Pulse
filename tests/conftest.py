import os
import sys
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

# Ensure test database uses an isolated local SQLite file rather than production DB.
_TEST_DB_PATH = ROOT / ".pytest_multido.db"
if _TEST_DB_PATH.exists():
    _TEST_DB_PATH.unlink()

os.environ["DATABASE_URL"] = f"sqlite:///{_TEST_DB_PATH}"
os.environ["SECRET_KEY"] = "test-jwt-secret-key-123456"
os.environ["SESSION_SECRET_KEY"] = "test-session-secret-key-123456"
os.environ["ALGORITHM"] = "HS256"
os.environ.pop("GROQ_API_KEY", None)
os.environ.pop("SMTP_EMAIL", None)
os.environ.pop("SMTP_PASSWORD", None)

from app import auth, database, models  # noqa: E402
from app.main import app  # noqa: E402
from app.routes import ai as ai_routes  # noqa: E402


@pytest.fixture(autouse=True)
def clean_db():
    models.Base.metadata.drop_all(bind=database.engine)
    models.Base.metadata.create_all(bind=database.engine)
    with ai_routes._state_lock:
        ai_routes._threads.clear()
        ai_routes._groq_client = None
        ai_routes._groq_client_key = None
    yield
    models.Base.metadata.drop_all(bind=database.engine)


@pytest.fixture()
def db_session():
    db = database.SessionLocal()
    try:
        yield db
    finally:
        db.close()


@pytest.fixture()
def client():
    with TestClient(app) as c:
        yield c


@pytest.fixture()
def make_user(db_session):
    counter = {"n": 0}

    def _create(username: str = "User", email: str | None = None, google_id: str | None = None):
        counter["n"] += 1
        idx = counter["n"]
        user = models.Users(
            username=username,
            email=(email or f"user{idx}@example.com").lower(),
            google_id=google_id or f"google-sub-{idx}",
        )
        db_session.add(user)
        db_session.commit()
        db_session.refresh(user)
        return user

    return _create


@pytest.fixture()
def auth_headers():
    from datetime import timedelta

    def _headers(user: models.Users) -> dict[str, str]:
        tok = auth.access_token(user.username, user.id, timedelta(hours=1))
        return {"Authorization": f"Bearer {tok}"}

    return _headers


def pytest_sessionfinish(session, exitstatus):
    database.engine.dispose()
    if _TEST_DB_PATH.exists():
        _TEST_DB_PATH.unlink()
