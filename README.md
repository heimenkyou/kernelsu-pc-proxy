# 电脑代理自动开关

KernelSU 模块。自动检测电脑上的 HTTP 代理是否可用：可用时把系统全局 HTTP 代理设为 `电脑IP:端口`，不可用时自动关闭代理，避免手机断网。控制界面是模块自带的单页 WebUI。

## 问题

手机需要通过电脑上的 HTTP 代理访问网络时，手动在 WLAN 里填代理很麻烦：电脑关机、睡眠或代理软件退出后，手机还会继续走那个不可达的代理，直接没网；电脑换 IP 之后还要手动改一遍。

反过来只靠手动开关，也很容易忘记自己到底有没有挂上代理、现在用的是哪个地址。

## 这个模块做什么

- 守护进程周期检测目标代理是否可用：通过目标代理请求 `http://connect.rom.miui.com/generate_204`，返回 2xx/3xx 视为可用
- 可用时把系统全局 HTTP 代理设置为当前目标；不可用时立刻清除全局代理，不等下一次检测
- 亮屏/息屏自适应检测间隔，不持有 wakelock，不使用 Alarm 唤醒
- 模块 WebUI：
  - 状态卡片、延迟、手机与电脑代理链路状态
  - 一键连接 / 一键关闭 / 自动跟随开关
  - 电脑 IP、端口保存，自动同步电脑 IP 开关
  - 顶栏返回与手动刷新
  - 最近 80 行运行日志
- 电脑 IP 变化同步（可选）：
  - 电脑端通过 Windows 任务计划在 IP 变化时把 WLAN IPv4 上报到 HTTPS 接口
  - 手机端在探测失败时从接口读取最新 IP 并重试
- 手动控制：
  - 开启自动同步时，「一键连接」先从接口取一次最新 IP，再探测连接
  - 关闭自动同步时，直接使用当前填写的 IP
- 手动 WiFi 代理提醒：检测到当前 WiFi 保存了手动代理时提示去系统 WLAN 设置改为「无」

## 这个模块不做什么

- **不代理不遵守系统代理的 App。** 修改的是 Android 系统全局 HTTP 代理，对遵守系统代理的应用有效；自带网络栈且忽略系统代理的应用不会走电脑。
- 不修改电脑代理软件，也不替你启动或关闭电脑上的代理。
- 不在电脑上安装常驻服务；电脑端只是一个任务计划，每 2 分钟短暂运行一次 `pythonw.exe`。
- 不会自动发现电脑 IP：电脑 IP 同步需要一个上报接口（见下文）。不使用自动同步时完全不需要部署接口。
- 不保证在系统深度休眠或超级省电模式冻结守护进程期间实时切换；恢复后会自动继续检测。

## 适用条件

- 手机已 root，使用 KernelSU、SukiSU Ultra 或 APatch
- 手机端自动同步电脑 IP 需要 Termux 的 `curl`（含可用 CA 证书）；不使用自动同步时不需要
- 电脑端上报脚本需要 Windows 10/11 + Python 3（任务计划用 `pythonw.exe` 运行，不弹窗口）
- 测试环境：Android 15 + SukiSU Ultra；Windows 11

## 安装

### 1. 手机模块

1. 从 Releases 下载 `pc_proxy.zip`，或在 `dist/` 取当前构建的压缩包
2. 在模块管理器里从本地安装，按提示重启设备
3. 不重启也可以手动启动一次：

```sh
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh boot-start'
```

4. 打开模块 WebUI，在「代理目标」里填写电脑 IP 和端口并保存

模块 ID 为 `pc_proxy`，安装目录为 `/data/adb/modules/pc_proxy/`。

### 2. 电脑 IP 上报接口（可选）

如果不需要自动同步电脑 IP，可以跳过本节，直接在 WebUI 里手动填写 IP。

接口可以挂在任意 HTTPS 反向代理上，参考 `vps/pc-proxy-location.conf` 中 OpenResty/nginx 的 Lua location 配置：

- `PUT /pc-proxy-ip`
  - 请求头 `X-Pc-Token: <写 token>`
  - 请求体为纯文本 IPv4（如 `192.168.1.100`）
  - 写入成功返回 `204`
- `GET /pc-proxy-ip`
  - 请求头 `X-Pc-Token: <读 token>`
  - 返回当前 IP 纯文本

配置里的 `token_path`、`data_path` 按你的挂载路径修改。生成读写分离的随机 token 并保存在服务端私有文件中，例如：

```sh
sudo install -d -m 700 /www/.pc-proxy
sudo sh -c 'umask 077; printf "write=%s\nread=%s\n" "$(openssl rand -hex 32)" "$(openssl rand -hex 32)" > /www/.pc-proxy/tokens'
```

token 只保存在各端私有文件里，不写进 Git 仓库，也不要放进 URL 查询参数。

### 3. 手机端接口配置

创建两个 root 私有文件（权限 600）：

```sh
# 例如通过 adb shell 或 Termux 的 su 执行
mkdir -p /data/adb/pc_proxy
printf '%s' '<读 token>' > /data/adb/pc_proxy/read_token
printf '%s' 'https://<你的域名>/pc-proxy-ip' > /data/adb/pc_proxy/api_url
chmod 600 /data/adb/pc_proxy/read_token /data/adb/pc_proxy/api_url
```

