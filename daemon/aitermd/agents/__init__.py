"""Each agent's own knowledge, in one module per agent: `claude`, `codex`, `pi`, and `agy` each hold
that agent's adapter (`adapter.Adapter`), `harnesses` holds the declarative `HARNESSES` table, and
`registry` builds the service's adapters and route tables.

Kept free of eager imports so leaf consumers (`usage`, `screens`, `sessions`, `process_agents`) can
import `agents.harnesses` without pulling in adapter modules.
"""
