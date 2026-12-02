#!/bin/sh
# =========================================================================
# Xray VLESS+XHTTP Alpine 一键部署脚本 (优选IP批量节点版 · 最终整合版)
# 用途: IPv4被墙时借 Cloudflare CDN 接收入站 (NAT VPS / LXC 适用)
# 架构: 客户端 -> CF(:443, 优选IP入口) -> 本机VLESS+XHTTP -> 出网
#
# ⚠ XHTTP 需要 Xray-core v24.9.30 或更高 (本脚本自动拉取 latest, 已满足)
#   · 服务端 mode=auto, 自动兼容 packet-up / stream-up / stream-one
#   · 客户端默认 mode=packet-up, CF 免费版场景兼容性最好
#   · 无需 nginx/Caddy 反代, Xray 直接监听即可被 CF 接入
#
# 选项:
#   -p <端口>   Xray 监听端口 (默认 2053; NAT VPS 建议用转发范围内端口)
#   -u <UUID>   自定义 UUID (默认自动生成)
#   -w <路径>   自定义 XHTTP 路径 (默认随机)
#   -d <域名>   你的 CF 域名 (填了会生成完整分享链接)
#
# 管理命令 (部署完成后, 直接输入 xset 进交互式选单):
#   xset                            交互式选单 (13项功能, 回车返回, q退出)
#   xset info                       查看配置 + 输出全部节点链接
#   xset reip <IP1> <IP2> ...       快捷替换整个IP池并输出新CDN链接
#   xset reip                       粘贴整页优选IP页面, 自动只提取IP (连续两次回车结束)
#   xset reip -f <文件>             从文件读取并提取IP
#   xset setips <IP>                追加单个IP
#   xset setport|setpath|setdomain|newuuid|start|stop|restart|status|log
# =========================================================================
set -e
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; CYAN='\033[0;36m'; PLAIN='\033[0m'

CPORT=""; CUUID=""; CPATH=""; CDOMAIN=""
while getopts "p:u:w:d:h" opt; do
    case $opt in
        p) CPORT=$OPTARG ;;
        u) CUUID=$OPTARG ;;
        w) CPATH=$OPTARG ;;
        d) CDOMAIN=$OPTARG ;;
        h) echo "用法: $0 [-p 端口] [-u UUID] [-w XHTTP路径] [-d 你的CF域名]"; exit 0 ;;
        *) echo "未知选项"; exit 1 ;;
    esac
done

[ "$(id -u)" = "0" ] || { echo -e "${RED}请用 root 运行${PLAIN}"; exit 1; }
command -v apk >/dev/null 2>&1 || { echo -e "${RED}仅支持 Alpine Linux${PLAIN}"; exit 1; }

echo -e "${GREEN}=== Xray VLESS+XHTTP 部署开始 (Alpine / NAT VPS / CF CDN) ===${PLAIN}"

# ===== [1/6] 依赖 =====
echo -e "${YELLOW}[1/6] 安装依赖...${PLAIN}"
if ! grep -q "nameserver" /etc/resolv.conf 2>/dev/null; then
    printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > /etc/resolv.conf
fi
apk update -q
apk add --no-cache curl unzip openrc

# ===== [2/6] 参数生成 =====
echo -e "${YELLOW}[2/6] 生成端口 / UUID / XHTTP路径...${PLAIN}"
VPORT="${CPORT:-2053}"
UUID="${CUUID:-$(cat /proc/sys/kernel/random/uuid)}"
WSPATH="${CPATH:-/$(head -c 8 /dev/urandom | cksum | awk '{print $1}')}"
case "$WSPATH" in */) WSPATH="${WSPATH%/}" ;; esac
echo -e "${CYAN}✔ 端口: ${VPORT} (TCP) | UUID: ${UUID} | XHTTP路径: ${WSPATH}${PLAIN}"

# ===== [3/6] 下载 Xray-core =====
echo -e "${YELLOW}[3/6] 下载 Xray-core (latest, 内置 XHTTP)...${PLAIN}"
ARCH=$(uname -m); case "$ARCH" in aarch64|arm64) XA="arm64-v8a" ;; *) XA="64" ;; esac
XURL="https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${XA}.zip"
rm -rf /tmp/xrayzip /tmp/xraybin
mkdir -p /tmp/xraybin /usr/local/bin /etc/xray /var/log
DL_OK=0
for u in "$XURL" "https://ghfast.top/$XURL" "https://gh-proxy.com/$XURL"; do
    if curl -fsSL --max-time 90 -o /tmp/xrayzip "$u"; then DL_OK=1; break; fi
