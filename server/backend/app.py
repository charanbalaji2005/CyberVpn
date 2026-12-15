"""CyberVPN control API: sign-in and WireGuard peer registration.

VPN traffic never passes through here. Devices generate their own key pair and
send only the public key; the API adds it to the running WireGuard interface.

Users sign in with Google, and only accounts approved with `cybervpn-user add`
get in. Run exactly ONE uvicorn worker: address allocation uses a process lock.
"""
import base64
import binascii
import ipaddress
import logging
import os
import threading
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass

import jwt
from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field, field_validator

from google_auth import GoogleVerifier
from store import Store
from wg import Peer, WgError, WireGuard

log = logging.getLogger("uvicorn.error")

ONLINE_SECONDS = 180  # WireGuard re-handshakes at least this often while in use


@dataclass(frozen=True)
class Config:
    jwt_secret: str
    google_client_id: str
    db_path: str
    endpoint: str  # "<public ip or host>:<port>"
    interface: str = "wg0"
    subnet: str = "10.8.0.0/24"
    # Kept apart from generate_server_config.sh, which hands out .2 upwards.
    pool_start: int = 100
    pool_end: int = 254
    dns: str = "1.1.1.1"
    mtu: int = 1420
    server_name: str = "CyberVPN"
    server_country: str | None = None
    max_devices: int = 5
    token_days: int = 30

    @staticmethod
    def from_env() -> "Config":
        env = os.environ
        return Config(
            jwt_secret=env["CYBERVPN_JWT_SECRET"],
            google_client_id=env["GOOGLE_CLIENT_ID"],
            db_path=env["CYBERVPN_DB"],
            endpoint=env["CYBERVPN_ENDPOINT"],
            interface=env.get("CYBERVPN_INTERFACE", "wg0"),
            subnet=env.get("CYBERVPN_SUBNET", "10.8.0.0/24"),
            dns=env.get("CYBERVPN_DNS", "1.1.1.1"),
            mtu=int(env.get("CYBERVPN_MTU", "1420")),
            server_name=env.get("CYBERVPN_SERVER_NAME", "CyberVPN"),
            server_country=env.get("CYBERVPN_SERVER_COUNTRY") or None,
            max_devices=int(env.get("CYBERVPN_MAX_DEVICES", "5")),
        )


class GoogleLogin(BaseModel):
    id_token: str = Field(min_length=1, max_length=8192)


class DeviceKey(BaseModel):
    public_key: str

    @field_validator("public_key")
    @classmethod
    def _valid_key(cls, v: str) -> str:
        try:
            raw = base64.b64decode(v, validate=True)
        except (binascii.Error, ValueError):
            raw = b""
        # Re-encoding rejects non-canonical spellings of the same key.
        if len(raw) != 32 or not any(raw) or base64.b64encode(raw).decode() != v:
            raise ValueError("not a WireGuard public key")
        return v


class Connect(DeviceKey):
    device_name: str = Field(default="Android", min_length=1, max_length=64)


