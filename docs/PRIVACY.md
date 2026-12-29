# Privacy & security / 隐私与安全

**Default installation:** no model call, no account or credential collection, no provider hook installation, no automatic access to conversation databases, no discovery of Work folders, no remote service or backend poll. It stores local display preferences only.

**Explicit opt-in integrations:**
- Quota: invokes only the chosen official installed agy usage and Codex app-server rateLimits/read commands. The individual subscriptions stay signed in by the provider. The app displays/cache only quota and reset metadata; never copies provider auth files.
- Hooks: local metadata (hashed session identifier, provider, state and timestamp); no prompt/transcript/tool output. Hooks are optional and can be removed; code never changes approval behavior.
- Antigravity native status: optional read-only SQLite queries to limited state, timestamp, ID, step count/type/status columns in the two known local database roots under ~/.gemini. No prompts, tool output or credentials read. Schema changes fail closed/unknown.
- Work marker discovery: optional, scans only local Documents/Codex date/project folder names and explicit .agentflow-work-status marker JSON. Never reads project documents. Cloud Work is report-only.
- Collaboration: optional private local AgentFlow service, isolated database at 127.0.0.1:32130. The service may store authorized task prompts/results and file copies, and chosen providers process authorized content under their terms. Local loopback is not a security boundary against other local processes. Do not expose this port or use it on untrusted multi-user devices. Review requests may be transmitted to a chosen model only with explicit content/provider approval. No auto-approval of provider permission cards, no paid API keys or cross-provider failover.
- App and bridge use fixed local filesystem scope, no analytics/telemetry integration in AgentOrb source. AgentFlow and official provider CLIs have their own network behavior; do not confuse local app behavior with provider data handling.
- Runtime stays in separate user-owned directory. Uninstall preserves recoverable data, including task history; review before sharing or deleting. Never upload the runtime directory, provider config, logs, raw task artifacts or cache.
