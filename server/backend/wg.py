"""Minimal wrapper around the `wg` command line tool.

Only needs CAP_NET_ADMIN, not root. It deliberately never calls `wg show dump`
or `wg showconf`, because those print the server's private key.
"""
import subprocess
from dataclasses import dataclass, field


class WgError(RuntimeError):
    pass


@dataclass
class Peer:
    allowed_ips: list[str] = field(default_factory=list)
    latest_handshake: int = 0  # epoch seconds, 0 = never
    rx: int = 0  # bytes the server received from the device
    tx: int = 0  # bytes the server sent to the device


class WireGuard:
    def __init__(self, interface: str):
        self.interface = interface

    def _wg(self, *args: str) -> str:
        try:
            done = subprocess.run(
                ["wg", *args], capture_output=True, text=True, timeout=5, check=True
            )
        except subprocess.CalledProcessError as e:
            raise WgError(e.stderr.strip() or "wg failed") from e
        except (OSError, subprocess.TimeoutExpired) as e:
            raise WgError(str(e)) from e
        return done.stdout

    def _show(self, what: str) -> list[list[str]]:
        out = self._wg("show", self.interface, what)
        return [line.split("\t") for line in out.splitlines() if line]

    def public_key(self) -> str:
        return self._wg("show", self.interface, "public-key").strip()

    def peers(self) -> dict[str, Peer]:
        peers: dict[str, Peer] = {}
        for key, ips in self._show("allowed-ips"):
            peers[key] = Peer(allowed_ips=[] if ips == "(none)" else ips.split(" "))
        for key, seconds in self._show("latest-handshakes"):
            if key in peers:
                peers[key].latest_handshake = int(seconds)
        for key, rx, tx in self._show("transfer"):
            if key in peers:
                peers[key].rx, peers[key].tx = int(rx), int(tx)
        return peers

    def set_peer(self, public_key: str, address: str) -> None:
        self._wg("set", self.interface, "peer", public_key, "allowed-ips", f"{address}/32")

    def remove_peer(self, public_key: str) -> None:
        self._wg("set", self.interface, "peer", public_key, "remove")
