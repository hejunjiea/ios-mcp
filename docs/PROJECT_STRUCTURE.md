# 项目结构指南（小白版）

> 一句话理解这个项目：**一个注入 SpringBoard 的越狱插件，把手机能力做成 HTTP JSON-RPC 服务，再附带设置界面、几个独立小工具和第三方库。**

---

## 1. 整体目录树

```
ios-mcp/
├── src/                            ← 主插件源码，按功能模块分类
│   ├── core/                       ← 插件入口、HTTP / JSON-RPC 服务
│   ├── common/                     ← 日志、子进程、共享偏好
│   ├── accessibility/              ← 无障碍查询、AX 工具链、元素序列化
│   ├── input/                      ← 触摸、按键、文字输入
│   ├── screen/                     ← 截图与屏幕信息
│   ├── clipboard/                  ← 剪贴板
│   ├── apps/                       ← App 管理
│   ├── filesystem/                 ← 文件读写
│   ├── logs/                       ← 设备系统日志与崩溃日志
│   ├── ocr/                        ← OCR 路由与引擎接口
│   └── private/                    ← 苹果私有 API 头文件
├── prefs/                          ← 设置界面（iOS 设置里那一页）
├── AppSync/                        ← 让系统接受「未签名 App」的子系统
├── mcp-ocr-worker/                 ← 独立 OCR 进程（PaddleOCR）
├── mcp-root/                       ← setuid root 提权小工具
├── mcp-roothelper/                 ← TrollStore 安装辅助工具
├── mcp-ldid/                       ← 命令行签名工具封装
├── mcp-logreader/                  ← 系统日志读取工具
├── third_party/                    ← 第三方源码与模型（ldid / paddleocr / procursus-sdk）
├── scripts/                        ← 构建、下载、发布脚本
├── tests/                          ← 自动化测试
├── docs/                           ← 文档
├── assets/ postman/ screenshots/   ← 图片、接口集合、截图素材
└── 构建/打包文件                    ← Makefile build.sh control ios-mcp.plist
```

---

## 2. 主插件源码（`src/`）

这些文件最终被编译成一个 dylib：`ios-mcp.dylib`，注入到 SpringBoard。

下列表格使用文件简称；入口在 `src/core/`，通用组件在 `src/common/`，AX 文件在 `src/accessibility/`，OCR 文件在 `src/ocr/`，私有 API 声明在 `src/private/`；其余 Manager 位于目录树中对应的功能模块。`control` 和 `ios-mcp.plist` 是打包配置，仍保留在根目录。

本次只调整源码位置和引用路径，不删除源码、第三方依赖、模型、安装包或本地构建资料。现有独立子项目保持原位。

### 2.1 入口与核心（最该先看）

| 文件 | 作用 | 小白理解 |
|---|---|---|
| `Tweak.x` | 插件入口，SpringBoard 加载时启动服务器；监听开关偏好 | 「开机按钮 + 总开关」 |
| `MCPServer.m/.h` | HTTP + JSON-RPC 服务器（全项目最大，约 4800 行）；所有工具的分发都在这里 | 「总机 + 接线员」 |
| `ios-mcp.plist` | 注入过滤器：只注入 `com.apple.springboard` | 「告诉系统把插件装进哪个进程」 |
| `control` | deb 包的元数据（包名、版本、依赖） | 「包裹上的快递单」 |

> 看代码建议顺序：`Tweak.x` → 在 `MCPServer.m` 里搜工具 `name` → 跳到对应的 `executeXxx` 方法。

### 2.2 八个功能模块（Manager）

命名规则统一：`XxxManager.m/.h` = 管 Xxx 的功能。

| 文件 | 管什么 | 对应 MCP 工具 |
|---|---|---|
| `HIDManager.m` | 模拟触摸/按键（底层 IOKit 注入） | `tap_screen` / `swipe_screen` / `press_home` 等 |
| `ScreenManager.m` | 截屏、屏幕尺寸/方向 | `screenshot` |
| `ClipboardManager.m` | 读/写剪贴板 | `get_clipboard` / `set_clipboard` |
| `AppManager.m` | 启动/关闭/安装/卸载 App | `launch_app` / `install_app` / `list_apps` |
| `AccessibilityManager.m` | 无障碍树查询（UI 元素） | `get_ui_elements` / `tap_element` |
| `TextInputManager.m` | 输入文字 | `input_text` |
| `FileSystemManager.m` | 读写设备文件 | `read_file` / `write_file` / `list_dir` |
| `LogManager.m` | 崩溃日志、系统日志 | `get_syslog` / `get_crash_logs` |

### 2.3 无障碍（AX）工具链

