#!/bin/sh
# =========================================================================
# Xray VLESS+WebSocket Alpine 一键部署脚本 (优选IP批量节点版 · 完全修改版)
# 用途: IPv4被墙时借 Cloudflare CDN 接收入站 (NAT VPS / LXC 适用)
# 架构: 客户端 -> CF(:443, 优选IP入口) -> 本机VLESS+WS -> 出网
#
# 选项:
#   -p <端口>   Xray 监听端口 (默认 2053; NAT VPS 建议用转发范围内端口)
#   -u <UUID>   自定义 UUID (默认自动生成)
#   -w <路径>   自定义 WS 路径 (默认随机)
#   -d <域名>   你的 CF 域名 (填了会生成完整分享链接)
#
# 管理命令 (部署完成后):
#   xctl info                       查看配置 + 输出全部节点链接
#   xctl replips <IP1> <IP2> ...    快捷替换整个IP池并输出新CDN链接
#   xctl replips                    粘贴整页优选IP页面, 自动只提取IP (连续两次回车结束)
#   xctl replips -f <文件>          从文件读取并提取IP
#   xctl setips <IP>                追加单个IP
#   xctl setport|setpath|setdomain|newuuid|start|stop|restart|status|log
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
        h) echo "用法: $0 [-p 端口] [-u UUID] [-w WS路径] [-d 你的CF域名]"; exit 0 ;;
        *) echo "未知选项"; exit 1 ;;
    esac
done

[ "$(id -u)" = "0" ] || { echo -e "${RED}请用 root 运行${PLAIN}"; exit 1; }
command -v apk >/dev/null 2>&1 || { echo -e "${RED}仅支持 Alpine Linux${PLAIN}"; exit 1; }

echo -e "${GREEN}=== Xray VLESS+WS 部署开始 (Alpine / NAT VPS / CF CDN) ===${PLAIN}"

# ===== [1/6] 依赖 =====
echo -e "${YELLOW}[1/6] 安装依赖...${PLAIN}"
if ! grep -q "nameserver" /etc/resolv.conf 2>/dev/null; then
    printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > /etc/resolv.conf
fi
apk update -q
apk add --no-cache curl unzip openrc

# ===== [2/6] 参数生成 =====
echo -e "${YELLOW}[2/6] 生成端口 / UUID / WS路径...${PLAIN}"
VPORT="${CPORT:-2053}"
UUID="${CUUID:-$(cat /proc/sys/kernel/random/uuid)}"
WSPATH="${CPATH:-/$(head -c 8 /dev/urandom | cksum | awk '{print $1}')}"
case "$WSPATH" in */) WSPATH="${WSPATH%/}" ;; esac
echo -e "${CYAN}✔ 端口: ${VPORT} (TCP) | UUID: ${UUID} | WS路径: ${WSPATH}${PLAIN}"

# ===== [3/6] 下载 Xray-core =====
echo -e "${YELLOW}[3/6] 下载 Xray-core...${PLAIN}"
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
echo -e "${CYAN}✔ Xray 已安装: $(/usr/local/bin/xray version | head -n1)${PLAIN}"

# ===== [3.5/6] 常见 CF 入口 IP 备选池 =====
# 注: 这些是通用示例 IP, 最有效的是用 https://cf.vvhan.com/ 实测结果,
#     用 xctl replips 粘贴整页快捷替换
echo -e "${YELLOW}[3.5/6] 初始化优选 IP 列表 (可稍后用 xctl replips 快捷更新)...${PLAIN}"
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

# ===== [4/6] 配置文件 (VLESS+WS, 无TLS, TLS由CF终结) =====
echo -e "${YELLOW}[4/6] 写入配置...${PLAIN}"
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
        "network": "ws",
        "wsSettings": { "path": "${WSPATH}" }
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
description="Xray VLESS+WS server"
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

# ---------- 新版 xctl: replips (快捷替换IP池 + 整页自动抽取IP, 连续两次回车结束) ----------
cat > /usr/local/bin/xctl <<'XEOF'
#!/bin/sh
# ============================================================
# xctl - Xray VLESS+WS 管理命令 (Alpine)
# replips: 快捷替换优选IP(支持粘贴整页自动抽取IP), 输出全部CDN链接
# 粘贴结束方式: 连续按两次回车 (页面中的单个空行不会截断)
# ============================================================
INFO=/etc/xray/info.env
CONF=/etc/xray/config.json
IPLIST=/etc/xray/cdn_ips.txt
GREEN='\033[0;32m'; YELLOW='\033[0;33m'; CYAN='\033[0;36m'; RED='\033[0;31m'; PLAIN='\033[0m'

