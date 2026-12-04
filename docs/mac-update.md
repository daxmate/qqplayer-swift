# macOS 应用内更新

> **2026-12-04 起：macOS 应用内更新由 Sparkle 2.10.1 接管。**
> App 内入口：`TingFi/Mac/Update/SparkleUpdater.swift`；配置在 `TingFiMac-Info.plist`
> （`SUFeedURL` = `https://www.daxmate.cn/downloads/tingfi/appcast.xml`、`SUPublicEDKey`、
> `SUEnableAutomaticChecks=true`、`SUAutomaticallyUpdate=false`）。
> 发版时用 Sparkle 的 `generate_appcast` 为**通用 DMG** 生成并签名 appcast，再部署到上述 URL。
> 下文是 2.3.0–2.7.x **旧自研更新器**的存档（检查 → 下载 → SHA-256/Gatekeeper → 打开 DMG）
> 与 `latest.json` 契约；旧代码保留待真机验证后删除，但菜单/关于页入口与自动检查已停用。

## 0. Sparkle 发版步骤（2026-12-04 起）

1. `./scripts/build-app.sh macos --release --arch universal` 构建通用包并按要求签名/公证。
2. 把 `TingFi-<版本>-universal.dmg` 放进发版目录；用 Sparkle 发布包里的
   `bin/generate_appcast <目录> -o appcast.xml` 生成签名 appcast（私钥在发版机 login Keychain：
   service `https://sparkle-project.org` / account `ed25519`）。
3. 把 appcast.xml 与通用 DMG 部署到 `https://www.daxmate.cn/downloads/tingfi/`。
4. 私钥必须离线备份；丢失后已发布用户无法继续自动更新。

---

# 旧自研更新器存档（2.3.0）

> 为什么有这份文档：2.3.0 之前的 macOS 版只能靠用户自己去 GitHub / 官网看有没有新版。
> 2.3.0 把「检查 → 下载 → 校验 → 打开安装包」做进 App。这份文档说明它现在**怎么工作**、
> 契约在哪、发版时必须配合什么，避免后来者改字段名、改阈值或改资产命名把客户端弄坏。

## 一、范围与边界

- 覆盖 macOS（TingFiMac target）：检查更新、应用内下载、SHA-256 与 Gatekeeper 校验、打开 DMG。
- **不包含自动替换 App**：校验通过后只调用 NSWorkspace 打开 DMG，由用户把 App 拖入「应用程序」覆盖旧版。
- iOS / CarPlay 无此功能；相关文件只在 TingFiMac target 编译。
- 网络真实可达性、Gatekeeper 弹窗、DMG 安装流程属于**真机验证项**；单测只覆盖纯逻辑与解析。

## 二、代码地图（`TingFi/Mac/Update/`）

| 文件 | 职责 |
| --- | --- |
| `MacUpdateController` | 唯一状态机（App 级单例，App 场景根注入）：相位、自动/手动检查、下载、校验、打开、跳过版本 |
| `MacUpdateWindowController` | 更新窗（AppKit 单例 + NSHostingView，560×620），显式注入控制器与强调色 |
| `MacUpdateView` | 窗内容：七种相位视图、Markdown 更新说明、底栏按钮 |
| `UpdateFeedClient` | 并发请求 GitHub 与站点，合并成一次检查结果 |
| `UpdateFeedParser` | 两源 JSON 解析与合并（纯函数） |
| `UpdateFeedModels` | 公共模型：架构、资产、发布结果 |
| `MacUpdateDownloader` | URLSession 下载 DMG、进度、切镜像、取消 |
| `UpdateDownloadPolicy` | 切源判据（纯逻辑） |
| `UpdateSHA256` | SHA-256：Data 与文件流式摘要 |
| `MacUpdateVerifier` | spctl Gatekeeper 评估 + 打开/定位安装包 |
| `MacUpdateCache` | 缓存目录、文件名、7 天清理 |
| `UpdatePreferences` | UserDefaults：lastCheckAt / skippedVersion |
| `UpdateSchedulePolicy` | 24h 间隔、启动延迟、跳过版本判定（纯逻辑） |
| `UpdateVersion` | 版本号解析与比较（纯逻辑） |

