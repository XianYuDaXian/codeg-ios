# Codeg iOS 壳契约

iOS 17.3。主 target 编译 `App/`、`Shared/` 和 `ActivityShared/`。`Share/` 与主程序共用 `Shared/`，`Widget/` 与主程序共用 `ActivityShared/`。

所有壳类型都在 `@MainActor`。

```swift
typealias NativeEmit = (String, String, [String: Any]) -> Void
final class AudioCoordinator {
  init(emit: @escaping NativeEmit)
  func handle(_ type: String, id: String, payload: [String: Any])
  func reset()
}
final class FileCoordinator {
  init(emit: @escaping NativeEmit)
  weak var presenter: UIViewController?
  func handle(_ type: String, id: String, payload: [String: Any])
  func reset()
  func open(_ url: URL)
  func activate()
  func publishServers(_ servers: [[String: String]]) // 仅 id、name
}
final class ActivityCoordinator {
  init(emit: @escaping NativeEmit)
  func handle(_ type: String, id: String, payload: [String: Any])
  func reset()
  func open(_ url: URL) // 发出 session.open
}
```

## 桥

- 只接受主框架 `webkit.messageHandlers.codeg.postMessage({type,id,payload})`。来源必须是当前配置的基址（scheme + host + port）。文件预览、iframe、外链不能调用。
- 原生回复：`window.dispatchEvent(new CustomEvent('codeg:native',{detail:{type,id,payload}}))`。
- 回复不包含 `token`。
- 交给三个 Coordinator 的 `handle` 之前，壳覆盖写入 `serverId`（UUID 字符串）、`baseURL`、`speechURL`（没有则 `""`）。页面不能把调用指到另一台服务器。
- `session.open` 不覆盖已给出的目标 `serverId`。目标必须是已配置服务器；不同则先切换，等新页面 `hello` 后再原样转交。未就绪的事件只保留这一条，其余旧页面事件丢掉。
- 任意入站 payload 可带 `sessionId`、`workspaceId`（或 `folderId`）、`draft`。壳按当前 `serverId` 持久化，切换和进程重建后放进 `hello`。
- 切换会 `reset()` 旧模块并新建 Coordinator、`WKWebView`、`WKWebsiteDataStore(forIdentifier:)`。`reset()` 之后的迟到转写、朗读结束和上传回调必须失效，不能进入新会话。旧服务端任务不取消。

## 事件

| type | 方向 | payload |
|---|---|---|
| `hello` | 页→壳→页 | 壳回复 `version`,`shell:"ios"`,`capabilities`,`serverId`,`serverName`,`baseURL`,`speechURL`,`reason`(`hello`/`foreground`/`recover`)，以及可选 `sessionId`,`workspaceId`,`draft` |
| `speech.start` | 页→壳 | 可选 `sessionId`,`locale`。引擎随后发 `speech.delta` `{delta}`（只预览）和一次 `speech.final` `{text}`，`id` 用 start 的 id |
| `speech.stop` | 页→壳 | 结束本段，仍可有一条 final |
| `speech.cancel` | 页→壳→页 | 壳回 `{dropped:true,startId}`，不得再 final |
| `tts.play` | 页→壳 | **必填 `token`**，以及要朗读的文本字段。状态走 `tts.state` |
| `tts.pause` / `tts.resume` / `tts.stop` | 页→壳 | 壳回 `tts.state`：`playing` `paused` `stopped`；引擎可再报 `ended` `failed` |
| `sidebar.open` / `aux.open` | 壳→页 | 边缘手势：`phase`(`began`/`changed`/`ended`/`cancelled`)、`edge`(`leading`/`trailing`)、`translation`,`velocity`,`progress`,`commit`。页→壳只记录状态，不回声 |
| `share.text` | 页→壳→页 | 入 `{text}`；回 `{completed,ok}` |
| `menu.show` | 页→壳 | `{title?,message?,actions:[{id,title,role?:default\|destructive\|cancel,disabled?}]}` |
| `menu.result` | 壳→页 | `{actionId?,cancelled}`，`id` 与 show 相同 |
| `files.pick` / `files.list` | 页→壳 | 系统选择器 / 刷新收件箱。回复 `files.items`，载荷 `{items:[{id,name,size,serverId?,sessionId?}]}`，仅当前服务器和未分配项 |
| `files.session` | 页→壳 | `{sessionId}`，更新分享面板最近会话 |
| `files.import` | 页→壳 | `{itemId,token,sessionId}`。成功返回 `files.imported` `{itemId,attachment?,text?}` |
| `files.ack` | 页→壳 | `{itemId}`，编辑器接收后才删除收件箱副本 |
| `files.preview` | 页→壳 | `{token,path,rootPath}`，受控工作区下载并交给 Quick Look 或系统播放器 |
| `activity.update` | 页→壳 | `{sessionId,turnId,state,updatedAt}`，时间为毫秒。`activity.configure` 接收 `{token}` 供回前台时请求 `/api/ios/activities` |
| `session.open` | 壳→页 | `{serverId,sessionId}`，可另带 `workspaceId`,`agent` |
| `error` | 壳→页 | `{code,message,requestType}` |

`files` 单文件超过 20 MiB 只留超限记录，原始文件请保留在来源应用。空文件跳过。上传目标是 `{baseURL}/api/upload_attachment`（`file`、可选 `session_id`，`Authorization: Bearer`）。

## 服务器与深链

每个配置：稳定 `serverId`、名称、基址、可选语音地址、Keychain 里该配置自己的 token、独立 WebsiteDataStore。同址可以有多份配置。改基址要重新信任、清该配置的站数据和 token。最近一次 `tts.play` / `files.import` / `files.preview` 的 token 只写入当时的 `serverId`。连接测试不携带凭据。

`codeg://session/<id>?serverId=<uuid>`、`codeg://workspace?conversationId=<id>&serverId=<uuid>`，以及已配置主机上的 `conversationId` / `sessionId`。未配置的服务器拒绝，不打开。没有 `serverId` 时用当前配置。页面未就绪就先排队，就绪后再 `session.open`。

录音中切换会先问：留下，或取消录音再切。朗读会停。页面已死时允许强制切换，并说明只能恢复最近保存的草稿。失败时可重试、编辑、回到上一台。

## 构建与配置

在 GitHub 的 Actions → iOS → Run workflow 选择 Release 和模拟器测试，下载 `Codeg-unsigned-ipa` 并解压。每次修改 Web 或 Rust 还要另行部署匹配的 Codeg 站点。无签名包不含 Apple 描述文件；主 App 和分享扩展的安装环境都要支持 `Supporting/AppGroup.entitlements` 中的 `group.app.codeg.mobile`。仅主 App 能启动不足以证明共享容器可用。

1. 在顶栏新增服务器，填写手机可达的 HTTP(S) 站点和可选 `ws(s)://host:port/v1/realtime?intent=transcription`。确认信任并登录。
2. 在服务器进程的环境中配置 `CODEG_TTS_URL`（完整 `/v1/tts` 地址）与 `CODEG_TTS_API_KEY`，重启进程。不要将密钥写入工作流或 App。
3. 可选的 `CODEG_BARK_URL` 指向个人 Bark 推送端点；`CODEG_IOS_SERVER_ID` 从编辑服务器页面复制。Bark 使用自己的推送身份。灵动岛为本地 ActivityKit 活动，App 被挂起时更新可能延迟至恢复。
4. 在其他 App 的分享菜单中查找 Codeg，选择服务器与会话或只存收件箱，回到目标会话点导入。真机验证时同时检查切服、锁屏、音乐混录、耳机切换和通知点击回到对应会话。
