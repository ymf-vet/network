# AI-Wireguard · WireGuard 中继标准包

**版本 0.3.7** · 开源（MIT 许可，详见 [LICENSE](LICENSE)） · [English](README.en.md)

> **关于归属**：本项目是 ymf-vet 的**基础设施工具**（网络底座），不是喻马分知识系统的一部分。
> 它本身完全通用，任何人都能用。关系见文末「为什么在 ymf-vet 名下」。

**一个 bash 文件的 WireGuard 中继。没有 Web UI，没有数据库，没有常驻进程。**
**配置就是数据，内核就是索引。**

加固、限速、看门狗、体检全在 `wg_relay.sh` 里，不依赖任何外部配置和运行时。
剪走这个文件夹，拷到任何 Debian/Ubuntu/RHEL 机器，`repair` 一下就成服务。

```
wg-relay menu  交互菜单
```

![交互菜单](images/menu.png)

![用户管理二级菜单](images/user-menu.png)

## 文件

| 文件 | 说明 |
|---|---|
| `wg_relay.sh` | 全部功能，1991 行（有效代码 1627、空行 142、注释 222），幂等 |
| `tests/run.sh` | 可复现测试，86 个用例，不需要 root、不需要真实 iptables |
| `tests/server-selftest.sh` | 服务器自检：在真实服务器上走一遍 batch 逻辑（临时配置、自动恢复），全过再批量生成真实配置 |
| `README.md` | 本文件（怎么用，中文） |
| `README.en.md` | 英文说明 |
| `ROADMAP.md` | 演进备忘、设计判断依据、待办清单 |
| `LICENSE` | MIT 许可 |

## 现状与演进

**当前版本 0.3.7** —— 0.3.6 吸收社区文档后的完整复核与文档对齐：
用户管理收成 `user add / list / rm / qr` 一组，**用户名不区分大小写**；
firewalld 在跑时 `repair` 自动放行中继端口，`check` 未放行直接判 FAIL；
新增 `uninstall` 子命令（先备份、只删本脚本加的规则、默认保留备份）。交互菜单重构：用户管理（添加/列出/删除/二维码）收进二级菜单，主菜单收成 8 项，卸载以 8 号项入菜单。
同时把**所有面向用户的输入**统一为不区分大小写：命令、子命令、开关，以及确认词（`y`/`yes` 同意，`n`/`no`/回车取消）。

**0.3.6 修了什么**：一句话概括是"**社区文档里属于脚本空白点的进代码，属于环境取舍的留在文档**"。
明细见下方「0.3.6 修了什么」。

**0.3.5** —— 在 0.3.2 基础上消化了一份静态审阅和一份 Rocky Linux 8 实机报告：
把"握手陈旧≠掉线"的看门狗判活缺陷修进代码，加入 L3 SSH 控制面观测，
并补上供应链校验、并发锁与文档/小 bug 修复。

**0.3.5 修了什么**：一句话概括是"**握手旧不等于掉线；报告里的现场修复要回流到代码**"。
明细见下方「0.3.5 修了什么」。

**12-19 实机体检反馈的回流（2026-12-26，版本仍为 0.3.5，build 2026-12-26）**：吸收一份 12-19 实机体检手册，修了两处不合理：
① 客户端配置不再硬编码 `AllowedIPs = 0.0.0.0/0, ::/0`，默认只给 `0.0.0.0/0`，改由 `WG_ALLOWED_IPS` 控制——服务器没有 IPv6 出口时 `::/0` 会造成 IPv6 黑洞，拖慢网页首开；
② `check` 增加"看门狗 `RATE` 与 `WG_RATE` 一致"的只读核对，避免"此刻 iptables 正常、下次 L1 自愈却把旧限速补回来"。
**刻意没改的**：`WG_RATE` 默认仍是 1000、`WG_DNS` 默认仍是 `1.1.1.1, 8.8.8.8`——两者均可环境变量覆盖，且实测表明单纯放宽限速不会变快（瓶颈在跨境链路）；dnsmasq、BBR、health_monitor 属服务器运维动作，按 ROADMAP 边界不进脚本。

**0.3.2 修了什么**：一句话概括是"把两份报告都落进代码，而不是留在服务器上"。
明细见下方「0.3.2 修了什么」。

**0.3 相对 0.2**：一次外部实测（全新 Debian 11 最小镜像）暴露了 2 个 P0 —— 脚本打印 `[ OK ]`
但功能实际没生效。0.3 把这两条和 4 条 P1 全部修掉，补上了可复现的测试用例，
并加了 `upgrade` 自升级（先诊断再动手，诊断不过一行代码都不改）。

**0.2 相对 0.1**：部署改为两条路径——推荐服务器直接拉取，另保留"本地能访问 GitHub 但服务器连不上"时的中转方式。

已知限制：
- 已在 **Ubuntu 18.04 + legacy iptables**、**Debian 11 + nf_tables 后端**、**Debian 13 aarch64**、
  **Rocky Linux 8 / RHEL 8 系 + firewalld** 实测通过；**RHEL 9 未单独验证**
  （内核 5.14 内置 WireGuard，理论上比 8 简单）；Alpine/BusyBox 不兼容（用了进程替换、bash 4+、iproute2）
- shellcheck 已零告警，但属**抑制型基线**：14 条告警逐条就地 `disable` 并附理由，
  表示"全部审过并解释"，不表示代码结构已改善
