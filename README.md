# AI-Wireguard · WireGuard 中继标准包

**版本 0.3** · 开源（MIT 许可，详见 [LICENSE](LICENSE)） · [English](README.en.md)

> **关于归属**：本项目是 ymf-vet 的**基础设施工具**（网络底座），不是喻马分知识系统的一部分。
> 它本身完全通用，任何人都能用。关系见文末「为什么在 ymf-vet 名下」。

**一个 bash 文件的 WireGuard 中继。没有 Web UI，没有数据库，没有常驻进程。**
**配置就是数据，内核就是索引。**

加固、限速、看门狗、体检全在 `wg_relay.sh` 里，不依赖任何外部配置和运行时。
剪走这个文件夹，拷到任何 Debian/Ubuntu 机器，`repair` 一下就成服务。

```
wg-relay menu  交互菜单
```

![交互菜单](images/menu.png)

## 文件

| 文件 | 说明 |
|---|---|
| `wg_relay.sh` | 全部功能，995 行，幂等 |
| `tests/run.sh` | 可复现测试，33 个用例，不需要 root、不需要真实 iptables |
| `README.md` | 本文件（怎么用，中文） |
| `README.en.md` | 英文说明 |
| `ROADMAP.md` | 演进备忘、设计判断依据、待办清单 |
| `LICENSE` | MIT 许可 |

## 现状与演进

**当前版本 0.3（已开源）** —— 功能完整，单机生产可用。开源软件不追求"完美才发布"——
先把能用的东西放出来，已知限制如实列在下面，后续按使用反馈演进。

**0.3 相对 0.2**：一次外部实测（全新 Debian 11 最小镜像）暴露了 2 个 P0 —— 脚本打印 `[ OK ]`
但功能实际没生效。0.3 把这两条和 4 条 P1 全部修掉，补上了可复现的测试用例，
并加了 `upgrade` 自升级（先诊断再动手，诊断不过一行代码都不改）。
明细见下方「0.3 修了什么」。

**0.2 相对 0.1**：部署改为两条路径——推荐服务器直接拉取，另保留"本地能访问 GitHub 但服务器连不上"时的中转方式。

已知限制：
- 已在 **Ubuntu 18.04 + legacy iptables** 与 **Debian 11 + nf_tables 后端** 实测通过
  （`hashlimit`、`-C` 幂等判断、`wg syncconf` 均正常）；RHEL 系未验证；
  Alpine/BusyBox 不兼容（用了进程替换、bash 4+、iproute2）
- 仍未过 shellcheck（开发环境没有这个工具，属于未验证而非已知有错）
- 测试是 mock 级的：验证脚本逻辑与规则内容，不覆盖真实内核转发、真实 systemd 拉起
- 默认子网 `10.9.0.0/24`（254 个客户端）——按中继场景设计，不做大规模设备管理
- 支持 Debian 10+/Ubuntu 18.04+，但 **EOL 发行版的软件源会 404**（Debian 11 的 `curl` 就是）。
  这时 `repair` 会明确告诉你哪个包没装上，而不是继续跑下去；建议 `ubuntu pro attach`
  或升级到 22.04/24.04

演进不预设版本号或时间点——按使用反馈补兼容性、shellcheck、测试用例、英文摘要。
具体待办与设计判断见 `ROADMAP.md`。

### AI 优先

本项目叫 AI-Wireguard，AI 不是修饰词，而是首要使用者。单文件、子命令、结论化输出，
都是为了让人和 AI 都能读源码、能自查。建议 AI 助手：

1. 先 `wg-relay check` 做**只读体检**，再决定是否 `repair`，不要一上来就 `install`；
2. **不要只信脚本打印的 `[ OK ]`**——用 `iptables -S`、`iptables -t nat -S`、
   `systemctl is-active wg-quick@wg0`、`wg show` 交叉验证；
3. 任何改动前先备份，失败时保留完整命令输出；
4. 报问题时附脚本版本、发行版和 `check` 全文。

人工用户保留一份极简 quickstart 即可（就是下面「部署」那三行）。

