# 把 ios-mcp 的「操作手机」能力移植到 OpenDebug

> 结论先行：**能移植，而且架构天然对齐**。ios-mcp 的服务端就活在 SpringBoard 进程里，你的 ODebug tweak 也活在 SpringBoard 里，所以 HID 注入、截图、剪贴板、AX 查询这些「必须在 UI 进程里做」的能力可以直接搬，不需要额外提权、不需要跨进程通道。
>
> **建议只搬「能力层」，不搬 MCP/HTTP 层**：保留你现有的 `AUTH <token> !cmd` 文本控制台 + `__ODEBUG_END__` 结束标记协议，把 ios-mcp 的 46 个工具重写成 `!` 命令。**第一批只做 P0（触摸+按键）**，约 600 行代码就能跑通闭环。

---

## 0. 复刻结果

| 项 | 值 |
|---|---|
| 源码位置 | `/Users/tanyou/Desktop/1study_ios_tweak/ios-mcp`（完整 git 仓库，origin = witchan/ios-mcp） |
| 版本 | 1.2.8，46 个 MCP 工具 |
| 自有代码量 | 约 20950 行（`MCPServer.m` 4824 / `MCPAXNodeSource.m` 3155 / `AppManager.m` 2527 …） |
| 目标项目 | `/Users/tanyou/Desktop/1study_ios_tweak/OpenDebug`（ODebug 1.0.193，roothide arm64e） |

---

## 1. ios-mcp 项目结构分析

### 1.1 进程模型（最关键的一点）

```
iOS MCP deb
├─ tweak: ios-mcp.dylib   ← Filter 只写 com.apple.springboard，只注入 SpringBoard
│    └─ MCPServer（HTTP + JSON-RPC 2.0，默认 :8090，无认证）
│         └─ 各能力 Manager（全部在 SpringBoard 进程内直接调私有 API）
└─ 辅助可执行文件（只在「装包/读日志/提权/OCR」时才用）
     mcp-root / mcp-logreader / mcp-ocr-worker / mcp-appinst / mcp-ldid / mcp-roothelper
```