[ "$(id -u)" = "0" ] || { echo "请用 root"; exit 1; }
[ -f "$INFO" ] || { echo "请先运行部署脚本"; exit 1; }
. "$INFO"

make_link() {
    # $1=入口IP或域名 $2=节点名
    echo "vless://${UUID}@$1:443?encryption=none&security=tls&sni=${DOMAIN}&fp=chrome&type=ws&host=${DOMAIN}&path=${WSPATH}#$2"
}

print_links() {
    echo ""
    echo -e "${GREEN}=== 当前配置 ===${PLAIN}"
    echo -e " 端口   : ${CYAN}${VPORT}${PLAIN} (TCP, CF Origin Rules 目标端口)"
    echo -e " UUID   : ${CYAN}${UUID}${PLAIN}"
    echo -e " WS路径 : ${CYAN}${WSPATH}${PLAIN}"
    echo -e " 域名   : ${CYAN}${DOMAIN}${PLAIN}"
    if [ "$DOMAIN" = "YOUR_CF_DOMAIN" ]; then
        echo -e "${YELLOW}  ⚠ 尚未设置域名, 用 xctl setdomain <域名> 补填${PLAIN}"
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
        echo -e "${YELLOW}⚠ 未找到 ${IPLIST}, 用 xctl replips 或 xctl setips 添加优选 IP${PLAIN}"
    fi
    echo ""
    echo -e "${YELLOW}提示: 所有节点 SNI/Host 均为 ${DOMAIN}, 仅入口不同; 换IP池无需重启xray${PLAIN}"
    echo -e "${YELLOW}提示: xctl replips 可直接粘贴整页优选IP页面, 连续两次回车结束${PLAIN}"
    echo ""
}

clean_iplist() {
    TMP=$(mktemp)
    grep -Ev '^\s*(#|$)' "$IPLIST" 2>/dev/null | awk '!seen[$0]++' > "$TMP" && mv "$TMP" "$IPLIST"
    chmod 600 "$IPLIST"
}