**最短的检验方式**：把脚本和这份 README 一起交给 AI 助手，只说"在 Debian 11 上部署并验证"。
看它能不能自己发现"脚本打印了 `[ OK ]` 但实际没生效"的情况——能发现，说明文档写清楚了；
发现不了，说明该补的是文档，不是脚本。

## 部署

脚本只需要存在于**服务器**上——你的本地电脑是什么系统都无所谓，它从头到尾不运行这个脚本。有两种拿到它的方式，**优先用第一种**。

**方式一（推荐）：服务器直接拉取**

能 SSH 上服务器就够了。脚本由服务器自己从 GitHub 拉下来，本地不参与，也不用先下载：

```bash
ssh root@<服务器IP>
curl -fsSL https://raw.githubusercontent.com/ymf-vet/network/main/wg_relay.sh -o /usr/local/bin/wg-relay
chmod 755 /usr/local/bin/wg-relay
wg-relay repair
```

`-L` 不能省——它让 curl 跟随重定向，缺了在某些情况下会拉到空文件。先存成文件再执行，不用 `curl | bash` 一把梭，拉下来可以 `head` 一眼再跑。

**方式二（例外）：本地能访问 GitHub、服务器却连不上时**

少数情况（国内网络常见）本地能打开 GitHub，服务器却拉不动。这时把本地当中转，两步：

```bash
curl -fsSL https://raw.githubusercontent.com/ymf-vet/network/main/wg_relay.sh -o wg_relay.sh
scp wg_relay.sh root@<服务器IP>:/usr/local/bin/wg-relay
ssh root@<服务器IP> "chmod 755 /usr/local/bin/wg-relay && wg-relay repair"
```

两种方式走到最后一步都一样 —— `repair` 会自动装依赖（含 iptables）、生成密钥、建配置、
起服务、配防火墙并落盘、装看门狗。全新机器同样适用，**并且会顺手生成 `client.conf`**，
装完就有可导入的客户端配置。

## 命令

| 命令 | 作用 |
|---|---|
| `wg-relay check` | **体检，排障第一步**。接口/防火墙/持久化/peer 会话/资源逐项下结论 |
| `wg-relay repair` | 修复。幂等，可反复跑，不动密钥和端口 |
| `wg-relay upgrade` | **自升级**。有更新先诊断环境，健康才升，否则一行代码都不改 |
| `wg-relay upgrade --check` | 只检查不升级，有可用更新时退出码 10 |
| `wg-relay install` | 重装。**会换密钥和端口**，需输入 YES 确认 |
| `wg-relay add NAME` | 加用户，自动分配 IP，打印配置和二维码 |
| `wg-relay rm NAME` | 删用户 |
| `wg-relay list` | 列出所有客户端 + 在线 peer |
| `wg-relay qr NAME` | 显示指定用户二维码 |
| `wg-relay status` | 原始输出（wg show + iptables + 持久化状态） |
| `wg-relay help` | 用法与环境变量一览 |
| `wg-relay version` | 显示版本号**和构建标识**（`0.3 (build 2026-12-12)`） |
| `wg-relay watchdog` | 重装/重启看门狗 |
| `wg-relay menu` | 交互菜单 |

`status` 给的是原始状态（脱敏示例），密钥、端口、内网地址都已隐去——
字段结构和权限位仍然可读，方便你看懂该关注哪几行：

![原始状态（脱敏）](images/status.png)

## 环境变量

全部可选，不设就用默认值。

| 变量 | 默认 | 说明 |
|---|---|---|
| `WG_SERVER_IP` | 自动检测 | 服务器公网 IP。自动检测失败（或机器在 NAT 后面）时指定 |
| `WG_RATE` | `1000` | UDP 限速，包/秒/单 IP。默认值已高于常见家宽链路，不再是瓶颈。调低会导致下行远低于预期，判据是 `iptables -L INPUT -v` 里 DROP 计数持续增长 |
| `WG_STALL_SEC` | `180` | 握手停滞阈值，`check` 与看门狗共用同一个值 |
| `WG_DNS` | `1.1.1.1, 8.8.8.8` | 写进客户端配置的 DNS |
| `WG_MTU` | `1420` | 隧道 MTU。走 TUN 类客户端（mihomo/sing-box）时可降到 1280 |
| `WG_SUBNET` | `10.9.0` | 内网前缀，改看门狗会跟着改 |
| `WG_IF` | `wg0` | 接口名 |
| `WG_UPDATE_URL` | GitHub 仓库 raw 地址 | 自升级检查地址。私有部署可指向自己的镜像 |

