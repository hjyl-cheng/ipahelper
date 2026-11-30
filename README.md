<p align="center">
  <img src="Build/AppIcon.png" width="110" alt="IPAHelper Icon" />
</p>

# IPAHelper · macOS 一键全权限砸壳助手

原生 SwiftUI 打造的 macOS（Apple Silicon）iOS IPA 一键下载与全权限砸壳工具，采用 Magpie 风格暗/亮双主题配色。

**核心特性：**
- **零外部依赖**：纯 Swift 原生实现 `usbmuxd` 协议、TCP 端口转发、流式上传与本地国家代码解析，无需在电脑上安装 Python、Homebrew、Xcode Command Line Tools 或 `libimobiledevice`。
- **全权限内核级砸壳**：内置手机端 root 守护进程 `unfaird-rootless.deb`，通过内核 `mremap_encrypted` 解密主程序及全部动态库 / 扩展，完整保留原生 `Entitlements` 权限清单并清理个人 `SC_Info`。
- **1 → 2 → 3 向导式初始化**：插上越狱机自动检测并连接 USB，一键推送安装手机端服务，引导完成 Apple ID 登录；3 步全绿后自动解锁工作台砸壳。
- **默认美区 + 本地国家代码表**：内置全球 App Store Storefront 静态映射表，通过公开接口本地解析 `app-id` 并交由内置 `ipatool` 下载，彻底绕开苹果 `availableStoreFronts` 404 问题。

---

## 环境要求

- **Mac**：macOS 13.0+，Apple Silicon（M1 / M2 / M3 / M4）
- **iPhone**：已越狱（推荐 Dopamine / palera1n 无根越狱），在 **Sileo** 中安装 **OpenSSH**（唯一需要手动安装的手机插件），建议预留 16GB 以上剩余空间。

---

## 使用步骤（1 → 2 → 3）

1. **步骤 1 · 手机安装 OpenSSH 并连接 USB / SSH**
   - 手机在 Sileo 安装 `OpenSSH`，用数据线连到 Mac 并点「信任此电脑」。
   - 打开 `IPAHelper.app` 后会自动检测并拉起 `127.0.0.1:2222 → 设备:22` 原生端口转发；填入 SSH 用户名（`mobile` 或 `root`）与密码，点「保存并测试 SSH」。
2. **步骤 2 · 一键安装手机端砸壳服务（`unfaird`）**
   - 点击「② 一键安装手机端服务」，软件自动通过 SSH 推送并启动内置 `unfaird-rootless.deb`（每台手机只需安装一次）。
3. **步骤 3 · 登录 Apple ID**
   - 点击「③ 打开终端登录 Apple ID」，在终端按提示输入邮箱、密码与 6 位双重认证码（推荐美区账号）。
4. **开始砸壳**
   - 三步全部打钩后切回「工作台」，搜索应用（默认美区）或输入 Bundle ID / 选中已装应用，点击「一键砸壳」，成品自动保存到 `~/Downloads/IPAHelper-Decrypted/`。

---

## 源码编译与打包

```bash
# 1. 编译原生 IPAHelper.app
./build.sh

# 2. 生成可直接分发的压缩包（含解除 macOS 拦截脚本与使用说明）
./package-dist.sh
```

> 首次打开未公证的 `.app` 如遇 macOS 拦截提示「已损坏」或「无法验证开发者」，运行 `xattr -cr IPAHelper.app` 即可正常打开。

---

## 目录结构

```text
.
├── Sources/
│   ├── IPAHelperApp.swift          入口、窗口管理与启动自动连接联动
│   ├── ContentView.swift           主界面与顶栏状态
│   ├── DeviceSettingsPanel.swift   1 → 2 → 3 设备初始化向导
│   ├── DumpPanel.swift             工作台砸壳面板与 1-2-3 门禁
│   ├── SearchPanel.swift           App Store 商店搜索（默认美区）
│   ├── AdvancedSettingsPanel.swift 高级参数配置
│   ├── USBMux.swift                纯 Swift 原生 usbmuxd 协议与端口转发器
│   ├── NativeDumpTool.swift        纯 Swift SSH/SCP、流式上传与本地国家码解析
│   ├── USBManager.swift            USB 自动枚举、信任检测与自动连接
│   ├── DumpManager.swift           砸壳任务编排与状态管理
│   ├── DeviceStore.swift           设备 SSH 配置读写与真 SSH 探测
│   ├── Engine.swift                引擎调用与终端交互登录封装
│   ├── AppState.swift              全局状态与持久化
│   ├── AppStoreSearch.swift        iTunes Search API 封装
│   └── Theme.swift                 Magpie 明暗主题色值
├── Build/
│   ├── Info.plist                  应用元数据与图标声明
│   ├── AppIcon.icns                macOS 全分辨率应用图标
│   ├── ipatool                     独立 arm64 App Store 下载工具
│   ├── ipadecrypt_arm64            独立 arm64 引擎
│   └── unfaird-rootless.deb        内置手机端解密守护进程安装包
├── build.sh                        一键编译并签名 IPAHelper.app
└── package-dist.sh                 一键生成分发压缩包
```