## 三、检查：两源并发与优先级

两路**并发**请求，各自独立超时与失败；一路成功即可给出结果，两路都失败才报错（`network`）。

| 源 | 地址 | 超时 | 备注 |
| --- | --- | --- | --- |
| GitHub | `https://api.github.com/repos/daxmate/tingfi/releases/latest` | 3s | `Accept: application/vnd.github+json`、`User-Agent: TingFi-Mac` |
| 站点 | `https://www.daxmate.cn/downloads/latest.json` | 5s | 官网生成的兜底清单 |

两路请求都强制 `reloadIgnoringLocalCacheData`——检查更新吃 URLCache 旧响应会一直报「已是最新」。

站点清单契约（键名固定，客户端按此实现）：

```json
{
  "version": "2.3.0",
  "notesMarkdown": "…",
  "releasePageURL": "https://github.com/daxmate/tingfi/releases/tag/v2.3.0",
  "publishedAt": "2026-11-30T00:00:00Z",
  "assets": {
    "arm64":  { "url": "…/QQPlayer-2.3.0-arm64.dmg",  "sha256": "…", "size": 12345678 },
    "x86_64": { "url": "…/QQPlayer-2.3.0-x86_64.dmg", "sha256": "…", "size": 12345678 }
  }
}
```

GitHub 清单：`tag_name` / `body` / `html_url` / `assets[]`。DMG 资产名优先精确匹配
`TingFi-<版本>-<架构>.dmg`（旧版为 `QQPlayer-<版本>-<架构>.dmg`，两类都认），否则退回「同架构 `-arm64.dmg` / `-x86_64.dmg` 后缀」兜底；
同版本的 sha256 从同名 `.sha256` 旁文件取（首个 64 位 hex，大小写归一）。

**合并规则**

1. 取两路里更高的版本；最高版本 `>` 当前版本才算「有更新」（相等按已是最新）。
2. 说明文案优先用 GitHub `body`（非空时），否则回退站点 `notesMarkdown`；再否则用另一路。
3. `releasePageURL` 同源回退。
4. **GitHub 资产没有同名 sha256 旁证时不作为可用主源**（无法校验），此时退回站点资产。
5. 两源都没有该架构资产 → `missingAsset`。

**资产优先级**：GitHub 资产为下载主源，站点同架构资产为镜像；两者 URL 相同则视为无镜像。
版本相同但只有站点有资产时，站点即主源、无镜像。

## 四、下载与切源

- 主源走 `URLSessionDownloadTask`（ephemeral 配置，请求超时 30s，不等网络），进度回调 1s 一次。
- 切源判据（`UpdateDownloadPolicy`）：
  - 开始 **6s** 后平均速度低于 **80KB/s** → 切镜像；
  - **12s** 没有任何数据 → 切镜像；
  - 连接失败 / HTTP 非 2xx → 下载器直接判错，有镜像则切。
- **只切一次**，切源后从 0 重下；有切换会打 `⚠️ update download switch to mirror reason=…`。
- 没有镜像（或镜像 URL 与主源相同）时，上述情况直接按失败收尾。
- 用户取消映射为 `.cancelled`，相位回到「有可用更新」，不算失败。
- 下载完成的回执带**实际使用的资产**，后续校验必须用该源的 sha256。

## 五、校验与打开（打开前不执行）

1. **SHA-256**：`UpdateSHA256` 分块流式读文件，避免把整包读进内存；与清单不一致 → 删除文件并报
   `checksum` 失败（「文件已删除，请重试」）。
2. **Gatekeeper**：`/usr/sbin/spctl -a -t open --context context:primary-signature -v <dmg>`，
   在 detached task 里跑，不阻塞主线程。失败**保留文件**，提示可自行到文件夹打开。
3. 两项都过 → `ready`，底栏提供「打开安装包」「在 Finder 中显示」。打开/定位只经
   `MacUpdateVerifier`（视图层不直连 NSWorkspace）；DMG 只被打开，App 不会自行挂载或执行内容。
