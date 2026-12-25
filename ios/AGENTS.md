# Codeg iOS 原生客户端开发、CI 构建与 IPA 交付指引

本文件面向所有在本仓库承接 iOS 客户端修改与出包任务的 Agent。收到用户的 iOS 改动或打包请求后，请严格按本指引执行端到端流程，最终把最新未签名 IPA 下载校验到位并同步本地双分支。

---

## 1. 仓库与环境关系

| 角色 | 路径 / 地址 | 分支 | 说明 |
| --- | --- | --- | --- |
| 本地开发主仓库 | `C:\Users\xianyu\codeg` | `grok-native` | iOS 源码在 `ios/` 下，所有本地改动优先在此修改 |
| 本地发布 Worktree | `C:\Users\xianyu\codeg\.worktrees\grok-native-0550` | `grok-native-0550` | 与主仓库保持同步，每次本地 commit 后必须 `cherry-pick` 过去并保持工作区干净；同时包含最新 Web 参考源码（`src/`） |
| 远程 macOS CI 仓库 | `https://github.com/XianYuDaXian/codeg-ios` | `main` | GitHub Actions（`.github/workflows/ios.yml`）在 macOS runner 上使用 Xcode 16.4 + XcodeGen 构建未签名 IPA |
| **最终 IPA 交付位置** | `C:\Users\xianyu\codeg\ios\build\ipa\Codeg-unsigned.ipa` | — | 已被 `ios/.gitignore` 忽略，不入 Git，但必须为最新构建下载并校验后的文件 |

> **关键背景**：本机为 Windows，无法本地运行 `xcodebuild`，所有 iOS 编译、测试与打包均通过推送源码到 `XianYuDaXian/codeg-ios` 并触发 `ios.yml` 完成。目标设备为 **iOS 17.3+（越狱 / TrollStore 安装未签名 IPA）**。

---

## 2. iOS 源码目录与关键约定

- `ios/project.yml`：XcodeGen 工程配置（`IPHONEOS_DEPLOYMENT_TARGET: "17.3"`）。采用目录自动发现机制，新增 `.swift` 文件放入以下目录后会自动纳入编译，无需手工编辑 `.xcodeproj`：
  - `ios/App/` — 主 App（`Views/`、`State/`、`Models/`、`Net/`、`Activity/`、`Audio/`、`Design/`、`Files/`）
  - `ios/Widget/` — 灵动岛 / 锁屏实时活动扩展（`CodegWidgetBundle.swift`）
  - `ios/ActivityShared/` — App 与 Widget 共享的 `ActivityAttributes`、`AppIntents` 与链接解析
  - `ios/Share/` — 系统分享扩展
  - `ios/Shared/` — App 与 Share 扩展共享存储
  - `ios/Resources/` — 图标、资源与隐私清单
- **⚠️ 修改灵动岛 / Widget 时的必做项（防缓存）**：
  - 凡是修改了 `ios/Widget/` 或 `ios/ActivityShared/`，**必须递增 `ios/project.yml` 中的 `CURRENT_PROJECT_VERSION`**（例如改为当天序号 `202612202`），并在同步到 CI 仓库时一并拷贝 `ios/project.yml`。
  - 原因：若 `CFBundleVersion` 不变，iOS 的 `chronod` / `liveactivitiesd` 会继续缓存旧版 `CodegWidget.appex`，导致用户覆盖安装后灵动岛仍显示旧界面。
- **Web 行为对齐参考**：
  - 修改聊天时间线、工具分类、个人助手、卡片渲染（`json-render`）或会话交互时，优先阅读 `C:\Users\xianyu\codeg\.worktrees\grok-native-0550\src\` 中的对应 Web 实现，避免猜测字段名或交互细节。

---

## 3. 端到端构建与下载 IPA 标准流程

### Step 1：本地修改代码与提交前静态自检

在 `C:\Users\xianyu\codeg\ios\` 完成修改后，先用 PowerShell 做一次轻量级静态检查，减少 macOS CI 往返：

```powershell
# 1. 查看改动文件列表
git status --short ios/

