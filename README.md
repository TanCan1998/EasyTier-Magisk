<p align="center">
  <img src="assets/banner.png" alt="EasyTier for Android" width="820">
</p>

<h1 align="center">EasyTier · Magisk / KernelSU 模块</h1>

<p align="center">
  官方 EasyTier 核心的 Android 系统级组网模块：<b>独立 TUN、不占用 VPN 槽位</b>，开机自动加入私有网络，WiFi 与移动数据切换时自动跟随。
</p>

<p align="center">
  <a href="https://github.com/TanCan1998/EasyTier-Magisk/releases/latest"><img alt="release" src="https://img.shields.io/github/v/release/TanCan1998/EasyTier-Magisk?style=flat-square&logo=github&label=release&color=2dd4bf"></a>
  <a href="https://github.com/TanCan1998/EasyTier-Magisk/releases"><img alt="downloads" src="https://img.shields.io/github/downloads/TanCan1998/EasyTier-Magisk/total?style=flat-square&logo=github&label=downloads&cacheSeconds=600"></a>
  <a href="https://github.com/TanCan1998/EasyTier-Magisk/stargazers"><img alt="stars" src="https://img.shields.io/github/stars/TanCan1998/EasyTier-Magisk?style=flat-square&logo=github&label=stars&cacheSeconds=600"></a>
  <a href="https://github.com/TanCan1998/EasyTier-Magisk/commits"><img alt="last commit" src="https://img.shields.io/github/last-commit/TanCan1998/EasyTier-Magisk?style=flat-square&logo=github&label=last%20commit&cacheSeconds=600"></a>
  <a href="LICENSE"><img alt="license" src="https://img.shields.io/github/license/TanCan1998/EasyTier-Magisk?style=flat-square&logo=opensourceinitiative&label=license"></a>
</p>

<p align="center">
  <img alt="platform" src="https://img.shields.io/badge/Platform-Android%2010%2B-3DDC84?style=flat-square&logo=android&logoColor=white">
  <img alt="arch" src="https://img.shields.io/badge/ABI-arm64--v8a-2dd4bf?style=flat-square">
  <img alt="root" src="https://img.shields.io/badge/Root-Magisk%20%7C%20KernelSU%20%7C%20SukiSU-60a5fa?style=flat-square">
  <img alt="vpn slot" src="https://img.shields.io/badge/VPN%20slot-not%20used-34d399?style=flat-square">
  <img alt="webui" src="https://img.shields.io/badge/WebUI-built--in-2dd4bf?style=flat-square">
  <img alt="easytier" src="https://img.shields.io/badge/EasyTier-2.7.2-60a5fa?style=flat-square">
</p>

---

## 为什么用这个模块

Android 上让 EasyTier 工作通常只有两条路：用官方 App 走 `VpnService`（会**独占系统唯一的 VPN 槽位**，和 NetProxy、sing-box、Clash 这类透明代理模块直接冲突），或者自己手搓开机脚本。

这个模块选择后者并把它做完整：EasyTier 核心以 **root 后台服务** 运行，自己创建 TUN 网卡，只把目标网段交给 EasyTier，系统 VPN 槽位始终空着。于是 **EasyTier 组网与代理模块可以同时工作**。

| 能力 | 说明 |
| --- | --- |
| 🧩 **不占用 VPN 槽位** | 自己建 TUN 网卡，`dumpsys vpn_management` 里始终没有活跃 VPN |
| 🚀 **开机自动加入** | 等 `sys.boot_completed` 后启动，失败自动重试 3 次 |
| 📶 **网络自动跟随** | 监听实际出口网卡/地址/网关，WiFi ↔ 移动数据切换时重绑连接并重新解析中继 |
| 🧭 **公共节点自动优选** | 定时从社区状态页获取公共节点，本机实测握手与延迟后写入标记块内的可中转节点；手填的固定节点永不被覆盖，网络切换后只在必要时重测 |
| 🩺 **自愈** | 核心进程消失自动拉起；中继已连但对端为空时自动刷新中继，必要时重启 |
| 🎛️ **内置 WebUI** | 状态、对端、日志、启停、开机自启、组网参数编辑，全部在管理器内完成 |
| 🔒 **密钥只写不读** | 网络密钥写入 root 专属配置（`0600`），WebUI 永不回显 |
| 🎯 **最小路由改动** | 只加一条发往私有网段的 `ip rule`，不接管默认路由、不改系统 DNS |

