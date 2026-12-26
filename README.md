<div align="center">

# PulseBar

**极致轻量（~15 MB 内存 / 0.1% CPU）的 macOS 原生全能状态栏工作台**

*100% Pure Swift (AppKit + SwiftUI) · Zero Third-Party Dependencies · Liquid Glass UI*

[![macOS](https://img.shields.io/badge/macOS-14.0%2B%20(Sonoma%20%E2%80%93%2027)-000000?logo=apple&logoColor=white)](https://github.com/ronin-h21/PulseBar/releases)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%20%E2%80%93%20M5-blue?logo=apple&logoColor=white)](https://github.com/ronin-h21/PulseBar/releases)
[![Swift](https://img.shields.io/badge/Swift-5.10%2B-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-22C55E.svg)](LICENSE)

用一个 **15 MB** 的原生应用，同时替代 **iStat Menus / eul + One Switch + AlDente + Hidden Bar + 清理工具**。

[下载最新版 DMG](https://github.com/ronin-h21/PulseBar/releases/latest) · [功能亮点](#核心功能) · [从源码构建](#从源码构建) · [兼容性与排查](#兼容性与常见说明)

</div>

---

## 界面预览

<p align="center">
  <img src="docs/screenshots/menubar-styles.png" alt="PulseBar Menu Bar Optical Alignment" width="760" />
</p>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/overview-dark.png" alt="总览 Dark" width="380" /><br/>
      <sub><b>系统总览（深色液态玻璃）</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/overview-light.png" alt="总览 Light" width="380" /><br/>
      <sub><b>系统总览（浅色液态玻璃）</b></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/workloads-dark.png" alt="负载与端口" width="380" /><br/>
      <sub><b>AI 模型 / 容器 / 监听端口 / 进程</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/switches-dark.png" alt="快捷开关与场景" width="380" /><br/>
      <sub><b>快捷开关 / 合盖不休眠 / 电池限充 / 场景与蓝牙</b></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/cleanup-dark.png" alt="清理、卸载与后台审计" width="380" /><br/>
      <sub><b>安全缓存清理 / 应用彻底卸载 / 开机自启</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/settings-dark.png" alt="设置、软件更新与主动提醒" width="380" /><br/>
      <sub><b>设置、统一授权、一键更新与主动健康提醒</b></sub>
    </td>
  </tr>
</table>

---

## 为什么做 PulseBar？

许多 macOS 状态栏工具要么基于 Electron/WebView 动辄占用数百 MB 内存，要么为了实现监控、开关、电池限充、图标隐藏而同时驻留 4~5 个独立后台进程。

**PulseBar** 完全使用原生 Swift + CoreText + IOKit + Mach 内核 API 编写，**零第三方依赖、零后台常驻守护进程**：

| 对比维度 | 传统多工具组合 (监控 + 开关 + 限充 + 隐藏) | **PulseBar v2.7.0** |
| :--- | :--- | :--- |
| **常驻物理内存 (`phys_footprint`)** | 180 ~ 400+ MB（多进程叠加） | **~15–20 MB**（长跑防碎片 `MALLOC_SMALL` 内存瘦身 + 固定容量 `RingBuffer` + 无边框浮卡关闭即释放） |
| **空闲 CPU 占用** | 1.5% ~ 5% | **0.0%**（HID 传感器按需休眠 + 零分配脏检查跳过重绘 + `DispatchSourceTimer` 500ms 节能合并） |
| **进程 / 端口 / 磁盘扫描引擎** | 反复 `fork/exec` `ps`、`lsof`、`du` | **100% 原生内核直调**（`libproc` + `proc_pid_rusage` + `APFS getattrlistbulk`，提速 **13× ~ 89×**） |
| **第三方依赖 / 运行时** | Electron / Chromium / 多个 Helper Daemon | **0 个第三方包，纯 Swift 原生单文件** |
| **状态栏排版精度** | 易重叠、错位、深浅模式反差差 | **CoreText 像素级光学基线对齐**（预栅格化 `@2x CGImage` 图标缓存，零 CoreSVG 抖动） |
| **系统安全边界** | 常驻 root Daemon 或宽泛权限 | **原生零 sudo 电池限充**（macOS 26.4–27 `PowerUI`）+ **统一单文件白名单一次授权**（升级免重授、0 后台常驻、随时可撤销） |

---

## 核心功能

### 1. 浮卡牌组（Floating Card Deck）、一屏总览与 3D 网络体检翻转
- **原生无边框浮卡 `NSPanel`**：全面替代系统 `NSPopover`，带来抽卡式柔和弹入与克制 18pt 烟熏磨砂高光描边，同时彻底规避 macOS 27 `NSPopover` 约 90 MB 的额外液态玻璃图形内存膨胀；关闭面板即卸载视图树并回收内存。
- **严格一屏零滚动总览 & 3D 网络体检卡**：打开浮卡一眼看清健康结论、CPU、内存、显卡、温度电池、网络与磁盘；网络卡片点击**「体检」**原地 **3D 翻转**，1 秒并发实测 Wi-Fi 信号（`CoreWLAN` RSSI）、外网延迟与系统代理状态，并支持**一键复制内网 IP 与 Tailscale IP**（未启用 Tailscale 自动隐藏零噪音）及一键刷新 DNS。
- **标准视图 / 专业视图分层**：默认开启通俗克制的「标准视图」（人话状态标签，自动隐藏空 AI/Docker 与底层端口噪音）；在「设置 → 通用设置」中开启「专业视图」即可解锁负载均值、VRAM、风扇转速、整机功耗、Swap 与监听端口等全量底层指标。
- **诚实两段式「一键优化」抽卡浮层**：零安慰剂、零弹窗——先静默清理安全白名单缓存日志并刷新 DNS 缓存，再以抽卡浮层列出普通高内存桌面应用与常驻 Ollama 模型供你优雅退出或卸载释放；严格保护容器/虚拟机/终端/家居服务（Docker、OrbStack、UTM、Tailscale、Home Assistant 等）及后台守护进程，绝不误杀。
- **模块化光学对齐状态栏**：支持「简洁」「完整」「仅图标」预设，也可自由勾选 `CPU / 内存 / GPU / 温度 / 电池 / 下载网速` 任意组合；CoreText 精确计算图标与数字光学中心，零错位、零重叠。

### 2. 零子进程内核引擎：进程、AI 模型、容器与端口工作台
- **零 `ps` 内核级进程扫描（提速 13×）**：全面摒弃 `/bin/ps` 子进程，直接通过 macOS 内核 `proc_listallpids` + `proc_pid_rusage`（`ri_phys_footprint` 真实物理内存）与 `mach_timebase_info` 采样实时 `%CPU`，毫秒级扫描完成；原生 UTF-8 本地化应用名与 36×36px 单图 `CGImage` 图标缓存（上限 64 项、关窗即释放），保护系统关键进程，标准视图隐藏晦涩 PID，提供一键「安全关闭」。
- **零 `lsof` 内核监听端口快查（提速 89×，专业视图）**：直接读取进程 `PROC_PIDLISTFDS` / `PROC_PIDFDSOCKETINFO` 套接字表枚举 TCP `LISTEN` 端口（毫秒级完成，零子进程开销，高亮 `:3000 / :5173 / :8000 / :11434` 等开发端口），支持一键在浏览器打开或终止占用进程。
- **Ollama 监控与释放**：实时查看已加载到本地显存的大模型、量化精度与上下文长度，一键卸载释放统一内存。
- **Docker / OrbStack / Rancher 容器管理**：查看运行中容器状态，一键启停。

### 3. 系统快捷开关、场景与剪贴板隐私保护
- **8 项零延迟原生开关**：防休眠（支持定时 `30m / 1h / 2h / 4h / ∞`）、深色模式（`SkyLight`）、夜览（`CoreBrightness` 含色温滑块）、隐藏桌面图标、自动隐藏 Dock、显示隐藏文件、系统静音、麦克风静音。
- **3 大一键场景**：
  - **演示模式**（可逆：开启防休眠 + 隐藏桌面 + 静音，结束一键还原）
  - **智能防休眠**（自动感知会议应用、Ollama 推理或 >5 MB/s 下载，自动维持亮屏）
  - **擦屏模式**（多屏纯黑遮罩，双击或 `ESC` 退出并立即释放显存）
- **蓝牙音频一键连断**（`IOBluetooth`），**零全局快捷键占用**（不注册系统级热键，避免与 IDE、终端或系统快捷键冲突）。
- **合盖不休眠（支架模式）**：面向 MacBook 用户的无外接屏合盖稳跑开关，支持**「仅插电」**（拔电通过 `IOKit` 电源事件实时自动恢复休眠防背包发热）与**「始终」**（内置 `< 20%` 低电自动熔断保护），可选「退出保持」；复用「系统统一授权」白名单 helper（**升级免重授、0 后台常驻**），在「设置 → 系统统一授权」随时可一键撤销并恢复系统默认；生效时顶部标题栏静默显示「合盖稳跑」微标，合盖前一眼安心。
- **静默剪贴板隐私保护开关**：可选开启的自动清空剪贴板开关（`5 分钟 / 15 分钟 / 1 小时 / 仅锁屏清理`），超时、锁屏或系统休眠时静默清空系统剪贴板，支持一键「立即清空」；**绝不读取或记录任何复制内容、零落盘、零额外后台定时器**。

### 4. 电池 80% 充电上限管控与供电健康内联（macOS 26.4–27 原生零 sudo）
- **实时供电功率与电池健康度**：在电池充电上限卡片内直接呈现当前适配器瓦数与电池最大容量健康度（如 `70W 供电 · 健康度 98%`），无需新增卡片即可随时掌握电源状态。
- **Tier 1 · 原生 `PowerUI` 固件限充（macOS 26.4+ / 27.x，M1–M5 零密码免 sudo）**：直接调用系统原生 `PowerUISmartChargeClient` XPC 接口，无需 `sudo` 或任何授权文件，支持 `80% / 85% / 90% / 95%` 上限与一键临时充满 100%；由固件维持 AC 供电保护，**退出软件、休眠或重启后依然生效**，并自动识别系统例行校准状态。
- **Tier 2 · 传统 `AppleSMC` 兼容层（macOS 14–26.6 & Intel）**：自动适配 `CHTE` / `CHWA` / `CH0B+CH0C` / `BCLM`，支持 `75% / 80% / 85% / 90%` 上限、回充缓冲（`-3% / -5% / -8%`）与单二进制最小权限授权。

### 5. 安全清理、APFS 极速测容、应用彻底卸载与开机自启管理
- **APFS `getattrlistbulk` 批量目录测容（提速 2.5× ~ 6×）**：缓存扫描与应用卸载体积计算直调 APFS 内核批量目录属性接口（单 32 KB 缓冲区、零 `URL`/`NSDictionary` 临时对象分配、自动硬链接去重与符号链接安全跳过），与 `du` 字节级精确一致且不阻塞主线程。
- **三段式清爽分区（缓存清理 / 应用卸载 / 开机自启）**：告别冗长滚动墙，按需切换。
- **应用彻底卸载器（100% 可恢复）**：扫描第三方已安装应用，点击「查看残留」精准列出 `~/Library` 下对应的应用数据、缓存、偏好设置与日志；一键将应用本体与勾选残留**安全移入废纸篓（绝不直接 `rm -rf`）**，并严格保护 Apple 系统应用与系统目录。
- **白名单安全清理 & 废纸篓免权直达**：仅扫描第三方应用缓存、开发工具缓存与用户日志，严格跳过 Apple 系统受保护缓存、容器/虚拟机/家居服务缓存以及活跃 `.sock/.pid/.lock` 文件，绝不误删个人文件与运行中服务；对于受 macOS 隐私保护的系统废纸篓，提供零权限**「打开废纸篓」**直达访达（跨版本升级永久免重授），亦可按需授权完全磁盘访问在应用内直接扫描与清空。
- **一键免密启停开机自启项**：基于内核直调（提速 31×）扫描用户级与系统级开机自启项运行态，标注常见冗余更新守护进程；完成「系统统一授权」后（**一次授权、升级免重授、0 后台常驻**），系统级开关与批量「一键停用冗余项」永久免弹窗，未授权时也可按需走 macOS 原生触控 ID / 管理员授权弹窗。

### 6. 统一系统一次授权、主动健康轻提醒与极简状态栏收纳
- **统一系统一次授权（升级免重授 · 0 后台常驻）**：在「设置 → 系统统一授权」中可一次完成最小权限白名单 helper 授权，此后「合盖不休眠」与「系统级开机项精简」永久免弹窗；应用内升级替换后授权继续生效无需重授，不驻留任何后台守护进程，且随时可一键彻底撤销。
- **克制主动健康轻提醒**：复用既有遥测心跳（零额外定时器），仅在磁盘可用空间 `< 15 GB`（24h 冷却）、芯片持续过热 `≥ 90°C`（15s 持续 + 4h 冷却）或内存持续吃紧 `≥ 88%`（15s 持续 + 4h 冷却）时推送 macOS 原生轻提醒，三项可独立开关、防打扰。
- **极简两行状态栏图标收纳**：设置页内浓缩为克制的两行控制条（支持一键收起/展开、下拉选择自动收起时长与启动时自动收起、一键重置分隔线），基于原生双 `NSStatusItem` 分隔线折叠（`‹/›` 与 `│`），内置双屏同屏边界校验。

---

## 安装方式

### 方式一：一行命令免弹窗安装（推荐，自动校验 SHA-256）
命令行 `curl` 下载不触发 macOS 浏览器隔离标记，装完直接启动，**零 Gatekeeper 警告弹窗**：
```bash
curl -fsSL https://raw.githubusercontent.com/ronin-h21/PulseBar/main/scripts/install.sh | bash
```

### 方式二：Homebrew Cask 安装与一键升级（免弹窗）
```bash
brew tap ronin-h21/tap
brew install --cask pulsebar
```
（若之前手动拖入过 `/Applications/PulseBar.app`，加 `--force` 直接覆盖原应用不会装两份：`brew install --cask --force pulsebar`）

后续升级只需：
```bash
brew upgrade --cask pulsebar
```

### 方式三：直接下载 DMG 安装包
1. 前往 [Releases 页面](https://github.com/ronin-h21/PulseBar/releases/latest) 下载 `PulseBar-x.x.x-arm64.dmg`。
2. 双击打开 DMG，将 `PulseBar.app` 拖入 `Applications`（应用程序）文件夹。
3. 由于开源免费版本采用本地 Ad-hoc 签名（未购买 Apple 开发者公证），若通过浏览器下载后首次打开提示「无法验证开发者」，执行以下命令移除隔离属性即可：
   ```bash
   xattr -cr /Applications/PulseBar.app && open /Applications/PulseBar.app
   ```

### 方式四：从源码构建
环境要求：macOS 14.0+、Xcode Command Line Tools（Swift 5.10+）。

```bash
git clone git@github.com:ronin-h21/PulseBar.git
cd PulseBar
./scripts/package.sh
cp -R PulseBar.app /Applications/
open /Applications/PulseBar.app
```

---

## 兼容性与常见说明

| 项目 | 支持情况 |
| :--- | :--- |
| **系统版本** | macOS 14 (Sonoma) / 15 (Sequoia) / 26 / 27 |
| **芯片架构** | Apple Silicon（M1 / M2 / M3 / M4 / M5）完整支持；Intel Mac 支持基础遥测、开关与 `BCLM` 限充 |
| **应用内自动更新** | 内置零依赖 GitHub Release 检查更新与 **SHA-256 校验一键原地更新重启**（设置页顶部胶囊按钮原地平滑变形、零页面跳动，发现新版时顶部微标 + 设置绿点提示、菜单栏右键「检查更新…」；默认不主动联网，按需触发或可选启动时检查） |
| **隐私承诺** | **100% 本地离线运行**，不收集任何遥测数据；除本机 `127.0.0.1:11434`（Ollama）与你主动触发的 GitHub Release 检查更新外不发起任何网络请求 |
| **诊断排查** | 在「设置 → 关于与诊断」中可一键复制脱敏诊断报告，或通过 `log show --predicate 'subsystem == "com.pulsebar.app"' --last 10m` 查看运行日志 |

---

## 许可证

本项目基于 [MIT License](LICENSE) 开源。欢迎提交 Issue 或 Pull Request！