- 测试是 mock 级的：验证脚本逻辑与规则内容，不覆盖真实内核转发、真实 systemd 拉起
- 默认子网 `10.9.0.0/24`（254 个客户端）——按中继场景设计，不做大规模设备管理
- 支持 Debian 10+/Ubuntu 18.04+/RHEL 8+，但 **EOL 发行版的软件源会 404**（Debian 11 的 `curl` 就是）。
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

> [!WARNING]
> **在 Windows 上用 `scp` 传本地仓库里的 `wg_relay.sh` 会踩换行符的坑。**
> Git 的 `core.autocrlf=true` 会把检出的 `.sh` 转成 CRLF，传到 Linux 上直接
> `syntax error near unexpected token 'newline'`——而且报错位置很靠前，看起来像语法写错了。
>
> 用上面那条 `curl` 下载（仓库里存的是 LF）就没有这个问题。
> 如果必须从本地传，传完后在服务器上执行一次：
>
> ```bash
> sed -i 's/\r$//' /usr/local/bin/wg-relay && bash -n /usr/local/bin/wg-relay
> ```
>
> 或者本地先转：`tr -d '\r' < wg_relay.sh > /tmp/wg_relay.sh && scp /tmp/wg_relay.sh ...`

两种方式走到最后一步都一样 —— `repair` 会自动装依赖（含 iptables）、生成密钥、建配置、
起服务、配防火墙并落盘、装看门狗。全新机器同样适用，**并且会顺手生成 `client.conf`**，
装完就有可导入的客户端配置。

## 命令

| 命令 | 作用 |
|---|---|
| `wg-relay check` | **体检，排障第一步**。接口/防火墙/持久化/peer 会话/资源逐项下结论 |
| `wg-relay check --json` | 同上，但 stdout 只输出 JSON（给人看的文字走 stderr），方便 AI 读或管道给 `jq` |
| `wg-relay repair` | 修复。幂等，可反复跑，不动密钥和端口 |
| `wg-relay upgrade` | **自升级**。有更新先诊断环境，健康才升，否则一行代码都不改 |
| `wg-relay upgrade --check` | 只检查不升级，有可用更新时退出码 10 |
| `wg-relay install` | 重装。**会换密钥和端口**，确认提示输入 `YES` 或 `y`（不区分大小写） |
| `wg-relay uninstall` | 卸载。确认提示输入 `YES` 或 `y`；先自动备份，只删本脚本加的防火墙规则，**默认保留配置备份**（含私钥） |
| `wg-relay uninstall --purge` | 同上，并连备份目录一起删除 |
| `wg-relay user add NAME` | 添加用户，自动分配 IP，打印配置和二维码。**用户名不区分大小写**，统一按小写保存 |
| `wg-relay user list` | 列出所有客户端 + 在线 peer |
| `wg-relay user rm NAME` | 删除用户（不区分大小写，`user rm PHONE` 能删掉 `phone`） |
| `wg-relay user qr NAME` | 显示指定用户二维码 |
| `wg-relay batch` | **批量生成**。默认 100 份（`client100`~`client199`），注册进服务端并打包成 zip，附 `README.txt` |
| `wg-relay batch N [起始] [前缀]` | 自定义数量与编号，如 `batch 30 200` → `client200`~`client229`；前缀同样不区分大小写 |
| `wg-relay status` | 原始输出（wg show + iptables + 持久化状态） |
| `wg-relay help` | 用法与环境变量一览 |
| `wg-relay version` | 显示版本号**和构建标识**（`0.3.7 (build 2027-01-02)`） |
| `wg-relay watchdog` | 重装/重启看门狗 |
| `wg-relay menu` | 交互菜单 |

> 0.3.6 起用户管理是 `user` 一组：`user add` / `user list` / `user rm` / `user qr`。
> 旧的 `add` / `list` / `rm` / `qr` 仍可用，是兼容别名，等价于对应的 `user` 子命令。
>
> **面向用户的输入一律不区分大小写**：命令与子命令（`REPAIR`、`User Add`）、开关
> （`--JSON`、`--REUSE`、`--PURGE`、`--CHECK`、`--YES`）都忽略大小写；确认提示接受
> `y` / `Y` / `yes` / `YES` / `Yes` 为同意，`n` / `no` / 回车 / 无输入一律取消。

`status` 给的是原始状态（脱敏示例），密钥、端口、内网地址都已隐去——
字段结构和权限位仍然可读，方便你看懂该关注哪几行：

![原始状态（脱敏）](images/status.png)

## 环境变量

全部可选，不设就用默认值。

