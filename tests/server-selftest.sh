#!/bin/bash
# =============================================================================
# wg-relay 批量功能 · 服务器自检脚本
#
# 为什么先自检？
#   批量生成（batch）一次动几十上百个配置和地址，是最容易出问题的环节：
#   地址分配、密钥落盘、syncconf、打包，任何一步出错都难排查。
#   本脚本用"临时测试配置 + 全程可回滚"的方式，把 batch 的每一段逻辑
#   在你的真实服务器上走一遍，全部通过后再去生成真实配置。
#
# 它做什么（5 个阶段，全部自动恢复现场）：
#   1. 默认分配   —— batch 3 个，地址必须从"最大已用 +1"起连续递增
#   2. rm + --reuse —— 删掉 1 个造出空洞，--reuse 必须精确填回那个洞
#   3. 孤儿配置   —— 手工放一个不在 wg0.conf 里的 .conf，分配必须跳过它
#   4. 打包对账   —— zip 里恰好 N 个 conf + 1 个 README，无密钥文件混入
#   5. 现场恢复   —— wg0.conf 还原 + syncconf，peer 数与开始时一致
#
# 用法（在服务器上）：
#   bash server-selftest.sh                    # 自检已安装的 wg-relay
#   RELAY=/path/to/wg-relay bash server-selftest.sh   # 指定脚本路径
#
# 需要：root、wg、zip；unzip 可选（没有则跳过 zip 内容校验）
# =============================================================================
set -u

RELAY="${RELAY:-$(command -v wg-relay || echo /usr/local/bin/wg-relay)}"
WGD=/etc/wireguard
WG0=$WGD/wg0.conf
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  PASS  $1"; }
bad(){ FAIL=$((FAIL+1)); echo "  FAIL  $1"; }

echo "===== wg-relay 批量功能自检 ====="
echo "被测脚本: $RELAY"

echo "-- 0. 环境门禁 --"
[ "$(id -u)" = 0 ] || { bad "需要 root"; exit 1; }
ok "root"
command -v wg >/dev/null || { bad "wg 不可用（请先安装 WireGuard）"; exit 1; }
command -v zip >/dev/null || { bad "zip 不可用（dnf/apt 安装 zip）"; exit 1; }
ok "wg / zip 可用"
command -v unzip >/dev/null || echo "  NOTE  无 unzip，跳过 zip 内容校验"
[ -x "$RELAY" ] || { bad "找不到 wg-relay（先安装，或 RELAY=/路径 指定）"; exit 1; }
RELAY_VER=$("$RELAY" version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
case "$RELAY_VER" in
    0.[3-9].*|[1-9].*) ok "wg-relay 版本 $RELAY_VER（batch 需 ≥ 0.3.2）" ;;
    *) bad "wg-relay 版本 $RELAY_VER 过旧或无法识别，先运行 wg-relay upgrade"; exit 1 ;;
esac
[ -f "$WG0" ] || { bad "缺 $WG0，先运行 wg-relay repair"; exit 1; }
bash -n "$RELAY" && ok "脚本语法" || { bad "脚本语法"; exit 1; }

SUB=$(grep -m1 -E '^Address[[:space:]]*=' "$WG0" | grep -oE '([0-9]{1,3}\.){3}' | head -1)
[ -n "$SUB" ] || { bad "无法从 $WG0 解析隧道网段"; exit 1; }
P0=$(grep -c '^\[Peer\]' "$WG0" 2>/dev/null)
echo "  隧道网段 ${SUB}0/24，当前 wg0 peers: $P0"

