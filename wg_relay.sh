#!/usr/bin/env bash
# AI-Wireguard — WireGuard 中继标准包，单文件自足，幂等
# 版本：0.3  build 2026-12-12（开源，MIT 许可；详见 LICENSE）
# 子命令：repair 修复 / install 重装 / upgrade 自升级 / add·rm·qr·list 用户管理
#         check 体检 / status 原始状态 / watchdog 看门狗 / help 帮助 / menu 菜单
# 看门狗两层：L1 接口与防火墙自愈；L2 peer 握手停滞检测（清 endpoint 触发重协商）
# 用法：wg_relay.sh [repair|install|upgrade [--check|--yes]|add NAME|rm NAME|qr NAME|list|check|status|watchdog|help|menu]
# 环境变量：WG_SERVER_IP 公网 IP / WG_STALL_SEC 停滞阈值(180) / WG_RATE 限速包速率(1000)
#           WG_DNS 客户端 DNS / WG_MTU 隧道 MTU(1420) / WG_SUBNET / WG_IF / WG_CONF_DIR
#           WG_UPDATE_URL 自升级检查地址

set -uo pipefail
umask 077

WG_VERSION="0.3"
# 构建标识：同一个版本号可能改过多次，光看 0.3 分不清装的是哪个。
# 用日期，天然单调，可以直接比较大小；`wg-relay version` 会打印出来。
WG_BUILD="2026-12-12"

WG_CONF_DIR="${WG_CONF_DIR:-/etc/wireguard}"
WG_IF="${WG_IF:-wg0}"
WG_SUBNET="${WG_SUBNET:-10.9.0}"
WG_MTU="${WG_MTU:-1420}"
WG_DNS="${WG_DNS:-1.1.1.1, 8.8.8.8}"
WG_STALL_SEC="${WG_STALL_SEC:-180}"
WG_RATE="${WG_RATE:-1000}"
WG_PORT_FILE="${WG_CONF_DIR}/.port"
WG_CONF="${WG_CONF_DIR}/wg0.conf"

# 路径集中定义，便于测试与迁移（生产环境用默认值即可）
WG_BIN_DIR="${WG_BIN_DIR:-/usr/local/bin}"
WG_SYSTEMD_DIR="${WG_SYSTEMD_DIR:-/etc/systemd/system}"
WG_SYSCTL_DIR="${WG_SYSCTL_DIR:-/etc/sysctl.d}"
WG_LOG_DIR="${WG_LOG_DIR:-/var/log}"
WG_LOGROTATE_DIR="${WG_LOGROTATE_DIR:-/etc/logrotate.d}"
WG_BACKUPS="${WG_BACKUPS:-/root/wg-backups}"
WG_RULES="${WG_RULES:-/etc/iptables/rules.v4}"
WG_WATCHDOG="${WG_BIN_DIR}/wg-watchdog.sh"
WG_WATCHLOG="${WG_LOG_DIR}/wg-watchdog.log"
WG_L2_STATE="${WG_L2_STATE:-/run/wg-watchdog.l2}"
WG_UPDATE_URL="${WG_UPDATE_URL:-https://raw.githubusercontent.com/ymf-vet/network/main/wg_relay.sh}"

info(){ echo "[INFO] $*"; }
ok(){   echo "[ OK ] $*"; }
warn(){ echo "[WARN] $*" >&2; }     # 走 stderr：不能被 $(...) 当成返回值收走
die(){  echo "[FAIL] $*" >&2; exit 1; }

# 数值型环境变量兜底，避免 $(( )) 被非数字炸掉
case "$WG_RATE" in ''|*[!0-9]*) WG_RATE=1000 ;; esac
case "$WG_STALL_SEC" in ''|*[!0-9]*) WG_STALL_SEC=180 ;; esac

has(){ command -v "$1" >/dev/null 2>&1; }
need_root(){ [ "$(id -u)" -eq 0 ] || die "请用 root 运行"; }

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
    if [ -r /proc/sys/net/ipv4/ip_forward ] && [ "$(cat /proc/sys/net/ipv4/ip_forward)" != "1" ]; then
        die "ip_forward 未生效（当前 $(cat /proc/sys/net/ipv4/ip_forward)），客户端无法出网"
    fi

    # 网络层安全：整份覆盖写，天然幂等
    cat > "$s" <<'EOS'