| 变量 | 默认 | 说明 |
|---|---|---|
| `WG_SERVER_IP` | 自动检测 | 服务器公网 IP。自动检测失败（或机器在 NAT 后面）时指定 |
| `WG_RATE` | `1000` | UDP 限速，包/秒/单 IP。默认值有实测依据（放宽到 20000 也不会更快，瓶颈在跨境链路）。若 `iptables -L INPUT -v` 里 DROP 持续增长确认为撞限流，可设 `WG_RATE=10000`，改完必须跑 `wg-relay repair` 同步看门狗与落盘规则，`check` 会核对三处一致 |
| `WG_STALL_SEC` | `180` | 握手停滞阈值，`check` 与看门狗共用同一个值 |
| `WG_DNS` | `1.1.1.1, 8.8.8.8` | 写进客户端配置的 DNS；服务器侧自建隧道内 DNS 时用 `WG_DNS` 指向它 |
| `WG_ALLOWED_IPS` | `0.0.0.0/0` | 客户端 `AllowedIPs`。服务器无 IPv6 出口时不要加 `::/0`（进隧道后黑洞，网页首开变慢）；确有 IPv6 出口时显式设 `"0.0.0.0/0, ::/0"` |
| `WG_MTU` | `1420` | 隧道 MTU。走 TUN 类客户端（mihomo/sing-box）时可降到 1280 |
| `WG_SUBNET` | `10.9.0` | 内网前缀，改看门狗会跟着改 |
| `WG_IF` | `wg0` | 接口名 |
| `WG_RP_FILTER` | `2` | 反向路径校验：2=松散（VPN 中继正解），1=严格会丢回程包 |
| `WG_BOOT_UNIT` | `1` | 是否生成 `wg-relay-boot.service`（开机跑 repair）。RHEL 系必需，Debian 上也无害 |
| `WG_BATCH_OUT` | 当前目录 | `batch` 产出的 zip 放哪。当前目录不可写时自动退到 `/root` |
| `WG_UPDATE_URL` | GitHub 仓库 raw 地址 | 自升级检查地址。私有部署可指向自己的镜像；**建议固定到某个 commit 的 raw 地址** |
| `WG_UPDATE_SHA256` | 空 | 设置后升级前强制校验下载脚本 sha256，不匹配拒绝；与固定 commit 搭配可显著降低供应链风险 |
| `WG_L3` | `1` | 看门狗 L3 SSH 控制面只读观测；设 `0` 关闭 |
| `WG_SSH_UNIT` | `sshd` | sshd 的 systemd 单元名（Debian 系可能是 `ssh`） |
| `WG_SSH_PORT` | `22` | SSH 端口，L3 用它判断监听与统计连接 |
| `WG_SSH_WHITELIST` | 空 | 额外白名单（空格分隔 IP），被 fail2ban 误封时自动解封 |
| `WG_KEEPALIVE` | `25` | 客户端 `PersistentKeepalive` 秒数；设 `0` 不写该字段 |
| `WG_LOCK` | `1` | `add`/`batch`/`rm` 的 `flock` 并发锁；没有 flock 的环境自动跳过 |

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

**供应链加固（0.3.5）**：默认仍从 `main` 拉取（保持旧用法），但 `main` 会变、且脚本以 root 执行。
生产机器建议二选一或同时使用：

```bash
# 方式一：固定到某个 commit 的 raw 地址（<SHA> 换成实际提交号）
export WG_UPDATE_URL="https://raw.githubusercontent.com/ymf-vet/network/<SHA>/wg_relay.sh"

# 方式二：设置摘要，升级前强制校验（不匹配直接拒绝，未动任何文件）
export WG_UPDATE_SHA256="<sha256sum wg_relay.sh 的结果>"
```

只从 `main` 拉取又没设 `WG_UPDATE_SHA256` 时，`upgrade` 会打印一条风险提示（不阻断）。
永远不要给 `upgrade --yes` 配自动定时任务。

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
  - 限速值涉及三处：运行态 iptables、`wg-watchdog.sh` 的 `RATE`、`/etc/iptables/rules.v4`。
    改 `WG_RATE` 后跑 `wg-relay repair` 同步；`check` 会逐一核对，防止 L1 自愈把旧值补回来
- 改端口后自动清理旧端口的残留限速规则

**持久化**
- 规则会写进 `/etc/iptables/rules.v4`，并在有 `netfilter-persistent` 时 `save`
- 没有的话 `repair` 会尝试装 `iptables-persistent`；装不上则明确警告"重启后会丢"

**看门狗（三层，每 2 分钟）**
- **L1 接口层**：wg0 不在、地址丢失、`FORWARD` 策略被改回 ACCEPT、限速规则被清 → 重启接口并重配
- **L2 会话层（0.3.5 改流量判活）**：`wg show transfer` 的 rx/tx 计数在涨 = 活跃，哪怕握手时间很旧；
  只有"计数不动 **且** 握手超过 `WG_STALL_SEC`"才清空 endpoint 强制重协商
  - 旧逻辑只看 `latest-handshakes`（那是密钥轮换时间，不是有没有在传数据），
    会把活跃但未到 rekey 周期的 peer 误判为 stalled 并清 endpoint
  - 这是治"家宽换 IP 后隧道假死"的关键。从未握手的 peer 不会被误伤（`epoch=0` 跳过）
  - **带退避**：同一个 peer 清过之后按 5/10/15…分钟（上限 60 分钟）递增等待，
    不会每 2 分钟对一台已离线的设备重复动作、把日志刷满
- **L3 SSH 控制面（0.3.5 新增，默认开）**：只读观测 sshd 状态、`:22` 监听、`sshd -t`/`sshd -T`、
  fail2ban 状态与白名单误封、conntrack 计数；状态变化才写日志（去重），
  **唯一自动动作**是 fail2ban 误封白名单 IP 时解封。不改 sshd 配置、不改认证方式、不重启 sshd。
  不需要时 `WG_L3=0` 关闭
- 日志 `/var/log/wg-watchdog.log`，自带 `logrotate`（每周、留 4 份）

**自愈不动的东西**：密钥、端口、客户端配置。反复跑 `repair` 不会让你手机上的配置失效。

## 0.3.7 修了什么

对社区文档《wg-relay 安装 / 卸载 / 优化建议》做了逐节、逐条、逐路径的复核，把上一版漏记的勘误与两处真实残留写进文档，并把实测记录统一按**操作系统主版本号**标注（不写具体设备名）。脚本功能与 0.3.6 一致，仅版本号升到 0.3.7。

