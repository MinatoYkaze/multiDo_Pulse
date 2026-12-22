"""
AI assistant chat and conversation history router (`/ai`).

Maintains a bounded in-memory LRU cache (`_threads`, max 500 threads / 100
messages each) guarded by `_state_lock`, enriches prompts with up to 15 of the
user's open tasks from the DB, and calls Groq's chat completion API lazily via
`_get_groq_client()`.
"""

import os
import threading
import uuid
from collections import OrderedDict
from datetime import datetime, timezone
from typing import Any, Dict, List, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel
from sqlalchemy.orm import Session

from .. import database, models
from ..auth import get_current_user

router = APIRouter(
    prefix="/ai",
    tags=["AI"],
)


class AIChatRequest(BaseModel):
    message: Optional[str] = None
    thread_id: Optional[str] = None
    decision: Optional[Literal["accept", "reject"]] = None


class AIChatResponse(BaseModel):
    status: str = "completed"
    message: str
    reply: str
    thread_id: Optional[str] = None


class AIConversationResponse(BaseModel):
    thread_id: str
    title: Optional[str] = None
    last_message: Optional[str] = None
    reply: Optional[str] = None
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None
    messages: List[Dict[str, Any]] = []


_MAX_THREADS = 500
_MAX_MESSAGES_PER_THREAD = 100
_threads: OrderedDict[str, Dict[str, Any]] = OrderedDict()
_state_lock = threading.RLock()
_groq_client = None
_groq_client_key: Optional[str] = None


def _get_groq_client():
    global _groq_client, _groq_client_key
    api_key = (os.getenv("GROQ_API_KEY") or "").strip()
    if not api_key or api_key == "your-groq-api-key":
        return None
    with _state_lock:
        if _groq_client is None or _groq_client_key != api_key:
            from groq import Groq

            _groq_client = Groq(api_key=api_key, timeout=45.0)
            _groq_client_key = api_key
        return _groq_client


def _save_thread(thread_id: str, data: Dict[str, Any]) -> None:
    with _state_lock:
        _threads[thread_id] = data
        _threads.move_to_end(thread_id)
        while len(_threads) > _MAX_THREADS:
            _threads.popitem(last=False)


def _build_user_context(db: Session, user_id: int) -> str:
    try:
        open_tasks = (
            db.query(models.tasks)
            .filter(models.tasks.users_id == user_id, models.tasks.completed.is_(False))
            .order_by(models.tasks.id.desc())
            .limit(15)
            .all()
        )
        if not open_tasks:
            return "User currently has no open personal tasks."
        lines = []
        for t in open_tasks:
            due = t.due_date.isoformat() if t.due_date else "no due date"
            lines.append(f"- [{t.priority or 'medium'}] {t.title} (due: {due})")
        return "User's open personal tasks:\n" + "\n".join(lines)
    except Exception:
        return ""


def _get_groq_reply(
    prompt: str,
    thread_history: List[Dict[str, str]],
    user_context: str = "",
) -> Optional[str]:
    client = _get_groq_client()
    if client is None:
        return None

    from groq import APIConnectionError, APIStatusError, APITimeoutError, RateLimitError

    try:
        model = (os.getenv("GROQ_MODEL") or "").strip() or "llama-3.3-70b-versatile"
        system_content = (
            "You are Pulse AI, the intelligent productivity assistant inside the MultiDO app. "
            "You help users manage tasks, organize workspaces, prioritize deadlines, and focus. "
            "Keep answers crisp, actionable, and formatted in clean markdown."
        )
        if user_context:
            system_content = f"{system_content}\n\n{user_context}"

        messages: List[Dict[str, str]] = [{"role": "system", "content": system_content}]
        for m in thread_history[-6:]:
            role = m.get("role", "user")
            content = str(m.get("content", ""))
            if role in ("user", "assistant") and content:
                messages.append({"role": role, "content": content})
        messages.append({"role": "user", "content": prompt})

        response = client.chat.completions.create(
            model=model,
            messages=messages,
            temperature=0.7,
            max_tokens=500,
        )
        choices = getattr(response, "choices", None) or []
        if not choices:
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="AI provider returned an empty response.",
            )
        text = (getattr(choices[0].message, "content", None) or "").strip()
        if not text:
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="AI provider returned an empty completion.",
            )
        return text
    except HTTPException:
        raise
    except RateLimitError as e:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=f"AI rate limit exceeded: {e}",
        )
    except APITimeoutError as e:
        raise HTTPException(
            status_code=status.HTTP_504_GATEWAY_TIMEOUT,
            detail=f"AI provider timed out: {e}",
        )
    except (APIConnectionError, APIStatusError) as e:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail=f"AI provider error: {e}",
        )
    except Exception as e:
        print(f"[AI] Unexpected Groq error: {e}")
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Unexpected error communicating with AI provider.",
        )


