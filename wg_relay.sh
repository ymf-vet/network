#!/usr/bin/env bash
# AI-Wireguard — WireGuard 中继标准包，单文件自足，幂等
# 版本：0.2  （开源，MIT 许可；详见 LICENSE）
# 子命令：repair 修复 / install 重装 / add·rm·qr·list 用户管理 / check 体检 / status 原始状态 / watchdog 看门狗 / menu 菜单
# 看门狗两层：L1 接口与防火墙自愈；L2 peer 握手停滞检测（清 endpoint 触发重协商）
# 用法：wg_relay.sh [repair|install|add NAME|rm NAME|qr NAME|list|check|status|watchdog|menu]
# 环境变量：WG_SERVER_IP 指定公网 IP / WG_STALL_SEC 握手停滞阈值(默认180)

set -uo pipefail
umask 077

WG_VERSION="0.2"

WG_CONF_DIR="${WG_CONF_DIR:-/etc/wireguard}"
WG_IF="${WG_IF:-wg0}"
WG_SUBNET="${WG_SUBNET:-10.9.0}"
WG_PORT_FILE="${WG_CONF_DIR}/.port"
WG_WATCHDOG="/usr/local/bin/wg-watchdog.sh"
WG_WATCHLOG="/var/log/wg-watchdog.log"
WG_BACKUPS="/root/wg-backups"
WG_CONF="${WG_CONF_DIR}/wg0.conf"

info(){ echo "[INFO] $*"; }
ok(){   echo "[ OK ] $*"; }
warn(){ echo "[WARN] $*"; }
die(){  echo "[FAIL] $*" >&2; exit 1; }

need_root(){ [ "$(id -u)" -eq 0 ] || die "请用 root 运行"; }

default_iface(){
    local e
    e=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
    [ -n "$e" ] && echo "$e" || echo "eth0"
}

