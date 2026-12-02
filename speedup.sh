#!/bin/sh
# =========================================================================
# Alpine LXC NAT VPS 一键优化脚本
# 适配: LXC/OpenVZ 容器 (共享内核, 无法 modprobe, 部分 sysctl 受限)
# 功能: [1]环境检测  [2]sysctl智能探测+应用  [3]文件描述符提升
#       [4]时间同步  [5]日志防膨胀  [6]crond保障  [7]清理+汇总报告
# 用法: sh lxc-opt.sh
# 原理: 逐项尝试写入 sysctl 并读回验证, 成功才写入持久化配置,
#       失败自动跳过 —— 完美兼容 LXC 权限参差不齐的现状
# =========================================================================

GREEN='\033[0;32m'; YELLOW='\033[0;33m'; CYAN='\033[0;36m'; RED='\033[0;31m'; PLAIN='\033[0m'
CONF=/etc/sysctl.d/99-lxc-tuning.conf
APPLIED=0; SKIP_KEY=""; OK_LIST=""

# ---------- 工具函数 ----------
ok()   { printf "${GREEN}✔ $1${PLAIN}\n"; }
warn() { printf "${YELLOW}⚠ $1${PLAIN}\n"; }
err()  { printf "${RED}✘ $1${PLAIN}\n"; }
sec()  { printf "\n${CYAN}===== $1 =====${PLAIN}\n"; }

# 尝试写 sysctl: 写入成功且读回值匹配才算数 (LXC 下常见"写入成功但值没变"的假象)
try_sysctl() {
    key="$1"; val="$2"
    cur=$(sysctl -n "$key" 2>/dev/null)
    [ -z "$cur" ] && return 1                      # key 不存在, 跳过
    [ "$cur" = "$val" ] && return 0                # 已经是目标值, 视为成功
    sysctl -w "$key=$val" >/dev/null 2>&1 || return 1
    now=$(sysctl -n "$key" 2>/dev/null)
    [ "$now" = "$val" ] || return 1                # 写了没生效, 跳过
    echo "$key = $val" >> "$CONF"
    APPLIED=$((APPLIED+1)); OK_LIST="$OK_LIST\n  + $key = $val"
    return 0
}

# ---------- [0] 前置检查 ----------
[ "$(id -u)" = "0" ] || { err "请用 root 运行"; exit 1; }
command -v apk >/dev/null 2>&1 || { err "仅支持 Alpine Linux"; exit 1; }

sec "[0/7] 环境检测"
echo " 系统版本 : $(cat /etc/alpine-release 2>/dev/null || echo 未知)"
echo " 内核版本 : $(uname -r)"
echo " 架构     : $(uname -m)"
VIRT=$(cat /proc/1/cgroup 2>/dev/null | grep -qE 'lxc|docker' && echo "LXC/容器" || echo "可能是 KVM/独立机")
echo " 虚拟化   : $VIRT"
echo " 内存     : $(free -m 2>/dev/null | awk 'NR==2{print $2"MB 总 / "$3"MB 用"}')"
echo " 磁盘     : $(df -h / | awk 'NR==2{print $4" 可用"}')"

# DNS 保障 (无 DNS 会让后面 chrony 安装失败)
grep -q nameserver /etc/resolv.conf 2>/dev/null || {
    printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > /etc/resolv.conf
    ok "已写入默认 DNS (1.1.1.1 / 8.8.8.8)"
}

# ---------- [1/7] sysctl 智能优化 ----------
sec "[1/7] sysctl 智能探测与应用"
: > "$CONF"

# --- BBR 探测 (LXC 能不能用全看宿主机) ---
AVAIL=$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null)
if echo "$AVAIL" | grep -q bbr; then
    try_sysctl net.ipv4.tcp_congestion_control bbr \
        && ok "BBR 拥塞控制已启用 (宿主机内核支持)" \
        || warn "BBR 在可用列表但切换失败, 跳过"
    try_sysctl net.core.default_qdisc fq \
        && ok "fq 队列已启用" \
        || warn "default_qdisc=fq 无法修改 (LXC 常见), 跳过"