- **§6 步骤 4 判据矛盾**：文档写 "`latest handshake` 在 3 分钟内 → 正常"，与它自己 §5 的「L2 流量判活，握手陈旧 ≠ 掉线」冲突。0.3.5 起真实判据是「流量计数在涨即活跃，哪怕握手很旧」，只有「计数不动 + 握手陈旧」才判停滞。
- **§2 文件足迹漏列**：`/run/wg-watchdog.l2`、`/run/wg-watchdog.l3`（L2/L3 状态基线）实际存在，`uninstall` 会一并清理；同时 `/var/log/wg-watchdog-l3.log` 并不存在，L3 观测写同一个 `/var/log/wg-watchdog.log`。
- **其余勘误汇总**：见下方「0.3.6 修了什么」的「没进代码的（以及为什么）」——§4.2 顺序 bug / 误删备份 / `iptables -F`、§3.4 `$PORT` 未定义、§3.3 与附录 T+1 的 `firewall-cmd --reload` 在 0.3.6 起既多余又会清空 iptables、§4.4 "`iptables -S` 只剩 `-P ACCEPT`" 不成立、§6 步骤 5 的 `AF_PACKET` 抓包在 netfilter 之前且 `PONG` 从随机源端口回发。
- **两处仍需注意的残留**：换端口后旧 firewalld 永久放行规则不自动移除；`uninstall --purge` 会删整个 `WG_BACKUPS` 目录。

## 0.3.6 修了什么

来源是一份外部社区文档《wg-relay 安装 / 卸载 / 优化建议》（2027-01，基于 0.3.5 build 2026-12-26）。
处理原则和之前一致：**属于脚本空白点的进代码，属于环境取舍的留在文档**。

### 进代码的部分

| 项 | 之前 | 现在 |
|---|---|---|
| firewalld 端口是脚本空白点 | 脚本只写 iptables；firewalld 在跑时端口没放行，服务端 `check` 全绿、客户端却一个包都进不来；`check` 也只报"firewalld 在运行" | `repair`/`install` 检测到 firewalld 在跑就自动 `--add-port`（运行时 + `--permanent`，幂等）；`check` 端口没放行直接判 **FAIL** 并指路 `repair`，已放行给 OK；"reload 会清空 iptables"的 WARN 保留 |
| 用户管理散落 + 大小写敏感 | `add`/`list`/`rm`/`qr` 四个平级命令；`Phone` 与 `phone` 能建出两个用户，在大小写不敏感的文件系统上还会互相覆盖 | 收成 `user add / list / rm / qr` 一组（旧命令保留为兼容别名）；**用户名不区分大小写**：新用户统一按小写保存，查找/删除/二维码忽略大小写，兼容升级前用大写建的老用户（`Phone.conf` 能被 `user rm phone` 找到）；`batch` 前缀同样规范化并校验字符集 |
| 确认词与命令大小写敏感 | `install`/`uninstall`/`upgrade` 只认全大写 `YES`；`REPAIR`、`User Add`、`--JSON` 这类写法不认 | 统一 `confirm_yes`：`y`/`Y`/`yes`/`YES`/`Yes` 都算同意（可带空白），`n`/`no`/回车/无输入一律取消；顶层命令、`user` 子命令与 `--json`/`--reuse`/`--purge`/`--check`/`--yes` 开关全部转小写后匹配 |
| 没有卸载子命令 | 只能照社区文档手工逐项删；那份清单先 `rm -rf /etc/wireguard` 再读端口（必然取空）、`rm -rf /root/wg-backups`（会误删手工备份）、`iptables -F`（清空整张表） | 新增 `wg-relay uninstall`：先取端口再删配置、先自动备份、停服务删单元、只删本脚本加的 iptables 规则并把 `FORWARD` 恢复 `ACCEPT`、firewalld 移除端口、默认**保留**备份（`--purge` 才删）、不自动卸软件包（只给命令） |

### 没进代码的（以及为什么）

- **`WG_RATE` "家宽 1000~3000 足够、不要随意 10000"**：与实测相反。1000 包/秒 × 1420B ≈ 11 Mbps，
  正是撞限流的值；`WG_RATE=10000` 是按 12-19 实测调出来的，默认值仍保持 1000。
- **`WG_DNS` "不建议指向隧道内地址"**：现役 `10.9.0.1` + dnsmasq 是实测改善网页首开的选择，默认值不动。
- **"改 SSH 高位端口 / 加 fail2ban"**：与本项目"不改认证方式、不主动加装安全软件"的边界冲突，
  且仅公钥、fail2ban 在那台机器上已就位。
- **社区文档里双向 UDP 探测的方法学问题**：① 服务端 `PONG` 从随机源端口发回，对称 NAT 下会被丢，可能误判"回程不通"；② `AF_PACKET` 抓包在 netfilter 之前，能抓到入站≠ firewalld 已放行，可能误判"去程到达服务端"；③ §3.4 验收命令里的 `$PORT` 未在段落中定义。属于文档表述，不进脚本。
- **社区文档 §2 文件足迹里 `/var/log/wg-watchdog-l3.log` 不存在**：L3 观测写同一个 `/var/log/wg-watchdog.log`；§4.4 "卸载后 `iptables -S` 只剩 `-P ACCEPT`"也不准确——脚本只清自己的规则，别家（其他 VPN / fail2ban / 容器等）规则会保留，这是刻意的安全行为。
- **两处仍需注意的残留**：① 改端口（`wg0.conf ListenPort` + `repair`）会清旧端口的 iptables 限速规则并自动放行新 firewalld 端口，但**旧端口的 firewalld 永久放行规则不会自动移除**（文档的手工流程同样没删）；② `uninstall --purge` 会 `rm -rf` 整个 `WG_BACKUPS` 目录（默认 `/root/wg-backups`），若往里放过手工备份会一并删除，需自行另存。

