# Known limitations / 已知限制
- Beta; not Apple-notarized or independently security audited. Build target and actual test OS differ. Actual Apple Silicon verification only; Intel, other OS releases and multi-account configurations require testing.
- Cloud GPT Work states are explicit-report-only when local hooks cannot see them. Unknown or stale status is not idle. Not a universal ChatGPT monitor.
- Provider's quota windows/CLI contracts and local Antigravity SQLite schema may change. Missing data displays unknown; no unsupported quota arithmetic. Provider model IDs may be unavailable on other accounts.
- Claude/Doubao are not hooked up. Two agents are intentionally supported in this version.
- Optional collaboration requires Node, account-authorized official CLIs, npm dependency downloads and MCP registration. No redistribution of the provider binaries; no bundled account. Set up provider-native approval separately.
- The beta installer must not overwrite an existing beta; intentional recovery-first uninstall before upgrade. No automatic updater, no launch-at-login by default.
- Existing production collaboration was verified before the isolated packaging step; this beta's new clean-machine dependencies and provider login/CLI behavior require fresh participant testing. No claim that automatic collaboration is fully verified for every Mac.