## 自升级

```bash
wg-relay upgrade            # 交互式：检查 → 诊断 → 确认 → 升级 → 自检
wg-relay upgrade --check    # 只检查（退出码 10 表示有更新，可放进 cron 做提醒）
wg-relay upgrade --yes      # 非交互，给定时任务用；诊断不过照样拒绝
```

流程是**先诊断再动手**，任何一步不过就停：

1. 取不到远端（国内服务器连不上 GitHub 很常见）→ 报错并给出手工路径，不动系统
2. 版本与构建都相同 → `已是最新版本 0.3 build 2026-12-12，未做任何改动`
3. 版本号相同但构建不同 → 视为新构建，照常走诊断（同一个 0.3 可能修过好几次，只比版本号会漏）
4. 本地比仓库新（在开发中）→ 不降级
5. **环境诊断**：systemd / iptables 在不在、磁盘够不够、下载内容 `bash -n` 过不过、
   体积像不像话、以及**当前体检有没有 FAIL**
6. 诊断通过 → 备份旧版到 `wg-relay.bak-<版本>-<构建>` → 替换 → 跑 `repair` → 输出 `check`
7. `repair` 失败 → **自动回滚**到备份并再跑一次 `repair`

第 5 步里"体检有 FAIL 就不升"是刻意的：在坏环境上叠新版本，只会让排查变成两件事。
所以你会看到这种输出——**检测到更新，但当前不适合升级**：

```
[INFO] 发现新版本：0.3 → 0.4
[INFO] 升级前诊断环境（不改任何东西）...
[WARN] 诊断：当前体检有 FAIL 项，先把问题修掉再升级（跑 wg-relay check 看详情）
[FAIL] 检测到 0.4，但当前环境不适合升级，未做任何改动。修好上面的问题后再跑 wg-relay upgrade
```

**装的是哪个版本，随时可查**：`wg-relay version` 打印 `0.3 (build 2026-12-12)`，
`check` 的首行也带构建标识。同一个版本号改过多次时，靠这一行区分你手上和服务器上是不是同一份。

**默认不装定时器。** 定时把网络上的代码以 root 身份装进机器，是这个项目里最接近
"让用户某天突然连不上"的动作。想自动跑的话自己加，配方如下（周检，只提醒不升级）：

```ini
# /etc/systemd/system/wg-relay-upgrade-check.service
[Unit]
Description=Check for wg-relay updates
[Service]
Type=oneshot
ExecStart=/usr/local/bin/wg-relay upgrade --check
```

把 `--check` 换成 `--yes` 就是自动升级——**这一步请自己想清楚再决定**，
它意味着以后脚本的变更不再经过你的确认。

## 内置了什么

**网络层**
- `ip_forward` + 安全基线（syncookies、rp_filter、禁重定向、log_martians）落 `/etc/sysctl.d/`
- `FORWARD` 默认 `DROP`，只放行 conntrack 已建立 + 进出 wg0 —— 防被当开放代理
- NAT 伪装
- UDP 端口 hashlimit **1000 包/秒/单 IP**（`WG_RATE` 可调）—— 防泛洪打穿隧道
  - 规则挂在 `INPUT --dport <端口>` 上，匹配的是**客户端发往服务器**的包。所以它直接限制上行，
    但也会**间接限制下行**——TCP 下载要靠回程 ACK，而 ACK 正好走这条规则。
    只看代码容易误判成"只限上行"，调参时会算错
  - 计数按**源 IP**：家宽 NAT 后面所有设备共用同一份配额，手机和电脑同时用是抢同一个 1000
- 改端口后自动清理旧端口的残留限速规则