# WireGuard 中继 —— 网络层安全基线（wg-relay 管理，勿手改）
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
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
    ok "IP 转发已开启；安全基线已应用（$s）"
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
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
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
        iptables -A INPUT -p udp --dport "$port" -m hashlimit $limit -j DROP || die "写入限速规则失败"
    fi

    # 写完再验一遍：规则真的在，才允许打印 OK
    ipt_has INPUT "--dport $port .*--hashlimit-name wg-limit" \
        || die "限速规则未生效（检查 iptables 后端）"
    ok "转发/NAT 规则已就位（$eth）；FORWARD 默认 DROP；UDP $port 限速 ${WG_RATE}/s"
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
        else
            warn "规则已写入 $WG_RULES，但未装 iptables-persistent，开机不会自动加载"
            warn "  安装：apt-get install -y iptables-persistent"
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
# WireGuard 中继自愈 —— 两层检查
#   L1 接口层：wg0 是否存在、地址、iptables 规则（坏了就重启接口）
#   L2 会话层：peer 握手是否停滞（停了就清 endpoint 强制重协商）
set -uo pipefail
IF=__WG_IF__
SUBNET=__WG_SUBNET__
LOG=__WG_LOG__
STALL=__WG_STALL__
RATE=__WG_RATE__
CONF=__WG_CONF__
L2STATE=__WG_L2_STATE__
ETH=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
[ -n "$ETH" ] || ETH=eth0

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

# ---------- L2 会话层：peer 握手停滞 ----------
# wg show latest-handshakes 输出: <pubkey>\t<epoch>   0 表示从未握手
now=$(date +%s)
ip link show "$IF" >/dev/null 2>&1 || exit 0

# 退避：同一个 peer 清过 endpoint 后，按次数递增等待（5/10/15…分钟，上限 60 分钟），
# 避免一个长期离线的客户端让日志每 2 分钟长一条、并反复做无意义操作。
backoff(){ local s=$((300 * $1)); [ "$s" -gt 3600 ] && s=3600; echo "$s"; }

stalled=0; total=0; acted=0
state_new=$(mktemp) || exit 0
while IFS=$'\t' read -r pk hs; do
    [ -n "${pk:-}" ] || continue
    total=$((total + 1))
    [ "${hs:-0}" -gt 0 ] || continue
    age=$(( now - hs ))
    if [ "$age" -le "$STALL" ]; then
        printf '%s 0 0\n' "$pk" >> "$state_new"   # 已恢复，退避计数归零
        continue
    fi
    stalled=$((stalled + 1))
    att=0; last=0
    prev=$(awk -v k="$pk" '$1==k{print $2" "$3; exit}' "$L2STATE" 2>/dev/null)
    [ -n "$prev" ] && { att=${prev%% *}; last=${prev##* }; }
    case "$att" in ''|*[!0-9]*) att=0 ;; esac
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    if [ "$last" -gt 0 ] && [ $(( now - last )) -lt "$(backoff $((att + 1)))" ]; then
        printf '%s %s %s\n' "$pk" "$att" "$last" >> "$state_new"
        continue
    fi
    ep=$(wg show "$IF" endpoints 2>/dev/null | awk -v k="$pk" '$1==k{print $2}')
    log "L2 stalled peer ${pk:0:12}… age=${age}s endpoint=${ep:-none} attempt=$((att + 1)) -> clearing endpoint"
    # 清空 endpoint，让内核下一次发包时重新学习源地址（家宽换 IP 后自愈）
    wg set "$IF" peer "$pk" endpoint 0.0.0.0:0 2>/dev/null || true
    printf '%s %s %s\n' "$pk" "$((att + 1))" "$now" >> "$state_new"
    acted=$((acted + 1))
done < <(wg show "$IF" latest-handshakes 2>/dev/null)

[ -f "$state_new" ] && mv "$state_new" "$L2STATE" 2>/dev/null
[ "$acted" -gt 0 ] && log "L2 action: cleared $acted/$stalled stalled peer endpoint(s), handshake will retry"
exit 0
EOS
    # 把接口名/子网/阈值插值进去（heredoc 用引号防提前展开，这里做替换）
    sed -i "s|__WG_IF__|${WG_IF}|g; s|__WG_SUBNET__|${WG_SUBNET}|g; s|__WG_LOG__|${WG_WATCHLOG}|g; s|__WG_STALL__|${WG_STALL_SEC}|g; s|__WG_L2_STATE__|${WG_L2_STATE}|g; s|__WG_RATE__|${WG_RATE}|g; s|__WG_CONF__|${WG_CONF}|g" "$WG_WATCHDOG"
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
    ok "看门狗已启用（L1 接口层 + L2 握手检测，每 2 分钟，日志 $WG_WATCHLOG）"
}

