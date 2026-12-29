# Public beta release gate / 公开测试版发布门槛
Candidate: 1.3.0-beta.1. Application version 1.3.0; bridge protocol 1.2.0.
This folder is a **local release candidate**, not a published release. Owner has approved Apache-2.0 and publication to the separate public AgentOrb repository. Do not upload the user's live runtime, task logs, credentials, quota cache, provider binaries or local QA history.

Minimum:
- Preserve approved visual design and settings. Verify signed binary regression and an isolated fresh install/uninstall.
- Scan tracked source and ZIP manifest; no personal data, database, runtime state, hidden configuration, archive of local projects, third-party binaries or real screenshots.
- Pin npm dependencies (AgentFlow 3.0.0, MCP SDK 1.32.3 and Zod 4.6.7); third-party notices retained.
- Optional connection only, separate port; preflight must reject unsafe settings. No model invocations for offline validation.
- Document limitations and tested environments honestly. Ad-hoc, not Apple notarized; no claim of compatibility with untested Mac models or versions.
- Before inviting broader users, run an end-to-end fresh machine test of the two provider login flows and both collaboration directions with neutral artifacts and explicit authorization. Check fresh npm dependency install and failure recovery.
- Owner approved the above license and separate public repository. Keep the older private repository separate. Use a beta tag and issue templates. Prefer a clean source commit; verify old repo history and assets before making an existing private repository public. Consider a fresh repository if older history contains personal data.
