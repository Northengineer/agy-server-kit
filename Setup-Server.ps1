# Portable 24/7 Home Automation Server Setup (AGY + OpenSSH + Tailscale + Python/Git)
# Supports both local execution (Setup-Server.bat) and one-line remote execution:
#   irm https://raw.githubusercontent.com/Northengineer/agy-server-kit/main/Setup-Server.ps1 | iex
param(
    [string]$GitHubUser = $(if ($env:AGY_GITHUB_USER) { $env:AGY_GITHUB_USER } else { "Northengineer" })
)

$ErrorActionPreference = "Continue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Verify Administrator privileges (required when invoked directly via irm | iex)
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error "This script requires Administrator privileges. Please open Terminal / PowerShell as Administrator and run again."
    return
}

$AuthorizedKeysFile = if ($PSScriptRoot) { Join-Path $PSScriptRoot "authorized_keys.txt" } else { $null }
$WorkDir = "C:\ServerTasks"

function Write-Step($msg) {
    Write-Host "`n==> $msg" -ForegroundColor Cyan
}

function Refresh-EnvPath {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = "$userPath;$machinePath"
}

# 0. Popup to optionally rename this computer
Add-Type -AssemblyName Microsoft.VisualBasic
$currentName = $env:COMPUTERNAME
$newName = [Microsoft.VisualBasic.Interaction]::InputBox(
    "Current computer name: $currentName`n`nEnter a new computer name (letters/numbers/hyphens, max 15 chars), or leave blank / Cancel to keep '$currentName':",
    "Rename Server (Optional)",
    ""
)
$needsReboot = $false
if (-not [string]::IsNullOrWhiteSpace($newName)) {
    $cleanName = $newName.Trim()
    if ($cleanName -ne $currentName) {
        try {
            Rename-Computer -NewName $cleanName -Force -ErrorAction Stop
            $needsReboot = $true
            Write-Host "Computer will be renamed to '$cleanName' after reboot." -ForegroundColor Green
        } catch {
            Write-Warning "Failed to rename computer to '$cleanName': $_"
        }
    }
}

# 1. Power Management: Never sleep on AC, Do nothing on lid close
Write-Step "1/9 Configuring power settings (never sleep on AC, ignore lid close)..."
powercfg /change standby-timeout-ac 0 | Out-Null
powercfg /change hibernate-timeout-ac 0 | Out-Null
powercfg /setacvalueindex SCHEME_CURRENT 4f971e89-eebd-4455-a8de-9e59040e7347 5ca83367-6e45-459f-a27b-476b1d01c936 0 | Out-Null
powercfg /setactive SCHEME_CURRENT | Out-Null
Write-Host "Power settings updated." -ForegroundColor Green

# 2. Network Profile -> Private
Write-Step "2/9 Setting active network profiles to Private..."
Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq "Public" } | ForEach-Object {
    try {
        Set-NetConnectionProfile -InterfaceIndex $_.InterfaceIndex -NetworkCategory Private
        Write-Host "Set $($_.Name) ($($_.InterfaceAlias)) to Private." -ForegroundColor Green
    } catch {
        Write-Warning "Could not change $($_.Name) to Private: $_"
    }
}

# 3. Install & Start OpenSSH Server + Firewall
Write-Step "3/9 Installing and enabling OpenSSH Server..."
$sshCap = Get-WindowsCapability -Online | Where-Object Name -like 'OpenSSH.Server*'
if ($sshCap -and $sshCap.State -ne 'Installed') {
    Add-WindowsCapability -Online -Name $sshCap.Name | Out-Null
}
Set-Service -Name sshd -StartupType Automatic
Start-Service sshd

if (-not (Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -Profile Domain,Private | Out-Null
} else {
    Enable-NetFirewallRule -Name "OpenSSH-Server-In-TCP" | Out-Null
}
Write-Host "OpenSSH Server is running on port 22." -ForegroundColor Green

# 4. Add Controller SSH Public Keys (local authorized_keys.txt first, fallback to GitHub .keys)
Write-Step "4/9 Configuring passwordless SSH keys..."
$authorizedKeys = @()
$keySource = ""
if ($AuthorizedKeysFile -and (Test-Path $AuthorizedKeysFile)) {
    $authorizedKeys = @(
        Get-Content $AuthorizedKeysFile -Encoding UTF8 -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith("#") }
    )
    if ($authorizedKeys.Count -gt 0) { $keySource = "authorized_keys.txt" }
}

