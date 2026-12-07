"""Each agent's own knowledge, in one module per agent: `claude`, `codex`, `pi` and `agy` each hold that agent's adapter
(`adapter.Adapter`), which turns its hook posts, files and screens into AiTerm events. This package lists the adapters,
builds the service's (`build_adapters`) and routes the hook server's posts to their agent's parser."""
from __future__ import annotations

from collections.abc import Mapping
from typing import Any

from ..events import HookParser, ReportedUsageParser, StatusLineParser, UsageParser
from ..models import HARNESSES, AgentKind
from .adapter import Adapter, AdapterContext, Adapters, McpHook
from .agy import AgyAdapter
from .claude import ClaudeAdapter
from .codex import CodexAdapter
from .pi import PiAdapter

# One adapter per harness, in `models.HARNESSES` order. A harness in HARNESSES without its adapter here fails at import.
_TYPE: dict[AgentKind, type[Adapter]] = {t.harness.agent: t for t in (ClaudeAdapter, CodexAdapter, AgyAdapter, PiAdapter)}
ADAPTER_TYPES: tuple[type[Adapter], ...] = tuple(_TYPE[h.agent] for h in HARNESSES)


def adapter_type(agent: AgentKind) -> type[Adapter]:
    """The agent's adapter class; the base adapter, which knows nothing, for a tab that runs no agent."""
    return _TYPE.get(agent, Adapter)


def build_adapters(context: AdapterContext, options: Mapping[AgentKind, Mapping[str, Any]] | None = None) -> Adapters:
    """The service's adapters, each built with `context` and its own `options` (keyword arguments of its class)."""
    options = options or {}
    return Adapters(tuple(t(context, **options.get(t.harness.agent, {})) for t in ADAPTER_TYPES), Adapter(context))


# The agent hook routes, each with the parser for its agent's payload.
HOOK_PARSERS: dict[str, HookParser] = {t.harness.hook_route: t.parse_hook for t in ADAPTER_TYPES}
# Each status-line shim's route, with the agent it reports on and the parser for its payload.
STATUSLINE_PARSERS: dict[str, tuple[AgentKind, StatusLineParser]] = {
    t.harness.statusline_route: (t.harness.agent, t.parse_statusline)
    for t in ADAPTER_TYPES if t.harness.statusline_route}
# Account usage a hook post carries, by route: PI's extension relays the rate limits its providers
# receive. Each parser returns the vendor whose footer the post fills, and its usage.
USAGE_PARSERS: dict[str, UsageParser] = {
    t.harness.hook_route: t.parse_usage for t in ADAPTER_TYPES if t.parse_usage is not Adapter.parse_usage}
# Account usage a task's own process reports (`helper.reportUsage`), by vendor: what a headless CLI prints, which
# draws no status line -- Claude's stream-json `rate_limit_event`, `agy usage --json`. Codex needs none: `codex exec`
# writes its rate limits into the rollouts the tick reads.
REPORTED_USAGE_PARSERS: dict[str, ReportedUsageParser] = {
    t.harness.agent: t.parse_reported_usage for t in ADAPTER_TYPES
    if t.parse_reported_usage is not Adapter.parse_reported_usage}
# The tab variables the adapters keep their state in, in `ADAPTER_TYPES` order: the bridge reads them with every snapshot.
TAB_VARIABLES: tuple[str, ...] = tuple(v for t in ADAPTER_TYPES for v in t.tab_variables)
# The hooks delivered as MCP tool calls, by tool name.
MCP_HOOKS: dict[str, McpHook] = {h.name: h for t in ADAPTER_TYPES for h in t.mcp_hooks}