**持久化**
- 规则会写进 `/etc/iptables/rules.v4`，并在有 `netfilter-persistent` 时 `save`
- 没有的话 `repair` 会尝试装 `iptables-persistent`；装不上则明确警告"重启后会丢"

**看门狗（两层，每 2 分钟）**
- **L1 接口层**：wg0 不在、地址丢失、`FORWARD` 策略被改回 ACCEPT、限速规则被清 → 重启接口并重配
- **L2 会话层**：peer 握手停滞超过 `WG_STALL_SEC` → 清空 endpoint 强制重协商
  - 这是治"家宽换 IP 后隧道假死"的关键。原版看门狗只查接口，握手停了它完全不知道
  - 从未握手的 peer 不会被误伤（`epoch=0` 跳过）
  - **带退避**：同一个 peer 清过之后按 5/10/15…分钟（上限 60 分钟）递增等待，
    不会每 2 分钟对一台已离线的设备重复动作、把日志刷满
- 日志 `/var/log/wg-watchdog.log`，自带 `logrotate`（每周、留 4 份）

**自愈不动的东西**：密钥、端口、客户端配置。反复跑 `repair` 不会让你手机上的配置失效。

## 0.3 修了什么

来自 2026-12-11 的一次 Debian 11 全新机器实测。核心问题不是"功能缺"，而是**失败不可见**：
脚本用 `set -uo pipefail`（没有 `-e`）、每条 iptables 调用都带 `2>/dev/null`、最后无条件打印 `[ OK ]`。

| 级别 | 问题 | 现在 |
|---|---|---|
| P0 | 不装 `iptables`，Debian 11 最小镜像只有 nft，于是所有规则静默失败、`repair` 仍返回 0 | 依赖里含 iptables；`ensure_firewall` 开头硬失败；写完规则再验一遍才允许打印 OK |
| P0 | `install` 不调用 `ensure_sysctl`，全新机器 `ip_forward=0`，装完上不了网 | `install` 先开转发；并回读 `/proc` 确认真的生效 |
| P1 | `repair` 用 `wg-quick up` 手工拉接口，systemd 单元停在 inactive，看门狗 L1 的 `restart` 因 "already exists" 失败 → 自愈失效 | 统一 `systemctl enable --now`；发现接口是手工起的会主动交给 systemd 托管 |
| P1 | 限速 20 包/秒 ≈ 224 kbps，单客户端基本不可用 | 默认 1000/秒，`WG_RATE` 可调 |
| P1 | 规则不落盘，重启后 `FORWARD DROP` 与限速静默丢失，且没有任何地方报警 | `persist_firewall` 落盘 + `check` 增加"是否已持久化"一项 |
| P1 | 全新机器走 `repair` 拿不到 `client.conf`，此时 `add client` 会撞重复 peer 让 `wg syncconf` 报错 | `repair` 也生成 `client.conf`；`add` 追加前检查公钥是否已存在 |
| P2 | 看门狗把 `IF`/`SUBNET` 写死，改了子网就每 2 分钟重启一次接口 | 生成时插值 |
| P2 | L2 清 endpoint 无退避、日志无轮转 | 指数退避 + logrotate |
| P2 | `check` 判断 `FORWARD` 策略依赖 `-S` 首行 | 改成匹配 `-P FORWARD DROP` |
| P2 | `check` 活跃阈值写死 180 秒，与 `WG_STALL_SEC` 脱节 | 共用同一个变量 |
| P3 | `server_ip` 依赖 curl，而最小镜像没有 curl | 先用 `ip route get` 反查源地址，curl 只作增强 |
| P3 | `backup` 在 `/etc/wireguard` 不存在时直接退出 | 目录不存在就跳过 |
| P3 | 无 `help` 子命令；`[ -- ]` 易被误读为故障 | `help` 返回 0 并列出环境变量；改标 `[IDLE]` |
| 新增 | 装完就不知道有没有新版，手工 pscp 又容易出错 | `upgrade`：检查 → 诊断 → 健康才升 → 失败回滚；默认不装定时器 |

