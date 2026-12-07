# DeskSnap — macOS 桌面工作区快照工具

像虚拟机快照一样管理你的 macOS 工作现场：一键捕获当前打开的浏览器标签页、访达 / QSpace Pro 文件夹、VS Code / Cursor / Antigravity / PyCharm 项目、WPS / PDF Expert / Office 文档与终端目录，支持自由勾选单个窗口/标签页、一键收起（隐藏 / 关窗 / 退出）与一键原样恢复（含窗口位置与大小）。

## 核心功能

- **精细到单窗口 / 单标签页的捕获（`⌘⇧S`）**：以可折叠树形视图列出当前桌面正在工作的软件、窗口与标签页，支持例如“3 个访达窗口里只选 2 个”或精准选择指定浏览器/文档标签。
- **三种工作区关闭模式**：
  1. **单纯隐藏窗口**：瞬间隐藏/最小化，保留网页登录态与编辑进度，下次一键唤回不重复打开；
  2. **关闭窗口但不退出软件**：精准关闭属于当前工作区的网页标签、文件夹、代码窗口与文档标签页，不影响同一软件下其它无关窗口；
  3. **直接退出相关软件（`⌘Q`）**：当检测到软件仍有工作区之外的窗口/标签页时，自动弹出多软件冲突确认列表，支持逐项决定“无视其它直接退出”或“只关对应窗口”，并支持记住各软件默认策略。
- **一键恢复打开（`⌘⇧O`）与窗口布局还原**：自动唤回已打开窗口或重新展开全部工作项，并还原各窗口捕获时的位置与大小（多显示器拔插自动防越界回落主屏）。
- **一键切换工作区**：从当前工作区一键收起并切换到另一个工作区。
- **原生轻量体验**：
  - 磨砂玻璃（`NSVisualEffectView`）原生 macOS 界面，零后台定时轮询，空载 CPU ≈ 0%；
  - 支持在菜单栏常驻、程序坞显示或双隐藏静默模式间实时切换；
  - 支持在设置中自定义全局唤起快捷键（默认 `⌥⌘D`）；
  - 支持开机自启动（`SMAppService` + 用户 LaunchAgent 兜底）；
  - 支持工作区侧边栏/详情页双击原位重命名、右键重命名，以及拖拽本地文件/文件夹/链接构建虚拟资料区。

## 已原生适配的应用

| 类别 | 支持应用 | 能力说明 |
| :--- | :--- | :--- |
| **浏览器** | Google Chrome、Safari、Chromium、Edge、Brave、Arc、**Cra**、**豆包**、Dia、Comet、Vivaldi、Opera（支持 `.sdef` 自动发现） | 按窗口分组捕获活跃标签页（Cra/Arc 自动排除侧边栏收藏与固定书签），恢复时还原多窗口布局，关闭时精准关闭对应标签页 |
| **文件管理器** | 访达 (Finder)、**QSpace Pro** | 捕获与恢复所有打开的文件夹路径（QSpace Pro 支持多窗格多标签及远程路径），按标签/窗口精准关闭 |
| **代码编辑器 / IDE** | VS Code、**VS Code - Insiders**、Cursor、Windsurf、VSCodium、**Antigravity**、PyCharm / JetBrains | 捕获项目目录与 `.code-workspace`，恢复时保留编辑器内置标签页状态，优雅关闭对应项目窗口 |
| **文档与笔记** | **WPS Office**（含多标签与云文档）、**PDF Expert**（全量多标签）、预览、Microsoft Word / Excel / PowerPoint、Typora、Pages / Keynote / Numbers、TeXShop、Obsidian | 精准捕获所有打开的文档标签页，批量一键恢复并还原窗口位置；关闭 PDF Expert 全部标签后自动收起空白主页窗 |
| **终端** | iTerm2、系统终端 (Terminal) | 捕获每个会话当前工作目录（`cwd`），恢复时自动 `cd` 到原目录 |
| **其它通用应用** | 任意常规 macOS 应用 | 按独立窗口枚举、勾选、隐藏、关闭与唤回 |

## 安装方式（DMG）

1. 前往本仓库右侧 **Releases** 下载最新的 `DeskSnap-<version>-macos-arm64.dmg`；
2. 双击打开 `.dmg`，将 `DeskSnap.app` 拖入 `Applications`（应用程序）文件夹；
3. 由于本项目采用本地自签名（未购买 Apple 付费公证证书），首次打开若系统提示“无法验证开发者”或“已损坏”，在终端运行一次即可：
   ```bash
   xattr -cr /Applications/DeskSnap.app
   ```

## 权限配置说明

1. **自动化（Automation）权限**：首次捕获或关闭浏览器、访达、QSpace Pro、iTerm2 或 Office 时，系统会弹出授权框，点击「允许」即可。
2. **辅助功能（Accessibility）权限**：用于读取多标签文档、还原窗口位置与大小，以及按窗口/标签精准关闭。可在 DeskSnap「设置 → 系统权限」中一键跳转授权。
3. **应用数据 / 完全磁盘访问权限（可选，用于 WPS 云文档恢复）**：用于读取 WPS 原生云文档 ID（`ksoqing://`），一键直开未缓存到本地的 WPS 云文档。

## 从源码构建与打包

环境要求：macOS 14.0+、Swift 6（Xcode 或 Command Line Tools）。

```bash
# 运行自动化测试
swift run DeskSnapTestRunner

# 构建 Release 并打包为 build/DeskSnap.app
chmod +x Scripts/build_app.sh Scripts/build_dmg.sh
./Scripts/build_app.sh

# 打包可分发的压缩 DMG 安装包（输出至 dist/）
./Scripts/build_dmg.sh
```

## 数据存储

所有工作区快照与偏好设置均以可读 JSON 保存在本地，不上传任何数据：
`~/Library/Application Support/DeskSnap/workspaces.json`