done
[ "$DL_OK" = "1" ] && [ -s /tmp/xrayzip ] || { echo -e "${RED}Xray 下载失败${PLAIN}"; exit 1; }
unzip -qo /tmp/xrayzip -d /tmp/xraybin
[ -s /tmp/xraybin/xray ] || { echo -e "${RED}解压失败, 未找到 xray 二进制${PLAIN}"; exit 1; }
mv /tmp/xraybin/xray /usr/local/bin/xray
chmod 755 /usr/local/bin/xray
rm -rf /tmp/xrayzip /tmp/xraybin

# 版本检查: XHTTP 自 v24.9.30 起稳定
XVER=$(/usr/local/bin/xray version | head -n1 | awk '{print $2}')
case "$XVER" in
    v2[0-3].*|v24.[0-8].*|v24.9.[0-9]|v24.9.1[0-9]|v24.9.2[0-9])
        echo -e "${RED}⚠ 当前 Xray ${XVER} 版本过低, XHTTP 可能异常, 建议手动升级${PLAIN}" ;;
esac
echo -e "${CYAN}✔ Xray 已安装: $(/usr/local/bin/xray version | head -n1)${PLAIN}"

# ===== [3.5/6] 常见 CF 入口 IP 备选池 =====
echo -e "${YELLOW}[3.5/6] 初始化优选 IP 列表 (可稍后用 xset reip 快捷更新)...${PLAIN}"
if [ ! -s /etc/xray/cdn_ips.txt ]; then
cat > /etc/xray/cdn_ips.txt <<'EOF'
104.16.43.2
104.16.160.3
104.17.147.22
104.18.32.115
104.19.95.1
172.64.32.5
172.67.68.167
162.159.135.7
162.159.152.4
141.101.115.1
190.93.246.1
108.162.236.1
EOF
fi
chmod 600 /etc/xray/cdn_ips.txt

