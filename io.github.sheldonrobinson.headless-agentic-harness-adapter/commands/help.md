---
description: "Explain the Headless Agentic Harness Adapter plugin, OS-specific MCP servers, Agent Skills (.agents/skills/), hooks, and Streamable HTTP setup"
---

# Headless Agentic Harness Adapter Plugin Help

Explain the **Headless Agentic Harness Adapter** plugin capabilities and OS-specific execution rules to the user:

1. **Agent Skills Location (`.agents/skills/headless-agentic-harness-adapter/`)**:
   - Conforms to the [Agent Skills Specification](https://agentskills.io/specification).
   - Installed at `<project>/.agents/skills/headless-agentic-harness-adapter/` (or `~/.agents/skills/headless-agentic-harness-adapter/`) for cross-client discovery, and bundled at `skills/headless-agentic-harness-adapter/` for Agent Plugins v1.0.0 discovery.

2. **OS-Specific MCP Servers (`mcp.json`)**:
   - **Linux / macOS (Bash):** `Haha` (`./bin/script-runner.sh haha --stdio`)
   - **Windows (PowerShell 7+):** `Haha-pwsh` (`pwsh -File ${PLUGIN_ROOT}/bin/script-runner.ps1 haha --stdio`)
   - **Windows (Windows PowerShell 5.1):** `Haha-powershell` (`powershell.exe -File ${PLUGIN_ROOT}/bin/script-runner.ps1 haha --stdio`)
   - **Streamable HTTP (Cross-Platform):** `Haha-http` (`http://127.0.0.1:8080/mcp`)

3. **Starting the `streamable-http` Service**:
   - **Linux / macOS (Bash):**
     `./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080`
     *(or `.agents/skills/headless-agentic-harness-adapter/scripts/start-http-server.sh start --host 127.0.0.1 --port 8080`)*
   - **Windows (PowerShell):**
     `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server start --host 127.0.0.1 --port 8080`
     *(or `pwsh -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\headless-agentic-harness-adapter\scripts\start-http-server.ps1 start --host 127.0.0.1 --port 8080`)*

4. **Running the Loop**:
   - **MCP Tools:** `Haha_initialize`, `Haha_get_task`, `Haha_submit_work`, `Haha_get_work`, `Haha_submit_review`, `Haha_get_feedback`, and `Haha_run`.
   - **CLI Mode:**
     - Linux/macOS: `./bin/script-runner.sh haha "<task>" --profile 'nvidia/goose/nvidia|pro'`
     - Windows: `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 haha "<task>" --profile 'nvidia/goose/nvidia|pro'`
   - **In-Session Stop Hook Mode (`.agents/haha-loop.local.md`):**
     - Linux/macOS: `./bin/script-runner.sh setup-haha "<task>" --max-iterations 20 --completion-promise "DONE"`
     - Windows: `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 setup-haha "<task>" --max-iterations 20 --completion-promise "DONE"`