然后在 WebUI 里打开「自动同步电脑 IP」。关闭该开关时不会请求接口。

### 4. 电脑端上报（可选）

1. 把 `pc-side/` 目录放到电脑上的任意位置
2. 创建两个配置文件：

```powershell
$dir = Join-Path $env:LOCALAPPDATA 'PcProxy'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Set-Content -Path (Join-Path $dir 'api_url.txt') -Value 'https://<你的域名>/pc-proxy-ip' -Encoding UTF8 -NoNewline
Set-Content -Path (Join-Path $dir 'write_token.txt') -Value '<写 token>' -Encoding ASCII -NoNewline
```

3. 注册任务计划：

```powershell
powershell -ExecutionPolicy Bypass -File .\pc-side\install-task.ps1
```

任务计划 `PcProxyIpPublisher` 在用户登录时和每 2 分钟运行一次 `pythonw.exe -B publish_pc_ip.py`：

- 用 `ctypes` 调用 Windows IP Helper API（`GetAdaptersAddresses`）读取 WLAN IPv4，不启动 PowerShell 或子进程
- 只有 IP 变化或距离上次上报超过 1 小时时才发 HTTPS PUT
- GUI 子系统进程，不闪控制台窗口
- 日志写入 `%LOCALAPPDATA%\PcProxy\publisher.log`

## 确认在工作

```sh
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh status'
```

输出为单行 JSON，包含 `state`、`ip`、`port`、`proxy_on`、`daemon`、`latency` 等字段。WebUI 底部状态条和「运行日志」也会显示守护进程与最近操作记录。

电脑端确认上报：

```powershell
Get-Content (Join-Path $env:LOCALAPPDATA 'PcProxy\publisher.log') -Tail 20
schtasks /Query /TN PcProxyIpPublisher /FO LIST /V
```

## 使用

### 模块页面

模块列表中出现「电脑代理」后，点击条目上的按钮进入。页面提供：

- 已连接/检测中/不可用/已关闭状态，目标 `IP:端口`，延迟
- 一键连接、一键关闭、自动跟随电脑代理开关
- 折叠的代理目标：电脑 IP、端口、保存、自动同步电脑 IP
- 折叠的运行日志：最近 80 行状态变化与手动操作记录
- 顶栏刷新按钮和关闭按钮

### 命令行

```sh
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh status'
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh connect'
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh disconnect'
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh check'
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh save 192.168.1.100 7897 1'
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh set-sync 0'
su -c 'sh /data/adb/modules/pc_proxy/scripts/ctl.sh logs'
```

### 停用与卸载

- 在模块管理器里停用模块后守护进程会在下一次检查时退出；重新启用后重启设备或重新执行 `ctl.sh boot-start`
- 卸载模块时 `uninstall.sh` 会结束守护进程并清除本模块设置的全局代理
- 手动「一键关闭」会暂停自动跟随、停止守护并清除全局代理；重新点「一键连接」恢复

## 工作原理

守护进程 `scripts/daemon.sh` 只在 `auto=1` 时运行。基础循环节拍 5 秒（只读一次屏幕亮度 sysfs 和配置，不联网），实际代理探测间隔如下：

| 场景 | 代理探测间隔 |
| --- | --- |
| 亮屏，代理已连接 | 5 秒 |
| 亮屏，代理不可用 | 5 秒 → 15 秒 → 30 秒退避 |
| 亮屏，未连接 WiFi | 10 秒 |
| 息屏，代理已连接 | 30 秒 |
| 息屏，不可用 / 无 WiFi | 60 秒 |

- 刚亮屏立即检测一次；息屏且代理不可用时不同步 IP
- IP 同步只在亮屏且探测失败时进行，间隔不小于 60 秒；手动「一键连接」时会主动取一次
- 探测失败先立刻清除全局代理，再尝试同步新 IP，避免手机断网
- 不持有 wakelock，也没有 Alarm 唤醒源；系统深度休眠时 `sleep` 不唤醒 CPU
- WebUI 通过 KernelSU 的 `ksu.exec` 调用 `ctl.sh`，所有调用串行执行并带超时，避免并发卡死
- 运行时状态保存在 `/data/adb/pc_proxy/state`，配置在 `/data/adb/pc_proxy/config.conf`，WebUI 与守护进程以原子写方式更新

## 文件位置

| 路径 | 说明 |
| --- | --- |
| `/data/adb/modules/pc_proxy/` | 模块本体（脚本与 WebUI） |
| `/data/adb/pc_proxy/config.conf` | 当前 IP、端口、自动跟随、自动同步配置 |
| `/data/adb/pc_proxy/state` | 当前运行状态、延迟、上次检查时间 |
| `/data/adb/pc_proxy/read_token` | 读取上报接口的 token（root 600） |
| `/data/adb/pc_proxy/api_url` | 上报接口地址（root 600） |
| `/data/adb/pc_proxy/daemon.log` | 运行日志，超过 64 KiB 自动裁剪 |
| `%LOCALAPPDATA%\PcProxy\` | 电脑端配置、缓存与日志 |
| `/www/.pc-proxy/tokens`、`/www/.pc-proxy/ip` | VPS 端示例 token 与 IP 数据文件（按实际挂载路径调整） |

## 许可证

[MIT](LICENSE)
