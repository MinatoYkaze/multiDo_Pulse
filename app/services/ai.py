"""
Groq LLM client singleton wrapper used by `app/routes/ai.py`.

Lazily initializes the Groq SDK client only when `GROQ_API_KEY` is configured
(and not the placeholder string), allowing the rest of the API to start cleanly
in environments without AI credentials.
"""

import os
from typing import Optional
from dotenv import load_dotenv
from groq import Groq

load_dotenv()

# Module-level cached Groq client instance to reuse HTTP connections across requests.
_client: Optional[Groq] = None


def get_groq_client() -> Optional[Groq]:
    """
    Returns the shared [Groq] client if `GROQ_API_KEY` is set to a real value,
    otherwise returns `None` so callers can return a graceful 503/fallback message.
    """
    global _client
    api_key = (os.getenv("GROQ_API_KEY") or "").strip()
    if not api_key or api_key == "your-groq-api-key":
        return None
    if _client is None:
        # 45-second timeout prevents hanging FastAPI worker threads on slow completions.
        _client = Groq(api_key=api_key, timeout=45.0)
    return _client


def test_groq() -> None:
    """Manual smoke test: verifies Groq connectivity with a deterministic prompt."""
    client = get_groq_client()
    if client is None:
        raise RuntimeError("GROQ_API_KEY is not configured")
    response = client.chat.completions.create(
        model=(os.getenv("GROQ_MODEL") or "").strip() or "llama-3.3-70b-versatile",
        messages=[{"role": "user", "content": "Say hello in one sentence."}],
        temperature=0,
    )
    print(response.choices[0].message.content)


if __name__ == "__main__":
    test_groq()
