# Lino Browser 本地定制版技术文档

本文档记录当前安装在 `/Applications/Lino.app` 的本地定制版 Lino Browser（基于上游 `the-lino/LinoBrowser` **v1.8.1 (126)**，源码位于 `/Users/jeff/Documents/lino`）的完整架构设计、底层原理、CLI 命令、UDS RPC 接口规范与编译运维流程。

> [!IMPORTANT]
> 本定制版在完整吸收上游 v1.8.0–v1.8.1 核心演进（2–4 窗格嵌套分屏、AppKit 原生焦点与 `orderedContainers` 流畅度优化、Ora 风格 Warm-Tab 栈、长会话内存/续航治理、Sing-Box 防断流与非阻塞回收、源码构建版隐私/自动填充/AdBlock 脚本）的基础上，持续强化三大核心定制目标：**全量 Space 与代理参数进程内热更新（零重启）**、**全后台静默运行（零抢焦点 / 窗口不置顶）**、**底层原生 AppKit `NSEvent` 键鼠模拟（`isTrusted === true` 且不占用系统物理鼠标）**。

---

## 1. 系统整体架构与路径拓扑

### 1.1 核心路径清单

| 组件 | 路径 | 说明 |
| :--- | :--- | :--- |
| 主程序 Bundle | `/Applications/Lino.app` | 已签名安装的 Release 应用（主二进制 `Contents/MacOS/Lino`） |
| 官方 Agent CLI | `~/.local/bin/lino-agent` -> `/Applications/Lino.app/Contents/Helpers/lino-agent` | 原生 Swift 编译的低延迟 CLI 与 MCP 桥接器 |
| 扩展管理 CLI | `/Users/jeff/Documents/VINTED自动上品/lino-cli/linoctl`（软链 `~/.local/bin/linoctl`） | Python 封装的管理工具，已全部切换为原生 UDS RPC 热调用 |
| Unix Domain Socket | `~/Library/Application Support/Lino/agent.sock` | 权限 `0600`，NDJSON（按行分隔 JSON）双向进程间通信通道 |
| 数据库（SwiftData） | `~/Library/Application Support/Lino/LinoData.sqlite` | 存储所有 Space（`TabContainer`）、标签页、文件夹与历史记录 |
| 本地加密密码库 | `~/Library/Application Support/Lino/passwords-vault.enc`（密钥 `.passwords-vault.key`） | `0600` 权限，`CryptoKit` `AES-GCM-256` 加密，按 Space 隔离且彻底免除 macOS 钥匙串弹窗 |
| 偏好与环境存储 | `~/Library/Preferences/com.linobrowser.app.plist` | 存储各 Space 指纹环境、隐私、AdBlock 与代理节点 |
| 一键编译部署脚本 | `scripts/build-and-install-local.sh` | 无 Xcode 环境下基于 SwiftPM 的自动备份、编译、WebScripts/AdBlock/多语言资源同步、签名与静默重启脚本 |

### 1.2 调用链路架构图

```mermaid
flowchart LR
    CLI["lino-agent / linoctl / Python Script"] -->|"NDJSON over UDS (agent.sock)"| Bridge["AgentBridgeServer (QoS: userInitiated)"]
    Bridge -->|"ActivityTokenBox (Anti-App-Nap)"| Coord["AgentBrowserCoordinator (@MainActor)"]
    Coord --> SpaceSvc["AgentSpaceConfigService (Hot Space & Proxy)"]
    Coord --> ActSvc["AgentActionService (Batch / Nav / Dialog)"]
    Coord --> ObsSvc["AgentObservationService (Semantic Tree / Diff)"]
    ActSvc --> NativeIn["AgentNativeInputService (AppKit NSEvent)"]
    SpaceSvc --> TabMgr["TabManager + SettingsStore + SingBoxManager"]
    NativeIn --> WebView["LinoWKWebView (Main Window or Offscreen Host)"]
```

---

## 2. 核心子系统底层原理

### 2.1 UDS RPC 通信协议与多会话并发隔离

