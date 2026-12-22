"""
FastAPI application entrypoint for the MultiDO Task API.

Responsibilities:
1. Load `.env` before importing modules that read environment variables at import time.
2. Create any missing SQLAlchemy tables and apply idempotent PostgreSQL DDL patches
   (columns, tables, enum values, and hot-path foreign-key indexes).
3. Configure CORS and Starlette SessionMiddleware (required by Authlib OAuth state).
4. Mount feature routers (`auth`, `tasks`, `groups`, `ai`) and basic health endpoints.
"""

import os
from dotenv import load_dotenv

# Load .env BEFORE importing app modules that evaluate os.getenv() at import time.
load_dotenv()

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import text
from starlette.middleware.sessions import SessionMiddleware

from . import database, models, auth
from .routes import tasks, groups, ai

# Ensures tables exist on fresh SQLite/PostgreSQL databases without requiring a
# separate manual bootstrap step.
models.Base.metadata.create_all(bind=database.engine)


def _run_postgres_migrations() -> None:
    """
    Applies idempotent PostgreSQL schema updates at startup so deployed instances
    always have the latest columns, auxiliary tables, and lookup indexes.

    No-ops cleanly when running against SQLite (e.g., local unit tests).
    """
    if database.engine.dialect.name != "postgresql":
        return

    # Enum additions cannot run inside an un-committed transaction alongside DDL using the new value.
    enum_statements = [
        "ALTER TYPE invitationstatus ADD VALUE IF NOT EXISTS 'rejected';",
    ]
    for stmt in enum_statements:
        try:
            with database.engine.connect().execution_options(isolation_level="AUTOCOMMIT") as conn:
                conn.execute(text(stmt))
        except Exception as e:
            print(f"[DB] Enum migration notice: {e}")

    ddl_statements = [
        'ALTER TABLE "Tasks" ADD COLUMN IF NOT EXISTS priority VARCHAR DEFAULT \'medium\';',
        'ALTER TABLE "Tasks" ADD COLUMN IF NOT EXISTS due_date TIMESTAMPTZ;',
        'ALTER TABLE "Tasks" ADD COLUMN IF NOT EXISTS estimated_duration INTEGER;',
        'ALTER TABLE "group_tasks" ADD COLUMN IF NOT EXISTS priority VARCHAR DEFAULT \'medium\';',
        'ALTER TABLE "group_tasks" ADD COLUMN IF NOT EXISTS due_date TIMESTAMPTZ;',
        'ALTER TABLE "group_tasks" ALTER COLUMN assigned_to DROP NOT NULL;',
        'ALTER TABLE "group_invitations" ADD COLUMN IF NOT EXISTS invited_user_id BIGINT REFERENCES users(id) ON DELETE CASCADE;',
        'ALTER TABLE "group_invitations" ADD COLUMN IF NOT EXISTS role role NOT NULL DEFAULT \'member\';',
        'ALTER TABLE "group_invitations" ADD COLUMN IF NOT EXISTS responded_at TIMESTAMPTZ;',
        '''
        CREATE TABLE IF NOT EXISTS "group_subtasks" (
            id BIGSERIAL PRIMARY KEY,
            group_task_id BIGINT NOT NULL REFERENCES group_tasks(id) ON DELETE CASCADE,
            title VARCHAR NOT NULL,
            description VARCHAR,
            completed BOOLEAN NOT NULL DEFAULT FALSE,
            due_date TIMESTAMPTZ,
            created_at TIMESTAMPTZ DEFAULT now()
        );
        ''',
        'ALTER TABLE "group_subtasks" ADD COLUMN IF NOT EXISTS description VARCHAR;',
        'ALTER TABLE "group_subtasks" ADD COLUMN IF NOT EXISTS due_date TIMESTAMPTZ;',
        '''
        CREATE TABLE IF NOT EXISTS "group_task_assignees" (
            id BIGSERIAL PRIMARY KEY,
            group_task_id BIGINT NOT NULL REFERENCES group_tasks(id) ON DELETE CASCADE,
            user_id BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            completed BOOLEAN NOT NULL DEFAULT FALSE,
            assigned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
            CONSTRAINT uq_group_task_assignee UNIQUE (group_task_id, user_id)
        );
        ''',
        '''
        CREATE TABLE IF NOT EXISTS "oauth_exchange_codes" (
            id BIGSERIAL PRIMARY KEY,
            code_hash VARCHAR(128) NOT NULL UNIQUE,
            user_id BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            expires_at TIMESTAMPTZ NOT NULL,
            used BOOLEAN NOT NULL DEFAULT FALSE,
            created_at TIMESTAMPTZ NOT NULL DEFAULT now()
        );
        ''',
        # Ensure hot foreign-key lookup paths have indexes.
        'CREATE INDEX IF NOT EXISTS ix_users_email ON users (email);',
        'CREATE INDEX IF NOT EXISTS ix_users_google_id ON users (google_id);',
        'CREATE INDEX IF NOT EXISTS ix_tasks_users_id ON "Tasks" (users_id);',
        'CREATE INDEX IF NOT EXISTS ix_subtasks_task_id ON subtasks (task_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_owners_id ON "Group" (owners_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_members_group_id ON "GroupMembers" (group_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_members_user_id ON "GroupMembers" (user_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_invitations_group_id ON group_invitations (group_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_invitations_email ON group_invitations (email);',
        'CREATE INDEX IF NOT EXISTS ix_group_invitations_invited_user_id ON group_invitations (invited_user_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_tasks_group_id ON group_tasks (group_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_tasks_assigned_to ON group_tasks (assigned_to);',
        'CREATE INDEX IF NOT EXISTS ix_group_task_assignees_group_task_id ON group_task_assignees (group_task_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_task_assignees_user_id ON group_task_assignees (user_id);',
        'CREATE INDEX IF NOT EXISTS ix_group_subtasks_group_task_id ON group_subtasks (group_task_id);',
        'CREATE INDEX IF NOT EXISTS ix_oauth_exchange_codes_code_hash ON oauth_exchange_codes (code_hash);',
        'CREATE INDEX IF NOT EXISTS ix_oauth_exchange_codes_user_id ON oauth_exchange_codes (user_id);',
    ]
    for stmt in ddl_statements:
        try:
            with database.engine.begin() as conn:
                conn.execute(text(stmt))
        except Exception as e:
            print(f"[DB] Migration notice: {e}")


