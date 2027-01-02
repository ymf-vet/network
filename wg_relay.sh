#!/usr/bin/env bash
# AI-Wireguard — WireGuard 中继标准包，单文件自足，幂等
# 版本：0.3.6  build 2027-01-02（开源，MIT 许可；详见 LICENSE）
# 子命令：repair 修复 / install 重装 / uninstall 卸载 / upgrade 自升级
#         user add·list·rm·qr 用户管理（add·list·rm·qr 为兼容别名）/ batch 批量生成
#         check [--json] 体检 / status 原始状态 / watchdog 看门狗 / help 帮助 / menu 菜单
# 看门狗三层：L1 接口与防火墙自愈；L2 peer 流量判活（握手陈旧≠掉线）；L3 SSH 控制面只读观测
# 用法：wg_relay.sh [repair|install|uninstall [--purge]|upgrade [--check|--yes]|user <add|list|rm|qr>|batch [N] [起]|check [--json]|status|watchdog|help|menu]
# 环境变量：WG_SERVER_IP 公网 IP / WG_STALL_SEC 停滞阈值(180) / WG_RATE 限速包速率(1000)
#           WG_DNS 客户端 DNS / WG_ALLOWED_IPS 客户端路由(0.0.0.0/0) / WG_MTU 隧道 MTU(1420)
#           WG_SUBNET / WG_IF / WG_CONF_DIR
#           WG_RP_FILTER 反向路径校验模式(2) / WG_BOOT_UNIT 开机恢复单元(1) / WG_UPDATE_URL
#           WG_UPDATE_SHA256 升级前校验远端脚本摘要 / WG_L3 SSH 控制面观测(1) / WG_SSH_UNIT / WG_SSH_PORT
#           WG_SSH_WHITELIST 额外白名单 / WG_KEEPALIVE 客户端保活秒数(25) / WG_LOCK 配置并发锁(1)

set -uo pipefail
umask 077

WG_VERSION="0.3.7"
# 构建标识：同一个版本号可能改过多次，光看版本号分不清装的是哪个。
# 用日期，天然单调，可以直接比较大小；`wg-relay version` 会打印出来。
WG_BUILD="2027-01-02"

WG_CONF_DIR="${WG_CONF_DIR:-/etc/wireguard}"
WG_IF="${WG_IF:-wg0}"
WG_SUBNET="${WG_SUBNET:-10.9.0}"
WG_MTU="${WG_MTU:-1420}"
WG_DNS="${WG_DNS:-1.1.1.1, 8.8.8.8}"
# 客户端默认只转发 IPv4：大量 VPS 没有 IPv6 出口，写死 ::/0 会让 IPv6 流量进隧道后黑洞，
# 表现为"网页首开很慢"。服务器确有 IPv6 出口时显式设 WG_ALLOWED_IPS="0.0.0.0/0, ::/0"。
WG_ALLOWED_IPS="${WG_ALLOWED_IPS:-0.0.0.0/0}"
WG_STALL_SEC="${WG_STALL_SEC:-180}"
WG_RATE="${WG_RATE:-1000}"
# 反向路径校验：1=严格，2=松散。WireGuard 是非对称路由——回程包从 wg0 进来、
# 源地址却是公网，严格模式下内核判定为 martian 直接丢，表现为"隧道能建、流量断续"。
# VPN 中继的标准做法是 2；真要严格校验就得逐条加路由，代价远大于收益。
WG_RP_FILTER="${WG_RP_FILTER:-2}"
WG_PORT_FILE="${WG_CONF_DIR}/.port"
WG_CONF="${WG_CONF_DIR}/wg0.conf"

# 路径集中定义，便于测试与迁移（生产环境用默认值即可）
WG_BIN_DIR="${WG_BIN_DIR:-/usr/local/bin}"
WG_SYSTEMD_DIR="${WG_SYSTEMD_DIR:-/etc/systemd/system}"
WG_SYSCTL_DIR="${WG_SYSCTL_DIR:-/etc/sysctl.d}"
WG_LOG_DIR="${WG_LOG_DIR:-/var/log}"
WG_LOGROTATE_DIR="${WG_LOGROTATE_DIR:-/etc/logrotate.d}"
WG_PROFILE_DIR="${WG_PROFILE_DIR:-/etc/profile.d}"
WG_DNSMASQ_DIR="${WG_DNSMASQ_DIR:-/etc/dnsmasq.d}"
WG_MODULES_DIR="${WG_MODULES_DIR:-/etc/modules-load.d}"
# /proc 回读路径抽成变量（0.3.6 真机验收发现）：写死 /proc 会让 mock 测试读到宿主机的真实内核值，
# 测试结果依赖"碰巧在什么机器上跑"。测试里把这两个变量指向不存在路径即自声明环境。
WG_PROC_IP_FORWARD="${WG_PROC_IP_FORWARD:-/proc/sys/net/ipv4/ip_forward}"
WG_PROC_RP_FILTER="${WG_PROC_RP_FILTER:-/proc/sys/net/ipv4/conf/all/rp_filter}"
WG_BACKUPS="${WG_BACKUPS:-/root/wg-backups}"
WG_RULES="${WG_RULES:-/etc/iptables/rules.v4}"
WG_WATCHDOG="${WG_BIN_DIR}/wg-watchdog.sh"
WG_WATCHLOG="${WG_LOG_DIR}/wg-watchdog.log"
WG_L2_STATE="${WG_L2_STATE:-/run/wg-watchdog.l2}"
WG_L3_STATE="${WG_L3_STATE:-/run/wg-watchdog.l3}"
# 配置并发锁：add/batch/rm 都会改同一份 wg0.conf，两人同时跑可能互相覆盖。
# 有 flock 就加，没有就跳过（不是所有环境都带 util-linux）。
WG_LOCK="${WG_LOCK:-1}"
WG_LOCK_FILE="${WG_LOCK_FILE:-/run/wg-relay.lock}"
# 看门狗 L3：SSH 控制面只读观测。默认开；不需要就在环境变量里 WG_L3=0 关掉。
# L3 不碰认证方式、不改 sshd 配置——只记录状态，唯一自动动作是 fail2ban 误封白名单时解封。
WG_L3="${WG_L3:-1}"
WG_SSH_UNIT="${WG_SSH_UNIT:-sshd}"
WG_SSH_PORT="${WG_SSH_PORT:-22}"
WG_SSH_WHITELIST="${WG_SSH_WHITELIST:-}"
# 客户端保活：默认 25（保持既有行为，实测能穿 NAT 并让握手保持新鲜）；设 0 则不写该行。
# L2 改流量判活后它不再是"必需项"，但保留默认值对现有客户端最安全。
WG_KEEPALIVE="${WG_KEEPALIVE:-25}"
# 开机恢复单元：Debian 系靠 iptables-persistent 落盘，RHEL 系没有这个包（也不该有），
# 只能靠一个 oneshot 单元开机跑 repair。默认开，Debian 上等于多一层保险。
WG_BOOT_UNIT="${WG_BOOT_UNIT:-1}"
WG_UPDATE_URL="${WG_UPDATE_URL:-https://raw.githubusercontent.com/ymf-vet/network/main/wg_relay.sh}"
# 供应链：默认指向 main（保持原有行为），但强烈建议升级时固定到 commit 并配 WG_UPDATE_SHA256。
# 设置了 WG_UPDATE_SHA256 才启用校验，避免破坏既有 upgrade 流程。
WG_UPDATE_SHA256="${WG_UPDATE_SHA256:-}"

info(){ echo "[INFO] $*"; }
ok(){   echo "[ OK ] $*"; }
warn(){ echo "[WARN] $*" >&2; }     # 走 stderr：不能被 $(...) 当成返回值收走
die(){  echo "[FAIL] $*" >&2; exit 1; }

# 数值型环境变量兜底，避免 $(( )) 被非数字炸掉
case "$WG_RATE" in ''|*[!0-9]*) WG_RATE=1000 ;; esac
case "$WG_STALL_SEC" in ''|*[!0-9]*) WG_STALL_SEC=180 ;; esac
case "$WG_SSH_PORT" in ''|*[!0-9]*) WG_SSH_PORT=22 ;; esac
case "$WG_KEEPALIVE" in ''|*[!0-9]*) WG_KEEPALIVE=25 ;; esac

has(){ command -v "$1" >/dev/null 2>&1; }
need_root(){ [ "$(id -u)" -eq 0 ] || die "请用 root 运行"; }
# 客户端配置里的保活行：WG_KEEPALIVE=0 时输出空行（不写该字段）
keepalive_line(){ [ "$WG_KEEPALIVE" -gt 0 ] && printf 'PersistentKeepalive = %s' "$WG_KEEPALIVE"; }

