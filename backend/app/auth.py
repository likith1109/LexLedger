"""Opaque sessions, verified by PostgreSQL, bound with SET LOCAL in every transaction."""
import os
import secrets
from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import text
from .config import required
from .db import runtime_engine

router = APIRouter(prefix="/api/auth", tags=["Authentication"])
COOKIE = "lexledger_session"


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Login(Input):
    email: str = Field(min_length=3, max_length=254)
    # Password whitespace is significant; this field opts out of stripping via a separate model below.
    password: str = Field(min_length=1, max_length=72)

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=False)


def transaction(request: Request):
    with runtime_engine().begin() as c:
        c.execute(text("SELECT set_config('lexledger.token',:token,true)"),
                  {"token": request.cookies.get(COOKIE, "")})
        user = c.scalar(text("SELECT auth.me()"))
        if not user:
            raise HTTPException(401, "Sign in to continue")
        request.state.user = user
        # The key is not bound at all for restricted PII views.
        c.execute(text("SELECT set_config('lexledger.pii_key',:key,true)"),
                  {"key": required("PII_KEY") if user["role"] in ("admin", "advocate", "paralegal") else ""})
        yield c


@router.post("/login")
def login(body: Login, response: Response):
    token = secrets.token_urlsafe(32)
    # Commit failed-attempt counters before sending a 401.
    with runtime_engine().begin() as c:
        user = c.scalar(text("SELECT auth.login(:email,:password,:token)"),
                        {"email": body.email, "password": body.password, "token": token})
    if not user:
        raise HTTPException(401, "Invalid credentials or temporarily locked account")
    with runtime_engine().begin() as c:
        c.execute(text("SELECT set_config('lexledger.token',:token,true)"), {"token":token})
        c.execute(text("SELECT auth.account_activity('login.succeeded')"))
    response.set_cookie(COOKIE, token, httponly=True, samesite="strict", max_age=8*3600,
                        secure=os.environ.get("COOKIE_SECURE", "false").lower() == "true", path="/api")
    return user


@router.get("/me")
def me(request: Request, c=Depends(transaction)):
    return request.state.user


@router.post("/logout")
def logout(response: Response, c=Depends(transaction)):
    c.execute(text("SELECT auth.account_activity('logout')"))
    c.execute(text("SELECT auth.logout()"))
    response.delete_cookie(COOKIE, path="/api", samesite="strict")
    return {"ok": True}