- **通信载体**：`lino/Features/Agent/Services/AgentBridgeServer.swift` 在启动时监听 `~/Library/Application Support/Lino/agent.sock`（权限 `0600`），每条请求与响应均为单行 UTF-8 JSON（以 `\n` 结尾，最大帧 16 MB）。
- **协议帧结构**：
  ```json
  {
    "method": "act.run",
    "params": {
      "session_id": "s_a1b2c3d4",
      "client": "cli",
      "cli_version": "2.2.0",
      "protocol_version": 2,
      "space": "工作空间",
      "steps": [{"op": "click", "selector": "#submit"}]
    }
  }
  ```
- **Session 与 Tab 租约（Lease）**：`AgentSessionStore` 为每个 `LINO_SESSION` 维护独立 Space 绑定、活跃标签页、iframe 上下文及快照基准（用于增量 DOM diff）。并发脚本各自执行 `export LINO_SESSION=$(lino-agent session new)` 即可互不干扰地并行操控不同标签页或不同 Space；每个 Tab 内部由异步队列 `tabQueue.withLock(for: tab.id)` 串行化保护。

### 2.2 Space 与代理全参数进程内热更新

由 `lino/Features/Agent/Services/AgentSpaceConfigService.swift` 与 `lino/Features/Tabs/State/TabManager.swift` 实现，**无需重启 Lino、不触发任何 UI 自动化点击**：

1. **热创建（`space.create`）**：在内存中创建 `TabContainer` 写入 `ModelContext`，同步写入 `SettingsStore` 的环境配置（机型指纹预设、隔离模式、代理绑定、时区、语言、字体隔离、WebRTC 防泄漏、启动页）、默认引擎与隐私/AdBlock 规则。默认后台静默创建（不切换当前用户正在浏览的 Space），并自动绑定到当前 Session。
2. **热修改（`space.config` / `space.set` / `space.update`）**：实时变更任意字段组合，自动触发 `SettingsStore.applyEnvironmentSettings` 与 `.spaceEnvironmentSettingsChanged` / `.spacePrivacySettingsChanged` 通知，立即为该 Space 重建/热切换 `sing-box` 代理端口、UserScript 指纹注入与 WebKit Content Rule List。
3. **热删除（`space.delete`）**：支持即时删除**持久 Space** 与**临时 Space**。先通过 `AgentSessionStore.releaseSpaceState` 释放租约，再由 `TabManager.deleteContainerAndWait` 销毁其下所有 `WKWebView`、清理关联 `WKWebsiteDataStore` 与 `sing-box` 实例并落盘保存。
4. **代理热管理（`proxy.list|add|rm|test`）**：直接解析 `socks5://`、`http://`、`host:port:user:pass`、分享链接或 `sing-box` JSON，实时写入 `SettingsStore.customProxyNodes` 并可通过 `SingBoxManager.shared.testConnection` 实测出口 IP、国家、时区与延迟。
5. **内置本地加密密码库热读写与原生自动填充（`password.*`）**：由 `lino/Features/Agent/Services/AgentPasswordService.swift` 调用 `PasswordManagerService` 直接读写基于 Apple `CryptoKit` `AES-GCM-256` 的独立本地加密保险库（`~/Library/Application Support/Lino/passwords-vault.enc` 与 `.passwords-vault.key`，文件权限严格限定 `0600`）。彻底脱离 macOS 系统钥匙串（`securityd`）的代码签名 `CDHash` 校验与 `LAContext` 系统密码弹窗——无论 CLI 读写、网页自动填充、图形界面管理还是后续无限次重新编译，**100% 永不弹出系统密码验证框**；每条凭证绑定对应 Space 的 `containerID` 实现跨空间严格隔离，并支持 `password fill` 通过 `AgentNativeInputService` 底层 `NSEvent` 自动识别并填入网页账号密码框。

### 2.3 底层原生 AppKit `NSEvent` 键鼠模拟引擎

