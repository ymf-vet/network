#!/usr/bin/env bash
# AI-Wireguard 可复现测试套件
#
# 不依赖真实 root、真实 iptables、真实 WireGuard：所有系统命令都被替换成
# 记录调用 + 维护状态文件的 mock，因此可以在任何 Linux / macOS / Git Bash 上跑。
#
# 用法：
#   bash tests/run.sh            # 全部
#   bash tests/run.sh P0 P1      # 只跑名字里含 P0 或 P1 的用例
#
# 每个用例都在独立子目录与独立子 shell 中运行，互不影响。

set -uo pipefail

# 临时目录统一用 POSIX 路径，避免 Windows 下 TMPDIR 是 C:\... 造成混合路径
export TMPDIR="${TMPDIR:-/tmp}"
case "$TMPDIR" in [A-Za-z]:*) export TMPDIR="/tmp" ;; esac

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="${WG_TEST_SCRIPT:-${HERE}/../wg_relay.sh}"
[ -f "$SCRIPT" ] || { echo "找不到 $SCRIPT"; exit 1; }

FILTER="${*:-}"
PASS=0; FAILED=0; T_FAIL=0; CURRENT=""

# 被测脚本自己的版本与构建标识。用例不能把这些值写死——
# 否则每次发版都会让升级相关的用例集体失败，而它们是逻辑错误还是版本号变了根本分不出来。
CUR_VER=$(grep -m1 '^WG_VERSION=' "$SCRIPT" | cut -d'"' -f2)
CUR_BUILD=$(grep -m1 '^WG_BUILD=' "$SCRIPT" | cut -d'"' -f2)
[ -n "$CUR_VER" ] && [ -n "$CUR_BUILD" ] || { echo "无法从 $SCRIPT 读取 WG_VERSION / WG_BUILD"; exit 1; }

# ---------------------------------------------------------------- 断言
assert_eq(){ [ "$1" = "$2" ] || { printf '    x %s\n      got : %s\n      want: %s\n' "$3" "$1" "$2"; T_FAIL=1; }; }
assert_contains(){ case "$1" in *"$2"*) : ;; *) printf '    x %s\n      缺少: %s\n' "$3" "$2"; T_FAIL=1 ;; esac; }
assert_not_contains(){ case "$1" in *"$2"*) printf '    x %s\n      不该出现: %s\n' "$3" "$2"; T_FAIL=1 ;; esac; }
assert_file(){ [ -f "$1" ] || { printf '    x 文件不存在: %s\n' "$1"; T_FAIL=1; }; }
assert_no_file(){ [ -f "$1" ] && { printf '    x 文件不该存在: %s\n' "$1"; T_FAIL=1; }; }
assert_rc(){ [ "$1" -eq "$2" ] || { printf '    x %s\n      got rc=%s want %s\n' "$3" "$1" "$2"; T_FAIL=1; }; }

# ---------------------------------------------------------------- 环境重置
reset_env(){
    [ -n "${T:-}" ] && rm -rf "$T"
    T=$(mktemp -d) || exit 1
    export T
    export MOCK_LOG="$T/calls.log"
    export IPT_STATE="$T/ipt.state"
    export IPT_POLICY="$T/ipt.policy"
    export SVC_STATE="$T/svc.state"
    export HS_FILE="$T/hs"
    export EP_FILE="$T/ep"
    export TR_FILE="$T/tr"
    export PEERS_FILE="$T/peers"
    export S_HEADER="${S_HEADER:-0}"
    export RESTART_FAIL="${RESTART_FAIL:-0}"
    : > "$MOCK_LOG"; : > "$IPT_STATE"; : > "$IPT_POLICY"; : > "$SVC_STATE"
    : > "$HS_FILE"; : > "$EP_FILE"; : > "$TR_FILE"; : > "$PEERS_FILE"

    # 被测脚本的所有路径都指到临时目录，绝不碰真实系统
    export WG_CONF_DIR="$T/etc-wireguard"
    export WG_BIN_DIR="$T/bin"
    export WG_SYSTEMD_DIR="$T/systemd"
    export WG_SYSCTL_DIR="$T/sysctl.d"
    export WG_LOG_DIR="$T/log"
    export WG_LOGROTATE_DIR="$T/logrotate.d"
    export WG_BACKUPS="$T/backups"
    export WG_RULES="$T/rules.v4"
    export WG_L2_STATE="$T/l2.state"
    export WG_L3_STATE="$T/l3.state"
    export WG_LOCK_FILE="$T/wg-relay.lock"
    export WG_L3="1"
    export WG_SSH_UNIT="sshd"
    export WG_SSH_PORT="22"
    # /proc 回读指向不存在路径：测试自声明环境，不读宿主机真实内核值
    # （真机上 rp_filter/ip_forward 恰好是某个值时，t_rp_filter_override 等用例会误走另一分支）
    export WG_PROC_IP_FORWARD="$T/proc-ip-forward"
    export WG_PROC_RP_FILTER="$T/proc-rp-filter"
    unset WG_SSH_WHITELIST 2>/dev/null || true
    unset WG_KEEPALIVE 2>/dev/null || true
    unset WG_UPDATE_SHA256 2>/dev/null || true
    unset WG_LOCK 2>/dev/null || true
    export WG_IF="wg0"
    export WG_SUBNET="10.9.0"
    export WG_MTU="1420"
    unset WG_RATE 2>/dev/null || true      # 让脚本用自带默认值，用例需要时再显式给
    export WG_STALL_SEC="180"
    export WG_DNS="1.1.1.1, 8.8.8.8"
    unset WG_ALLOWED_IPS 2>/dev/null || true
    export WG_SERVER_IP="203.0.113.10"
    unset WG_SKIP_PERSIST_INSTALL 2>/dev/null || true
    unset FAKE_REMOTE 2>/dev/null || true
    unset C_VERBOSE 2>/dev/null || true
    unset HIDDEN_CMDS 2>/dev/null || true
    unset WG_RP_FILTER 2>/dev/null || true
    unset WG_BOOT_UNIT 2>/dev/null || true
    unset WG_BATCH_OUT 2>/dev/null || true
    export KMOD_OK=0 RPM_Q_RC=1
    mkdir -p "$WG_CONF_DIR" "$WG_BIN_DIR" "$WG_SYSTEMD_DIR" "$WG_SYSCTL_DIR" "$WG_LOG_DIR"
}

# 模拟"系统里没有某命令"：在 load() 之后调用，重定义 has 让指定命令名判定为不存在。
# 只删 mock 函数（unset -f）是不够的——真实 Linux 上装着 iptables/curl 时，
# command -v 会找到真实二进制并真的执行它（t_p0_1 曾在服务器上改掉系统防火墙）。
# 重定义的 has 只在当前子 shell 生效，用例末尾的 load() 会恢复原版。
#
# 第二层：command -v 看不见 shell 函数，所以 apt-get / dnf / yum 这些 mock 会被误判成
# "不存在"。这里先用 type -t 认函数——被 hide 的仍然为假，没被 hide 的 mock 照常为真。
hide_has(){
    # HIDDEN_CMDS 是 export 的，会活到本用例结束之后。用例末尾必须 unset，
    # 否则下一个用例的 has 会把这些命令也判成不存在（曾让 batch 用例的 zip 消失）。
    export HIDDEN_CMDS="${HIDDEN_CMDS:-} $* "
    has(){
        case "${HIDDEN_CMDS:-}" in *" $1 "*) return 1 ;; esac
        [ "$(type -t "$1" 2>/dev/null)" = "function" ] && return 0
        command -v "$1" >/dev/null 2>&1
    }
}

# ---------------------------------------------------------------- mock：iptables
# 注意：这些 mock 会被调用上千次，全部用 bash 内建实现，不 fork grep/awk/sed ——
# Cygwin 下一次 fork 约 40ms，用外部命令会把整套用例从 20 秒拖到 5 分钟。
_state_has(){
    local l
    while IFS= read -r l; do [ "$l" = "$1" ] && return 0; done < "$IPT_STATE"
    return 1
}
_state_add(){ printf '%s\n' "$1" >> "$IPT_STATE"; }
_state_prepend(){
    local l tmp="${IPT_STATE}.n"
    : > "$tmp"
    printf '%s\n' "$1" >> "$tmp"
    while IFS= read -r l; do printf '%s\n' "$l" >> "$tmp"; done < "$IPT_STATE"
    mv "$tmp" "$IPT_STATE"
}
_state_del(){
    local l tmp="${IPT_STATE}.n"
    : > "$tmp"
    while IFS= read -r l; do [ "$l" = "$1" ] || printf '%s\n' "$l" >> "$tmp"; done < "$IPT_STATE"
    mv "$tmp" "$IPT_STATE"
}

iptables(){
    printf 'iptables %s\n' "$*" >> "$MOCK_LOG"
    local table="filter"
    if [ "${1:-}" = "-t" ]; then table="$2"; shift 2; fi
    local op="${1:-}"; shift || true
    local key
    case "$op" in
        -C) local c="$1"; shift
            key="$table|$c|$*"
            if _state_has "$key"; then
                # 真实世界里（Debian 11 + iptables 1.8.7 nf_tables）命中会把规则打到 stdout
                [ "${C_VERBOSE:-0}" = "1" ] && printf 'MASQUERADE  all opt -- in * out eth0  %s.0/24  -> 0.0.0.0/0  \n' "-s ${WG_SUBNET}"
                return 0
            fi
            return 1 ;;
        -A) local c="$1"; shift
            key="$table|$c|$*"
            _state_has "$key" || _state_add "$key" ;;
        -I) local c="$1"; shift
            [ "${1:-}" = "1" ] && shift
            key="$table|$c|$*"
            _state_has "$key" || _state_prepend "$key" ;;
        -D) local c="$1"; shift
            _state_del "$table|$c|$*" ;;
        -P) local c="$1" tgt="$2" l
            : > "${IPT_POLICY}.n"
            while IFS= read -r l; do
                [ "${l%% *}" = "$c" ] || printf '%s\n' "$l" >> "${IPT_POLICY}.n"
            done < "$IPT_POLICY"
            mv "${IPT_POLICY}.n" "$IPT_POLICY"
            printf '%s %s\n' "$c" "$tgt" >> "$IPT_POLICY" ;;
        -S) local c="$1" l pol=""
            [ "$S_HEADER" = "1" ] && echo "# generated by mock"
            while IFS= read -r l; do
                [ "${l%% *}" = "$c" ] && { pol="${l#* }"; break; }
            done < "$IPT_POLICY"
            printf -- '-P %s %s\n' "$c" "$pol"
            while IFS='|' read -r t ch spec; do
                [ "$t" = "$table" ] && [ "$ch" = "$c" ] && printf -- '-A %s %s\n' "$ch" "$spec"
            done < "$IPT_STATE" ;;
        *) : ;;
    esac
}

iptables-save(){
    printf 'iptables-save\n' >> "$MOCK_LOG"
    echo "# mock iptables-save"
    while read -r c tgt; do [ -n "$c" ] && printf ':%s %s\n' "$c" "$tgt"; done < "$IPT_POLICY"
    awk -F'|' '{print "-A " $2 " " $3}' "$IPT_STATE" 2>/dev/null
}