**行数**：1991 行（有效代码 1627 / 空行 142 / 注释 222），比 0.3.5 增 168 行。
`uninstall` 与 firewalld 端口闭环各约 60/30 行，用户组、大小写与确认词约 35 行，其余是测试与文档配套。
ROADMAP 的"有效代码软上限"随之从 1500 调到 1700，理由与"下次再涨先考虑外部脚本"的约束见 ROADMAP。

### 实测验收（0.3.6 / 0.3.7，2027-01-02）

0.3.6 起在系统测试与实机验收中完成验证（详见下方流程），**全部通过**；只按操作系统主版本号标注：

| 操作系统 | 结果 |
|---|---|
| Rocky Linux 8 + firewalld | `repair` 幂等通过；`check` 新判定生效（firewalld 放行中继 UDP 端口判 **OK**）；85 用例 mock 套件全过 |
| Debian 13 aarch64 | `repair` 一次通过（自动补装 qrencode、iptables-persistent）；`check` 0 WARN 0 FAIL；`user add`/`rm` 大小写全流程验证；`uninstall` 验证（备份保留、规则清干净、FORWARD 恢复 ACCEPT、未误伤其他防火墙链）；最终版（主菜单 8 项 + 用户管理二级菜单）菜单内增删改查码通过，**86 用例全过** |

**Debian 13 首次实机验证通过**（此前最新只实测到 Debian 11 / Rocky Linux 8）。
Rocky Linux 8 一行记录的是 0.3.6 首版部署时的 85 用例验收；随后加入交互菜单重构（主菜单 8 项 + 用户管理二级菜单、第 86 个用例）的最终版已在本地与 Debian 13 上 86/86 验收，Rocky Linux 8 上仍是菜单重构前的 0.3.6（仅菜单入口差异，中继运行行为一致）。

验收过程中抓到并修掉一个**测试框架缺陷**：`/proc` 回读路径写死，导致 mock 测试在真实 Linux 上
读到宿主机的真实内核值（`t_rp_filter_override` 在 rp_filter=2 的环境上误走另一分支，84/85）。
修法是把回读路径抽成 `WG_PROC_IP_FORWARD` / `WG_PROC_RP_FILTER` 变量，测试里指向不存在路径自声明环境——
正是 ROADMAP「测试不能依赖环境的偶然事实」这条规则的又一次应验。

## 0.3.5 修了什么

来源是 12-15 的两份材料：一份静态审阅和一份 Rocky Linux 8 实机报告。
0.3.5 的原则不变：**报告只有回到代码里才算修掉**。

### 核心缺陷：L2 把"握手旧"当成了"掉线"

`latest-handshakes` 记录的是密钥轮换（rekey）时间，不是"有没有在传数据"。一个活跃 peer
若未到 rekey 周期，握手可能几小时不更新——旧逻辑据此清 endpoint，属于误伤；
`check` 也只看握手时间，跟着一起误判。

- **L2 判活改为流量为准**：读 `wg show transfer` 的 rx/tx 计数，两个都不涨 **且** 握手陈旧才判停滞；
  计数在涨时即使握手 11 小时前更新也按活跃处理
- **状态文件升级为 `pk rx tx attempt last`**，读 state 时取最后一条匹配，避免重复行拿到旧值
- **`check` 与看门狗共用同一判据**：握手陈旧但流量在涨的 peer 在体检里显示"流量在涨，判为活跃"
- 保留原有退避（5/10/15…上限 60 分钟）与"从未握手不误伤"

### L3 SSH 控制面（默认开，可 `WG_L3=0` 关）

- 只读观测：`sshd` 状态、SSH 端口监听、`sshd -t` 配置校验、`sshd -T` 安全参数（密码登录/root 登录）、
  fail2ban 状态与封禁数、`conntrack` 计数
- 状态不变不刷日志（状态文件 `/run/wg-watchdog.l3`）
- **唯一自动动作**：fail2ban 把白名单 IP 误封时解封（白名单来自 fail2ban `ignoreip` + `WG_SSH_WHITELIST`）
- 边界：不改 sshd 配置、不改认证方式、不重启 sshd、不自动加装安全软件

### 附带修复