`AccessibilityManager.m` 只是门面，真正干活的是下面这组 `MCPAX*` 文件：

| 文件 | 作用 |
|---|---|
| `MCPAXQueryContext.m` | 描述「当前查哪个 App / 哪个窗口」 |
| `MCPAXRemoteContextResolver.m` | 解析前台 App 的 AX 上下文（跨进程） |
| `MCPAXNodeSource.m` | AX 树抓取 + 节点序列化（最大的辅助文件） |
| `MCPAXAttributeBridge.m` | 安全地读取 AX 属性 |
| `MCPUIElementSerializer.m` | 把节点转成 JSON 给调用方 |
| `MCPUIElementsFacade.m` | 对外统一封装 |
| `MCPAXGeometry.h` | 坐标换算（竖屏/横屏） |
| `AXPrivate.h` / `SpringBoardPrivate.h` | 苹果私有 API 的声明（没有公开头文件，手写声明才能调） |

### 2.4 OCR（文字识别）

| 文件 | 作用 |
|---|---|
| `OCRManager.m` | OCR 总入口，决定用哪个引擎 |
| `VisionOCREngine.m` | 苹果系统自带 Vision 引擎 |
| `PaddleOCRManager.m` | 通过独立 worker 进程跑 PaddleOCR |
| `MCPOCRRequestContext.m` | 管理单次 OCR 请求的参数（区域、语言等） |

> 为什么搞独立进程？ONNX Runtime + OpenCV 体积大、依赖重，不能塞进 SpringBoard，所以做成 `mcp-ocr-worker` 子进程，完成就退出。

### 2.5 工具类

| 文件 | 作用 |
|---|---|
| `MCPLogger.m` | 日志系统（受设置里「Debug 日志」开关控制） |
| `MCPProcessUtil.m` | 启动子进程、超时杀死、抓输出 |
| `IOSMCPPreferences.h` | 偏好键名常量（开关、端口、sudo 密码） |
| `IOHIDPrivate.h` | IOKit 触控私有 API 声明 |

---

## 3. 设置界面 `prefs/`

编译成一个 `.bundle`，出现在 iOS「设置」App 里。

| 文件 | 作用 |
|---|---|
| `IOSMCPRootListController.m` | 设置页主控制器（开关、端口、日志分享等） |
| `IOSMCPQRCodeCell.m` | 二维码单元格 |
| `IOSMCPLocalization.m` | 多语言支持 |
| `Resources/Root.plist` | 设置页布局定义（哪些开关、什么顺序） |
| `Resources/*.lproj/Localizable.strings` | 中/英/繁文案 |
| `Resources/icon*.png`、`wechat_qr.jpg` | 图标、二维码图片 |
| `entry/ios-mcp.plist` | 告诉系统设置入口挂在哪 |

---

## 4. 独立子项目（每个单独编译成一个文件）

这些不是注入插件，而是独立可执行文件或 dylib，通过 `build.sh` 里的子项目构建一起产出。

| 目录 | 产物 | 干什么用 |
|---|---|---|
| `AppSync/` | `mcp-appsync-installd.dylib` + `mcp-appsync-frontboard.dylib` | 让系统接受并运行未签名 App（安装阶段 + 启动阶段信任覆盖） |
| `mcp-ocr-worker/` | `/usr/libexec/ios-mcp/mcp-ocr-worker` | 真正跑 PaddleOCR 推理的独立进程 |
| `mcp-root/` | `/usr/bin/mcp-root`（setuid root） | 受限提权工具：只允许白名单命令（dpkg、chmod、launchctl 等） |
| `mcp-roothelper/` | `/usr/bin/mcp-roothelper` | TrollStore RootHelper 封装，用于安装 |
| `mcp-ldid/` | `/usr/bin/mcp-ldid` | ldid 命令行封装（给 IPA 假签名） |
| `mcp-logreader/` | `/usr/bin/mcp-logreader` | 读系统实时日志（给 `get_syslog` 用） |

> `AppSync/` 内部：`AppSyncUnified-installd/`（安装阶段 hook）、`AppSyncUnified-FrontBoard/`（启动信任 hook）、`appinst/`（IPA 安装器）、`asu_inject/`（注入器）、`pkg-actions/`（装包脚本）。

---

## 5. 第三方依赖 `third_party/`

| 目录 | 内容 | 用途 |
|---|---|---|
| `ldid/` | ldid 源码（Mach-O 签名工具） | 给 IPA/二进制做假签名 |
| `paddleocr/` | `models/`（ONNX 模型）、`runtime/`（编译好的 ONNX+OpenCV 库）、`clipper/`、`dependencies.lock.json`、各 LICENSE | OCR 引擎 |
| `procursus-sdk/` | procursus 工具链头文件/SDK | roothide 交叉编译所需 |