# 用户名不区分大小写：新用户统一按小写保存；查找已有用户时忽略大小写，
# 以兼容升级前用大写建的老用户（Phone.conf 也能被 user rm PHONE 找到）。
norm_user(){ printf '%s' "$1" | tr 'A-Z' 'a-z'; }
resolve_user(){   # $1=用户名（任意大小写）；输出磁盘上的实际名字，找不到返回 1
    local want f base
    want=$(norm_user "$1")
    [ -f "${WG_CONF_DIR}/${want}.conf" ] && { printf '%s' "$want"; return 0; }
    for f in "$WG_CONF_DIR"/*.conf; do
        [ -f "$f" ] || continue
        base=$(basename "$f" .conf)
        [ "$base" = "wg0" ] && continue
        [ "$(norm_user "$base")" = "$want" ] && { printf '%s' "$base"; return 0; }
    done
    return 1
}

# 确认提示：不区分大小写，y / yes 都算同意（可带空白）；其余输入（n / no / 空）一律视为取消
confirm_yes(){   # $1=提示语
    local a
    read -r -p "$1" a || return 1
    a=$(printf '%s' "${a:-}" | tr -d '[:space:]' | tr 'A-Z' 'a-z')
    case "$a" in y|yes) return 0 ;; *) return 1 ;; esac
}

# 配置并发锁：add/batch/rm 都会改 wg0.conf，避免两人同时写互相覆盖。
# 没有 flock 的环境（如 Git Bash）静默跳过，不阻断正常使用。
_LOCK_HELD=0
lock_config(){
    [ "$WG_LOCK" = "1" ] || return 0
    [ "$_LOCK_HELD" = "1" ] && return 0
    has flock || return 0
    local lf="$WG_LOCK_FILE"
    if [ ! -d "$(dirname "$lf")" ] || [ ! -w "$(dirname "$lf")" ]; then
        lf="${WG_CONF_DIR}/.wg-relay.lock"
    fi
    # 花括号让 2>/dev/null 只作用于 open 本身；直接 `exec 9>... 2>/dev/null`
    # 会把整个 shell 的 stderr 永久重定向掉
    { exec 9>"$lf"; } 2>/dev/null || return 0
    if ! flock -n 9; then
        # 注意不能写 `exec 9>&- 2>/dev/null`：那会把整个 shell 的 stderr 永久改掉
        exec 9>&-
        die "另一个 wg-relay 正在修改配置，请稍后再试"
    fi
    _LOCK_HELD=1
}
unlock_config(){
    [ "$_LOCK_HELD" = "1" ] || return 0
    flock -u 9 2>/dev/null || true
    exec 9>&-
    _LOCK_HELD=0
}

# 查 iptables -S 输出里是否含某段文本。
# 注意：不能写成 `iptables -S X | grep -q ...` —— pipefail 下 grep -q 提前退出会让上游吃到 SIGPIPE，
# 整条管道被判为失败，规则明明存在却报"缺失"。
# 另一条实测经验：Debian 11 + iptables 1.8.7(nf_tables) 的 `-C` 命中时会把规则本身打到 stdout，
# 所以所有 -C 探测都要 >/dev/null，否则体检输出里会混进一行规则。
ipt_has(){
    local rules
    rules=$(iptables -S "$1" 2>/dev/null) || true
    [ -n "$rules" ] || return 1
    grep -q -- "$2" <<< "$rules"
}

default_iface(){
    local e
    e=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
    [ -n "$e" ] && echo "$e" || echo "eth0"
}

# firewalld 的 INPUT 链优先于脚本写的 iptables 规则：端口没在 firewalld 里放行，
# 服务端看起来一切正常，客户端握手包却一个都进不来（外部社区文档反馈的空白点）。
firewalld_active(){ has firewall-cmd && [ "$(systemctl is-active firewalld 2>/dev/null)" = "active" ]; }
firewalld_open(){   # $1=端口；已在 firewalld 放行则无事发生；返回 1 表示没放行成功
    local port="$1"
    firewalld_active || return 0
    firewall-cmd --query-port="${port}/udp" >/dev/null 2>&1 && return 0
    if firewall-cmd --add-port="${port}/udp" >/dev/null 2>&1 \
        && firewall-cmd --permanent --add-port="${port}/udp" >/dev/null 2>&1; then
        ok "firewalld 已放行 UDP ${port}（运行时 + 永久）"
        return 0
    fi
    warn "firewalld 放行 UDP ${port} 失败，客户端握手包会进不来。手工执行："
    warn "  firewall-cmd --permanent --add-port=${port}/udp && firewall-cmd --reload && wg-relay repair"
    return 1
}

server_ip(){
    # 优先不依赖外网：从默认路由反查源地址。VPS 公网 IP 直绑网卡时这就是答案，
    # 也避免了 Debian 最小镜像没有 curl、或 EOL 源装不上 curl 的死路。
    local ip=""
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null \
        | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
    # 有 curl 时再问一次外部服务（机器在 NAT 后面时，只有这里能拿到真实出口）
    if [ -z "$ip" ] && has curl; then
        ip=$(curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)
        [ -n "$ip" ] || ip=$(curl -4fsS --max-time 8 https://ifconfig.me/ip 2>/dev/null || true)
    fi
    [ -n "$ip" ] || ip=$(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' /etc/hosts 2>/dev/null | grep -v '^127\.' | head -n1 || true)
    case "$ip" in
        10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*)
            warn "检测到内网地址 $ip —— 若服务器在 NAT 后面，请用 WG_SERVER_IP=<公网IP> 指定" >&2 ;;
    esac
    echo "$ip"
}

backup(){
    # 全新机器上 /etc/wireguard 可能还不存在，tar 会失败；这不是错误，跳过即可
    if [ ! -d "$WG_CONF_DIR" ]; then
        info "尚无 $WG_CONF_DIR，跳过备份"
        return 0
    fi
    mkdir -p "$WG_BACKUPS"
    # shellcheck disable=SC2155  # date 不会失败，拆分声明反而啰嗦
    local b="${WG_BACKUPS}/wg-$(date +%Y%m%d-%H%M%S).tar.gz"
    tar czf "$b" -C / "${WG_CONF_DIR#/}" 2>/dev/null || die "备份失败"
    ok "已备份到 $b"
}

read_port(){
    local p=""
    if [ -f "$WG_CONF" ]; then
        # 用 grep 取行再用 tr 去空白，避免 awk 对 $2 赋值的实现差异
        p=$(grep -E '^[[:space:]]*ListenPort[[:space:]]*=' "$WG_CONF" 2>/dev/null | head -n1 | cut -d= -f2 | tr -d '[:space:]')
    fi
    [ -z "$p" ] && [ -f "$WG_PORT_FILE" ] && p=$(tr -d '[:space:]' < "$WG_PORT_FILE")
    case "$p" in
        ''|*[!0-9]*) p=$((10000 + RANDOM % 50000)) ;;
    esac
    echo "$p"
}

ensure_keys(){
    mkdir -p "$WG_CONF_DIR"
    [ -s "${WG_CONF_DIR}/sprivatekey" ] || wg genkey > "${WG_CONF_DIR}/sprivatekey"
    [ -s "${WG_CONF_DIR}/cprivatekey" ] || wg genkey > "${WG_CONF_DIR}/cprivatekey"
    wg pubkey < "${WG_CONF_DIR}/sprivatekey" > "${WG_CONF_DIR}/spublickey"
    wg pubkey < "${WG_CONF_DIR}/cprivatekey" > "${WG_CONF_DIR}/cpublickey"
}

ensure_sysctl(){
    local d="${WG_SYSCTL_DIR}/99-wireguard-forward.conf"
    local s="${WG_SYSCTL_DIR}/99-wireguard-security.conf"
    mkdir -p "$WG_SYSCTL_DIR"

    # 转发：只保留一行，不重复追加
    if [ ! -f "$d" ] || ! grep -qx 'net.ipv4.ip_forward=1' "$d"; then
        echo 'net.ipv4.ip_forward=1' > "$d"
    fi
    sysctl -qw net.ipv4.ip_forward=1 2>/dev/null || warn "sysctl 写入失败"
    # 落盘成功不等于生效（容器、只读 /proc 都会静默失败）—— 这里是客户端"上不了网"的根因，必须可见
    if [ -r "$WG_PROC_IP_FORWARD" ] && [ "$(cat "$WG_PROC_IP_FORWARD")" != "1" ]; then
        die "ip_forward 未生效（当前 $(cat "$WG_PROC_IP_FORWARD")），客户端无法出网"
    fi

    # 网络层安全：整份覆盖写，天然幂等
    # rp_filter 必须是 2（松散），不能是 1。这条在 0.3 里写死成 1，是 RHEL 8 实测
    # 抓出来的缺陷：严格模式下 WireGuard 的非对称路由被判 martian，流量断断续续。
    cat > "$s" <<EOS
# WireGuard 中继 —— 网络层安全基线（wg-relay 管理，勿手改）
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = ${WG_RP_FILTER}
net.ipv4.conf.default.rp_filter = ${WG_RP_FILTER}
net.ipv4.tcp_max_syn_backlog = 2048
net.ipv4.tcp_synack_retries = 2
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.icmp_ignore_bogus_error_responses = 1
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.log_martians = 1
EOS
    sysctl -qp "$s" 2>/dev/null || true
    # 只落盘不生效，是最容易"看起来 OK 但实际没生效"的一类失败，所以回读 /proc
    local rp=""
    [ -r "$WG_PROC_RP_FILTER" ] && rp=$(cat "$WG_PROC_RP_FILTER")
    if [ -n "$rp" ] && [ "$rp" != "$WG_RP_FILTER" ]; then
        warn "rp_filter 当前是 $rp（期望 $WG_RP_FILTER）—— 严格模式会丢 WireGuard 回程包"
    elif [ "$WG_RP_FILTER" != "2" ]; then
        warn "rp_filter 被改成 $WG_RP_FILTER（非 2）—— 隧道可能出现 martian 丢包"
    fi
    ok "IP 转发已开启；安全基线已应用（$s，rp_filter=$WG_RP_FILTER）"
}

init_server_conf(){
    ensure_keys
    local port eth s1 c2
    port=$(read_port)
    echo "$port" > "$WG_PORT_FILE"
    eth=$(default_iface)
    s1=$(cat "${WG_CONF_DIR}/sprivatekey")
    c2=$(cat "${WG_CONF_DIR}/cpublickey")

    cat > "$WG_CONF" <<EOF
[Interface]
PrivateKey = $s1
Address = ${WG_SUBNET}.1/24
ListenPort = $port
MTU = $WG_MTU
PostUp = iptables -C FORWARD -i $WG_IF -j ACCEPT >/dev/null 2>&1 || iptables -A FORWARD -i $WG_IF -j ACCEPT
PostUp = iptables -C FORWARD -o $WG_IF -j ACCEPT >/dev/null 2>&1 || iptables -A FORWARD -o $WG_IF -j ACCEPT
PostUp = iptables -t nat -C POSTROUTING -s ${WG_SUBNET}.0/24 -o $eth -j MASQUERADE >/dev/null 2>&1 || iptables -t nat -A POSTROUTING -s ${WG_SUBNET}.0/24 -o $eth -j MASQUERADE
PostDown = iptables -D FORWARD -i $WG_IF -j ACCEPT 2>/dev/null || true
PostDown = iptables -D FORWARD -o $WG_IF -j ACCEPT 2>/dev/null || true
PostDown = iptables -t nat -D POSTROUTING -s ${WG_SUBNET}.0/24 -o $eth -j MASQUERADE 2>/dev/null || true

[Peer]
PublicKey = $c2
AllowedIPs = ${WG_SUBNET}.2/32
EOF
    chmod 600 "$WG_CONF" "$WG_PORT_FILE"
    ok "服务端配置已建立，端口 $port"
}

write_client_conf(){
    local name="$1" keyfile pub last ip s2 srv port priv
    if [ "$name" = "client" ] && [ -s "${WG_CONF_DIR}/cprivatekey" ]; then
        keyfile="${WG_CONF_DIR}/cprivatekey"
    else
        keyfile="${WG_CONF_DIR}/${name}.key"
    fi
    if [ -s "$keyfile" ]; then
        priv=$(cat "$keyfile")
    else
        priv=$(wg genkey)
        echo "$priv" > "$keyfile"
    fi
    pub=$(echo "$priv" | wg pubkey)
    if [ "$name" = "client" ]; then
        ip=2
    else
        last=$(grep -oE "${WG_SUBNET}\.[0-9]+/32" "$WG_CONF" 2>/dev/null | awk -F'[./]' '{print $4}' | sort -n | tail -n1)
        [ -z "$last" ] && last=1
        ip=$((last + 1))
    fi
    s2=$(cat "${WG_CONF_DIR}/spublickey")
    port=$(read_port)
    srv="${WG_SERVER_IP:-}"
    [ -n "$srv" ] || srv=$(server_ip)
    if [ -z "$srv" ]; then
        warn "无法自动检测服务器公网 IP。请手动指定后重试："
        warn "    WG_SERVER_IP=1.2.3.4 $0 ${1:-add} $name"
        warn "或直接编辑 ${WG_CONF_DIR}/${name}.conf 里的 Endpoint"
        srv="SERVER_IP_UNKNOWN"
    fi

    cat > "${WG_CONF_DIR}/${name}.conf" <<EOF
[Interface]
PrivateKey = $priv
Address = ${WG_SUBNET}.${ip}/24
DNS = $WG_DNS
MTU = $WG_MTU

[Peer]
PublicKey = $s2
Endpoint = ${srv}:${port}
AllowedIPs = ${WG_ALLOWED_IPS}
$(keepalive_line)
EOF
    chmod 600 "${WG_CONF_DIR}/${name}.conf" "$keyfile"
    echo "$pub"
}

ensure_running(){
    # 必须由 systemd 托管：看门狗 L1 的修复动作是 systemctl restart，
    # 手工 wg-quick up 起来的接口会让 restart 因 "already exists" 失败，自愈等于失效。
    systemctl enable "wg-quick@${WG_IF}" >/dev/null 2>&1 || true
    if systemctl is-active --quiet "wg-quick@${WG_IF}" 2>/dev/null; then
        ok "接口 $WG_IF 由 systemd 托管并在线"
        return 0
    fi
    if ip link show "$WG_IF" >/dev/null 2>&1; then
        info "接口存在但 wg-quick@${WG_IF} 未托管（历史遗留），交给 systemd 接管..."
        wg-quick down "$WG_IF" >/dev/null 2>&1 || ip link del "$WG_IF" 2>/dev/null || true
    else
        info "启动 $WG_IF ..."
    fi
    systemctl start "wg-quick@${WG_IF}" || {
        warn "systemd 启动失败，回退到 wg-quick up（此接口看门狗 L1 将无法自愈）"
        wg-quick up "$WG_IF" || die "wg-quick@${WG_IF} 启动失败"
    }
    ok "接口已启动并由 systemd 托管"
}

ensure_firewall(){
    local eth port limit
    # iptables 缺席时所有规则都会 "command not found"，而每条又都吞了 stderr —— 必须在这里硬失败
    has iptables || die "iptables 未安装，无法配置转发/NAT（Debian/Ubuntu 最小镜像默认只有 nft）"
    eth=$(default_iface)
    port=$(read_port)

    # 中继必需：只放行已建立的连接 + 进出 wg0
    iptables -C FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT >/dev/null 2>&1 \
        || iptables -I FORWARD 1 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT \
        || die "写入 FORWARD conntrack 规则失败"
    iptables -C FORWARD -i "$WG_IF" -j ACCEPT >/dev/null 2>&1 || iptables -I FORWARD 1 -i "$WG_IF" -j ACCEPT
    iptables -C FORWARD -o "$WG_IF" -j ACCEPT >/dev/null 2>&1 || iptables -I FORWARD 1 -o "$WG_IF" -j ACCEPT
    # 默认拒绝转发，避免被当成开放代理
    iptables -P FORWARD DROP || die "设置 FORWARD 策略失败"

    iptables -t nat -C POSTROUTING -s "${WG_SUBNET}.0/24" -o "$eth" -j MASQUERADE >/dev/null 2>&1 \
        || iptables -t nat -A POSTROUTING -s "${WG_SUBNET}.0/24" -o "$eth" -j MASQUERADE \
        || die "写入 NAT 规则失败"

    # UDP 泛洪防护：单 IP 超过 WG_RATE 包/秒即丢弃（默认 1000，够跑满常见家宽链路）
    # 注意：iptables -C 无法匹配 --hashlimit-name，这里用规则文本判重，避免重复追加
    limit="--hashlimit-above ${WG_RATE}/sec --hashlimit-burst $((WG_RATE * 2)) --hashlimit-mode srcip --hashlimit-name wg-limit"

    # 清理改端口后遗留的旧规则（判重只看当前端口，旧端口规则会一直残留）
    local r
    local -a args
    while read -r r; do
        [ -n "$r" ] || continue
        case "$r" in *"--dport $port "*) continue ;; esac
        read -r -a args <<< "$r"
        args[0]="-D"
        iptables "${args[@]}" 2>/dev/null && info "已清理旧端口限速规则：$r"
    done < <(iptables -S INPUT 2>/dev/null | grep -- '--hashlimit-name wg-limit')

    if ! ipt_has INPUT "--dport $port .*--hashlimit-name wg-limit"; then
        # shellcheck disable=SC2086  # $limit 故意拆成多个 iptables 参数
        iptables -A INPUT -p udp --dport "$port" -m hashlimit $limit -j DROP || die "写入限速规则失败"
    fi

    # 写完再验一遍：规则真的在，才允许打印 OK
    ipt_has INPUT "--dport $port .*--hashlimit-name wg-limit" \
        || die "限速规则未生效（检查 iptables 后端）"
    ok "转发/NAT 规则已就位（$eth）；FORWARD 默认 DROP；UDP $port 限速 ${WG_RATE}/s"
    # firewalld 在跑就顺手把端口放行掉；失败只 warn（check 会把它标成 FAIL）
    firewalld_open "$port" || true
}

install_boot_unit(){
    # 重启后规则全丢，是 RHEL 8 实测里最危险的一条：脚本只 warn 不失败，
    # 用户以为装好了，机器一重启客户端就断网。所以不依赖 iptables-persistent，
    # 直接用 systemd oneshot 在开机后跑一次 repair（repair 不换密钥、不改端口）。
    [ "$WG_BOOT_UNIT" = "1" ] || { info "WG_BOOT_UNIT=0，跳过开机恢复单元"; return 0; }
    has systemctl || return 0
    cat > "${WG_SYSTEMD_DIR}/wg-relay-boot.service" <<EOS
[Unit]
Description=wg-relay boot repair (restore tunnel and firewall rules)
Documentation=https://github.com/ymf-vet/network
# firewalld 在有它的发行版上要先起：它 reload 时会清空 iptables 规则，
# 顺序反了就等于白跑一次 repair
After=network-online.target wg-quick@${WG_IF}.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${WG_BIN_DIR}/wg-relay repair
RemainAfterExit=yes
# repair 里已经自己落盘，这里不重复 enable，避免和用户手工管理的单元打架
TimeoutStartSec=120

[Install]
WantedBy=multi-user.target
EOS
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable wg-relay-boot.service >/dev/null 2>&1 \
        || warn "wg-relay-boot.service 未能 enable（重启后需手工 systemctl start 一次）"
}

persist_firewall(){
    # 脚本加的 conntrack / FORWARD DROP / 限速都不在 wg0.conf 的 PostUp 里，重启即丢。
    # 不落盘的话，机器会在重启后悄悄变回"开放转发"，而没有任何地方会报警。
    if ! has iptables-save; then
        warn "iptables-save 不可用，防火墙规则不会持久化"
        return 0
    fi
    if ! has netfilter-persistent && has apt-get && [ "${WG_SKIP_PERSIST_INSTALL:-0}" != "1" ]; then
        info "安装 iptables-persistent（规则落盘）..."
        printf 'iptables-persistent iptables-persistent/autosave_v4 boolean false\n' | debconf-set-selections 2>/dev/null || true
        printf 'iptables-persistent iptables-persistent/autosave_v6 boolean false\n' | debconf-set-selections 2>/dev/null || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq iptables-persistent >/dev/null 2>&1 || true
    fi
    mkdir -p "$(dirname "$WG_RULES")"
    if iptables-save > "$WG_RULES" 2>/dev/null; then
        chmod 600 "$WG_RULES" 2>/dev/null || true
        if has netfilter-persistent; then
            netfilter-persistent save >/dev/null 2>&1 || true
            ok "防火墙规则已持久化（$WG_RULES，netfilter-persistent）"
        elif has firewall-cmd; then
            # RHEL 系：没有 iptables-persistent，且 firewalld reload 会清掉 iptables 规则。
            # 落盘文件在这里不会被开机读取，真正的兜底是 wg-relay-boot.service。
            ok "防火墙规则已写入 $WG_RULES；firewalld 系统由 wg-relay-boot.service 开机恢复"
            warn "  注意：在 firewalld 系统上执行 firewall-cmd --reload 会清空这些 iptables 规则"
            warn "  需要 reload 时，紧跟一条 wg-relay repair（看门狗最长 2 分钟内也会自己补）"
        else
            warn "规则已写入 $WG_RULES，但未装 iptables-persistent，开机不会自动加载"
            warn "  Debian/Ubuntu：apt-get install -y iptables-persistent"
            warn "  RHEL/Rocky：已提供 wg-relay-boot.service 开机跑 repair，无需该包"
        fi
    else
        warn "iptables-save 失败，规则未持久化（重启后 FORWARD DROP 与限速会丢失）"
    fi
}

sync_conf(){
    if ip link show "$WG_IF" >/dev/null 2>&1; then
        wg syncconf "$WG_IF" <(wg-quick strip "$WG_IF") || die "syncconf 失败"
    else
        systemctl start "wg-quick@${WG_IF}" 2>/dev/null || wg-quick up "$WG_IF" || die "wg-quick up 失败"
    fi
}

install_watchdog(){
    cat > "$WG_WATCHDOG" <<'EOS'
#!/usr/bin/env bash
# WireGuard 中继自愈 —— 三层检查
#   L1 接口层：wg0 是否存在、地址、iptables 规则（坏了就重启接口）
#   L2 会话层：peer 是否真停了——流量计数静止 + 握手陈旧才清 endpoint
#   L3 SSH 层：sshd / 端口 / 配置 / fail2ban 只读观测，白名单误封才解封
set -uo pipefail
IF=__WG_IF__
SUBNET=__WG_SUBNET__
LOG=__WG_LOG__
STALL=__WG_STALL__
RATE=__WG_RATE__
CONF=__WG_CONF__
L2STATE=__WG_L2_STATE__
L3STATE=__WG_L3_STATE__
L3=__WG_L3__
SSH_UNIT=__WG_SSH_UNIT__
SSH_PORT=__WG_SSH_PORT__
SSH_WHITELIST='__WG_SSH_WHITELIST__'
ETH=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
[ -n "$ETH" ] || ETH=eth0

has(){ command -v "$1" >/dev/null 2>&1; }

log(){ printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

# ---------- L1 接口层 ----------
# 注意：这里统一用 `grep ... >/dev/null` 而不是 `grep -q`。pipefail 下 -q 会提前退出，
# 上游吃到 SIGPIPE 被判失败，规则明明在也会误判成"坏了"，然后每 2 分钟重启一次接口。
fix=0
ip link show "$IF" >/dev/null 2>&1 || fix=1
ip -4 addr show "$IF" 2>/dev/null | grep "${SUBNET}\.1" >/dev/null || fix=1
iptables -C FORWARD -i "$IF" -j ACCEPT >/dev/null 2>&1 || fix=1
iptables -t nat -C POSTROUTING -s "${SUBNET}.0/24" -o "$ETH" -j MASQUERADE >/dev/null 2>&1 || fix=1
iptables -S FORWARD 2>/dev/null | grep '^-P FORWARD DROP' >/dev/null || fix=1
iptables -S INPUT 2>/dev/null | grep -- "--hashlimit-name wg-limit" >/dev/null || fix=1

if [ "$fix" -eq 1 ]; then
    log "L1 broken, repairing (eth=$ETH)"
    # 接口若不是 systemd 拉起的，restart 会因 "already exists" 失败，先降再起
    if ! systemctl restart "wg-quick@${IF}" 2>/dev/null; then
        wg-quick down "$IF" >/dev/null 2>&1 || ip link del "$IF" 2>/dev/null
        systemctl start "wg-quick@${IF}" 2>/dev/null || wg-quick up "$IF" 2>/dev/null
    fi
    sleep 2
    iptables -C FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT >/dev/null 2>&1 \
        || iptables -I FORWARD 1 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    iptables -C FORWARD -i "$IF" -j ACCEPT >/dev/null 2>&1 || iptables -A FORWARD -i "$IF" -j ACCEPT
    iptables -C FORWARD -o "$IF" -j ACCEPT >/dev/null 2>&1 || iptables -A FORWARD -o "$IF" -j ACCEPT
    iptables -t nat -C POSTROUTING -s "${SUBNET}.0/24" -o "$ETH" -j MASQUERADE >/dev/null 2>&1 \
        || iptables -t nat -A POSTROUTING -s "${SUBNET}.0/24" -o "$ETH" -j MASQUERADE
    iptables -S FORWARD 2>/dev/null | grep '^-P FORWARD DROP' >/dev/null || iptables -P FORWARD DROP
    if ! iptables -S INPUT 2>/dev/null | grep -- "--hashlimit-name wg-limit" >/dev/null; then
        iptables -A INPUT -p udp --dport "$(sed -n 's/^ListenPort[[:space:]]*=[[:space:]]*//p' "$CONF" 2>/dev/null | head -n1)" \
            -m hashlimit --hashlimit-above "${RATE}/sec" --hashlimit-burst "$((RATE * 2))" \
            --hashlimit-mode srcip --hashlimit-name wg-limit -j DROP 2>/dev/null
    fi
    command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1
    log "L1 repaired, state=$(systemctl is-active "wg-quick@${IF}")"
fi

# ---------- L2 会话层：流量判活（握手陈旧≠掉线）----------
# 关键纠正：latest-handshakes 反映密钥轮换（rekey），不是"有没有在传数据"。
# 一个活跃 peer 若未到 rekey 周期，握手可能几小时不更新——旧逻辑据此清 endpoint，
# 属于误伤。现在以 wg show transfer 的 rx/tx 计数器为准，只有"两个计数都不涨
# 且握手陈旧"才认定为停滞。拿不到 transfer 时退回握手判活（宁可保守）。
now=$(date +%s)
ip link show "$IF" >/dev/null 2>&1 || exit 0

# 退避：同一个 peer 清过 endpoint 后，按次数递增等待（5/10/15…分钟，上限 60 分钟），
# 避免一个长期离线的客户端让日志每 2 分钟长一条、并反复做无意义操作。
backoff(){ local s=$((300 * $1)); [ "$s" -gt 3600 ] && s=3600; echo "$s"; }

# peer -> "rx tx" 计数快照。用关联数组避免重复行让 awk 取到旧值。
declare -A XFER=()
while read -r pk rx tx rest; do
    [ -n "${pk:-}" ] || continue
    case "$rx" in ''|*[!0-9]*) continue ;; esac
    case "$tx" in ''|*[!0-9]*) continue ;; esac
    XFER["$pk"]="$rx $tx"