| 项 | 现在 |
|---|---|
| 文档漂移 | README 行数统一为实测口径（`wc -l` 1800 行 = 有效代码 1466 + 空行 135 + 注释 199）；ROADMAP 行数上限改为"有效代码行 1500 为软上限"；脚本头 build 与 `WG_BUILD` 统一 |
| 供应链 | 新增 `WG_UPDATE_SHA256`：设置后升级前强制校验下载脚本摘要，不匹配拒绝；从 main 拉取且未设摘要时给出提示，建议固定 commit |
| `add` 回滚残留 | 撞公钥回滚时连 `.key` 一起删除，不再留下孤儿私钥 |
| 看门狗 sed 插值 | 对 `\`、`&`、`|` 转义后再替换，`WG_IF`/`WG_SUBNET` 含特殊字符不会写坏脚本 |
| 并发锁 | `add`/`batch`/`rm` 入口加 `flock` 互斥（无 flock 环境自动跳过），避免两人同时改配置互相覆盖 |
| 客户端保活 | `WG_KEEPALIVE` 可配置（默认 25，设 0 不写该行） |
| 菜单顺序 | `menu` 的 10 号项原先插在 6 与 7 之间（显示成 1..6,10,7,8,9,0）；现按 1..10 顺序、0 退出收尾，并加 `t_menu_order` 用例防回归 |
| 看门狗提示 | 启用提示由"L2 握手检测"改为"L2 流量判活 + L3 SSH 观测"，与实际三层一致 |

## 0.3.2 修了什么

来源是两份实测报告：12-13 的 Debian 11 测试报告（框架缺陷 + shellcheck），
和同日 19:34 的 RHEL 8 / Rocky 8 部署报告（平台差异 + 两个脚本缺陷）。
0.3.2 的取舍是——**报告只有在代码里才算修掉**，留在服务器上用 `sed` 改的那一份不算。

### 两个真缺陷（与发行版无关）

| 级别 | 问题 | 现在 |
|---|---|---|
| P0 | `rp_filter` 写死 `1`（严格模式）。WireGuard 是非对称路由，回程包从 wg0 进来而源地址属公网，内核判为 martian 直接丢——表现是"隧道能建、流量断断续续"，`dmesg` 刷 `martian source`。RHEL 8 实测抓出来的 | 默认 `2`（松散），写成 `WG_RP_FILTER`；`ensure_sysctl` 落盘后回读 `/proc` 核对；`check` 里 rp_filter≠2 时直接 FAIL |
| P0 | 只依赖 `iptables-persistent` 落盘，RHEL 系没这个包，脚本只 `warn` 不失败 → **重启后 NAT/FORWARD 全丢，客户端直接断网** | 新增 `wg-relay-boot.service`（oneshot，开机跑幂等 `repair`），`repair`/`install` 自动生成并 enable；`check` 里"未持久化"从 WARN 升为 FAIL |

### RHEL 系开箱可用（原来"未验证"）

| 问题 | 现在 |
|---|---|
| 包名不同：RHEL 要 `wireguard-tools`，不是 `wireguard`；`qrencode` 在 EPEL | 探测到 `dnf`/`yum` 时走一套独立映射，不再拿 Debian 包名硬套 |
| 内核没有 WireGuard 模块（RHEL 8 基线锁 4.18，5.6 才进主线），`wg-quick up` 报 `Unknown device type` | `ensure_kmod`：先 `modprobe`，失败才从 ELRepo 装 `kmod-wireguard`；装完写 `/etc/modules-load.d/wireguard.conf` 保证重启自动加载 |
| ELRepo `mirrorlist` 国内超时；GPG 密钥交互导致 `yum` 静默挂起（日志一片空） | `ensure_rhel_repo` 自动装 repo、改 `baseurl` 直连、先 `rpm --import` 再装包 |
| `firewall-cmd --reload` 会清空脚本写的 iptables 规则，最长断网到看门狗下一轮（2 分钟） | `check` 检测到 firewalld 在运行时明确警告"reload 后紧跟 repair"；`persist_firewall` 在 firewalld 系统上不再催着装 `iptables-persistent` |
| `kernel-devel-$(uname -r)` 等提示里的 `$(...)` 被提前展开 | 已修（`ensure_kmod` 的提示文案） |

### 测试框架的缺陷（DEF-01，S2）

`t_p0_1_missing_iptables` 原来用 `unset -f iptables` 假装"系统没装 iptables"——
只在没装 iptables 的机器上成立。在装了 iptables 的真实服务器上跑，被测脚本会调用
**真实 iptables** 并把系统 INPUT 限速规则改成测试端口，也就是**测试污染了生产防火墙**。

修法是 `hide_has()`：让"命令不存在"成为测试自己声明的事实，而不是环境偶然。
这批用例（0.3.2 时 60 个，0.3.5 起 70 个，12-19 反馈回流后 73 个，0.3.6 首版 85 个、菜单重构后 86 个）在任何机器上跑都不会碰真实系统。

### 体检增强

- **`check --json`**：stdout 只输出一份结构化 JSON（`version`/`build`/`fail`/`warn`/`checks[]`/`peers[]`），
  中文段落走 stderr。AI 读 JSON 比读中文段落准，社区求助也便于贴。
- **每一条 FAIL 都带下一步动作**（`运行 repair` / `运行 wg-relay watchdog` …），不再只是"哪里坏了"。
- **限速三处一致**（12-19 反馈回流）：核对运行态 iptables、`wg-watchdog.sh` 的 `RATE`、`rules.v4`
  落盘数值是否都等于当前 `WG_RATE`，不一致时给出 WARN 并指路 `repair`，
  避免此刻正常、下次自愈却把旧限速补回来。
- **shellcheck 零告警**：14 条（`wg_relay.sh` 8 条 + `tests/run.sh` 6 条）逐条就地 `disable` 并写明理由，
  无 error 级。属抑制型基线，见「已知限制」。
- 测试用例从 33 增到 **52**，且不再把版本号写死（`CUR_VER`/`CUR_BUILD` 从被测脚本读），
  以后发版不会让升级用例集体假失败。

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

实测口径：中国电信家宽 → 美东落地，WireGuard 隧道，服务端 1 核 1 GB。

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

## 在 RHEL / Rocky 上用

0.3.2 起会自动适配，但有三件事值得你知道——都是实测踩出来的，不是理论推演。

**1. RHEL 8 的任何一个 minor 都没有 WireGuard 内核模块。**
WireGuard 5.6 才并入主线，而 RHEL 8 的内核基线永远锁在 4.18（从 `4.18.0-305` 到 `4.18.0-553`
只是补丁号变化），Red Hat 也没做 backport。所以 `dnf install wireguard-tools` 只装用户态工具，
`wg-quick up` 照样报 `Unknown device type`。模块必须从 ELRepo 取 `kmod-wireguard`。

**要不要重启，取决于 kmod 与运行内核是否匹配**，不是红帽系的固有要求：ELRepo 通常只为最新
el8 内核构建 kmod，若它连带装了新内核，才需要重启切过去。`repair` 装完会自己 `modprobe` 验证，
失败时明确告诉你走 DKMS 路线（`kernel-devel-$(uname -r)` + `gcc` + `make`，免重启但每次内核升级要重编）。

**2. `firewall-cmd --reload` 会清空脚本写的 iptables 规则。**
reload 之后 `iptables -S FORWARD` 只剩 `-P FORWARD DROP`，`nat POSTROUTING` 只剩策略行——
**NAT 没了 = 客户端立刻断网**。兜底是看门狗（最长 2 分钟），根治是 reload 后紧跟一条 `wg-relay repair`。
`check` 检测到 firewalld 在运行时会主动提醒这一条。

**端口放行（0.3.6 起自动处理）。** firewalld 的 INPUT 链优先于脚本写的 iptables：端口没在 firewalld
放行时，服务端看起来一切正常，客户端握手包却一个都进不来。现在 `repair`/`install` 发现 firewalld
在跑会自动 `firewall-cmd --add-port=<端口>/udp` 并写 `--permanent`；`check` 发现端口没放行直接判
**FAIL**（不是普通提醒）。如果之前手工放行过旧端口，换端口后旧端口不会自动移除，按需手工
`firewall-cmd --permanent --remove-port=<旧端口>/udp`。

**3. 管理服务器时先停客户端隧道。**
客户端 `AllowedIPs = 0.0.0.0/0` 会把**发往服务器公网 IP 的 SSH 也带进隧道**，然后被防火墙策略挡掉——
管理通道自锁，只能从控制台救。要么先停隧道走公网，要么把服务器 IP 从客户端 `AllowedIPs` 里排除。
默认客户端配置只写 `0.0.0.0/0`（不再带 `::/0`），是无 IPv6 出口 VPS 上避免 IPv6 黑洞的取舍；
真有 IPv6 出口时用 `WG_ALLOWED_IPS` 显式开启。

想让客户端"只能上网、摸不到服务器端口"，需要 `firewalld` 侧单独配一套策略，
这属于发行版特定配置、不进脚本（脚本只保证转发通、FORWARD 默认 DROP）。
RHEL 8 自带的 firewalld 0.8.2 没有 `policy` 对象（0.9+ 才有），官方推荐语法用不了，
得用 zone target + 端口维度 rich rule 组合——`ROADMAP.md` 里有完整推导和踩过的四条弯路。

## 批量生成客户端

要给一批设备（一间办公室的 100 台电脑、一批发的机器）配隧道时，一个个 `add` 太慢——
每个都要 `syncconf` 一次，还要看二维码。

**第一次用 batch？先在服务器上跑一遍自检**（1 分钟，全自动，测完恢复现场）：

```bash
# 已 clone 仓库：仓库里直接跑
bash tests/server-selftest.sh
# 只装了 wg-relay 单文件：把自检脚本也拉下来
curl -fsSL https://raw.githubusercontent.com/ymf-vet/network/main/tests/server-selftest.sh -o server-selftest.sh
bash server-selftest.sh
```

它会用临时配置把 batch 的每段逻辑在你这台服务器上真实走一遍——默认分配是否连续、
`rm` 造洞后 `--reuse` 是否精确填回、孤儿配置是否被算作占用、zip 里是否恰好 N 个 conf
加一份 README——并在结尾告诉你"自检通过，可以放心批量生成"。既复现了批量逻辑，
也能看懂每一步在验证什么。

```bash
wg-relay batch                # 100 份：client100 ~ client199
wg-relay batch 30 200         # 30 份：client200 ~ client229
wg-relay batch 50 1 phone     # 50 份：phone1 ~ phone50
```

产出是一个 zip，平铺放着 `client100.conf` ~ `client199.conf` 加一份 `README.txt`：

```
wg-batch-client100-199-20261213-231500.zip
├── client100.conf
├── ……
├── client199.conf
└── README.txt          # 导入说明、每份配置的地址、私钥处置提醒、第三方客户端注意事项
```

**它和循环调 `add` 有三处不同，都是为了不出错：**

1. **地址自己递增，不查 `wg0.conf` 取最大值。** `add` 的逻辑是"读最大地址 +1"，
   如果先批量写 100 份配置、最后才统一追加 peer，这 100 份会全部抢到同一个 IP。
2. **只在最后同步一次。** `add` 每次都 `syncconf`，100 个就是 100 次；批量合并后同步一次，
   而且每个 peer 带 `#name=client1xx` 注释，`wg-relay rm client150` 能精确删掉它。
