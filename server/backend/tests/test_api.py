"""Run from server/backend:  python -m pytest   (needs pytest and httpx)"""
import base64
import os
import sys
import time
from pathlib import Path
from types import SimpleNamespace

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app import Config, create_app  # noqa: E402
from google_auth import GoogleVerifier  # noqa: E402
from store import Store  # noqa: E402
from wg import Peer, WgError  # noqa: E402

CLIENT_ID = "test-client.apps.googleusercontent.com"
GOOGLE_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
OTHER_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)


class FakeWg:
    def __init__(self):
        self.live: dict[str, Peer] = {}
        self.down = False

    def _check(self):
        if self.down:
            raise WgError("no such device")

    def public_key(self):
        self._check()
        return base64.b64encode(b"S" * 32).decode()

    def peers(self):
        self._check()
        return dict(self.live)

    def set_peer(self, key, address):
        self._check()
        self.live[key] = Peer(allowed_ips=[f"{address}/32"])

    def remove_peer(self, key):
        self._check()
        self.live.pop(key, None)


def google_token(email="alice@example.com", key=GOOGLE_KEY, **changes):
    claims = {
        "iss": "https://accounts.google.com", "aud": CLIENT_ID, "sub": "1",
        "email": email, "email_verified": True, "exp": int(time.time()) + 3600,
    } | changes
    return jwt.encode(claims, key, algorithm="RS256")


def new_key() -> str:
    return base64.b64encode(os.urandom(32)).decode()


@pytest.fixture
def wg():
    return FakeWg()


@pytest.fixture
def google():
    verifier = GoogleVerifier(CLIENT_ID)
    # The real verifier, with a local key in place of Google's downloaded ones.
    verifier._keys = SimpleNamespace(
        get_signing_key_from_jwt=lambda _: SimpleNamespace(key=GOOGLE_KEY.public_key())
    )
    return verifier


@pytest.fixture
def cfg(tmp_path):
    return Config(jwt_secret="x" * 32, google_client_id=CLIENT_ID, db_path=str(tmp_path / "t.db"),
                  endpoint="203.0.113.5:51820", max_devices=2)


@pytest.fixture
def client(cfg, wg, google):
    store = Store(cfg.db_path)
    store.add_user("Alice@example.com")
    store.add_user("bob@example.com")
    with TestClient(create_app(cfg, wg, google)) as c:
        yield c


def login(client, token):
    return client.post("/api/auth/google", json={"id_token": token})


def auth(client, email="alice@example.com"):
    r = login(client, google_token(email))
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


def connect(client, headers, key):
    return client.post("/api/vpn/connect", headers=headers, json={"public_key": key})


@pytest.mark.parametrize("token", [
    "junk",
    google_token(key=OTHER_KEY),
    google_token(aud="another-app.apps.googleusercontent.com"),
    google_token(iss="https://evil.example"),
    google_token(exp=int(time.time()) - 60),
    google_token(email_verified=False),
    jwt.encode({"aud": CLIENT_ID, "email": "alice@example.com"}, "k" * 32, algorithm="HS256"),
])
def test_invalid_google_tokens_are_rejected(client, token):
    assert login(client, token).status_code == 401


def test_unapproved_google_account_is_rejected(client):
    r = login(client, google_token("mallory@example.com"))
    assert r.status_code == 403
    assert "mallory@example.com" in r.json()["detail"]


def test_a_google_token_is_not_an_api_token(client):
    h = {"Authorization": f"Bearer {google_token()}"}
    assert client.get("/api/servers", headers=h).status_code == 401


def test_everything_but_health_and_login_needs_a_token(client):
    assert client.get("/api/health").json() == {"status": "ok"}
    for path in ["/api/servers", "/api/vpn/status", "/api/vpn/stats"]:
        assert client.get(path).status_code == 401
        assert client.get(path, headers={"Authorization": "Bearer junk"}).status_code == 401
    assert client.post("/api/vpn/connect", json={"public_key": new_key()}).status_code == 401
    assert client.post("/api/vpn/disconnect", json={"public_key": new_key()}).status_code == 401


def test_connect_registers_peer_and_is_repeatable(client, wg):
    h, key = auth(client), new_key()
    r = connect(client, h, key)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["address"] == "10.8.0.100/32"
    assert body["server"]["endpoint"] == "203.0.113.5:51820"
    assert body["server"]["public_key"] == wg.public_key()
    assert wg.live[key].allowed_ips == ["10.8.0.100/32"]
    assert connect(client, h, key).json() == body
    assert len(wg.live) == 1


def test_disconnect_revokes_and_frees_the_address(client, wg):
    h, key = auth(client), new_key()
    connect(client, h, key)
    for _ in range(2):
        assert client.post("/api/vpn/disconnect", headers=h, json={"public_key": key}).status_code == 200
        assert key not in wg.live
    assert connect(client, h, new_key()).json()["address"] == "10.8.0.100/32"


def test_users_cannot_touch_each_others_devices(client, wg):
    alice, bob, key = auth(client), auth(client, "bob@example.com"), new_key()
    connect(client, alice, key)
    assert connect(client, bob, key).status_code == 409
    client.post("/api/vpn/disconnect", headers=bob, json={"public_key": key})
    assert key in wg.live
    assert client.get("/api/vpn/status", headers=bob).json() == {"devices": []}
    assert client.get("/api/vpn/stats", headers=alice).json()["devices"][0]["public_key"] == key


def test_manual_peers_are_never_taken_over(client, wg):
    h, manual = auth(client), new_key()
    wg.set_peer(manual, "10.8.0.100")
    assert connect(client, h, manual).status_code == 409
    assert connect(client, h, wg.public_key()).status_code == 409
    assert connect(client, h, new_key()).json()["address"] == "10.8.0.101/32"
    assert wg.live[manual].allowed_ips == ["10.8.0.100/32"]


def test_device_limit(client):
    h = auth(client)
    assert [connect(client, h, new_key()).status_code for _ in range(3)] == [200, 200, 409]


@pytest.mark.parametrize("key", ["", "abc", "A" * 43 + "=", "--help", base64.b64encode(b"x" * 31).decode()])
def test_bad_keys_are_rejected(client, key):
    assert connect(client, auth(client), key).status_code == 422


def test_blocked_user_loses_access_at_once(client, cfg):
    h = auth(client)
    store = Store(cfg.db_path)
    store.delete_user("alice@example.com")
    assert client.get("/api/servers", headers=h).status_code == 401
    store.add_user("alice@example.com")
    assert client.get("/api/servers", headers=h).status_code == 401


def test_peers_are_restored_on_restart(client, cfg, wg, google):
    key = new_key()
    connect(client, auth(client), key)
    wg.live.clear()
    with TestClient(create_app(cfg, wg, google)):
        assert wg.live[key].allowed_ips == ["10.8.0.100/32"]


def test_wireguard_down_is_503_and_leaves_no_device(client, cfg, wg):
    h = auth(client)
    wg.down = True
    assert client.get("/api/health").status_code == 503
    assert connect(client, h, new_key()).status_code == 503
    assert Store(cfg.db_path).devices() == []
