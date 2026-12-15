"""SQLite storage for approved Google accounts and their devices."""
import sqlite3
import time
from contextlib import contextmanager

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id    INTEGER PRIMARY KEY AUTOINCREMENT,  -- never reused, so old tokens stay dead
    email TEXT NOT NULL UNIQUE COLLATE NOCASE
);
CREATE TABLE IF NOT EXISTS devices (
    public_key TEXT PRIMARY KEY,
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name       TEXT NOT NULL,
    address    TEXT NOT NULL UNIQUE,
    created_at INTEGER NOT NULL
);
"""


class Store:
    def __init__(self, path: str):
        self.path = path
        with self._db() as db:
            db.executescript(SCHEMA)

    @contextmanager
    def _db(self):
        db = sqlite3.connect(self.path, timeout=10)
        try:
            db.row_factory = sqlite3.Row
            db.execute("PRAGMA foreign_keys = ON")
            with db:
                yield db
        finally:
            db.close()

    # ---- users
    def users(self) -> list[sqlite3.Row]:
        with self._db() as db:
            return db.execute("SELECT * FROM users ORDER BY email").fetchall()

    def user(self, email: str) -> sqlite3.Row | None:
        with self._db() as db:
            return db.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()

    def user_by_id(self, user_id: int) -> sqlite3.Row | None:
        with self._db() as db:
            return db.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()

    def add_user(self, email: str) -> None:
        with self._db() as db:
            db.execute("INSERT INTO users (email) VALUES (?)", (email,))

    def delete_user(self, email: str) -> None:
        with self._db() as db:
            db.execute("DELETE FROM users WHERE email = ?", (email,))

    # ---- devices
    def devices(self, user_id: int | None = None) -> list[sqlite3.Row]:
        where, args = ("", ()) if user_id is None else ("WHERE user_id = ?", (user_id,))
        with self._db() as db:
            return db.execute(f"SELECT * FROM devices {where} ORDER BY created_at", args).fetchall()

    def device(self, public_key: str) -> sqlite3.Row | None:
        with self._db() as db:
            return db.execute("SELECT * FROM devices WHERE public_key = ?", (public_key,)).fetchone()

    def add_device(self, public_key: str, user_id: int, name: str, address: str) -> None:
        with self._db() as db:
            db.execute(
                "INSERT INTO devices VALUES (?, ?, ?, ?, ?)",
                (public_key, user_id, name, address, int(time.time())),
            )

    def delete_device(self, public_key: str) -> None:
        with self._db() as db:
            db.execute("DELETE FROM devices WHERE public_key = ?", (public_key,))