@router.post("/chat", response_model=AIChatResponse)
def chat(
    req: AIChatRequest,
    current_user=Depends(get_current_user),
    db: Session = Depends(database.get_db),
):
    user_id = current_user["id"]
    thread_id = (req.thread_id or "").strip() or str(uuid.uuid4())
    user_msg = (req.message or "").strip()
    if not user_msg and req.decision:
        user_msg = f"Decision: {req.decision}"
    if not user_msg:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="message or decision is required",
        )

    with _state_lock:
        existing = _threads.get(thread_id)
        if existing is not None and existing.get("user_id") != user_id:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Conversation not found")
        history_snapshot = list(existing["messages"]) if existing is not None else []

    user_context = _build_user_context(db, user_id) if _get_groq_client() is not None else ""
    reply = _get_groq_reply(user_msg, history_snapshot, user_context=user_context)
    if reply is None:
        reply = (
            f'I received your message: "{user_msg}". '
            "I'm ready to help you plan your tasks, maintain streaks, and focus with Pomodoro timers. "
            "(Configure GROQ_API_KEY in your .env to enable full AI completions)."
        )

    now = datetime.now(timezone.utc)
    with _state_lock:
        thread = _threads.get(thread_id)
        if thread is not None and thread.get("user_id") != user_id:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Conversation not found")
        if thread is None:
            thread = {
                "user_id": user_id,
                "title": user_msg[:30] + ("..." if len(user_msg) > 30 else ""),
                "created_at": now,
                "updated_at": now,
                "messages": [],
            }
        elif thread.get("title") in (None, "", "New Conversation"):
            thread["title"] = user_msg[:30] + ("..." if len(user_msg) > 30 else "")

        thread["messages"].append({"role": "user", "content": user_msg})
        thread["messages"].append({"role": "assistant", "content": reply})
        if len(thread["messages"]) > _MAX_MESSAGES_PER_THREAD:
            thread["messages"] = thread["messages"][-_MAX_MESSAGES_PER_THREAD:]
        thread["last_message"] = user_msg
        thread["reply"] = reply
        thread["updated_at"] = now
        _save_thread(thread_id, thread)

    return AIChatResponse(status="completed", message=reply, reply=reply, thread_id=thread_id)


@router.post("/conversation", response_model=AIConversationResponse)
def create_conversation(
    current_user=Depends(get_current_user),
):
    thread_id = str(uuid.uuid4())
    now = datetime.now(timezone.utc)
    data = {
        "user_id": current_user["id"],
        "title": "New Conversation",
        "created_at": now,
        "updated_at": now,
        "messages": [],
    }
    _save_thread(thread_id, data)
    return AIConversationResponse(
        thread_id=thread_id,
        title="New Conversation",
        created_at=now,
        updated_at=now,
        messages=[],
    )


@router.get("/conversation", response_model=List[AIConversationResponse])
def get_conversations(
    current_user=Depends(get_current_user),
):
    user_id = current_user["id"]
    with _state_lock:
        snapshot = list(reversed(_threads.items()))

    result = []
    for tid, data in snapshot:
        if data.get("user_id") != user_id:
            continue
        result.append(
            AIConversationResponse(
                thread_id=tid,
                title=data.get("title"),
                last_message=data.get("last_message"),
                reply=data.get("reply"),
                created_at=data.get("created_at"),
                updated_at=data.get("updated_at") or data.get("created_at"),
                messages=list(data.get("messages", [])),
            )
        )
    return result