4. **点「打开安装包」后 App 自动退出**：打开 DMG 后延迟 1.2 秒（等 DiskImageMounter 挂载），
   写 `update quit for install` 日志，然后主线程 `NSApp.terminate(nil)`。原因是拖拽覆盖安装
   要求旧版不在运行；「在 Finder 中显示」不触发退出。窗外会提示「TingFi 会退出，方便替换」
   （`update.quit_hint`）。

## 六、缓存与调度

- 缓存目录：`~/Library/Caches/com.daxmate.qqplayer.mac/Updates/`
  （取 `.cachesDirectory`，不可用时回落临时目录）。
- 文件名：`TingFi-<版本>-<架构>.dmg`，与 GitHub 资产命名规则一致（旧名 `QQPlayer-…` 仍兼容）。
- 每次检查开始时清理修改时间超过 **7 天**的 dmg。
- 自动检查：启动 `applicationDidFinishLaunching` 注册一次，延迟 **5s** 后静默执行；
  距上次检查不足 **24h** 直接跳过。失败只写日志、回到 idle，不打扰用户。
- 手动入口：App 菜单「检查更新」（「关于」之后）与设置 → 关于页的按钮；手动检查会先
  把更新窗打开（`checkManually` → `presentWindow`），已是最新时窗内显示「已是最新」。
- 「跳过此版本」写 `update.skippedVersion`（存 `displayString`），只抑制**自动**检查的弹窗；
  手动检查忽略它。`update.lastCheckAt` 每次检查后都会写入（含失败），因此失败也会推迟下一次自动检查。
- 下载中关窗不取消：状态归控制器，重新打开窗口继续显示进度。

## 七、发版配合：站点 latest.json 必须同步

客户端把站点清单当兜底源，**发版后不更新清单 = GitHub 抖动时用户查不到新版**。

- 生成脚本：`daxmate-site/scripts/gen_update_manifest.py`（输出 `public/downloads/latest.json`）。
- 常用命令：

  ```bash
  cd ~/codes/daxmate-site
  python3 scripts/gen_update_manifest.py                 # 扫描 public/downloads 取最新
  python3 scripts/gen_update_manifest.py --version 2.3.0 # 指定版本（可带 v）
  python3 scripts/gen_update_manifest.py --dry-run       # 只打印 JSON
  ```

- 约束（脚本已固化，改之前先改客户端契约）：
  - arm64 与 x86_64 必须同时存在；
  - sha256 只读同名 `.sha256` 旁证，缺旁证直接报错（发版流程要求同时拷贝旁证）；
  - 更新说明来源优先级：`--notes-file` > `release-notes/tingfi/<version>.md` >
    `gh release view v<version> --json body`，全空需显式 `--allow-empty-notes`；
  - 输出键排序 + 2 空格缩进，重复生成逐字节一致。

发版后顺序建议：上传双架构 DMG 与 `.sha256` → 打 tag 并建 GitHub Release（body 即更新说明）→
跑脚本生成并部署 `latest.json` → 用旧版本 App 手动「检查更新」走一遍。

- DMG 安装窗口（背景图 / 图标位置 / 固定视图）由仓库内 `scripts/make-dmg.sh` 生成，
  release 脚本只负责签名 → 公证 → staple；脚本要求 Finder 布局真实生效（失败即退出），
  拒绝静默产出白底包。

## 八、测试与已知边界

- 单测（3 个文件，不联网、全 fixture）：
  - `MacUpdateVersionTests`：数字段比较（2.2.10 > 2.2.9）、语义相等、displayString、非法输入；
  - `MacUpdateFeedTests`：站点/GitHub 解析、sha256 旁文本、合并与说明回退、缺资产/两路失败；
  - `MacUpdatePolicyTests`：6s/80KB/s 与 12s 无数据切源、只切一次、7 天清理、SHA 流式一致、偏好键。
- 真机验证项：真实网络下的慢速切源、GitHub 不可达时站点兜底、Gatekeeper 弹窗与失败路径、
  DMG 拖拽安装。
- `docs/` 在 `.gitignore` 内（历史文件已跟踪）：**新增文档要 `git add -f`**，否则只落本地。
