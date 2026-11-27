# AGENTS.md - agy-server-kit 專案規範

## 專案定位
- Windows 24/7 家用自動化伺服器一鍵部署工具包（可攜式隨身碟部署）。
- 執行環境以 Windows 10/11 內建 **Windows PowerShell 5.1**（透過 `Setup-Server.bat` 呼叫 `powershell.exe`）為基準，同時相容 PowerShell 7+。

## 開發與編碼規範
- 腳本檔案須相容 Windows PowerShell 5.1 語法（避免使用僅限 PowerShell 7+ 的三元運算子 `?:`、null 合併運算子 `??` 或 `&&` 管線鏈）。
- 讀取含中文註解或 UTF-8 內容的文字檔時，一律明確加上 `-Encoding UTF8`（避免繁中 Windows CP950 編碼解析錯誤）。
- 判斷 `python` 是否已安裝時，須排除 `*\WindowsApps\python.exe`（Microsoft Store App Execution Alias stub）。
- 嚴禁將任何私鑰、Token、憑證或個人 `authorized_keys.txt` 提交進 Git；個人公鑰清單由 `.gitignore` 排除，範本維護於 `authorized_keys.example.txt`。

## 修改後驗證
- 修改 `.ps1` 腳本後，至少執行 PowerShell 語法解析檢查（`[System.Management.Automation.Language.Parser]::ParseFile`）。
- 不可在開發主機直接執行具系統修改副作用的 `Setup-Server.ps1`；本機僅執行唯讀的 `Verify-Server.ps1` 驗證輸出與錯誤處理。