## 安装

### 前置条件

- Android 10+（API 29），**arm64-v8a** 设备
- Magisk / KernelSU / SukiSU-Nova 任一 Root 管理器
- 能直连你自己的 EasyTier 网络（中继节点可达）

### 从 Release 安装

1. 打开 [Releases](https://github.com/TanCan1998/EasyTier-Magisk/releases/latest)，下载 `easytier_minis-*.zip`
2. 在管理器里 **模块 → 从本地安装**，选择该 ZIP
3. **重启手机**，让 `service.sh` 在开机时接管（当前会话里可先在 WebUI 手动「启动」试连）
4. 打开模块页 → 点击卡片进入 **WebUI**，填入网络名、密钥、中继地址并保存

> 首次安装若没有现成配置，模块会写入模板并**默认停用**，避免带着空配置开机。

### 在模块市场安装

仓库发布后可通过 **KernelSU / SukiSU 模块市场** 搜索 `EasyTier` 一键安装：

[![KernelSU Modules](https://img.shields.io/badge/KernelSU%20Modules-EasyTier-2dd4bf?style=flat-square)](https://modules.kernelsu.org/en/modules/easytier_minis/)

## 使用

### WebUI

| 区块 | 作用 |
| --- | --- |
| 状态卡 | 本机地址、底层网络（WiFi/移动数据）、中继连接数、跟随守护状态、VPN 槽位 |
| 启动 / 重启 / 停止 | 立即控制核心 |
| 开机自动加入 | 写入/删除 `disabled` 标记；关闭后重启也不会自动连接 |
| 对端节点 | 在线节点、P2P/中继、延迟、地址 |
| 组网配置 | 网络名、固定节点（手动，永不被自动优选覆盖）、虚拟 IPv4、密钥、加密 / 出口 / DNS 接管 / UPnP 开关 |
| 自动优选 | 状态卡显示自动节点数量与下次校验时间；悬停可看完整节点列表 |
| 运行日志 | 启动、网络切换、配置变更记录（只存事件，不记密钥） |

保存配置时，新配置会先经 `easytier-core --check-config` 校验，通过后才原子替换并重启核心；校验失败则原配置保持不变。

### 公共节点自动优选

公共中继随时可能失效，模块内置 `peers.sh` 自动维护**标记块内**的节点列表；你在 WebUI 或配置里手填的**固定节点**（标记块外的 `[[peer]]`）永远不会被自动流程修改。

- 默认每小时到点先做健康检查：自动节点都连得上、必保对端在线且 24 小时内探测过，就跳过重测（只顺延下一次），不再每小时无条件重写
- 需要重测时，从社区公共节点状态页（`info.qtet.cn` 的 EasyTier 状态页，可用 `AUTO_PEERS_URL` 改为自有监控）读取节点列表，并识别标记为「禁中转」的节点；已在用的自动节点也会继续参与探测
- 先经 Android 系统解析域名，再为每个节点起一个不建 TUN 的临时探测核心，要求完成 EasyTier 握手、稳定保持 2 秒且延迟数据正常（默认单次超时 8 秒、失败再试 1 次），最后按「可中转优先、延迟其次」选出最多 4 个；**在用的节点按 70% 延迟计分**，新节点要明显更快才会替换
- 选中的节点只写入 `# >>> auto-peers >>>` … `# <<< auto-peers <<<` 之间，与固定节点重复的条目自动跳过；写入前经核心校验，并保留最近 5 份历史配置，然后热同步连接器
- 被移出列表的连接器先保留 5 分钟宽限再移除，不会立刻拆掉仍在使用的 P2P 路径
- WiFi ↔ 移动数据切换或网络恢复后 15 秒内做同一套健康检查，只有中继不可用才重新探测
- 状态页不可用、探测全部失败或结果不理想时保留现有节点，并在 10 分钟后重试
- 可选「必保对端」：把对端主机名或 IP 逐行写入 `/data/adb/easytier-minis/auto-peers/required-peers`（例如 `TIANXUAN2`）。刷新后 15 秒内对端没回来会自动回滚上一份配置；对端持续掉线 30 秒会提前安排重测，掉线约 2 分钟仍未恢复则先执行 `follow`，仍不行重启核心（默认 300 秒冷却），不需要手动重启模块

探测结果、下次刷新时间与历史配置写入 `/data/adb/easytier-minis/auto-peers/`，日志追加在 `ops.log`；探测失败节点的日志保留为 `auto-peers/logs/failed.*.log` 便于排查。

```sh
M=/data/adb/modules/easytier_minis
sh $M/scripts/peers.sh refresh   # 立即重新获取并优选
sh $M/scripts/peers.sh check     # 按健康度判断的调度检查（守护定时调用）
sh $M/scripts/peers.sh status    # 查看固定/自动节点、探测结果与下次刷新时间
```

可用环境变量调参：`AUTO_PEERS_INTERVAL`（成功刷新间隔，默认 3600 秒）、`AUTO_PEERS_RETRY`（失败重试与必保对端掉线后的最小重测间隔，默认 600 秒）、`AUTO_PEERS_MAX`（自动节点上限，默认 4）、`AUTO_PEERS_MIN`（自动节点少于此数时提前重测，默认 2）、`AUTO_PEERS_BATCH`（并发探测数，默认 3）、`AUTO_PEERS_PROBE_TIMEOUT`（单次握手超时，默认 8 秒）、`AUTO_PEERS_PROBE_ATTEMPTS`（单节点探测次数，默认 2）、`AUTO_PEERS_MAX_AGE`（最长多久强制探测一次，默认 86400 秒）、`AUTO_PEERS_HYSTERESIS`（在用节点延迟计分百分比，默认 70）、`AUTO_PEERS_CONNECTOR_GRACE`（移出列表的连接器宽限秒数，默认 300）、`AUTO_PEERS_VERIFY_WAIT`（刷新后等待必保对端的秒数，默认 15）、`AUTO_PEERS_RECOVER_CHECKS`（必保对端连续丢失多少次检查后进入 follow/restart 自愈，默认 24，约 2 分钟）、`AUTO_PEERS_RECOVER_COOLDOWN`（自愈冷却秒数，默认 300）、`AUTO_PEERS_URL`（状态页地址）。

### 命令行

模块的控制器与 WebUI 共用同一套脚本，可在终端里直接用：

```sh
M=/data/adb/modules/easytier_minis
sh $M/scripts/webui.sh status          # 状态 JSON
sh $M/scripts/webui.sh start|stop|restart|follow
sh $M/scripts/webui.sh autostart on|off
sh $M/scripts/webui.sh log 60          # 最近事件
sh $M/scripts/peers.sh refresh         # 立即重新获取并优选公共节点
sh $M/scripts/peers.sh status          # 查看探测结果与下次刷新时间
```

## 配置

运行时配置在 `/data/adb/easytier-minis/config.toml`（`root:root 0600`），由模块直接 `easytier-core -c` 加载，没有 `command_args` 覆盖。

```toml
hostname = "android-home"
ipv4 = "10.173.243.2/24"   # 固定地址，关闭 DHCP
dhcp = false
listeners = []             # 只做出站连接

[network_identity]
network_name = "home-example"
network_secret = "…"       # 仅写在 0600 文件里

[[peer]]
uri = "tcp://et1.example.com:11010"   # 固定节点（手动填写，永不被自动优选覆盖）

# >>> auto-peers >>>
# 自动优选只维护这个标记块内部，块上方的手动节点不会被改动
[[peer]]
uri = "tcp://et2.example.com:11010"
# <<< auto-peers <<<

[flags]
dev_name = "et_home"
enable_encryption = true
enable_ipv6 = true          # 允许 IPv6 传输与打洞
enable_exit_node = false   # 不接管别人的出口
accept_dns = false         # 不改系统 DNS
disable_upnp = true
```

`[[peer]]` 可以有多条。`# >>> auto-peers >>>` 标记块外的条目是固定节点，由 WebUI 的「固定节点」字段维护（可填多条，逗号或换行分隔），自动优选永不改动；标记块内由 `peers.sh` 自动维护。旧配置升级时会自动把原有节点迁移为固定节点并补上标记块。

启动命令等价于：

```sh
easytier-core --disable-env-parsing --rpc-portal 127.0.0.1:15888 -c /data/adb/easytier-minis/config.toml
```

### 关于域名解析

官方 Android 版核心自带独立的解析器，对部分中继域名会解析失败，而 Android 系统解析是正常的。模块的做法是：**TOML 里始终保留域名**，开机/切换网络时用系统解析拿到地址，再通过本地 RPC 添加一个运行时 IP 连接器。所以换 IP 不需要改配置。

## 与代理模块共存

模块只做一件事：让发往私有网段（默认 `10.173.243.0/24`）的流量走 TUN。

```sh
ip rule add pref 8999 to 10.173.243.0/24 lookup main
```

- 默认路由、系统 DNS、iptables NAT / FORWARD、热点转发**全部不改**
- 与 NetProxy（eBPF 或 TUN 后端）、sing-box 等代理模块实测可同时运行
- **只有实测发现代理拦截了组网流量时**，才需要在代理里为私有网段或中继的 TCP 端口加一条精确直连规则（实测环境中 NetProxy 未拦截，故未添加）

## 目录结构

```
.
├── module/                 # 发布 ZIP 的根（module-release 只打包这里）
│   ├── module.prop         # id / version / versionCode / banner / webuiIcon
│   ├── customize.sh        # 安装：迁移旧部署、初始化配置权限
│   ├── service.sh          # 开机：等 boot_completed 后拉起核心与守护
│   ├── uninstall.sh        # 卸载：停核心、清路由、删除运行时目录
│   ├── action.sh           # 管理器「操作」按钮
│   ├── bin/                # 官方 EasyTier 2.7.2 arm64 核心
│   ├── scripts/
│   │   ├── control.sh      # 启停、TUN 就绪检测、中继解析与连接器
│   │   ├── netwatch.sh     # 网络跟随 + 自愈守护 + WebUI 动作队列 + 定时优选
│   │   ├── peers.sh        # 公共节点获取、实测探针与优选
│   │   ├── spawn.sh        # 脱离管理器 App cgroup 后 exec
│   │   ├── status.sh       # WebUI 状态 JSON
│   │   ├── apply-config.sh # 表单校验与原子写入
│   │   └── webui.sh        # WebUI 命令分发
│   └── webroot/            # WebUI（原生 HTML/CSS/JS，无 CDN）
├── module.yaml             # KernelSU Modules 元数据
├── assets/                 # README / 市场图标与横幅
└── .github/workflows/      # 打 tag 即发布不可变 Release
```

## 跟进上游版本

GitHub Actions 每天北京时间 09:23 检查 EasyTier 最新的稳定 Release，也可以在 Actions 中手动运行 `Check EasyTier upstream`。上游版本高于 `module/bin/easytier.version` 时，工作流会创建更新 Issue。同一版本已有 Issue 时会跳过，已关闭的 Issue 也计入。

更新 `module/bin/` 中的两个核心二进制时，请同步更新 `module/bin/easytier.version` 和 README 的核心版本说明。

## 工作原理

```text
开机
 └─ service.sh (late_start)
     ├─ 等待 sys.boot_completed
     ├─ control.sh start
     │    ├─ 校验 config.toml 权限（0600、root）
     │    ├─ spawn.sh：脱离调用方 App cgroup → 根 cgroup
     │    ├─ 启动 easytier-core（RPC 仅 127.0.0.1）
     │    ├─ 等 TUN 拿到固定地址
     │    ├─ 加 ip rule 8999 → 私有网段走 main 表
     │    └─ 系统解析全部中继域名 → 运行时 IP 连接器
     └─ netwatch.sh start（根 cgroup 常驻守护）
          ├─ 处理 WebUI 动作队列 → 核心永远由守护启动
          ├─ 出口网卡/地址/网关变化 → restart（重绑 socket、重解析中继）
          ├─ 模块文件被升级覆盖 → restart 核心并 exec 新守护（升级无需重启手机）
          ├─ 到点或网络切换后 → peers.sh check：健康则跳过；不健康才抓列表、实测握手/延迟 → 只重写标记块内的 [[peer]]
          ├─ 核心消失 3 拍 → 拉起
          ├─ 核心所在 cgroup 被冻结 → 立即 restart
          ├─ RPC 连续 2 次超时 → restart
          └─ 中继已连但对端为空 4 拍 → follow，仍无对端 → restart
```

WebUI 只是客户端：启停、重启、保存配置都写入动作队列，由根 cgroup 中的守护进程执行。管理器的 `ksu.exec` 在管理器 App 的 cgroup 内运行，Android 在管理器退到后台后会冻结整个 cgroup；`spawn.sh` 在 `exec` 前把自身 PID 写入 `/sys/fs/cgroup/cgroup.procs`，因此核心和守护都不会随管理器一起被冻结。手动「停止」会写入 `paused` 标记，守护不会自动拉起，直到再次点击「启动」。

## 常见问题

**WebUI 一直显示「读取中」**
管理器通过 `ksu.exec(command, options, callbackName)` 回调，第三个参数必须是**全局函数名**。模块前端已按此实现；若仍无响应，关掉页面重开（管理器会重新注入桥接）。

**在 WebUI 里重启后，管理器切到后台就断网**
已修复（v1.0.4）：WebUI 动作改由根 cgroup 守护执行，核心启动前通过 `spawn.sh` 脱离管理器 App cgroup，不再随之被冻结。旧版本若遇到，执行一次 `sh /data/adb/modules/easytier_minis/scripts/netwatch.sh start` 即可切到新链路。

**升级模块后需要重启手机吗**
不需要（v1.0.9 起）：覆盖安装后守护会在约 30 秒内发现模块文件变化，自动重启核心以加载新的二进制和配置，并 `exec` 新的守护脚本；WebUI 刷新即生效。新装模块或需要启用/停用模块时才需要重启手机。

**装好之后没有自动连接**
首次安装可能因没有配置而处于停用状态：进 WebUI 填好配置并保存，再打开「开机自动加入」。

**公共节点连不上 / 对端一直不出现**
公网中继失效是常态。执行 `sh /data/adb/modules/easytier_minis/scripts/peers.sh refresh` 重新实测优选，再用 `peers.sh status` 查看结果。互通双方需要能到达同一个公共节点：若对端不会自动优选，请把手机正在用的那个节点写进「固定节点」（WebUI）或 `required-peers`，这样自动优选不会把它换掉。已把对端写进 `/data/adb/easytier-minis/auto-peers/required-peers` 时，刷新后发现对端掉线会自动回滚上一份配置并提前重测。

**提示中继连接但 ping 不通对端**
先看对端是否真的在线（`easytier-cli peer`）。若对端是 Windows，绝大多数情况是防火墙把 EasyTier 网卡当成了「公用网络」而丢弃入站包：

```powershell
$i = (Get-NetAdapter | ? InterfaceDescription -like '*EasyTier*').Name
Set-NetConnectionProfile -InterfaceAlias $i -NetworkCategory Private
```

**想彻底停用**
```sh
touch /data/adb/modules/easytier_minis/disable   # 下次开机不加载
sh /data/adb/modules/easytier_minis/scripts/control.sh disable  # 立即停用
```
或直接在管理器里卸载模块，`uninstall.sh` 会清理路由与运行时目录。

## 卸载与回退

```sh
rm -rf /data/adb/easytier-minis                      # 运行时配置
rm -rf /data/adb/modules/easytier_minis              # 模块本体
ip rule del pref 8999 to 10.173.243.0/24 lookup main # 残留规则（正常卸载会自动清）
```

系统 VPN 槽位、默认路由、DNS、代理模块配置在安装与卸载全程都不会被改动。

## 已知限制

- 仅提供 **arm64-v8a** 核心，不支持 32 位设备
- 公共节点列表来自第三方社区状态页，节点可用性随各节点运营情况波动；自动优选只挑选当前网络下握手成功的节点，较慢的节点可能探测超时（失败日志见 `auto-peers/logs/failed.*.log`）
- 中继优先直接连接；P2P 打洞取决于双方 NAT，对称 NAT / 移动数据下可能长期走中继
- 只代理 EasyTier 网段内的流量，不是全局代理，不会改变日常上网路径

## 致谢

- [EasyTier](https://github.com/EasyTier/EasyTier) — 去中心化组网核心（Apache-2.0）
- [KernelSU](https://github.com/tiann/KernelSU) / [SukiSU-Nova](https://github.com/SukiSU-Nova/SukiSU-Nova) — 模块与 WebUI 运行环境
- [KernelSU-Modules](https://github.com/KernelSU-Modules) — 模块市场与发布工具链

## 许可

[MIT](LICENSE) · 内置的 EasyTier 二进制遵循其上游 [Apache-2.0](https://github.com/EasyTier/EasyTier/blob/main/LICENSE) 许可。
