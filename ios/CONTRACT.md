# Codeg iOS 原生客户端

iOS 17.3，Swift 5，XcodeGen（`ios/project.yml`）。主 target 编译 `App/`、`Shared/`、`ActivityShared/`。不再使用 WKWebView。

## 结构

- `CodegApp` 创建 `AppModel`，注入 `RootView`。
- `AppModel` 管服务器、会话列表、收件箱和语音。令牌留在 `ServerStore`（钥匙串）。
- `RootView` 用 `NavigationStack`：会话列表 → `ChatRoute` → `ChatView`。服务器切换、编辑、排序和选代理走 sheet。
- `ChatView` 自己持有 `ChatSession`（历史、WebSocket 直播、权限 / 提问 / 计划卡片）。离开页面时 `stop()`，不调用 `acp_disconnect`。
- `CodegClient` / `CodegEventSocket` 负责 HTTP RPC 和 `/ws/events`。界面不直接建连接。
- 助手正文用 MarkdownUI 2.4.1（`Theme.codeg`，`MarkdownText`）。图标只用 SF Symbols。

## 入口

`codeg://session/<id>?serverId=<uuid>` 由 `AppModel.handleOpenURL` 解析。列表观察到 `pendingOpenConversationId` 后推进对应会话并 `clearPendingOpen()`。
