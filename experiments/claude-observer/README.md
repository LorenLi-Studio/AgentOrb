# Claude observer experiment (not supported by the app yet)
[简体中文](README.zh-CN.md) · [Official hooks](https://code.claude.com/docs/en/hooks) · [Status line](https://code.claude.com/docs/en/statusline) · [Legal/compliance](https://code.claude.com/docs/en/legal-and-compliance)

Local observer only, opt-in and currently synthetic-tested. No network, credential access, transcript reads, tool permission decisions or model dispatch. No Claude subscription requests are routed. The free Claude chat plan does not establish Claude Code entitlement. No automatic changes to a user's Claude config. The main beta's installer does not install this experiment.

The 22 offline tests pass. Use `python3 test_claude_observer.py` in this directory. The example settings are **not automatically applied**; inspect and merge only with explicit consent and a supported Claude Code version. Do not replace an existing statusLine. Any missing or stale quota is unknown. The five-hour/seven-day values are from the latest reported session, not inferred account usage. Native approval signals do not authorize any action. A Stop signal only means the response ended and may be followed by another hook continuing; no final verified green mark. An independent Claude observer never triggers collaboration links.

Real first-use entitlement, actual hook timing, concurrent native approval, quota parity and different OS versions remain to be tested. If you already use Claude Code in an officially supported setup, you may report a redacted result in GitHub Issues. Do not post account details, credentials, prompts, transcripts or private paths.

![Synthetic visual preview](simulated-states.png)

The simulation shows a possible future three-orb layout; it is not an actual connected third orb or a replacement for the installed two-agent beta.