`paddleocr/runtime/` 和 `models/*.onnx` 是本地生成/下载的产物，被 `.gitignore` 忽略，需要按 `docs/PADDLEOCR.md` 的流程重新获取和编译。

---

## 6. 构建与打包

| 文件 | 作用 |
|---|---|
| `Makefile` | 主构建文件：编译 dylib、设置 bundle、把各子项目产物摆进 deb |
| `build.sh` | 一键交互脚本：选 rootful / rootless / roothide，选正式包 / 测试包 |
| `control` | deb 包信息（版本、依赖等） |
| `ios-mcp.plist` | 主插件注入过滤器 |

### 常用命令

```sh
# 出 roothide 正式包
printf '3\n1\n' | ./build.sh

# 出 roothide 测试包（各组件日志开关分别控制）
printf '3\n2\n' | ./build.sh
```

---

## 7. 脚本与测试

**`scripts/` —— 开发/发布用**（不影响安装后的运行）

| 文件 | 作用 |
|---|---|
| `fetch_paddle_dependencies.py` | 下载并校验 PaddleOCR 所需的源码/模型 |
| `prepare_paddleocr.py` | 校验模型并生成字典 |
| `build_paddle_runtime.sh` | 编译 ONNX Runtime + OpenCV（iOS） |
| `build_paddle_worker_macos.sh` | 在 Mac 上编译 OCR worker（本地测试用） |
| `check_paddle_binaries.py` | 检查 OCR 二进制架构/版本/链接 |
| `rebuild_deb_preserving_metadata.py` | 重新打 deb 并保留元数据 |
| `submit_bigboss_update.py` | 提交到 BigBoss 源 |
| `test_ocr_unit.sh` | OCR 单元测试脚本 |

**`tests/` —— 自动化测试**

- Objective-C 单元测试：`*_test.m`（如 `ui_elements_facade_test.m`、`prefs_port_test.m`）
- Python 集成/设备测试：`*_test.py`（如 `install_routing_test.py`、`paddle_lifecycle_device_test.py`）
- JS 探针：`ocr_orientation_probe.js`

---

## 8. 文档与资源

| 文件/目录 | 作用 |
|---|---|
| `README.md` / `README_EN.md` | 项目说明（中/英） |
| `AGENTS.md` | 给 AI 编程助手看的 Git 提交流程/发布规范 |
| `THIRD_PARTY_NOTICES.md` | 第三方组件声明 |
| `docs/PADDLEOCR*.md` | PaddleOCR 构建、兼容性、多设备测试报告 |
| `docs/PROJECT_STRUCTURE.md` | 本文档 |
| `PORT_TO_OPENDEBUG.md` / `V2` | 移植记录 |
| `postman/` | 可直接导入 Postman 的接口集合与环境 |
| `assets/` | 封面图源文件（HTML/SVG/PNG） |
| `screenshots/` | 设置页截图 |

---

## 9. 数据流：一次调用怎么走

```
客户端 (curl / Postman / AI)
   │  HTTP POST /mcp  (JSON-RPC)
   ▼
MCPServer.m  ── 解析 method，找到 executeXxx
   ├─ tap_screen  → HIDManager.m → IOKit
   ├─ screenshot  → ScreenManager.m → UIKit 截图
   ├─ get_ui_elements → AccessibilityManager.m
   │                      └─ MCPAXNodeSource / MCPAXAttributeBridge / MCPUIElementSerializer
   ├─ ocr_screen → OCRManager.m
   │                 ├─ engine=vision → VisionOCREngine.m
   │                 └─ engine=paddleocr → PaddleOCRManager.m ──spawn──> mcp-ocr-worker
   ├─ install_app → AppManager.m → mcp-root → dpkg
   └─ run_command → MCPProcessUtil.m → /bin/sh
```

---

## 10. 改代码速查表

| 我想改… | 去看这个文件 |
|---|---|
| 加一个新的 MCP 工具 | `MCPServer.m`（`tools/list` 定义 + 对应 `executeXxx`） |
| 改触摸/点击行为 | `HIDManager.m` |
| 改 UI 元素抓取 | `AccessibilityManager.m` → `MCPAXNodeSource.m` |
| 改 OCR | `OCRManager.m` / `PaddleOCRManager.m` / `mcp-ocr-worker/PaddleOCR.mm` |
| 改设置页面 | `prefs/IOSMCPRootListController.m` + `prefs/Resources/Root.plist` |
| 改安装逻辑 | `AppManager.m` → `mcp-root/main.c` |
| 改打包/版本 | `Makefile` / `control` / `build.sh` |
