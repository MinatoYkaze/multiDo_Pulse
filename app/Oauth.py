"""
Google OpenID Connect (OAuth 2.0) client configuration via Authlib.

Used by `app/auth.py` to initiate Google sign-in redirects and exchange
authorization codes for Google ID tokens / user profile info.
"""

import os
from authlib.integrations.starlette_client import OAuth
from dotenv import load_dotenv

load_dotenv()


def _clean(val: str | None) -> str | None:
    """Strips whitespace from env vars and converts empty strings to `None`."""
    if not val:
        return None
    cleaned = val.strip()
    return cleaned or None


# Google OAuth 2.0 credentials configured in Google Cloud Console.
client_id = _clean(os.getenv("CLIENT_ID"))
client_secret = _clean(os.getenv("CLIENT_SECRET"))

# Shared Authlib OAuth registry registered with Google's OpenID discovery URL.
oauth = OAuth()
oauth.register(
    name="google",
    client_id=client_id,
    client_secret=client_secret,
    # OpenID Connect discovery document provides authorize/token/jwks endpoints.
    server_metadata_url="https://accounts.google.com/.well-known/openid-configuration",
    client_kwargs={
        # Request identity, email address, and basic profile (name/avatar).
        "scope": "openid email profile"
    },
)