由 `lino/Features/Agent/Services/AgentNativeInputService.swift` 实现，解决传统 JS `element.click()` / `dispatchEvent` 产生 `isTrusted === false` 以及 `CGEvent` / `AXUIElement` 抢夺系统鼠标焦点的问题：

- **不抢鼠标、不激活窗口**：直接在 Lino 进程内构造携带目标 `windowNumber`、高精度 `systemUptime`、递增 `eventNumber`、按压 `pressure` 与物理虚拟键码（`Carbon.HIToolbox` `kVK_*`）的 `NSEvent`，直接调用 `WKWebView` 的响应链方法（`mouseDown(with:)`、`mouseDragged(with:)`、`mouseUp(with:)`、`rightMouseDown(with:)`、`keyDown(with:)`、`keyUp(with:)`），**绝不调用 `CGEvent.post` 或 `NSApp.activate`**，用户的物理鼠标与当前前台窗口不受任何影响。
- **自然运动学轨迹与节拍**：
  - 点击/悬停前从上一次指针坐标以三次缓出曲线（Ease-out Cubic）分步滑行至目标元素中心。
  - 拖拽（`drag` / `drag-xy`）采用二次缓入缓出曲线（Ease-in-out Quad）叠加微幅正弦弧度扰动。
  - 键盘输入支持完整 ASCII Shift 映射表、功能键（`Enter`/`Tab`/`Escape`/`Backspace`/`Delete`/方向键）、Unicode 字符（中文、重音字母、Emoji）以及通过 AppKit Responder Selector 执行的后台 `Cmd+A` / `Cmd+C` / `Cmd+V` / `Cmd+X`。
- **非焦点窗口 `hover` 穿透**：WebKit macOS 在非 Key Window 下默认丢弃 `mouseMoved:`；`AgentNativeInputService` 在 `!window.isKeyWindow` 时自动改用零压力无按键态移动事件转发，确保后台窗口同样触发 `isTrusted === true` 的 `pointerover` / `mouseover` / `mousemove` 与 CSS `:hover`。
- **后台右键系统菜单静默拦截**：在 `BrowserPage.swift` 的 `LinoWKWebView.willOpenMenu(_:with:)` 中，当 `suppressNativeContextMenu` 置位时立即清空并取消原生 `NSMenu` 追踪，使未调用 `e.preventDefault()` 的网页也能安全接收真实右键 `contextmenu` 事件，而不会在用户屏幕上弹出浮动系统菜单或阻塞主线程 RunLoop。
- **按需回退开关**：若个别特殊场景需要旧版纯 JS 合成动作，可在 `batch` JSON 步骤中添加 `"native": false`。

### 2.4 全后台静默保活与防 App Nap 机制

为确保 Lino 长期处于后台（被其他全屏或最大化窗口完全遮挡，或由 `open -g` 静默拉起）时依然以毫秒级速度稳定运行：

1. **禁止窗口抢焦点**：
   - `lino/Core/Utilities/WindowFactory.swift`：当 `!NSApp.isActive` 或环境变量 `LINO_SILENT_LAUNCH=1` 时，新建窗口改用 `window.orderBack(nil)`，不调用 `makeKeyAndOrderFront` 或 `NSApp.activate`。
   - `lino/Features/Tabs/Browser/TabBrowserPageDelegate.swift`：对 `tab.isAgentControlled == true` 的标签页拦截网页脚本主动发起的窗口激活请求。
   - `lino/Features/Agent/Services/AgentActionService.swift`：`handoff` 支持 `"silent": true` 参数；仅在显式请求人工接管时才唤起窗口。
2. **后台无焦点 WebView 合成器宿主（`LinoAgentOffscreenHost`）**：
   - Agent 标签页创建时即设置 `WKPreferences.inactiveSchedulingPolicy = .none`（`BrowserPage.swift`）。
   - 未带 `--focus` 打开的后台标签页自动挂载到位于 Lino 主窗口正下方（`order(.below, relativeTo: mainNum)`）、`ignoresMouseEvents = true`、`isOpaque = true`、`isExcludedFromWindowsMenu = true` 的无边框宿主窗口中，并在 `BrowserPage.teardown()` 时自动回收宿主窗口，既保持 WebKit 渲染合成活跃，又对用户完全隐形且不拦截任何鼠标点击。