def create_app(
    cfg: Config, wg: WireGuard | None = None, google: GoogleVerifier | None = None
) -> FastAPI:
    if len(cfg.jwt_secret) < 32:
        raise ValueError("CYBERVPN_JWT_SECRET must be at least 32 characters")
    wg = wg or WireGuard(cfg.interface)
    google = google or GoogleVerifier(cfg.google_client_id)
    store = Store(cfg.db_path)
    peer_lock = threading.Lock()
    bearer = HTTPBearer(auto_error=False)

    @asynccontextmanager
    async def lifespan(_: FastAPI):
        # API peers live only in the kernel and the database, never in wg0.conf,
        # so they are put back whenever the API or the interface restarts.
        try:
            for d in store.devices():
                wg.set_peer(d["public_key"], d["address"])
        except WgError as e:
            log.error("could not restore peers: %s", e)
        yield

    app = FastAPI(title="CyberVPN", docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)

    @app.exception_handler(WgError)
    async def _wg_down(_: Request, e: WgError) -> JSONResponse:
        log.error("wireguard: %s", e)
        return JSONResponse({"detail": "WireGuard is not available on the server."}, 503)

    def current_user(cred: HTTPAuthorizationCredentials | None = Depends(bearer)):
        expired = HTTPException(401, "Session expired. Sign in again.")
        if cred is None:
            raise expired
        try:
            claims = jwt.decode(
                cred.credentials, cfg.jwt_secret, algorithms=["HS256"],
                options={"require": ["exp", "sub"]},
            )
            user = store.user_by_id(int(claims["sub"]))
        except (jwt.InvalidTokenError, ValueError):
            raise expired
        if user is None:
            raise expired
        return user

    def server_info() -> dict:
        return {
            "name": cfg.server_name,
            "country": cfg.server_country,
            "endpoint": cfg.endpoint,
            "public_key": wg.public_key(),
        }

    def own_devices(user) -> list[tuple]:
        peers = wg.peers()
        return [(d, peers.get(d["public_key"], Peer())) for d in store.devices(user["id"])]

    def free_address(peers: dict[str, Peer]) -> str:
        net = ipaddress.ip_network(cfg.subnet)
        used = {d["address"] for d in store.devices()}
        taken = [ipaddress.ip_network(ip) for p in peers.values() for ip in p.allowed_ips]
        for n in range(cfg.pool_start, cfg.pool_end + 1):
            ip = net.network_address + n
            if str(ip) not in used and not any(t.version == 4 and ip in t for t in taken):
                return str(ip)
        raise HTTPException(409, "The server has no free addresses left.")

    @app.get("/api/health")
    def health():
        wg.public_key()
        return {"status": "ok"}

    @app.post("/api/auth/google")
    def google_login(body: GoogleLogin):
        try:
            email = google.email(body.id_token)
        except jwt.PyJWKClientConnectionError as e:
            log.error("could not fetch Google's keys: %s", e)
            raise HTTPException(503, "The server can't reach Google right now.")
        except jwt.PyJWTError as e:
            log.warning("rejected Google token: %s", e)
            raise HTTPException(401, "Google sign-in was not accepted. Try again.")
        user = store.user(email)
        if user is None:
            raise HTTPException(403, f"{email} isn't approved for this server.")
        expires = int(time.time()) + cfg.token_days * 86400
        token = jwt.encode(
            {"sub": str(user["id"]), "exp": expires}, cfg.jwt_secret, algorithm="HS256"
        )
        return {"token": token, "expires_at": expires}

    @app.get("/api/servers")
    def servers(_=Depends(current_user)):
        return {"servers": [server_info()]}

    @app.post("/api/vpn/connect")
    def connect(body: Connect, user=Depends(current_user)):
        """Register this device's key. Safe to repeat: it keeps the same address."""
        with peer_lock:
            server = server_info()
            peers = wg.peers()
            device = store.device(body.public_key)
            if device is not None:
                if device["user_id"] != user["id"]:
                    raise HTTPException(409, "That key is already in use.")
                address = device["address"]
                wg.set_peer(body.public_key, address)
            else:
                # Never take over a peer that was added by hand on the server.
                if body.public_key in peers or body.public_key == server["public_key"]:
                    raise HTTPException(409, "That key is already in use.")
                if len(store.devices(user["id"])) >= cfg.max_devices:
                    raise HTTPException(
                        409, f"Device limit reached ({cfg.max_devices}). Remove an old device first."
                    )
                address = free_address(peers)
                store.add_device(body.public_key, user["id"], body.device_name, address)
                try:
                    wg.set_peer(body.public_key, address)
                except WgError:
                    store.delete_device(body.public_key)
                    raise
        return {
            "address": f"{address}/32",
            "dns": cfg.dns,
            "mtu": cfg.mtu,
            "allowed_ips": "0.0.0.0/0, ::/0",
            "server": server,
        }

    @app.post("/api/vpn/disconnect")
    def disconnect(body: DeviceKey, user=Depends(current_user)):
        """Revoke this device's key. Safe to repeat."""
        with peer_lock:
            device = store.device(body.public_key)
            if device is not None and device["user_id"] == user["id"]:
                wg.remove_peer(body.public_key)
                store.delete_device(body.public_key)
        return {"status": "revoked"}

    @app.get("/api/vpn/status")
    def status(user=Depends(current_user)):
        now = time.time()
        return {"devices": [
            {
                "name": d["name"],
                "public_key": d["public_key"],
                "address": d["address"],
                "connected": now - p.latest_handshake <= ONLINE_SECONDS,
                "latest_handshake": p.latest_handshake or None,
            }
            for d, p in own_devices(user)
        ]}

    @app.get("/api/vpn/stats")
    def stats(user=Depends(current_user)):
        return {"devices": [
            {"name": d["name"], "public_key": d["public_key"], "uploaded": p.rx, "downloaded": p.tx}
            for d, p in own_devices(user)
        ]}

    return app


def from_env() -> FastAPI:
    """Entry point: uvicorn --factory app:from_env"""
    return create_app(Config.from_env())
