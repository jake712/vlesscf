cat > /usr/local/bin/xctl <<'XEOF'
#!/bin/sh
# ============================================================
# xctl - Xray VLESS+WS 管理命令 (Alpine)
# 功能: replips 快捷替换优选IP(自动从整页文本抽取IP)并输出全部CDN链接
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

    # [0] 域名版: 跟随 CNAME 优选池自动切换 (推荐)
    if [ "$DOMAIN" != "YOUR_CF_DOMAIN" ]; then
        echo -e "${YELLOW}[0] 域名版 (跟随 DNS/CNAME 优选池, 自动更新, 推荐)${PLAIN}"
        echo -e "${CYAN}$(make_link "$DOMAIN" "CDN-域名版")${PLAIN}"
        echo ""
    fi

    # [1..N] 优选 IP 批量版
    if [ -s "$IPLIST" ]; then
        N=$(grep -c . "$IPLIST")
        echo -e "${YELLOW}[优选 IP 批量节点] 共 ${N} 条 (导入手机实测延迟, 留最快的)${PLAIN}"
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
    echo -e "${YELLOW}提示: 所有节点 SNI/Host 均为 ${DOMAIN}, 仅入口不同; CF 按域名回源, 任选最快的使用${PLAIN}"
    echo -e "${YELLOW}提示: xctl replips 可直接粘贴整页优选IP页面, 自动只留IP${PLAIN}"
    echo ""
}

# 清洗 IP 列表: 去空行/注释/重复
clean_iplist() {
    TMP=$(mktemp)
    grep -Ev '^\s*(#|$)' "$IPLIST" 2>/dev/null | awk '!seen[$0]++' > "$TMP" && mv "$TMP" "$IPLIST"
    chmod 600 "$IPLIST"
}

case "$1" in
    info) print_links ;;

    replips)
        # 快捷替换整个IP池 (自动从任意文本中抽取IP地址)
        # 用法1: xctl replips 1.2.3.4 5.6.7.8 ...   (命令行直接替换)
        # 用法2: xctl replips                        (粘贴整页文本, 自动只留IP)
        # 用法3: xctl replips -f /path/file.txt      (从文件读取)
        BAK="${IPLIST}.bak"
        [ -s "$IPLIST" ] && cp "$IPLIST" "$BAK"

        if [ "$2" = "-f" ] && [ -s "$3" ]; then
            SRC="$3"
        elif [ -n "$2" ]; then
            printf '%s\n' "$@" > /tmp/replips_raw.txt
            SRC="/tmp/replips_raw.txt"
        else
            echo "粘贴页面内容 (整页复制即可, 脚本自动只留IP, 结束按 Ctrl+D):"
            cat > /tmp/replips_raw.txt
            SRC="/tmp/replips_raw.txt"
        fi

        # 核心清洗: 从混杂文本中抽取所有 IPv4/IPv6, 去空行/注释/去重
        TMP=$(mktemp)
        {
            # IPv4 (含混在文字中的)
            grep -oE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' "$SRC" 2>/dev/null
            # IPv6 (简化匹配: 含冒号的十六进制段, 排除时间戳如 12:15)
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
            # 单个追加: xctl setips 1.2.3.4
            echo "$2" >> "$IPLIST"
            clean_iplist
            echo -e "${GREEN}✔ 已追加 $2, 当前列表:${PLAIN}"
            cat "$IPLIST"
        else
            # 交互式追加: 每行一个 IP, Ctrl+D 结束
            echo "追加 IP (每行一个, 结束按 Ctrl+D):"
            cat >> "$IPLIST"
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
        echo -e "${GREEN}✔ 端口已改为 $2, 记得同步修改 CF Origin Rules 的目标端口${PLAIN}"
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
        echo "  xctl replips                    粘贴整页优选IP页面, 自动只提取IP"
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
echo "✔ xctl 已更新完成, 可直接测试: xctl replips"