done < <(wg show "$IF" transfer 2>/dev/null)

# 上一轮状态：<pk> <rx> <tx> <attempt> <last>
declare -A PREV=()
while read -r pk rx tx att last rest; do
    [ -n "${pk:-}" ] || continue
    case "$att" in ''|*[!0-9]*) att=0 ;; esac
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    PREV["$pk"]="${rx:-0} ${tx:-0} $att $last"
done < <(cat "$L2STATE" 2>/dev/null)

stalled=0; total=0; acted=0
state_new=$(mktemp) || exit 0
while IFS=$'\t' read -r pk hs; do
    [ -n "${pk:-}" ] || continue
    total=$((total + 1))
    read -r crx ctx <<<"${XFER[$pk]:-0 0}"
    prev="${PREV[$pk]:-0 0 0 0}"
    read -r prx ptx att last <<<"$prev"
    [ "${hs:-0}" -gt 0 ] || continue
    age=$(( now - hs ))

    # 有流量增长就是活的：握手再陈旧也不动它，只把计数器写回、退避归零
    if { [ "${crx:-0}" -gt "${prx:-0}" ] || [ "${ctx:-0}" -gt "${ptx:-0}" ]; }; then
        printf '%s %s %s 0 0\n' "$pk" "$crx" "$ctx" >> "$state_new"
        continue
    fi
    # 握手新鲜也是活的（计数可能刚好没跨采样点）
    if [ "$age" -le "$STALL" ]; then
        printf '%s %s %s 0 0\n' "$pk" "$crx" "$ctx" >> "$state_new"
        continue
    fi

    stalled=$((stalled + 1))
    if [ "$last" -gt 0 ] && [ $(( now - last )) -lt "$(backoff $((att + 1)))" ]; then
        printf '%s %s %s %s %s\n' "$pk" "$crx" "$ctx" "$att" "$last" >> "$state_new"
        continue
    fi
    ep=$(wg show "$IF" endpoints 2>/dev/null | awk -v k="$pk" '$1==k{print $2}')
    log "L2 stalled peer ${pk:0:12}… age=${age}s rx=${crx} tx=${ctx} (unchanged) endpoint=${ep:-none} attempt=$((att + 1)) -> clearing endpoint"
    # 清空 endpoint，让内核下一次发包时重新学习源地址（家宽换 IP 后自愈）
    wg set "$IF" peer "$pk" endpoint 0.0.0.0:0 2>/dev/null || true
    printf '%s %s %s %s %s\n' "$pk" "$crx" "$ctx" "$((att + 1))" "$now" >> "$state_new"
    acted=$((acted + 1))
done < <(wg show "$IF" latest-handshakes 2>/dev/null)

[ -f "$state_new" ] && mv "$state_new" "$L2STATE" 2>/dev/null
[ "$acted" -gt 0 ] && log "L2 action: cleared $acted/$stalled stalled peer endpoint(s), handshake will retry"

# ---------- L3 SSH 控制面：只读观测，白名单误封才解封 ----------
# 边界：不改 sshd 配置、不改认证方式、不重启 sshd。唯一自动动作是 fail2ban 把
# 白名单 IP 误封时解封——这是修复误伤，不是"提升安全性"。
if [ "$L3" = "1" ]; then
    l3_sshd="none"; l3_listen=0; l3_cfg=0; l3_param_bad=0
    l3_f2b="none"; l3_banned=0; l3_wlban=0; l3_conn22=0

    if has systemctl; then
        systemctl is-active --quiet "$SSH_UNIT" 2>/dev/null && l3_sshd=active || l3_sshd=inactive
        systemctl is-active --quiet fail2ban 2>/dev/null && l3_f2b=active || l3_f2b=inactive
    fi
    if has ss; then
        l3_listen=$(ss -Hlnt 2>/dev/null | awk -v p=":$SSH_PORT" '$4 ~ p"$" {f=1} END{print f?1:0}')
        case "$l3_listen" in ''|*[!0-9]*) l3_listen=0 ;; esac
    fi
    if has sshd; then
        sshd -t >/dev/null 2>&1 && l3_cfg=1
        # 只观测、不修改：密码登录开着就记一笔，交给人决定
        sshd -T 2>/dev/null | grep -Ei '^passwordauthentication yes|^permitrootlogin yes' >/dev/null && l3_param_bad=1
    fi
    if has fail2ban-client && [ "$l3_f2b" = "active" ]; then
        # ignoreip 是白名单真相来源；额外白名单从环境变量补进来
        ignored=$(fail2ban-client get "$SSH_UNIT" ignoreip 2>/dev/null | tr '\n' ' ')
        banned_ips=$(fail2ban-client get "$SSH_UNIT" banned 2>/dev/null | tr '\n' ' ')
        for ip in $banned_ips; do
            l3_banned=$((l3_banned + 1))
            case "$ignored $SSH_WHITELIST" in
                *" $ip "*) fail2ban-client set "$SSH_UNIT" unbanip "$ip" >/dev/null 2>&1 && l3_wlban=$((l3_wlban + 1)) ;;
            esac
        done
    fi
    if has conntrack; then
        l3_conn22=$(conntrack -L -p tcp --dport "$SSH_PORT" 2>/dev/null | wc -l)
    fi

    l3_sig="sshd=$l3_sshd listen=$l3_listen cfg=$l3_cfg param_bad=$l3_param_bad f2b=$l3_f2b banned=$l3_banned wlban=$l3_wlban conntrack22=$l3_conn22"
    l3_prev=$(cat "$L3STATE" 2>/dev/null || true)
    if [ "$l3_sig" != "$l3_prev" ]; then
        log "L3 status $l3_sig"
        printf '%s\n' "$l3_sig" > "$L3STATE" 2>/dev/null || true
    fi
fi
exit 0
EOS
    # 把接口名/子网/阈值插值进去（heredoc 用引号防提前展开，这里做替换）
    # 用 | 做分隔符时，值里若含 | 或 & 会写坏脚本——这正是 0.3.2 遗留的小 bug。
    # 先转义反斜杠、&、分隔符 |，再做替换；单引号里的白名单也同样处理。
    esc_sed(){ printf '%s' "$1" | sed 's/[\\&|]/\\&/g'; }
    local _if _subnet _log _stall _l2s _l3s _l3 _unit _port _wl _rate _conf
    _if=$(esc_sed "$WG_IF"); _subnet=$(esc_sed "$WG_SUBNET"); _log=$(esc_sed "$WG_WATCHLOG")
    _stall=$(esc_sed "$WG_STALL_SEC"); _l2s=$(esc_sed "$WG_L2_STATE"); _l3s=$(esc_sed "$WG_L3_STATE")
    _l3=$(esc_sed "$WG_L3"); _unit=$(esc_sed "$WG_SSH_UNIT"); _port=$(esc_sed "$WG_SSH_PORT")
    _wl=$(esc_sed "$WG_SSH_WHITELIST"); _rate=$(esc_sed "$WG_RATE"); _conf=$(esc_sed "$WG_CONF")
    sed -i "s|__WG_IF__|${_if}|g; s|__WG_SUBNET__|${_subnet}|g; s|__WG_LOG__|${_log}|g; s|__WG_STALL__|${_stall}|g; s|__WG_L2_STATE__|${_l2s}|g; s|__WG_L3_STATE__|${_l3s}|g; s|__WG_L3__|${_l3}|g; s|__WG_SSH_UNIT__|${_unit}|g; s|__WG_SSH_PORT__|${_port}|g; s|__WG_SSH_WHITELIST__|${_wl}|g; s|__WG_RATE__|${_rate}|g; s|__WG_CONF__|${_conf}|g" "$WG_WATCHDOG"
    chmod 755 "$WG_WATCHDOG"

    cat > "${WG_SYSTEMD_DIR}/wg-watchdog.service" <<EOS
