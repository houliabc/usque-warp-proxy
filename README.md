# usque-warp-proxy

基于 [usque](https://github.com/Diniboy1123/usque)（Cloudflare WARP 的 MASQUE 客户端）写的 **Windows 本地代理开关脚本**：用纯 PowerShell 管理 `usque.exe` 进程，支持 HTTP / SOCKS5 两种本地代理模式，自动设置和恢复 Windows 系统代理。

> 本项目只包含自制开关脚本与启动器，**不包含** `usque.exe`、`config.json` 或任何 WARP 凭据，也不重新分发 usque 二进制。

## ✨ 功能

- **HTTP 模式**（`http`）：在 `127.0.0.1:18080` 启动 HTTP 代理，并把当前用户的 Windows 系统代理设为它；适合浏览器等跟随系统代理的程序
- **SOCKS5 模式**（`socks`）：只在 `127.0.0.1:18081` 启动 SOCKS5 代理，**不修改系统代理**，浏览器照常直连；适合 UU远程等单独设置 SOCKS5 的软件
- **兼容模式**（`all`）：同时启动 HTTP + SOCKS5 并设置系统代理
- **独立进程**：HTTP（18080）与 SOCKS5（18081）是两个独立 `usque.exe` 实例，开关其中一个不会误杀另一个
- **自动备份 / 恢复系统代理**：修改注册表 `Internet Settings` 前先备份当前用户设置，正常退出（Ctrl+C 或关闭窗口）或运行 `关闭并恢复系统代理.bat` 时恢复，不用再手动翻系统设置
- **隧道自检**：启动后访问 Cloudflare trace 地址，输出出口 IP 与位置，方便判断是否连通
- **稳定连接参数**：内置 `--http2`、伪装 SNI `-s www.cloudflare.com`，SOCKS5 模式带 `--always-reconnect`，应对部分网络限制 UDP/QUIC 或握手超时的情况

## 🖼 用法速览

![usque-warp-proxy 用法速览](https://houlir2.dpdns.org/2026/12/846c8f21a19d614a322274081e307596.png)

> 上图为仓库脚本结构与启动方式速览图，不包含任何设备配置或 WARP 凭据。

## 📋 运行前提

1. Windows 10 / 11，自带 Windows PowerShell 5.1 即可，不需要 Python。
2. 从 usque 上游下载 **Windows amd64** 版本（脚本按 usque v5.0.0 编写）：
   <https://github.com/Diniboy1123/usque/releases>
3. 将压缩包里的 `usque.exe` 解压到本仓库同一目录。
4. 在该目录打开终端，执行一次注册（会生成 `config.json`，询问是否同意条款时输入 `y`）：

   ```powershell
   .\usque.exe register
   ```

   > `config.json` 内含 WARP 设备私钥 / 访问令牌，**绝对不要提交到 Git 或发给别人**；本仓库的 `.gitignore` 已忽略它。

目录最终应该是这样：

```text
usque-warp-proxy/
├── usque.exe                 # 自己从上游下载，不入库
├── config.json               # usque register 生成，不入库
├── daili_core.ps1
├── 启动万能代理.bat          # HTTP 18080 + 系统代理
├── 启动仅UU远程代理.bat      # SOCKS5 18081，不改系统代理
├── 启动仅UU远程代理_静默.vbs # 同上，无窗口，适合开机启动项
└── 关闭并恢复系统代理.bat
```

## 🚀 使用方式

| 想要 | 操作 |
|---|---|
| 浏览器 / 系统代理 | 双击 `启动万能代理.bat`，保持弹出的黑色窗口开启；浏览器访问 <https://www.cloudflare.com/cdn-cgi/trace> 可检查出口 |
| 只给某个软件用 SOCKS5（例如 UU远程） | 双击 `启动仅UU远程代理.bat`；在该软件里填 SOCKS5 `127.0.0.1:18081`，用户名密码留空 |
| 开机静默启动 SOCKS5 | 把 `启动仅UU远程代理_静默.vbs` 的快捷方式放进 `shell:startup`；它不弹窗、不改系统代理 |
| 关闭 HTTP 模式并恢复系统代理 | 直接关闭对应黑窗，或双击 `关闭并恢复系统代理.bat` |
| 关闭 SOCKS5 模式 | 关闭对应黑窗（或在任务管理器结束监听 18081 的 `usque.exe`）；它本来就不改系统代理 |

### 命令行手动运行

```powershell
# HTTP：127.0.0.1:18080 + 自动设置系统代理
powershell -NoProfile -ExecutionPolicy Bypass -File .\daili_core.ps1 -Mode http

# SOCKS5：127.0.0.1:18081，不碰系统代理
powershell -NoProfile -ExecutionPolicy Bypass -File .\daili_core.ps1 -Mode socks

# 兼容旧用法：HTTP + SOCKS5 + 系统代理
powershell -NoProfile -ExecutionPolicy Bypass -File .\daili_core.ps1 -Mode all

# 只关闭 HTTP 实例并恢复之前的系统代理
powershell -NoProfile -ExecutionPolicy Bypass -File .\daili_core.ps1 -RestoreOnly
```

## ⚙️ 可调参数

打开 `daili_core.ps1` 顶部即可修改：

| 变量 | 默认值 | 说明 |
|---|---|---|
| `$Port` | `18080` | HTTP 代理监听端口，也是写入系统代理的端口 |
| `$SocksPort` | `18081` | SOCKS5 代理监听端口 |
| `$SniSpoof` | `www.cloudflare.com` | `-s` 参数使用的 SNI；并非所有网络都需要伪装，可按网络环境调整 |
| `$Bind` | `127.0.0.1` | 监听地址；默认只允许本机访问，不要随意改成 `0.0.0.0` |

`Start-One` 函数中的启动参数为：

```text
<http-proxy|socks> -c config.json -b 127.0.0.1 -p <端口> --http2 -s <SNI> [--always-reconnect]
```

## 🧠 工作原理

1. `daili_core.ps1` 先检查同目录下是否存在 `usque.exe` 与 `config.json`。
2. HTTP 模式会先备份当前用户 `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings` 的代理相关键值到 `system_proxy_backup.json`，再写入 `ProxyEnable=1`、`ProxyServer=127.0.0.1:18080`，并调用 WinINet 通知设置生效。
3. 轮询监听端口等待 `usque.exe` 真正开始监听；用 Cloudflare trace 检测隧道是否连通。
4. 脚本保持运行并监视自己启动的进程；按 Ctrl+C 或关闭窗口时结束自己启动的 `usque.exe`，恢复之前的系统代理设置。
5. SOCKS5 模式只启动进程，不读写系统代理注册表。

## ⚠️ 注意事项

- 脚本会修改 **当前用户** 的 Windows 系统代理，请确认当前没有正在使用另一个代理工具，或先记下原设置（脚本也会自动备份）。
- 如果强制结束黑窗 / 关机 / 蓝屏导致未恢复，重新双击 `关闭并恢复系统代理.bat` 即可；备份文件会保存在同目录的 `system_proxy_backup.json`。
- 不跟随系统代理的软件（例如部分游戏、远程控制软件）需要在软件自己的网络设置里填 `127.0.0.1:18080`（HTTP）或 `127.0.0.1:18081`（SOCKS5）。
- 需要能访问 `api.cloudflareclient.com` 注册、以及能连接 Cloudflare WARP 端点（TCP 443）的网络环境。
- 本项目与 Cloudflare、usque 官方无关；`usque` 的版权与许可证归其原作者所有，详见上游仓库。
- 请遵守所在学校 / 单位网络使用规定，仅用于合法的网络访问。

## 📄 License

本仓库中的自制 PowerShell / 启动脚本与文档采用 [MIT License](LICENSE)。`usque` 本身为该项目的独立开源软件，本项目不包含、也不重新打包其二进制文件。