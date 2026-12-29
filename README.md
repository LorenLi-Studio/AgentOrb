# AgentOrb Monitor
**1.3.0 Public Beta** · macOS · local-first · two-agent status & quota monitor

An unobtrusive desktop companion for GPT/Codex and Google Antigravity. **Built with optional collaboration powered by [AgentFlow](https://github.com/harun-yardimci/agentflow), created by Harun Yardimci and contributors.** AgentOrb adds a local macOS floating monitor, quota/status integrations, approval and display interactions, and a bounded MCP handoff adapter. It does not claim authorship of AgentFlow's orchestration engine. See actual reported activity, subscription quota windows, collaboration handoffs and approval state without constantly switching apps. This is an independent community project; not affiliated with OpenAI or Google.

[简体中文](README.zh-CN.md) · [Privacy & Security](docs/PRIVACY.md) · [Known limitations](docs/LIMITATIONS.md) · [Release checklist](docs/RELEASE-GATE.md)

## Supported agents

| Agent | Local monitor / quota | Collaboration |
| --- | --- | --- |
| GPT / Codex | Supported with available local evidence; cloud Work report-only | Tested |
| Google Antigravity | Supported when local status and official CLI are available | Tested |
| Claude | Not integrated or verified | Not supported yet |

Claude is an experimental local observer only: see [experiment](experiments/claude-observer/README.md) and [roadmap](ROADMAP.md). The installed beta does not yet include Claude.

## Features
- Liquid nebula orbs with compact hover cards, theme-aware badges, left/right docking and adaptive quota arcs.
- Unified settings: right-click the orb → Settings, or the gear in the hover card. Hide an agent without stopping tasks, change order, size or display side.
- Blue check: an execution ended; purple: stage finished and awaiting acceptance; orange: repair required; green: explicit final acceptance, not merely a successful process exit.
- Optional local AgentFlow collaboration, two-direction production/review/conditional repair via MCP. Exactly one bounded repair; no automatic provider switching.
- Current task and quota first; historical statistics collapsed by default.

## Install and try the independent monitor
1. Download [the macOS Apple Silicon beta ZIP](downloads/AgentOrb-Monitor-1.3.0-beta.1-macOS-arm64.zip), extract it, and inspect included source and notices. On macOS, install Apple Command Line Tools if Python/Swift is unavailable (`xcode-select --install`). Intended build target macOS 14+; actually tested on Apple Silicon macOS 26.7.3 only. Intel requires a local rebuild and is not yet verified.
2. Open `install.command` in Terminal (or run `bash install.command`). It verifies the local app signature, builds from source if the bundled architecture does not match, installs only in your user Applications folder and starts the orb. No sudo, account login, hook changes or model calls. The binary is ad-hoc signed, **not notarized**; inspect/build from source if your system does not trust it. Do not disable system protection.
3. Open `configure.command` for optional integrations. You choose existing official logged-in CLI paths and whether to enable status hooks, Antigravity read-only local status queries and Codex Work marker discovery. Missing permission/login = unknown, not a fabricated status.

Install paths: `~/Applications/AgentOrb Monitor.app` and `~/Applications/AgentOrb-runtime`. The beta is separate from a previous AgentFlow installation. To rebuild: `bash build.command`. No existing app or runtime is overwritten.

## Optional collaboration
- Use the official Codex and Antigravity CLIs and sign in yourself using an eligible account. Select both executable paths with `configure.command`.
- Install supported Node.js (20.19+ in 20.x, or 22.12+). Run `start-collaboration.command`; it asks before installing the pinned npm dependencies and starting the separate AgentFlow process. First start initializes a fresh local database and verifies CLI mode, permission checks enabled, failover and replanning disabled. Server listens only on `127.0.0.1:32130`. Keep its Terminal open; Ctrl-C stops it. Restart may resume prior beta jobs: confirm first. No model is invoked by setup itself.
- Read [MCP connection and workflow](docs/COLLABORATION.md). The model tools and supported identifiers are version-specific. Do not silently change providers/models or send customer files without scope and permission.
- The app operates without AgentFlow. If collaboration is disabled, no backend polling or approval requests are sent.

## Uninstall
Quit the orb using its right-click menu, stop optional collaboration with Ctrl-C, then run `uninstall.command`. It removes only the beta's exact hook entries (backing up configuration) and moves the beta app and runtime to a dated recoverable folder under your Applications directory. User tasks and other installations are not deleted. If you manually registered the MCP, remove that registration in the client as well; the app doesn't alter your MCP trust settings.

## Testing / Feedback

Report issues and suggestions in [GitHub Issues](https://github.com/LorenLi-Studio/AgentOrb/issues). Claude real-account testing feedback is especially welcome; do not share private data.
Run the offline regression script from a development checkout after building and installing the pinned dev dependencies. Never share prompts, account details, task IDs, working directory paths, quota credentials, client documents or private screenshots in Issues. Report the macOS version, processor, app version, agent version and a redacted description. No guarantee that all cloud Work activity is observable.

Licensed under [Apache-2.0](LICENSE). Third-party notices are in THIRD_PARTY_NOTICES.md.