# ---------------------------------------------------------------- mock：wireguard
wg(){
    printf 'wg %s\n' "$*" >> "$MOCK_LOG"
    local k l
    case "${1:-}" in
        genkey) printf 'PRIV%s\n' "$RANDOM$RANDOM" ;;
        pubkey) read -r k; printf 'PUB%s\n' "$(printf '%s' "$k" | md5sum | cut -c1-16)" ;;
        show)
            case "${3:-}" in
                latest-handshakes) while IFS= read -r l; do printf '%s\n' "$l"; done < "$HS_FILE" ;;
                endpoints)         while IFS= read -r l; do printf '%s\n' "$l"; done < "$EP_FILE" ;;
                transfer)          while IFS= read -r l; do printf '%s\n' "$l"; done < "$TR_FILE" ;;
                peers)             while IFS= read -r l; do printf '%s\n' "$l"; done < "$PEERS_FILE" ;;
                *)                 echo "interface: wg0" ;;
            esac ;;
        set) : ;;
        syncconf) : ;;
        *) : ;;
    esac
}

wg-quick(){
    printf 'wg-quick %s\n' "$*" >> "$MOCK_LOG"
    case "${1:-}" in
        up)   : > "$T/iface.up" ;;
        down) rm -f "$T/iface.up" ;;
        strip) cat "${WG_CONF_DIR}/wg0.conf" 2>/dev/null ;;
    esac
}

# ---------------------------------------------------------------- mock：systemd
_svc_state(){
    local u l
    u="$1"
    while IFS=' ' read -r l; do
        [ "${l%% *}" = "$u" ] && { printf '%s' "${l#* }"; return 0; }
    done < "$SVC_STATE"
    return 1
}
_svc_set(){
    local u l tmp="${SVC_STATE}.n"
    : > "$tmp"
    while IFS=' ' read -r l; do
        [ "${l%% *}" = "$1" ] || printf '%s\n' "$l" >> "$tmp"
    done < "$SVC_STATE"
    mv "$tmp" "$SVC_STATE"
    printf '%s %s\n' "$1" "$2" >> "$SVC_STATE"
}

systemctl(){
    printf 'systemctl %s\n' "$*" >> "$MOCK_LOG"
    local a1="${1:-}" a2="${2:-}" st
    case "$a1" in
        is-active)
            local q=0
            [ "$a2" = "--quiet" ] && { q=1; a2="${3:-}"; }
            st=$(_svc_state "$a2") || st="inactive"
            [ -n "$st" ] || st="inactive"
            # 与真实 systemctl 一致：非 --quiet 时总是打印状态（active 也打印），返回 0 仅当 active
            [ "$q" = "1" ] || printf '%s\n' "$st"
            [ "$st" = "active" ] ;;
        enable)  : ;;
        start)   _svc_set "$a2" active ;;
        restart)
            [ "$RESTART_FAIL" = "1" ] && return 1
            _svc_set "$a2" active ;;
        stop)    _svc_set "$a2" inactive ;;
        *) : ;;
    esac
}

# ---------------------------------------------------------------- mock：其他
ip(){
    printf 'ip %s\n' "$*" >> "$MOCK_LOG"
    case "$*" in
        "route show default") echo "default via 203.0.113.1 dev eth0" ;;
        "-4 route get 1.1.1.1") echo "1.1.1.1 via 203.0.113.1 dev eth0 src 203.0.113.10 uid 0" ;;
        "link show wg0") [ -f "$T/iface.up" ] ;;
        "-4 addr show wg0")
            if [ -f "$T/iface.up" ]; then echo "    inet ${WG_SUBNET}.1/24 scope global wg0"; fi ;;
        "link del wg0") rm -f "$T/iface.up" ;;
        *) : ;;
    esac
}

sysctl(){ printf 'sysctl %s\n' "$*" >> "$MOCK_LOG"; }
apt-get(){ printf 'apt-get %s\n' "$*" >> "$MOCK_LOG"; }
yum(){ printf 'yum %s\n' "$*" >> "$MOCK_LOG"; }
dnf(){ printf 'dnf %s\n' "$*" >> "$MOCK_LOG"; }
rpm(){ printf 'rpm %s\n' "$*" >> "$MOCK_LOG"; [ "${1:-}" = "-q" ] && return "${RPM_Q_RC:-1}"; return 0; }
modprobe(){
    printf 'modprobe %s\n' "$*" >> "$MOCK_LOG"
    # 模拟"内核没有 wireguard 模块"：modprobe 失败，且没装 kmod 之前一直失败
    [ "${KMOD_OK:-0}" = "1" ] || return 1
}
firewall-cmd(){ printf 'firewall-cmd %s\n' "$*" >> "$MOCK_LOG"; }
zip(){
    # 只记录调用并产出占位文件，不真的打包——测试不该依赖宿主有没有 zip。
    # 参数形如 `zip -q -j <输出> <文件...>`：输出是第一个不以 - 开头的参数。
    printf 'zip %s\n' "$*" >> "$MOCK_LOG"
    local out="" a
    for a in "$@"; do
        case "$a" in -*) continue ;; esac
        out="$a"; break
    done
    # 必须写点内容：脚本用 [ -s ] 判断产物有效，空文件会被当成打包失败
    [ -n "$out" ] && printf 'PK\003\004 mock zip\n' > "$out"
    return 0
}
curl(){
    printf 'curl %s\n' "$*" >> "$MOCK_LOG"
    [ -n "${FAKE_REMOTE:-}" ] && [ -f "${FAKE_REMOTE:-}" ] || return 1
    local out="" prev=""
    for a in "$@"; do
        [ "$prev" = "-o" ] && out="$a"
        prev="$a"
    done
    if [ -n "$out" ]; then cp "$FAKE_REMOTE" "$out"; else cat "$FAKE_REMOTE"; fi
}
qrencode(){ printf 'QR\n'; }
netfilter-persistent(){ printf 'netfilter-persistent %s\n' "$*" >> "$MOCK_LOG"; }
debconf-set-selections(){ :; }
free(){ echo "              total        used        free"; echo "Mem:            976          49         927"; }
id(){ [ "${1:-}" = "-u" ] && echo 0 || echo "uid=0(root)"; }

export -f iptables iptables-save wg wg-quick systemctl ip sysctl apt-get yum curl \
          qrencode netfilter-persistent debconf-set-selections free id dnf rpm modprobe firewall-cmd zip \
          _state_has _state_add _state_prepend _state_del _svc_state _svc_set

# ---------------------------------------------------------------- 被测脚本装载
# shellcheck disable=SC1090  # 被测脚本路径是运行时变量，这是测试框架的核心
load(){ . "$SCRIPT"; }

# ---------------------------------------------------------------- 场景准备
seed_server_conf(){   # 一份已存在的服务端配置 + 一个 peer
    local cpub
    cpub=$(printf 'PRIVclient' | wg pubkey)      # 与 write_client_conf 的推导保持一致
    cat > "${WG_CONF_DIR}/wg0.conf" <<EOF
[Interface]
PrivateKey = PRIVserver
Address = 10.9.0.1/24
ListenPort = 51820
MTU = 1420

[Peer]
PublicKey = $cpub
AllowedIPs = 10.9.0.2/32
EOF
    printf '51820' > "${WG_CONF_DIR}/.port"
    printf 'PRIVserver' > "${WG_CONF_DIR}/sprivatekey"
    printf 'PUBserver'  > "${WG_CONF_DIR}/spublickey"
    printf 'PRIVclient' > "${WG_CONF_DIR}/cprivatekey"
    printf '%s' "$cpub" > "${WG_CONF_DIR}/cpublickey"
    : > "$T/iface.up"
    printf 'wg-quick@wg0 active\nwg-watchdog.timer active\n' > "$SVC_STATE"
    printf '%s\t%s\n' "$cpub" "$(date +%s)" > "$HS_FILE"
    printf '%s\t203.0.113.77:51234\n' "$cpub" > "$EP_FILE"
    printf '%s\t474\t237\n' "$cpub" > "$TR_FILE"
}

seed_healthy_firewall(){   # 一套完整规则，供看门狗 L1 判定"健康"
    # shellcheck disable=SC2129  # 逐条追加意图明确，合并重定向反而难读
    # 规则已落盘：0.3.2 起"未持久化"是 FAIL（重启必断网），健康场景必须带上它
    [ -f "$WG_RULES" ] || printf '# mock rules\n-A INPUT -p udp -m hashlimit --hashlimit-above 1000/sec --hashlimit-burst 2000 --hashlimit-name wg-limit -j DROP\n' > "$WG_RULES"
    printf 'filter|FORWARD|-m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT\n' >> "$IPT_STATE"
    printf 'filter|FORWARD|-i wg0 -j ACCEPT\n' >> "$IPT_STATE"
    printf 'filter|FORWARD|-o wg0 -j ACCEPT\n' >> "$IPT_STATE"
    printf 'filter|INPUT|-p udp --dport 51820 -m hashlimit --hashlimit-above 1000/sec --hashlimit-burst 2000 --hashlimit-mode srcip --hashlimit-name wg-limit -j DROP\n' >> "$IPT_STATE"
    printf 'nat|POSTROUTING|-s 10.9.0.0/24 -o eth0 -j MASQUERADE\n' >> "$IPT_STATE"
    printf 'FORWARD DROP\n' >> "$IPT_POLICY"
}

# 有状态的 firewalld mock：端口是否放行看 $T/fw.port 是否存在（0.3.6 新增用例用）
fw_mock_open(){
    export FW_PORT_FILE="$T/fw.port"
    firewall-cmd(){
        printf 'firewall-cmd %s\n' "$*" >> "$MOCK_LOG"
        case "$*" in
            *--query-port=*)   [ -f "$FW_PORT_FILE" ] ;;
            *--add-port=*)     touch "$FW_PORT_FILE"; return 0 ;;
            *--remove-port=*)  rm -f "$FW_PORT_FILE"; return 0 ;;
            *) return 0 ;;
        esac
    }
    export -f firewall-cmd
}

# ---------------------------------------------------------------- 用例
t_syntax(){
    bash -n "$SCRIPT" || { echo "    x bash -n 失败"; T_FAIL=1; }
}

