"""Private launch authority and kernel credentials for the management socket."""
from __future__ import annotations

import ctypes
from dataclasses import dataclass, field
import hmac
import json
import os
import re
import select
import socket
import struct
import sys
import time
from typing import Any

AUTHENTICATE = "connection.authenticate"
DIAGNOSTICS = frozenset(("iterm.status", "usage.get"))
# What a process running inside one of a task's own tabs may ask without management authority: a
# background helper tab of that same task, whether one is still open, and to report the account usage its
# headless reviewers print. Their handlers are given the connection's kernel identity, which decides the
# task; nothing in the request does (`helper_tabs`). Listed by name, so management stays the default for
# every other method, new ones included.
HELPERS = frozenset(("helper.openTab", "helper.tabExists", "helper.reportUsage"))


@dataclass(frozen=True)
class Caller:
    """The process at the other end of a connection, as the kernel reports it."""
    pid: int
    uid: int


def peer_identity(sock: socket.socket) -> tuple[int, int]:
    """The peer of the accepted socket. Unknown platforms/failed lookups never authenticate."""
    if sys.platform == "darwin":
        # sys/un.h: SOL_LOCAL=0, LOCAL_PEERPID=2. getpeereid avoids depending on xucred's ABI.
        pid = struct.unpack("i", sock.getsockopt(0, 2, struct.calcsize("i")))[0]
        uid, gid = ctypes.c_uint(), ctypes.c_uint()
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.getpeereid(sock.fileno(), ctypes.byref(uid), ctypes.byref(gid)) != 0:
            raise OSError(ctypes.get_errno(), "could not identify socket peer")
        return pid, uid.value
    if sys.platform == "linux":
        pid, uid, _gid = struct.unpack("3i", sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        return pid, uid
    raise OSError("socket peer identity is unavailable")


@dataclass(frozen=True)
class LaunchAuthority:
    app_pid: int
    credential: str = field(repr=False)

    def __post_init__(self) -> None:
        if type(self.app_pid) is not int or self.app_pid <= 1 or not re.fullmatch(r"[0-9a-f]{64}", self.credential):
            raise ValueError("invalid management bootstrap")

    def accepts(self, sock: socket.socket, params: Any) -> bool:
        if not isinstance(params, dict) or not isinstance(token := params.get("credential"), str) or len(token) != 64:
            return False
        try:
            identity = peer_identity(sock)
        except (OSError, ValueError, struct.error):
            return False
        return identity == (self.app_pid, os.geteuid()) and hmac.compare_digest(token.encode(), self.credential.encode())


def read_bootstrap(fd: int = 0, timeout: float = 3) -> LaunchAuthority:
    """A bounded startup read, enabled only for the supervisor's private stdin pipe.

    Errors deliberately contain no input. This material is never read from a persistent file,
    environment variable or argv, nor included in a diagnostic response.
    """
    data = b""
    deadline = time.monotonic() + timeout
    while b"\n" not in data and len(data) <= 4096:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([fd], [], [], remaining)[0]:
            raise RuntimeError("management bootstrap timed out")
        chunk = os.read(fd, 4097 - len(data))
        if not chunk:
            break
        data += chunk
    try:
        if len(data) > 4096 or not data.endswith(b"\n"):
            raise ValueError()
        value = json.loads(data)
        return LaunchAuthority(value["appPID"], value["credential"])
    except (ValueError, KeyError, TypeError, RecursionError):
        raise RuntimeError("invalid management bootstrap") from None
