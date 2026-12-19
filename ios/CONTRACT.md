# Codeg iOS 壳契约

iOS 17.3。主 target 编译 `ios/App/*.swift`（入口 `CodegApp`，不要再声明第二个 `@main`）。`ios/App/Audio/`、`Files/`、`Activity/` 由对应代理实现，不要改写本目录这些类型。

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
| `speech.start` | 页→壳 | 可选 `sessionId`,`locale`。引擎随后发 `speech.delta` `{text}`（只预览）和一次 `speech.final` `{text}`，`id` 用 start 的 id |
| `speech.stop` | 页→壳 | 结束本段，仍可有一条 final |
| `speech.cancel` | 页→壳→页 | 壳回 `{dropped:true,startId}`，不得再 final |
| `tts.play` | 页→壳 | **必填 `token`**，以及要朗读的文本字段。状态走 `tts.state` |
| `tts.pause` / `tts.resume` / `tts.stop` | 页→壳 | 壳回 `tts.state`：`playing` `paused` `stopped`；引擎可再报 `ended` `failed` |
| `sidebar.open` / `aux.open` | 壳→页 | 边缘手势：`phase`(`began`/`changed`/`ended`/`cancelled`)、`edge`(`leading`/`trailing`)、`translation`,`velocity`,`progress`,`commit`。页→壳只记录状态，不回声 |
| `share.text` | 页→壳→页 | 入 `{text}`；回 `{completed,ok}` |
| `menu.show` | 页→壳 | `{title?,message?,actions:[{id,title,role?:default\|destructive\|cancel,disabled?}]}` |
| `menu.result` | 壳→页 | `{actionId?,cancelled}`，`id` 与 show 相同 |
| `files.pick` | 页→壳→页 | 回 `{files:[...],cancelled}` |
| `files.list` | 双向 | `{files:[{localId,name,size,mime,serverId,pending}]}`。不给沙盒路径 |
| `files.import` | 页→壳 | **必填 `token`**，`localIds`，可选 `sessionId`。只上传当前服务器收件箱 |
| `files.ack` | 壳→页 | 每个文件一条：`{localId,ok,serverId,sessionId?,result?,code?,message?}` |
| `files.preview` | 页→壳 | **必填 `token`**。远程 `{url}` 或 `{path}` 必须落在该 `baseURL`；本地用 `{localId}` |
| `activity.update` | 页→壳 | `{sessionId,turnId,phase,title?}`。无活动引擎时静默记下 |
| `session.open` | 壳→页 | `{serverId,sessionId}`，可另带 `workspaceId`,`agent` |
| `error` | 壳→页 | `{code,message,requestType}` |

`files` 超过 20 MiB 留在原服务器队列并 `ack` `too_large`，不改送到另一台。空文件 `empty`。上传目标是 `{baseURL}/api/upload_attachment`（`file`、可选 `session_id`，`Authorization: Bearer`）。

## 服务器与深链

每个配置：稳定 `serverId`、名称、基址、可选语音地址、Keychain 里该配置自己的 token、独立 WebsiteDataStore。同址可以有多份配置。改基址要重新信任、清该配置的站数据和 token。最近一次 `tts.play` / `files.import` / `files.preview` 的 token 只写入当时的 `serverId`。

`codeg://session/<id>?serverId=<uuid>`、`codeg://workspace?conversationId=<id>&serverId=<uuid>`，以及已配置主机上的 `conversationId` / `sessionId`。未配置的服务器拒绝，不打开。没有 `serverId` 时用当前配置。页面未就绪就先排队，就绪后再 `session.open`。

录音中切换会先问：留下，或取消录音再切。朗读会停。页面已死时允许强制切换，并说明只能恢复最近保存的草稿。失败时可重试、编辑、回到上一台。

## 引擎挂钩

壳负责隔离和生命周期，不负责音频图、分享扩展和 ActivityKit。

- `AudioBridge.current`：当前 `AudioCoordinator`。`AudioBridge.engine` 收到已通过校验的 `speech.*` / `tts.*`。转写只能回调该实例的 `noteSpeechDelta` / `noteSpeechFinal` / `failSpeech`；朗读结束或路由变化回调 `noteTTSState`。不要自己往新实例补发旧 id。壳在 `tts.play` 时先回一条 `playing`；引擎随后的 `playing` 会再发一次，Web 按状态幂等处理。
- `FileBridge.current`：当前 `FileCoordinator`。系统分享扩展不要重定义这个类。
- `ActivityBridge.current` 与 `ActivityBridge.engine`：`activity.update` 原样转发。深链打开只走 `ActivityCoordinator.open`。

收件箱目录：`Library/Application Support/codeg-ios/inbox/<serverUUID>/`。