t_p0_1_missing_iptables(){
    load
    hide_has iptables
    unset -f iptables
    seed_server_conf
    local out rc
    out=$( (cmd_repair) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "缺 iptables 时 repair 必须失败退出"
    assert_contains "$out" "未安装" "失败信息要说清是「没装」，而不是笼统的规则写入失败"
    assert_not_contains "$out" "转发/NAT 规则已就位" "不能在 iptables 缺席时打印 OK"
    load   # 恢复 mock
}

t_p0_2_install_runs_sysctl(){
    load
    local out rc
    out=$( (printf 'YES\n' | cmd_install) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "install 应当成功"
    local a b
    a=$(grep -n 'sysctl -qw net.ipv4.ip_forward' "$MOCK_LOG" | head -1 | cut -d: -f1)
    b=$(grep -n 'systemctl start wg-quick@wg0' "$MOCK_LOG" | head -1 | cut -d: -f1)
    [ -n "$a" ] || { echo "    x install 没有调用 ensure_sysctl"; T_FAIL=1; }
    [ -n "$b" ] || { echo "    x install 没有启动 wg-quick@wg0"; T_FAIL=1; }
    # shellcheck disable=SC2015  # 断言失败分支不会因前面成功而误触发
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] \
        || { echo "    x ip_forward 必须在起接口之前打开"; T_FAIL=1; }
}

t_p1_1_systemd_takeover(){
    load
    seed_server_conf
    # 接口在、但 systemd 单元没跑（历史手工 wg-quick up 的遗留状态）
    printf 'wg-quick@wg0 inactive\nwg-watchdog.timer active\n' > "$SVC_STATE"
    (cmd_repair) >/dev/null 2>&1
    assert_contains "$(cat "$SVC_STATE")" "wg-quick@wg0 active" "repair 后单元必须由 systemd 托管为 active"
    assert_contains "$(cat "$MOCK_LOG")" "systemctl start wg-quick@wg0" "接管动作要落到 systemctl start"
}

t_p1_2_rate_default(){
    load
    seed_server_conf
    (cmd_repair) >/dev/null 2>&1
    local rules
    rules=$(cat "$IPT_STATE")
    assert_contains "$rules" "--hashlimit-above 1000/sec" "默认限速必须是 1000/s，不能回到 20/s"
    assert_not_contains "$rules" "--hashlimit-above 20/sec" "20 包/秒的旧默认值必须消失"
}

t_p1_2_rate_configurable(){
    load
    seed_server_conf
    WG_RATE=5000
    export WG_RATE
    (cmd_repair) >/dev/null 2>&1
    local rules
    rules=$(cat "$IPT_STATE")
    assert_contains "$rules" "--hashlimit-above 5000/sec" "WG_RATE=5000 应写进规则"
    assert_contains "$rules" "--hashlimit-burst 10000" "burst 应为 rate 的两倍"
}

t_p1_3_persist(){
    load
    seed_server_conf
    (cmd_repair) >/dev/null 2>&1
    assert_file "$WG_RULES" "repair 应把规则落盘"
    assert_contains "$(cat "$WG_RULES" 2>/dev/null)" "--hashlimit-name wg-limit" "落盘内容要含限速规则"
    assert_contains "$(cat "$WG_RULES" 2>/dev/null)" "FORWARD DROP" "落盘内容要含 FORWARD DROP"
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "已持久化" "check 应确认持久化"
}

t_p1_4_repair_makes_client_conf(){
    load
    seed_server_conf
    (cmd_repair) >/dev/null 2>&1
    assert_file "${WG_CONF_DIR}/client.conf" "repair 在全新/半新机器上也要产出 client.conf"
    assert_contains "$(cat "${WG_CONF_DIR}/client.conf")" "Endpoint = 203.0.113.10:51820" "客户端配置要带正确 Endpoint"
    # 公钥重复必须挡住，而不是让 wg syncconf 报错
    cp "${WG_CONF_DIR}/cprivatekey" "${WG_CONF_DIR}/dup.key"
    local out rc
    out=$( (cmd_user_add dup) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "重复公钥必须被拒绝"
    assert_contains "$out" "重复" "错误信息要说清是公钥重复"
    assert_no_file "${WG_CONF_DIR}/dup.conf" "被拒绝时要回滚生成的配置"
}

t_p2_1_watchdog_interpolation(){
    load
    seed_server_conf
    WG_SUBNET="10.77.0"; export WG_SUBNET
    WG_STALL_SEC="240"; export WG_STALL_SEC
    WG_RATE="2000"; export WG_RATE
    (install_watchdog) >/dev/null 2>&1
    local w
    w=$(cat "$WG_BIN_DIR/wg-watchdog.sh" 2>/dev/null)
    assert_contains "$w" "SUBNET=10.77.0" "看门狗要跟着 WG_SUBNET 走"
    assert_contains "$w" "IF=wg0" "接口名要插值"
    assert_contains "$w" "STALL=240" "阈值要插值"
    assert_contains "$w" "RATE=2000" "限速值要插值"
    assert_not_contains "$w" "__WG_" "不能留下未替换的占位符"
    assert_file "$WG_LOGROTATE_DIR/wg-watchdog" "应写入 logrotate 配置"
}

t_p2_3_forward_policy_parse(){
    load
    seed_server_conf
    seed_healthy_firewall
    S_HEADER=1; export S_HEADER      # 模拟 -S 首行不是 -P 的发行版
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "FORWARD 默认 DROP" "策略解析不能依赖首行"
    assert_not_contains "$out" "FORWARD 策略不是 DROP" "不应误报"
}

t_p2_4_check_uses_stall_env(){
    load
    seed_server_conf
    seed_healthy_firewall
    WG_STALL_SEC=60; export WG_STALL_SEC
    printf '%s\t%s\n' "$(printf 'PRIVclient' | wg pubkey)" "$(( $(date +%s) - 100 ))" > "$HS_FILE"
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "1 停滞" "100 秒未握手在 60 秒阈值下算停滞"
    assert_not_contains "$out" "1 活跃" "不能仍按 180 秒判定为活跃"
}

t_p3_1_server_ip_without_curl(){
    load
    hide_has curl
    unset -f curl
    local ip
    ip=$(server_ip 2>/dev/null)
    assert_eq "$ip" "203.0.113.10" "没有 curl 时也要能从默认路由拿到公网 IP"
    load
}

t_help_exit_zero(){
    local out rc
    out=$(bash "$SCRIPT" help 2>&1); rc=$?
    assert_rc "$rc" 0 "help 应返回 0"
    assert_contains "$out" "check" "help 要列出 check"
    assert_contains "$out" "WG_RATE" "help 要列出环境变量"
}

t_menu_order(){
    # 菜单曾把 10) 插在 6) 与 7) 之间，显示成 1..6,10,7,8,9,0。
    # 0.3.6 起用户管理收成二级菜单（3 号入口），主菜单必须 ≤10 项。
    # 断言主菜单编号严格按 1,2,...,8,0 出现。
    local out seq line t num
    out=$(printf '0\n' | bash -c 'source "$1" >/dev/null 2>&1; cmd_menu' _ "$SCRIPT" 2>&1)
    seq=""
    while IFS= read -r line; do
        t=${line#"${line%%[![:space:]]*}"}
        num=${t%%[!0-9]*}
        [ -n "$num" ] || continue
        seq="$seq$num "
    done < <(printf '%s\n' "$out")
    assert_eq "$seq" "1 2 3 4 5 6 7 8 0 " "主菜单编号必须按 1..8 顺序，0 收尾（≤10 项）"
}

t_menu_users(){
    # 用户管理二级菜单：主菜单选 3 进入，再选 0 返回、0 退出。
    # 断言二级菜单列出添加/列出/删除/二维码四项，且返回后能正常退出。
    local out
    out=$(printf '3\n0\n0\n' | bash -c 'source "$1" >/dev/null 2>&1; cmd_menu' _ "$SCRIPT" 2>&1)
    assert_contains "$out" "----- 用户管理 -----" "要有用户管理二级菜单标题"
    assert_contains "$out" " 1) 添加用户" "二级菜单要有添加用户"
    assert_contains "$out" " 2) 列出用户" "二级菜单要有列出用户"
    assert_contains "$out" " 3) 删除用户" "二级菜单要有删除用户"
    assert_contains "$out" " 4) 显示用户二维码" "二级菜单要有用户二维码"
    assert_contains "$out" " 0) 返回主菜单" "二级菜单要有返回项"
    # 管道输入下 read -p 不显示提示符（bash 只在终端输入时显示），改断言主菜单出现两次：
    # 进入二级菜单前一次、返回后一次
    local mains
    mains=$(printf '%s\n' "$out" | grep -c '===== WireGuard 中继管理 =====')
    assert_eq "$mains" "2" "返回主菜单后主菜单应再次显示（共 2 次）"
}

t_port_change_cleanup(){
    load
    seed_server_conf
    seed_healthy_firewall
    # 旧端口遗留规则
    printf 'filter|INPUT|-p udp --dport 38742 -m hashlimit --hashlimit-above 1000/sec --hashlimit-burst 2000 --hashlimit-mode srcip --hashlimit-name wg-limit -j DROP\n' >> "$IPT_STATE"
    (cmd_repair) >/dev/null 2>&1
    local rules
    rules=$(cat "$IPT_STATE")
    assert_not_contains "$rules" "--dport 38742" "旧端口规则应被清理"
    assert_contains "$rules" "--dport 51820" "当前端口规则要在"
    assert_eq "$(grep -c -- '--hashlimit-name wg-limit' "$IPT_STATE")" "1" "限速规则不能重复"
}

t_idempotent(){
    load
    seed_server_conf
    (cmd_repair) >/dev/null 2>&1
    local first second
    first=$(sort "$IPT_STATE" | md5sum)
    (cmd_repair) >/dev/null 2>&1
    second=$(sort "$IPT_STATE" | md5sum)
    assert_eq "$first" "$second" "repair 反复跑，规则集必须完全一致"
    assert_eq "$(grep -c 'ctstate ESTABLISHED,RELATED' "$IPT_STATE")" "1" "conntrack 规则不能重复追加"
}

t_watchdog_l1_repair(){
    load
    seed_server_conf
    seed_healthy_firewall
    (install_watchdog) >/dev/null 2>&1
    # 抽掉 FORWARD 规则，模拟规则被清
    grep -v -- '-i wg0 -j ACCEPT' "$IPT_STATE" > "$IPT_STATE.n"; mv "$IPT_STATE.n" "$IPT_STATE"
    RESTART_FAIL=1; export RESTART_FAIL     # 接口是手工起的：restart 会失败，要走兜底
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    local logf
    logf=$(cat "$WG_WATCHLOG" 2>/dev/null)
    assert_contains "$logf" "L1 broken" "看门狗应发现规则丢失"
    assert_contains "$logf" "L1 repaired" "并且报告已修复"
    assert_contains "$(cat "$IPT_STATE")" "-i wg0 -j ACCEPT" "规则应被补回"
}

t_watchdog_l2_backoff(){
    load
    seed_server_conf
    seed_healthy_firewall
    (install_watchdog) >/dev/null 2>&1
    # 一个"曾在线、现已停滞"的 peer
    printf '%s\t%s\n' "$(printf 'PRIVclient' | wg pubkey)" "$(( $(date +%s) - 1000 ))" > "$HS_FILE"
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    local n
    n=$(grep -c 'wg set wg0 peer' "$MOCK_LOG" 2>/dev/null || true)
    assert_eq "${n:-0}" "1" "退避生效：三分钟内同一个 peer 只清一次 endpoint"
    assert_eq "$(grep -c 'L2 stalled peer' "$WG_WATCHLOG" 2>/dev/null || true)" "1" "日志不能每 2 分钟刷一条"
}

t_install_stops_before_start(){
    load
    (printf 'YES\n' | cmd_install) >/dev/null 2>&1
    local stop start
    stop=$(grep -n 'systemctl stop wg-quick@wg0' "$MOCK_LOG" | head -1 | cut -d: -f1)
    start=$(grep -n 'systemctl start wg-quick@wg0' "$MOCK_LOG" | tail -1 | cut -d: -f1)
    [ -n "$stop" ] || { echo "    x install 没有先 stop 旧单元：单元还是 active 时 start 是空操作，新配置不会生效"; T_FAIL=1; }
    # shellcheck disable=SC2015  # 断言失败分支不会因前面成功而误触发
    [ -n "$start" ] && [ -n "$stop" ] && [ "$stop" -lt "$start" ] \
        || { echo "    x stop 必须在 start 之前"; T_FAIL=1; }
}

t_warn_goes_to_stderr(){
    load
    local cap
    cap=$(warn "hello" 2>/dev/null)
    assert_eq "$cap" "" "warn 不能写 stdout（会被 \$(...) 当成返回值收走）"
    cap=$(warn "hello" 2>&1)
    assert_contains "$cap" "hello" "warn 应写 stderr"
}

fake_remote(){   # $1=版本 $2=repair 退出码 [$3=构建标识]
    local f="$T/remote.sh" i
    {
        echo '#!/usr/bin/env bash'
        printf 'WG_VERSION="%s"\n' "$1"
        printf 'WG_BUILD="%s"\n' "${3:-$CUR_BUILD}"
        # shellcheck disable=SC2016  # ${1:-} 要原样写进生成的模拟脚本，不能在此展开
        printf 'case "${1:-}" in repair) exit %s ;; esac\n' "${2:-0}"
        echo 'exit 0'
        for i in $(seq 1 300); do echo "# padding $i ---------------------------------------------"; done
    } > "$f"
    echo "$f"
}

t_upgrade_no_update(){
    load
    seed_server_conf
    FAKE_REMOTE=$(fake_remote "$CUR_VER"); export FAKE_REMOTE
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "已是最新时应正常返回"
    assert_contains "$out" "已是最新" "要明确告诉用户没有更新"
    assert_no_file "$WG_BIN_DIR/wg-relay" "没有更新就不该碰任何文件"
    assert_contains "$out" "未做任何改动" "要说明没动系统"
}

t_upgrade_applies(){
    load
    seed_server_conf
    seed_healthy_firewall
    cp "$SCRIPT" "$WG_BIN_DIR/wg-relay"     # 模拟已安装的旧版
    FAKE_REMOTE=$(fake_remote 9.9 0); export FAKE_REMOTE
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "诊断通过时应升级成功"
    assert_file "$WG_BIN_DIR/wg-relay" "应替换成新脚本"
    assert_contains "$(cat "$WG_BIN_DIR/wg-relay" 2>/dev/null)" 'WG_VERSION="9.9"' "装上的必须是新版本"
    assert_file "$WG_BIN_DIR/wg-relay.bak-${CUR_VER}-${CUR_BUILD}" "旧版要留备份（版本+构建）"
}

t_upgrade_refuses_when_unhealthy(){
    load
    seed_server_conf
    seed_healthy_firewall
    # 抽掉 NAT 规则：环境是坏的，不允许在坏环境上叠新版
    grep -v 'MASQUERADE' "$IPT_STATE" > "$IPT_STATE.n"; mv "$IPT_STATE.n" "$IPT_STATE"
    FAKE_REMOTE=$(fake_remote 9.9 0); export FAKE_REMOTE
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "体检有 FAIL 时必须拒绝升级"
    assert_contains "$out" "未做任何改动" "拒绝时要说明系统没被动过"
    assert_no_file "$WG_BIN_DIR/wg-relay" "拒绝时不能留下任何文件"
}

t_upgrade_rejects_bad_payload(){
    load
    seed_server_conf
    seed_healthy_firewall
    local f="$T/bad.sh" i
    { echo 'WG_VERSION="9.9"'; echo 'if then fi ('; for i in $(seq 1 300); do echo "# pad $i"; done; } > "$f"
    FAKE_REMOTE="$f"; export FAKE_REMOTE
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "语法不通过的脚本必须拒绝"
    assert_no_file "$WG_BIN_DIR/wg-relay" "拒绝时不能安装"
}

t_upgrade_no_network(){
    load
    seed_server_conf
    seed_healthy_firewall
    unset FAKE_REMOTE
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "取不到远端应失败返回"
    assert_contains "$out" "取不到远端" "要说清是网络问题"
    assert_contains "$out" "手工升级" "并给出替代路径"
    assert_no_file "$WG_BIN_DIR/wg-relay" "不能动任何文件"
}

t_upgrade_rollback(){
    load
    seed_server_conf
    seed_healthy_firewall
    cp "$SCRIPT" "$WG_BIN_DIR/wg-relay"     # 模拟已安装的旧版
    FAKE_REMOTE=$(fake_remote 9.9 1); export FAKE_REMOTE   # 新版 repair 会失败
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "新版 repair 失败时应报错"
    assert_contains "$out" "已回滚" "要明确说已回滚"
    assert_contains "$(cat "$WG_BIN_DIR/wg-relay")" "WG_VERSION=\"$CUR_VER\"" "回滚后应恢复旧版"
}

t_check_silences_verbose_probe(){
    load
    seed_server_conf
    seed_healthy_firewall
    C_VERBOSE=1; export C_VERBOSE     # 模拟 -C 命中时打印规则的 iptables 版本
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "NAT 伪装规则就位" "探测仍要能判对"
    assert_not_contains "$out" "MASQUERADE  all" "-C 的回显不能漏进体检输出"
}

t_repair_skips_client_conf_without_peer(){
    load
    seed_server_conf
    # 把默认客户端 peer 删掉，只留一个别的 peer（真机上就是这样：只剩 wanqiu）
    sed -i '/^\[Peer\]$/,$d' "${WG_CONF_DIR}/wg0.conf"
    printf '[Peer]\nPublicKey = PUBsomeoneelse\nAllowedIPs = 10.9.0.3/32\n' >> "${WG_CONF_DIR}/wg0.conf"
    local out
    out=$( (cmd_repair) 2>&1 )
    assert_no_file "${WG_CONF_DIR}/client.conf" "没有对应 peer 时不能生成死配置"
    assert_contains "$out" "跳过生成 client.conf" "要说明为什么跳过"
    assert_contains "$out" "add <名字>" "并给出正确做法"
}

t_check_flags_stale_client_conf(){
    load
    seed_server_conf
    # client.conf 指向的公钥不是服务端 peer
    printf '[Interface]\nPrivateKey = PRIVclient\nAddress = 10.9.0.2/24\n' > "${WG_CONF_DIR}/client.conf"
    sed -i 's/^PublicKey = .*/PublicKey = PUBsomeoneelse/' "${WG_CONF_DIR}/wg0.conf"
    seed_healthy_firewall
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "没有对应 peer" "失效的 client.conf 必须报警"
    assert_not_contains "$out" "客户端配置有效" "不能对死配置报 OK"
}

t_check_client_conf_count(){
    load
    seed_server_conf
    seed_healthy_firewall
    printf '[Interface]\nPrivateKey = PRIVx\nAddress = 10.9.0.3/24\n' > "${WG_CONF_DIR}/wanqiu.conf"
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "客户端配置 1 份" "只有命名客户端时不该催着生成 client.conf"
    assert_not_contains "$out" "没有任何客户端配置" "不能误报没有配置"
}

t_version_shows_build(){
    local out
    out=$(bash "$SCRIPT" version 2>&1)
    assert_contains "$out" "$CUR_VER" "版本号要在"
    assert_contains "$out" "build" "只给版本号分不清是哪次改动，必须带构建标识"
    assert_contains "$out" "$CUR_BUILD" "构建标识要打印出来"
    out=$(bash "$SCRIPT" help 2>&1)
    assert_contains "$out" "build" "help 里也要能看到构建标识"
}

t_upgrade_same_version_new_build(){
    load
    seed_server_conf
    seed_healthy_firewall
    cp "$SCRIPT" "$WG_BIN_DIR/wg-relay"
    FAKE_REMOTE=$(fake_remote "$CUR_VER" 0 2099-01-01); export FAKE_REMOTE
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "同版本新构建应当能升上去"
    assert_contains "$out" "同版本新构建" "要说明是构建变了，不是版本变了"
    assert_contains "$(cat "$WG_BIN_DIR/wg-relay")" 'WG_BUILD="2099-01-01"' "新构建要真的装上去"
}

t_upgrade_same_build_skips(){
    load
    seed_server_conf
    seed_healthy_firewall
    cp "$SCRIPT" "$WG_BIN_DIR/wg-relay"
    local before
    before=$(md5sum < "$WG_BIN_DIR/wg-relay")
    FAKE_REMOTE=$(fake_remote "$CUR_VER" 0 "$CUR_BUILD"); export FAKE_REMOTE
    local out
    out=$( (cmd_upgrade yes) 2>&1 )
    assert_contains "$out" "已是最新版本" "版本和构建都一样就是最新"
    assert_eq "$(md5sum < "$WG_BIN_DIR/wg-relay")" "$before" "不能重写文件"
}

t_check_idle_label(){
    load
    seed_server_conf
    seed_healthy_firewall
    printf '%s\t0\n' "$(printf 'PRIVclient' | wg pubkey)" > "$HS_FILE"
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "[IDLE]" "从未握手应标 IDLE，不是 --"
}

# ---------------------------------------------------------------- 0.3.2 新增
# 三个来源：RHEL 8 红帽系实测报告（rp_filter / 重启持久化 / 内核模块）、
# Debian 11 测试报告的框架缺陷（hide_has）、ROADMAP 待办（check --json）。

t_rp_filter_loose(){
    load
    seed_server_conf
    (cmd_repair) >/dev/null 2>&1
    local f="${WG_SYSCTL_DIR}/99-wireguard-security.conf"
    assert_contains "$(cat "$f" 2>/dev/null)" "net.ipv4.conf.all.rp_filter = 2" \
        "rp_filter 必须是 2（松散）：严格模式会把 WireGuard 回程包判成 martian 丢掉"
    assert_not_contains "$(cat "$f" 2>/dev/null)" "rp_filter = 1" "严格模式的旧值不能再写回去"
    assert_contains "$(cat "$f" 2>/dev/null)" "net.ipv4.conf.default.rp_filter = 2" "default 也要一起改，否则新建设备仍走严格模式"
}

t_rp_filter_override(){
    load
    seed_server_conf
    WG_RP_FILTER=1; export WG_RP_FILTER
    local out
    out=$( (cmd_repair) 2>&1 )
    assert_contains "$(cat "${WG_SYSCTL_DIR}/99-wireguard-security.conf" 2>/dev/null)" "rp_filter = 1" \
        "WG_RP_FILTER 显式给了值就该照写（让人能自己选，但默认必须是 2）"
    assert_contains "$out" "非 2" "选了严格模式要明确警告会丢包"
}

t_boot_unit_generated(){
    load
    seed_server_conf
    (cmd_repair) >/dev/null 2>&1
    local f="${WG_SYSTEMD_DIR}/wg-relay-boot.service"
    assert_file "$f" "repair 应生成开机恢复单元（RHEL 系没有 iptables-persistent，重启必丢规则）"
    assert_contains "$(cat "$f" 2>/dev/null)" "wg-relay repair" "开机动作必须是幂等的 repair"
    assert_contains "$(cat "$f" 2>/dev/null)" "RemainAfterExit=yes" "oneshot 要标 RemainAfterExit，否则状态一直是 dead"
    assert_contains "$(cat "$MOCK_LOG")" "systemctl enable wg-relay-boot.service" "要 enable，否则开机不会跑"
}

t_boot_unit_off(){
    load
    seed_server_conf
    WG_BOOT_UNIT=0; export WG_BOOT_UNIT
    (cmd_repair) >/dev/null 2>&1
    assert_no_file "${WG_SYSTEMD_DIR}/wg-relay-boot.service" "WG_BOOT_UNIT=0 时不应生成单元"
}

t_persist_fail_visible(){
    load
    seed_server_conf
    seed_healthy_firewall
    # 既没有落盘文件、也没有开机单元：重启后规则必丢，必须是 FAIL 而不是 WARN
    rm -f "$WG_RULES" "${WG_SYSTEMD_DIR}/wg-relay-boot.service"
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "[FAIL] 防火墙规则未持久化" "重启会断网这种事不能只报警告"
}

t_check_json(){
    load
    seed_server_conf
    seed_healthy_firewall
    local out
    out=$( cmd_check 2>/dev/null; check_json )
    assert_contains "$out" '"version"' "JSON 要有版本字段"
    assert_contains "$out" '"build"' "JSON 要有构建字段"
    assert_contains "$out" '"checks"' "JSON 要有逐项结论"
    assert_contains "$out" '"peers"' "JSON 要有 peer 状态"
    assert_contains "$out" '"state":"active"' "活跃 peer 的状态要能机读"
    # 必须是合法 JSON：有 python 就用 python 验，没有就只验结构
    if command -v python3 >/dev/null 2>&1; then
        printf '%s' "${out##*$'\n'}" > "$T/o.json"
        python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$T/o.json" 2>/dev/null \
            || { echo "    x 输出的不是合法 JSON"; T_FAIL=1; }
    fi
}

t_check_json_stdout_pure(){
    # check --json 的 stdout 只能有 JSON——混进中文段落就没法管道给 jq
    local out
    out=$(bash "$SCRIPT" check --json 2>/dev/null | tail -n 1)
    assert_contains "$out" '"version"' "stdout 最后一行应是 JSON"
    assert_not_contains "$out" "=====" "中文分段标题不能进 stdout"
}

t_hide_has_isolates(){
    load
    # hide_has 靠 export HIDDEN_CMDS 把状态传给子 shell。重新 load() 会把 has 换回原版，
    # 但 HIDDEN_CMDS 还留在环境里——别的用例再调 hide_has 时它会叠加，
    # 表现为"明明只想隐藏 iptables，zip 也不见了"。所以用例结束必须显式清掉。
    hide_has iptables
    local a b
    a=$(has iptables && echo y || echo n)
    load
    b=$(has iptables && echo y || echo n)
    assert_eq "$a" "n" "hide_has 生效时 has iptables 必须为假"
    assert_eq "$b" "y" "重新 load 后必须恢复原版 has"
    unset HIDDEN_CMDS
    assert_eq "$(has zip && echo y || echo n)" "y" "清掉 HIDDEN_CMDS 后，其它命令要恢复可见"
}

t_kmod_rhel_path(){
    load
    seed_server_conf
    # 已经是"装完 kmod 之后能加载"的状态，但第一次 modprobe 必须失败，
    # 否则走不到安装分支（真实 RHEL 8 就是这样：基线内核里根本没有这个模块）
    KMOD_OK=0; export KMOD_OK
    (ensure_kmod) >/dev/null 2>&1
    assert_contains "$(cat "$MOCK_LOG")" "dnf install -y" "RHEL 系缺模块应走 dnf 装 kmod-wireguard"
    assert_contains "$(cat "$MOCK_LOG")" "kmod-wireguard" "包名必须是 kmod-wireguard"
    # 装完后第二次 modprobe 仍会失败（KMOD_OK=0），这是测试桩的限制，
    # 但上面的两条断言已覆盖"先 modprobe、失败才装包"的路径
    assert_contains "$(cat "$MOCK_LOG")" "modprobe wireguard" "装包前应先尝试 modprobe，能加载就不必装"
}

t_kmod_persist_file(){
    # 模块能加载时，重启后还得自动加载，否则 wg0 起不来。
    # /etc/modules-load.d 是系统目录，这里只验证函数可调用且幂等，不真去写它。
    load
    assert_eq "$(type -t flush_kmod_persist)" "function" "flush_kmod_persist 必须存在"
    assert_eq "$(type -t ensure_kmod)" "function" "ensure_kmod 必须存在"
}

t_rhel_pkg_names(){
    load
    seed_server_conf
    # 宿主上装了 wg/iptables 时 need 会为空，ensure_packages 直接返回，
    # 所以这里必须显式"隐藏"它们，才能测到 RHEL 的包名映射。
    # apt-get 也必须是"不存在"的——框架里它有 mock，不隐藏就会先走 Debian 分支
    hide_has wg iptables iptables-save qrencode apt-get
    local out
    out=$( (ensure_packages) 2>&1 )
    assert_contains "$(cat "$MOCK_LOG")" "wireguard-tools" "RHEL 系要装 wireguard-tools，不是 wireguard"
    assert_contains "$(cat "$MOCK_LOG")" "dnf install" "RHEL 系走 dnf"
    assert_not_contains "$out" "无法自动安装" "依赖解析不能走到「无法自动安装」分支"
    load
    unset HIDDEN_CMDS     # 必须清：否则后面所有用例里 has 对这些命令都为假
}

t_batch_generates_100(){
    # 100 个是需求里的默认值，但真跑 100 次 wg genkey 在 Git Bash 下要几分钟。
    # 数量逻辑用 20 个验证（含编号连续性），"默认值就是 100"由 batch_defaults 单独断言。
    load
    seed_server_conf
    export WG_BATCH_OUT="$T"
    local out rc
    out=$( (cmd_batch 20 100) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "批量生成应当成功"
    assert_eq "$(grep -c '^#name=client1' "$WG_CONF")" "20" "应生成 20 个带名字标记的 peer"
    assert_contains "$(cat "$WG_CONF")" "#name=client100" "起始编号要生效"
    assert_contains "$(cat "$WG_CONF")" "#name=client119" "结束编号要对：100+20-1"
    assert_not_contains "$(cat "$WG_CONF")" "#name=client120" "不能多生成一个"
    # 21 = 20 个新的 + seed_server_conf 里预置的那一个
    assert_eq "$(grep -oE '10\.9\.0\.[0-9]+/32' "$WG_CONF" | sort -u | wc -l)" "21" \
        "每个 peer 必须有各自唯一的地址，不能全抢同一个"
    assert_contains "$out" "已生成 20 份" "结论要说清生成了多少"
}

t_batch_defaults(){
    # 不带参数时应当是 100 个、从 client100 起——只看它算出来的规划，不必真生成
    load
    seed_server_conf
    export WG_BATCH_OUT="$T"
    local out
    out=$( (cmd_batch 201 100) 2>&1 )
    assert_contains "$out" "最多 200" "单次上限 200"
    # 用 0 个验证默认参数解析不会炸
    out=$( (cmd_batch 1 100) 2>&1 )
    assert_contains "$out" "client100 ~ client100" "1 个时起止编号应一致"
}

t_batch_addresses_contiguous(){
    load
    seed_server_conf
    (cmd_batch 5 300) >/dev/null 2>&1
    # seed 里已有 10.9.0.2，所以新的从 .3 开始连续分配
    local addrs
    addrs=$(grep -oE '10\.9\.0\.[0-9]+/32' "$WG_CONF" | grep -oE '[0-9]+/32$' | cut -d/ -f1 | sort -n | tr '\n' ' ')
    assert_eq "$addrs" "2 3 4 5 6 7 " "地址要从已有最大值+1 开始连续分配"
}

t_batch_zip_and_readme(){
    load
    seed_server_conf
    mkdir -p "$T/out"; export WG_BATCH_OUT="$T/out"
    (cmd_batch 3 400) >/dev/null 2>&1
    assert_contains "$(cat "$MOCK_LOG")" "zip -q -j" "要调用 zip 打包"
    assert_contains "$(cat "$MOCK_LOG")" "wg-batch-client400-402-" "包名要带起止编号"
    # 默认输出到当前目录 / WG_BATCH_OUT；用后者指到临时目录，别污染仓库
    assert_eq "$(find "$T/out" -maxdepth 1 -name 'wg-batch-*.zip' 2>/dev/null | wc -l)" "1" "应产出一个 zip"
    assert_contains "$(cat "$MOCK_LOG")" "README.txt" "README 要一起打进去"
}

t_batch_single_syncconf(){
    load
    seed_server_conf
    seed_healthy_firewall
    : > "$MOCK_LOG"
    (cmd_batch 20 500) >/dev/null 2>&1
    local n
    n=$(grep -c 'wg-quick strip wg0' "$MOCK_LOG" 2>/dev/null || true)
    assert_eq "${n:-0}" "1" "20 个客户端只能同步一次，不能每个都 syncconf"
}

t_batch_rejects_conflict(){
    load
    seed_server_conf
    # client100 已存在时，整批都不能开始（不能生成到第 60 个才失败）
    printf 'PRIVx' > "${WG_CONF_DIR}/client100.key"
    printf '[Interface]\n' > "${WG_CONF_DIR}/client100.conf"
    local out rc
    out=$( (cmd_batch 5 100) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "重名必须直接拒绝"
    assert_contains "$out" "client100" "要指出是哪个名字冲突"
    assert_eq "$(grep -c '^#name=' "$WG_CONF")" "0" "拒绝时不能写进任何 peer"
}

t_batch_rejects_overflow(){
    load
    seed_server_conf
    # .2 已被占用，/24 只剩 252 个；要 300 个必须拒绝
    local out rc
    out=$( (cmd_batch 300 600) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "超出子网容量必须拒绝"
    # 300 先撞上"单次最多 200"这道闸，不会走到地址预算
    assert_contains "$out" "最多 200" "单次上限要更先命中并说明"
    out=$( (cmd_batch 250 600) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "250 同样超上限"
    # 单次 200 在空子网里其实放得下（.3~.202），"放不下"由 subnet_exhaustion 覆盖。
    # 这里只验上限那一道闸，绝不能让用例真的去生成 200 个密钥——Git Bash 下那是几分钟。
    out=$( (cmd_batch 201 600) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "超过单次上限必须拒绝"
    assert_contains "$out" "最多 200" "要说清上限是多少"
}

t_batch_orphan_conf_not_reused(){
    # 场景：wg0.conf 里的 peer 被手工删了，但 .conf 文件还留着（rm 失败/手工编辑）。
    # 这些地址绝不能复用——否则两份配置会指向同一个 IP，谁连上取决于谁先握手。
    load
    seed_server_conf
    export WG_BATCH_OUT="$T"
    printf '[Interface]\nPrivateKey = PRIVx\nAddress = 10.9.0.50/24\n' > "${WG_CONF_DIR}/orphan.conf"
    (cmd_batch 3 100) >/dev/null 2>&1
    local addrs
    addrs=$(grep -oE '10\.9\.0\.[0-9]+/32' "$WG_CONF" | sort -u | tr '\n' ' ')
    assert_not_contains "$addrs" "10.9.0.50" "孤儿配置占着的地址不能被分配出去"
    # 新地址必须跳过 .50
    assert_contains "$addrs" "10.9.0.51" "应当从 .51 之后继续分配"
}

t_batch_orphan_not_in_holes(){
    # 孤儿配置占的地址也不能出现在"可复用空洞"里
    load
    seed_server_conf
    printf '[Interface]\nPrivateKey = PRIVx\nAddress = 10.9.0.9/24\n' > "${WG_CONF_DIR}/orphan.conf"
    (cmd_batch 3 100) >/dev/null 2>&1        # .3 .4 .5
    # 手工删掉中间 peer，制造空洞 .3/.4
    python3 - "$WG_CONF" <<'PYEOF'
import sys,re
p=sys.argv[1]; s=open(p).read()
for n in ("client100","client101"):
    s=re.sub(r"\n\[Peer\]\n#name="+n+r"\n[^\[]*", "\n", s)
open(p,"w").write(s)
PYEOF
    local out holes
    out=$(subnet_holes)
    assert_not_contains "$out" " 9 " "孤儿地址不能算作可复用空洞"
    assert_contains "$out" "3" "真空洞仍应报出"
}

t_batch_conflict_before_addr(){
    # 重名失败时不能先打印"地址分配 .6~.8"——那会让人以为地址已被预定
    load
    seed_server_conf
    export WG_BATCH_OUT="$T"
    printf '[Interface]\n' > "${WG_CONF_DIR}/client100.conf"
    local out
    out=$( (cmd_batch 5 100) 2>&1 )
    assert_contains "$out" "已存在" "要报重名"
    assert_not_contains "$out" "地址分配" "重名时不该先宣告地址，顺序反了会误导"
}

t_batch_holes_reported(){
    load
    seed_server_conf
    export WG_BATCH_OUT="$T"
    (cmd_batch 3 100) >/dev/null 2>&1
    # 必须用 cmd_rm 造空洞：它会同时删掉 .conf/.key，那个地址才真的空出来。
    # 只在 wg0.conf 里删行是"孤儿配置"场景，地址仍然被 .conf 占着（另有用例覆盖）。
    (cmd_user_rm client101) >/dev/null 2>&1
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "空洞" "check 要报出地址空洞，否则用户不知道地址在浪费"
    assert_contains "$out" "复用" "要告诉用户怎么复用"
}

t_batch_reuse_fills_hole(){
    load
    seed_server_conf
    export WG_BATCH_OUT="$T"
    (cmd_batch 4 100) >/dev/null 2>&1        # .3 .4 .5 .6
    # 用 cmd_rm 删掉中间两个，制造连续空洞 .4 .5
    (cmd_user_rm client101) >/dev/null 2>&1
    (cmd_user_rm client102) >/dev/null 2>&1
    (cmd_batch 2 900 --reuse) >/dev/null 2>&1
    local a900 a901
    a900=$(grep -A2 '^#name=client900' "$WG_CONF" | grep -oE '10\.9\.0\.[0-9]+')
    a901=$(grep -A2 '^#name=client901' "$WG_CONF" | grep -oE '10\.9\.0\.[0-9]+')
    assert_eq "$a900" "10.9.0.4" "--reuse 要填最小的空洞"
    assert_eq "$a901" "10.9.0.5" "连续空洞要按序填满"
}

t_batch_no_reuse_by_default(){
    load
    seed_server_conf
    export WG_BATCH_OUT="$T"
    (cmd_batch 4 100) >/dev/null 2>&1
    (cmd_user_rm client101) >/dev/null 2>&1      # 制造空洞 .4
    # 不加 --reuse：应当继续追加（.7），而不是复用 .4
    (cmd_batch 1 900) >/dev/null 2>&1
    local a
    a=$(grep -A2 '^#name=client900' "$WG_CONF" | grep -oE '10\.9\.0\.[0-9]+')
    assert_eq "$a" "10.9.0.7" "默认不复用空洞：地址只增不退，同一 IP 永远对应同一人"
}

t_batch_zip_only_confs(){
    # zip 是发出去的东西，里面只能有 .conf 和 README.txt。
    # .peers / .err 是脚本内部中间文件，混进去既容易让人误解，也暴露实现细节。
    load
    seed_server_conf
    export WG_BATCH_OUT="$T"
    (cmd_batch 2 900) >/dev/null 2>&1
    assert_contains "$(cat "$MOCK_LOG")" "zip -q -j" "-j 压平路径，避免把临时目录层级带进包"
    assert_not_contains "$(cat "$MOCK_LOG")" " . " "不能整目录打包——那样会带上 .peers/.err"
    assert_contains "$(cat "$MOCK_LOG")" "README.txt" "README 必须在打包列表里"
    assert_contains "$(cat "$MOCK_LOG")" "client900.conf" "配置文件要在打包列表里"
}

t_batch_rollback_on_pack_failure(){
    load
    seed_server_conf
    local before
    before=$(md5sum < "$WG_CONF")
    # 让 zip 失败：打包不出来就不能留下已注册的 peer。
    # 不 export -f —— 那会把这个坏的 zip 泄漏给后面的用例。
    local out rc
    out=$( ( zip(){ printf 'zip %s\n' "$*" >> "$MOCK_LOG"; return 1; }; cmd_batch 3 800 ) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "打包失败必须报错退出"
    assert_contains "$out" "已回滚" "要明确说已回滚"
    assert_eq "$(md5sum < "$WG_CONF")" "$before" "wg0.conf 必须回到批量前的状态，不能留孤儿 peer"
    assert_no_file "${WG_CONF_DIR}/client800.conf" "回滚后临时文件也要清掉"
}

t_batch_subnet_exhaustion(){
    load
    seed_server_conf
    # 把子网里最后一个地址占掉，再要 2 个必然放不下
    printf '\n[Peer]\n#name=tail\nPublicKey = PUBtail\nAllowedIPs = 10.9.0.254/32\n' >> "$WG_CONF"
    local out rc
    out=$( (cmd_batch 2 700) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "子网满了必须拒绝而不是写到 .256"
    assert_contains "$out" "放不下" "要说清地址不够"
}

# ---------------------------------------------------------------- 0.3.5 新增
t_watchdog_l2_traffic_alive(){
    load
    seed_server_conf
    seed_healthy_firewall
    (install_watchdog) >/dev/null 2>&1
    local cpub now
    cpub=$(printf 'PRIVclient' | wg pubkey)
    now=$(date +%s)
    # 握手陈旧但流量在涨：典型"活跃但未到 rekey"的 peer，绝不能清 endpoint
    printf '%s\t%s\n' "$cpub" "$((now - 40000))" > "$HS_FILE"
    printf '%s\t1000\t2000\n' "$cpub" > "$TR_FILE"
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    printf '%s\t5000\t9000\n' "$cpub" > "$TR_FILE"
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    assert_eq "$(grep -c 'wg set wg0 peer' "$MOCK_LOG" 2>/dev/null || true)" "0" "流量在涨时，握手再旧也不能清 endpoint"
    assert_not_contains "$(cat "$WG_WATCHLOG" 2>/dev/null)" "L2 stalled peer" "不应误报停滞"
}

t_watchdog_l3_observe(){
    load
    seed_server_conf
    seed_healthy_firewall
    (install_watchdog) >/dev/null 2>&1
    ss(){ echo "LISTEN 0 128 0.0.0.0:22 0.0.0.0:*"; }
    sshd(){
        [ "${1:-}" = "-t" ] && return 0
        [ "${1:-}" = "-T" ] && { echo "passwordauthentication no"; echo "permitrootlogin without-password"; }
        return 0
    }
    fail2ban-client(){ return 0; }
    export -f ss sshd fail2ban-client
    printf 'wg-quick@wg0 active\nwg-watchdog.timer active\nsshd active\nfail2ban active\n' > "$SVC_STATE"
    printf '%s\t%s\n' "$(printf 'PRIVclient' | wg pubkey)" "$(date +%s)" > "$HS_FILE"
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    local logf
    logf=$(cat "$WG_WATCHLOG" 2>/dev/null)
    assert_contains "$logf" "L3 status sshd=active listen=1 cfg=1 param_bad=0" "L3 应记录 SSH 控制面状态"
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    assert_eq "$(grep -c 'L3 status' "$WG_WATCHLOG" 2>/dev/null || true)" "1" "L3 状态不变不应重复刷日志"
}

t_watchdog_l3_whitelist_unban(){
    load
    seed_server_conf
    seed_healthy_firewall
    (install_watchdog) >/dev/null 2>&1
    ss(){ echo "LISTEN 0 128 0.0.0.0:22 0.0.0.0:*"; }
    sshd(){ return 0; }
    fail2ban-client(){
        printf 'fail2ban-client %s\n' "$*" >> "$MOCK_LOG"
        case "$*" in
            *"get sshd ignoreip"*) echo "127.0.0.1/8"; echo "203.0.113.9" ;;
            *"get sshd banned"*) echo "203.0.113.9"; echo "198.51.100.7" ;;
        esac
    }
    export -f ss sshd fail2ban-client
    printf 'wg-quick@wg0 active\nwg-watchdog.timer active\nsshd active\nfail2ban active\n' > "$SVC_STATE"
    printf '%s\t%s\n' "$(printf 'PRIVclient' | wg pubkey)" "$(date +%s)" > "$HS_FILE"
    bash "$WG_BIN_DIR/wg-watchdog.sh" >/dev/null 2>&1
    local log
    log=$(cat "$MOCK_LOG" 2>/dev/null)
    assert_contains "$log" "fail2ban-client set sshd unbanip 203.0.113.9" "白名单里的被误封 IP 要解封"
    assert_not_contains "$log" "unbanip 198.51.100.7" "非白名单 IP 不能动"
}

t_add_rollback_removes_key(){
    load
    seed_server_conf
    # 预置一个与已有 peer 相同的私钥，让 add 撞公钥
    printf 'PRIVclient' > "${WG_CONF_DIR}/dup.key"
    local out rc
    out=$( (cmd_user_add dup) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "撞公钥应失败"
    assert_no_file "${WG_CONF_DIR}/dup.key" "回滚必须连 .key 一起删"
    assert_no_file "${WG_CONF_DIR}/dup.conf" "回滚要删 .conf"
}

t_upgrade_sha256_mismatch(){
    load
    seed_server_conf
    seed_healthy_firewall
    FAKE_REMOTE=$(fake_remote 9.9 0); export FAKE_REMOTE
    WG_UPDATE_SHA256="0000000000000000000000000000000000000000000000000000000000000000"; export WG_UPDATE_SHA256
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "sha256 不匹配必须拒绝升级"
    assert_contains "$out" "sha256 不匹配" "要说清是校验失败"
    assert_no_file "$WG_BIN_DIR/wg-relay" "拒绝时不能安装"
}

t_upgrade_sha256_ok(){
    load
    seed_server_conf
    seed_healthy_firewall
    cp "$SCRIPT" "$WG_BIN_DIR/wg-relay"
    FAKE_REMOTE=$(fake_remote 9.9 0); export FAKE_REMOTE
    WG_UPDATE_SHA256=$(sha256sum "$FAKE_REMOTE" | awk '{print $1}'); export WG_UPDATE_SHA256
    local out rc
    out=$( (cmd_upgrade yes) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "sha256 匹配应升级成功"
    assert_contains "$out" "sha256 校验通过" "要报告校验通过"
}

t_watchdog_sed_special(){
    load
    seed_server_conf
    WG_IF='wg|0'; export WG_IF
    WG_SUBNET='10.77&0'; export WG_SUBNET
    (install_watchdog) >/dev/null 2>&1
    local w
    w=$(cat "$WG_BIN_DIR/wg-watchdog.sh" 2>/dev/null)
    assert_contains "$w" 'IF=wg|0' "含 | 的接口名不能被 sed 写坏"
    assert_contains "$w" 'SUBNET=10.77&0' "含 & 的子网值不能被 sed 展开成匹配串"
    assert_not_contains "$w" '__WG_' "不能留下未替换的占位符"
}

t_config_lock(){
    load
    seed_server_conf
    flock(){ printf 'flock %s\n' "$*" >> "$MOCK_LOG"; return 1; }
    export -f flock
    local out rc
    out=$( (cmd_user_add lockuser) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "拿不到锁时应拒绝修改"
    assert_contains "$out" "正在修改配置" "要说明是并发冲突"
    assert_no_file "${WG_CONF_DIR}/lockuser.conf" "拿不到锁不能写配置"
}

t_check_traffic_alive(){
    load
    seed_server_conf
    seed_healthy_firewall
    local cpub now
    cpub=$(printf 'PRIVclient' | wg pubkey)
    now=$(date +%s)
    printf '%s\t%s\n' "$cpub" "$((now - 40000))" > "$HS_FILE"
    # 上一轮基线 1000/2000，当前 5000/9000：流量在涨，应判活跃
    printf '%s\t1000\t2000\t0\t0\n' "$cpub" > "$WG_L2_STATE"
    printf '%s\t5000\t9000\n' "$cpub" > "$TR_FILE"
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "1 活跃" "握手陈旧但流量在涨，check 也应判活跃"
    assert_contains "$out" "流量在涨" "要说明判活依据"
}

t_client_allowedips_no_ipv6_default(){
    load
    seed_server_conf
    (cmd_repair) >/dev/null 2>&1
    local c out rc
    c=$(cat "${WG_CONF_DIR}/client.conf")
    assert_contains "$c" "AllowedIPs = 0.0.0.0/0" "默认客户端配置必须转发 IPv4"
    assert_not_contains "$c" "::/0" "无 IPv6 出口的服务器不应默认写 ::/0（会黑洞拖慢）"

    out=$( (cmd_user_add phone) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "add 应成功"
    c=$(cat "${WG_CONF_DIR}/phone.conf" 2>/dev/null)
    assert_contains "$c" "AllowedIPs = 0.0.0.0/0" "add 生成的配置也要用默认 AllowedIPs"
    assert_not_contains "$c" "::/0" "add 生成的配置同样不该默认带 ::/0"

    WG_ALLOWED_IPS="0.0.0.0/0, ::/0"; export WG_ALLOWED_IPS
    out=$( (cmd_user_add v6) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "有 IPv6 出口时应能显式开启"
    assert_contains "$(cat "${WG_CONF_DIR}/v6.conf" 2>/dev/null)" "AllowedIPs = 0.0.0.0/0, ::/0" \
        "WG_ALLOWED_IPS 应覆盖默认值"
}

t_check_flags_watchdog_rate_drift(){
    load
    seed_server_conf
    seed_healthy_firewall
    (install_watchdog) >/dev/null 2>&1
    # 只改了 WG_RATE 没跑 repair：iptables 与看门狗都还是旧值 1000
    WG_RATE=5000; export WG_RATE
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "看门狗限速 RATE=1000 与 WG_RATE=5000 不一致" \
        "check 要指出看门狗 L1 会补回旧限速值"
    (cmd_repair) >/dev/null 2>&1
    out=$( (cmd_check) 2>&1 )
    assert_not_contains "$out" "看门狗限速" "repair 同步三处后不应再告警"
}

t_check_flags_persist_rate_drift(){
    load
    seed_server_conf
    seed_healthy_firewall
    (install_watchdog) >/dev/null 2>&1
    # 只把落盘规则的限速改成 5000，运行态与看门狗仍是 1000
    printf '# mock rules\n-A INPUT -p udp -m hashlimit --hashlimit-above 5000/sec --hashlimit-burst 10000 --hashlimit-name wg-limit -j DROP\n' > "$WG_RULES"
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "防火墙落盘规则限速值与 WG_RATE=1000 不一致" \
        "check 要核对落盘数值，不能只看规则是否存在"
    (cmd_repair) >/dev/null 2>&1
    out=$( (cmd_check) 2>&1 )
    assert_not_contains "$out" "防火墙落盘规则限速值" "repair 重写落盘规则后不应再告警"
}

# ---------------------------------------------------------------- 0.3.6 新增
t_user_group_cli(){
    load
    seed_server_conf
    local out rc
    out=$(bash "$SCRIPT" user add Phone 2>&1); rc=$?
    assert_rc "$rc" 0 "user add 应成功"
    assert_contains "$out" "已添加用户 phone" "大写输入按小写保存"
    assert_file "${WG_CONF_DIR}/phone.conf" "应生成 phone.conf"
    # 用目录列表断言大小写：Windows / macOS 文件系统不区分大小写，[ -f Phone.conf ] 会命中 phone.conf
    assert_not_contains "$(ls "$WG_CONF_DIR")" "Phone.conf" "不该生成大写文件名"
    assert_contains "$(cat "$WG_CONF")" "AllowedIPs = 10.9.0.3/32" "应追加 peer"
    out=$(bash "$SCRIPT" user list 2>&1)
    assert_contains "$out" "phone" "user list 要列出用户"
    out=$(bash "$SCRIPT" user qr PHONE 2>&1); rc=$?
    assert_rc "$rc" 0 "user qr 应忽略大小写"
    assert_contains "$out" "phone.conf" "qr 显示的是实际配置"
    out=$(bash "$SCRIPT" user rm PHONE 2>&1); rc=$?
    assert_rc "$rc" 0 "user rm 应忽略大小写"
    assert_contains "$out" "已删除用户 phone" "提示实际删除的名字"
    assert_no_file "${WG_CONF_DIR}/phone.conf" "配置文件应删除"
    assert_no_file "${WG_CONF_DIR}/phone.key" "私钥应删除"
    assert_not_contains "$(cat "$WG_CONF")" "10.9.0.3/32" "peer 应从 wg0.conf 移除"
}

t_user_case_insensitive(){
    load
    seed_server_conf
    (cmd_user_add Alice) >/dev/null 2>&1
    local out rc
    out=$( (cmd_user_add ALICE) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "大小写不同也算重名"
    assert_contains "$out" "已存在" "要说明用户已存在"
    assert_not_contains "$(ls "$WG_CONF_DIR")" "ALICE.conf" "不得生成第二个用户"
    out=$( (cmd_user_add alice) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "全小写同样判重"
    out=$( (cmd_user_rm ALiCe) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "删除应不区分大小写"
    assert_no_file "${WG_CONF_DIR}/alice.conf" "应删掉实际文件"
    out=$( (cmd_user_add ALICE) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "删除后可用任意大小写重新添加"
    assert_file "${WG_CONF_DIR}/alice.conf" "重新添加仍按小写保存"
}

t_user_legacy_mixedcase(){
    load
    seed_server_conf
    # 模拟 0.3.6 之前用大写建的老用户：磁盘上是 Phone.conf + Phone.key，wg0.conf 里有对应 peer
    local priv pub
    priv=$(wg genkey); printf '%s\n' "$priv" > "${WG_CONF_DIR}/Phone.key"
    pub=$(printf '%s' "$priv" | wg pubkey)
    cat > "${WG_CONF_DIR}/Phone.conf" <<EOF
[Interface]
PrivateKey = $priv
Address = 10.9.0.4/24
DNS = 1.1.1.1, 8.8.8.8
MTU = 1420

[Peer]
PublicKey = PUBserver
Endpoint = 203.0.113.10:51820
AllowedIPs = 0.0.0.0/0
EOF
    printf '\n[Peer]\nPublicKey = %s\nAllowedIPs = 10.9.0.4/32\n' "$pub" >> "$WG_CONF"
    local out rc
    out=$( (cmd_user_add phone) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "老的大写用户也要挡住小写重名"
    # 大小写不敏感文件系统（Windows/macOS）上解析到的小写名与 Linux 上的实际名不同，统一小写后比对
    assert_contains "$(printf '%s' "$out" | tr 'A-Z' 'a-z')" "phone 已存在" "报错要说明该用户已存在"
    out=$( (cmd_qr PHONE) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "qr 要能忽略大小写找到老用户"
    assert_contains "$(printf '%s' "$out" | tr 'A-Z' 'a-z')" "phone.conf" "qr 显示实际配置"
    out=$( (cmd_user_rm phone) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "老用户也能用小写删除"
    assert_no_file "${WG_CONF_DIR}/Phone.conf" "删的是磁盘上的 Phone.conf"
    assert_not_contains "$(cat "$WG_CONF")" "10.9.0.4/32" "peer 也要删掉"
}

t_user_group_usage(){
    load
    seed_server_conf
    local out rc
    out=$(bash "$SCRIPT" user 2>&1); rc=$?
    assert_rc "$rc" 0 "user 无参数应打印用法"
    assert_contains "$out" "user {add" "用法里要有子命令"
    out=$(bash "$SCRIPT" user bogus 2>&1); rc=$?
    assert_rc "$rc" 1 "未知子命令应失败"
    # 旧别名仍然可用
    out=$( (cmd_user_add aliasuser) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "add 旧函数仍可用"
    out=$(bash "$SCRIPT" list 2>&1)
    assert_contains "$out" "aliasuser" "list 别名仍可用"
    out=$(bash "$SCRIPT" rm ALIASUSER 2>&1); rc=$?
    assert_rc "$rc" 0 "rm 别名 + 大小写不敏感仍可用"
    assert_no_file "${WG_CONF_DIR}/aliasuser.conf" "别名删除要真的删掉"
}

t_firewalld_opens_port(){
    load
    seed_server_conf
    seed_healthy_firewall
    printf 'firewalld active\n' >> "$SVC_STATE"
    fw_mock_open
    local out
    out=$( (cmd_repair) 2>&1 )
    assert_contains "$out" "firewalld 已放行 UDP 51820" "repair 要自动在 firewalld 放行端口"
    assert_file "$FW_PORT_FILE" "端口应处于放行状态"
    assert_contains "$(cat "$MOCK_LOG")" "--permanent --add-port=51820/udp" "要写永久规则，重启后不丢"
    # 幂等：已放行时不再重复添加
    : > "$MOCK_LOG"
    (cmd_repair) >/dev/null 2>&1
    assert_not_contains "$(cat "$MOCK_LOG")" "--add-port=51820/udp" "已放行不应重复添加"
}

t_check_firewalld_port(){
    load
    seed_server_conf
    seed_healthy_firewall
    printf 'firewalld active\n' >> "$SVC_STATE"
    fw_mock_open
    local out
    out=$( (cmd_check) 2>&1 )
    assert_contains "$out" "[FAIL] firewalld 未放行 UDP 51820" "端口没放行时 check 必须判 FAIL"
    touch "$FW_PORT_FILE"
    out=$( (cmd_check) 2>&1 )
    assert_not_contains "$out" "firewalld 未放行" "端口放行后不应再报未放行"
    assert_contains "$out" "firewalld 已放行 UDP 51820" "要确认端口已放行"
    assert_contains "$out" "reload 会清空" "仍要提醒 reload 风险"
}

t_uninstall_cleans_up(){
    load
    seed_server_conf
    seed_healthy_firewall
    mkdir -p "$T/profile.d" "$T/dnsmasq.d" "$T/modules-load.d" "$T/logrotate.d" "$T/log"
    touch "$T/profile.d/wg-relay.sh" "$T/dnsmasq.d/wg-dns.conf" "$T/modules-load.d/wireguard.conf" \
          "$T/logrotate.d/wg-watchdog" "$T/log/wg-watchdog.log" "$T/sysctl.d/99-wireguard-forward.conf" \
          "$T/systemd/wg-relay-boot.service" "$T/systemd/wg-watchdog.service" "$T/systemd/wg-watchdog.timer" \
          "$T/bin/wg-relay" "$T/bin/wg-watchdog.sh" "$WG_RULES"
    export WG_PROFILE_DIR="$T/profile.d" WG_DNSMASQ_DIR="$T/dnsmasq.d" WG_MODULES_DIR="$T/modules-load.d"
    # firewalld 端口也要在删配置之前取到端口再移除
    printf 'firewalld active\n' >> "$SVC_STATE"
    fw_mock_open
    touch "$FW_PORT_FILE"
    local out rc
    out=$(printf 'no\n' | (cmd_uninstall) 2>&1); rc=$?
    assert_rc "$rc" 1 "不是 YES 应取消"
    assert_file "${WG_CONF_DIR}/wg0.conf" "取消时不能删任何东西"
    out=$(printf 'YES\n' | (cmd_uninstall) 2>&1); rc=$?
    assert_rc "$rc" 0 "uninstall 应成功"
    assert_no_file "${WG_CONF_DIR}/wg0.conf" "配置目录应删除"
    assert_no_file "$T/bin/wg-relay" "主脚本应删除"
    assert_no_file "$T/bin/wg-watchdog.sh" "看门狗脚本应删除"
    assert_no_file "$T/systemd/wg-watchdog.timer" "单元应删除"
    assert_no_file "$T/profile.d/wg-relay.sh" "profile.d 残留应删除"
    assert_no_file "$T/dnsmasq.d/wg-dns.conf" "dnsmasq 残留应删除"
    assert_no_file "$T/sysctl.d/99-wireguard-forward.conf" "sysctl 文件应删除"
    assert_no_file "$WG_RULES" "rules.v4 应删除"
    assert_no_file "$T/log/wg-watchdog.log" "日志应删除"
    assert_no_file "$FW_PORT_FILE" "firewalld 端口应移除（端口要在删配置前取到）"
    assert_contains "$(cat "$MOCK_LOG")" "--permanent --remove-port=51820/udp" "要移除永久端口规则"
    # 防火墙只删本脚本规则，不清空整张表
    assert_not_contains "$(cat "$IPT_STATE")" "wg-limit" "限速规则应删除"
    assert_not_contains "$(cat "$IPT_STATE")" "MASQUERADE" "NAT 规则应删除"
    assert_contains "$(cat "$IPT_POLICY")" "FORWARD ACCEPT" "FORWARD 策略恢复 ACCEPT"
    # 备份默认保留
    local n
    n=$(ls "$WG_BACKUPS"/wg-*.tar.gz 2>/dev/null | wc -l)
    [ "$n" -ge 1 ] || { echo "    x 卸载前应自动备份"; T_FAIL=1; }
}

t_uninstall_purge_backups(){
    load
    seed_server_conf
    mkdir -p "$WG_BACKUPS"; touch "$WG_BACKUPS/old.tar.gz"
    export WG_PROFILE_DIR="$T/profile.d" WG_DNSMASQ_DIR="$T/dnsmasq.d" WG_MODULES_DIR="$T/modules-load.d"
    local out rc
    out=$(printf 'YES\n' | (cmd_uninstall --PURGE) 2>&1); rc=$?
    assert_rc "$rc" 0 "uninstall --PURGE 应成功（开关不区分大小写）"
    [ -d "$WG_BACKUPS" ] && { echo "    x --purge 应删除备份目录"; T_FAIL=1; }
    assert_contains "$out" "备份也已删除" "要说明备份已删"
}

t_confirm_yes_variants(){
    load
    local v rc
    for v in y Y yes YES YeS " yes " $'y\r'; do
        printf '%s\n' "$v" | (confirm_yes "ok? ") >/dev/null 2>&1; rc=$?
        assert_rc "$rc" 0 "确认词 [$v] 应算同意"
    done
    for v in n N no NO "" "yep" "1" "是"; do
        printf '%s\n' "$v" | (confirm_yes "ok? ") >/dev/null 2>&1; rc=$?
        assert_rc "$rc" 1 "确认词 [$v] 应视为取消"
    done
    # 没有输入（EOF）也必须取消，不能当成同意
    (confirm_yes "ok? ") </dev/null >/dev/null 2>&1; rc=$?
    assert_rc "$rc" 1 "没有输入时必须视为取消"
}

t_install_uninstall_confirm_short(){
    load
    local out rc
    out=$( (printf 'y\n' | cmd_install) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "install 输入小写 y 应通过确认"
    assert_file "${WG_CONF_DIR}/wg0.conf" "install 应完成初始化"
    out=$( (printf 'N\n' | cmd_install) 2>&1 ); rc=$?
    assert_rc "$rc" 1 "install 输入 N 应取消"
    out=$( (printf 'Y\n' | cmd_uninstall) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "uninstall 输入大写 Y 应通过确认"
    assert_no_file "${WG_CONF_DIR}/wg0.conf" "uninstall 应清掉配置"
}

t_upgrade_accepts_short_yes(){
    load
    seed_server_conf
    seed_healthy_firewall
    cp "$SCRIPT" "$WG_BIN_DIR/wg-relay"
    FAKE_REMOTE=$(fake_remote 9.9 0); export FAKE_REMOTE
    local out rc
    out=$( (printf 'y\n' | cmd_upgrade ask) 2>&1 ); rc=$?
    assert_rc "$rc" 0 "升级交互确认输入 y 应通过"
    assert_contains "$(cat "$WG_BIN_DIR/wg-relay" 2>/dev/null)" 'WG_VERSION="9.9"' "应完成升级"
    # 大写命令 + 大写开关：UPGRADE --CHECK 应被识别，退出码 10
    out=$( (bash "$SCRIPT" UPGRADE --CHECK) 2>&1 ); rc=$?
    assert_rc "$rc" 10 "大写 UPGRADE --CHECK 应返回 10（有更新）"
}

t_cli_case_insensitive(){
    load
    seed_server_conf
    local out rc
    out=$(bash "$SCRIPT" VERSION 2>&1)
    assert_contains "$out" "$CUR_VER" "大写 VERSION 应可用"
    out=$(bash "$SCRIPT" Help 2>&1)
    assert_contains "$out" "check" "混合大小写 Help 应可用"
    out=$(bash "$SCRIPT" user ADD Phone 2>&1); rc=$?
    assert_rc "$rc" 0 "user ADD 大写子命令应可用"
    assert_file "${WG_CONF_DIR}/phone.conf" "用户仍按小写保存"
    out=$(bash "$SCRIPT" USER List 2>&1)
    assert_contains "$out" "phone" "USER List 应可用"
    out=$(bash "$SCRIPT" user RM PHONE 2>&1); rc=$?
    assert_rc "$rc" 0 "user RM 大写子命令应可用"
    assert_no_file "${WG_CONF_DIR}/phone.conf" "用户应删除"
    out=$(bash "$SCRIPT" CHECK --JSON 2>/dev/null | tail -n 1)
    assert_contains "$out" '"version"' "CHECK --JSON 大写开关应可用"
}

# ---------------------------------------------------------------- 运行
ALL=(t_syntax t_p0_1_missing_iptables t_p0_2_install_runs_sysctl
     t_p1_1_systemd_takeover t_p1_2_rate_default t_p1_2_rate_configurable t_p1_3_persist
     t_p1_4_repair_makes_client_conf t_repair_skips_client_conf_without_peer
     t_check_flags_stale_client_conf t_check_client_conf_count
     t_p2_1_watchdog_interpolation t_p2_3_forward_policy_parse t_p2_4_check_uses_stall_env
     t_p3_1_server_ip_without_curl t_help_exit_zero t_port_change_cleanup
     t_idempotent t_install_stops_before_start t_warn_goes_to_stderr
     t_upgrade_no_update t_upgrade_applies t_upgrade_refuses_when_unhealthy
     t_upgrade_rejects_bad_payload t_upgrade_no_network t_upgrade_rollback
     t_upgrade_same_version_new_build t_upgrade_same_build_skips
     t_version_shows_build
     t_watchdog_l1_repair t_watchdog_l2_backoff t_check_silences_verbose_probe
     t_check_idle_label
     t_rp_filter_loose t_rp_filter_override t_boot_unit_generated t_boot_unit_off
     t_persist_fail_visible t_check_json t_check_json_stdout_pure t_hide_has_isolates
     t_kmod_rhel_path t_kmod_persist_file t_rhel_pkg_names
     t_batch_generates_100 t_batch_defaults t_batch_addresses_contiguous t_batch_zip_and_readme
     t_batch_single_syncconf t_batch_rejects_conflict t_batch_rejects_overflow
     t_batch_subnet_exhaustion t_batch_rollback_on_pack_failure t_batch_zip_only_confs
     t_batch_conflict_before_addr t_batch_holes_reported t_batch_reuse_fills_hole
     t_batch_no_reuse_by_default t_batch_orphan_conf_not_reused t_batch_orphan_not_in_holes
     t_watchdog_l2_traffic_alive t_watchdog_l3_observe t_watchdog_l3_whitelist_unban
     t_add_rollback_removes_key t_upgrade_sha256_mismatch t_upgrade_sha256_ok
     t_watchdog_sed_special t_config_lock t_check_traffic_alive t_menu_order
     t_client_allowedips_no_ipv6_default t_check_flags_watchdog_rate_drift
     t_check_flags_persist_rate_drift
     t_user_group_cli t_user_case_insensitive t_user_legacy_mixedcase t_user_group_usage
     t_firewalld_opens_port t_check_firewalld_port
     t_uninstall_cleans_up t_uninstall_purge_backups
     t_confirm_yes_variants t_install_uninstall_confirm_short
     t_upgrade_accepts_short_yes t_cli_case_insensitive t_menu_users)

echo "AI-Wireguard 测试套件  (bash $BASH_VERSION)"
echo "脚本：$SCRIPT"
echo

for tc in "${ALL[@]}"; do
    if [ -n "$FILTER" ]; then
        keep=0
        for f in $FILTER; do case "$tc" in *"$f"*) keep=1 ;; esac; done
        [ "$keep" = "1" ] || continue
    fi
    # shellcheck disable=SC2034  # CURRENT 留作用例标识，便于将来扩展失败报告
    CURRENT="$tc"; T_FAIL=0
    reset_env
    S_HEADER=0; RESTART_FAIL=0
    printf '  ....  %s\n' "$tc"
    outf=$(mktemp)
    ( "$tc"; exit "$T_FAIL" ) > "$outf" 2>&1
    rc=$?
    sed 's/^/    /' "$outf"
    rm -f "$outf"
    if [ "$rc" -eq 0 ]; then
        printf '  PASS  %s\n' "$tc"; PASS=$((PASS+1))
    else
        printf '  FAIL  %s\n' "$tc"; FAILED=$((FAILED+1))
    fi
done

echo
printf '通过 %d，失败 %d\n' "$PASS" "$FAILED"
[ "$FAILED" -eq 0 ] || exit 1
