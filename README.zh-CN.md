# AgentOrb Monitor · 1.3.0 公开测试版

这是一个 macOS 的轻量桌面浮球。优先展示 GPT/Codex 与 Google Antigravity 的真实可读状态、额度和协作交接，不需要反复切换应用。独立社区项目，与 OpenAI、Google 无隶属关系。**可选协作引擎由 Harun Yardimci 及其贡献者的 [AgentFlow](https://github.com/harun-yardimci/agentflow) 提供。** AgentOrb 提供 macOS 浮球、额度／状态连接、交互及有边界的双向 MCP 交接适配，并不宣称拥有 AgentFlow 底层编排引擎的原创权。

## 支持范围

- GPT/Codex：本地可读状态和额度，云端 Work 按主动报告；协作方向已实测。
- Antigravity：本地状态和官方 CLI 可用时支持，协作方向已实测。
- Claude：本地观察器为独立实验，暂无真实账号验证，不列为安装版已支持。见 [实验说明](experiments/claude-observer/README.zh-CN.md) 与 [后续计划](ROADMAP.md)。

## 功能
- 液态星云动效、紧凑悬停面板、左右停靠、跟随系统深浅模式的角标、自适应额度弧。
- 右键浮球「浮球设置」或悬停面板齿轮统一调整显示 Agent、排序、尺寸、位置和外观。隐藏仅影响显示。
- 蓝勾：执行结束；紫色：阶段完成等待验收；橙色：需要返修；绿勾：明确的最终验收通过。
- 当前任务和额度优先，历史统计默认折叠。
- 可选 AgentFlow 协作模式，支持双向制作、审核、一次返修及复核。不会自动切换模型。

## 安装
1. 下载[macOS Apple Silicon 安装包](downloads/AgentOrb-Monitor-1.3.0-beta.1-macOS-arm64.zip)并解压，先阅读隐私与限制说明。推荐 Apple Silicon Mac；构建目标 macOS 14 及更新，但目前只有 Apple Silicon macOS 26.7.3 实测。若没有 Python/Swift，请通过苹果官方命令行工具安装（`xcode-select --install`）。Intel 需要本机编译，尚未实测。
2. 运行 `install.command`（或终端 `bash install.command`）。校验签名后安装到用户 Applications，默认独立模式，不登陆、不添加 Hook、不调用 AI、不安装 AgentFlow。架构不匹配时本机编译。候选程序仅本机临时签名，未经过 Apple 公证；如果系统不信任，建议先检查源码并本地编译，不要关闭安全防护。
3. 运行 `configure.command`，按实际需要选择官方 CLI、是否添加状态 Hook、是否允许读取 Antigravity 本机有限状态字段、是否扫描自愿报告的 Codex Work 标记。没有连接的额度/状态显示未知。
4. 默认路径：`~/Applications/AgentOrb Monitor.app` 与 `~/Applications/AgentOrb-runtime`。不会覆盖原先的 AgentFlow 安装。

## 可选协作
登录官方 Codex 与 Antigravity CLI；安装 Node.js 20.19+（20.x）或 22.12+；运行 `start-collaboration.command`，明确同意后从 npm 安装锁定依赖并启动独立的 AgentFlow 服务。仅监听本机 32130，启用前检查权限控制，禁止跨供应商自动切换。终端保持打开，Ctrl-C 停止。重启旧数据库可能恢复未完成任务，启动时会询问。设置本身不会派发模型任务。MCP 连接步骤见 [协作说明](docs/COLLABORATION.md)。

## 卸载
先右键退出浮球，再 Ctrl-C 停止可选协作服务，运行 `uninstall.command`。只删除本版本添加的精确 Hook 条目并备份配置，将本版本应用与数据移动到带日期的恢复目录，不动其他应用和原工作文件。手动注册过 MCP 的话，在客户端中手动移除相应注册。

## 已知限制及反馈
GPT 云端 Work 并非所有会话均可全局读取；未报告不代表未工作。额度查询由官方 CLI 当前能力决定；Antigravity 本地状态依赖当前数据库结构，有可能随客户端升级失效。仅支持已经验证的两种 Agent，Claude 等未接入。审批和文件交付需要用户明确授权，不能绕过系统或模型权限。欢迎在 [GitHub Issues](https://github.com/LorenLi-Studio/AgentOrb/issues) 反馈，尤其欢迎已有 Claude Code 合规账号的测试结果。提交 Issue 时不要附带含真实客户文件、账号、密码、额度凭据、任务细节或个人路径的内容。

参见 [隐私](docs/PRIVACY.md)、[已知限制](docs/LIMITATIONS.md)、[发布门槛](docs/RELEASE-GATE.md)。本项目采用 Apache-2.0 开源许可证。第三方许可与致谢见 THIRD_PARTY_NOTICES.md。