# ===== [4/6] 配置文件 (VLESS+XHTTP, 无TLS, TLS由CF终结) =====
echo -e "${YELLOW}[4/6] 写入配置 (VLESS+XHTTP)...${PLAIN}"
cat > /etc/xray/config.json <<EOF
{
  "log": {
    "loglevel": "warning",
    "access": "/var/log/xray-access.log",
    "error": "/var/log/xray-error.log"
  },
  "inbounds": [
    {
      "port": ${VPORT},
      "listen": "0.0.0.0",
      "protocol": "vless",
      "settings": {
        "clients": [
          { "id": "${UUID}", "level": 0 }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "xhttpSettings": {
          "path": "${WSPATH}",
          "mode": "auto"
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls"],
        "routeOnly": false
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "block" }
  ]
}
EOF
chmod 600 /etc/xray/config.json

cat > /etc/xray/info.env <<EOF
VPORT=${VPORT}
UUID=${UUID}
WSPATH=${WSPATH}
DOMAIN=${CDOMAIN:-YOUR_CF_DOMAIN}
EOF
chmod 600 /etc/xray/info.env

# ===== [5/6] OpenRC 服务单元 + 管理命令 =====
echo -e "${YELLOW}[5/6] 写入服务单元与管理命令...${PLAIN}"
cat > /etc/init.d/xray <<'SEOF'
#!/sbin/openrc-run
name="xray"
description="Xray VLESS+XHTTP server"
command="/usr/local/bin/xray"
command_args="run -c /etc/xray/config.json"
command_background="yes"
pidfile="/run/xray.pid"
output_log="/var/log/xray.log"
error_log="/var/log/xray.log"
depend() { need net; }
SEOF
sed -i 's/\r$//' /etc/init.d/xray
chmod +x /etc/init.d/xray

# ---------- xset: 交互式选单 + 全部子命令 ----------
cat > /usr/local/bin/xset <<'XEOF'
#!/bin/sh
# ============================================================
# xset - Xray VLESS+XHTTP 管理命令
# 直接运行 xset 显示交互式选单; 子命令用法照旧
# reip: 快捷替换优选IP(支持粘贴整页自动抽取IP), 连续两次回车结束
# ============================================================
INFO=/etc/xray/info.env
CONF=/etc/xray/config.json
IPLIST=/etc/xray/cdn_ips.txt
GREEN='\033[0;32m'; YELLOW='\033[0;33m'; CYAN='\033[0;36m'; RED='\033[0;31m'; PLAIN='\033[0m'

[ "$(id -u)" = "0" ] || { echo "请用 root"; exit 1; }
[ -f "$INFO" ] || { echo "请先运行部署脚本"; exit 1; }
. "$INFO"

# XHTTP 客户端模式: packet-up (CF 兼容最好) / stream-up / stream-one / auto
XMODE="${XMODE:-packet-up}"

make_link() {
    echo "vless://${UUID}@$1:443?encryption=none&security=tls&sni=${DOMAIN}&fp=chrome&alpn=h2%2Chttp%2F1.1&type=xhttp&host=${DOMAIN}&path=${WSPATH}&mode=${XMODE}#$2"
}

print_links() {
    echo ""
    echo -e "${GREEN}=== 当前配置 ===${PLAIN}"
    echo -e " 端口       : ${CYAN}${VPORT}${PLAIN} (TCP, CF Origin Rules 目标端口)"
    echo -e " UUID       : ${CYAN}${UUID}${PLAIN}"
    echo -e " XHTTP 路径 : ${CYAN}${WSPATH}${PLAIN}"
    echo -e " 域名       : ${CYAN}${DOMAIN}${PLAIN}"
    echo -e " 客户端模式 : ${CYAN}${XMODE}${PLAIN} (服务端 auto 全兼容)"
    if [ "$DOMAIN" = "YOUR_CF_DOMAIN" ]; then
        echo -e "${YELLOW}  ⚠ 尚未设置域名, 用 xset setdomain <域名> 补填${PLAIN}"
    fi
    echo ""
    if [ "$DOMAIN" != "YOUR_CF_DOMAIN" ]; then
        echo -e "${YELLOW}[0] 域名版 (跟随 DNS/CNAME 优选池, 自动更新, 推荐)${PLAIN}"
        echo -e "${CYAN}$(make_link "$DOMAIN" "CDN-域名版")${PLAIN}"
        echo ""
    fi
    if [ -s "$IPLIST" ]; then
        N=$(grep -c . "$IPLIST")
        echo -e "${YELLOW}[优选 IP 批量节点] 共 ${N} 条${PLAIN}"
        i=1
        while read -r ip; do
            [ -z "$ip" ] && continue
            case "$ip" in \#*) continue ;; esac
            echo -e "${CYAN}$(make_link "$ip" "CDN-${i}-${ip}")${PLAIN}"
            i=$((i+1))
        done < "$IPLIST"
    else
        echo -e "${YELLOW}⚠ 未找到 ${IPLIST}, 用 xset reip 或 xset setips 添加优选 IP${PLAIN}"
    fi
    echo ""
    echo -e "${YELLOW}提示: 所有节点 SNI/Host/Path 均为 ${DOMAIN}${WSPATH}, 仅入口 IP 不同; 换IP池无需重启xray${PLAIN}"
    echo -e "${YELLOW}提示: 默认 mode=packet-up (CF 兼容最好); 改 stream-up 可 export XMODE=stream-up 后再跑 xset info${PLAIN}"
    echo -e "${YELLOW}提示: xset reip 可直接粘贴整页优选IP页面, 连续两次回车结束${PLAIN}"
    echo ""
}

clean_iplist() {
    TMP=$(mktemp)
    grep -Ev '^\s*(#|$)' "$IPLIST" 2>/dev/null | awk '!seen[$0]++' > "$TMP" && mv "$TMP" "$IPLIST"
    chmod 600 "$IPLIST"
}

read_multiline() {
    : > "$1"
    EMPTY=0
    while IFS= read -r line; do
        if [ -z "$line" ]; then
            EMPTY=$((EMPTY+1))
            [ "$EMPTY" -ge 2 ] && break
            continue
        fi
        EMPTY=0
        echo "$line" >> "$1"
    done
}

extract_ips() {
    {
        grep -oE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' "$1" 2>/dev/null
        grep -oE '\b([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}\b' "$1" 2>/dev/null \
            | grep -vE '^[0-9]{1,2}:[0-9]{2}$'
    } | grep -Ev '^(0\.0\.0\.0|127\.|255\.|8\.8\.8\.8$|1\.1\.1\.1$)' \
      | awk '!seen[$0]++'
}

show_menu() {
    echo ""
    echo -e "${GREEN}========================================${PLAIN}"
    echo -e "${GREEN}   Xray VLESS+XHTTP 管理选单  (xset)${PLAIN}"
    echo -e "${GREEN}========================================${PLAIN}"
    echo -e " 端口: ${CYAN}${VPORT}${PLAIN}  域名: ${CYAN}${DOMAIN}${PLAIN}  IP池: ${CYAN}$( [ -s "$IPLIST" ] && grep -c . "$IPLIST" || echo 0 ) 条${PLAIN}"
    echo -e "${GREEN}----------------------------------------${PLAIN}"
    echo -e " ${CYAN}1${PLAIN}) 查看全部节点链接       (info)"
    echo -e " ${CYAN}2${PLAIN}) 粘贴整页换IP池         (reip)"
    echo -e " ${CYAN}3${PLAIN}) 手动输入IP替换IP池     (reip <IP>)"
    echo -e " ${CYAN}4${PLAIN}) 追加单个IP             (setips)"
    echo -e " ${CYAN}5${PLAIN}) 修改监听端口           (setport)"
    echo -e " ${CYAN}6${PLAIN}) 修改XHTTP路径          (setpath)"
    echo -e " ${CYAN}7${PLAIN}) 设置CF域名             (setdomain)"
    echo -e " ${CYAN}8${PLAIN}) 重新生成UUID           (newuuid)"
    echo -e " ${CYAN}9${PLAIN}) 启动服务               (start)"
    echo -e " ${CYAN}10${PLAIN}) 停止服务              (stop)"
    echo -e " ${CYAN}11${PLAIN}) 重启服务              (restart)"
    echo -e " ${CYAN}12${PLAIN}) 查看服务状态          (status)"
    echo -e " ${CYAN}13${PLAIN}) 查看日志              (log)"
    echo -e " ${CYAN}0${PLAIN}) 退出"
    echo -e "${GREEN}----------------------------------------${PLAIN}"
    printf "请选择 [0-13]: "
}

menu_reip() {
    echo ""
    echo -e "${YELLOW}[1] 粘贴整页优选IP页面 (自动抽取IP)${PLAIN}"
    echo -e "${YELLOW}[2] 手动输入IP (每行一个)${PLAIN}"
    echo -e "${YELLOW}[3] 从文件导入 (输入文件路径)${PLAIN}"
    printf "请选择 [1-3]: "
    read -r m
    BAK="${IPLIST}.bak"
    [ -s "$IPLIST" ] && cp "$IPLIST" "$BAK"
    case "$m" in
        2)
            echo "输入IP (每行一个, 连续按两次回车结束):"
            read_multiline /tmp/reip_raw.txt
            SRC="/tmp/reip_raw.txt"
            ;;
        3)
            printf "文件路径: "
            read -r fp
            [ -s "$fp" ] || { echo -e "${RED}文件不存在或为空${PLAIN}"; return 1; }
            SRC="$fp"
            ;;
        *)
            echo "粘贴页面内容 (整页复制即可, 脚本自动只留IP, 连续按两次回车结束):"
            read_multiline /tmp/reip_raw.txt
            SRC="/tmp/reip_raw.txt"
            ;;
    esac
    TMP=$(mktemp)
    extract_ips "$SRC" > "$TMP"
    [ -s "$TMP" ] || { echo -e "${RED}未提取到任何IP, 已保留原列表${PLAIN}"; rm -f "$TMP"; return 1; }
    mv "$TMP" "$IPLIST"; chmod 600 "$IPLIST"
    rm -f /tmp/reip_raw.txt
    echo -e "${GREEN}✔ 已提取 $(grep -c . "$IPLIST") 条 IP (备份: ${BAK})${PLAIN}"
    print_links
}