3. **SwiftData 后台 `Tab` 强引用与被动 GeoIP 保护**：
   - `Tab.swift` 通过 `Tab.retainedLiveTabs` 对所有持有活跃 `BrowserPage` 的 `Tab` 维持强引用（在 `destroyWebView()` 时精确释放），避免 `ModelContext.save()` 后 SwiftData 弱引用表导致后台 Space 的 `Tab` 实例被 ARC 提前释放而重置为 `about:blank`。
   - 当后台被动 GeoIP 时区探测返回（`reloadAfterApplying == false`）时，对活跃的 `isAgentControlled` 标签页跳过破坏性 WebView 重建，防止脚本执行中途丢失 DOM 状态。
4. **双层防 macOS App Nap + 零抖动定时器**：
   - **Socket 帧级断言**：`AgentBridgeServer.swift` 在后台 I/O 队列收到请求帧的瞬间（切入 `@MainActor` 之前）即创建 `[.userInitiated, .latencyCritical]` `ProcessInfo` 活动令牌。
   - **会话级持续断言**：`AgentActivityTracker.swift` 在存在任何活跃 Agent 会话或受保护标签页期间持续持有 `.userInitiated` 断言，会话全部关闭后自动释放。
   - **严格硬件定时器**：`AgentNativeInputService.swift` 内部采用 `DispatchSource.makeTimerSource(flags: .strict, queue: .userInteractive)`（`leeway: .nanoseconds(0)`），彻底免疫 macOS 后台 Timer Coalescing。

---

## 3. CLI 完整命令手册

### 3.1 全局参数（`lino-agent`）

| 全局标志 | 说明 |
| :--- | :--- |
| `--space <name\|id>` | 指定本次命令作用的 Space（名称、前缀或 UUID） |
| `--session <id>` | 指定并发隔离会话 ID（也可通过环境变量 `LINO_SESSION` 传入） |
| `--tab <short_id\|uuid>` | 指定操控的标签页（如 `t_5ed2a6`） |
| `--frame <id\|main>` | 指定目标 iframe（如 `f1` 或 `main`） |
| `--takeover` | 强制接管被其他 Session 锁定的标签页 |
| `--json` | 输出原始结构化 JSON 响应 |

### 3.2 Space 热管理命令

```bash
# 1. 列出所有 Space / 查看单个 Space 全量参数
lino-agent spaces
lino-agent space show "工作空间"
lino-agent space presets   # 列出所有可用 Mac 硬件指纹预设 ID

# 2. 热创建持久 Space 并一次性配置指纹、代理、时区、语言与隐私（零重启，后台静默）
lino-agent space create "Vinted-FR-01" --persistent \
  --emoji "🇫🇷" \
  --isolation on \
  --device random \
  --proxy "socks5://user:pass@1.2.3.4:1080" \
  --proxy-name "FR-Node-01" \
  --timezone "Europe/Paris" \
  --language "fr-FR,fr" \
  --font-isolation on \
  --webrtc-block on \
  --block-fingerprinting on \
  --block-trackers on \
  --cookies block-third-party \
  --adblock on \
  --startup-url "https://www.vinted.fr"

# 3. 热创建隔离临时 Space（适合一次性任务，用完即焚）
lino-agent space create "scratch-job-1" --ephemeral

# 4. 热更新已有 Space 的任意参数（立即生效，无需重启；传 --no-reload 可不刷新已开网页）
lino-agent space set "Vinted-FR-01" \
  --name "Vinted-FR-Main" \
  --proxy "1.2.3.4:20225:user:pass" \
  --timezone follow-proxy \
  --language match-ip \
  --adblock-allow-domain "vinted.fr"

# 5. 热清理 Space 缓存 / Cookie / 历史（不传子标志则三项全清）
lino-agent space clear "Vinted-FR-01" --cookies --cache

# 6. 热删除任意 Space（包括持久 Space 与临时 Space，彻底清理数据存储）
lino-agent space delete "Vinted-FR-Main"
```