[Unit]
Description=WireGuard relay self-heal
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$WG_WATCHDOG
EOS

    cat > "${WG_SYSTEMD_DIR}/wg-watchdog.timer" <<'EOS'
[Unit]
Description=WireGuard self-heal every 2 minutes

[Timer]
OnBootSec=60
OnUnitActiveSec=120
AccuracySec=10

[Install]
WantedBy=timers.target
EOS

    # 日志无轮转的话，长期运行会缓慢膨胀
    mkdir -p "$WG_LOGROTATE_DIR"
    cat > "${WG_LOGROTATE_DIR}/wg-watchdog" <<EOS
$WG_WATCHLOG {
    weekly
    rotate 4
    missingok
    notifempty
    copytruncate
    compress
}
EOS

    systemctl daemon-reload 2>/dev/null || true
    systemctl enable wg-watchdog.timer >/dev/null 2>&1 || true
    systemctl start wg-watchdog.timer || warn "看门狗定时器启动失败"
    ok "看门狗已启用（L1 接口层 + L2 流量判活 + L3 SSH 观测，每 2 分钟，日志 $WG_WATCHLOG）"
}

ensure_packages(){
    local need=""
    has wg       || need="$need wireguard"
    has iptables || need="$need iptables"
    has qrencode || need="$need qrencode"
    need="${need# }"
    if [ -n "$need" ]; then
        info "安装依赖：$need"
        if has apt-get; then
            DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || warn "apt-get update 失败（EOL 发行版常见），继续尝试安装"
            # shellcheck disable=SC2086  # $need 是要拆成多个包名的，不能加引号
            DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $need >/dev/null 2>&1 || warn "apt-get install 失败"
        elif has yum || has dnf; then
            ensure_rhel_repo
            # RHEL 系的包名与 Debian 不同：wireguard-tools 才是用户态工具，
            # iptables-services 才有 iptables，qrencode 在 EPEL 里
            local rpm_need=""
            case "$need" in *wireguard*) rpm_need="$rpm_need wireguard-tools" ;; esac
            case "$need" in *iptables*)  rpm_need="$rpm_need iptables" ;; esac
            case "$need" in *qrencode*)  rpm_need="$rpm_need qrencode" ;; esac
            # shellcheck disable=SC2086  # $rpm_need 同上，按空格拆包名
            pkg_install $rpm_need || warn "yum install 失败"
        else
            die "无法自动安装：$need —— 请手动安装后重试"
        fi
    fi

    # 装完必须复核：静默失败正是 0.2 最严重的问题
    has wg || die "wireguard-tools 仍未安装。请检查软件源（EOL 发行版可能 404）后手动安装"
    has iptables || die "iptables 仍未安装。Debian/Ubuntu 最小镜像默认只有 nft，缺它无法配置转发/NAT"
    has qrencode || warn "qrencode 未安装，二维码功能不可用（不影响隧道）"
    ensure_kmod
}

pkg_install(){   # 统一的包安装入口：屏蔽交互、失败只 warn 不中断
    if has dnf; then
        dnf install -y "$@" >/dev/null 2>&1
    else
        yum install -y "$@" >/dev/null 2>&1
    fi
}

ensure_rhel_repo(){
    # RHEL/Rocky 8 的坑都在这里，按踩坑顺序：
    # 1) epel-release 只提供 wireguard-tools（用户态），内核模块得从 ELRepo 取
    # 2) ELRepo 的 mirrorlist 在国内常常超时，退回 baseurl
    # 3) GPG 密钥导入在非交互环境会静默挂起（yum 卡死、日志一片空）
    has dnf || has yum || return 0
    has rpm || return 0
    rpm -q epel-release >/dev/null 2>&1 || pkg_install epel-release || true
    [ -f /etc/yum.repos.d/elrepo.repo ] && return 0
    if has curl; then
        curl -fsSL --max-time 20 https://www.elrepo.org/elrepo-release-8.el8.elrepo.noarch.rpm \
            -o /tmp/elrepo-release.rpm 2>/dev/null \
            && rpm --import https://www.elrepo.org/RPM-GPG-KEY-elrepo.org 2>/dev/null \
            && rpm -Uvh --replacepkgs /tmp/elrepo-release.rpm >/dev/null 2>&1 \
            && rm -f /tmp/elrepo-release.rpm
    fi
    if [ -f /etc/yum.repos.d/elrepo.repo ]; then
        # mirrorlist 超时是 RHEL 8 实测里排第二的坑，能直连就别走镜像列表
        sed -i 's|^mirrorlist=|#mirrorlist=|' /etc/yum.repos.d/elrepo.repo 2>/dev/null || true
        grep -q '^baseurl=' /etc/yum.repos.d/elrepo.repo 2>/dev/null \
            || sed -i '/^#mirrorlist=/a baseurl=https://elrepo.org/linux/elrepo/el8/$basearch/' /etc/yum.repos.d/elrepo.repo 2>/dev/null || true
    fi
}

ensure_kmod(){
    # 内核没有 wireguard 模块时，wg-quick up 会报 "Unknown device type"。
    # RHEL 8 的内核基线锁在 4.18，永远不含 WireGuard（5.6 才进主线）——必须装 kmod。
    has modprobe || return 0
    modprobe wireguard 2>/dev/null && return 0
    if has dnf || has yum; then
        info "内核缺少 wireguard 模块，尝试从 ELRepo 安装 kmod-wireguard ..."
        pkg_install kmod-wireguard || true
        modprobe wireguard 2>/dev/null && {
            flush_kmod_persist
            return 0
        }
    fi
    # 到这里还失败：可能是宿主内核不支持，也可能是 kmod 版本与运行内核不匹配
    warn "wireguard 内核模块不可用（modprobe 失败）"
    warn "  RHEL 8 内核基线是 4.18，不含 WireGuard，需要 kmod-wireguard（ELRepo）"
    warn "  ELRepo 通常只为最新内核构建 kmod：若它连带装了新内核，需要重启才能生效"
    warn "  免重启替代：装 kernel-devel-\$(uname -r) gcc make 后用 wireguard-dkms 现场编译"
}

flush_kmod_persist(){
    # 模块能加载还不够，重启后得自动加载，否则 wg0 起不来（实测坑之一）
    local f="${WG_MODULES_DIR}/wireguard.conf"
    [ -f "$f" ] && grep -qx 'wireguard' "$f" && return 0
    mkdir -p "$(dirname "$f")" 2>/dev/null || return 0
    echo wireguard > "$f" 2>/dev/null || warn "无法写入 $f（重启后模块不会自动加载）"
}

# cmd_check 的副作用有两个：往 _CHECK_LINES / _CHECK_PEERS 里记结论，返回码表示健康度。
# 人类读的是上面打印的段落；机器读的是 check_json 打印的这两份记录。
_CHECK_LINES=()
_CHECK_PEERS=()
CHK_LINE(){ _CHECK_LINES+=("$1"$'\t'"$2"); }

