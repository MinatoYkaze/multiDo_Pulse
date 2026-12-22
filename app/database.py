"""
Database connection, SQLAlchemy engine configuration, and session lifecycle.

Supports both:
- PostgreSQL (production/Render) with connection pooling and recycle settings.
- SQLite (local/unit tests) with `check_same_thread=False`, `StaticPool` for
  in-memory DBs, and explicit `PRAGMA foreign_keys=ON` on every connection.
"""

import os
from dotenv import load_dotenv
from sqlalchemy import create_engine, event
from sqlalchemy.orm import declarative_base, sessionmaker
from sqlalchemy.pool import StaticPool

# Load environment variables from `.env` so DATABASE_URL is available even if
# this module is imported directly (e.g., by Alembic or pytest).
load_dotenv()

DATABASE_URL = (os.getenv("DATABASE_URL") or "").strip()
if not DATABASE_URL:
    raise RuntimeError("DATABASE_URL is not in your environment file")

# Render and older Heroku-style providers emit `postgres://`, which SQLAlchemy 2.x
# rejects in favor of the canonical `postgresql://` scheme.
if DATABASE_URL.startswith("postgres://"):
    DATABASE_URL = "postgresql://" + DATABASE_URL[len("postgres://"):]

_is_sqlite = DATABASE_URL.startswith("sqlite")
# `pool_pre_ping=True` validates pooled connections before use so stale/dropped
# sockets are transparently replaced instead of raising OperationalError.
engine_kwargs = {"pool_pre_ping": True}

if _is_sqlite:
    # FastAPI runs sync route handlers in a threadpool, so SQLite needs
    # `check_same_thread=False` to share connections across worker threads.
    engine_kwargs["connect_args"] = {"check_same_thread": False}
    if DATABASE_URL in ("sqlite://", "sqlite:///:memory:"):
        # Keep the single in-memory database alive across multiple sessions.
        engine_kwargs["poolclass"] = StaticPool
else:
    # PostgreSQL pooling tuned for concurrent API requests without exhausting
    # managed database connection limits.
    engine_kwargs.update(
        pool_size=10,
        max_overflow=20,
        pool_recycle=300,
        pool_timeout=30,
    )

engine = create_engine(DATABASE_URL, **engine_kwargs)

if _is_sqlite:
    # SQLite disables foreign-key cascades by default; enforce them per connection
    # so test behavior matches PostgreSQL ON DELETE CASCADE constraints.
    @event.listens_for(engine, "connect")
    def _enable_sqlite_foreign_keys(dbapi_connection, _connection_record):
        cursor = dbapi_connection.cursor()
        cursor.execute("PRAGMA foreign_keys=ON")
        cursor.close()

# Session factory injected into FastAPI endpoints via `get_db()`.
SessionLocal = sessionmaker(
    autocommit=False,
    autoflush=False,
    bind=engine,
)

# Shared declarative base class inherited by every SQLAlchemy ORM model in `app/models.py`.
Base = declarative_base()


def get_db():
    """
    FastAPI dependency yielding a scoped SQLAlchemy session per request.

    Automatically rolls back any pending transaction on unhandled exceptions
    and always closes the session in `finally` to return the connection to the pool.
    """
    db = SessionLocal()
    try:
        yield db
    except Exception:
        db.rollback()
        raise
    finally:
        db.close()