#### Space 全参数取值对照表

| CLI 标志 | JSON 键名 | 可选值 / 格式 |
| :--- | :--- | :--- |
| `--ephemeral` / `--persistent` | `ephemeral` | 布尔值（`space create` 默认 `ephemeral=true`） |
| `--name <str>` | `name` / `new_name` | Space 显示名称 |
| `--emoji <char>` | `emoji` | Emoji 图标（默认 `🤖`） |
| `--isolation <on\|off>` | `isolation` | 是否开启硬件与指纹隔离（传 `--device` 时默认自动开启） |
| `--device <id\|random>` | `device` | 预设 ID（如 `mbp16-m4max-16c`）或 `random` |
| `--proxy <spec>` | `proxy` | `system`、`direct`、`direct-bypass`、`chain:<名称\|UUID>`、已有节点名/UUID、`socks5://...`、`http://...`、`host:port:user:pass` 或分享链接 |
| `--proxy-protocol <kind>` | `proxy_protocol` | 当 `--proxy` 为 `host:port:user:pass` 时的默认协议：`socks5`（默认）或 `http` |
| `--proxy-name <name>` | `proxy_name` | 自动保存新代理节点时的自定义名称 |
| `--timezone <val>` | `timezone` | `follow-proxy`、`system` 或任意合法 IANA 时区（如 `Europe/Paris`、`America/New_York`） |
| `--language <val>` | `language` | `match-ip`、`system` 或逗号分隔语言标签（如 `fr-FR,fr,en-US`） |
| `--font-isolation <on\|off>` | `font_isolation` | 系统字体枚举隔离 |
| `--webrtc-block <on\|off>` | `webrtc_block` | 阻止 WebRTC 本地/公网 IP 泄露 |
| `--startup-url <url>` | `startup_urls` | 可重复传入多个启动 URL；传 `none` 或 `clear` 清空 |
| `--default-search <id>` | `default_search` | 搜索引擎 ID，传 `global` 恢复跟随全局 |
| `--default-ai <id>` | `default_ai` | AI 引擎 ID，传 `global` 恢复跟随全局 |
| `--auto-clear <val>` | `auto_clear` | 自动清理旧标签周期：`never`、`1h`、`1d`、`1w` |
| `--show-in-private <on\|off>` | `show_in_private_mode` | 是否在无痕窗口侧栏显示 |
| `--block-trackers <on\|off>` | `block_trackers` | 拦截第三方追踪器 |
| `--block-fingerprinting <on\|off>` | `block_fingerprinting` | 指纹追踪防护 |
| `--cookies <policy>` | `cookies` | `allow-all`、`block-third-party`、`block-all` |
| `--adblock <on\|off>` | `adblock` | AdBlock 总开关 |
| `--adblock-regional <on\|off>` | `adblock_regional` | 区域语言过滤规则 |
| `--adblock-annoyances <on\|off>` | `adblock_annoyances` | 弹窗与横幅拦截 |
| `--adblock-advanced <on\|off>` | `adblock_advanced` | 高级 JS 元素拦截 |
| `--adblock-allowed-domains <a,b>` | `adblock_allowed_domains` | 覆盖设置 AdBlock 白名单域名列表（传 `clear` 清空） |
| `--adblock-allow-domain <host>` | `adblock_allow_domain` | 增量添加单个白名单域名 |
| `--adblock-disallow-domain <host>` | `adblock_disallow_domain` | 增量移除单个白名单域名 |
| `--config-json '<json>'` | 顶层合并 | 直接以 JSON 对象批量传入上述任意字段 |
| `--focus` | `focus` | 创建后是否在 Lino 窗口切换到该 Space（默认不切换） |
| `--no-bind` | `bind: false` | 创建后不改变当前 Session 已绑定的 Space |
| `--no-reload` | `reload_tabs: false` | 修改隐私规则后不自动刷新已打开的标签页 |