else
    warn "宿主机内核未加载 BBR 模块, 跳过 (LXC 无法自行 modprobe)"
    printf "  → 可用算法: %s\n" "${AVAIL:-未知}"
fi

# --- 通用 TCP/内核优化 (逐项探测, 能改就写) ---
try_sysctl net.ipv4.tcp_slow_start_after_idle 0     && ok "长连接空闲后不降速"       || SKIP_KEY="$SKIP_KEY tcp_slow_start_after_idle"
try_sysctl net.ipv4.tcp_mtu_probing 2               && ok "MTU 自动探测 (NAT 场景关键)" || SKIP_KEY="$SKIP_KEY tcp_mtu_probing"
try_sysctl net.ipv4.tcp_fastopen 3                  && ok "TCP FastOpen 已开启"       || SKIP_KEY="$SKIP_KEY tcp_fastopen"
try_sysctl net.ipv4.tcp_notsent_lowat 16384         && ok "降低发送缓冲占用"          || SKIP_KEY="$SKIP_KEY tcp_notsent_lowat"
try_sysctl net.ipv4.tcp_tw_reuse 1                  && ok "TIME_WAIT 快速复用"        || SKIP_KEY="$SKIP_KEY tcp_tw_reuse"
try_sysctl net.ipv4.tcp_fin_timeout 15              && ok "FIN 超时缩短"              || SKIP_KEY="$SKIP_KEY tcp_fin_timeout"
try_sysctl net.ipv4.tcp_keepalive_time 600          && ok "keepalive 间隔 600s"       || SKIP_KEY="$SKIP_KEY tcp_keepalive_time"
try_sysctl net.ipv4.tcp_keepalive_intvl 30          && ok "keepalive 探测间隔 30s"    || SKIP_KEY="$SKIP_KEY tcp_keepalive_intvl"
try_sysctl net.ipv4.tcp_keepalive_probes 5          && ok "keepalive 探测次数 5"      || SKIP_KEY="$SKIP_KEY tcp_keepalive_probes"

# --- 缓冲区扩容 (跨洋高延迟链路关键) ---
try_sysctl net.core.rmem_max 134217728              && ok "接收缓冲区上限 128MB"      || SKIP_KEY="$SKIP_KEY rmem_max"
try_sysctl net.core.wmem_max 134217728              && ok "发送缓冲区上限 128MB"      || SKIP_KEY="$SKIP_KEY wmem_max"
try_sysctl net.ipv4.tcp_rmem "4096 87380 134217728" && ok "TCP 接收缓冲动态范围"      || SKIP_KEY="$SKIP_KEY tcp_rmem"
try_sysctl net.ipv4.tcp_wmem "4096 65536 134217728" && ok "TCP 发送缓冲动态范围"      || SKIP_KEY="$SKIP_KEY tcp_wmem"

# --- 并发/队列 ---
try_sysctl net.core.somaxconn 65535                 && ok "监听队列 65535"            || SKIP_KEY="$SKIP_KEY somaxconn"
try_sysctl net.core.netdev_max_backlog 65535        && ok "网卡收包队列 65535"        || SKIP_KEY="$SKIP_KEY netdev_max_backlog"
try_sysctl net.ipv4.tcp_max_syn_backlog 65535       && ok "SYN 队列 65535"            || SKIP_KEY="$SKIP_KEY tcp_max_syn_backlog"
try_sysctl net.ipv4.ip_local_port_range "1024 65535" && ok "本地端口范围扩容"         || SKIP_KEY="$SKIP_KEY ip_local_port_range"

chmod 600 "$CONF"
rc-update add sysctl boot 2>/dev/null && ok "sysctl 开机自动加载已启用"

# ---------- [2/7] 文件描述符提升 (Xray 是 fd 密集型) ----------
sec "[2/7] 文件描述符提升"
if [ -f /etc/init.d/xray ]; then
    mkdir -p /etc/conf.d
    echo 'rc_ulimit="-n 1048576"' > /etc/conf.d/xray
    ok "xray 服务 fd 上限已设为 1048576 (重启 xray 后生效)"