# 2. 快速核对新增/修改的跨文件符号调用，避免 private/fileprivate 访问级别或方法名拼错
Select-String -Path "C:\Users\xianyu\codeg\ios\App\**\*.swift","C:\Users\xianyu\codeg\ios\Widget\**\*.swift" -Pattern "<关键符号名>"
```

自检清单：
- 跨文件调用的辅助方法/扩展不能标为 `private` 或 `fileprivate`。
- 绑定到 `.onChange(of: ...)` 的模型必须符合 `Equatable`。
- 新增的 API 方法名与参数标签在 `ios/App/Net/CodegClient.swift` 中确实存在。
- 严禁在代码中硬编码或输出任何服务器 Token、API Key 或敏感凭据。

---

### Step 2：同步代码到 `XianYuDaXian/codeg-ios` 并触发 CI

> **⚠️ 路径铁律**：CI 仓库的源码在 **`$syncDir\ios\App`**、**`$syncDir\ios\Widget`** 等子目录下，**切勿**直接同步到 `$syncDir\App` 根目录！

使用以下 PowerShell 脚本在临时目录克隆、镜像同步、推送并触发 `ios.yml`（请将 `$tmpRoot` 设为临时目录，构建完成后清理）：

```powershell
$tmpRoot = Join-Path $env:TEMP "codeg-ios-release"
New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null
$syncDir = Join-Path $tmpRoot "sync-codeg-ios"
if (Test-Path $syncDir) { Remove-Item -Recurse -Force $syncDir }

# 1. 浅克隆 CI 仓库
git clone --depth 1 https://github.com/XianYuDaXian/codeg-ios.git $syncDir
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# 2. 镜像同步修改过的目录（robocopy 退出码 0-7 均表示成功，>= 8 才是失败）
robocopy "C:\Users\xianyu\codeg\ios\App" (Join-Path $syncDir "ios\App") /MIR /NJH /NJS /NP /NDL /NFL
if ($LASTEXITCODE -ge 8) { exit $LASTEXITCODE }
robocopy "C:\Users\xianyu\codeg\ios\Widget" (Join-Path $syncDir "ios\Widget") /MIR /NJH /NJS /NP /NDL /NFL
if ($LASTEXITCODE -ge 8) { exit $LASTEXITCODE }

# 如修改了以下目录/文件，也同步过去：
robocopy "C:\Users\xianyu\codeg\ios\ActivityShared" (Join-Path $syncDir "ios\ActivityShared") /MIR /NJH /NJS /NP /NDL /NFL
if ($LASTEXITCODE -ge 8) { exit $LASTEXITCODE }
robocopy "C:\Users\xianyu\codeg\ios\Shared" (Join-Path $syncDir "ios\Shared") /MIR /NJH /NJS /NP /NDL /NFL
if ($LASTEXITCODE -ge 8) { exit $LASTEXITCODE }
robocopy "C:\Users\xianyu\codeg\ios\Share" (Join-Path $syncDir "ios\Share") /MIR /NJH /NJS /NP /NDL /NFL
if ($LASTEXITCODE -ge 8) { exit $LASTEXITCODE }
Copy-Item -Force "C:\Users\xianyu\codeg\ios\project.yml" (Join-Path $syncDir "ios\project.yml")

# 3. 提交并推送到 CI 仓库 main 分支
Push-Location $syncDir
git add ios/
git commit -m "feat(ios): <简明描述本次改动>"
if ($LASTEXITCODE -ne 0) { Pop-Location; exit $LASTEXITCODE }
git push origin main
if ($LASTEXITCODE -ne 0) { Pop-Location; exit $LASTEXITCODE }
$pushedSha = (git rev-parse --short HEAD).Trim()
Pop-Location

# 4. 手动触发 ios.yml workflow 并获取 Run ID
gh workflow run ios.yml -R XianYuDaXian/codeg-ios --ref main
Start-Sleep -Seconds 3
gh run list -R XianYuDaXian/codeg-ios --workflow ios.yml --limit 3 --json databaseId,status,conclusion,headSha,createdAt
Write-Output "PUSHED_SHA=$pushedSha"
```

---

### Step 3：监控 CI 构建并排查失败

完整构建（XcodeGen + Simulator 编译测试 + Release 打包无签名 IPA）通常需要 **2.5 ~ 4 分钟**。不要高频死循环轮询，建议等待约 2.5 分钟后查询一次状态：

```powershell
# 查看构建状态（把 <RUN_ID> 替换为 Step 2 返回的 databaseId）
gh run view <RUN_ID> -R XianYuDaXian/codeg-ios --json status,conclusion,headSha,jobs
```

- 若 `status == "in_progress"`：再等 45~60 秒后复查。
- 若 `conclusion == "failure"`：立刻拉取全部 Swift 编译报错，一次性修完后重新执行 Step 2：

```powershell
gh run view <RUN_ID> -R XianYuDaXian/codeg-ios --log-failed | Select-String -Pattern "error:" -Context 0,3
```

- 只有确认 **`status == "completed"` 且 `conclusion == "success"`**，且 `headSha` 匹配刚推送的 commit，才可进入 Step 4。

---

### Step 4：下载 IPA 到交付目录并校验

```powershell
$tmpRoot = Join-Path $env:TEMP "codeg-ios-release"
$dlDir = Join-Path $tmpRoot "dl-<RUN_ID>"
if (Test-Path $dlDir) { Remove-Item -Recurse -Force $dlDir }
New-Item -ItemType Directory -Force -Path $dlDir | Out-Null

