# Verified release-candidate tests / 已验证测试
2026-12-29 · Apple Silicon Mac, macOS 26.7.3, Node.js 26.0.0.
- The candidate binary is arm64, linked with deployment target macOS 14.0 and ad-hoc signed. Verified signature. Not notarized. Intel/older OS execution not verified.
- 20 signed executable offline monitor checks passed: default geometry, visibility/order/size, completion semantics, hover, manual approval scope, workload metrics, concurrent audit, recovery, handoffs, quota staleness, mirrored docking, badge theme, motion and independent privacy gating.
- Fresh isolated-home install: no account config, no provider data, no backend, no DB, no hook modifications unless requested. Existing beta install protected against overwrite. Uninstall preserves recoverable app/data and removes only exact beta hooks, leaving unrelated entries unchanged.
- Optional configuration tested with fake CLI executables: quota links, two hook schemas and explicit local metadata flags. Hook removal verified; no real login/provider action.
- Fresh offline npm ci installed 286 locked packages (including native build scripts); better-sqlite3 loaded and queried an in-memory DB. Registry and exact top-level versions checked.
- Isolated fresh DB initializes safe settings before backend starts; no pipelines; reinitialization blocked.
- Seven mocked bridge suites passed: duplicate/uncertain requests, timeout recovery, output completeness, multi-file preflight, audit race, delivery, changed file and one repair boundary, review identity and explicit verdict.
- Actual isolated AgentFlow server with newly installed npm dependencies and fake CLI paths started on port 32130. No jobs queued/running, safe settings confirmed, MCP exposed 12 tools with real read-only review_status and production_status protocol 1.2.0. Confirmed graceful shutdown/marker removal and no provider CLI/model invocation.
- Original working personal monitor and collaboration service were not modified. No model quota was used.

What is not yet verified: actual first-time provider login/permissions across different accounts or Macs, real model production/review on fresh public beta setup, Intel/older macOS execution, notarization, unattended updates, independent third-party security audit. These are public beta testing targets, not claims of completed verification.
