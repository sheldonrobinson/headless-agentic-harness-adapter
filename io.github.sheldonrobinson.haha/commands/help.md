---
description: "Explain the HaHa Wiggum Loop plugin, OS-specific MCP servers, Agent Skills (.agents/skills/), hooks, and Streamable HTTP setup"
---

# HaHa Wiggum Loop Plugin Help

Explain the **HaHa Wiggum Loop** plugin capabilities and OS-specific execution rules to the user:

1. **Agent Skills Location (`.agents/skills/ha-ha/`)**:
   - Conforms to the [Agent Skills Specification](https://agentskills.io/specification).
   - Installed at `<project>/.agents/skills/ha-ha/` (or `~/.agents/skills/ha-ha/`) for cross-client discovery, and bundled at `skills/ha-ha/` for Agent Plugins v1.0.0 discovery.

2. **OS-Specific MCP Servers (`mcp.json`)**:
   - **Linux / macOS (Bash):** `ha-ha` (`./bin/script-runner.sh ha-ha --stdio`)
   - **Windows (PowerShell 7+):** `ha-ha-pwsh` (`pwsh -File ${PLUGIN_ROOT}/bin/script-runner.ps1 ha-ha --stdio`)
   - **Windows (Windows PowerShell 5.1):** `ha-ha-powershell` (`powershell.exe -File ${PLUGIN_ROOT}/bin/script-runner.ps1 ha-ha --stdio`)
   - **Streamable HTTP (Cross-Platform):** `ha-ha-http` (`http://127.0.0.1:8080/mcp`)

3. **Starting the `streamable-http` Service**:
   - **Linux / macOS (Bash):**
     `./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080`
     *(or `.agents/skills/ha-ha/scripts/start-http-server.sh start --host 127.0.0.1 --port 8080`)*
   - **Windows (PowerShell):**
     `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server start --host 127.0.0.1 --port 8080`
     *(or `pwsh -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\ha-ha\scripts\start-http-server.ps1 start --host 127.0.0.1 --port 8080`)*

4. **Running the Loop**:
   - **MCP Tools:** `ha_ha_initialize`, `ha_ha_get_task`, `ha_ha_submit_work`, `ha_ha_get_work`, `ha_ha_submit_review`, `ha_ha_get_feedback`, and `ha_ha_run`.
   - **CLI Mode:**
     - Linux/macOS: `./bin/script-runner.sh ha-ha "<task>" --profile nvidia/goose/nvidia|pro`
     - Windows: `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 ha-ha "<task>" --profile nvidia/goose/nvidia|pro`
   - **In-Session Stop Hook Mode (`.agents/HaHa-loop.local.md`):**
     - Linux/macOS: `./bin/script-runner.sh setup-HaHa-loop "<task>" --max-iterations 20 --completion-promise "DONE"`
     - Windows: `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 setup-HaHa-loop "<task>" --max-iterations 20 --completion-promise "DONE"`

