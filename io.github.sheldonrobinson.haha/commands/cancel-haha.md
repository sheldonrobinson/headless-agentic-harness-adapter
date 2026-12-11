---
description: "Cancel active Headless Agentic Harness Adapter, reset MCP session, or stop Streamable HTTP service"
---

# Cancel Headless Agentic Harness Adapter

To cancel the active Headless Agentic Harness Adapter based on the current operating system:

1. **In-Session Stop-Hook Loop (`.agents/haha-loop.local.md`):**
   - **Linux / macOS (Bash):** Check `test -f .agents/haha-loop.local.md`, read `iteration:`, and run `rm -f .agents/haha-loop.local.md`.
   - **Windows (PowerShell):** Check `Test-Path .agents/haha-loop.local.md`, read `iteration:`, and run `Remove-Item -Force .agents/haha-loop.local.md -ErrorAction SilentlyContinue`.
2. **MCP Session State:**
   - If an MCP Headless Agentic Harness Adapter session is active (`Haha` / `Haha-sh` on Linux/macOS or `Haha-pwsh` / `Haha-powershell` on Windows), call the `Haha_reset` tool (with `sessionId`) to clean up session state.
3. **Streamable HTTP Service (Optional):**
   - **Linux / macOS:** `./bin/script-runner.sh start-http-server stop`
   - **Windows:** `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server stop`