3. **失败整体回滚。** 生成到第 60 个失败、或者最后打包失败，都会把 `wg0.conf` 恢复到批量前，
   不会留下"已注册但客户端拿不到配置"的孤儿 peer（那种 peer 会永久占掉地址，
   下次再试还会撞重名）。

**容量边界**：默认子网 `10.9.0.0/24` 里 `.0`/`.1`/`.255` 不可用，能分出去的是 `.2`~`.254`，
共 253 个。`batch` 会提前算剩余量，装不下就直接拒绝并告诉你还剩多少，不会写到 `.256` 去。
单次上限 200 个——再多就该考虑分批发放，而不是把一个 zip 里塞几百个私钥。

### 名字与地址的关系（值得先弄明白）

**名字和 IP 不绑定。** 名字只是 `wg0.conf` 里的一行注释：

```ini
[Peer]
#name=client101          ← 注释，wg-quick 直接跳过
PublicKey = 4L0kIGCW…    ← 真正的身份
AllowedIPs = 10.9.0.4/32 ← 真正的地址
```

所以：

- 名字只用于**查找和删除**（`wg-relay rm client150` 靠这行注释精确定位）。
- **地址默认只增不退。** `batch` 永远从当前最大值往后排，即使中间有空洞。
  这是故意的：同一个 IP 永远对应同一个人，翻历史日志时不会出现"上周是这个、这周是那个"。
