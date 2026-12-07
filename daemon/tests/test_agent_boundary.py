"""No agent knowledge outside `aitermd/agents/`: the engine, the router and the service take AiTerm events only.

An AST scan of every daemon module outside `agents/` for three kinds of token:

- a string constant (docstrings excluded) holding an agent's name as a word (`"/hook/claude"`), or equal to one of
  the agents' own event names (`"Stop"`);
- an identifier with an agent's name as a `_` or camel-case segment (`agy_tasks`, `CodexThreads`, `PI_TRUST_PROMPT`;
  not `pid` or `api`);
- an import of an agent's module (`agents.claude`, `agents.codex`, `agents.agy`, `agents.pi`).

`ALLOWED` is what may remain, by file, with how many times each token occurs. The scan must match it exactly: a new
token or a higher count fails, and so does an entry the code no longer needs, so each change that removes a leak
shrinks the list with it (docs/plans/2026-12-06-harness-adapters/4-daemon-adapter-contract.md).
"""
from __future__ import annotations

import ast
import json
import re
from collections import Counter
from pathlib import Path

PACKAGE = Path(__file__).resolve().parents[1] / "aitermd"
FIXTURES = Path(__file__).resolve().parent / "fixtures" / "compat"

# The agents' names, case-folded, as words: the binary names and Antigravity's product name.
AGENT_WORDS = frozenset({"claude", "codex", "agy", "antigravity", "pi"})
AGENT_MODULES = frozenset({"claude", "codex", "agy", "pi"})
# Each CLI's own names for its hook events, as its posts carry them (`hook_event_name`, agy's `hookEventName`).
EVENT_NAMES = frozenset({
    # Claude Code and Codex.
    "SessionStart", "UserPromptSubmit", "Stop", "StopFailure", "PermissionRequest", "Notification",
    "SubagentStart", "SubagentStop", "PreToolUse",
    # Antigravity.
    "PreInvocation", "PostInvocation",
    # PI's extension.
    "session_start", "agent_start", "turn_start", "turn_end", "agent_settled", "ui_prompt_start", "ui_prompt_end",
    "thinking_level_select", "model_select", "rate_limits",
})

_SEGMENT = re.compile(r"[A-Z]+(?![a-z])|[A-Z]?[a-z]+|\d+")


def _words(text: str) -> set[str]:
    """`text`'s words, case-folded: split on anything not a letter or digit, then on camel case."""
    return {m.group(0).casefold() for part in re.split(r"[^A-Za-z0-9]+", text) for m in _SEGMENT.finditer(part)}


def _docstrings(tree: ast.AST) -> set[int]:
    """The ids of the string nodes that are docstrings: the first statement of a module, class or function."""
    found: set[int] = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            body = node.body
            if (body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant)
                    and isinstance(body[0].value.value, str)):
                found.add(id(body[0].value))
    return found


def _identifiers(node: ast.AST) -> list[str]:
    if isinstance(node, ast.Name):
        return [node.id]
    if isinstance(node, ast.Attribute):
        return [node.attr]
    if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
        return [node.name]
    if isinstance(node, ast.arg):
        return [node.arg]
    if isinstance(node, ast.keyword) and node.arg is not None:
        return [node.arg]
    if isinstance(node, ast.alias):
        return [name for name in (node.name.rpartition(".")[2], node.asname) if name]
    return []


def _imports(node: ast.AST) -> list[str]:
    """The agent modules an import statement names: `from .agents.claude import x`, `from .agents import agy`,
    `import aitermd.agents.codex`."""
    if isinstance(node, ast.ImportFrom):
        parts = (node.module or "").split(".")
        if "agents" not in parts:
            return []
        rest = parts[parts.index("agents") + 1:]
        if rest:
            return [f"agents.{rest[0]}"] if rest[0] in AGENT_MODULES else []
        return [f"agents.{alias.name}" for alias in node.names if alias.name in AGENT_MODULES]
    if isinstance(node, ast.Import):
        found = []
        for alias in node.names:
            parts = alias.name.split(".")
            if "agents" in parts and (rest := parts[parts.index("agents") + 1:]) and rest[0] in AGENT_MODULES:
                found.append(f"agents.{rest[0]}")
        return found
    return []