_run_postgres_migrations()

app = FastAPI(title="MultiDO Task API")

# Comma-separated list of allowed frontend origins (e.g. "https://app.example.com").
# When unset, falls back to allowing any HTTP/HTTPS origin for local development.
_raw_origins = (os.getenv("ALLOWED_ORIGINS") or "").strip()
_allowed_origins = [o.strip() for o in _raw_origins.split(",") if o.strip()]

app.add_middleware(
    CORSMiddleware,
    allow_origins=_allowed_origins if _allowed_origins else [],
    allow_origin_regex=None if _allowed_origins else r"https?://.*",
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Signed cookie session store used by Authlib to persist OAuth `state` between
# the `/auth/google/login` redirect and `/auth/google/callback`.
_session_secret = (
    (os.getenv("SESSION_SECRET_KEY") or "").strip()
    or (os.getenv("SECRET_KEY") or "").strip()
    or "fallback-secret-key-change-in-prod"
)

app.add_middleware(
    SessionMiddleware,
    secret_key=_session_secret,
)

# Register all domain API routers.
app.include_router(auth.router)   # Authentication, JWT refresh, Google OAuth
app.include_router(tasks.router)  # Personal tasks & subtasks CRUD
app.include_router(groups.router) # Workspaces, members, invitations, group tasks
app.include_router(ai.router)     # AI assistant chat & tool actions


@app.get("/")
def root():
    """Lightweight root greeting used to confirm the API server is reachable."""
    return {"message": "Welcome to taskapi"}


@app.get("/health")
def health():
    """Health-check endpoint polled by hosting platforms (e.g., Render)."""
    return {"status": "ok"}
