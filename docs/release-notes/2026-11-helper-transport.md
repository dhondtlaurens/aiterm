# Agent integration upgrade

Agent hooks and the Operator now use a helper endpoint private to your macOS account. Clients
check that private endpoint before sending telemetry, prompt content or an Operator credential.

After updating, open **Settings › Agents** and choose **Repair** for integrations marked out of
date. Reload their configuration or restart/resume those agent sessions so the new hooks and MCP
configuration become active. AiTerm reports outstanding repairs at launch and keeps your foreign
settings, backups and ongoing work. It does not silently restart sessions. A running client that
cached the previous configuration needs that reload even after its configuration file is repaired.
Close and reopen the Operator chat window once to activate its new MCP and gate configuration.

This upgrade requires a major release under the project's release policy because existing
integrations require action. Workspace state and saved conversations keep their current format.
