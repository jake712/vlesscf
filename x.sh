cat > /usr/local/bin/xset <<'XEOF'
#!/bin/sh
# ============================================================
# xset - Xray VLESS+WS 管理命令 (Alpine)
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

make_link() {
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
        echo -e "${YELLOW}  ⚠ 尚未设置域名${PLAIN}"
    fi
    echo ""
    if [ "$DOMAIN" != "YOUR_CF_DOMAIN" ]; then
        echo -e "${YELLOW}[0] 域名版 (跟随 DNS/CNAME 优选池, 推荐)${PLAIN}"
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
    fi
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

# ---------- 交互式选单 ----------
show_menu() {
    echo ""
    echo -e "${GREEN}========================================${PLAIN}"
    echo -e "${GREEN}   Xray VLESS+WS 管理选单  (xset)${PLAIN}"
    echo -e "${GREEN}========================================${PLAIN}"
    echo -e " 端口: ${CYAN}${VPORT}${PLAIN}  域名: ${CYAN}${DOMAIN}${PLAIN}  IP池: ${CYAN}$( [ -s "$IPLIST" ] && grep -c . "$IPLIST" || echo 0 ) 条${PLAIN}"
    echo -e "${GREEN}----------------------------------------${PLAIN}"
    echo -e " ${CYAN}1${PLAIN}) 查看全部节点链接      (info)"
    echo -e " ${CYAN}2${PLAIN}) 粘贴整页换IP池        (reip)"
    echo -e " ${CYAN}3${PLAIN}) 命令行/IP列表替换IP池  (reip <IP>)"
    echo -e " ${CYAN}4${PLAIN}) 追加单个IP            (setips)"
    echo -e " ${CYAN}5${PLAIN}) 修改监听端口          (setport)"
    echo -e " ${CYAN}6${PLAIN}) 修改WS路径            (setpath)"
    echo -e " ${CYAN}7${PLAIN}) 设置CF域名            (setdomain)"
    echo -e " ${CYAN}8${PLAIN}) 重新生成UUID          (newuuid)"
    echo -e " ${CYAN}9${PLAIN}) 启动服务              (start)"
    echo -e " ${CYAN}10${PLAIN}) 停止服务             (stop)"
    echo -e " ${CYAN}11${PLAIN}) 重启服务             (restart)"
    echo -e " ${CYAN}12${PLAIN}) 查看服务状态         (status)"
    echo -e " ${CYAN}13${PLAIN}) 查看日志             (log)"
    echo -e " ${CYAN}0${PLAIN}) 退出"
    echo -e "${GREEN}----------------------------------------${PLAIN}"
    printf "请选择 [0-13]: "
}

# ---------- 交互式 reip: 询问IP或粘贴 ----------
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
            echo "粘贴页面内容 (整页复制即可, 连续按两次回车结束):"
            read_multiline /tmp/reip_raw.txt
            SRC="/tmp/reip_raw.txt"
            ;;
    esac
    TMP=$(mktemp)
    extract_ips "$SRC" > "$TMP"
    [ -s "$TMP" ] || { echo -e "${RED}未提取到任何IP, 已保留原列表${PLAIN}"; rm -f "$TMP"; return 1; }
    mv "$TMP" "$IPLIST"; chmod 600 "$IPLIST"
    echo -e "${GREEN}✔ 已提取 $(grep -c . "$IPLIST") 条 IP (备份: ${BAK})${PLAIN}"
    print_links
}

# 交互模式下带提示的输入
ask() {
    printf "%s" "$1"
    read -r ans
    echo "$ans"
}

case "$1" in
    "")  # ---- 无参数: 进入交互选单循环 ----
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
                6) p=$(ask "新WS路径(如/abc): "); [ -n "$p" ] && xset setpath "$p" ;;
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
                echo -e "${YELLOW}⚠ 参数中未检测到IP, 自动切换为粘贴模式${PLAIN}"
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
        echo -e "${GREEN}✔ 端口已改为 $2${PLAIN}"
        print_links
    ;;

    setpath)
        [ -n "$2" ] || { echo "用法: xset setpath /xxxx"; exit 1; }
        sed -i "s|\"path\": \"${WSPATH}\"|\"path\": \"$2\"|" "$CONF"
        sed -i "s|^WSPATH=.*|WSPATH=$2|" "$INFO"; . "$INFO"
        rc-service xray restart
        echo -e "${GREEN}✔ WS路径已更新${PLAIN}"; print_links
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
        echo -e "${GREEN}✔ UUID 已更新${PLAIN}"; print_links
    ;;

    start|stop|restart|status)
        rc-service xray "$1"
    ;;

    log)
        tail -n 50 /var/log/xray.log
    ;;

    *)
        echo "用法: xset           交互式选单"
        echo "      xset info                      查看配置 + 全部节点链接"
        echo "      xset reip <IP1> <IP2> ...      快捷替换IP池"
        echo "      xset reip                      粘贴整页优选IP页面 (连续两次回车结束)"
        echo "      xset reip -f <文件>            从文件读取并提取IP"
        echo "      xset setips <IP>               追加单个IP"
        echo "      xset setport|setpath|setdomain <值>"
        echo "      xset newuuid|start|stop|restart|status|log"
        ;;
esac
XEOF
sed -i 's/\r$//' /usr/local/bin/xset
chmod 755 /usr/local/bin/xset
echo "✔ xset 已更新 (含交互式选单), 直接输入: xset"
