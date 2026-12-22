# Codeg Island Debug（独立灵动岛 / 锁屏实时活动调试包）

独立于主应用 `Codeg` 的最小可用 iOS 17.3 调试 App + WidgetKit Live Activity 扩展，用于真机验证 **iPhone 15 Pro Max (`iPhone16,2`) / iOS 17.3 (21D50) / RELAXIN 0.5.7 RootHide** 下的原生灵动岛与锁屏实时活动样式、状态切换、步骤流式预览、按钮回传与展示失败诊断。

## 安全与边界

- 独立 Bundle ID：`app.codeg.islanddebug` / `app.codeg.islanddebug.widget`
- 独立 Package ID：`app.codeg.islanddebug`（`Architecture: iphoneos-arm64e`）
- 独立 App Group：`group.app.codeg.islanddebug`（仅用于诊断扩展渲染心跳，绝不访问 `group.app.codeg.mobile`）
- 仅使用公开 API（`ActivityKit`、`WidgetKit`、`AppIntents`、`SwiftUI`）与本地模拟数据，界面明确标注「模拟」
- 无网络请求、不读取凭据、无麦克风权限、无后台常驻（无 `UIBackgroundModes`）、无私有 entitlement、不禁用沙盒、不注入系统进程、不修改主应用或现有 IPA

## 构建依赖（macOS CI / 本机 macOS）

推荐环境：`macos-15` + `Xcode 16.4`，Homebrew 安装：

```bash
brew install xcodegen dpkg ldid
```

## 构建命令

```bash
chmod +x ios/IslandDebug/build.sh
./ios/IslandDebug/build.sh
```

可选环境变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `CONFIGURATION` | `Release` | `Release` 或 `Debug` |
| `XCODE_VERSION` | `16.4` | 优先选用 `/Applications/Xcode_<ver>.app` |
| `BUILD_VERSION` | `202612221`（来自 `project.yml`） | 覆盖 `CFBundleVersion`（更新样式时递增可避免 `chronod` 缓存旧扩展） |
| `PKG_VERSION` | `<MARKETING_VERSION>-<BUILD_VERSION>` | 覆盖 `.deb` 的 `Version` 字段 |
| `DEB_COMPRESSION` | `gzip` | `dpkg-deb -Z` 压缩算法（`gzip` 或 `xz`） |
| `RUN_TESTS` | `false` | 设为 `true` 时先在可用 iPhone Simulator 上运行 `CodegIslandDebugTests` |
| `BUILD_IPA` | `true` | 是否同时产出同构未签名 IPA（用于对比小组件/扩展注册差异） |

## 产出位置

全部输出在 `ios/IslandDebug/build/`（已被 `.gitignore` 忽略）：

- `ios/IslandDebug/build/app.codeg.islanddebug_<version>_iphoneos-arm64e.deb`（及 `.sha256`）
- `ios/IslandDebug/build/CodegIslandDebug-unsigned.ipa`（及 `.sha256`，当 `BUILD_IPA=true`）
- `ios/IslandDebug/build/build-info.txt`

## `.deb` 包布局（RootHide 规范）

```text
DEBIAN/
  control      # Architecture: iphoneos-arm64e, Depends: firmware (>= 17.3)
  postinst     # #!/bin/sh，通过 jbroot（若存在）+ uicache -p 注册，不硬编码 /var/jb
  prerm        # #!/bin/sh，仅在 remove/purge 时通过 jbroot + uicache -u 注销
Applications/
  CodegIslandDebug.app/
    CodegIslandDebug
    Info.plist
    PlugIns/
      CodegIslandDebugWidget.appex/
        CodegIslandDebugWidget
        Info.plist
```

## 真机排查说明

1. 安装 `.deb` 后打开 **Island Debug**，先看「诊断日志」分页确认：
   - `Info.plist 声明`（`NSSupportsLiveActivities=true`）
   - `系统实时活动权限`（`areActivitiesEnabled=true`）
   - `内嵌 Widget 扩展`（`.appex` 存在且 `CFBundleVersion` 与主 App 一致）
2. 点击「启动灵动岛」后上滑回桌面 / 锁屏，再返回 App 点击「刷新诊断」查看「扩展渲染心跳」：
   - 若心跳 > 0：说明 `chronod` 已正常拉起并渲染 `.appex`。
   - 若 `Activity.request` 成功但心跳始终为 0 且灵动岛不显示：通常是 iOS 17.3 + RootHide 下 `chronod` / `pluginkit` 未索引 `jbroot/Applications/` 内的 `.appex`，可先尝试执行 `uicache` + 注销桌面，或用同构的 `CodegIslandDebug-unsigned.ipa`（经 TrollStore 安装到用户容器）做对照验证。
