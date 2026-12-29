# Collaboration · bridge protocol 1.2.0

Before starting, select your own signed-in official CLI paths and explicitly start the beta backend as described in README. The beta does not grant unattended tool permissions, register itself in MCP clients, or auto-submit jobs. The MCP bridge is a local subprocess using Node, with fixed loopback service and dedicated staging. Available model IDs pinned to the previously tested models: antigravity:gemini-4-neon, codex:gpt-6.3-astra. Availability may vary by subscription or client. If missing, stop rather than substituting another provider/paid key.

Use absolute paths in your client's documented MCP configuration. Example (replace the absolute Node and runtime paths for your actual Mac):

```json
{
  "mcpServers": {
    "agentorb-beta": {
      "command": "/opt/homebrew/bin/node",
      "args": ["/Users/YOUR_USERNAME/Applications/AgentOrb-runtime/review-mcp.mjs"]
    }
  }
}
```

For Codex versions supporting the standard CLI configuration, use its documented MCP command (example): `codex mcp add agentorb-beta -- /absolute/path/to/node "$HOME/Applications/AgentOrb-runtime/review-mcp.mjs"`. For Antigravity, configure a stdio MCP server in the client and review its tool permissions. Do not enable global trust/skip approvals automatically. Reopen the client or reconnect after installation.

**Before invoking a model:** match protocol 1.2.0 via review_status or production_status; choose the other provider with the user, use a unique request ID (reuse it for recovery), dedicated inbox, explicit file names and user approval. Preflight returns readiness, not a guarantee of login or quota. Confirm the exact scope and content. Wait for the same task ID; never resubmit on ambiguous timeout. Stage only copies of necessary authorized files. Use submit_production / get_production for production, submit_review / get_review for narrow independent review. Keep review independent, one repair at most, explicit PASS before final verified green badge. Record the real audit verdict; never fabricate status. Use dedicated local export tools for authorized output names. No raw private footage in review submission. The app can only approve a known AgentFlow manual approval after exact scope confirmation; native provider permissions are handled in the originating application.

A typical prompt: “Use AgentOrb collaboration only if needed. Choose a bounded task for the other provider with my approval. Read status and preflight first; retain the same request ID. Inspect the returned artifact; request at most one focused repair and verify the final result. Do not send files, override permissions, switch providers, or consume extra paid API credit without my approval.”

If collaboration cannot start, independent monitor mode remains available. Existing beta tasks may resume when the service restarts; wait for idle before maintenance. For troubleshooting, show state only, not private content.