def scan_source(source: str) -> Counter[str]:
    """The agent tokens in one module's source, each counted: `str:<value>`, `name:<identifier>`, `import:<module>`."""
    tree = ast.parse(source)
    docstrings = _docstrings(tree)
    found: Counter[str] = Counter()
    for node in ast.walk(tree):
        for module in _imports(node):
            found[f"import:{module}"] += 1
        if isinstance(node, ast.Constant) and isinstance(node.value, str) and id(node) not in docstrings:
            if node.value in EVENT_NAMES or _words(node.value) & AGENT_WORDS:
                found[f"str:{node.value}"] += 1
        # An import's alias names the module it imports, which `_imports` already counts.
        if isinstance(node, ast.alias) and node.name in AGENT_MODULES:
            continue
        for name in _identifiers(node):
            if _words(name) & AGENT_WORDS:
                found[f"name:{name}"] += 1
    return found


def scan() -> dict[str, dict[str, int]]:
    """Every daemon module outside `agents/` that names an agent, with its tokens."""
    result: dict[str, dict[str, int]] = {}
    for path in sorted(PACKAGE.rglob("*.py")):
        relative = path.relative_to(PACKAGE).as_posix()
        if relative.startswith("agents/"):
            continue
        if tokens := scan_source(path.read_text(encoding="utf-8")):
            result[relative] = dict(sorted(tokens.items()))
    return result


def test_no_agent_knowledge_outside_agents_beyond_the_allowlist():
    found = scan()
    problems = []
    for file in sorted(set(found) | set(ALLOWED)):
        have, allowed = found.get(file, {}), ALLOWED.get(file, {})
        for token in sorted(set(have) | set(allowed)):
            if have.get(token, 0) > allowed.get(token, 0):
                problems.append(f"{file}: {token} appears {have.get(token, 0)}x, allowed {allowed.get(token, 0)}x")
            elif have.get(token, 0) < allowed.get(token, 0):
                problems.append(f"{file}: {token} is allowed {allowed[token]}x but appears {have.get(token, 0)}x: "
                                "shrink the allowlist")
    assert not problems, "\n".join(problems)


def test_the_event_list_covers_every_event_the_captures_post():
    posted: set[str] = set()
    for posts in FIXTURES.glob("*/posts.jsonl"):
        for line in posts.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            record = json.loads(line)
            body = record.get("body", record) if isinstance(record, dict) else None
            if isinstance(body, dict):
                posted |= {name for key in ("hook_event_name", "hookEventName")
                           if isinstance(name := body.get(key), str)}
    assert posted, "no captured posts found"
    assert posted <= EVENT_NAMES, sorted(posted - EVENT_NAMES)


def test_the_scan_finds_each_kind_of_token_and_skips_docstrings():
    source = '''"""Claude's module docstring."""
from .agents.codex import CodexThreads
from .agents import agy, claude
def f(pid, api):
    """Antigravity in a docstring."""
    session.agy_state_known = "Stop"
    return "/hook/claude", "Stopped", PI_TRUST_PROMPT
'''
    assert scan_source(source) == Counter({
        "import:agents.codex": 1, "import:agents.agy": 1, "import:agents.claude": 1, "name:CodexThreads": 1,
        "name:agy_state_known": 1, "str:Stop": 1, "str:/hook/claude": 1, "name:PI_TRUST_PROMPT": 1})


ALLOWED: dict[str, dict[str, int]] = {
    'hook_client.py': {
        'str:/hook/agy': 1,
        'str:/hook/claude': 1,
        'str:/hook/codex': 1,
        'str:/hook/pi': 1,
        'str:/statusline/agy': 1,
        'str:PreToolUse': 2,
    },
    'models.py': {
        'name:AGY_TRUST_PROMPT': 3,
        'name:CLAUDE_TRUST_PROMPT': 3,
        'name:PI_TRUST_PROMPT': 2,
        'str:/hook/agy': 1,
        'str:/hook/claude': 1,
        'str:/hook/codex': 1,
        'str:/hook/pi': 1,
        'str:/statusline/agy': 1,
        'str:Antigravity CLI requires permission to read, edit, and execute files here.': 1,
        'str:This allows pi to load .pi settings and resources': 1,
        'str:agy': 2,
        'str:claude': 2,
        'str:codex': 2,
        'str:pi': 2,
    },
    'operator_mcp.py': {
        'str:PreToolUse': 2,
    },
}