### 3.3 代理节点热管理命令

```bash
lino-agent proxy list
lino-agent proxy add "socks5://user:pass@1.2.3.4:20225" --name "FR-Static-01"
lino-agent proxy add "1.2.3.4:20225:user:pass" --protocol socks5 --name "FR-Static-02"
lino-agent proxy test "FR-Static-01"
lino-agent proxy rm "FR-Static-02"
```

### 3.4 密码管理器热读写与自动填充命令（按 Space 隔离）

```bash
# 1. 向指定 Space 热写入或更新账号密码（零重启、无系统钥匙串弹窗；linoctl 同样支持透传）
lino-agent password set "https://www.vinted.fr" "alice@example.com" "MyPass!2026" \
  --space "Vinted-FR-01" --notes "法国主店"

# 自动生成高强度密码并直接存入指定 Space
lino-agent password set "https://www.vinted.fr" "alice@example.com" --generate --space "Vinted-FR-01"
lino-agent password generate

# 2. 查看某个 Space（或 --all 全部 Space）已保存的账号；传 --reveal 输出明文密码
lino-agent password list --space "Vinted-FR-01"
lino-agent password list --all --url "vinted.fr"
lino-agent password get "vinted.fr" "alice@example.com" --space "Vinted-FR-01" --reveal

# 3. 批量热导入 / 导出 CSV（兼容 Chrome / Safari / 1Password / Bitwarden 导出格式）
lino-agent password import ./accounts.csv --space "Vinted-FR-01"
lino-agent password export --space "Vinted-FR-01" --out ./backup-fr01.csv
lino-agent password export --all --out ./backup-all.csv

# 4. 在当前网页后台自动识别登录框并通过底层原生 NSEvent (isTrusted === true) 填入账号密码
lino-agent --space "Vinted-FR-01" open "https://www.vinted.fr/member/login"
lino-agent --space "Vinted-FR-01" password fill --submit
# 如页面结构特殊，可显式指定选择器与特定用户名：
lino-agent password fill "alice@example.com" --user-selector "#username" --pass-selector "#password" --submit

# 5. 删除单条凭证或清空当前 Space 的全部密码
lino-agent password rm "vinted.fr" "alice@example.com" --space "Vinted-FR-01"
lino-agent password clear --space "Vinted-FR-01"
```

### 3.5 原生后台键鼠、导航与观测命令

```bash
# 并行会话创建与后台开页（不传 --focus 即挂载到后台隐形宿主窗口）
export LINO_SESSION=$(lino-agent session new)
lino-agent space bind "Vinted-FR-01"
lino-agent open "https://example.com" --wait ready

# 原生 AppKit NSEvent 鼠标动作（100% isTrusted === true，零抢焦点）
lino-agent hover "@e1"
lino-agent click "@e2"
lino-agent dblclick "#item"
lino-agent rightclick "#row-1"
lino-agent click-xy 420 260
lino-agent drag "@e3" "@e4"
lino-agent drag-xy 120 300 380 300 --steps 20 --duration 260
lino-agent check "#agree"
lino-agent check "#agree" --unchecked

# 原生 AppKit NSEvent 键盘输入与快捷键
lino-agent fill "#username" "alice_2026"
lino-agent type "#bio" "你好，世界！" --delay 20
lino-agent press "Enter" "#username"
lino-agent press "Meta+a" "#bio"

# 文件上传（路径限定在 /tmp 或 ~/Downloads）
lino-agent upload "#avatar-input" /tmp/photo.jpg

# 原子批处理（单次 RPC 顺序执行多步并返回增量 DOM Diff）
lino-agent batch '[
  {"op": "fill", "selector": "#email", "text": "demo@example.com"},
  {"op": "fill", "selector": "#pwd", "text": "Secret123!"},
  {"op": "click", "selector": "button[type=submit]"}
]'

# 视口调整、快照、截图、JS 执行与会话释放
lino-agent viewport 1440x900
lino-agent snap --detail interactive
lino-agent screenshot --annotate --out /tmp/annotated.jpg
lino-agent eval "document.title"
lino-agent session close
```