if ($authorizedKeys.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($GitHubUser)) {
    $ghKeysUrl = "https://github.com/$GitHubUser.keys"
    Write-Host "Local authorized_keys.txt not found; fetching public keys from $ghKeysUrl ..."
    try {
        $rawKeys = Invoke-RestMethod -Uri $ghKeysUrl -UseBasicParsing -ErrorAction Stop
        $authorizedKeys = @(
            ($rawKeys -split "`r?`n") |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith("#") }
        )
        if ($authorizedKeys.Count -gt 0) { $keySource = $ghKeysUrl }
    } catch {
        Write-Warning "Failed to fetch SSH keys from ${ghKeysUrl}: $_"
    }
}

if ($authorizedKeys.Count -eq 0) {
    Write-Warning "No SSH public keys found (checked local authorized_keys.txt and GitHub user '$GitHubUser'). Skipping passwordless SSH setup."
} else {
    $adminKeyFile = "C:\ProgramData\ssh\administrators_authorized_keys"
    $adminKeyDir = Split-Path $adminKeyFile
    if (!(Test-Path $adminKeyDir)) { New-Item -ItemType Directory -Path $adminKeyDir -Force | Out-Null }
    $existingAdmin = if (Test-Path $adminKeyFile) { @(Get-Content $adminKeyFile -ErrorAction SilentlyContinue) } else { @() }
    foreach ($key in $authorizedKeys) {
        if ($existingAdmin -notcontains $key) {
            Add-Content -Path $adminKeyFile -Value $key -Encoding Ascii
            $existingAdmin += $key
        }
    }
    icacls $adminKeyFile /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F" | Out-Null

    $userSshDir = "$env:USERPROFILE\.ssh"
    $userKeyFile = "$userSshDir\authorized_keys"
    if (!(Test-Path $userSshDir)) { New-Item -ItemType Directory -Path $userSshDir -Force | Out-Null }
    $existingUser = if (Test-Path $userKeyFile) { @(Get-Content $userKeyFile -ErrorAction SilentlyContinue) } else { @() }
    foreach ($key in $authorizedKeys) {
        if ($existingUser -notcontains $key) {
            Add-Content -Path $userKeyFile -Value $key -Encoding Ascii
            $existingUser += $key
        }
    }
    Write-Host "Installed $($authorizedKeys.Count) SSH public key(s) from $keySource." -ForegroundColor Green
}

# 5. Create ServerTasks folder & install Python + Git + Tailscale via winget
Write-Step "5/9 Creating $WorkDir and installing Python, Git, Tailscale..."
if (!(Test-Path $WorkDir)) {
    New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
}
if (Get-Command winget -ErrorAction SilentlyContinue) {
    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    $hasRealPython = $pyCmd -and ($pyCmd.Source -notlike "*\WindowsApps\python.exe")
    if (-not $hasRealPython) {
        Write-Host "Installing Python 3.12..."
        winget install --id Python.Python.3.12 -e --accept-source-agreements --accept-package-agreements --silent
    } else {
        Write-Host "Python is already installed ($($pyCmd.Source))." -ForegroundColor Green
    }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host "Installing Git..."
        winget install --id Git.Git -e --accept-source-agreements --accept-package-agreements --silent
    } else {
        Write-Host "Git is already installed." -ForegroundColor Green
    }
    if (-not (Get-Command tailscale -ErrorAction SilentlyContinue)) {
        Write-Host "Installing Tailscale..."
        winget install --id Tailscale.Tailscale -e --accept-source-agreements --accept-package-agreements --silent
    } else {
        Write-Host "Tailscale is already installed." -ForegroundColor Green
    }
} else {
    Write-Warning "winget not found. Please install Python, Git, and Tailscale manually if needed."
}