ask() {
    printf "%s" "$1"
    read -r ans
    echo "$ans"
}

case "$1" in
    "")
        while true; do
            show_menu
            read -r choice
            case "$choice" in
                1) print_links ;;
                2) menu_reip ;;
                3)
                    printf "输入IP (空格分隔多个): "
                    read -r ips
                    [ -n "$ips" ] && xset reip $ips || echo -e "${RED}未输入IP${PLAIN}"
                    ;;
                4)
                    printf "要追加的IP: "
                    read -r ip
                    [ -n "$ip" ] && xset setips "$ip" || echo -e "${RED}未输入IP${PLAIN}"
                    ;;
                5) p=$(ask "新端口: "); [ -n "$p" ] && xset setport "$p" ;;
                6) p=$(ask "新XHTTP路径(如/abc): "); [ -n "$p" ] && xset setpath "$p" ;;
                7) p=$(ask "CF域名: "); [ -n "$p" ] && xset setdomain "$p" ;;
                8) xset newuuid ;;
                9) xset start ;;
                10) xset stop ;;
                11) xset restart ;;
                12) xset status ;;
                13) xset log ;;
                0) echo "再见!"; exit 0 ;;
                *) echo -e "${RED}无效选择${PLAIN}" ;;
            esac
            echo ""
            printf "按回车返回选单 (q退出): "
            read -r again
            [ "$again" = "q" ] && { echo "再见!"; exit 0; }
        done
        ;;

    info) print_links ;;

    reip|replips)
        BAK="${IPLIST}.bak"
        [ -s "$IPLIST" ] && cp "$IPLIST" "$BAK"

        if [ "$2" = "-f" ] && [ -s "$3" ]; then
            SRC="$3"
        elif [ -n "$2" ]; then
            printf '%s\n' "$@" > /tmp/reip_raw.txt
            if [ -z "$(extract_ips /tmp/reip_raw.txt | head -n1)" ]; then
                echo -e "${YELLOW}⚠ 参数中未检测到IP (可能整页误粘到命令行), 自动切换为粘贴模式${PLAIN}"
                echo "粘贴页面内容 (整页复制即可, 连续按两次回车结束):"
                read_multiline /tmp/reip_raw.txt
            fi
            SRC="/tmp/reip_raw.txt"
        else
            echo "粘贴页面内容 (整页复制即可, 脚本自动只留IP, 连续按两次回车结束):"
            read_multiline /tmp/reip_raw.txt
            SRC="/tmp/reip_raw.txt"
        fi

        TMP=$(mktemp)
        extract_ips "$SRC" > "$TMP"
        [ -s "$TMP" ] || { echo -e "${RED}未从输入中提取到任何IP, 已保留原列表${PLAIN}"; rm -f "$TMP" /tmp/reip_raw.txt; exit 1; }
        mv "$TMP" "$IPLIST"; chmod 600 "$IPLIST"
        rm -f /tmp/reip_raw.txt

        echo -e "${GREEN}✔ 已提取 $(grep -c . "$IPLIST") 条 IP (旧列表备份: ${BAK})${PLAIN}"
        echo -e "${YELLOW}提取结果:${PLAIN}"
        cat "$IPLIST"
        echo ""
        print_links
    ;;

    setips)
        if [ -n "$2" ]; then
            echo "$2" >> "$IPLIST"
            clean_iplist
            echo -e "${GREEN}✔ 已追加 $2, 当前列表 ($(grep -c . "$IPLIST") 条):${PLAIN}"
            cat "$IPLIST"
        else
            echo "追加 IP (每行一个, 连续按两次回车结束):"
            read_multiline /tmp/setips_raw.txt
            cat /tmp/setips_raw.txt >> "$IPLIST"
            rm -f /tmp/setips_raw.txt
            clean_iplist
            echo -e "${GREEN}✔ 已保存, 当前列表 ($(grep -c . "$IPLIST") 条):${PLAIN}"
            cat "$IPLIST"
        fi
        print_links
    ;;

    setport)
        [ -n "$2" ] || { echo "用法: xset setport <端口>"; exit 1; }
        case "$2" in ''|*[!0-9]*) echo "端口必须是纯数字"; exit 1 ;; esac
        sed -i "s/\"port\": ${VPORT}/\"port\": $2/" "$CONF"
        sed -i "s/^VPORT=.*/VPORT=$2/" "$INFO"; . "$INFO"
        rc-service xray restart
        echo -e "${GREEN}✔ 端口已改为 $2, 记得同步修改 CF Origin Rules 目标端口${PLAIN}"
        print_links
    ;;

    setpath)
        [ -n "$2" ] || { echo "用法: xset setpath /xxxx"; exit 1; }
        sed -i "s|\"path\": \"${WSPATH}\"|\"path\": \"$2\"|" "$CONF"
        sed -i "s|^WSPATH=.*|WSPATH=$2|" "$INFO"; . "$INFO"
        rc-service xray restart
        echo -e "${GREEN}✔ XHTTP 路径已更新${PLAIN}"; print_links
    ;;

    setdomain)
        [ -n "$2" ] || { echo "用法: xset setdomain <域名>"; exit 1; }
        case "$2" in *[!0-9a-zA-Z.-]*) echo "域名含非法字符"; exit 1 ;; esac
        sed -i "s/^DOMAIN=.*/DOMAIN=$2/" "$INFO"; . "$INFO"
        echo -e "${GREEN}✔ 域名已更新${PLAIN}"; print_links
    ;;

    newuuid)
        NU=$(cat /proc/sys/kernel/random/uuid)
        sed -i "s/\"id\": \"${UUID}\"/\"id\": \"${NU}\"/" "$CONF"
        sed -i "s/^UUID=.*/UUID=${NU}/" "$INFO"; . "$INFO"
        rc-service xray restart
        echo -e "${GREEN}✔ UUID 已更新 (所有节点链接随之变化)${PLAIN}"; print_links
    ;;

    start|stop|restart|status)
        rc-service xray "$1"
    ;;

    log)
        tail -n 50 /var/log/xray.log
    ;;

    *)
        echo "用法: xset                          交互式选单"
        echo "      xset info                     查看配置 + 全部节点链接"
        echo "      xset reip <IP1> <IP2> ...     快捷替换IP池并输出新CDN链接"
        echo "      xset reip                     粘贴整页优选IP页面 (连续两次回车结束)"
        echo "      xset reip -f <文件>           从文件读取并提取IP"
        echo "      xset setips <IP>              追加单个IP"
        echo "      xset setport|setpath|setdomain|newuuid <值>"
        echo "      xset start|stop|restart|status|log"
        ;;