修的过程中还发现一个**自己写出来的坑**：`set -o pipefail` 下 `iptables -S | grep -q` 会因为
`grep -q` 提前退出让上游吃到 SIGPIPE，整条管道被判失败——规则明明在也会报"缺失"，
看门狗还会因此每 2 分钟重启一次接口。现在统一用 `iptables -S` 取回变量再匹配。

## 排障口诀

**别信 `latest handshake` 的文案，信 `check` 的结论。**

`wg show` 说 "1 hour ago" 看着像刚连上，实际会话可能早死了。`wg-relay check` 会直接算给你：

```
[ OK ] peer 共 1 个：0 活跃 / 1 停滞 / 0 从未连接
  [WARN] bQYXrmk4auUo…  203.0.113.77:33739   握手 3675 秒前

  停滞的 peer 通常意味着：
    · 客户端换了公网 IP（家宽拨号/光猫重连最常见）
    · 客户端离线或防火墙拦了 UDP <你的端口>
```

看到了就照提示做 —— 客户端重新连接，或核对 Endpoint 地址。

这是实际体检输出的脱敏示例——真实端口、主机名、时间都已隐去，
但 `[ OK ]` / `[WARN]` 的结论和修复提示原样保留：

![体检输出（脱敏）](images/check.png)

## 客户端接入：第三方客户端与分流

`client.conf` 里带了 `PersistentKeepalive = 25`，官方客户端（WireGuard 官方 App / wg-quick）
导入即用，不用管这一节。

**用 mihomo / sing-box / Clash 系的，必须自己补一行 `persistent-keepalive: 25`。**
它们的 `wireguard` 出站不会继承这个设置，漏掉的症状极具迷惑性：

- 同一目标连续请求，三次里只成功一次
- 报错形如 `dial tcp 10.9.0.3:xxxxx->1.2.3.4:443: context deadline exceeded`
- 隧道内 DNS 间歇超时（`all DNS requests failed ... i/o timeout`）
- 但服务端看一切正常：有握手、有流量计数、`systemctl is-active` 全绿

根因是家宽在运营商 CGNAT 后面，UDP 映射会静默过期；映射一失效，服务器回来的加密包全被丢弃，
而 WireGuard 只在有流量时才重新握手，于是每次新建连接都要先等一次重握手。

顺带两个配套项：

- **MTU 降到 1280**（`WG_MTU=1280` 生成配置，或在客户端侧改）
- **TUN 模式必须把服务器 IP 排除出隧道**：`route-exclude-address: <服务器IP>/32`。
  否则隧道自己发往服务器的 UDP 会被自己的虚拟网卡捕获，形成回环，表现是隧道建不起来、
  连 SSH 都超时。路由表里会出现一堆 `/27` `/29` 碎片，那是正常的——它们拼起来正好把
  服务器地址空出来，让它从物理网卡直出

**验证 TUN 是否真的在网络层生效，不能用浏览器测**（浏览器读系统代理，测的是代理链路）：

```bash
curl --noproxy '*' https://www.google.com     # 裸 socket，完全不读代理配置
curl --noproxy '*' https://ipinfo.io/ip       # 出口 IP 应该等于服务器 IP
curl --noproxy '*' https://www.baidu.com      # 国内仍直连，分流没被破坏
```

排查时避开两个误区：

- **不要用 `ping 隧道内网 IP` 判断丢包**。用户态协议栈本来就不回 ICMP，实测 80% 丢包完全是假象
- **不要只看 `wg show` 的握手时间**。握手正常 ≠ 数据面正常，这两件事可以分离

## 看门狗日志怎么读

```bash
tail -20 /var/log/wg-watchdog.log
```

| 看到什么 | 说明 |
|---|---|
| 连续 `L2 stalled peer ... clearing endpoint`，但客户端明明在线 | 通常不是客户端问题，是**线路在被干扰或丢包** |
| 完全没有 L2 记录，但 `check` 报停滞 | 更像客户端侧的问题（NAT 超时、防火墙拦 UDP） |
| `L1 broken, repairing` | 接口或防火墙规则真的掉了，属于脚本自愈的范畴 |

