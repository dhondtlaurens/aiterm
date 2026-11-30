"""Capture native skill catalogues in an unsigned-in scratch home. Invocations never send a model prompt."""
from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

from tools.compat_preflight import command

PI_ARGS = ["--offline", "--mode", "rpc", "--no-session", "--no-extensions", "--no-mcp"]
AGY_ARGS = ["plugin", "list", "--json"]
REQUEST = '{"type":"get_commands","id":"aiterm-skills"}\n'
DESCRIPTION = "Synthetic catalogue menu marker"


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def capture_skills(agent: str, scratch: Path, version: str) -> dict[str, str]:
    root = (scratch / "skill-catalogue").resolve()
    home, project = root / "home", root / "project"
    home.mkdir(parents=True)
    project.mkdir()
    env = {key: os.environ[key] for key in ("PATH", "TMPDIR", "LANG") if key in os.environ}
    env.update(HOME=str(home), TERM="xterm-256color")
    if agent == "agy":
        pack = home / ".gemini/config/plugins/fixture-pack"
        write(pack / ".antigravity-plugin/plugin.json", '{"name":"fixture-pack","version":"1.0.0"}')
        args = AGY_ARGS
    elif agent == "pi":
        pack = root / "fixture-pack"
        agent_dir = home / ".pi/agent"
        env.update(PI_CODING_AGENT_DIR=str(agent_dir), PI_OFFLINE="1")
        write(agent_dir / "settings.json", json.dumps({"packages": [str(pack)]}))
        args = PI_ARGS
    else:
        raise ValueError(f"No native skill capture for {agent}")
    write(pack / "skills/fixture-check/SKILL.md", f"---\nname: fixture-check\ndescription: {DESCRIPTION}\n---\nExample.\n")
    request = REQUEST if agent == "pi" else None
    output = subprocess.run(command([agent, *args]), input=request or "", capture_output=True, text=True,
                            cwd=project, env=env, check=True, timeout=10).stdout
    return {"probe.json": json.dumps({"version": version, "arguments": args, "request": request}, indent=2) + "\n",
            "commands.jsonl": output}