ensure_packages(){
    local need=""
    has wg       || need="$need wireguard"
    has iptables || need="$need iptables"
    has qrencode || need="$need qrencode"
    need="${need# }"
    [ -n "$need" ] || return 0
    info "安装依赖：$need"

    if has apt-get; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || warn "apt-get update 失败（EOL 发行版常见），继续尝试安装"
        # shellcheck disable=SC2086
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $need >/dev/null 2>&1 || warn "apt-get install 失败"
    elif has yum; then
        # shellcheck disable=SC2086
        yum install -y epel-release $need >/dev/null 2>&1 || warn "yum install 失败"
    else
        die "无法自动安装：$need —— 请手动安装后重试"
    fi

    # 装完必须复核：静默失败正是 0.2 最严重的问题
    has wg || die "wireguard-tools 仍未安装（$need）。请检查软件源（EOL 发行版可能 404）后手动安装"
    has iptables || die "iptables 仍未安装（$need）。Debian/Ubuntu 最小镜像默认只有 nft，缺它无法配置转发/NAT"
    has qrencode || warn "qrencode 未安装，二维码功能不可用（不影响隧道）"
}

cmd_check(){
    # 全链路体检：只读，不改任何东西。每一项都给出明确结论，不用自己看原始输出。
    local fail=0 war=0
    echo "===== WireGuard 中继体检 ====="
    printf 'wg-relay %s (build %s)  主机 %s  内核 %s  %s\n\n' "$WG_VERSION" "$WG_BUILD" "$(hostname)" "$(uname -r)" "$(date '+%F %T')"

    # --- 1. 接口 ---
    if ip link show "$WG_IF" >/dev/null 2>&1; then
        local mtu
        mtu=$(cat "/sys/class/net/${WG_IF}/mtu" 2>/dev/null)
        if [ "$mtu" = "$WG_MTU" ]; then
            ok "接口 $WG_IF 在线，MTU $mtu"
        else
            warn "接口 $WG_IF 在线，但 MTU 是 ${mtu:-未知}（建议 $WG_MTU）"; war=$((war+1))
        fi
    else
        echo "[FAIL] 接口 $WG_IF 不存在"; fail=$((fail+1))
    fi

    # --- 2. 防火墙 ---
    local eth port
    eth=$(default_iface); port=$(read_port)
    if ! has iptables; then
        echo "[FAIL] iptables 未安装，转发/NAT 无法配置（运行 repair 安装）"; fail=$((fail+1))
    else
        if iptables -t nat -C POSTROUTING -s "${WG_SUBNET}.0/24" -o "$eth" -j MASQUERADE >/dev/null 2>&1; then
            ok "NAT 伪装规则就位（$eth）"
        else
            echo "[FAIL] NAT 规则缺失，客户端无法出网（运行 repair）"; fail=$((fail+1))
        fi
        if ipt_has FORWARD '^-P FORWARD DROP'; then
            ok "FORWARD 默认 DROP（防开放代理）"
        else
            warn "FORWARD 策略不是 DROP，建议用 repair 收紧"; war=$((war+1))
        fi
        # iptables -C 不识别 --hashlimit-name 匹配，改用规则文本判断
        if ipt_has INPUT "--dport $port .*--hashlimit-name wg-limit"; then
            if ipt_has INPUT "--hashlimit-above ${WG_RATE}/sec"; then
                ok "UDP $port 限速规则在位（${WG_RATE}/s）"
            else
                warn "UDP 限速值与 WG_RATE=$WG_RATE 不一致（运行 repair 重写）"; war=$((war+1))
            fi
        else
            warn "UDP 限速规则缺失（运行 repair 补齐）"; war=$((war+1))
        fi
        # 重启后规则是否还在：只看运行态是不够的
        if [ -f "$WG_RULES" ] && grep -q -- '--hashlimit-name wg-limit' "$WG_RULES" 2>/dev/null; then
            ok "防火墙规则已持久化（$WG_RULES）"
        else
            warn "防火墙规则未持久化，重启后 FORWARD DROP 与限速会丢失（运行 repair）"; war=$((war+1))
        fi
    fi

    # --- 3. 服务 ---
    local st
    st=$(systemctl is-active "wg-quick@${WG_IF}" 2>/dev/null)
    if [ "$st" = "active" ]; then
        ok "wg-quick@${WG_IF} 运行中"
    elif ip link show "$WG_IF" >/dev/null 2>&1; then
        warn "接口在线但 wg-quick@${WG_IF} 状态:$st —— 看门狗 L1 无法自愈（运行 repair）"; war=$((war+1))
    else
        echo "[FAIL] wg-quick@${WG_IF} 状态:$st"; fail=$((fail+1))
    fi
    st=$(systemctl is-active wg-watchdog.timer 2>/dev/null)
    [ "$st" = "active" ] && ok "看门狗定时器运行中" || { warn "看门狗定时器未运行（运行 wg-relay watchdog）"; war=$((war+1)); }

    # --- 4. Peer 会话（重点）---
    local now total stalled alive never
    now=$(date +%s); total=0; stalled=0; alive=0; never=0
    local report=""
    while IFS=$'\t' read -r pk hs tr; do
        [ -n "${pk:-}" ] || continue
        total=$((total+1))
        local ep age txt mark
        ep=$(wg show "$WG_IF" endpoints 2>/dev/null | awk -v k="$pk" '$1==k{print $2}')
        if [ "${hs:-0}" -eq 0 ]; then
            never=$((never+1))
            report+="$(printf '  [IDLE] %s  %-22s 从未握手（配好但没用过）\n' "${pk:0:12}…" "${ep:-none}")"$'\n'
            continue
        fi
        age=$(( now - hs ))
        # 阈值必须和看门狗一致，否则同一 peer 会有两个互相矛盾的结论
        if [ "$age" -le "$WG_STALL_SEC" ]; then
            alive=$((alive+1)); mark="[ OK ]"
        else
            stalled=$((stalled+1)); mark="[WARN]"
            war=$((war+1))
        fi
        txt=$(printf '  %s %s  %-22s 握手 %s 秒前\n' "$mark" "${pk:0:12}…" "${ep:-none}" "$age")
        report+="$txt"$'\n'
    done < <(wg show "$WG_IF" latest-handshakes 2>/dev/null | while read -r k t; do
                 tr=$(wg show "$WG_IF" transfer 2>/dev/null | awk -v kk="$k" '$1==kk{print $2"/"$3}')
                 printf '%s\t%s\t%s\n' "$k" "$t" "$tr"
             done)

    if [ "$total" -eq 0 ]; then
        warn "没有任何 peer 配置"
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
    fi

    # --- 5. 客户端配置 ---
    local cpk nconf
    cpk=$(wg pubkey < "${WG_CONF_DIR}/cprivatekey" 2>/dev/null || true)
    nconf=$(ls "${WG_CONF_DIR}"/*.conf 2>/dev/null | grep -vc '/wg0\.conf$' || true)
    if [ -f "${WG_CONF_DIR}/client.conf" ]; then
        if [ -n "$cpk" ] && grep -q "PublicKey = $cpk" "$WG_CONF" 2>/dev/null; then
            ok "客户端配置有效（${WG_CONF_DIR}/client.conf）"
        else
            warn "client.conf 存在，但服务端没有对应 peer —— 这份配置连不上（用 add 新建客户端）"; war=$((war+1))
        fi
    elif [ "${nconf:-0}" -gt 0 ]; then
        ok "客户端配置 ${nconf} 份（没有默认 client.conf，正常）"
    else
        warn "没有任何客户端配置，无法给客户端导入（运行 repair 或 add <名字>）"; war=$((war+1))
    fi

    # --- 6. 系统资源 ---
    local duse muse
    duse=$(df -P / | awk 'NR==2{gsub(/%/,"",$5); print $5}')
    muse=$(free -m | awk '/^Mem:/{print $3}')
    [ "${duse:-0}" -lt 80 ] && ok "磁盘 ${duse}%，内存 ${muse}M" || { warn "磁盘 ${duse}%，偏高"; war=$((war+1)); }

    # --- 结论 ---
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

status(){
    echo "----- WireGuard relay -----"
    ip -4 addr show "$WG_IF" 2>/dev/null | grep inet || warn "$WG_IF 没有地址"
    wg show 2>/dev/null || true
    echo "----- firewall -----"
    iptables -t nat -S POSTROUTING 2>/dev/null | grep "$WG_SUBNET" || warn "NAT 规则缺失"
    iptables -S INPUT 2>/dev/null | grep -- '--hashlimit-name wg-limit' || warn "限速规则缺失"
    echo "----- persist -----"
    [ -f "$WG_RULES" ] && echo "$WG_RULES ($(wc -l < "$WG_RULES") 行)" || warn "规则未持久化"
    echo "----- services -----"
    systemctl is-active "wg-quick@${WG_IF}" 2>/dev/null || true
    systemctl is-active wg-watchdog.timer 2>/dev/null || true
    echo "----- files -----"
    ls -ld "$WG_CONF_DIR"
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
            warn "  要新客户端请用：wg-relay add <名字>"
        fi
    fi
    ensure_running
    ensure_firewall
    persist_firewall
    install_watchdog
    status
    ok "repair 完成"
}

cmd_install(){
    need_root
    warn "重新安装会生成新的服务端密钥和端口，所有客户端都要重新导入配置。"
    warn "只想换端口的话不要跑 install：改 wg0.conf 的 ListenPort 再 repair 即可。"
    read -r -p "确认请输入 YES: " ans
    [ "$ans" = "YES" ] || die "已取消"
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
    install_watchdog
    ok "重装完成，无需重启机器"
    cmd_qr client
}

cmd_add(){
    need_root
    local name="${1:-}"
    [ -n "$name" ] || { read -r -p "用户名: " name; }
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || die "用户名只能用字母/数字/下划线/连字符"
    [ -f "$WG_CONF" ] || die "请先运行 repair"
    [ -f "${WG_CONF_DIR}/${name}.conf" ] && die "用户 $name 已存在"
    local pub caddr lastn
    pub=$(write_client_conf "$name")
    # 同一公钥追加两次会让 wg syncconf 直接报错，先挡住
    if grep -q "PublicKey = $pub" "$WG_CONF" 2>/dev/null; then
        rm -f "${WG_CONF_DIR}/${name}.conf"
        die "该公钥已在 wg0.conf 中（$name 与已有 peer 重复），已回滚"
    fi
    caddr=$(grep '^Address' "${WG_CONF_DIR}/${name}.conf" | awk '{print $3}')
    lastn=${caddr##*.}
    lastn=${lastn%%/*}
    printf '\n[Peer]\nPublicKey = %s\nAllowedIPs = %s.%s/32\n\n' "$pub" "$WG_SUBNET" "$lastn" >> "$WG_CONF"
    sync_conf
    ok "已添加用户 $name：${WG_CONF_DIR}/${name}.conf"
    cmd_qr "$name"
}

cmd_rm(){
    need_root
    local name="${1:-}"
    [ -n "$name" ] || { read -r -p "要删除的用户名: " name; }
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || die "用户名不合法"
    [ -f "${WG_CONF_DIR}/${name}.conf" ] || die "用户 $name 不存在"
    local pub
    pub=$(grep '^PrivateKey' "${WG_CONF_DIR}/${name}.conf" | awk '{print $3}' | wg pubkey)
    awk -v k="$pub" 'BEGIN{RS="";ORS="\n\n"} index($0, "PublicKey = " k) == 0 {print}' "$WG_CONF" > "${WG_CONF}.new"
    mv "${WG_CONF}.new" "$WG_CONF"
    chmod 600 "$WG_CONF"
    rm -f "${WG_CONF_DIR}/${name}.conf" "${WG_CONF_DIR}/${name}.key"
    sync_conf
    ok "已删除用户 $name"
}

cmd_list(){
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
    local name="${1:-client}"
    local f="${WG_CONF_DIR}/${name}.conf"
    [ -f "$f" ] || die "找不到 $f"
    echo "----- ${name}.conf -----"
    cat "$f"
    if has qrencode; then
        echo "----- QR -----"
        qrencode -t UTF8 < "$f"
    else
        warn "未安装 qrencode，手机端请手动导入上面的配置"
    fi
}

cmd_help(){
    cat <<EOS
wg-relay (AI-Wireguard) $WG_VERSION build $WG_BUILD — WireGuard 中继标准包（单文件，幂等）

用法: wg-relay <命令> [参数]

  check            完整体检，只读，排障第一步
  repair           检查并修复，幂等，不动密钥和端口
  install          重装，会换密钥和端口（需输入 YES）
  upgrade          检查更新；有更新先诊断环境，健康才升级，否则不动
  upgrade --check  只检查不升级（退出码 10 = 有可用更新）
  upgrade --yes    非交互升级（给定时任务用；诊断不过仍然拒绝）
  add NAME         添加客户端，打印配置与二维码
  rm NAME          删除客户端
  qr NAME          显示客户端二维码
  list             列出客户端与在线 peer
  status           原始状态（wg show + iptables + 持久化）
  watchdog         重装/重启看门狗
  version          显示版本
  help             本帮助
  menu             交互菜单（不带参数时的默认）

环境变量（都可选）:
  WG_SERVER_IP=<ip>          指定服务器公网 IP（自动检测失败时用）
  WG_STALL_SEC=180           握手停滞阈值（秒），check 与看门狗共用
  WG_RATE=1000               UDP 限速（包/秒/单 IP），默认值已高于常见家宽链路
  WG_DNS="1.1.1.1, 8.8.8.8"  客户端 DNS
  WG_MTU=1420                隧道 MTU
  WG_SUBNET=10.9.0           内网前缀（改成 10.77.0 之类也安全）
  WG_IF=wg0                  接口名
  WG_UPDATE_URL=<url>        自升级检查地址（默认指向 GitHub 仓库）

典型用法:
  wg-relay check            先只读体检
  wg-relay repair           再修复
  wg-relay upgrade          看看有没有新版，有就先诊断再升
  WG_SERVER_IP=1.2.3.4 wg-relay add phone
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
        local a
        read -r -p "升级到 $new？(YES) " a
        [ "$a" = "YES" ] || { rm -f "$tmp"; die "已取消"; }
    fi

    info "升级前诊断环境（不改任何东西）..."
    if ! preflight_upgrade "$tmp"; then
        rm -f "$tmp"
        die "检测到 $new，但当前环境不适合升级，未做任何改动。修好上面的问题后再跑 wg-relay upgrade"
    fi
    ok "诊断通过"

    bak="${target}.bak-${cur}-${curbuild}"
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

cmd_menu(){
    while true; do
        echo
        echo "===== WireGuard 中继管理 ====="
        echo " 1) 检查并修复（安全，可反复运行）"
        echo " 2) 重新安装（危险，会换密钥和端口）"
        echo " 3) 显示客户端二维码"
        echo " 4) 添加用户"
        echo " 5) 列出用户"
        echo " 6) 删除用户"
        echo " 7) 完整体检（推荐排障第一步）"
        echo " 8) 查看原始状态"
        echo " 9) 检查更新（有更新先诊断再升级）"
        echo " 0) 退出"
        read -r -p "请选择: " n
        case "$n" in
            1) cmd_repair ;;
            2) cmd_install ;;
            3) read -r -p "用户名 [client]: " u; cmd_qr "${u:-client}" ;;
            4) read -r -p "用户名: " u; cmd_add "$u" ;;
            5) cmd_list ;;
            6) read -r -p "用户名: " u; cmd_rm "$u" ;;
            7) cmd_check ;;
            8) status ;;
            9) cmd_upgrade ask ;;
            0) exit 0 ;;
            *) echo "无效选择" ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    case "${1:-menu}" in
        repair|fix)   cmd_repair ;;
        install)      cmd_install ;;
        upgrade)
            case "${2:-ask}" in
                --check|check) cmd_upgrade check ;;
                --yes|-y)      cmd_upgrade yes ;;
                *)             cmd_upgrade ask ;;
            esac ;;
        add)          cmd_add "${2:-}" ;;
        rm|remove)    cmd_rm "${2:-}" ;;
        qr)           cmd_qr "${2:-client}" ;;
        list)         cmd_list ;;
        check|doctor) cmd_check ;;
        status)       status ;;
        version|-v|--version) echo "wg-relay (AI-Wireguard) $WG_VERSION (build $WG_BUILD)" ;;
        help|-h|--help) cmd_help ;;
        watchdog)     need_root; install_watchdog ;;
        menu)         cmd_menu ;;
        *) echo "未知命令：${1:-}" >&2; echo "运行 $0 help 查看用法" >&2; exit 1 ;;
    esac
fi
