# Roadmap / 后续适配
## Current verified scope: GPT/Codex + Antigravity
AgentOrb is a desktop companion with optional AgentFlow orchestration. Original 1.3.0 production use verified the two directions with existing accounts; the isolated beta verified package and interface behavior using synthetic fixtures and no live paid model calls. Claude is not yet supported by AgentOrb Monitor.

## Claude (planned, not a promise of current support)
Acceptance gates before displaying Claude as a connected agent:
1. Official supported client/CLI and eligible signed-in account. Never borrow another account, bypass region eligibility, or require access to credential files.
2. Read-only account quota/reset data verified against the actual provider. Unknown if unavailable; no inferred percentage.
3. Capture local lifecycle evidence (working/waiting/completed/failed), distinguish native tool approval from AgentFlow approval; verify fresh read-state and disconnect/reconnect. No fake activity based on an open window.
4. Single-, dual-, and three-agent layout and free ordering; independent work never shows a collaboration link.
5. With explicit user authorization, test a neutral two-way review/production handoff with Claude, exact artifact delivery, duplicate/timeout recovery, one repair and final audit. Provider selection explicit, no automatic failover. Confirm actual entitlement, usage and error reporting.
6. Repeat offline regressions and real pointer/keyboard interaction tests on a clean Mac. No Claude support announcement until gates pass.