证据：
- [ios-mcp.plist](file:///Users/tanyou/Desktop/1study_ios_tweak/ios-mcp/ios-mcp.plist)：`Filter = { Bundles = ( "com.apple.springboard" ); }`
- [Tweak.x:192](file:///Users/tanyou/Desktop/1study_ios_tweak/ios-mcp/Tweak.x#L192) 构造函数里 `ios_mcp_is_springboard_process()` 才起服务
- [MCPServer.m:951](file:///Users/tanyou/Desktop/1study_ios_tweak/ios-mcp/MCPServer.m#L951) 裸 socket + accept 循环；[MCPServer.m:1999](file:///Users/tanyou/Desktop/1study_ios_tweak/ios-mcp/MCPServer.m#L1999) 只处理 `initialize` / `tools/call`

### 1.2 分层结构

| 层 | 文件 | 作用 | 移植价值 |
|---|---|---|---|
| 传输层 | `MCPServer.m`(4824) `MCPLogger.m` | HTTP、JSON-RPC、46 工具 schema、锁屏守卫、工具分发 | **不搬**，用你的 4321 控制台替代 |
| 触控/按键 | `HIDManager.m`(551) `IOHIDPrivate.h`(249) | IOHID 事件注入：tap/swipe/longPress/doubleTap/drag/音量/电源/Home/静音 | ★★★ 直接搬 |
| 截图 | `ScreenManager.m`(651) | 三路 fallback 截图、屏幕几何/朝向、设备锁屏状态 | ★★★ 直接搬（可裁剪） |
| 文字输入 | `TextInputManager.m`(559) | IOHID Unicode 事件 + `BKSHIDEventSendToProcess` 兜底 + ASCII 键盘事件 | ★★★ 直接搬 |
| 剪贴板 | `ClipboardManager.m`(422) | UIPasteboard + 直接读 pasteboard 缓存文件兜底 | ★★ 搬主体 |
| App 管理 | `AppManager.m`(2527) | LSApplicationWorkspace 启动/列出、FBSSystemService 杀进程、openURL、装/卸载 | ★★ 搬启动/杀/URL，装卸载不建议 |
| 无障碍树 | `MCPAXNodeSource.m`(3155) `MCPAXAttributeBridge.m`(1940) `MCPAXRemoteContextResolver.m`(1194) `AccessibilityManager.m`(1072) `MCPUIElementSerializer.m`(546) `MCPUIElementsFacade.m`(186) `AXPrivate.h` | AXRuntime/AccessibilityUtilities/VoiceOver 预热、跨进程 AX 树、点命中、序列化 | ★ 最后做，或先做简化版 |
| OCR | `OCRManager.m` `VisionOCREngine.m` `PaddleOCRManager.m` `mcp-ocr-worker/` | Vision + PaddleOCR 离线引擎（独立进程） | ☆ 可选 |
| 文件/日志 | `FileSystemManager.m` `LogManager.m` `mcp-logreader/` | 目录/读写、实时 syslog、崩溃日志 | ☆ 你已有 `!ls/!cat`；日志需额外 entitlement |
| 设置 | `prefs/` `IOSMCPPreferences.h` | 开关/端口/语言 | **不搬**，你的设置页已有令牌+注入列表 |
| 打包 | `Makefile` `build.sh` `AppSync/` `mcp-*` | theos rootful/rootless/roothide 三套 + AppSync 全家桶 | 只借 Makefile 的框架列表 |

### 1.3 关键实现要点（移植时的真实依据）

**触控注入**（`HIDManager.m`）
- 固定 senderID `0x8000000817319372`（第 16 行），`IOHIDEventSystemClientCreate` + `IOHIDEventSystemClientDispatchEvent`（55、158 行）
- 父事件 `IOHIDEventCreateDigitizerEvent` + 子事件 `IOHIDEventCreateDigitizerFingerEvent`，靠 `IOHIDEventAppendEvent` 拼多指（197、227 行）
- 私有整数字段：父 `0xb0019=1`、`0x4=1`、`0xb0007=0x23`、`0xb0008=1`、`0xb0009=1`（251-281 行）；子事件浮点 `0xb0014/0xb0015=0.04`（214-215 行）
- **tap 必须分三段发，每段间隔 50ms**（第 21 行 `kIOSMCPTapPhaseDelayUs`，298-310 行）。快速连发会被合并，`UISwitch` 这类控件收不到
- 坐标按 `UIScreen.fixedCoordinateSpace` 归一化（164-172 行），不是当前朝向的 bounds
- 长按实现成「原地不动的 swipe」（381-390 行），比 began+hold 更稳

**截图**（`ScreenManager.m`）
- 三路 fallback：`_UICreateScreenUIImage` → `UIWindow.createScreenIOSurface` + `UICreateCGImageFromIOSurface` → `CARenderServerCaptureDisplay`（124-128、346-380、438-445 行）
- 图片会降采样到「1 像素 = 1 屏幕点」，保证截图量出的坐标可以直接喂给 tap（69-80 行）
- `deviceInteractionState` 提供 `locked` / `screen_on`，MCPServer 用它做锁屏守卫（[MCPServer.m:2771](file:///Users/tanyou/Desktop/1study_ios_tweak/ios-mcp/MCPServer.m#L2771)）

**文字输入**（`TextInputManager.m`）
- 首选 `IOHIDEventCreateUnicodeEvent`（UTF16LE）→ 支持中文；不可用时 `BKSHIDEventSendToProcess` 直发前台 pid（150-268 行）
- 两者都没有才退到 ASCII 键盘事件映射（543 行起）

**AX 树的真实坑**（`MCPAXNodeSource.m` 746-842 行注释原文）
- 需要先「预热」VoiceOver/AXRuntime（`AccessibilityManager.m:305` 的 `_AXDevicePrimeDisplayManager`、`AXUIClient`）
- **iOS 14 上第三方复杂 App 的深层遍历会卡死在 AXRuntime/UIAccessibility 里，把 SpringBoard 拖死** → 原版强制 `maxDepth≤2 / maxElements≤50` 的浅遍历护栏
- iOS 15 还有单独的 snapshot guard（825-842 行）

---

## 2. OpenDebug 现状对照

| 项 | OpenDebug 现状 | 证据 |
|---|---|---|
| 进程内控制台 | 4321，`AUTH <token> !cmd`，`__ODEBUG_END__` 结束标记 | `TANDebugConsole.m:823` `TANDebugConsoleEvaluateCommand`、`:327` `tan_sendRsp`、`:1748` accept 循环 |
| 常驻服务 | odebugd 4322，root，安全模式可用 | `control` 1.0.193、`layout/usr/share/odebugd/odebugd.ent` |
| 注入范围 | Filter = SpringBoard + 用户选中 App | `Tweak.xm:30` `%ctor` |
| 已有调试能力 | `!vc/!vcapp/!front/!class/!ivars/!mem/!ls/!cat/!plist/!apps/!bundle/!icon/!dump/!run/!ps/!notify/!hook/!re/!safe/!ureboot` | `TANDebugConsole.m` 分支列表 |
| **缺口（本次要补的）** | **触摸/滑动/长按、硬件键、截图、剪贴板、文字输入、App 启动/杀、AX 元素树、OCR、亮度音量** | 全仓库 grep：无 `IOHID`、无 `screenshot`、无 `UIPasteboard`、无 `AXUIElement` |

**结论**：两边都跑在 SpringBoard，且 OpenDebug 已经有「命令分发 + 响应 + 设置页 + 安全模式 + roothide 适配」，只缺能力层。移植时**只写新文件 + 在 `TANDebugConsoleEvaluateCommand` 加分支**，不动现有逻辑。

---

## 3. 能力移植分级

| 等级 | 能力 | 工作量 | 风险 | 说明 |
|---|---|---|---|---|
| A 直接可用 | tap / swipe / longPress / doubleTap / drag、6 个硬件键 | 小（~600 行，几乎 1:1） | 低 | SpringBoard 内已具备 HID 权限，无需 entitlement |
| A 直接可用 | 截图、屏幕信息/朝向、锁屏状态 | 小（~300 行裁剪版） | 低 | 只留 `createScreenIOSurface` + `CARenderServerCaptureDisplay` 两路 |
| B 需小改造 | 剪贴板读写 | 小 | 低 | 直接 UIPasteboard，文件兜底可不要 |
| B 需小改造 | 文字输入（中文） | 中（~560 行） | 中 | 依赖 `IOHIDEventCreateUnicodeEvent` 私有符号，必须保留降级链 |
| B 需小改造 | App 启动 / 杀 / openURL | 小（抽 3 个方法即可） | 中 | `LSApplicationWorkspace` 在 SB 内可用；`FBSSystemService` 杀 App 用 `terminateApplication:` |
| C 高风险 | AX 元素树 / 按文本点击 / 等元素 | 大（~6000 行） | **高** | 需 AXRuntime 预热；遍历过深会把 SpringBoard 卡死（原版有 iOS14/15 护栏） |
| D 不建议 | install_app / uninstall_app | — | 高 | 依赖 AppSync Unified 两个 dylib + appinst + ldid + roothelper 全家桶，且会改签名/重启 SB |
| D 不建议 | run_command / 文件读写 / 日志 | — | — | 你已有 `!run` / `!ls` / `!cat` / 4322 root 通道；`get_syslog` 还需 `com.apple.private.logging.stream` 单独签名进程 |
| D 可选 | OCR（Vision / PaddleOCR） | 中 | 中 | Paddle 要独立 worker 进程，和 odebugd 冲突不大但包体 +30MB |

---

## 4. 目标架构

```
OpenDebug (roothide, 1.0.193)
├─ Tweak.xm                    ← 不改（仍只 SpringBoard 起控制台）
├─ TANDebugConsole.m           ← 只在 TANDebugConsoleEvaluateCommand 加分支
│    └─ 新增能力层（全部新文件，放仓库根目录，和现有 .m 平级）
│         ODHIDManager.{h,m}        触控 + 硬件键（搬 HIDManager）
│         ODScreenManager.{h,m}     截图 + 屏幕几何 + 锁屏状态（搬 ScreenManager 裁剪版）
│         ODTextInputManager.{h,m}  Unicode 输入 + 键盘事件（搬 TextInputManager）
│         ODClipboardManager.{h,m}  剪贴板（搬 ClipboardManager 主体）
│         ODAppControl.{h,m}        启动/杀/openURL（从 AppManager 抽 3 个方法）
│         ODAXManager.{h,m}         AX 树（P3，先简化版）
├─ odebugd.m                   ← 不改
└─ Settings/                   ← 可选加一个「手机操作」开关组
```

**三条硬规则**
1. 能力层只在 SpringBoard 进程初始化（`%ctor` 的 `isSB` 分支），避免被注入的目标 App 里重复起 HID 客户端。
2. 命令执行在后台队列（现有 accept 线程就是后台），HID 自己再串行队列；**凡是要读 UIKit/AX 的（屏幕几何、剪贴板、AX）必须 `dispatch_sync(main)`**，和 ios-mcp 的写法一致。
3. 所有交互类命令前置「锁屏守卫」，防止在锁屏状态误触唤醒设备（搬 `MCPServer.m:2771` 的逻辑）。

---

## 5. 命令协议设计（`!` 前缀，与现有风格一致）

| 新增命令 | 对应 ios-mcp 工具 | 参数 | 返回 |
|---|---|---|---|
| `!screen` | get_screen_info | — | 宽高/scale/朝向/locked/screen_on |
| `!shot [路径]` | screenshot | 可选输出路径，默认 `/tmp/odeshot.jpg` | 只回路径 + 尺寸（**不要回 base64**，文本控制台塞不下，配合 `!dump` 式 scp 拉取） |
| `!tap <x> <y>` | tap_screen | 点为单位的屏幕坐标 | ok / 失败原因 |
| `!swipe <x1> <y1> <x2> <y2> [ms]` | swipe_screen | 默认 300ms | ok |
| `!long <x> <y> [ms]` | long_press | 默认 500ms | ok |
| `!dbl <x> <y>` | double_tap | — | ok |
| `!drag <x1> <y1> <x2> <y2> [holdMs] [moveMs]` | drag_and_drop | 直线拖 | ok |
| `!key home\|power\|volup\|voldown\|mute` | press_home/power/volume_*/toggle_mute | — | ok |
| `!wake` | wake_and_home | — | ok（灭屏 Power→Home；亮屏 Home×2） |
| `!input <文本>` | input_text | 支持中文 | ok |
| `!type <文本>` | type_text | 逐字 | ok |
| `!pb` / `!pb set <文本>` | get/set_clipboard | — | 内容 / ok |
| `!launch <bundleId>` | launch_app | 等到真正前台再返回 | ok / 超时 |
| `!kill <bundleId>` | kill_app | — | ok |
| `!open <url>` | open_url | http/tel/prefs: | ok |
| `!bright [0-1]` | get/set_brightness | 无参=读 | 值 |
| `!vol [0-1]` | get/set_volume | 无参=读 | 值 |
| `!ui [depth] [max]` | get_ui_elements | 默认 depth=2 max=50 | 树文本/JSON |
| `!uiat <x> <y>` | get_element_at_point | — | 元素信息 |
| `!tapui <文本>` | tap_element | 本地实现：查树→匹配→算中心点→`!tap` | ok |
| `!wait <文本> [秒]` | wait_for_element | 轮询 0.5s | 出现/超时 |

已有命令直接复用，不重复实现：`!apps`（list_apps）、`!ps`（list_running_apps）、`!front`（get_frontmost_app）、`!bundle`（get_app_info）、`!sys`（get_device_info）、`!ls/!cat/!plist`（文件）、`!run`（Shell）。

---

## 6. 分阶段实施与验收

### P0 · 触控与按键（先做这个）
**改动**：新增 `ODHIDManager.{h,m}`（搬 `HIDManager.m` + `IOHIDPrivate.h`，改前缀）；`TANDebugConsole.m` 加 `!tap/!swipe/!long/!dbl/!drag/!key/!wake` 分支；`Makefile` 的 `ODebug_FILES` 加新文件、`ODebug_FRAMEWORKS` 加 `IOKit`。

**验收（真机）**
1. `!tap` 点到设置图标能打开设置 → 证明点命中、坐标系正确
2. `!swipe` 在桌面左右滑能翻页 → 证明连续 move 生效
3. `!long` 长按桌面图标能进抖动编辑态 → 证明长按判定成立
4. `!key home` / `!key volup` 有真实响应
5. 截图对照：对同一控件分别测 `!tap` 与手点，位置偏差 ≤ 1 个图标宽度

### P1 · 截图 + 屏幕信息 + 剪贴板
**改动**：`ODScreenManager.{h,m}`（裁剪：只留两路 fallback + 几何 + 锁屏状态）、`ODClipboardManager.{h,m}`；命令 `!screen/!shot/!pb`。

**验收**：`!shot` 生成的 jpg 与真机屏幕一致、分辨率=逻辑分辨率；旋转后 `!screen` 朝向正确且 `!tap` 仍能点中；`!pb` 与系统剪贴板互通。

### P2 · 文字输入 + App 控制 + 亮度音量
**改动**：`ODTextInputManager.{h,m}`、`ODAppControl.{h,m}`；命令 `!input/!type/!launch/!kill/!open/!bright/!vol`。

**验收**：`!input "中文测试123"` 能在备忘录落地（验证 Unicode 事件链）；`!launch com.apple.Preferences` 后 `!front` 立即显示该 App；`!kill` 后 App 真退出；`!bright 0.2` 屏幕实际变暗。

### P3 · AX 元素树（分两步，风险最高）
**第一步（简化版，建议先上）**：只实现 `AXUIElementCreateApplication(frontPid)` → 读 `kAXChildrenAttribute` 到 depth=2 / 50 节点，输出「类名 + label + frame」，不做位置命中、不做 VoiceOver 预热。够支撑 `!tapui` / `!wait`。
**第二步（可选）**：需要更完整时才搬 `MCPAXNodeSource`/`MCPAXAttributeBridge` 全套 + VoiceOver 预热。

**验收**：在微信/设置里 `!ui` 能列出可点元素；`!tapui 登录` 能点到；连续执行 20 次不引起 SpringBoard 卡顿或 respring。

---

## 7. 必踩的坑（按源码证据列出）

| # | 坑 | 证据 | 应对 |
|---|---|---|---|
| 1 | tap 三段事件发太快被合并，开关类控件点不动 | `HIDManager.m:21` 50ms、298-310 | 保留 50ms 相位间隔，不要"优化"掉 |
| 2 | 坐标用了当前朝向 bounds → 横屏点偏 | `HIDManager.m:65-67` | 一律 `fixedCoordinateSpace` + 归一化 |
| 3 | 私有字段漏设 → 事件被系统丢弃 | `HIDManager.m:251-281`、`0xb0014/0xb0015` | 原样照抄字段号，不要改 |
| 4 | 截图取 `UIScreen.scale` 导致坐标对不上 | `ScreenManager.m:69-80` | 用「1 像素=1 点」降采样 |
| 5 | 中文输入只走键盘事件打不出来 | `TextInputManager.m:150-268` | Unicode 事件优先，`BKSHIDEventSendToProcess` 兜底，最后才 ASCII |
| 6 | AX 深遍历把 SpringBoard 卡死（iOS14/15） | `MCPAXNodeSource.m:797-842` | depth≤2、elements≤50，先浅后深 |
| 7 | 锁屏状态下发了 tap → 设备被唤醒/误操作 | `MCPServer.m:2771` | 移植锁屏守卫，交互命令前先查状态 |
| 8 | roothide 路径差异 | `MCPServer.m:481`、`AppManager.m:315` | 需要路径的地方（剪贴板缓存）走 `jbroot()`；HID/截图不涉及路径 |
| 9 | 和 ios-mcp 同时装 → 两套 HID 抢事件、测不出真假 | 两边都注入 SpringBoard | **测试前必须只留一套**（你之前踩过同机多套注入） |
| 10 | 控制台是行协议，base64 大图会撑爆缓冲 | `TANDebugConsole.m:327` | 截图落文件 + scp，参考现有 `!dump` |

---

## 8. 构建改动（草案，实际落地时再改）

```make
# OpenDebug/Makefile
ODebug_FILES = Tweak.xm TANDebugConsole.m TANDebugVCDump.m TANHookConsole.m \
               TANSafeMode.m TANReverseEvidence.m \
               ODHIDManager.m ODScreenManager.m ODClipboardManager.m \
               ODTextInputManager.m ODAppControl.m ODAXManager.m
ODebug_FRAMEWORKS = UIKit CoreGraphics IOKit QuartzCore
```

- 保持 `ODebug_LDFLAGS += -undefined dynamic_lookup`（私有符号 `IOHIDEventCreate*`、`UICreateCGImageFromIOSurface`、`LSApplicationWorkspace` 全靠它运行时解析）
- tweak 不需要新增 entitlement（跑在 SpringBoard 里）；**不要**把截图/HID 挪到 odebugd（LaunchDaemon 没有 WindowServer 会话）
- 包依赖不变（`mobilesubstrate`）

---

## 9. 明确不移植的项（含理由）

| 项 | 理由 |
|---|---|
| MCP HTTP/JSON-RPC 层、tools schema | 与 OpenDebug 的 `!` 命令协议重复；且 ios-mcp 无认证，你的控制台有 token |
| `install_app` / `uninstall_app` | 要打包 AppSync 两个 dylib + `mcp-appinst` + `mcp-ldid` + `mcp-roothelper`，会改签名并重启 SB，风险与收益不成正比 |
| `run_command` / 文件读写 / 崩溃日志 | 已有 `!run`/`!ls`/`!cat`/4322 root 通道 |
| `get_syslog` | 需要 `mcp-logreader` 单独签三份日志 entitlement，属独立能力 |
| 设置页 / 二维码 / 多语言 | OpenDebug 设置包已成型 |
| 首选项域、端口、自启策略 | 保持 OpenDebug 现有 4321/4322 模型 |

---

## 10. 风险与回滚

- **每个阶段独立可回滚**：新文件全部是新加的 `.m/.h`，命令分支加在文件尾部；出问题直接 `git checkout` 或注释分支即可回到 1.0.193 行为。
- **P0 之后立刻做「误触保护」**：锁屏守卫 + `!safe on` 仍可用（新命令不写安全标记，不影响安全模式）。
- **AX 阶段单独发版**：先在 1.0.194 只带 P0，验证稳定后再叠 P1/P2，避免一次性引入大改动。
- **真机测试顺序**：先 `!screen`（只读）→ `!tap` → `!swipe` → `!input` → `!ui`，每步用截图取证，不靠日志数值推断。

---

## 11. 下一步（等你确认）

1. 是否按「只搬能力层、保留 `!` 命令协议」的方案走（我推荐这个）；
2. P0 是否现在就开始落地（新增 2 个文件 + 7 条命令 + Makefile 一行）；
3. AX 是否接受「先简化版（depth≤2/50 节点）」而不是一次性搬 6000 行。

确认后我按 P0 → P1 → P2 → P3 顺序改 `OpenDebug`，每批跑 `./build_all.sh` 并给出改动文件与对应 ios-mcp 源证据。