server_ip(){
    local ip
    ip=$(curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)
    [ -n "$ip" ] || ip=$(curl -4fsS --max-time 8 https://ifconfig.me/ip 2>/dev/null || true)
    [ -n "$ip" ] || ip=$(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' /etc/hosts 2>/dev/null | grep -v '^127\.' | head -n1 || true)
    echo "$ip"
}

backup(){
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
    local d="/etc/sysctl.d/99-wireguard-forward.conf"
    local s="/etc/sysctl.d/99-wireguard-security.conf"
    mkdir -p /etc/sysctl.d

    # 转发：只保留一行，不重复追加
    if [ ! -f "$d" ] || ! grep -q '^net.ipv4.ip_forward=1' "$d"; then
        sed -i '/^net\.ipv4\.ip_forward[[:space:]]*=/d' "$d" 2>/dev/null || true
        echo 'net.ipv4.ip_forward=1' > "$d"
    fi
    sysctl -qw net.ipv4.ip_forward=1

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
MTU = 1420
PostUp = iptables -C FORWARD -i $WG_IF -j ACCEPT 2>/dev/null || iptables -A FORWARD -i $WG_IF -j ACCEPT
PostUp = iptables -C FORWARD -o $WG_IF -j ACCEPT 2>/dev/null || iptables -A FORWARD -o $WG_IF -j ACCEPT
PostUp = iptables -t nat -C POSTROUTING -s ${WG_SUBNET}.0/24 -o $eth -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s ${WG_SUBNET}.0/24 -o $eth -j MASQUERADE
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
DNS = 8.8.8.8
MTU = 1420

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
    if ! ip link show "$WG_IF" >/dev/null 2>&1; then
        info "启动 $WG_IF ..."
        wg-quick up "$WG_IF" || die "wg-quick up 失败"
        ok "接口已启动"
    else
        ok "接口已在线"
    fi
}

ensure_firewall(){
    local eth port limit
    eth=$(default_iface)
    port=$(read_port)

    # 中继必需：只放行已建立的连接 + 进出 wg0
    iptables -C FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null \
        || iptables -I FORWARD 1 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    iptables -C FORWARD -i "$WG_IF" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i "$WG_IF" -j ACCEPT
    iptables -C FORWARD -o "$WG_IF" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -o "$WG_IF" -j ACCEPT
    # 默认拒绝转发，避免被当成开放代理
    iptables -P FORWARD DROP

    iptables -t nat -C POSTROUTING -s "${WG_SUBNET}.0/24" -o "$eth" -j MASQUERADE 2>/dev/null \
        || iptables -t nat -A POSTROUTING -s "${WG_SUBNET}.0/24" -o "$eth" -j MASQUERADE

    # UDP 泛洪防护：单 IP 超过 20 包/秒即丢弃
    # 注意：iptables -C 无法匹配 --hashlimit-name，这里用规则文本判重，避免重复追加
    limit="--hashlimit-above 20/sec --hashlimit-burst 40 --hashlimit-mode srcip --hashlimit-name wg-limit"
    if ! iptables -S INPUT 2>/dev/null | grep -q -- "--dport $port .*--hashlimit-name wg-limit"; then
        iptables -A INPUT -p udp --dport "$port" -m hashlimit $limit -j DROP
    fi

    ok "转发/NAT 规则已就位（$eth）；FORWARD 默认 DROP；UDP $port 限速 20/s"
}

sync_conf(){
    if ip link show "$WG_IF" >/dev/null 2>&1; then
        wg syncconf "$WG_IF" <(wg-quick strip "$WG_IF") || die "syncconf 失败"
    else
        wg-quick up "$WG_IF" || die "wg-quick up 失败"
    fi
}

install_watchdog(){
    cat > "$WG_WATCHDOG" <<'EOS'
#!/usr/bin/env bash
# WireGuard 中继自愈 —— 两层检查
#   L1 接口层：wg0 是否存在、地址、iptables 规则（坏了就重启接口）
#   L2 会话层：peer 握手是否停滞（停了就清 endpoint 强制重协商）
set -uo pipefail
IF=wg0
SUBNET=10.9.0
LOG=/var/log/wg-watchdog.log
STALL=${WG_STALL_SEC:-180}     # 握手停滞阈值（秒）
ETH=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
[ -n "$ETH" ] || ETH=eth0

log(){ printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

# ---------- L1 接口层 ----------
fix=0
ip link show "$IF" >/dev/null 2>&1 || fix=1
ip -4 addr show "$IF" 2>/dev/null | grep -q "${SUBNET}\.1" || fix=1
iptables -C FORWARD -i "$IF" -j ACCEPT 2>/dev/null || fix=1
iptables -t nat -C POSTROUTING -s "${SUBNET}.0/24" -o "$ETH" -j MASQUERADE 2>/dev/null || fix=1

if [ "$fix" -eq 1 ]; then
    log "L1 broken, repairing (eth=$ETH)"
    systemctl restart "wg-quick@${IF}" 2>/dev/null || wg-quick up "$IF" 2>/dev/null
    sleep 2
    iptables -C FORWARD -i "$IF" -j ACCEPT 2>/dev/null || iptables -A FORWARD -i "$IF" -j ACCEPT
    iptables -C FORWARD -o "$IF" -j ACCEPT 2>/dev/null || iptables -A FORWARD -o "$IF" -j ACCEPT
    iptables -t nat -C POSTROUTING -s "${SUBNET}.0/24" -o "$ETH" -j MASQUERADE 2>/dev/null \
        || iptables -t nat -A POSTROUTING -s "${SUBNET}.0/24" -o "$ETH" -j MASQUERADE
    log "L1 repaired, state=$(systemctl is-active "wg-quick@${IF}")"
fi

# ---------- L2 会话层：peer 握手停滞 ----------
# wg show latest-handshakes 输出: <pubkey>\t<epoch>   0 表示从未握手
now=$(date +%s)
ip link show "$IF" >/dev/null 2>&1 || exit 0

# 统计"曾在线、但已停滞"的 peer。从未握手的（epoch=0）不算故障，只是没连过。
stalled=0; total=0
while IFS=$'\t' read -r pk hs; do
    [ -n "${pk:-}" ] || continue
    total=$((total + 1))
    [ "${hs:-0}" -gt 0 ] || continue
    age=$(( now - hs ))
    if [ "$age" -gt "$STALL" ]; then
        stalled=$((stalled + 1))
        ep=$(wg show "$IF" endpoints 2>/dev/null | awk -v k="$pk" '$1==k{print $2}')
        log "L2 stalled peer ${pk:0:12}… age=${age}s endpoint=${ep:-none} -> clearing endpoint"
        # 清空 endpoint，让内核下一次发包时重新学习源地址（家宽换 IP 后自愈）
        wg set "$IF" peer "$pk" endpoint 0.0.0.0:0 2>/dev/null || true
    fi
done < <(wg show "$IF" latest-handshakes 2>/dev/null)

[ "$stalled" -gt 0 ] && log "L2 action: cleared $stalled/$total peer endpoint(s), handshake will retry"
exit 0
EOS
    chmod 755 "$WG_WATCHDOG"

    cat > /etc/systemd/system/wg-watchdog.service <<'EOS'
[Unit]
Description=WireGuard relay self-heal
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/wg-watchdog.sh
EOS

    cat > /etc/systemd/system/wg-watchdog.timer <<'EOS'
[Unit]
Description=WireGuard self-heal every 2 minutes

[Timer]
OnBootSec=60
OnUnitActiveSec=120
AccuracySec=10

[Install]
WantedBy=timers.target
EOS
    systemctl daemon-reload
    systemctl enable wg-watchdog.timer >/dev/null 2>&1
    systemctl start wg-watchdog.timer
    ok "看门狗已启用（L1 接口层 + L2 握手检测，每 2 分钟，日志 $WG_WATCHLOG）"
}

ensure_packages(){
    command -v wg >/dev/null 2>&1 && return 0
    if command -v apt-get >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq wireguard qrencode
    elif command -v yum >/dev/null 2>&1; then
        yum install -y epel-release wireguard-tools qrencode
    else
        die "无法自动安装 wireguard-tools，请手动安装"
    fi
}

cmd_check(){
    # 全链路体检：只读，不改任何东西。每一项都给出明确结论，不用自己看原始输出。
    local fail=0 war=0
    echo "===== WireGuard 中继体检 ====="
    printf 'wg-relay %s  主机 %s  内核 %s  %s\n\n' "$WG_VERSION" "$(hostname)" "$(uname -r)" "$(date '+%F %T')"

    # --- 1. 接口 ---
    if ip link show "$WG_IF" >/dev/null 2>&1; then
        local mtu
        mtu=$(cat "/sys/class/net/${WG_IF}/mtu" 2>/dev/null)
        if echo "$mtu" | grep -qx 1420; then
            ok "接口 $WG_IF 在线，MTU $mtu"
        else
            warn "接口 $WG_IF 在线，但 MTU 是 ${mtu:-未知}（建议 1420）"; war=$((war+1))
        fi
    else
        echo "[FAIL] 接口 $WG_IF 不存在"; fail=$((fail+1))
    fi

    # --- 2. 防火墙 ---
    local eth port
    eth=$(default_iface); port=$(read_port)
    if iptables -t nat -C POSTROUTING -s "${WG_SUBNET}.0/24" -o "$eth" -j MASQUERADE 2>/dev/null; then
        ok "NAT 伪装规则就位（$eth）"
    else
        echo "[FAIL] NAT 规则缺失，客户端无法出网"; fail=$((fail+1))
    fi
    if [ "$(iptables -S FORWARD 2>/dev/null | head -1 | grep -c 'DROP')" -gt 0 ]; then
        ok "FORWARD 默认 DROP（防开放代理）"
    else
        warn "FORWARD 策略不是 DROP，建议用 repair 收紧"; war=$((war+1))
    fi
    # iptables -C 不识别 --hashlimit-name 匹配，改用规则文本判断
    iptables -S INPUT 2>/dev/null | grep -q -- "--dport $port .*--hashlimit-name wg-limit" \
        && ok "UDP $port 限速规则在位" || { warn "UDP 限速规则缺失（运行 repair 补齐）"; war=$((war+1)); }

    # --- 3. 服务 ---
    local st
    st=$(systemctl is-active "wg-quick@${WG_IF}" 2>/dev/null)
    [ "$st" = "active" ] && ok "wg-quick@${WG_IF} 运行中" || { echo "[FAIL] wg-quick@${WG_IF} 状态:$st"; fail=$((fail+1)); }
    st=$(systemctl is-active wg-watchdog.timer 2>/dev/null)
    [ "$st" = "active" ] && ok "看门狗定时器运行中" || { warn "看门狗定时器未运行"; war=$((war+1)); }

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
            report+="$(printf '  [ -- ] %s  %-22s 从未握手\n' "${pk:0:12}…" "${ep:-none}")"$'\n'
            continue
        fi
        age=$(( now - hs ))
        if [ "$age" -le 180 ]; then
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

    # --- 5. 系统资源 ---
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
    [ -f "$WG_CONF" ] || { warn "配置缺失，正在初始化"; init_server_conf; }
    chmod 700 "$WG_CONF_DIR"
    chmod 600 "$WG_CONF" "${WG_CONF_DIR}"/*key "${WG_CONF_DIR}"/*.conf 2>/dev/null || true
    ensure_running
    ensure_firewall
    systemctl enable "wg-quick@${WG_IF}" >/dev/null 2>&1
    install_watchdog
    status
}

cmd_install(){
    need_root
    warn "重新安装会生成新的服务端密钥和端口，所有客户端都要重新导入配置。"
    read -r -p "确认请输入 YES: " ans
    [ "$ans" = "YES" ] || die "已取消"
    ensure_packages
    backup
    rm -f "$WG_PORT_FILE"
    init_server_conf
    write_client_conf client >/dev/null
    systemctl enable "wg-quick@${WG_IF}" >/dev/null 2>&1
    wg-quick down "$WG_IF" 2>/dev/null || true
    ip link del "$WG_IF" 2>/dev/null || true
    wg-quick up "$WG_IF" || die "启动失败"
    ensure_firewall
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
    if command -v qrencode >/dev/null 2>&1; then
        echo "----- QR -----"
        qrencode -t UTF8 < "$f"
    else
        warn "未安装 qrencode，手机端请手动导入上面的配置"
    fi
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
            0) exit 0 ;;
            *) echo "无效选择" ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    case "${1:-menu}" in
        repair|fix)   cmd_repair ;;
        install)      cmd_install ;;
        add)          cmd_add "${2:-}" ;;
        rm|remove)    cmd_rm "${2:-}" ;;
        qr)           cmd_qr "${2:-client}" ;;
        list)         cmd_list ;;
        check|doctor) cmd_check ;;
        status)       status ;;
        version|-v|--version) echo "wg-relay (AI-Wireguard) $WG_VERSION" ;;
        watchdog)     need_root; install_watchdog ;;
        menu)         cmd_menu ;;
        *) echo "用法: $0 [repair|install|add NAME|rm NAME|qr NAME|list|check|status|version|watchdog|menu]" >&2; exit 1 ;;
    esac
fi
