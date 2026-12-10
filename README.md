# AI-Wireguard · WireGuard 中继标准包

**版本 0.2** · 开源（MIT 许可，详见 [LICENSE](LICENSE)） · [English](README.en.md)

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
| `wg_relay.sh` | 全部功能，约 575 行，幂等 |
| `README.md` | 本文件（怎么用，中文） |
| `README.en.md` | 英文说明 |
| `ROADMAP.md` | 演进备忘、设计判断依据、待办清单 |
| `LICENSE` | MIT 许可 |

## 现状与演进

**当前版本 0.2（已开源）** —— 功能完整，单机生产可用。开源软件不追求"完美才发布"——
先把能用的东西放出来，已知限制如实列在下面，后续按使用反馈演进。

0.2 相对 0.1 的变化：部署改为两条路径——推荐服务器直接拉取，另保留"本地能访问 GitHub 但服务器连不上"时的中转方式；详见下方「部署」。

已知限制：
- 只在 Ubuntu 18.04 + legacy iptables 实测过；Debian 10+ 的 nft 后端、RHEL 系未验证；
  Alpine/BusyBox 不兼容（用了进程替换、bash 4+、iproute2）
- 未过 shellcheck
- 无可复现的测试用例

演进不预设版本号或时间点——按使用反馈补兼容性、shellcheck、测试用例、英文摘要。
具体待办与设计判断见 `ROADMAP.md`。

**最短的检验方式**：把脚本丢给一个刚装好 Ubuntu 的人，只说"用这个建个 VPN"，看他能不能跑通。跑通则证明可用性，卡住的地方就是后续该改的。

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

少数情况（国内网络常见）本地能打开 GitHub，服务器却拉不动。这时把本地当中转：

1. 本地浏览器打开 `https://raw.githubusercontent.com/ymf-vet/network/main/wg_relay.sh` 另存为 `wg_relay.sh`（本地有 curl 也可 `curl -fsSL <该链接> -o wg_relay.sh`；Win7/XP 没有内置 curl，用浏览器另存或 PowerShell 的 `Invoke-WebRequest`）。
2. 传到服务器：
```bash
scp wg_relay.sh root@<服务器IP>:/usr/local/bin/wg-relay
```
3. 登录服务器执行：
```bash
ssh root@<服务器IP> "chmod 755 /usr/local/bin/wg-relay && wg-relay repair"
```

两种方式走到最后一步都一样 —— `repair` 会自动装依赖、生成密钥、建配置、起服务、配防火墙、装看门狗，全新机器同样适用。

## 命令

| 命令 | 作用 |
|---|---|
| `wg-relay check` | **体检，排障第一步**。接口/防火墙/peer 会话/资源逐项下结论 |
| `wg-relay repair` | 修复。幂等，可反复跑，不动密钥和端口 |
| `wg-relay install` | 重装。**会换密钥和端口**，需输入 YES 确认 |
| `wg-relay add NAME` | 加用户，自动分配 IP，打印配置和二维码 |
| `wg-relay rm NAME` | 删用户 |
| `wg-relay list` | 列出所有客户端 + 在线 peer |
| `wg-relay qr NAME` | 显示指定用户二维码 |
| `wg-relay status` | 原始输出（wg show + iptables），要自己看细节时用 |
| `wg-relay version` | 显示版本号 |
| `wg-relay watchdog` | 重装/重启看门狗 |
| `wg-relay menu` | 交互菜单 |

`status` 给的是原始状态（脱敏示例），密钥、端口、内网地址都已隐去——
字段结构和权限位仍然可读，方便你看懂该关注哪几行：

![原始状态（脱敏）](images/status.png)

## 内置了什么

**网络层**
- `ip_forward` + 安全基线（syncookies、rp_filter、禁重定向、log_martians）落 `/etc/sysctl.d/`
- `FORWARD` 默认 `DROP`，只放行 conntrack 已建立 + 进出 wg0 —— 防被当开放代理
- NAT 伪装
- UDP 端口 hashlimit 20 包/秒/单 IP —— 防泛洪打穿隧道

**看门狗（两层）**
- **L1 接口层**：wg0 不在、地址丢失、iptables 规则被清 → 重启接口并重配
- **L2 会话层**：peer 握手停滞超过 180 秒 → 清空 endpoint 强制重协商
  - 这是治"家宽换 IP 后隧道假死"的关键。原版看门狗只查接口，握手停了它完全不知道
  - 从未握手的 peer 不会被误伤（`epoch=0` 跳过）
  - 阈值可用环境变量 `WG_STALL_SEC` 调整

**自愈不动的东西**：密钥、端口、客户端配置。反复跑 `repair` 不会让你手机上的配置失效。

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

## 为什么在 ymf-vet 名下

`ymf-vet` 是喻马分（yumafen）相关项目的组织。喻马分是一套兽医知识工程体系——
16 个专业单据模块、卷宗、专家包，规格复杂、持续演进。本项目**不是**这套知识系统的一部分，
而是它背后的一块基础设施：一台给开发和协作用的远程接入中继。

把它单独开源，有两个原因：一是它本身完全通用——任何需要一台稳定中继的人都用得上，
和兽医知识毫无关系；二是它从真实运维事故里长出来（磁盘写满、家宽 IP 变化导致隧道假死、
看门狗形同虚设），这些坑值得让更多人绕开。

所以组织名只是归属标签，不代表功能关联。**工具是通用的，挂在这里是因为它服务的项目在这里。**

## 其他

- `ROADMAP.md` —— 演进备忘与判断依据
- `LICENSE` —— MIT 许可（Copyright 2026 Mark-ymf）

遇到问题先跑 `wg-relay check`，把输出贴出来即可——它本身就是一份可直接复现的诊断报告。