else
    warn "未检测到 xray 服务, 跳过 (先跑部署脚本再优化也行)"
fi

# ---------- [3/7] 时间同步 (TLS 证书校验依赖准确时间) ----------
sec "[3/7] 时间同步"
TIME_OK=0
if command -v chronyd >/dev/null 2>&1; then
    TIME_OK=1
elif apk add --no-cache chrony >/dev/null 2>&1; then
    TIME_OK=1
fi
if [ "$TIME_OK" = "1" ]; then
    rc-update add chronyd default 2>/dev/null
    rc-service chronyd restart >/dev/null 2>&1
    sleep 2
    ok "chronyd 时间同步已启用 (当前时间: $(date '+%F %T'))"
else
    rc-update add ntpd default 2>/dev/null
    rc-service ntpd restart >/dev/null 2>&1
    ok "busybox ntpd 时间同步已启用 (chrony 安装失败, 降级方案)"
fi

# ---------- [4/7] 日志防膨胀 (小磁盘 NAT 鸡必备) ----------
sec "[4/7] 日志防膨胀"
mkdir -p /etc/periodic/weekly
cat > /etc/periodic/weekly/clean-xray-logs <<'CLEOF'
#!/bin/sh
# 每周检查 xray 日志, 超过 10MB 自动清空
for f in /var/log/xray*.log; do
    [ -f "$f" ] || continue
    SIZE=$(stat -c%s "$f" 2>/dev/null || echo 0)
    if [ "$SIZE" -gt 10485760 ]; then
        : > "$f"
        echo "$(date '+%F %T') 已清空超限日志: $f" >> /var/log/logclean.log
    fi
done
CLEOF
chmod 755 /etc/periodic/weekly/clean-xray-logs
ok "每周日志清理任务已部署 (>10MB 自动清空)"

# ---------- [5/7] crond 保障 (periodic 任务依赖它) ----------
sec "[5/7] crond 定时任务服务"
rc-update add crond default 2>/dev/null
rc-service crond restart >/dev/null 2>&1 \
    && ok "crond 已运行 (periodic weekly 任务由它触发)" \
    || warn "crond 启动异常, 手动检查: rc-service crond status"

# ---------- [6/7] 清理 ----------
sec "[6/7] 系统清理"
apk cache clean >/dev/null 2>&1 && ok "apk 缓存已清理"
rm -f /tmp/reip_raw.txt /tmp/setips_raw.txt 2>/dev/null

# ---------- [7/7] 汇总报告 ----------
sec "[7/7] 优化汇总报告"
echo ""
printf "${GREEN}本次成功应用 ${APPLIED} 项优化:${PLAIN}\n"
printf "$OK_LIST\n"
if [ -n "$SKIP_KEY" ]; then
    printf "${YELLOW}\n以下参数被 LXC 权限拦截 (宿主机限制, 属正常现象):${PLAIN}\n"
    for k in $SKIP_KEY; do echo "  - $k"; done
fi
echo ""
echo "── 持久化配置 ──────────────────────────────"
echo " sysctl : $CONF (重启自动加载)"
[ -f /etc/conf.d/xray ] && echo " fd上限 : /etc/conf.d/xray (rc_ulimit)"
echo " 日志   : /etc/periodic/weekly/clean-xray-logs"
echo ""
echo "── 后续建议 ──────────────────────────────"
[ -f /etc/init.d/xray ] && {
    rc-service xray restart >/dev/null 2>&1
    ok "xray 已重启 (fd 上限生效)"
}
printf "\n${CYAN}验证命令:${PLAIN}\n"
echo "  sysctl net.ipv4.tcp_congestion_control   # 看是否 bbr"
echo "  sysctl net.ipv4.tcp_slow_start_after_idle # 应为 0"
echo "  cat $CONF                       # 看全部已应用项"
printf "\n${GREEN}🎉 LXC NAT VPS 优化完成!${PLAIN}\n"
