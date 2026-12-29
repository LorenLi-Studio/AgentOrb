# AgentOrb Claude 观察器实验（未安装、未正式发布）
## 接入方案
本版本与当前 AgentOrb 1.3.0、Public Beta 候选分离。只观察用户主动运行的官方 Claude Code，不运行 Claude、不调用 API，不读取 OAuth token、Keychain、会话 transcript、聊天内容，不自动安装或修改 ~/.claude/settings.json。没有真实账户数据，没有接入 AgentFlow 的 Claude 任务派发。

官方参考：
- [Claude Code Hooks](https://code.claude.com/docs/en/hooks)：UserPromptSubmit/PreToolUse、PermissionRequest、PostToolUse/PostToolBatch、Stop、StopFailure、Interrupt、SessionEnd、Notification 等。部分新版事件仅在对应 CLI 版本存在。
- [Claude Code statusline](https://code.claude.com/docs/en/statusline)：通过自定义 statusline 接收官方 JSON；订阅窗口数据仅在符合条件且首次 API 回应后出现，两个窗口可分别缺失。
- [官方接入合规](https://code.claude.com/docs/en/legal-and-compliance)：第三方不得代用户转发订阅凭证，执行集成需另行确认合规接口；本观察器不接管认证。

## 实现
1. claude_observer.py：官方回调只提取事件类型、哈希会话 ID、时间、状态、额度及重置时间。Hook 永远不输出权限批准、拒绝、重试或上下文。没有网络请求。
2. 额度：使用官方 statusline 上报的五小时和七天已用百分比换算剩余值。0 是有效值；字段缺失、错误、超过重置时间或过期即未知。只展示最近一个上报会话，不将多个会话的数值拼接，不从 token 或消费金额推断额度。重复相同数据不无限刷新缓存年龄。
3. 状态：记录工作、等待确认信号、执行结束信号、API 失败、取消、额度受限、登录异常、未知。PermissionRequest 没有 tool_use_id，不能证明某个并行审批仍在等，个别工具结束后先显示未知，直到明确批次/终止事件。Stop 是响应完成信号，其他 Hook 仍可能要求继续，绝不能表示验收通过；下一真实事件可覆盖。子 Agent 结束不等于主 Agent 结束；晚到的工具事件不能复活已中断回合。超过时限未收到新证据显示未知。
4. 数据接口：运行 python3 claude_observer.py snapshot 返回最少的脱敏 JSON，供浮球读取。Claude 一律没有协作连线、无绿色最终验收，且不做自动派发。原版 GPT/Antigravity 状态机不动。
5. ClaudeObserverSnapshot.swift：实验用 Swift 数据解码结构；三球模拟预览在 simulated-states.png。原生渲染测试独立于公开版应用，未内置 Claude。
6. claude-settings.example.json：未来用户授权后参考的配置片段，路径必须替换、与已有 hooks 合并，不覆盖已配置的 statusLine。真实接入前必须确认实际 CLI 版本/账号可用且用户同意。当前未写入任何 Claude 配置。

## 验收
- 22 项 Python 回放测试通过；无真实账户、网络、模型或费用。
- Swift 原生编译通过，准确读取状态、额度、未知及蓝色执行完成语义，渲染五状态模拟预览，不存在 Claude 协作连线。已人工查看预览。
- 真实 Claude Code 登录、Hook 触发时序、statusline 额度一致性、特殊审批和多端状态仍须由使用已有合规访问的用户实测。
- Claude 自动执行/双向协作另外验证官方许可及官方 API/客户自己授权的执行模式。不用免费的 Claude 网页额度进行自动转发或替代 CLI。

公开 Beta 的可运行应用仍只支持 GPT/Codex 与 Antigravity；Claude 观察器作为独立实验源码，不会被安装脚本启用。
