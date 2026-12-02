# CF CDN + Xray XHTTP
CF CDN + Xray XHTTP

運行環境:alpine

VPS 一鍵安裝

```
wget -qO- https://raw.githubusercontent.com/jake712/vlesscf/main/x.sh | sh -s -- -p 端口 -d 域名
```
## 常用指令

| 功能 | 命令 | 說明 |
|:---|:---|:---|
| **交互式選單** | `xset` | 直接輸入顯示數字選單，按編號執行，回車返回選單，`q` 退出 |
| 查看全部節點 | `xset info` | 配置 + 域名版 + 全部IP版 vless 連結 |
| 整頁粘貼換IP | `xset reip` | 粘貼 vvhan 整頁 → 連續兩次回車結束 → 自動只留IP → 輸出新連結 |
| 命令行換IP | `xset reip 1.2.3.4 5.6.7.8` | 直接替換（無IP時自動切換粘貼模式） |
| 文件導入 | `xset reip -f /tmp/ips.txt` | 從文件讀取 |
| 追加單IP | `xset setips 1.2.3.4` | 追加模式 |
| 改端口/路徑/域名/UUID | `setport` / `setpath` / `setdomain` / `newuuid` | 自動重啟並輸出新連結 |
| 服務管理 | `start` / `stop` / `restart` / `status` / `log` | OpenRC |


youtube:https://youtu.be/TUNCVJnH4gY

```
#測試中加速代碼
wget -qO- https://raw.githubusercontent.com/jake712/vlesscf/main/x.sh | sh -s -- -p 端口 -d 域名
```