同一个 peer 清过 endpoint 后会按 5/10/15…分钟（上限 60 分钟）退避，所以正常运行时
这条日志不会刷屏；一旦开始密集出现，就是线路信号。日志自带 logrotate（每周、留 4 份）。

## 速度与稳定性的诚实说明

实测口径：中国电信家宽 → 美东落地，WireGuard 隧道，服务端 1 核 977M。

| 指标 | 实测 |
|---|---|
| 下行峰值 | 9–10 Mbps（波动 5–10） |
| 上行 | 3.6 Mbps |
| 隧道 RTT | 302 ms，mdev 2.8 ms，0% 丢包 |

- **1080p 刚好够**（余量 1.2–1.9 倍，不是充裕），720p 流畅，4K 不够
- **体感"钝"主要是 RTT 不是带宽**：300 ms 下 TLS 握手要 600 ms，一个 20 请求的页面
  首屏就多等好几秒。同样 10 Mbps，RTT 从 300 降到 50，体感差异比提带宽明显得多
- **放宽限速不会变快**：实测把 1000 提到 20000，同一个 50 MB 文件从 9.85 掉到 5.15 Mbps。
  瓶颈是链路，不是配额——所以默认值就停在"刚好不再成为瓶颈"的档位
- **别反复跑峰值测速**：加密 UDP 流量短时间上量后容易被打标，实测 16 分钟内从可用跌到
  不可用（跨境丢包 15%）。要长期稳定，传输方式比参数更关键（TCP 伪装类，需服务端另装，
  超出本脚本范围）

## 只换端口，不换密钥

出现"突然连不上"或"速度断崖式下跌"时，先分清是故障还是被干扰。**不要直接跑 `install`**
——它会同时换密钥和端口，所有客户端都要重新导入配置。

最小动作是只改端口：

```bash
wg-relay check                                          # 先确认不是接口/规则问题
sed -i 's/^ListenPort.*/ListenPort = 38743/' /etc/wireguard/wg0.conf
systemctl restart wg-quick@wg0
wg-relay repair                                         # 重建限速规则并落盘（旧端口的会顺手清掉）
```

客户端配置里的 `Endpoint` 端口要同步改，否则握手不会成功——这一步脚本帮不了。

## 测试

```bash
bash tests/run.sh          # 33 个用例
bash tests/run.sh P1       # 只跑名字里含 P1 的
```

Linux 上几秒跑完；Windows 的 Git Bash 里会因为每次进程创建都要过一遍安全软件而慢很多
（本机实测 3–5 分钟），用例本身不变。

测试不碰真实系统：`iptables`/`wg`/`systemctl`/`ip`/`apt-get`/`curl` 全部被替换成
"记录调用 + 维护状态文件"的 mock，所以普通用户身份、Windows 的 Git Bash 里都能跑。
覆盖的是**行为**而不是实现：缺 iptables 必须失败退出、`install` 必须先开转发、
重复 `repair` 规则集必须完全一致、看门狗三分钟内不能对同一 peer 动作两次、
**自升级在体检有 FAIL 时必须一行代码都不改**。

## 为什么在 ymf-vet 名下

`ymf-vet` 是喻马分（yumafen）相关项目的组织。喻马分是一套兽医知识工程体系——
16 个专业单据模块、卷宗、专家包，规格复杂、持续演进。本项目**不是**这套知识系统的一部分，
而是它背后的一块基础设施：一台给开发和协作用远程接入的中继。

把它单独开源，有两个原因：一是它本身完全通用——任何需要一台稳定中继的人都用得上，
和兽医知识毫无关系；二是它从真实运维事故里长出来（磁盘写满、家宽 IP 变化导致隧道假死、
看门狗形同虚设），这些坑值得让更多人绕开。

所以组织名只是归属标签，不代表功能关联。**工具是通用的，挂在这里是因为它服务的项目在这里。**

## 其他

- `ROADMAP.md` —— 演进备忘与判断依据
- `LICENSE` —— MIT 许可（Copyright 2026 Mark-ymf）

遇到问题先跑 `wg-relay check`，把输出贴出来即可——它本身就是一份可直接复现的诊断报告。
