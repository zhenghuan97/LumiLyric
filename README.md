<div align="center">

# LumiLyric

**原生 macOS 多播放器灵动歌词工具**
把 Spotify、Apple Music 与网易云音乐的歌词，送进刘海灵动岛、桌面、菜单栏与全屏剧院。

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111111?style=flat-square&logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)
![Native AppKit & SwiftUI](https://img.shields.io/badge/Native-AppKit%20%26%20SwiftUI-5856D6?style=flat-square)
![Multi-Player](https://img.shields.io/badge/Multi--Player-Spotify%20%7C%20Apple%20Music%20%7C%20NetEase-1DB954?style=flat-square)
![Electron](https://img.shields.io/badge/Electron-0%25-2ea44f?style=flat-square)

<img src="docs/images/hero-main-panel.png" width="340" alt="LumiLyric 主控面板（Apple Music 风格，340×460 @2x）" />

[核心亮点](#核心亮点) · [产品展示](#产品展示) · [安装与使用](#安装与使用) · [快捷键速查](#快捷键速查) · [常见问题](#常见问题)

</div>

> LumiLyric 是一个 100% 原生 Swift 应用：零 Electron、零 WebView、零第三方依赖。从播放器桥接、歌词时间轴到每一帧动画，全部由 AppKit / SwiftUI 与 CoreAudio 直接驱动。

---

## 核心亮点

### 🎧 多播放器自动接管

- 同时支持 **Spotify**、**Apple Music** 与 **网易云音乐**。任意播放器开始播放即自动跟随；多个来源同时播放时，优先跟随最近发生播放变化的来源，暂停中的播放器不会抢麦。
- 可在「设置 → 通用 → 播放器」单独开关任意来源，并实时查看各播放器连接状态。
- **播放控制**：主控面板、刘海灵动岛、桌面悬浮条与全局快捷键都能播放/暂停、上一首/下一首、拖动进度；Spotify 与 Apple Music 额外支持随机播放与列表/单曲循环。
- **网易云音乐免辅助功能**：曲目信息、进度与播放/暂停/上下曲/定位全部通过系统「正在播放」服务完成。macOS 15.4+ 上由系统自带的 Apple 签名 `osascript` 单 helper 流式读取，只在网易云运行时存在，网易云退出即清理，不留僵尸进程。辅助功能仅作为可选兜底，应用不会在首次启动时主动弹窗索取。

### 🌌 四大形态，一屏入戏

1. **硬件级刘海灵动岛**
   - 仅在带物理刘海的内建屏幕显示，面板上沿与刘海无缝相接。收起态在刘海下方显示单行歌词，切歌与新句到来时轻量展开提示，也可固定常驻展开。
   - 收起和展开时，短句居中显示，长句随演唱进度平滑左移，在唱到句尾前停住。展开时的长译文和罗马音也会跟随主歌词移动。
   - 展开后支持**三页左滑切换**：**歌词页**（逐字高亮、译文、罗马音、下一句预展示）、**播放列表页**（Apple Music 当前歌单或专辑，Spotify / 网易云最近播放记录）、**音频与音量页**（CoreAudio 直接切换输出设备、无级音量、静音与快捷睡眠定时）。圆点可点击直达，右滑返回。
2. **无边框桌面悬浮字幕**
   - 提供字幕、玻璃条、浮卡等无边框样式；支持拖动定位、位置记忆、点击穿透（按住 `⌥` 仍可临时操作）、鼠标靠近显示播控按钮或仅淡化、全屏时显示开关，以及跟随封面取色与背景明暗自适应。
3. **桌面迷你黑胶**
   - 把当前歌曲封面变成一张会旋转的桌面黑胶唱片，唱针随播放状态落下/抬起；只在播放且可见时旋转，暂停与隐藏时静止。
4. **菜单栏流光 & 全屏沉浸歌词**
   - 菜单栏直接滚动显示当前歌词，文字溢出时跟唱滚动（12 fps 上限），遇到硬件刘海自动收窄并自动恢复。
   - 按 `⌃⌥F` 进入全屏沉浸剧院：左侧专辑封面、歌曲信息、进度与播控、双语/定时/复制/海报胶囊，右侧大字号逐字歌词；进入后自动隐藏桌面歌词与刘海岛，避免叠层干扰。

- 内置 **8 套主题预设**：电影字幕、琉璃浮卡、专辑流光、暗夜霓虹、暖光、晨雾、液态镜面、极光双色；支持跟随封面取色、自定义字体/字号/字重，以及柔和投影、光学描边与微光效果。

### 📝 不止能看，更是趁手的歌词工作台

- **双源并发搜词**：同时检索网易云音乐与 LRCLIB，统一打分排序，无需登录、无需 API Key；支持网易云逐字（YRC）歌词、译文与罗马音。
- **手动搜词与切换版本**：在「设置 → 歌词与同步」输入歌名、歌手搜索候选版本，选中的版本按当前曲目保存；主控面板「⋯」菜单可一键换版本或重新搜索。
- **本地 LRC 导入**：支持 UTF-8、UTF-16 与 GB18030 编码，兼容标准 LRC、增强 LRC 与网易云 YRC 逐字格式。
- **逐曲时间偏移**：每首歌独立保存偏移；`⌃⌥[` 延后 0.1 秒、`⌃⌥]` 提前 0.1 秒，悬浮条上按住 `⌥` 步进 0.5 秒，双击偏移数字归零。
- **双语 / 罗马音 / 繁转简**：译文与罗马音随句对齐显示；繁体转简体一键作用于歌词、译文与歌曲信息，本地歌词缓存保留原文。
- **单句循环**：任意一句歌词可通过行内按钮或右键菜单开启单句循环，适合练唱、记词与片段回放。
- **金句本**：把喜欢的歌词（连同译文、罗马音与出处）收藏到本地金句本，支持搜索、复制、生成海报与删除；`⌃⌥C` 随时复制当前歌词并附歌名与歌手。
- **1080×1440 歌词海报**：在歌词行右键或点击分享按钮生成海报，可选最多 4 行歌词、译文与「极光弥散 / 暗夜黑胶 / 霜白明信片」三种风格；以 540×720 pt @2x 离屏渲染为不透明 PNG（1080×1440 像素），可复制到剪贴板或保存文件。
- **演示模式**：没有打开任何播放器也能预览全部形态与动效，内置演示曲「星海流光 (Starlight Resonance)」与演示歌单。

### 📊 听歌统计与极光听歌报告

- **听歌统计**：完全本地记录每日听歌数据，提供 7 天 / 30 天可交互柱状图、Spotify / Apple Music / 网易云三播放器占比、24 小时时段洞察，以及最爱歌手与单曲排行。
- **1080×1440 极光听歌报告海报**：一键把统计摘要导出为与歌词海报同规格的 2× 离屏渲染不透明 PNG，可直接复制或保存分享。

### 🪶 零 Electron 的极致省电与智能避让

- **100% 原生 Swift**：单一可执行文件，AppKit + SwiftUI + CoreAudio + ScreenCaptureKit，无任何第三方依赖，安装体积与常驻内存都远小于 Electron 方案。
- **按需唤醒**：播放器未运行时零轮询、零辅助进程；网易云 helper 仅在网易云运行时存在；菜单栏跟唱只在文字溢出且正在播放时运行；背景亮度采样仅 1.5 Hz 且只在播放时进行；黑胶旋转、流光动画在暂停与隐藏时全部静止。
- **智能避让**：纯音乐自动隐藏桌面歌词；Zoom、腾讯会议、飞书、OBS Studio、QuickTime 播放器、IINA、Infuse 处于前台时自动隐藏歌词与刘海岛，切回其他窗口立即恢复；其他应用全屏时默认隐藏桌面歌词（可单独开启「全屏时显示」）；菜单栏歌词自动避开硬件刘海，不与其重叠。
- **睡眠定时**：可选择「播完当前歌曲」或 15 / 30 / 45 / 60 分钟后暂停；最后 8 秒通过 CoreAudio 对当前输出设备平滑淡出音量，结束后暂停播放并恢复原音量，全程不触碰静音状态。
- **登录时自动启动**：通过 `SMAppService` 注册（需安装到 `/Applications` 且签名有效）。

---

## 产品展示

> 以下展示图均由 LumiLyric 自身的离屏 SwiftUI 视图配合演示曲「星海流光 (Starlight Resonance)」渲染生成，不包含任何真实桌面、聊天或终端内容，也不含任何个人隐私信息。

### 主控面板 · Apple Music 风格（340×460 @2x）

<p align="center">
  <img src="docs/images/hero-main-panel.png" width="360" alt="LumiLyric 主控面板" />
</p>

### 刘海灵动岛 · 展开态（歌词页 / 音频设备与音量页）

<p align="center">
  <img src="docs/images/notch-island.png" width="520" alt="LumiLyric 刘海灵动岛展开态" />
</p>

### 无边框桌面悬浮字幕 + 桌面迷你黑胶

<p align="center">
  <img src="docs/images/floating-and-vinyl.png" width="760" alt="LumiLyric 桌面悬浮字幕与迷你黑胶" />
</p>

### 金句歌词海报样张（1080×1440 输出，示意缩放至 720×960）

<p align="center">
  <img src="docs/images/poster-sample.png" width="360" alt="LumiLyric 歌词海报样张" />
</p>

### 全屏沉浸歌词模式

<p align="center">
  <img src="docs/images/immersive-fullscreen.png" width="820" alt="LumiLyric 全屏沉浸歌词模式" />
</p>

### 听歌统计 · 30 天仪表盘（纯虚构演示数据）

<p align="center">
  <img src="docs/images/listening-stats.png" width="820" alt="LumiLyric 听歌统计 30 天仪表盘" />
</p>

---

## 安装与使用

### 系统与环境要求

- **系统**：macOS 14.0 Sonoma 或更新版本（`Package.swift` 中 `.macOS(.v14)`，应用信息 `LSMinimumSystemVersion 14.0`）。
- **构建工具**：Xcode 或 Xcode Command Line Tools（提供 `swift`、`codesign`、`iconutil`、`security`）；Swift 工具链 **5.9 及以上**（`// swift-tools-version: 5.9`），已通过 **Swift 6 语言模式**构建验证。
- **零第三方依赖**：`Package.swift` 仅包含 `LumiLyricCore` 库、`LumiLyric` 可执行目标与 `LumiLyricTests` 测试目标，无需 Node.js、Electron、CocoaPods 或任何网络包管理器。
- **硬件**：刘海灵动岛仅在带物理刘海的内建屏幕显示；外接显示器与非刘海 Mac 可正常使用桌面歌词、菜单栏歌词、迷你黑胶与全屏沉浸模式。
- 搜词会访问 `music.163.com` 与 `lrclib.net`。Apple Music 和系统「正在播放」都没有提供可用封面时，应用会向 `itunes.apple.com` 查询歌手与歌名，优先从 `mzstatic.com` 加载 600×600 封面，也可使用网易云搜索结果中的专辑图。

### 一键编译安装

```bash
git clone https://github.com/zhenghuan97/LumiLyric.git
cd LumiLyric
./scripts/package.sh
codesign --verify --deep --strict /Applications/LumiLyric.app
open -a /Applications/LumiLyric.app
```

`scripts/package.sh` 会依次完成：Release 编译 → 生成矢量 AppIcon → 组装 `LumiLyric.app` → 签名并严格验签 → 安装到 `/Applications/LumiLyric.app`。脚本会校验旧应用的 Bundle ID，只替换 LumiLyric 自身，不会误删其他应用。

### 可选：自定义签名与安装路径

- **默认行为**：自动探测本机可用的 `Apple Development` 证书（按 SHA-1 指纹选择，兼容同名证书）；找不到证书时自动回退为本地 **ad-hoc 签名**（`-`），无需 Apple 开发者账号也能完成安装与运行。
- **自定义签名身份**：

```bash
SIGN_IDENTITY="Apple Development 证书的完整显示名（如：你的名字 (XXXXXXXXXX)）" ./scripts/package.sh
```

  也兼容 `CODESIGN_IDENTITY` 与旧变量 `LUMILYRIC_SIGN_IDENTITY`；安装位置可通过 `LUMILYRIC_INSTALL_PATH` 指定（必须是 `.app` 且非符号链接）。
- **首次打开**：本地源码构建通常不带隔离属性，直接启动即可；若系统提示“无法验证开发者”，请到「系统设置 → 隐私与安全性」点击「仍要打开」，或在 Finder 中右键应用选择「打开」。使用 ad-hoc 签名重新编译后，macOS 可能要求重新授予自动化或辅助功能权限。

### 首次权限配置指南

| 权限 | 是否必需 | 使用场景 | 开启方式 |
| --- | --- | --- | --- |
| **自动化（Apple Events）** | 仅 Spotify / Apple Music 需要 | 首次读取或控制播放器时，系统会弹窗询问 | 允许 LumiLyric 控制 Spotify / Apple Music；误点拒绝后，到「系统设置 → 隐私与安全性 → 自动化」重新勾选。**网易云音乐不需要此权限。** |
| **辅助功能** | 可选（网易云兜底） | 仅当网易云音乐的系统媒体命令不可用时，用于窗口读取与菜单播控兜底 | 「设置 → 通用 → 辅助功能（可选）」→ 打开系统设置 → 「隐私与安全性 → 辅助功能」勾选 LumiLyric。正常情况网易云通过系统「正在播放」即可完成读词、进度与播控，无需授权；LumiLyric 不会主动弹窗申请辅助功能。 |
| **屏幕录制** | 可选 | 仅开启「背景明暗自适应」时，用于采样歌词后方画面明暗并自动切换深/浅字 | 「设置 → 外观 → 背景明暗自适应」→「请求屏幕采样权限」，或在「系统设置 → 隐私与安全性 → 屏幕录制」中勾选 LumiLyric。不开启不影响其他功能。 |
| **登录项** | 可选 | 开启「登录时打开」时使用 | 「设置 → 通用 → 启动 → 登录时打开」；需应用安装于 `/Applications` 且签名有效。若失败，请到「系统设置 → 通用 → 登录项」检查。 |

**网易云音乐连接状态**：在「设置 → 通用 → 播放器」可实时看到状态：

- `已连接（系统正在播放，无需辅助功能）`：正在通过系统「正在播放」读取网易云曲目与进度。
- `已连接（辅助功能）`：系统元数据不可用，已通过辅助功能兜底读取/播控。
- `已运行，等待网易云开始播放`：网易云已启动但尚未播放，或此刻系统「正在播放」被其他应用占用；在网易云点一下播放即可接管。
- `网易云音乐未运行` / `无法读取系统正在播放信息，正在重试`。

### 快速上手

- **左键点击菜单栏图标**：打开主控面板，包含专辑封面、歌名/歌手、可拖动进度条、滚动歌词与逐句操作（复制、收藏金句、生成海报、单句循环），底部工具栏可一键开关桌面歌词、菜单栏歌词、刘海歌词岛、点击穿透、全屏沉浸、音频设备与音量、主题与设置。
- **右键点击菜单栏图标**：快捷菜单，可显示/隐藏桌面歌词、切换刘海下歌词、打开设置、睡眠定时、演示模式、放回默认位置与退出。
- **刘海灵动岛**：展开后，在歌词/时间区域左滑进入播放列表页，再左滑进入音频与音量页；右滑返回；底部圆点可点击直达。顶部可切紧凑歌词、固定展开或打开设置。
- **桌面歌词**：拖动即可移动并自动记忆位置；「鼠标靠近时」可选择显示控制按钮或仅淡化；开启点击穿透后按住 `⌥` 可临时拖动与点击控件。
- **刘海下显示歌词**：默认收起态也会在刘海下方显示单行歌词，可在「设置 → 显示位置」或右键菜单关闭。

### 开发与测试

```bash
swift build
swift build -c release
swift build --scratch-path /tmp/ll-s6-netease -Xswiftc -swift-version -Xswiftc 6
swift test
```

- 三档构建分别覆盖调试、发布与 Swift 6 语言模式。全量 **242 项 XCTest** 覆盖多播放器仲裁、歌词解析与缓存、网易云 Now Playing helper、刘海手势、长歌词跟唱横移、沉浸模式、睡眠定时、随机/循环模式、听歌统计聚合与海报导出等。
- 若在受限沙箱终端中 SwiftPM 报 `sandbox-exec: Operation not permitted`，给上述命令追加 `--disable-sandbox` 即可。
- 调试启动参数：`--demo`（直接进入演示模式）、`--open-settings`、`--settings-tab=general`（或 `appearance` / `style` / `position` / `lyrics` / `quotes` / `general` / `lyrics-search`）、`--open-popover`、`--open-immersive`、`--enable-notch`。

### 找不到菜单栏图标？（Ice / Bartender 用户）

LumiLyric 是纯菜单栏应用（`LSUIElement`，没有 Dock 图标）。如果菜单栏图标被 Ice / Bartender 收起，或因为菜单栏过于拥挤自动进入仅图标状态，**不需要重启或结束进程**：直接在 Finder 的「应用程序」里**双击 LumiLyric**，或在终端执行：

```bash
open -a /Applications/LumiLyric.app
```

应用会响应“重新打开”事件并直接弹出备用主控面板（即使菜单栏图标被隐藏也能完整操作），不会产生第二个进程。也可以在 Ice / Bartender 中把 LumiLyric 设为常显，或在「设置 → 显示位置 → 菜单栏歌词」调小最大宽度。

### 卸载

```bash
# 退出应用（也可在菜单栏右键 → 退出 LumiLyric）
osascript -e 'quit app "LumiLyric"' 2>/dev/null || pkill -x LumiLyric || true
rm -rf /Applications/LumiLyric.app

# 可选：清除偏好设置、金句本与歌词缓存
defaults delete com.zhenghuan.LumiLyric 2>/dev/null || true
rm -rf "$HOME/Library/Application Support/LumiLyric" "$HOME/Library/Caches/LumiLyric"
```

如果开启过「登录时打开」，建议先在设置中关闭，或到「系统设置 → 通用 → 登录项」中移除。

---

## 快捷键速查

### 全局快捷键

默认开启，可在「设置 → 通用 → 全局快捷键」关闭。

| 快捷键 | 功能 |
| --- | --- |
| `⌃⌥L` | 显示 / 隐藏桌面歌词 |
| `⌃⌥K` | 切换桌面歌词点击穿透 |
| `⌃⌥P` | 播放 / 暂停 |
| `⌃⌥←` / `⌃⌥→` | 上一首 / 下一首 |
| `⌃⌥[` | 歌词延后 0.1 秒 |
| `⌃⌥]` | 歌词提前 0.1 秒 |
| `⌃⌥T` | 开关双语翻译 |
| `⌃⌥C` | 复制当前歌词（附歌名与歌手） |
| `⌃⌥F` | 进入 / 退出全屏沉浸歌词 |

### 全屏沉浸模式快捷键

全局 `⌃⌥F` 可随时开关；沉浸窗口聚焦时还支持以下按键：

| 快捷键 | 功能 |
| --- | --- |
| `Esc` / `F` / `⌘W` | 退出全屏沉浸 |
| `Space` | 播放 / 暂停 |
| `←` / `→` | 上一首 / 下一首 |
| `↑` / `↓` | 当前输出设备音量 +6% / -6%（支持长按连续调节） |
| `T` | 开关双语翻译 |
| `C` | 复制当前歌词（附歌名与歌手） |
| `⌃⌥F` | 退出全屏沉浸（全局快捷键） |

---

## 常见问题

**Q：网易云音乐显示「已运行，等待网易云开始播放」？**
A：说明此刻系统「正在播放」被其他应用占用，或网易云还没开始播放过。在网易云里点一下播放即可自动接管；若长期无法读取，可在「设置 → 通用 → 辅助功能（可选）」授权辅助功能作为兜底。

**Q：刘海播放列表显示哪些歌曲？**
A：打开第二页时，LumiLyric 读取 Apple Music 当前歌单或专辑，显示总曲目数和当前歌曲附近最多 51 首歌。点击曲目即可切歌。列表按 Music 提供的歌单顺序排列，随机播放或手动加入「接下来播放」时，实际播放顺序可能不同。电台等没有可读列表的场景会显示最近播放，并注明原因。

**Q：为什么网易云音乐不需要辅助功能权限？**
A：读取与播控通过系统「正在播放」服务完成。macOS 15.4+ 由系统自带的 Apple 签名 `osascript` helper 流式读取，仅在网易云运行时启动，网易云退出即自动终止并清理；播放/暂停/切歌/定位同样经由带归属校验的系统媒体命令，不会误控其他播放器。辅助功能只作为系统媒体命令不可用时的可选兜底。

**Q：第一次控制 Spotify / Apple Music 没反应，或提示自动化权限？**
A：到「系统设置 → 隐私与安全性 → 自动化」勾选允许 LumiLyric 控制 Spotify / Apple Music；如果刚才误点过拒绝，打开开关后回 LumiLyric 点击「重新检测」或重新操作即可。

**Q：为什么看不到刘海歌词岛？**
A：刘海歌词岛仅在带物理刘海的内建屏幕显示，并且需要在「设置 → 显示位置 → 刘海歌词岛」、主控面板底部工具栏或右键菜单中开启。外接显示器与非刘海 Mac 不会显示该形态。

**Q：用了 Ice / Bartender 找不到菜单栏图标？**
A：双击 Finder 里的 `/Applications/LumiLyric.app`，或执行 `open -a /Applications/LumiLyric.app`，会直接弹出备用主控面板，不会启动第二个进程。详见上文「找不到菜单栏图标？」。

**Q：桌面歌词挡住了鼠标点击？**
A：开启「点击穿透」（「设置 → 显示位置 → 点击穿透」或 `⌃⌥K`）。穿透后按住 `⌥` 仍可临时操作，或从主控面板底部解锁。

**Q：全屏看电影或开会时歌词还在？**
A：其他应用进入全屏时默认隐藏桌面歌词；也可以在「设置 → 通用 → 智能避让」勾选 Zoom、腾讯会议、飞书、OBS Studio、QuickTime 播放器、IINA、Infuse 等应用，前台时自动隐藏歌词与刘海岛。纯音乐会自动隐藏桌面歌词。

**Q：歌词搜不到或版本不对？**
A：在主控面板「⋯」菜单中换一个歌词版本或重新搜索；也可以到「设置 → 歌词与同步」输入歌名与歌手手动搜索候选版本，或导入本地 LRC，再用 `⌃⌥[` / `⌃⌥]` 微调偏移。网络异常时请确认可访问 `music.163.com` 与 `lrclib.net`。

**Q：歌词海报为什么输出 1080×1440？**
A：海报以 540×720 pt 逻辑尺寸、@2x 倍率离屏渲染为不透明 PNG（1080×1440 像素），可直接分享到社交平台或设为锁屏，比例适合竖屏阅读。

**Q：构建时 SwiftPM 报 sandbox-exec 或权限错误？**
A：在受限终端环境中给 `swift build` / `swift test` 加 `--disable-sandbox`。运行 `./scripts/package.sh` 时需要安装到 `/Applications`，确保当前用户有相应写入权限。

**Q：「登录时打开」开关保存失败？**
A：「登录时打开」依赖 `SMAppService`，只对安装于 `/Applications` 且签名有效的应用生效；如果系统登录项被手动关闭，请到「系统设置 → 通用 → 登录项」重新开启。

**Q：没有打开任何播放器可以体验吗？**
A：可以。右键菜单或「设置 → 通用 → 演示模式」开启演示模式，内置演示曲「星海流光 (Starlight Resonance)」与演示歌单，支持歌词、海报、沉浸模式、黑胶与全部形态预览。

**Q：应用会收集或上传数据吗？**
A：LumiLyric 没有遥测或账号系统，听歌统计与最近播放记录保存在本机。搜索歌词或封面时，会向网易云音乐、LRCLIB 或 Apple 的公开接口发送匹配歌曲所需的信息（如歌手、歌名），并从相应的图片服务加载封面。

---

## 项目结构

```text
Sources/
  LumiLyric/                 应用入口与各控制器、快捷键装配
  LumiLyricCore/
    Engine/                  多播放器桥接、网易云 Now Playing helper、歌词解析/缓存/搜词、
                             播放时间轴、睡眠定时、CoreAudio 设备与音量、自动避让、全局快捷键、
                             听歌统计聚合与会话追踪
    Models/                  主题配置与预设、曲目与歌词模型
    UI/                      菜单栏主控面板、刘海灵动岛、桌面悬浮歌词与黑胶、
                             全屏沉浸窗口、设置中心、听歌统计与图表、歌词/听歌报告海报导出
Tests/LumiLyricTests/        242 项 XCTest 单元测试
scripts/
  package.sh                 构建、签名、严格验签并安装到 /Applications
  generate_icon.swift        矢量 AppIcon 生成
docs/images/                 由应用自身离屏 SwiftUI 渲染的 2× 展示图（演示曲数据与虚构统计，无隐私内容）
```

---

## 开源协议

本项目采用 [MIT License](LICENSE) 开源，Copyright (c) 2026 zhenghuan97。
