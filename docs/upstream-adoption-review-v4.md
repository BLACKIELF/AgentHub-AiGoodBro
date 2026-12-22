# AiGoodBro 4.0.0 上游采纳审查

2026-12-22 · 1222v1 · macOS arm64 · 3.1.7 (176) → 4.0.0 (180)

## Token Monitor

保留 [v0.68.0](https://github.com/Javis603/token-monitor/tree/5d2db368d8313415763860d594de00e46a663418) 的 Electron/Node 契约、TokScale 1027v1 及原有至 v0.87.0 的选择性回移。2026-12-22 经 AnySearch、GitHub Releases API 和远端标签核对，最新正式发布为 [v0.111.0](https://github.com/Javis603/token-monitor/releases/tag/v0.111.0)，标签对象 `fa0f2bddb6868a851c9253dd02ef29e564a8e8f6`，提交 `b260a6546c6abc75343c4a231e85f17b01216620`，发布日期为 12 月 21 日。本次只回移下列兼容改动。

- [#1074](https://github.com/Javis603/token-monitor/pull/1074)（`e61ef14d9dd0daa521c94f744299b62935981bd7`）按实返模型区分 Gemini 与 Gemini 4 Argon，旧接口合并同池读数时优先采用有限值。未返回的池不生成。
- [#1613](https://github.com/Javis603/token-monitor/pull/1613)（`0afcf6fe7a4c2caad70bbdb0ac3381438721ad60`）仅采纳分组名称归一化、长标签稳定缩写及五小时和周窗口成对排序。保留旧模型接口与本地身份隔离。禁用或无读数时维持未知，独立保留真实重置时间。
- 本地修复将单次 RPC 响应限制在 8 MiB，超限中止，断流或无效 JSON 返回不含原始正文的错误。
- 跳过 [#2193](https://github.com/Javis603/token-monitor/pull/2193) 的 Electron 展示推断，周额度耗尽时仍区分不可用的五小时窗口与实测零值。未引入新的登录、进程凭据发现、远程 Hub、替代扫描器和全量 Electron 界面，以保留现有许可边界与定制。
- 与 [v0.111.0 许可证](https://github.com/Javis603/token-monitor/blob/b260a6546c6abc75343c4a231e85f17b01216620/LICENSE) 逐字节一致，保留 MIT 原文，SHA-256 为 `250136de456c31d659e54c1804c43a27dadad175336b67226e9509d6310f923c`。同步刷新引擎 SOURCE.json、provenance.json、Hub 身份和 Worker 生成副本，依赖锁、两处禁止 OAuth 实现及能力开关均未改动。
- 独立验证通过。arm64 生产冻结清单 1,195 项一致，Hub 源身份和 Worker 16 个模块一致。隔离 HOME 和临时目录下运行 Node 测试 `tests/shared/{limits,antigravityProbe,antigravityOAuth}.test.js` 与 `tests/electron/antigravityOAuthLogin.test.js` 共 148 项通过，无失败或跳过。仅用合成数据与本地回环，没有真实登录或额度调用。

## AntigravityProxy / CLIProxyAPI

- 复核基线为 [v8.0.38](https://github.com/router-for-me/CLIProxyAPI/tree/v8.0.38)（`0db19025571684b198a2ef508f99b41c717337e8`）。2026-12-22 通过 AnySearch 和 GitHub 复核 [v8.1.35](https://github.com/router-for-me/CLIProxyAPI/releases/tag/v8.1.35)（`fb3ba1e15de80ffc2465c635ce82f8e4fe70fe0d`）。[两版比较](https://github.com/router-for-me/CLIProxyAPI/compare/v8.0.38...v8.1.35) 相差 1,235 个提交。
- 采纳 [251c401](https://github.com/router-for-me/CLIProxyAPI/commit/251c401d951a18cd7d91f216ca08301cacb63126) 的结构化 429 冷却字段处理，按 v8.0.38 的 gjson 接口移植。优先读取有效的 `RetryInfo.retryDelay` 与 `ErrorInfo.metadata.quotaResetDelay`，缺失或无效时兼容 `retry_delay` 与 `quota_reset_delay`。保留显式零值，拒绝负时长与非字符串。新旧字段都缺失时沿用原来的回退。保留三个已锁定的 Claude 截断补丁。
- 修复本地并发问题。限流期间迟到的短时 429、503、成功响应或目录刷新不能缩短冷却或清除限流提示。迟到成功不能掩盖重新授权状态。真实用户的凭据、调度和已输出响应不会被这些测试修改或重放。
- 继续锁定旧 SDK。v8.1.35 发行更新还涉及 WebSocket、会话、请求归属和日志路径。当前组件仅嵌入执行器与转换器，未引入上游服务、凭据存储、请求日志、跨账号故障重试或付费回退。新 SDK 的 ojson、HTTP 头与截断响应扫描等整套逻辑不在这次兼容补丁范围。独立的 LocalProxy 仍固定 v8.0.58。
- 更新 `SOURCE.json`、补丁清单、允许列表和原文件、补丁、结果 SHA-256。清单 SHA-256 为 `91a42eea49566e7bbb4701963fe55757796238b954974a7a76361c74366551ff`。对照 Go 校验过的基线与最新提交发现 MIT 许可证均与现有 `LICENSE.CLIProxyAPI` 逐字节一致，SHA-256 为 `879792e89cf1bdd6a8d446033ec87e30496f97dcafc4656dc53f641509b346a6`。沿用现有原件。
- 修复前重现 5 个冷却字段解析失败与并发回退。修复后 `go test -race ./...`、`python3 go.py test -mod=readonly -race -count=1 -json ./...`、`python3 go.py vet -mod=readonly ./...` 和 9 项 Python 打包校验通过。用非缓存 JSON 输出比对两个入口，76 个通用测试与 2 个依赖补丁的测试完整覆盖发行版全部 78 个顶层测试（含子测试共 249 项），无测试跳过。独立补丁测试包含 24 个 Claude 截断场景与 10 个重试字段场景。仅使用模拟响应，无真实登录、导入、切号或供应商调用。

## Apple Silicon 集成验证

- `make verify-runtime-resources` 和 `make memory-risk-check` 通过。应用内两套代理的 SOURCE 清单与源码一致。对打包后的 Token Monitor 核对分组逻辑、反重力探测和两份禁用 OAuth 的实现，四个文件与冻结源码逐字节一致。内嵌桌面组件通过 ASAR 来源差异检查和离线回移测试。
- LocalProxy 保持 v8.0.58。使用 Codex CLI 0.179.0 和本地模拟服务验证旧会话兼容。CLI 锁定旧提供方时保留原错误码和结构化数据，仅对匹配的恢复请求提示用户创建分支。五轮测试覆盖显式创建分支、停用代理后继续、模型与推理强度保持，以及合成账号和配置文件原样保留。
- 36 项内置自测通过。三个 Go 组件均通过非缓存竞态测试。独立的 Swift 和 Go 控制通道压力测试验证 32 个并发调用在队列繁忙时可以恢复，无重复获取或释放。