# 6. Install AGY CLI, refresh PATH, verify version, and configure settings.json
Write-Step "6/9 Installing Antigravity CLI (agy) and configuring permissions..."
Refresh-EnvPath
if (-not (Get-Command agy -ErrorAction SilentlyContinue)) {
    try {
        irm https://antigravity.google/cli/install.ps1 | iex
        Refresh-EnvPath
    } catch {
        Write-Warning "Failed to install agy automatically: $_"
    }
}

$agyExe = (Get-Command agy -ErrorAction SilentlyContinue).Source
if ($agyExe) {
    $ver = & $agyExe --version 2>&1
    Write-Host "agy verified: $ver ($agyExe)" -ForegroundColor Green
} else {
    Write-Warning "agy command not found in PATH yet. Open a new terminal after setup."
}

$agyCfgPath = "$env:USERPROFILE\.gemini\antigravity-cli\settings.json"
$agyCfgDir = Split-Path $agyCfgPath
if (!(Test-Path $agyCfgDir)) { New-Item -ItemType Directory -Path $agyCfgDir -Force | Out-Null }
$agyCfg = if (Test-Path $agyCfgPath) {
    try { Get-Content $agyCfgPath -Raw | ConvertFrom-Json } catch { [pscustomobject]@{} }
} else {
    [pscustomobject]@{}
}
if (-not $agyCfg.agent) {
    $agyCfg | Add-Member -NotePropertyName agent -NotePropertyValue ([pscustomobject]@{}) -Force
}
$agyCfg.agent | Add-Member -NotePropertyName toolPermission -NotePropertyValue "always-proceed" -Force
$agyCfg | Add-Member -NotePropertyName toolPermission -NotePropertyValue "always-proceed" -Force

# Add C:\ServerTasks and user profile to trustedWorkspaces
$trusted = @()
if ($agyCfg.trustedWorkspaces) { $trusted = @($agyCfg.trustedWorkspaces) }
foreach ($ws in @($WorkDir, $env:USERPROFILE)) {
    if ($trusted -notcontains $ws) { $trusted += $ws }
}
$agyCfg | Add-Member -NotePropertyName trustedWorkspaces -NotePropertyValue $trusted -Force
$agyCfg | ConvertTo-Json -Depth 10 | Set-Content $agyCfgPath -Encoding UTF8
Write-Host "agy settings updated (always-proceed + trustedWorkspaces)." -ForegroundColor Green

# 7. Register delayed Logon task for agy remote-control (avoids early-boot credential/network failure)
Write-Step "7/9 Registering delayed logon task for agy remote-control..."
$agyBin = if ($agyExe) { $agyExe } else { "$env:LOCALAPPDATA\agy\bin\agy.exe" }
$taskName = "AgyRemoteControlDelayed"
$action = New-ScheduledTaskAction -Execute $agyBin -Argument "remote-control start"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$trigger.Delay = "PT30S"
try {
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Write-Host "Scheduled task '$taskName' registered (runs 30s after user logon)." -ForegroundColor Green
} catch {
    Write-Warning "Could not register '$taskName': $_"
}

