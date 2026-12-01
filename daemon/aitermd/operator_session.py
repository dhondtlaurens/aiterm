"""One session authority, outside repository worktrees. The app alone writes its files."""
from __future__ import annotations

import hashlib
import fcntl
import hmac
import json
import os
import re
import stat
import shutil
import time
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path
from uuid import UUID

_TOKEN = re.compile(r"[0-9a-fA-F]{64}")


@contextmanager
def authority_lock(root: Path) -> Iterator[None]:
    """Share prepare's short transaction lock; a busy helper cleanup is retried by its owner."""
    descriptor = os.open(root / "authority.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
            raise PermissionError("unsafe Operator lock")
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(descriptor)


def well_formed(token: str) -> bool:
    return _TOKEN.fullmatch(token) is not None


class OperatorSessionTokens:
    def __init__(self, root: Path | None = None, clock: Callable[[], float] = time.monotonic):
        self.root, self.clock = root, clock
        self._current: tuple[str, int, str] | None = None
        self._revoked: set[tuple[str, int]] = set()
        self._retiring: set[tuple[str, int]] = set()
        self._loaded_at = float("-inf")
        self._load()

    def register(self, session_id: str, generation: int, token: str) -> None:
        session_id = str(UUID(session_id)).upper()
        if type(generation) is not int or generation < 1 or not well_formed(token):
            raise ValueError("an Operator authority needs a positive generation and a 64 hex token")
        if (old := self._current) is not None and old[0] == session_id:
            if generation < old[1] or (generation == old[1] and token != old[2]):
                raise ValueError("this Operator generation is already registered with another token")
        if (session_id, generation) in self._revoked:
            raise ValueError("this Operator generation was revoked")
        self._current = (session_id, generation, token)

    def owner_for(self, token: str) -> tuple[str, int] | None:
        if not well_formed(token):
            return None
        if self._current is None or not hmac.compare_digest(token.encode(), self._current[2].encode()):
            self._load()
        if (current := self._current) is not None and hmac.compare_digest(token.encode(), current[2].encode()):
            return current[0], current[1]
        return None

    def owns(self, session_id: str, generation: int) -> bool:
        return self._current is not None and self._current[:2] == (session_id, generation)

    def revoke(self, session_id: str, generation: int) -> None:
        session_id = str(UUID(session_id)).upper()
        key = (session_id, generation)
        current = self._current
        if current is not None and current[:2] == key:
            self._retiring.add(key)
            self._revoked.add(current[:2])
            self._current = None
        elif key not in self._retiring:
            return
        if self.root is not None and self.root.exists():
            # A failed deletion remains owed on retry, including when memory has already revoked it.
            # prepare may already have published a successor before its register RPC arrives.
            with authority_lock(self.root):
                try:
                    manifest = json.loads((self.root / "session.json").read_text())
                except FileNotFoundError:
                    manifest = {}
                if isinstance(manifest, dict) and (manifest.get("id"), manifest.get("generation")) == key:
                    (self.root / "token").unlink(missing_ok=True)
                self._remove_snapshot(session_id, generation)
        self._retiring.discard(key)

    def _remove_snapshot(self, session_id: str, generation: int) -> None:
        if self.root is None:
            return
        folder = self.root / "credentials" / session_id / str(generation)
        try:
            if self._private(folder, directory=True):
                shutil.rmtree(folder)
        except FileNotFoundError:
            pass

    def _sweep_snapshots(self, keep: tuple[str, int] | None) -> None:
        if self.root is None:
            return
        root = self.root / "credentials"
        if not root.exists() or not self._private(root, directory=True):
            return
        for owner in root.iterdir():
            try:
                if str(UUID(owner.name)).upper() != owner.name or not self._private(owner, directory=True):
                    continue
            except ValueError:
                continue
            for generation in owner.iterdir():
                if generation.name.isdecimal() and (owner.name, int(generation.name)) != keep:
                    self._remove_snapshot(owner.name, int(generation.name))

    @staticmethod
    def _private(path: Path, directory: bool = False) -> bool:
        info = path.lstat()
        return info.st_uid == os.getuid() and not stat.S_IMODE(info.st_mode) & 0o077 and (
            stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode))

    def _load(self) -> None:
        if self.root is None or self.clock() - self._loaded_at < 1:
            return
        self._loaded_at = self.clock()
        try:
            if not self._private(self.root, directory=True):
                return
            with authority_lock(self.root):
                try:
                    token_path, manifest_path = self.root / "token", self.root / "session.json"
                    if not self._private(token_path) or not self._private(manifest_path):
                        return
                    token = token_path.read_text().strip()
                    manifest = json.loads(manifest_path.read_text())
                    if not isinstance(manifest, dict) or manifest.get("tokenHash") != hashlib.sha256(token.encode()).hexdigest():
                        return
                    session_id, generation = manifest.get("id"), manifest.get("generation")
                    if not isinstance(session_id, str) or type(generation) is not int:
                        return
                    self.register(session_id, generation, token)
                finally:
                    self._sweep_snapshots(self._current[:2] if self._current else None)
        except (OSError, ValueError, TypeError):
            return  # Missing, mismatched, unreadable and retired files confer no authority.
