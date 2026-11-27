# 隨身家用自動化伺服器一鍵部署包 (`agy-server-kit`)

把這個資料夾整個複製到隨身碟或雲端硬碟，以後任何一台 Windows 電腦／筆電只要跑一次就能變成 24 小時家用自動化伺服器（支援區網 + 外網連線 + 免密 SSH）。

## 檔案結構

| 檔案 | 說明 |
| --- | --- |
| `Setup-Server.bat` | 一鍵入口（自動請求系統管理員權限並執行 `Setup-Server.ps1`） |
| `Setup-Server.ps1` | 核心部署腳本（電源、網路、OpenSSH、公鑰、工具、AGY CLI、排程） |
| `Verify-Server.ps1` | 唯讀健康檢查腳本，部署後驗證各項設定是否到位 |
| `authorized_keys.example.txt` | 免密 SSH 公鑰範本（複製為 `authorized_keys.txt` 後填入公鑰） |
| `authorized_keys.txt` | 實際使用的主控端 SSH 公鑰清單（已被 `.gitignore` 忽略，不進版控） |

## 使用步驟

### 0. 準備 SSH 公鑰（首次使用或更換主控電腦時）
1. 確認資料夾內有 `authorized_keys.txt`（若無，複製 `authorized_keys.example.txt` 並改名為 `authorized_keys.txt`）。
2. 每行貼上一組允許免密登入的主控端 SSH 公鑰（以 `#` 開頭與空行會自動略過）。

### 1. 雙擊執行 `Setup-Server.bat`
它會自動要求系統管理員權限並依序完成：
- **彈窗修改電腦名稱**（可留空／取消略過；有改名會在最後詢問是否立即重開機）。
- **電源設定**：插電永不休眠、筆電蓋上螢幕不動作。
- **網路與防火牆**：將 `Public` 網路改為 `Private`，安裝並開啟 **OpenSSH Server（TCP 22）**。
- **免密 SSH**：讀取 `authorized_keys.txt` 並寫入管理員與使用者授權清單（支援多組公鑰）。
- **工作目錄與環境**：建立 `C:\ServerTasks` 並透過 `winget` 安裝 **Python 3.12（會避開 WindowsApps stub）、Git、Tailscale**。
- **AGY CLI**：自動安裝 `agy`、刷新 `PATH` 並驗證 `agy --version`，寫入 `"toolPermission": "always-proceed"` 並將 `C:\ServerTasks` 加入 `trustedWorkspaces`。
- **防搶跑開機自啟**：註冊登入後 **延遲 30 秒** 才啟動 `agy remote-control start` 的排程工作（`AgyRemoteControlDelayed`），避免系統剛開機還沒載入憑證與網路就失敗。
- **自動複製 SSH 指令**：優先選取具備預設閘道的實體網卡 IPv4（排除 WSL／Hyper-V／Tailscale 等虛擬介面），並將 `ssh 使用者@IP` 自動複製到剪貼簿。

### 2. 完成最後兩個登入動作（約 30 秒）
*(如果剛剛有改電腦名稱，請先重開機進桌面再做這步)*
1. 打開 **Tailscale** 登入你的帳號（取得永久固定的 `100.x.x.x` 外網直連 IP）。
2. 新開一個終端機執行：
   ```powershell
   agy
   ```
   依畫面完成一次 Google 帳號登入後，再執行：
   ```powershell
   agy remote-control start
   ```

### 3. （選用）執行部署驗證
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Verify-Server.ps1
```
若要一併檢查 `C:\ProgramData\ssh\administrators_authorized_keys`，請以系統管理員身分執行終端機。

完成後即可把筆電蓋起來放在角落，從主電腦 SSH 或手機瀏覽器（`antigravity.google.com`）隨時遠端操控！