check_json(){
    # 给 AI 和脚本用的结构化输出：字段名固定，不随中文文案变化
    local lv len first=1
    printf '{"version":"%s","build":"%s","host":"%s","kernel":"%s","time":"%s",' \
        "$WG_VERSION" "$WG_BUILD" "$(hostname 2>/dev/null)" "$(uname -r)" "$(date '+%F %T')"
    printf '"fail":%s,"warn":%s,' "${_JSON_FAIL:-0}" "${_JSON_WARN:-0}"
    printf '"checks":['
    for lv in "${_CHECK_LINES[@]}"; do
        [ -n "$lv" ] || continue
        len=${lv%%$'\t'*}; lv=${lv#*$'\t'}
        [ "$first" = "1" ] || printf ','
        first=0
        printf '{"level":"%s","message":"%s"}' "${len%% *}" "$(json_esc "${lv}")"
    done
    printf '],"peers":['
    # 注意：不能用 printf ... | while read 的管道写法——管道两端各在子 shell 里，
    # first 改了也不回传，逗号会全丢。这里直接遍历数组。
    local j=0
    for lv in "${_CHECK_PEERS[@]}"; do
        [ -n "$lv" ] || continue
        [ "$j" -gt 0 ] && printf ','
        j=$((j + 1))
        printf '{"key":"%s","state":"%s"}' "${lv%%$'\t'*}" "${lv#*$'\t'}"
    done
    printf ']}\n'
}

json_esc(){   # 只处理 JSON 必须转义的字符；体检文案里没有控制字符
    local s="$1"
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\t'/\\t}
    printf '%s' "$s"
}

cmd_check(){
    # 全链路体检：只读，不改任何东西。每一项都给出明确结论，不用自己看原始输出。
    local fail=0 war=0
    _CHECK_LINES=(); _CHECK_PEERS=(); _JSON_FAIL=0; _JSON_WARN=0
    echo "===== WireGuard 中继体检 ====="
    printf 'wg-relay %s (build %s)  主机 %s  内核 %s  %s\n\n' "$WG_VERSION" "$WG_BUILD" "$(hostname)" "$(uname -r)" "$(date '+%F %T')"

    # --- 1. 接口 ---
    if ip link show "$WG_IF" >/dev/null 2>&1; then
        local mtu
        mtu=$(cat "/sys/class/net/${WG_IF}/mtu" 2>/dev/null)
        if [ "$mtu" = "$WG_MTU" ]; then
            ok "接口 $WG_IF 在线，MTU $mtu"; CHK_LINE OK "接口 $WG_IF 在线，MTU $mtu"
        else
            warn "接口 $WG_IF 在线，但 MTU 是 ${mtu:-未知}（建议 $WG_MTU）"; war=$((war+1))
            CHK_LINE WARN "接口 $WG_IF 在线，但 MTU 是 ${mtu:-未知}（建议 $WG_MTU）"
        fi
    else
        echo "[FAIL] 接口 $WG_IF 不存在（运行 wg-relay repair 重建）"; fail=$((fail+1))
        CHK_LINE FAIL "接口 $WG_IF 不存在（运行 wg-relay repair 重建）"
    fi

    # --- 2. 防火墙 ---
    local eth port
    eth=$(default_iface); port=$(read_port)
    if ! has iptables; then
        echo "[FAIL] iptables 未安装，转发/NAT 无法配置（运行 repair 安装）"; fail=$((fail+1))
        CHK_LINE FAIL "iptables 未安装，转发/NAT 无法配置（运行 repair 安装）"
    else
        if iptables -t nat -C POSTROUTING -s "${WG_SUBNET}.0/24" -o "$eth" -j MASQUERADE >/dev/null 2>&1; then
            ok "NAT 伪装规则就位（$eth）"; CHK_LINE OK "NAT 伪装规则就位（$eth）"
        else
            echo "[FAIL] NAT 规则缺失，客户端无法出网（运行 repair）"; fail=$((fail+1))
            CHK_LINE FAIL "NAT 规则缺失，客户端无法出网（运行 repair）"
        fi
        if ipt_has FORWARD '^-P FORWARD DROP'; then
            ok "FORWARD 默认 DROP（防开放代理）"; CHK_LINE OK "FORWARD 默认 DROP（防开放代理）"
        else
            warn "FORWARD 策略不是 DROP，建议用 repair 收紧"; war=$((war+1))
            CHK_LINE WARN "FORWARD 策略不是 DROP，建议用 repair 收紧"
        fi
        # iptables -C 不识别 --hashlimit-name 匹配，改用规则文本判断
        if ipt_has INPUT "--dport $port .*--hashlimit-name wg-limit"; then
            if ipt_has INPUT "--hashlimit-above ${WG_RATE}/sec"; then
                ok "UDP $port 限速规则在位（${WG_RATE}/s）"; CHK_LINE OK "UDP $port 限速规则在位（${WG_RATE}/s）"
            else
                warn "UDP 限速值与 WG_RATE=$WG_RATE 不一致（运行 repair 重写）"; war=$((war+1))
                CHK_LINE WARN "UDP 限速值与 WG_RATE=$WG_RATE 不一致（运行 repair 重写）"
            fi
        else
            warn "UDP 限速规则缺失（运行 repair 补齐）"; war=$((war+1))
            CHK_LINE WARN "UDP 限速规则缺失（运行 repair 补齐）"
        fi
        # 看门狗 L1 补规则时用的是自己的 RATE，不是当前 WG_RATE：
        # 两者不同步时，此刻 iptables 正常，下次自愈却会把旧限速值补回来（12-19 实机反馈的"三处一致"）
        if [ -f "$WG_WATCHDOG" ]; then
            local wrate
            wrate=$(sed -n 's/^RATE=//p' "$WG_WATCHDOG" 2>/dev/null | head -n1 | tr -d "\"'")
            if [ -n "$wrate" ] && [ "$wrate" != "$WG_RATE" ]; then
                warn "看门狗限速 RATE=$wrate 与 WG_RATE=$WG_RATE 不一致（运行 repair 重新生成，避免 L1 补回旧值）"
                war=$((war+1))
                CHK_LINE WARN "看门狗限速 RATE=$wrate 与 WG_RATE=$WG_RATE 不一致（运行 repair）"
            fi
        fi
        # 重启后规则是否还在：只看运行态是不够的
        # Debian 系看 iptables-persistent 落盘；RHEL 系没有这个包，看开机恢复单元
        if [ -f "$WG_RULES" ] && grep -q -- '--hashlimit-name wg-limit' "$WG_RULES" 2>/dev/null; then
            # 三处一致的最后一处：落盘规则不仅要存在，限速数值也要跟 WG_RATE 一致
            if grep -q -- "--hashlimit-above ${WG_RATE}/sec" "$WG_RULES" 2>/dev/null; then
                ok "防火墙规则已持久化（$WG_RULES，限速 ${WG_RATE}/s）"
                CHK_LINE OK "防火墙规则已持久化（$WG_RULES，限速 ${WG_RATE}/s）"
            else
                warn "防火墙落盘规则限速值与 WG_RATE=$WG_RATE 不一致（运行 repair 重写）"; war=$((war+1))
                CHK_LINE WARN "防火墙落盘规则限速值与 WG_RATE=$WG_RATE 不一致（运行 repair）"
            fi
        elif [ -f "${WG_SYSTEMD_DIR}/wg-relay-boot.service" ]; then
            ok "防火墙规则由 wg-relay-boot.service 开机恢复（无落盘包亦可）"
            CHK_LINE OK "防火墙规则由 wg-relay-boot.service 开机恢复"
        else
            echo "[FAIL] 防火墙规则未持久化，重启后 FORWARD DROP 与限速会丢失（运行 repair）"; fail=$((fail+1))
            CHK_LINE FAIL "防火墙规则未持久化，重启后规则会丢失（运行 repair）"
        fi
        # rp_filter：严格模式会丢 WireGuard 回程包（单机最隐蔽的一类故障）
        local rp=""
        [ -r "$WG_PROC_RP_FILTER" ] && rp=$(cat "$WG_PROC_RP_FILTER")
        case "$rp" in
            '')   : ;;
            2)    ok "rp_filter=2（松散模式，适合非对称路由）"; CHK_LINE OK "rp_filter=2（松散模式）" ;;
            *)    echo "[FAIL] rp_filter=$rp（严格模式会丢 WireGuard 回程包，运行 repair 改为 2）"; fail=$((fail+1))
                  CHK_LINE FAIL "rp_filter=$rp（严格模式会丢回程包，运行 repair 改为 2）" ;;
        esac
    fi

    # --- 3. 服务 ---
    local st
    st=$(systemctl is-active "wg-quick@${WG_IF}" 2>/dev/null)
    if [ "$st" = "active" ]; then
        ok "wg-quick@${WG_IF} 运行中"; CHK_LINE OK "wg-quick@${WG_IF} 运行中"
    elif ip link show "$WG_IF" >/dev/null 2>&1; then
        warn "接口在线但 wg-quick@${WG_IF} 状态:$st —— 看门狗 L1 无法自愈（运行 repair）"; war=$((war+1))
        CHK_LINE WARN "接口在线但 wg-quick@${WG_IF} 未托管（看门狗无法自愈，运行 repair）"
    else
        echo "[FAIL] wg-quick@${WG_IF} 状态:$st（运行 wg-relay repair 交给 systemd 托管）"; fail=$((fail+1))
        CHK_LINE FAIL "wg-quick@${WG_IF} 状态:$st（运行 repair 交给 systemd 托管）"
    fi
    st=$(systemctl is-active wg-watchdog.timer 2>/dev/null)
    # shellcheck disable=SC2015  # ok 不会失败，C 不会误触发
    [ "$st" = "active" ] && { ok "看门狗定时器运行中"; CHK_LINE OK "看门狗定时器运行中"; } \
        || { warn "看门狗定时器未运行（运行 wg-relay watchdog）"; war=$((war+1))
             CHK_LINE WARN "看门狗定时器未运行（运行 wg-relay watchdog）"; }
    # 开机恢复：默认应处于 enabled；没装就是重启后规则会丢
    if [ "$WG_BOOT_UNIT" = "1" ]; then
        if [ -f "${WG_SYSTEMD_DIR}/wg-relay-boot.service" ]; then
            case "$(systemctl is-enabled wg-relay-boot.service 2>/dev/null)" in
                enabled) ok "开机恢复单元已启用（wg-relay-boot.service）"; CHK_LINE OK "开机恢复单元已启用" ;;
                *)       warn "wg-relay-boot.service 未 enable（重启后需手工 repair）"; war=$((war+1))
                         CHK_LINE WARN "wg-relay-boot.service 未 enable" ;;
            esac
        else
            warn "缺少 wg-relay-boot.service（运行 repair 生成）"; war=$((war+1))
            CHK_LINE WARN "缺少 wg-relay-boot.service（运行 repair 生成）"
        fi
    fi
    # firewalld：端口没放行 = 客户端一个包都进不来（FAIL）；reload 会清空脚本写的 iptables 规则（WARN）
    if firewalld_active; then
        if firewall-cmd --query-port="${port}/udp" >/dev/null 2>&1; then
            ok "firewalld 已放行 UDP ${port}"; CHK_LINE OK "firewalld 已放行 UDP ${port}"
        else
            echo "[FAIL] firewalld 未放行 UDP ${port} —— 客户端握手包进不来（运行 repair 自动放行）"; fail=$((fail+1))
            CHK_LINE FAIL "firewalld 未放行 UDP ${port}（运行 repair 自动放行）"
        fi
        warn "firewalld 在运行：执行 firewall-cmd --reload 会清空本脚本的 iptables 规则（NAT/FORWARD）"
        warn "  需要 reload 时紧跟一条 wg-relay repair；看门狗最长 2 分钟内也会自动补齐"
        war=$((war+1))
        CHK_LINE WARN "firewalld 在运行，reload 会清空 iptables 规则（reload 后紧跟 repair）"
    fi

    # --- 4. Peer 会话（重点）---
    local now total stalled alive never
    now=$(date +%s); total=0; stalled=0; alive=0; never=0
    local report=""
    # 与看门狗 L2 同判据：上一次的 rx/tx 从 state 读，本次从 transfer 读。
    # 计数在涨 = 活跃，哪怕握手很旧；只有"计数不动 + 握手陈旧"才算停滞。
    declare -A CHK_PREV=() CHK_CUR=()
    while read -r pk rx tx rest; do
        [ -n "${pk:-}" ] || continue
        CHK_CUR["$pk"]="$rx $tx"
    done < <(wg show "$WG_IF" transfer 2>/dev/null)
    while read -r pk rx tx att last rest; do
        [ -n "${pk:-}" ] || continue
        CHK_PREV["$pk"]="$rx $tx"
    done < <(cat "$WG_L2_STATE" 2>/dev/null)
    local flow=0
    while IFS=$'\t' read -r pk hs tr; do
        [ -n "${pk:-}" ] || continue
        total=$((total+1))
        local ep age txt mark crx ctx prx ptx moving
        ep=$(wg show "$WG_IF" endpoints 2>/dev/null | awk -v k="$pk" '$1==k{print $2}')
        if [ "${hs:-0}" -eq 0 ]; then
            never=$((never+1))
            _CHECK_PEERS+=("${pk:0:12}…"$'\t'"idle")
            report+="$(printf '  [IDLE] %s  %-22s 从未握手（配好但没用过）\n' "${pk:0:12}…" "${ep:-none}")"$'\n'
            continue
        fi
        age=$(( now - hs ))
        read -r crx ctx <<<"${CHK_CUR[$pk]:-0 0}"
        read -r prx ptx <<<"${CHK_PREV[$pk]:-0 0}"
        case "$crx" in ''|*[!0-9]*) crx=0 ;; esac
        case "$ctx" in ''|*[!0-9]*) ctx=0 ;; esac
        case "$prx" in ''|*[!0-9]*) prx=0 ;; esac
        case "$ptx" in ''|*[!0-9]*) ptx=0 ;; esac
        moving=0
        # 没有上一轮基线时不能拿 0 当基线——历史累计流量会被误当成"正在增长"
        if [ -n "${CHK_PREV[$pk]+x}" ] && { [ "$crx" -gt "$prx" ] || [ "$ctx" -gt "$ptx" ]; }; then
            moving=1
        fi
        # 阈值必须和看门狗一致，否则同一 peer 会有两个互相矛盾的结论
        if [ "$age" -le "$WG_STALL_SEC" ] || [ "$moving" -eq 1 ]; then
            alive=$((alive+1)); mark="[ OK ]"
            [ "$moving" -eq 1 ] && flow=$((flow+1))
            _CHECK_PEERS+=("${pk:0:12}…"$'\t'"active")
        else
            stalled=$((stalled+1)); mark="[WARN]"
            _CHECK_PEERS+=("${pk:0:12}…"$'\t'"stalled")
            war=$((war+1))
        fi
        if [ "$moving" -eq 1 ] && [ "$age" -gt "$WG_STALL_SEC" ]; then
            txt=$(printf '  %s %s  %-22s 握手 %s 秒前（陈旧但流量在涨，判为活跃）\n' "$mark" "${pk:0:12}…" "${ep:-none}" "$age")
        else
            txt=$(printf '  %s %s  %-22s 握手 %s 秒前\n' "$mark" "${pk:0:12}…" "${ep:-none}" "$age")
        fi
        report+="$txt"$'\n'
    done < <(wg show "$WG_IF" latest-handshakes 2>/dev/null | while read -r k t; do
                 tr=$(wg show "$WG_IF" transfer 2>/dev/null | awk -v kk="$k" '$1==kk{print $2"/"$3}')
                 printf '%s\t%s\t%s\n' "$k" "$t" "$tr"
             done)
    [ "$flow" -gt 0 ] && info "有 $flow 个 peer 握手时间陈旧但流量在增长，按活跃处理（0.3.5 起与看门狗同判据）"

    if [ "$total" -eq 0 ]; then
        warn "没有任何 peer 配置"; CHK_LINE WARN "没有任何 peer 配置"
    else
        ok "peer 共 $total 个：$alive 活跃 / $stalled 停滞 / $never 从未连接"
        printf '%s' "$report"
        if [ "$stalled" -gt 0 ]; then
            echo
            echo "  停滞的 peer 通常意味着："
            echo "    · 客户端换了公网 IP（家宽拨号/光猫重连最常见）"
            echo "    · 客户端离线或防火墙拦了 UDP $port"
            echo "  处理：在客户端重新连接；连接后若仍停滞，核对客户端 Endpoint 是否指向正确 IP。"
        fi
        # 地址用量：只增不退最怕的就是"删了一堆、地址一路涨到用完而没人知道"。
        # 这里报出来，顺带指出中间浪费了多少、能不能复用。
        local used_now holes_now hcount
        used_now=$(subnet_host_used)
        holes_now=$(subnet_holes)
        hcount=0
        [ -n "${holes_now// /}" ] && hcount=$(printf '%s\n' $holes_now | wc -l)
        if [ "$hcount" -gt 0 ]; then
            info "地址用量：上限 .254，当前最高 .${used_now}，中间有 ${hcount} 个空洞（${holes_now}）"
            info "  空洞不会被自动回收；要复用加 --reuse：wg-relay batch N <起> --reuse"
        else
            info "地址用量：上限 .254，当前最高 .${used_now}，无空洞"
        fi
    fi

    # --- 5. 客户端配置 ---
    local cpk nconf
    cpk=$(wg pubkey < "${WG_CONF_DIR}/cprivatekey" 2>/dev/null || true)
    # shellcheck disable=SC2010  # 固定目录、文件名无空格管道符
    nconf=$(ls "${WG_CONF_DIR}"/*.conf 2>/dev/null | grep -vc '/wg0\.conf$' || true)
    if [ -f "${WG_CONF_DIR}/client.conf" ]; then
        if [ -n "$cpk" ] && grep -q "PublicKey = $cpk" "$WG_CONF" 2>/dev/null; then
            ok "客户端配置有效（${WG_CONF_DIR}/client.conf）"; CHK_LINE OK "客户端配置有效"
        else
            warn "client.conf 存在，但服务端没有对应 peer —— 这份配置连不上（用 user add 新建客户端）"; war=$((war+1))
            CHK_LINE WARN "client.conf 存在但服务端没有对应 peer（用 user add 新建）"
        fi
    elif [ "${nconf:-0}" -gt 0 ]; then
        ok "客户端配置 ${nconf} 份（没有默认 client.conf，正常）"; CHK_LINE OK "客户端配置 ${nconf} 份"
    else
        warn "没有任何客户端配置，无法给客户端导入（运行 repair 或 user add <名字>）"; war=$((war+1))
        CHK_LINE WARN "没有任何客户端配置（运行 repair 或 user add <名字>）"
    fi

    # --- 6. 系统资源 ---
    local duse muse
    duse=$(df -P / | awk 'NR==2{gsub(/%/,"",$5); print $5}')
    muse=$(free -m | awk '/^Mem:/{print $3}')
    # shellcheck disable=SC2015  # ok 不会失败，C 不会误触发
    [ "${duse:-0}" -lt 80 ] && { ok "磁盘 ${duse}%，内存 ${muse}M"; CHK_LINE OK "磁盘 ${duse}%，内存 ${muse}M"; } \
        || { warn "磁盘 ${duse}%，偏高"; war=$((war+1)); CHK_LINE WARN "磁盘 ${duse}%，偏高"; }

    # --- 结论 ---
    _JSON_FAIL=$fail; _JSON_WARN=$war
    echo
    if [ "$fail" -gt 0 ]; then
        echo "结论：$fail 项故障、$war 项警告 —— 运行 wg-relay repair 修复"
        return 1
    elif [ "$war" -gt 0 ]; then
        echo "结论：$war 项警告，核心功能正常"
        return 0
    else
        echo "结论：全部正常"
        return 0
    fi
}

cmd_check_json(){
    # 人类看的段落照常打到 stderr，stdout 只留一份 JSON —— 这样 `wg-relay check --json | jq` 直接可用
    local rc
    cmd_check >&2
    rc=$?
    check_json
    return "$rc"
}

status(){
    echo "----- WireGuard relay -----"
    ip -4 addr show "$WG_IF" 2>/dev/null | grep inet || warn "$WG_IF 没有地址"
    wg show 2>/dev/null || true
    echo "----- firewall -----"
    iptables -t nat -S POSTROUTING 2>/dev/null | grep "$WG_SUBNET" || warn "NAT 规则缺失"
    iptables -S INPUT 2>/dev/null | grep -- '--hashlimit-name wg-limit' || warn "限速规则缺失"
    echo "----- persist -----"
    # shellcheck disable=SC2015  # echo 不会失败，C 不会误触发
    [ -f "$WG_RULES" ] && echo "$WG_RULES ($(wc -l < "$WG_RULES") 行)" || warn "规则未持久化"
    echo "----- services -----"
    systemctl is-active "wg-quick@${WG_IF}" 2>/dev/null || true
    systemctl is-active wg-watchdog.timer 2>/dev/null || true
    echo "----- files -----"
    # shellcheck disable=SC2012  # 给人看的原始列表，固定目录
    ls -ld "$WG_CONF_DIR"
    # shellcheck disable=SC2012  # 同上
    ls -l "$WG_CONF_DIR" | head -n 20
}

cmd_repair(){
    need_root
    ensure_packages
    ensure_sysctl
    if [ ! -f "$WG_CONF" ]; then warn "配置缺失，正在初始化"; init_server_conf; fi
    chmod 700 "$WG_CONF_DIR"
    chmod 600 "$WG_CONF" "${WG_CONF_DIR}"/*key "${WG_CONF_DIR}"/*.conf 2>/dev/null || true
    # 全新机器走 repair 也要拿到可导入的客户端配置，否则 add client 会撞重复 peer。
    # 但只有当默认客户端公钥确实是服务端的一个 peer 时才生成——否则生成的是连不上的死配置。
    if [ ! -f "${WG_CONF_DIR}/client.conf" ]; then
        local cpk
        cpk=$(wg pubkey < "${WG_CONF_DIR}/cprivatekey" 2>/dev/null || true)
        if [ -n "$cpk" ] && grep -q "PublicKey = $cpk" "$WG_CONF" 2>/dev/null; then
            write_client_conf client >/dev/null
            info "已生成 ${WG_CONF_DIR}/client.conf"
        else
            warn "默认客户端密钥不在 wg0.conf 的 peer 里（那个 peer 被删过），跳过生成 client.conf"
            warn "  要新客户端请用：wg-relay user add <名字>"
        fi
    fi
    ensure_running
    ensure_firewall
    persist_firewall
    install_boot_unit
    install_watchdog
    status
    ok "repair 完成"
}

cmd_install(){
    need_root
    warn "重新安装会生成新的服务端密钥和端口，所有客户端都要重新导入配置。"
    warn "只想换端口的话不要跑 install：改 wg0.conf 的 ListenPort 再 repair 即可。"
    confirm_yes "确认请输入 YES（或 y）: " || die "已取消"
    ensure_packages
    ensure_sysctl
    backup
    rm -f "$WG_PORT_FILE"
    init_server_conf
    write_client_conf client >/dev/null
    systemctl enable "wg-quick@${WG_IF}" >/dev/null 2>&1 || true
    # 必须先 stop：单元还是 active 时，start 是空操作，新配置不会生效
    systemctl stop "wg-quick@${WG_IF}" >/dev/null 2>&1 || true
    wg-quick down "$WG_IF" 2>/dev/null || true
    ip link del "$WG_IF" 2>/dev/null || true
    systemctl start "wg-quick@${WG_IF}" || wg-quick up "$WG_IF" || die "启动失败"
    ensure_firewall
    persist_firewall
    install_boot_unit
    install_watchdog
    ok "重装完成，无需重启机器"
    cmd_qr client
}

user_usage(){
    echo "用法：wg-relay user {add NAME | list | rm NAME | qr NAME}"
    echo "  用户名不区分大小写，统一按小写保存（Phone 与 phone 视为同一个用户）"
}

cmd_user_add(){
    need_root
    lock_config
    local raw="${1:-}" name
    [ -n "$raw" ] || { read -r -p "用户名: " raw; }
    [[ "$raw" =~ ^[A-Za-z0-9_-]+$ ]] || die "用户名只能用字母/数字/下划线/连字符"
    name=$(norm_user "$raw")
    [ "$name" != "wg0" ] || die "wg0 是服务端配置名，不能用作用户名"
    [ -f "$WG_CONF" ] || die "请先运行 repair"
    local exist
    if exist=$(resolve_user "$name"); then
        die "用户 $exist 已存在（用户名不区分大小写）"
    fi
    [ "$raw" = "$name" ] || info "用户名不区分大小写，已按小写保存：$name"
    local pub caddr lastn
    pub=$(write_client_conf "$name")
    # 同一公钥追加两次会让 wg syncconf 直接报错，先挡住
    if grep -q "PublicKey = $pub" "$WG_CONF" 2>/dev/null; then
        # 回滚必须连 .key 一起清：留下孤儿私钥既占空间又会误导下次 add
        rm -f "${WG_CONF_DIR}/${name}.conf" "${WG_CONF_DIR}/${name}.key"
        die "该公钥已在 wg0.conf 中（$name 与已有 peer 重复），已回滚"
    fi
    caddr=$(grep '^Address' "${WG_CONF_DIR}/${name}.conf" | awk '{print $3}')
    lastn=${caddr##*.}
    lastn=${lastn%%/*}
    printf '\n[Peer]\nPublicKey = %s\nAllowedIPs = %s.%s/32\n\n' "$pub" "$WG_SUBNET" "$lastn" >> "$WG_CONF"
    sync_conf
    ok "已添加用户 $name：${WG_CONF_DIR}/${name}.conf"
    cmd_qr "$name"
    unlock_config
}

cmd_user_rm(){
    need_root
    lock_config
    local raw="${1:-}" name
    [ -n "$raw" ] || { read -r -p "要删除的用户名: " raw; }
    [[ "$raw" =~ ^[A-Za-z0-9_-]+$ ]] || die "用户名不合法"
    name=$(resolve_user "$raw") || die "用户 $raw 不存在"
    local pub
    pub=$(grep '^PrivateKey' "${WG_CONF_DIR}/${name}.conf" | awk '{print $3}' | wg pubkey)
    awk -v k="$pub" 'BEGIN{RS="";ORS="\n\n"} index($0, "PublicKey = " k) == 0 {print}' "$WG_CONF" > "${WG_CONF}.new"
    mv "${WG_CONF}.new" "$WG_CONF"
    chmod 600 "$WG_CONF"
    rm -f "${WG_CONF_DIR}/${name}.conf" "${WG_CONF_DIR}/${name}.key"
    sync_conf
    ok "已删除用户 $name"
    unlock_config
}

cmd_user_list(){
    local f
    echo "已配置客户端："
    for f in "${WG_CONF_DIR}"/*.conf; do
        [ "$(basename "$f")" = "wg0.conf" ] && continue
        [ -f "$f" ] || continue
        printf '  %-20s %s\n' "$(basename "$f" .conf)" "$(grep '^Address' "$f" | awk '{print $3}')"
    done
    echo "当前在线 peer："
    wg show "$WG_IF" peers 2>/dev/null || true
}

cmd_qr(){
    need_root
    local raw="${1:-client}" name
    name=$(resolve_user "$raw") || die "找不到用户 $raw（${WG_CONF_DIR}/${raw}.conf）"
    local f="${WG_CONF_DIR}/${name}.conf"
    echo "----- ${name}.conf -----"
    cat "$f"
    if has qrencode; then
        echo "----- QR -----"
        qrencode -t UTF8 < "$f"
    else
        warn "未安装 qrencode，手机端请手动导入上面的配置"
    fi
}

cmd_uninstall(){
    need_root
    lock_config
    local purge=0 a
    for a in "$@"; do case "$(norm_user "$a")" in --purge|purge) purge=1 ;; esac; done
    [ -d "$WG_CONF_DIR" ] || [ -f "${WG_BIN_DIR}/wg-relay" ] || die "没有发现已安装的 wg-relay"
    case "$WG_CONF_DIR" in ""|/) die "WG_CONF_DIR 非法，拒绝卸载" ;; esac
    warn "卸载会停掉隧道，删除配置、密钥、防火墙规则；所有客户端都要重新导入。"
    confirm_yes "确认请输入 YES（或 y）: " || die "已取消"
    # 端口必须在删配置之前取：手工卸载清单常犯的错是先删 /etc/wireguard 再读端口，结果取空
    local port=""
    [ -f "$WG_CONF" ] && port=$(read_port)
    backup || true
    # 1) 停服务、删单元
    local u
    for u in wg-watchdog.timer wg-watchdog.service wg-relay-boot.service "wg-quick@${WG_IF}"; do
        systemctl disable --now "$u" >/dev/null 2>&1 || true
    done
    wg-quick down "$WG_IF" >/dev/null 2>&1 || true
    ip link del "$WG_IF" >/dev/null 2>&1 || true
    rm -f "${WG_SYSTEMD_DIR}/wg-relay-boot.service" "${WG_SYSTEMD_DIR}/wg-watchdog.service" "${WG_SYSTEMD_DIR}/wg-watchdog.timer" \
          "${WG_SYSTEMD_DIR}/multi-user.target.wants/wg-relay-boot.service" \
          "${WG_SYSTEMD_DIR}/multi-user.target.wants/wg-quick@${WG_IF}.service" \
          "${WG_SYSTEMD_DIR}/timers.target.wants/wg-watchdog.timer"
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl reset-failed >/dev/null 2>&1 || true
    # 2) 删脚本、配置与附属文件（备份已在上面生成）
    rm -f "${WG_BIN_DIR}/wg-relay" "$WG_WATCHDOG"
    rm -rf "$WG_CONF_DIR"
    rm -f "$WG_RULES" "${WG_PROFILE_DIR}/wg-relay.sh" "${WG_DNSMASQ_DIR}/wg-dns.conf" \
          "${WG_MODULES_DIR}/wireguard.conf" "${WG_LOGROTATE_DIR}/wg-watchdog" \
          "${WG_LOCK_FILE}" "${WG_L2_STATE}" "${WG_L3_STATE}"
    rm -f "${WG_SYSCTL_DIR}"/99-wireguard-*.conf "${WG_LOG_DIR}"/wg-watchdog*.log*
    # 3) 防火墙：只删本脚本加的规则，不清空整张表（别家的规则留着）
    if has iptables; then
        iptables -D FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || true
        iptables -D FORWARD -i "$WG_IF" -j ACCEPT 2>/dev/null || true
        iptables -D FORWARD -o "$WG_IF" -j ACCEPT 2>/dev/null || true
        iptables -t nat -D POSTROUTING -s "${WG_SUBNET}.0/24" -o "$(default_iface)" -j MASQUERADE 2>/dev/null || true
        iptables -P FORWARD ACCEPT 2>/dev/null || true
        local r
        local -a args
        while read -r r; do
            [ -n "$r" ] || continue
            read -r -a args <<< "$r"; args[0]="-D"
            iptables "${args[@]}" 2>/dev/null || true
        done < <(iptables -S INPUT 2>/dev/null | grep -- '--hashlimit-name wg-limit')
    fi
    # 4) firewalld 端口（端口已提前取好）
    if firewalld_active && [ -n "$port" ]; then
        firewall-cmd --permanent --remove-port="${port}/udp" >/dev/null 2>&1 || true
        firewall-cmd --remove-port="${port}/udp" >/dev/null 2>&1 || true
    fi
    # 5) 备份默认保留（含私钥，由用户自行处置）；--purge 才删
    if [ "$purge" = "1" ]; then
        rm -rf "$WG_BACKUPS"
        ok "卸载完成，备份也已删除"
    else
        ok "卸载完成；配置备份保留在 $WG_BACKUPS（含私钥，确认不要了可加 --purge 重跑或手动删除）"
    fi
    info "软件包未自动卸载：apt remove wireguard-tools qrencode 或 dnf remove wireguard-tools qrencode"
    info "若 dnsmasq 只为隧道 DNS 装的：systemctl disable --now dnsmasq"
    unlock_config
}

# ---------------------------------------------------------------- 批量生成
# 为什么单独写一套而不是 for 循环调 cmd_user_add：
#  1) write_client_conf 每次都从 wg0.conf 里取"最大地址 +1"，如果先写 100 份配置文件、
#     最后才统一追加 peer，这 100 份会全部抢到同一个 IP。所以地址必须自己递增。
#  2) cmd_user_add 每加一个都要 sync_conf + 打印二维码，100 个就是 100 次 syncconf，慢且无意义。
#     批量只在最后同步一次。
#  3) 中途失败必须能整体回滚，否则会留下"配置文件生成了但 peer 没进 wg0.conf"的孤儿。

subnet_host_used(){
    # 子网里已占用的最后一个主机位。同时看 wg0.conf 和残留的 .conf 文件——
    # 只看 wg0.conf 的话，孤儿配置里的地址会被当成空闲，追加时就会撞上。
    local last
    last=$(
        {
            grep -oE "${WG_SUBNET}\.[0-9]+/32" "$WG_CONF" 2>/dev/null | awk -F'[./]' '{print $4}'
            addr_config_files
        } | sort -n | tail -n1
    )
    echo "${last:-1}"
}

subnet_taken(){   # $1=主机位；0=已被占用
    grep -qE "${WG_SUBNET}\.${1}/32" "$WG_CONF" 2>/dev/null
}

addr_config_files(){   # 输出所有客户端配置里用到的 IP 尾数
    # 只看 wg0.conf 是不够的：.conf 文件可能残留（rm 失败、手工删 peer 行），
    # 那些地址一旦被复用，就会有两份配置指向同一个 IP。复用前必须以这些为准。
    local f
    for f in "${WG_CONF_DIR}"/*.conf; do
        [ -f "$f" ] || continue
        [ "$(basename "$f")" = "wg0.conf" ] && continue
        grep -E '^Address' "$f" 2>/dev/null | grep -oE "${WG_SUBNET}\.[0-9]+" | grep -oE '[0-9]+$'
    done | sort -n -u
}

host_taken_by_conf(){   # $1=主机位；0=有 .conf 文件占着它
    local f
    for f in "${WG_CONF_DIR}"/*.conf; do
        [ -f "$f" ] || continue
        [ "$(basename "$f")" = "wg0.conf" ] && continue
        grep -qE "^Address[[:space:]]*=[[:space:]]*${WG_SUBNET}\.${1}/" "$f" 2>/dev/null && return 0
    done
    return 1
}

subnet_holes(){   # 输出 .2~最大已用 之间没被占用的主机位，空格分隔
    # 只关心"中间的空洞"，尾部之后的不算——那是正常的可用空间。
    # 同时排除 .conf 文件里还挂着的地址，避免复用后地址重叠。
    local used a out="" taken
    used=$(subnet_host_used)
    [ "$used" -lt 3 ] && { echo ""; return 0; }
    taken=" $(addr_config_files | tr '\n' ' ') "
    for a in $(seq 2 "$used"); do
        case "$taken" in *" $a "*) continue ;; esac
        subnet_taken "$a" || out="$out $a"
    done
    echo "${out# }"
}

write_batch_conf(){   # $1=名字 $2=IP 尾数；配置写到 stdout，密钥落盘（rm 时要靠它反推公钥）
    local name="$1" ip="$2" priv pub s2 srv port
    local keyfile="${WG_CONF_DIR}/${name}.key"
    if [ -s "$keyfile" ]; then
        priv=$(cat "$keyfile")
    else
        priv=$(wg genkey)
        printf '%s\n' "$priv" > "$keyfile" || return 1
        chmod 600 "$keyfile"
    fi
    pub=$(printf '%s' "$priv" | wg pubkey)
    s2=$(cat "${WG_CONF_DIR}/spublickey")
    port=$(read_port)
    srv="${WG_SERVER_IP:-}"
    [ -n "$srv" ] || srv=$(server_ip)
    [ -n "$srv" ] || srv="SERVER_IP_UNKNOWN"
    cat <<EOF
[Interface]
PrivateKey = $priv
Address = ${WG_SUBNET}.${ip}/24
DNS = $WG_DNS
MTU = $WG_MTU

[Peer]
PublicKey = $s2
Endpoint = ${srv}:${port}
AllowedIPs = ${WG_ALLOWED_IPS}
$(keepalive_line)
EOF
}

batch_readme(){   # $1=目录 $2=起始号 $3=个数 $4=端口 $5=服务器IP $6=子网起始IP尾数
    local dir="$1" start="$2" n="$3" port="$4" srv="$5" firstip="$6" i lastip
    lastip=$((firstip + n - 1))
    cat > "${dir}/README.txt" <<EOR
AI-Wireguard 批量客户端配置
================================

共 $n 份配置：client${start}.conf ~ client$((start + n - 1)).conf
每份都已经在服务端注册为独立 peer，导入即用，互相之间不共享密钥。

怎么用
------
手机：WireGuard 官方 App → 右下角 + → 扫描二维码（在服务器上跑 wg-relay qr client100）
     或 "从文件导入" → 选对应的 .conf 文件
电脑：WireGuard 官方客户端 → 导入隧道 → 选 .conf 文件
命令行：wg-quick up ./client100.conf（需要 root）

重要
----
1. 每个文件对应一台设备，不要多人共用同一个。共用会出现两台设备抢同一份
   endpoint，双方都时断时续，而且服务端只能看到一个 peer 在线。
2. 这个 zip 里含全部私钥。发出去之后立刻删除，别留在聊天记录、网盘或邮箱里。
3. 某台设备丢失 → 在服务器上 wg-relay user rm client1xx，其余设备不受影响。

参数（导入后一般不用改）
------------------------
服务器：${srv}:${port}
网段：  ${WG_SUBNET}.0/24，本次分配 ${WG_SUBNET}.${firstip} ~ ${WG_SUBNET}.${lastip}
DNS：   ${WG_DNS}
MTU：   ${WG_MTU}
Keepalive：25 秒（家宽 NAT 后面靠它保活）

用第三方客户端（mihomo / sing-box / Clash）
--------------------------------------------
它们的 wireguard 出站不会继承 PersistentKeepalive，必须自己补一行
  persistent-keepalive: 25
否则症状是"三次请求只成功一次"，而服务端看一切正常。
另外把 MTU 降到 1280，并把服务器 IP 排除出隧道，否则会自锁。

排障
----
连不上先看服务端 wg-relay check 的结论，别只看 wg show 的握手时间。
EOR
}

cmd_batch(){
    need_root
    lock_config
    # 先摘出 --reuse 标志，剩下的按位置解析，这样 `batch --reuse 10 300` 和
    # `batch 10 300 --reuse` 都能用
    local reuse=0 pos=()
    local a
    for a in "$@"; do
        case "$(norm_user "$a")" in
            --reuse|reuse) reuse=1 ;;
            *) pos+=("$a") ;;
        esac
    done
    local count="${pos[0]:-100}" start="${pos[1]:-100}" name_prefix="${pos[2]:-client}"
    case "$count" in ''|*[!0-9]*) die "个数必须是数字：wg-relay batch [个数] [起始编号]" ;; esac
    case "$start" in ''|*[!0-9]*) die "起始编号必须是数字" ;; esac
    # 前缀同样不区分大小写，且必须校验字符集（否则可以拼出 ../ 之类的路径）
    name_prefix=$(norm_user "$name_prefix")
    [[ "$name_prefix" =~ ^[A-Za-z0-9_-]+$ ]] || die "前缀只能用字母/数字/下划线/连字符"
    [ "$count" -ge 1 ] || die "个数至少为 1"
    [ "$count" -le 200 ] || die "单次最多 200 个（再多请分批，避免一个 zip 里全是私钥）"
    [ -f "$WG_CONF" ] || die "请先运行 wg-relay repair"
    has zip || die "需要 zip 命令打包：apt-get install -y zip / dnf install -y zip"
    has wg  || die "需要 wg 命令生成密钥"

    # 先查重名，再算地址：反过来的话，重名失败时用户已经看到"地址分配 .6~.8"，
    # 会误以为地址被预定了。查重在前面，失败就只报重名，不释放任何误导信息。
    local i name conflicts=""
    for ((i = 0; i < count; i++)); do
        name="${name_prefix}$((start + i))"
        if resolve_user "$name" >/dev/null || grep -q "^#name=${name}$" "$WG_CONF" 2>/dev/null; then
            conflicts="$conflicts $name"
        fi
    done
    [ -z "$conflicts" ] || die "这些客户端已存在，先删掉或换起始编号：$conflicts"

    # 地址预算：/24 里 .0 网络、.1 服务端、.255 广播不可用，能分出去的是 .2~.254
    local used first_ip last_ip room holes
    used=$(subnet_host_used)
    holes=$(subnet_holes)
    first_ip=$((used + 1))
    last_ip=$((first_ip + count - 1))

    # --reuse：优先填中间的空洞，省地址；默认不复用——地址单调递增，
    # 历史日志里同一个 IP 就不会代表两个人。整段连续空洞放不下就一直追加。
    if [ "$reuse" = "1" ] && [ -n "$holes" ]; then
        local seg_start="" seg_len=0 h prev=""
        for h in $holes; do
            if [ -n "$prev" ] && [ "$h" -eq "$((prev + 1))" ]; then
                seg_len=$((seg_len + 1))
            else
                seg_start="$h"; seg_len=1
            fi
            if [ "$seg_len" -ge "$count" ]; then
                first_ip="$seg_start"
                last_ip=$((seg_start + count - 1))
                break
            fi
            prev="$h"
        done
        if [ "$first_ip" -lt "$used" ]; then
            # 硬校验：复用段的每个地址都必须真的空着。holes 是连续的，理论上不会跨过
            # 已占用区，但这里再查一遍——地址重叠是最难查的一类故障。
            local a bad=0
            for a in $(seq "$first_ip" "$last_ip"); do
                if subnet_taken "$a" || host_taken_by_conf "$a"; then
                    bad=1; break
                fi
            done
            if [ "$bad" = "1" ]; then
                first_ip=$((used + 1))
                last_ip=$((first_ip + count - 1))
                warn "复用段与已占用地址冲突，退回追加分配"
            else
                info "复用空洞：从 ${WG_SUBNET}.${first_ip} 开始（不回落到追加）"
            fi
        else
            warn "空洞不够 $count 个连续，退回追加分配"
        fi
    fi
    if [ "$first_ip" -lt 2 ]; then first_ip=2; fi
    if [ "$last_ip" -gt 254 ]; then
        room=$((254 - used))
        die "子网 ${WG_SUBNET}.0/24 只剩 $room 个可用地址，放不下 $count 个${holes:+（中间另有空洞，可加 --reuse）}。先删掉不用的客户端，或换更大的子网"
    fi
    [ -z "${holes// /}" ] || info "地址段中间有空洞（$holes），默认不复用；要复用请加 --reuse"

    info "准备生成 $count 份配置：${name_prefix}${start} ~ ${name_prefix}$((start + count - 1))"
    info "地址分配：${WG_SUBNET}.${first_ip} ~ ${WG_SUBNET}.${last_ip}"

    local work out bak outdir
    work=$(mktemp -d) || die "无法创建临时目录"
    # 输出位置：优先当前目录（用户在哪跑就放哪），不可写则退到 /root。
    # 绝不能写到 /usr/local/ —— 那是可执行文件目录，往里塞一个满是私钥的 zip 不合适。
    outdir="${WG_BATCH_OUT:-$PWD}"
    [ -w "$outdir" ] || outdir="/root"
    [ -d "$outdir" ] || outdir="/tmp"
    out="${outdir}/wg-batch-${name_prefix}${start}-$((start + count - 1))-$(date +%Y%m%d-%H%M%S).zip"
    : > "${work}/.peers"

    # wg0.conf 先整体备份：中途失败要能一键退回
    bak="${WG_CONF}.batch-bak-$(date +%Y%m%d-%H%M%S)"
    cp -a "$WG_CONF" "$bak" || { rm -rf "$work"; die "无法备份 $WG_CONF"; }

    local pub_pair priv pub ip_tail n=0
    for ((i = 0; i < count; i++)); do
        name="${name_prefix}$((start + i))"
        ip_tail=$((first_ip + i))
        # 生成到临时目录，先不碰 wg0.conf；成功后再留一份到 WG_CONF_DIR。
        # 服务器上留副本不是为了再发一次，而是为了让"这个名字占着哪个 IP"可追踪：
        # 否则删掉 peer 后那个地址就成了谁也看不见的空洞，--reuse 也会把它当空闲。
        if ! write_batch_conf "$name" "$ip_tail" > "${work}/${name}.conf" 2>"${work}/.err"; then
            warn "生成 $name 失败：$(cat "${work}/.err" 2>/dev/null)"
            break
        fi
        priv=$(sed -n 's/^PrivateKey = //p' "${work}/${name}.conf" | head -n1)
        pub=$(printf '%s' "$priv" | wg pubkey)
        chmod 600 "${work}/${name}.conf"
        cp "${work}/${name}.conf" "${WG_CONF_DIR}/${name}.conf" 2>/dev/null || true
        chmod 600 "${WG_CONF_DIR}/${name}.conf" 2>/dev/null || true
        printf '\n[Peer]\n#name=%s\nPublicKey = %s\nAllowedIPs = %s.%s/32\n' \
            "$name" "$pub" "$WG_SUBNET" "$ip_tail" >> "${work}/.peers"
        n=$((n + 1))
    done

    if [ "$n" -ne "$count" ]; then
        warn "只生成了 $n/$count 份，整体回滚，未改动任何东西"
        batch_drop_confs "$name_prefix" "$start" "$count"
        rm -rf "$work"
        die "批量生成失败"
    fi

    # 全部生成成功才合并进 wg0.conf，然后一次性同步到内核
    cat "${work}/.peers" >> "$WG_CONF"
    if ! sync_conf; then
        warn "syncconf 失败，回滚 wg0.conf 到批量前的状态"
        cp -a "$bak" "$WG_CONF"
        sync_conf >/dev/null 2>&1 || warn "回滚后 syncconf 仍失败，请手工检查"
        rm -rf "$work"
        die "批量生成已回滚"
    fi

    batch_readme "$work" "$start" "$count" "$(read_port)" "${WG_SERVER_IP:-$(server_ip)}" "$first_ip"

    # 打包失败必须回滚：否则 wg0.conf 里留着一批"已注册但客户端拿不到配置"的孤儿 peer，
    # 用户下次再试会撞重名，而且这些地址已经被永久占掉。
    if ! batch_pack "$work" "$out"; then
        warn "打包失败，回滚 wg0.conf（不留下拿不到配置的孤儿 peer）"
        cp -a "$bak" "$WG_CONF"
        sync_conf >/dev/null 2>&1 || warn "回滚后 syncconf 失败，请手工检查"
        batch_drop_confs "$name_prefix" "$start" "$count"
        rm -rf "$work"
        die "批量生成已回滚，未做任何改动"
    fi
    rm -rf "$work"
    chmod 600 "$out" 2>/dev/null || true

    ok "已生成 $n 份配置并注册到服务端，打包：$out"
    info "服务端已生效，客户端导入即可用；zip 内含全部私钥，发出后请删除"
    info "删除某个客户端：wg-relay user rm ${name_prefix}${start}（不动其余设备）"
    info "批量前的配置备份：$bak"
    unlock_config
}

batch_drop_confs(){   # $1=前缀 $2=起始 $3=个数：清掉这批可能已落盘的 .conf/.key
    # 回滚时必须连 .conf/.key 一起清：留着的话地址会被当成已占用，
    # 用户重试 batch 会撞重名，也占着地址不放。
    local i name
    for ((i = 0; i < $3; i++)); do
        name="$1$(( $2 + i ))"
        rm -f "${WG_CONF_DIR}/${name}.conf" "${WG_CONF_DIR}/${name}.key" 2>/dev/null || true
    done
}

batch_pack(){   # $1=临时目录 $2=输出 zip
    local work="$1" out="$2" dir i
    dir=$(cd "$(dirname "$out")" 2>/dev/null && pwd) || return 1
    out="${dir}/$(basename "$out")"
    # 只打这几样：*.conf + README.txt。
    # 不能用 `zip -r .`——那会把 .peers（内部 peer 列表）和 .err 一起塞进去，
    # 发给客户的东西里不该有脚本的内部中间文件。
    local files=("${work}/README.txt")
    for i in "${work}"/*.conf; do
        [ -f "$i" ] && files+=("$i")
    done
    ( cd "$work" && zip -q -j "$out" "${files[@]}" ) || return 1
    [ -s "$out" ] || return 1
}

cmd_help(){
    cat <<EOS
wg-relay (AI-Wireguard) $WG_VERSION build $WG_BUILD — WireGuard 中继标准包（单文件，幂等）

用法: wg-relay <命令> [参数]
      命令、子命令、开关与确认词均不区分大小写；确认提示输入 y 或 yes 即同意（n / 回车取消）

  check            完整体检，只读，排障第一步
  check --json     同上，但 stdout 输出机器可读的 JSON（给人看的文字走 stderr）
  repair           检查并修复，幂等，不动密钥和端口
  install          重装，会换密钥和端口（需输入 YES 或 y）
  uninstall        卸载（需输入 YES 或 y；默认保留配置备份，--purge 一并删除）
  upgrade          检查更新；有更新先诊断环境，健康才升级，否则不动（交互确认支持 y/yes/n/no，不区分大小写）
  upgrade --check  只检查不升级（退出码 10 = 有可用更新）
  upgrade --yes    非交互升级（给定时任务用；诊断不过仍然拒绝）
  user add NAME    添加用户，打印配置与二维码
  user list        列出客户端与在线 peer
  user rm NAME     删除用户
  user qr NAME     显示指定用户二维码
  batch [N] [起]    批量生成 N 份（默认 100），从 client<起> 编号（默认 100），
                   注册进服务端并打包成 zip（含 README.txt）；起=100 时得到 client100~client199
                   地址默认只追加不复用（同一个 IP 永远对应同一个人）；要填中间的空洞加 --reuse
  status           原始状态（wg show + iptables + 持久化）
  watchdog         重装/重启看门狗
  version          显示版本
  help             本帮助
  menu             交互菜单（不带参数时的默认）

用户管理（用户名不区分大小写，统一按小写保存；add / list / rm / qr 仍可用，是旧别名）:
  wg-relay user add phone     添加用户
  wg-relay user list          列出用户
  wg-relay user rm phone      删除用户
  wg-relay user qr phone      显示二维码

环境变量（都可选）:
  WG_SERVER_IP=<ip>          指定服务器公网 IP（自动检测失败时用）
  WG_STALL_SEC=180           握手停滞阈值（秒），check 与看门狗共用
  WG_RATE=1000               UDP 限速（包/秒/单 IP）；放宽须跑 repair 同步看门狗与落盘规则
  WG_DNS="1.1.1.1, 8.8.8.8"  客户端 DNS
  WG_ALLOWED_IPS="0.0.0.0/0" 客户端 AllowedIPs；无 IPv6 出口时勿加 ::/0（会黑洞拖慢）
  WG_MTU=1420                隧道 MTU
  WG_SUBNET=10.9.0           内网前缀（改成 10.77.0 之类也安全）
  WG_IF=wg0                  接口名
  WG_RP_FILTER=2             反向路径校验：2=松散（VPN 中继正解），1=严格会丢回程包
  WG_BOOT_UNIT=1             生成开机恢复单元 wg-relay-boot.service（RHEL 系必需，Debian 也无害）
  WG_UPDATE_URL=<url>        自升级检查地址（默认指向 GitHub 仓库）
  WG_UPDATE_SHA256=<hex>     设置后强制校验下载脚本的 sha256；建议配合固定 commit 的 URL 使用
  WG_L3=1                    看门狗 L3 SSH 控制面只读观测（默认开；设 0 关闭）
  WG_SSH_UNIT=sshd           sshd 的 systemd 单元名（Debian 系可能是 ssh）
  WG_SSH_PORT=22             SSH 端口，L3 用它判断监听与统计连接
  WG_SSH_WHITELIST="<ip...>" 额外白名单（空格分隔），被 fail2ban 误封时自动解封
  WG_KEEPALIVE=25            客户端 PersistentKeepalive 秒数；设 0 不写该字段
  WG_LOCK=1                  add/batch/rm 并发锁（有 flock 才启用）

典型用法:
  wg-relay check            先只读体检
  wg-relay repair           再修复
  wg-relay upgrade          看看有没有新版，有就先诊断再升
  wg-relay user add phone
  wg-relay batch              批量 100 份：client100 ~ client199，打包成 zip
  wg-relay batch 30 200       批量 30 份：client200 ~ client229
  wg-relay batch 10 300 --reuse  空闲地址不够时，复用中间的地址空洞
EOS
}

# ---------------------------------------------------------------- 自升级
# 设计原则：诊断不过就一行代码都不改。宁可停在旧版，也不要升到一半。
ver_gt(){   # $1 > $2 ？
    [ "$1" = "$2" ] && return 1
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]
}

remote_fetch(){   # $1 = 输出文件；成功 0
    has curl || { warn "没有 curl，无法检查更新（可手工传脚本升级）"; return 1; }
    curl -fsSL --max-time 20 "$WG_UPDATE_URL" -o "$1" 2>/dev/null || return 1
    [ -s "$1" ]
}

remote_version(){ grep -m1 '^WG_VERSION=' "$1" 2>/dev/null | cut -d'"' -f2; }
remote_build(){ grep -m1 '^WG_BUILD=' "$1" 2>/dev/null | cut -d'"' -f2; }

# 供应链：默认从 main 拉脚本并以 root 执行，无签名/固定校验。设了 WG_UPDATE_SHA256
# 就强制校验下载内容；没设也不阻断，但会在升级时提示固定 commit。
verify_remote_sha256(){   # $1=下载文件；0=通过或未设置，非 0=不匹配/算不了
    [ -n "$WG_UPDATE_SHA256" ] || return 0
    local got want
    want=$(printf '%s' "$WG_UPDATE_SHA256" | tr 'A-F' 'a-f')
    if has sha256sum; then
        got=$(sha256sum "$1" 2>/dev/null | awk '{print $1}')
    elif has shasum; then
        got=$(shasum -a 256 "$1" 2>/dev/null | awk '{print $1}')
    fi
    if [ -z "$got" ]; then
        warn "诊断：无法计算下载脚本的 sha256（缺少 sha256sum/shasum），拒绝升级"
        return 1
    fi
    if [ "$got" != "$want" ]; then
        warn "诊断：下载脚本 sha256 不匹配（期望 $want，实际 $got）"
        return 1
    fi
    ok "下载脚本 sha256 校验通过"
    return 0
}

preflight_upgrade(){   # $1 = 新脚本；0 = 可以升，非 0 = 拒绝
    local new="$1" f=0 avail
    has systemctl || { warn "诊断：没有 systemd，无法安全重启服务"; f=1; }
    has iptables  || { warn "诊断：iptables 缺失，先跑 repair 装好再升级"; f=1; }
    avail=$(df -P / 2>/dev/null | awk 'NR==2{print $4}')
    if [ "${avail:-0}" -lt 65536 ]; then warn "诊断：磁盘可用不足 64MB"; f=1; fi

    # 先看下载的东西像不像话，再动系统
    bash -n "$new" 2>/dev/null || { warn "诊断：下载的脚本语法不通过"; f=1; }
    grep -q '^WG_VERSION=' "$new" 2>/dev/null || { warn "诊断：下载的内容不像 wg_relay.sh"; f=1; }
    if [ "$(wc -c < "$new" 2>/dev/null || echo 0)" -lt 8000 ]; then warn "诊断：下载体积异常"; f=1; fi

    # 最后看当前环境健不健康：有 FAIL 就不升，避免在坏环境上叠一层新变量
    if ! cmd_check >/dev/null 2>&1; then
        warn "诊断：当前体检有 FAIL 项，先把问题修掉再升级（跑 wg-relay check 看详情）"
        f=1
    fi
    return "$f"
}

cmd_upgrade(){
    need_root
    local mode="${1:-ask}" tmp cur new curbuild newbuild target bak
    target="${WG_BIN_DIR}/wg-relay"
    info "检查更新：$WG_UPDATE_URL（本地 $WG_VERSION build $WG_BUILD）"
    tmp=$(mktemp) || die "无法创建临时文件"
    if ! remote_fetch "$tmp"; then
        rm -f "$tmp"
        warn "取不到远端脚本（国内服务器连不上 GitHub 很常见）"
        warn "手工升级：按 README「部署」方式二把新脚本传到 $target，再跑 repair"
        return 1
    fi
    # 供应链：设了摘要就先校验；从 main 拉且没设摘要时只提示，不阻断旧用法
    if ! verify_remote_sha256 "$tmp"; then
        rm -f "$tmp"
        die "远端脚本校验失败，未做任何改动"
    fi
    case "$WG_UPDATE_URL" in
        */main/*)
            [ -n "$WG_UPDATE_SHA256" ] || warn "提示：正在从 main 分支拉取脚本并以 root 执行；建议把 WG_UPDATE_URL 固定到某个 commit，并设置 WG_UPDATE_SHA256"
            ;;
    esac
    cur="$WG_VERSION"; new=$(remote_version "$tmp")
    curbuild="$WG_BUILD"; newbuild=$(remote_build "$tmp")
    if [ -z "$new" ]; then rm -f "$tmp"; die "远端脚本里读不到版本号，拒绝升级"; fi

    if [ "$new" = "$cur" ]; then
        # 版本号相同不代表文件相同：同一个版本可能修过多次，用构建标识区分
        if [ -z "$newbuild" ] || [ "$newbuild" = "$curbuild" ]; then
            rm -f "$tmp"
            ok "已是最新版本 $cur build $curbuild，未做任何改动"
            return 0
        fi
        if ! ver_gt "$newbuild" "$curbuild"; then
            rm -f "$tmp"
            warn "同版本但本地构建更新（本地 $curbuild / 仓库 $newbuild），不降级"
            return 0
        fi
        info "同版本新构建：$cur build $curbuild → build $newbuild"
    else
        if ! ver_gt "$new" "$cur"; then
            rm -f "$tmp"
            warn "本地 $cur 比仓库 $new 新（可能正在开发），不升级"
            return 0
        fi
        info "发现新版本：$cur build $curbuild → $new build ${newbuild:-未知}"
    fi

    if [ "$mode" = "check" ]; then rm -f "$tmp"; return 10; fi
    if [ "$mode" != "yes" ]; then
        confirm_yes "升级到 $new？(YES/y) " || { rm -f "$tmp"; die "已取消"; }
    fi

    info "升级前诊断环境（不改任何东西）..."
    if ! preflight_upgrade "$tmp"; then
        rm -f "$tmp"
        die "检测到 $new，但当前环境不适合升级，未做任何改动。修好上面的问题后再跑 wg-relay upgrade"
    fi
    ok "诊断通过"

    bak="${target}.bak-${cur}-${curbuild}"
    # shellcheck disable=SC2015  # 文件不存在时跳过备份是预期行为
    [ -f "$target" ] && cp -a "$target" "$bak" 2>/dev/null || true
    cp "$tmp" "${target}.new" || { rm -f "$tmp"; die "写入 ${target}.new 失败"; }
    chmod 755 "${target}.new"
    mv "${target}.new" "$target" || { rm -f "$tmp"; die "替换 $target 失败"; }
    rm -f "$tmp"
    ok "已更新到 $new build ${newbuild:-未知}（旧版备份：${bak}）"

    if ! "$target" repair; then
        warn "新版 repair 失败，回滚到 $cur build $curbuild"
        if [ -f "$bak" ]; then
            cp -a "$bak" "$target"
            "$target" repair >/dev/null 2>&1 || warn "回滚后 repair 仍失败，请手工检查"
        else
            warn "没有旧版备份（升级前 $target 不存在），请手工恢复"
        fi
        die "升级失败，已回滚"
    fi
    ok "升级完成：$cur build $curbuild → $new build ${newbuild:-未知}"
}

menu_users(){
    while true; do
        echo
        echo "----- 用户管理 -----"
        echo " 1) 添加用户"
        echo " 2) 列出用户"
        echo " 3) 删除用户"
        echo " 4) 显示用户二维码"
        echo " 0) 返回主菜单"
        read -r -p "请选择: " n
        case "$n" in
            1) read -r -p "用户名: " u; cmd_user_add "$u" ;;
            2) cmd_user_list ;;
            3) read -r -p "用户名: " u; cmd_user_rm "$u" ;;
            4) read -r -p "用户名 [client]: " u; cmd_qr "${u:-client}" ;;
            0) return 0 ;;
            *) echo "无效选择" ;;
        esac
    done
}

cmd_menu(){
    while true; do
        echo
        echo "===== WireGuard 中继管理 ====="
        echo " 1) 检查并修复（安全，可反复运行）"
        echo " 2) 重新安装（危险，会换密钥和端口）"
        echo " 3) 用户管理（添加 / 列出 / 删除 / 二维码）"
        echo " 4) 完整体检（推荐排障第一步）"
        echo " 5) 查看原始状态"
        echo " 6) 检查更新（有更新先诊断再升级）"
        echo " 7) 批量生成配置（打包成 zip）"
        echo " 8) 卸载本中继（危险，需输入 YES 确认）"
        echo " 0) 退出"
        read -r -p "请选择: " n
        case "$n" in
            1) cmd_repair ;;
            2) cmd_install ;;
            3) menu_users ;;
            4) cmd_check ;;
            5) status ;;
            6) cmd_upgrade ask ;;
            7)
                local bn bs
                read -r -p "生成多少个 [100]: " bn
                read -r -p "起始编号 [100]: " bs
                cmd_batch "${bn:-100}" "${bs:-100}" ;;
            8) cmd_uninstall ;;
            0) exit 0 ;;
            *) echo "无效选择" ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    # 面向用户的输入一律不区分大小写：命令、子命令、开关与确认词统一转小写再匹配
    cmd=$(norm_user "${1:-menu}")
    case "$cmd" in
        repair|fix)   cmd_repair ;;
        install)      cmd_install ;;
        uninstall)    cmd_uninstall "${@:2}" ;;
        user)
            case "$(norm_user "${2:-}")" in
                add)           cmd_user_add "${3:-}" ;;
                list|ls)       cmd_user_list ;;
                rm|remove|del) cmd_user_rm "${3:-}" ;;
                qr)            cmd_qr "${3:-client}" ;;
                ''|-h|--help|help) user_usage ;;
                *) die "未知子命令：user ${2}（可用：add / list / rm / qr）" ;;
            esac ;;
        upgrade)
            case "$(norm_user "${2:-ask}")" in
                --check|check) cmd_upgrade check ;;
                --yes|-y)      cmd_upgrade yes ;;
                *)             cmd_upgrade ask ;;
            esac ;;
        add)          cmd_user_add "${2:-}" ;;
        batch)        cmd_batch "${@:2}" ;;
        rm|remove)    cmd_user_rm "${2:-}" ;;
        qr)           cmd_qr "${2:-client}" ;;
        list)         cmd_user_list ;;
        check|doctor)
            case "$(norm_user "${2:-}")" in
                --json|json) cmd_check_json ;;
                *)           cmd_check ;;
            esac ;;
        status)       status ;;
        version|-v|--version) echo "wg-relay (AI-Wireguard) $WG_VERSION (build $WG_BUILD)" ;;
        help|-h|--help) cmd_help ;;
        watchdog)     need_root; install_watchdog ;;
        menu)         cmd_menu ;;
        *) echo "未知命令：${1:-}" >&2; echo "运行 $0 help 查看用法" >&2; exit 1 ;;
    esac
fi