esac
XEOF
sed -i 's/\r$//' /usr/local/bin/xset
chmod 755 /usr/local/bin/xset
rm -f /usr/local/bin/xctl 2>/dev/null || true

# ===== [6/6] 启动 =====
echo -e "${YELLOW}[6/6] 启动服务...${PLAIN}"
rc-update add xray default
rc-service xray stop 2>/dev/null || true
rc-service xray start
sleep 2
rc-service xray status || true

# 监听验证
if ss -tln 2>/dev/null | grep -q ":${VPORT} " || netstat -tln 2>/dev/null | grep -q ":${VPORT} "; then
    echo -e "${GREEN}✔ 端口 ${VPORT}/TCP 监听正常${PLAIN}"
else
    echo -e "${RED}⚠ 未检测到 ${VPORT} 监听, 查看日志: xset log${PLAIN}"
fi

echo -e "\n${GREEN}========================================================${PLAIN}"
echo -e "${GREEN}🎉 VLESS+XHTTP 部署完成！${PLAIN}"
echo -e " 端口       : ${VPORT}/TCP"
echo -e " UUID       : ${UUID}"
echo -e " XHTTP 路径 : ${WSPATH}"
echo -e " 服务端模式 : auto (兼容全部客户端模式)"
echo -e " 客户端模式 : packet-up (默认, CF 兼容最好)"
echo -e " 管理       : 输入 xset 进交互式选单 (推荐)"
echo -e "${GREEN}========================================================${PLAIN}"
echo -e "${YELLOW}[Cloudflare 设置清单]${PLAIN}"
echo -e "  1. DNS: AAAA 记录 -> 你的IPv6 , 开小黄云(已代理)"
echo -e "  2. SSL/TLS: 加密模式 = 弹性"
echo -e "  3. 规则 > Origin Rules > 新建规则:"
echo -e "     匹配: 主机名 = 你的域名"
echo -e "     目标端口改写为: ${VPORT}"
echo -e "  4. NAT 面板: 转发 外部${VPORT}/TCP -> 容器${VPORT}/TCP (同端口最省事)"
echo -e "  5. 客户端: 连 域名:443, VLESS+XHTTP+TLS, path=${WSPATH}, mode=packet-up"
echo -e "${YELLOW}[XHTTP vs WS 关键差异]${PLAIN}"
echo -e "  · XHTTP 用普通 HTTP/2 / HTTP/1.1 请求传输, 不依赖 WebSocket Upgrade"
echo -e "  · 抗主动探测更强, 原生支持 HTTP/3 / QUIC 经 CDN"
echo -e "  · 服务端 auto 自动协商 packet-up / stream-up / stream-one"
echo -e "  · 客户端 mode 取值: packet-up (CF 推荐) / stream-up / stream-one / auto"
echo -e "${YELLOW}[优选 IP 快捷更新]${PLAIN}"
echo -e "  · xset reip                     粘贴 cf.vvhan.com 整页, 连续两次回车结束, 自动只留IP"
echo -e "  · xset reip 1.2.3.4 5.6.7.8     命令行直接替换"
echo -e "  · xset reip -f /tmp/ips.txt     从文件导入"
echo -e "  · 更换IP池无需重启 xray, 换完即用; 旧列表自动备份为 cdn_ips.txt.bak"
echo -e "${YELLOW}[别忘了] 先 warp o 关掉 WARP 全局再测试!${PLAIN}"
echo -e "${GREEN}========================================================${PLAIN}"
xset info