- **只有 `rm` 会真正释放地址**——它同时删掉 peer、`.conf` 和 `.key`。
  手工去 `wg0.conf` 里删几行 peer，`batch` 不会把那些地址当空闲（`.conf` 还在，说明那台设备
  可能还在用旧配置），这种情况 `check` 会报"孤儿配置"，用 `rm` 清理干净。

**地址快用完时怎么办**：`check` 会报当前用量和中间的空洞。用 `--reuse` 让 `batch` 优先填空洞：

```bash
wg-relay check                          # 看还剩多少、有几个空洞
wg-relay batch 10 300 --reuse           # 优先复用空洞，不够才往后追加
```

`--reuse` 只在**连续空洞够装下整批**时才复用；空洞太碎会退回追加并提示。
代价是那个地址换了主人——如果在意"IP 与人对得上"这件事，就别用它。

**这个 zip 里全是私钥。** 发出去之后立刻删掉，别留在聊天记录、网盘或邮箱里；
脚本产出的 zip 本身权限是 600。某台设备丢了，`wg-relay rm client1xx` 只影响那一台。

需要 `zip` 命令（`apt-get install -y zip` / `dnf install -y zip`）。

**zip 落在哪**：默认放在你执行命令时的当前目录；当前目录不可写则退到 `/root`。
想指定位置用 `WG_BATCH_OUT=/some/dir wg-relay batch`。不会写进 `/usr/local/`——
那是放可执行文件的目录，不该塞一个满是私钥的压缩包。

## 只换端口，不换密钥

出现"突然连不上"或"速度断崖式下跌"时，先分清是故障还是被干扰。**不要直接跑 `install`**
——它会同时换密钥和端口，所有客户端都要重新导入配置。

最小动作是只改端口：

```bash
wg-relay check                                          # 先确认不是接口/规则问题
sed -i 's/^ListenPort.*/ListenPort = <新端口>/' /etc/wireguard/wg0.conf
systemctl restart wg-quick@wg0
wg-relay repair                                         # 重建限速规则并落盘（旧端口的会顺手清掉）
```

客户端配置里的 `Endpoint` 端口要同步改，否则握手不会成功——这一步脚本帮不了。

## 测试

```bash
bash tests/run.sh          # 86 个用例
bash tests/run.sh P1       # 只跑名字里含 P1 的
```

Linux 上几秒跑完；Windows 的 Git Bash 里会因为每次进程创建都要过一遍安全软件而慢很多
（本机实测 15 分钟左右），用例本身不变。

另外有一份**跑在真实服务器上**的自检 `tests/server-selftest.sh`：mock 测的是脚本逻辑，
自检修的是"脚本逻辑 + 你这台服务器的真实环境"（网段、已装版本、zip、地址口径）是否匹配。
第一次用 `batch` 前建议先跑它，详见「批量生成客户端」一节。

### 真实服务器实测（0.3.5）

mock 之外，0.3.5 候选脚本在一台 **Rocky Linux 8 / RHEL 8 系 + firewalld** 的真实中继机
（1 核 1 GB，内核 4.18，libc/kmod 路径）上以**只读方式**跑过一遍，不部署、不改线上配置：

- `bash -n` 语法通过；脚本内 `version` 打印 `0.3.5 (build 2026-12-17)`
- `check`：0 FAIL / 2 WARN（与 0.3.2 一致，WARN 是 ambient 的 firewalld 与一个停滞 peer）
- `check --json`：输出合法 JSON，`peers` 字段正确给出 `stalled` 状态
- `wg show transfer` 的 rx/tx 计数与 `latest-handshakes` 的握手时间在这台机器上都能读到，
  L2 流量判活依赖的数据源在 RHEL 8 的 `wireguard-tools` 上可用

**没有**在这台服务器上跑完整套 `tests/run.sh`（它是 mock 测试，本就设计为在本地跑），
也**没有**做 `install` / `upgrade` 这类会改动线上接口的动作——那是对现有客户端的破坏性变更，
要单独安排窗口。mock 套件覆盖逻辑与规则文本，真实服务器实测覆盖"脚本在目标发行版上能否解析、
数据源是否可读、输出是否正常"。

> 这台服务器上现役的是 0.3.2 的 `wg-relay` 加上一份 12-15 就地修过的三层看门狗（`/usr/local/bin/wg-watchdog.sh`），
> 它的状态文件名是 `/run/wg-watchdog.state` 与 `/run/wg-watchdog-l3.state`；0.3.5 改回
> `/run/wg-watchdog.l2` 与 `/run/wg-watchdog.l3`。**升级到 0.3.5 并重新生成看门狗后，旧状态文件会被弃用**，
> 第一次运行按"无历史基线"处理，属预期行为。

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