### 3.6 `linoctl` 兼容说明

`/Users/jeff/Documents/VINTED自动上品/lino-cli/linoctl` 中的 `spaces create`、`spaces set`、`spaces delete`、`proxy add`、`proxy rm` 已全部升级为直接调用上述 UDS RPC（移除了旧版 `lino_live.py` 的 `AXUIElement` 界面点击逻辑和强制重启逻辑），静默拉起统一采用 `open -g -a /Applications/Lino.app`，原有脚本无需修改即可享受零重启热生效与零抢焦点体验。

---

## 4. UDS RPC 方法速查与 Python 直连示例

### 4.1 全部 UDS RPC 方法表

| 分类 | `method` | 核心 `params` |
| :--- | :--- | :--- |
| 健康检查 | `health` | `client`, `cli_version`, `protocol_version` |
| 会话管理 | `session.info`, `session.close` | `session_id` |
| Space 管理 | `space.list`, `space.bind`, `space.get`, `space.create`, `space.config`, `space.delete`, `space.close`, `space.clear`, `space.presets` | 见 3.2 节 JSON 键名表 |
| 代理管理 | `proxy.list`, `proxy.add`, `proxy.rm`, `proxy.test` | `spec`, `name`, `protocol`, `proxy` |
| 密码管理器 | `password.list`, `password.get`, `password.set`, `password.rm`, `password.clear`, `password.import`, `password.export`, `password.generate`, `password.fill` | `url`, `username`, `password`, `notes`, `space`, `all`, `reveal`, `generate`, `csv`, `out`, `submit`, `user_selector`, `pass_selector` |
| 标签页管理 | `tab.list`, `tab.open`, `tab.close`, `tab.switch`, `tab.focus`, `tab.lite`, `tab.viewport`, `tab.handoff` | `url`, `focus`, `lite`, `until`, `width`, `height`, `preset`, `silent` |
| 导航与等待 | `nav.goto`, `nav.back`, `nav.forward`, `nav.reload`, `nav.wait` | `url`, `until` (`ready`\|`load`\|`idle`\|`network_idle`\|`selector`\|`hidden`\|`text`\|`url`\|`fn`\|`ms`) |
| 页面观测 | `snapshot.capture`, `snapshot.diff`, `inspect.read`, `inspect.get`, `inspect.find`, `inspect.screenshot`, `inspect.logs`, `inspect.downloads` | `detail`, `scope`, `annotate`, `full_page`, `out` |
| 上下文控制 | `frame.list`, `frame.use`, `dialog.handle` | `frame`, `action` (`accept`\|`dismiss`\|`arm`), `prompt_text` |
| 动作与脚本 | `act.run`, `eval` | `steps`（动作数组）, `expression` |

### 4.2 Python 零子进程开销直连 `agent.sock` 示例

高频自动化脚本可直接连接 `agent.sock` 发送毫秒级 RPC，省去子进程启动开销：

```python
import json
import os
import socket

SOCK_PATH = os.path.expanduser("~/Library/Application Support/Lino/agent.sock")

def lino_rpc(method: str, params: dict | None = None, session_id: str = "py_worker_1") -> dict:
    payload = {
        "method": method,
        "params": {
            "session_id": session_id,
            "client": "python-uds",
            "cli_version": "2.2.0",
            "protocol_version": 2,
            **(params or {}),
        },
    }
    raw = (json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(30.0)
        s.connect(SOCK_PATH)
        s.sendall(raw)
        chunks = []
        while True:
            buf = s.recv(65536)
            if not buf:
                break
            chunks.append(buf)
            if b"\n" in buf:
                break
    resp = json.loads(b"".join(chunks).split(b"\n", 1)[0].decode("utf-8"))
    if not resp.get("ok"):
        raise RuntimeError(f"[{resp.get('code')}] {resp.get('message')}")
    return resp

# 示例：热创建临时空间 -> 后台打开页面 -> 原生底层输入与拖拽 -> 销毁空间
lino_rpc("space.create", {"name": "py-demo", "ephemeral": True, "isolation": True, "device": "random"})
lino_rpc("tab.open", {"url": "https://example.com", "focus": False})
lino_rpc("act.run", {
    "steps": [
        {"op": "hover", "selector": "a"},
        {"op": "drag_xy", "from_x": 100, "from_y": 200, "to_x": 320, "to_y": 200, "steps": 16, "duration_ms": 220}
    ]
})
lino_rpc("space.close")
```

