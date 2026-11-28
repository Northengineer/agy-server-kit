# 隨身家用自動化伺服器一鍵部署包 (`agy-server-kit`)

在任何一台 Windows 10/11 電腦／筆電執行一次，即可自動化設定為 24 小時家用自動化伺服器（區網 + Tailscale 外網直連 + 免密 SSH + Antigravity CLI 遠端控制）。

支援兩種部署方式：**終端機一行遠端部署**（無需隨身碟、無需預裝 Git）與 **隨身碟離線部署**。

## 方式一：終端機一行遠端部署（推薦）

在目標 Windows 主機開啟 **終端機／PowerShell（系統管理員）**，直接執行：

```powershell
irm https://raw.githubusercontent.com/Northengineer/agy-server-kit/main/Setup-Server.ps1 | iex
```

> 若要改用其他 GitHub 帳號的 SSH 公鑰，執行前先設定環境變數：
> ```powershell
> $env:AGY_GITHUB_USER = "你的GitHub帳號"
> irm https://raw.githubusercontent.com/Northengineer/agy-server-kit/main/Setup-Server.ps1 | iex
> ```

部署完成後，可用同一終端機遠端執行唯讀健康檢查：
```powershell
irm https://raw.githubusercontent.com/Northengineer/agy-server-kit/main/Verify-Server.ps1 | iex
```

## 方式二：隨身碟／本機部署

1. 若本機無 `authorized_keys.txt`，複製 `authorized_keys.example.txt` 改名為 `authorized_keys.txt`，每行貼上一組主控端 SSH 公鑰（若未建立，腳本會自動改從 `https://github.com/Northengineer.keys` 抓取）。
2. 雙擊執行 `Setup-Server.bat`（自動請求系統管理員權限）。
3. （選用）於系統管理員終端執行本機驗證：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\Verify-Server.ps1
   ```

## 自動化執行內容

- **彈窗修改電腦名稱**：可留空／取消略過；有改名會在最後詢問是否立即重開機。
- **電源設定**：插電永不待命／休眠、筆電闔蓋不動作。
- **網路與防火牆**：將 `Public` 網路改為 `Private`，安裝並開啟 **OpenSSH Server（TCP 22）**。
- **免密 SSH**：優先讀取本機 `authorized_keys.txt`，找不到時自動抓取 `https://github.com/<GitHubUser>.keys`，寫入管理員與使用者授權清單。
- **工作目錄與環境**：建立 `C:\ServerTasks` 並透過 `winget` 安裝 **Python 3.12（避開 WindowsApps stub）、Git、Tailscale**。
- **AGY CLI**：自動安裝 `agy`、刷新 `PATH` 並驗證 `agy --version`，寫入 `"toolPermission": "always-proceed"` 並將 `C:\ServerTasks` 加入 `trustedWorkspaces`。
- **防搶跑開機自啟**：註冊登入後 **延遲 30 秒** 啟動 `agy remote-control start` 的排程工作（`AgyRemoteControlDelayed`）。
- **斷電重開自動登入（選用）**：詢問是否啟用 Windows 自動登入；選擇啟用時自動解除 Windows Hello 限制並下載執行微軟官方 Sysinternals `Autologon64.exe`，由使用者於官方視窗輸入密碼並以 LSA Secret 加密保存（不在 Registry 留明文），確保斷電重開後自動進桌面觸發排程。
- **自動複製 SSH 指令**：優先選取具備預設閘道的實體網卡 IPv4（排除 WSL／Hyper-V／Tailscale 等虛擬介面），並將 `ssh 使用者@IP` 複製到剪貼簿。

## 最後手動步驟（約 30 秒）
*(如果剛剛有改電腦名稱，請先重開機進桌面再做這步)*
1. 打開 **Tailscale** 登入你的帳號（取得固定 `100.x.x.x` 外網直連 IP）。
2. 新開一個終端機執行：
   ```powershell
   agy
   ```
   依畫面完成一次 Google 帳號登入後，再執行：
   ```powershell
   agy remote-control start
   ```

## 檔案結構

| 檔案 | 說明 |
| --- | --- |
| `Setup-Server.bat` | 本機一鍵入口（自動提權並執行 `Setup-Server.ps1`） |
| `Setup-Server.ps1` | 核心部署腳本（同時相容本機與 `irm \| iex` 遠端執行） |
| `Verify-Server.ps1` | 唯讀健康檢查腳本（同時相容本機與 `irm \| iex` 遠端執行） |
| `authorized_keys.example.txt` | 本機免密 SSH 公鑰範本 |
| `authorized_keys.txt` | 本機公鑰清單（由 `.gitignore` 排除，不進版控） |