# 多行读取: 连续两次回车结束, 单个空行跳过继续
read_multiline() {
    # $1 = 目标输出文件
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

case "$1" in
    info) print_links ;;

    replips)
        # 用法1: xctl replips 1.2.3.4 5.6.7.8 ...   (命令行直接替换)
        # 用法2: xctl replips                        (粘贴整页文本, 连续两次回车结束)
        # 用法3: xctl replips -f /path/file.txt      (从文件读取)
        BAK="${IPLIST}.bak"
        [ -s "$IPLIST" ] && cp "$IPLIST" "$BAK"

        if [ "$2" = "-f" ] && [ -s "$3" ]; then
            SRC="$3"
        elif [ -n "$2" ]; then
            printf '%s\n' "$@" > /tmp/replips_raw.txt
            SRC="/tmp/replips_raw.txt"
        else
            echo "粘贴页面内容 (整页复制即可, 脚本自动只留IP, 连续按两次回车结束):"
            read_multiline /tmp/replips_raw.txt
            SRC="/tmp/replips_raw.txt"
        fi

        # 核心清洗: 从混杂文本中抽取 IPv4/IPv6, 排除时间戳/干扰项, 去重
        TMP=$(mktemp)
        {
            grep -oE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' "$SRC" 2>/dev/null
            grep -oE '\b([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}\b' "$SRC" 2>/dev/null \
                | grep -vE '^[0-9]{1,2}:[0-9]{2}$'
        } | grep -Ev '^(0\.0\.0\.0|127\.|255\.|8\.8\.8\.8$|1\.1\.1\.1$)' \
          | awk '!seen[$0]++' > "$TMP"

        [ -s "$TMP" ] || { echo -e "${RED}未从输入中提取到任何IP, 已保留原列表${PLAIN}"; rm -f "$TMP" /tmp/replips_raw.txt; exit 1; }
        mv "$TMP" "$IPLIST"; chmod 600 "$IPLIST"
        rm -f /tmp/replips_raw.txt

        echo -e "${GREEN}✔ 已从文本中提取 $(grep -c . "$IPLIST") 条 IP (旧列表备份: ${BAK})${PLAIN}"
        echo -e "${YELLOW}提取结果:${PLAIN}"
        cat "$IPLIST"
        echo ""
        print_links
    ;;

    setips)
        if [ -n "$2" ]; then
            echo "$2" >> "$IPLIST"
            clean_iplist
            echo -e "${GREEN}✔ 已追加 $2, 当前列表:${PLAIN}"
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
        [ -n "$2" ] || { echo "用法: xctl setport <端口>"; exit 1; }
        case "$2" in ''|*[!0-9]*) echo "端口必须是纯数字"; exit 1 ;; esac
        sed -i "s/\"port\": ${VPORT}/\"port\": $2/" "$CONF"
        sed -i "s/^VPORT=.*/VPORT=$2/" "$INFO"; . "$INFO"
        rc-service xray restart
        echo -e "${GREEN}✔ 端口已改为 $2, 记得同步修改 CF Origin Rules 目标端口${PLAIN}"
        print_links
    ;;

    setpath)
        [ -n "$2" ] || { echo "用法: xctl setpath /xxxx"; exit 1; }
        sed -i "s|\"path\": \"${WSPATH}\"|\"path\": \"$2\"|" "$CONF"
        sed -i "s|^WSPATH=.*|WSPATH=$2|" "$INFO"; . "$INFO"
        rc-service xray restart
        echo -e "${GREEN}✔ WS路径已更新${PLAIN}"; print_links
    ;;

    setdomain)
        [ -n "$2" ] || { echo "用法: xctl setdomain <域名>"; exit 1; }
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
        echo "用法:"
        echo "  xctl info                       查看配置 + 全部节点链接"
        echo "  xctl replips <IP1> <IP2> ...    快捷替换IP池并输出新CDN链接"
        echo "  xctl replips                    粘贴整页优选IP页面, 自动只提取IP (连续两次回车结束)"
        echo "  xctl replips -f <文件>          从文件读取并提取IP"
        echo "  xctl setips <IP>                追加单个IP"
        echo "  xctl setport <端口>             修改监听端口"
        echo "  xctl setpath /xx                修改WS路径"
        echo "  xctl setdomain <域名>           设置CF域名"
        echo "  xctl newuuid                    重新生成UUID"
        echo "  xctl start|stop|restart|status  服务管理"
        echo "  xctl log                        查看日志"
        ;;
esac
XEOF
sed -i 's/\r$//' /usr/local/bin/xctl
chmod 755 /usr/local/bin/xctl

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
    echo -e "${RED}⚠ 未检测到 ${VPORT} 监听, 查看日志: xctl log${PLAIN}"
fi

echo -e "\n${GREEN}========================================================${PLAIN}"
echo -e "${GREEN}🎉 VLESS+WS 部署完成！${PLAIN}"
echo -e " 端口   : ${VPORT}/TCP"
echo -e " UUID   : ${UUID}"
echo -e " WS路径 : ${WSPATH}"
echo -e " 管理   : xctl info / replips / setips / setport / setpath / setdomain / restart / log"
echo -e "${GREEN}========================================================${PLAIN}"
echo -e "${YELLOW}[Cloudflare 设置清单]${PLAIN}"
echo -e "  1. DNS: AAAA 记录 -> 2001:470:1f12:465::354 , 开小黄云(已代理)"
echo -e "  2. SSL/TLS: 加密模式 = 弹性"
echo -e "  3. 规则 > Origin Rules > 新建规则:"
echo -e "     匹配: 主机名 = 你的域名"
echo -e "     目标端口改写为: ${VPORT}"
echo -e "  4. NAT 面板: 转发 外部${VPORT}/TCP -> 容器${VPORT}/TCP (同端口最省事)"
echo -e "  5. 客户端: 连 域名:443, VLESS+WS+TLS, path=${WSPATH}"
echo -e "${YELLOW}[优选 IP 快捷更新]${PLAIN}"
echo -e "  · xctl replips                     粘贴 cf.vvhan.com 整页, 连续两次回车结束, 自动只留IP并输出新链接"
echo -e "  · xctl replips 1.2.3.4 5.6.7.8     命令行直接替换"
echo -e "  · xctl replips -f /tmp/ips.txt     从文件导入"
echo -e "  · 更换IP池无需重启 xray, 换完即用; 旧列表自动备份为 cdn_ips.txt.bak"
echo -e "${YELLOW}[别忘了] 先 warp o 关掉 WARP 全局再测试!${PLAIN}"
echo -e "${GREEN}========================================================${PLAIN}"
xctl info