# 1. 下载本次构建的 artifact
gh run download <RUN_ID> -R XianYuDaXian/codeg-ios -D $dlDir
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# 2. 复制到标准交付路径
$ipa = Get-ChildItem -Path $dlDir -Recurse -Filter "*.ipa" | Select-Object -First 1
if (-not $ipa) { Write-Error "Artifact 中未找到 .ipa 文件"; exit 1 }
$destDir = "C:\Users\xianyu\codeg\ios\build\ipa"
New-Item -ItemType Directory -Force -Path $destDir | Out-Null
$dest = Join-Path $destDir "Codeg-unsigned.ipa"
Copy-Item -Force $ipa.FullName $dest

# 3. 校验文件大小、修改时间与 SHA-256
$item = Get-Item $dest
$hash = (Get-FileHash -Algorithm SHA256 $dest).Hash
Write-Output "IPA_PATH=$($item.FullName)"
Write-Output "IPA_SIZE=$($item.Length)"
Write-Output "IPA_MTIME=$($item.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))"
Write-Output "IPA_SHA256=$hash"

# 4. 清理临时目录
Remove-Item -Recurse -Force $tmpRoot
```

---

### Step 5：提交本地双分支（`grok-native` 与 `grok-native-0.55.0`）

CI 构建成功且 IPA 校验无误后，必须把本次 iOS 源码改动提交到主仓库，并 `cherry-pick` 到发布 worktree，保证双分支一致且无残留未提交文件：

```powershell
# 1. 在主仓库提交（grok-native）
git -C "C:\Users\xianyu\codeg" add ios/App ios/Widget ios/ActivityShared ios/Shared ios/Share ios/project.yml
git -C "C:\Users\xianyu\codeg" commit -m "feat(ios): <简明描述本次改动>"
$fullSha = (git -C "C:\Users\xianyu\codeg" rev-parse HEAD).Trim()
$shortMain = (git -C "C:\Users\xianyu\codeg" rev-parse --short HEAD).Trim()

# 2. 同步到发布 worktree（grok-native-0.55.0）
git -C "C:\Users\xianyu\codeg\.worktrees\grok-native-0550" cherry-pick $fullSha
$short0550 = (git -C "C:\Users\xianyu\codeg\.worktrees\grok-native-0550" rev-parse --short HEAD).Trim()

# 3. 确认两边工作区均干净
git -C "C:\Users\xianyu\codeg" status --short ios/
git -C "C:\Users\xianyu\codeg\.worktrees\grok-native-0550" status --short
Write-Output "MAIN=$shortMain WORKTREE=$short0550"
```

---

### Step 6：向用户汇报

回复时请简洁提供以下已核实的交付信息（缺一不可）：
1. 可点击的 IPA 文件链接：`[Codeg-unsigned.ipa](file:///C:/Users/xianyu/codeg/ios/build/ipa/Codeg-unsigned.ipa)`
2. 校验信息：文件字节大小、修改时间、`SHA-256`
3. 构建与提交溯源：CI `Run ID` 与 `headSha`、`grok-native` 与 `grok-native-0.55.0` 的 commit hash
4. 本次改动的要点与涉及文件的 `file:///` 链接

---

## 4. 常见注意事项

- **不要把 `.ipa` 或临时目录提交进 Git**：`ios/build/` 已在 `ios/.gitignore` 中，切勿 `git add -f`。
- **纯 iOS 改动无需重编服务端 / Windows 包**：只有同时改动了 `src-tauri/` 或 Web 前端（`src/`）且用户明确要求更新服务端/桌面端时，才需要额外构建服务端或 Windows 安装包。
- **验证前置**：未经 `gh run view` 确认 `conclusion == "success"` 且本地 `Codeg-unsigned.ipa` 已落盘校验前，不要宣称构建或修复完成。