---

## 5. 无 Xcode 本地编译、签名与回滚指南

当前机器环境为 macOS `x86_64` + Command Line Tools（Swift 6.3.3，未安装完整 Xcode，因此无 `SwiftDataMacros` / `PreviewsMacros` 编译插件）。项目已做完整无宏化 SwiftPM 适配：

### 5.1 关键工程改造文件

- `Package.swift`：SwiftPM 6.0 构建清单（Swift 5 语言模式），链接 `Sparkle`、`Inject`、`SafariConverterLib`（`>= 4.3.4`）、`FaviconFinder` 与静态库 `lino/Resources/lib/liblino_cable.a`。
- **SwiftData 模型手动展开**（100% 兼容既有 `LinoData.sqlite`）：
  - `TabContainer.swift`、`Tab.swift`（保留上游 `TabWeakRefs` 弱引用盒 + 后台 `retainedLiveTabs` 强引用防回收）、`Folder.swift`、`History.swift`、`Download.swift`：手动实现 `PersistentModel` + `Observable`，并在 `init` 中统一使用 `_$backingData.setValue(forKey:to:)` 初始化属性与关系数组。
  - `lino/Core/Utilities/SwiftDataPredicates.swift`：手工构造 `Foundation.PredicateExpressions` 替代 `#Predicate` 宏（含 180 天历史自动清理 `historyOlderThan`）。
- **热路径与资源同步保障**：
  - `scripts/build-and-install-local.sh` 自动同步 `WebScripts/*.js`（含 `ddg-content-scope-fingerprint.js`、`duckduckgo-autofill.js`）、`AdBlock/*`（`extended-css.min.js`、`scriptlets.corelibs.json.gz`）、`Localizable.xcstrings` 编译生成的 `.lproj/Localizable.strings` 及 `Info.plist` 版本号。

> [!WARNING]
> 若后续新增或修改 SwiftData 模型类的 `init` 方法，务必使用 `_$backingData.setValue(forKey: \.prop, to: value)` 进行初始化（特别是 `[Tab]` / `[Folder]` 等一对多关系属性），不可在 `init` 中直接调用 `setValue(forKey:to:)`，否则 SwiftData 首次读取未落盘关系时会触发 Optional 强转崩溃。

### 5.2 一键编译与静默安装

修改源码后，直接执行：

```bash
/Users/jeff/Documents/lino/scripts/build-and-install-local.sh
```

### 5.3 紧急回滚方法

如需恢复到任意一次升级前的二进制版本（保留当前数据仅回滚程序）：

```bash
LATEST_BAK=$(ls -dt "$HOME/Library/Application Support/Lino"/lino-upgrade-backup-* | head -n 1)
pkill -TERM -x Lino || true
sleep 1
cp "$LATEST_BAK/Lino.orig" /Applications/Lino.app/Contents/MacOS/Lino
cp "$LATEST_BAK/lino-agent.orig" /Applications/Lino.app/Contents/Helpers/lino-agent
cp "$LATEST_BAK/Info.plist.orig" /Applications/Lino.app/Contents/Info.plist 2>/dev/null || true
codesign --force --deep --sign - \
  --entitlements /Users/jeff/Documents/lino/lino/Info/lino-unsigned.entitlements \
  /Applications/Lino.app
open -g -a /Applications/Lino.app
```
