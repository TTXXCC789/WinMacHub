<div align="center">
  <img src="docs/app-icon.png" width="108" height="108" alt="WinMacHub Icon" />
  <h1>WinMacHub</h1>
  <p><strong>macOS ↔ Windows ↔ Android 多端协同工作台</strong></p>
  <p>超级剪贴板同步 · 双向文件互传 · 远程屏幕与 PowerShell · 通用 Android 常驻端 · USB-A to C 有线直连</p>
</div>

---

## 核心特性

- **超级剪贴板**：Mac、Windows 与 Android 三端文字与截图实时双向同步，基于 SHA-256 与时间戳防回环去重，支持检索、置顶、删除与快捷发送。
- **文件互传**：窗口拖放文件直入同步目录，配合 Syncthing 秒级双向同步，支持浏览器/Android 端流式上传与下载。
- **远程控制**：实时检测 Syncthing、剪贴板守护、MCP 服务与 SSH 端口健康状态；支持局域网自动探测 Windows IP、SSH 唤醒与实时画面截取。
- **手机互联**：提供轻量原生 Android App（前景服务长轮询 + 无障碍剪贴板捕获 + 系统分享直传）与零安装网页端二维码扫码直连。
- **USB 有线直连（即插即用）**：通过 USB-A to C 数据线（`169.254.x.x` 链路本地直连）或同局域网，Windows 端运行单文件 `WinMacUsbClient.cs`，即可在 Mac 端实现设备扫描、PIN 码配对、系统概览、屏幕鼠标点击控制及远程 PowerShell 终端。
- **原生 macOS 视觉**：`AppKit + WKWebView` 原生封装，支持浅色 / 深色主题与原生窗口外观同步。

---

## 目录结构

```text
WinMacHub/
├── config.example.json               # 本地可选配置文件模板
├── docs/app-icon.png                 # 应用图标展示资源
├── sync-daemons/
│   ├── mac_clipsync.swift            # macOS 后台剪贴板同步守护进程
│   └── win_clipsync.py               # Windows 后台剪贴板同步守护进程
└── WinMacHub/
    ├── Sources/
    │   ├── WinMacHub.swift           # macOS 原生主控端应用 (AppKit + WKWebView)
    │   ├── WinMacUsbClient.cs        # Windows USB / 局域网轻量连接端 (.NET C#)
    │   └── hub_lan_server.py         # 局域网 HTTP 协同服务 (:18765)
    ├── Resources/
    │   ├── ui.html                   # 桌面端工作台界面（浅色 / 深色双主题）
    │   ├── mobile.html               # 手机端免装网页版
    │   ├── show_connected_toast.ps1  # Windows 连接状态浮窗提示
    │   └── AppIcon.icns              # macOS 应用图标
    ├── AndroidApp/                   # 纯原生 Java Android 客户端源码与构建脚本
    ├── build_and_install.sh          # 编译并安装到 /Applications/WinMacHub.app
    └── usb_cli.py                    # 终端 CLI 桥接工具（配合 USB 连接会话使用）
```

---

## 快速开始

### 1. 本地配置（可选）

如果需要联动特定 Syncthing Windows 设备 ID 或 `winremote-mcp` 鉴权密钥，请将模板复制到本地配置目录（切勿提交到 Git）：

```bash
mkdir -p ~/.local/share/win-mac-clipsync ~/.local/share/win-mac-files
cp config.example.json ~/.local/share/win-mac-clipsync/config.json
```

也支持通过环境变量 `WINMACHUB_WIN_DEVICE_ID` 与 `WINMACHUB_MCP_AUTH_KEY` 传入；若未设置 `win_device_id`，应用会自动读取 Syncthing 当前连接的第一个对端设备。

### 2. 编译安装 macOS 主控端

```bash
cd WinMacHub
bash build_and_install.sh
```

脚本会编译 Swift 主程序、打包 `AppIcon.icns` 与 `ui.html` 到 `/Applications/WinMacHub.app`，并配置 LaunchAgent 开机自启。

### 3. 启动局域网协同服务（供手机互联与 USB 引导页使用）

确保 `~/.local/share/win-mac-clipsync/lan_token.txt` 已生成随机访问令牌后，运行：

```bash
python3 WinMacHub/Sources/hub_lan_server.py
```

### 4. Windows 端运行 USB 连接端

1. 将 Mac 与 Windows 通过 USB-A to C 数据线连接或接入同一局域网。
2. 在 Windows PowerShell 中执行引导页提供的命令（或编译 `WinMacHub/Sources/WinMacUsbClient.cs`）：
   ```powershell
   irm http://<Mac_IP>:18765/usb.ps1 | iex
   ```
3. 窗口将生成一次性 **6 位配对 PIN 码** 与可用 IP；在 Mac 端「USB 连接」点击 **扫描设备** 并点击 **连接**。

### 5. 构建 Android 客户端

需本机已安装 Android SDK (`build-tools` 与 `android.jar`)，可通过环境变量自定义本地 keystore 密码：

```bash
cd WinMacHub/AndroidApp
WINMACHUB_KS_PASS="your_local_keystore_password" bash build_apk.sh
```

---

## 隐私与安全说明

- 所有密钥、Token、设备 ID、局域网会话（`usb_session.json`）均仅保存在本机用户目录下（`~/.local/share/win-mac-clipsync/`），并通过 `.gitignore` 严格排除。
- USB 连接端采用单次运行随机 6 位 PIN 码鉴权，关闭窗口即自动断开并清理临时防火墙规则，不在 Windows 端常驻后台或写入注册表。

## License

[MIT](LICENSE)