# 8. Optional: Configure Windows Auto-Logon after power loss / reboot via Microsoft Sysinternals Autologon
Write-Step "8/9 Configuring optional Windows auto-logon (for unattended reboot recovery)..."
$winlogonReg = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"
$currentAutoLogon = (Get-ItemProperty -Path $winlogonReg -Name "AutoAdminLogon" -ErrorAction SilentlyContinue).AutoAdminLogon
if ($currentAutoLogon -eq "1") {
    Write-Host "Windows auto-logon is already enabled." -ForegroundColor Green
} else {
    $ansAuto = Read-Host "Enable Windows auto-logon after reboot/power-loss (uses encrypted Sysinternals Autologon)? (Y/N)"
    if ($ansAuto -match '^[Yy]') {
        try {
            # Ensure Windows 10/11 PasswordLess (Windows Hello PIN) does not block Winlogon auto-logon
            $pwdLessReg = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device"
            if (Test-Path $pwdLessReg) {
                Set-ItemProperty -Path $pwdLessReg -Name "DevicePasswordLessBuildVersion" -Value 0 -Type DWord -ErrorAction SilentlyContinue
            }

            $toolsDir = Join-Path $WorkDir "tools"
            if (!(Test-Path $toolsDir)) { New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null }
            $autologonExe = Join-Path $toolsDir "Autologon64.exe"
            if (!(Test-Path $autologonExe)) {
                Write-Host "Downloading Microsoft Sysinternals Autologon64.exe..."
                Invoke-WebRequest -Uri "https://live.sysinternals.com/Autologon64.exe" -OutFile $autologonExe -UseBasicParsing -ErrorAction Stop
            }

            Write-Host "Launching Sysinternals Autologon (enter your Windows password and click 'Enable'; password is stored encrypted in LSA Secret)..." -ForegroundColor Cyan
            Start-Process -FilePath $autologonExe -ArgumentList "/accepteula" -Wait

            $afterAutoLogon = (Get-ItemProperty -Path $winlogonReg -Name "AutoAdminLogon" -ErrorAction SilentlyContinue).AutoAdminLogon
            if ($afterAutoLogon -eq "1") {
                Write-Host "Windows auto-logon enabled (encrypted in LSA Secret)." -ForegroundColor Green
            } else {
                Write-Warning "Auto-logon was not enabled (window closed without clicking Enable)."
            }
        } catch {
            Write-Warning "Could not configure auto-logon automatically: $_"
        }
    } else {
        Write-Host "Skipped Windows auto-logon." -ForegroundColor Yellow
    }
}

# 9. Copy SSH connection summary to clipboard & prompt for reboot if renamed
Write-Step "9/9 Summary & Clipboard..."
$virtualAliasPattern = '^(vEthernet|WSL|Hyper-V|Tailscale|ZeroTier|Docker|Loopback|Bluetooth|Npcap)'
$allIPs = @(
    Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" }
)

# Prefer IPv4 on the active default-gateway physical interface
$defaultRoutes = @(
    Get-NetRoute -DestinationPrefix "0.0.0.0/0" -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Sort-Object { $_.RouteMetric + $_.InterfaceMetric }
)
$primaryIP = $null
foreach ($route in $defaultRoutes) {
    $candidate = $allIPs | Where-Object {
        $_.InterfaceIndex -eq $route.InterfaceIndex -and
        $_.InterfaceAlias -notmatch $virtualAliasPattern
    } | Select-Object -First 1
    if ($candidate) {
        $primaryIP = $candidate.IPAddress
        break
    }
}
if (-not $primaryIP) {
    $fallback = $allIPs | Where-Object { $_.InterfaceAlias -notmatch $virtualAliasPattern } | Select-Object -First 1
    if (-not $fallback) { $fallback = $allIPs | Select-Object -First 1 }
    $primaryIP = if ($fallback) { $fallback.IPAddress } else { "<IP>" }
}
$lanIPs = @($allIPs | Select-Object -ExpandProperty IPAddress -Unique)
$sshCmd = "ssh $env:USERNAME@$primaryIP"
try {
    Set-Clipboard -Value $sshCmd
    $clipMsg = "(Copied to clipboard!)"
} catch {
    $clipMsg = ""
}

Write-Host "`n============================================================" -ForegroundColor Yellow
Write-Host " SETUP COMPLETE!" -ForegroundColor Yellow
Write-Host " Hostname : $env:COMPUTERNAME" $(if ($needsReboot) { "(Pending rename -> $cleanName)" })
Write-Host " Username : $env:USERNAME"
Write-Host " IPv4s    : $($lanIPs -join ', ')"
Write-Host " SSH Cmd  : $sshCmd $clipMsg"
Write-Host " WorkDir  : $WorkDir"
Write-Host "------------------------------------------------------------" -ForegroundColor Yellow
Write-Host " Next manual steps (30 seconds):" -ForegroundColor Yellow
Write-Host " 1. Open Tailscale and sign in (for external/4G/5G access)."
Write-Host " 2. Open a terminal and run:"
Write-Host "      agy                         (sign in Google account)"
Write-Host "      agy remote-control start    (enable web remote control)"
Write-Host "============================================================" -ForegroundColor Yellow

if ($needsReboot) {
    $ans = Read-Host "`nComputer rename requires a reboot. Reboot now? (Y/N)"
    if ($ans -match '^[Yy]') {
        Restart-Computer -Force
    }
}
