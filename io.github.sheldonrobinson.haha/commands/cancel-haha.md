---
description: "Cancel active HaHa Wiggum loop, reset MCP session, or stop Streamable HTTP service"
---

# Cancel HaHa Loop

To cancel the active HaHa Wiggum loop based on the current operating system:

1. **In-Session Stop-Hook Loop (`.agents/HaHa-loop.local.md`):**
   - **Linux / macOS (Bash):** Check `test -f .agents/HaHa-loop.local.md`, read `iteration:`, and run `rm -f .agents/HaHa-loop.local.md`.
   - **Windows (PowerShell):** Check `Test-Path .agents/HaHa-loop.local.md`, read `iteration:`, and run `Remove-Item -Force .agents/HaHa-loop.local.md -ErrorAction SilentlyContinue`.
2. **MCP Session State:**
   - If an MCP HaHa Loop session is active (`ha-ha` / `ha-ha-sh` on Linux/macOS or `ha-ha-pwsh` / `ha-ha-powershell` on Windows), call the `ha_ha_reset` tool (with `sessionId`) to clean up session state.
3. **Streamable HTTP Service (Optional):**
   - **Linux / macOS:** `./bin/script-runner.sh start-http-server stop`
   - **Windows:** `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server stop`

