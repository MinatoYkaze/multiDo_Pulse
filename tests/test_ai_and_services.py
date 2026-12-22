import importlib
import httpx
import pytest

from app.routes import ai as ai_routes
from app.services import email_service


def test_services_ai_import_without_groq_key(monkeypatch):
    monkeypatch.delenv("GROQ_API_KEY", raising=False)
    mod = importlib.import_module("app.services.ai")
    importlib.reload(mod)
    assert mod.get_groq_client() is None


def test_ai_chat_and_conversations_ownership_and_errors(client, make_user, auth_headers, monkeypatch):
    alice = make_user("Alice", "alice@example.com")
    bob = make_user("Bob", "bob@example.com")
    ha = auth_headers(alice)
    hb = auth_headers(bob)

    conv = client.post("/ai/conversation", headers=ha)
    assert conv.status_code == 200
    tid = conv.json()["thread_id"]
    assert conv.json()["updated_at"] is not None

    # Blank message & decision rejected
    assert client.post("/ai/chat", json={"thread_id": tid, "message": "   "}, headers=ha).status_code == 400
    # Invalid decision rejected
    assert client.post("/ai/chat", json={"thread_id": tid, "decision": "maybe"}, headers=ha).status_code == 422

    # Offline fallback works when GROQ_API_KEY is unset
    chat_res = client.post("/ai/chat", json={"thread_id": tid, "message": "Plan my day"}, headers=ha)
    assert chat_res.status_code == 200
    assert chat_res.json()["thread_id"] == tid

    # Bob cannot access or hijack Alice's thread
    assert client.post("/ai/chat", json={"thread_id": tid, "message": "Hi"}, headers=hb).status_code == 404
    assert client.get("/ai/conversation", headers=hb).json() == []
    assert len(client.get("/ai/conversation", headers=ha).json()) == 1

    # Simulate Groq 429 RateLimitError propagation when GROQ_API_KEY is set
    from groq import RateLimitError

    class FakeCompletions:
        def create(self, **kwargs):
            req = httpx.Request("POST", "https://api.groq.com/openai/v1/chat/completions")
            resp = httpx.Response(429, request=req)
            raise RateLimitError("TPM limit reached", response=resp, body=None)

    class FakeChat:
        completions = FakeCompletions()

    class FakeGroqClient:
        chat = FakeChat()

    monkeypatch.setenv("GROQ_API_KEY", "gsk_test_fake")
    monkeypatch.setattr(ai_routes, "_get_groq_client", lambda: FakeGroqClient())

    rl_res = client.post("/ai/chat", json={"thread_id": tid, "message": "Retry"}, headers=ha)
    assert rl_res.status_code == 429


def test_email_service_escapes_html_and_strips_header_newlines(monkeypatch):
    monkeypatch.setenv("SMTP_EMAIL", "sender@example.com")
    monkeypatch.setenv("SMTP_PASSWORD", "app-password")

    sent = {}

    class FakeSMTP:
        def __init__(self, host, port, timeout=None):
            sent["host"] = host
            sent["port"] = port
            sent["timeout"] = timeout

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def login(self, user, pwd):
            sent["login"] = (user, pwd)

        def sendmail(self, frm, to, raw):
            sent["from"] = frm
            sent["to"] = to
            sent["raw"] = raw

    monkeypatch.setattr(email_service.smtplib, "SMTP_SSL", FakeSMTP)

    with pytest.raises(ValueError):
        email_service.send_group_invitation(
            to_email="user@example.com\r\nBcc: evil@example.com",
            inviter_email="inv@example.com",
            group_name="Team",
            accept_url="https://example.com/accept",
        )

    email_service.send_group_invitation(
        to_email="user@example.com",
        inviter_email="inv@example.com",
        group_name='<script>alert(1)</script>\nTeam',
        accept_url='https://example.com/accept?x="><script>',
    )

    assert sent["timeout"] == 15
    assert sent["to"] == "user@example.com"
    html_part = sent["raw"].split("<!DOCTYPE html>", 1)[1]
    assert "<script>alert(1)</script>" not in html_part
    assert "&lt;script&gt;alert(1)&lt;/script&gt;" in html_part
    assert 'href="https://example.com/accept?x=&quot;&gt;&lt;script&gt;"' in html_part