# 占用的主机号：wg0.conf 的 AllowedIPs/Address + 所有 client*.conf（含孤儿）
# ——这正是 batch 计算地址用的口径，两边对得上才叫自检。
occupied(){
  {
    grep -oE "${SUB}[0-9]+" "$WG0" 2>/dev/null | sed "s|^${SUB}||"
    grep -hoE "${SUB}[0-9]+" "$WGD"/*.conf 2>/dev/null | sed "s|^${SUB}||"
  } | sort -n | uniq | tr '\n' ' '
}
used_max(){ occupied | awk '{print $NF}'; }
addr_of(){ grep -m1 -oE "${SUB}[0-9]+" "$1" 2>/dev/null | sed "s|^${SUB}||"; }

TS=$(date +%Y%m%d-%H%M%S)
BK=/root/wg-selftest-backup-$TS
mkdir -p "$BK" && cp "$WG0" "$BK/" && cp "$WGD"/*.conf "$BK/" 2>/dev/null
echo "  备份: $BK（自检结束自动恢复，若中断可手动 cp 回去）"
MAX0=$(used_max)
echo "  初始最大已用地址: .$MAX0"

echo "-- 1. 默认分配：地址从最大已用 +1 起连续递增 --"
PRE1="selftest1$TS"
if "$RELAY" batch 3 1 "$PRE1" >/dev/null 2>&1; then ok "batch 3 执行"; else bad "batch 3 执行"; fi
adr=1
for i in 1 2 3; do
  f="$WGD/${PRE1}${i}.conf"
  [ -f "$f" ] || { adr=0; echo "    缺 ${PRE1}${i}.conf"; continue; }
  a=$(addr_of "$f")
  [ "$a" = "$((MAX0+i))" ] || { adr=0; echo "    ${PRE1}${i} 地址 .$a != .$((MAX0+i))"; }
done
[ "$adr" = 1 ] && ok "3 个配置 .$((MAX0+1))~.$((MAX0+3)) 连续（先启用先分配，只增不退）" \
              || bad "默认分配异常"

echo "-- 2. rm 造洞 + --reuse 精确填洞 --"
MID="${PRE1}2"
if "$RELAY" rm "$MID" >/dev/null 2>&1; then ok "rm $MID"; else bad "rm $MID"; fi
[ -f "$WGD/$MID.conf" ] && bad "rm 未删除 .conf 文件" || ok "rm 同步删除 .conf（不留孤儿）"
PRER="selftest2$TS"
if "$RELAY" batch 1 1 "$PRER" --reuse >/dev/null 2>&1; then ok "batch --reuse 1 执行"; else bad "batch --reuse 1 执行"; fi
A=$(addr_of "$WGD/${PRER}1.conf")
[ "$A" = "$((MAX0+2))" ] && ok "--reuse 精确填回洞 .$((MAX0+2))（默认不复用，--reuse 显式复用）" \
                        || bad "--reuse 得到 .$A（期望 .$((MAX0+2))）"

echo "-- 3. 孤儿配置：手工残留的 .conf 必须被当作占用 --"
ORP=$((MAX0+10))   # 故意放在最大已用之上，留出空隙
cat > "$WGD/selftest-orphan.conf" <<EOF
# 自检孤儿配置，测完即删——模拟"手工删了 wg0.conf 里的 peer 但留下了 .conf"
[Interface]
PrivateKey = OO0rphanPlaceholderPlaceholderPlaceholderPlaceholder0=
Address = ${SUB}${ORP}/24
DNS = 1.1.1.1

[Peer]
PublicKey = OO0rphanPlaceholderPlaceholderPlaceholderPlaceholder0=
Endpoint = 192.0.2.1:51820
AllowedIPs = 0.0.0.0/0
EOF
[[ " $(occupied) " == *" $ORP "* ]] && ok "孤儿 .$ORP 被算作占用" || bad "孤儿 .$ORP 未被算作占用"
PRE2="selftest3$TS"
if "$RELAY" batch 2 1 "$PRE2" >/dev/null 2>&1; then ok "batch 2 执行"; else bad "batch 2 执行"; fi
adr2=1
for i in 1 2; do
  a=$(addr_of "$WGD/${PRE2}${i}.conf")
  [ "$a" = "$((ORP+i))" ] || { adr2=0; echo "    ${PRE2}${i} 地址 .$a != .$((ORP+i))"; }
  [ "$a" = "$ORP" ] && { adr2=0; echo "    ${PRE2}${i} 撞孤儿 .$ORP"; }
done
[ "$adr2" = 1 ] && ok "分配 .$((ORP+1))~.$((ORP+2)) 跳过孤儿与空隙（孤儿抬高水位线）" || bad "孤儿占用语义异常"

echo "-- 4. 打包对账：zip 里恰好 N 个 conf + README，无密钥混入 --"
cd /root
ZIP=$(ls -t /root/wg-batch-${PRE2}*.zip 2>/dev/null | head -1)
[ -s "$ZIP" ] && ok "zip 生成: $(basename "$ZIP")" || bad "zip 生成"
if [ -s "$ZIP" ] && command -v unzip >/dev/null; then
  NC=$(unzip -l "$ZIP" | grep -c '\.conf')
  [ "$NC" = 2 ] && ok "zip 内 2 个 conf" || bad "zip 内 $NC 个 conf（期望 2）"
  unzip -l "$ZIP" | grep -q 'README.txt' && ok "zip 含 README.txt" || bad "zip 缺 README.txt"
  unzip -l "$ZIP" | grep -qE '\.peers|\.err|\.key' && bad "zip 混入密钥/中间文件" || ok "zip 无杂散文件"
fi

echo "-- 5. 现场恢复 --"
rm -f "$WGD"/selftest-orphan.conf "$WGD"/selftest1$TS*.conf \
      "$WGD"/selftest2$TS*.conf "$WGD"/selftest3$TS*.conf
cp "$BK/wg0.conf" "$WG0"
if wg syncconf wg0 <(wg-quick strip wg0) 2>/dev/null; then ok "wg0.conf 恢复 + syncconf"; else bad "syncconf 恢复"; fi
[ -n "${ZIP:-}" ] && rm -f "$ZIP"
P1=$(grep -c '^\[Peer\]' "$WG0" 2>/dev/null)
[ "$P1" = "$P0" ] && ok "peer 数恢复（$P0）" || bad "peer 数 $P1 != $P0"
NOW=$(ls "$WGD"/selftest*.conf 2>/dev/null | wc -l)
[ "$NOW" = 0 ] && ok "测试配置已清空" || bad "残留 $NOW 个测试 conf，请检查 $WGD/"

echo ""
echo "========================"
echo "自检结果：通过 $PASS / 失败 $FAIL"
if [ "$FAIL" = 0 ]; then
  echo "✅ 全部通过 —— batch 的地址分配、删洞复用、孤儿防护、打包逻辑在你这台服务器上行为正确。"
  echo "   可以放心生成真实配置，例如：wg-relay batch 100 100"
  echo "   （客户端编号从 100 开始到 199，zip 输出到当前目录）"
else
  echo "❌ 有失败项 —— 不要急着生成真实配置。"
  echo "   常见原因：wg-relay 版本过旧、/etc/wireguard 下有手工残留、或 zip 未安装。"
  echo "   备份在 $BK，必要时手动恢复：cp $BK/wg0.conf $WG0 && wg syncconf wg0 <(wg-quick strip wg0)"
fi
[ "$FAIL" = 0 ]
