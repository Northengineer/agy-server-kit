# Read-only health check for agy-server-kit deployment
# Local usage : powershell -NoProfile -ExecutionPolicy Bypass -File .\Verify-Server.ps1
# Remote usage: irm https://raw.githubusercontent.com/Northengineer/agy-server-kit/main/Verify-Server.ps1 | iex
param(
    [string]$GitHubUser = $(if ($env:AGY_GITHUB_USER) { $env:AGY_GITHUB_USER } else { "Northengineer" })
)

$ErrorActionPreference = "Continue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$WorkDir = "C:\ServerTasks"
$AuthorizedKeysFile = if ($PSScriptRoot) { Join-Path $PSScriptRoot "authorized_keys.txt" } else { $null }
$TaskName = "AgyRemoteControlDelayed"
$AgyCfgPath = "$env:USERPROFILE\.gemini\antigravity-cli\settings.json"

$results = [System.Collections.Generic.List[object]]::new()

function Add-CheckResult {
    param(
        [string]$Item,
        [ValidateSet("PASS", "WARN", "FAIL")][string]$Status,
        [string]$Detail
    )
    $results.Add([pscustomobject]@{
        Status = $Status
        Item   = $Item
        Detail = $Detail
    })
}

function Get-PowerAcIndex {
    param([string]$SubGroup, [string]$Setting)
    $out = powercfg /q SCHEME_CURRENT $SubGroup $Setting 2>$null
    if (-not $out) { return $null }
    # Match last hex value on the AC power setting line (locale-independent)
    $acLines = @($out | Where-Object { $_ -match '0x[0-9a-fA-F]{8}' })
    if ($acLines.Count -ge 1) {
        # In powercfg /q output, the second-to-last 0x line is AC, last is DC
        $targetLine = if ($acLines.Count -ge 2) { $acLines[$acLines.Count - 2] } else { $acLines[0] }
        if ($targetLine -match '(0x[0-9a-fA-F]{8})') {
            return [Convert]::ToInt32($Matches[1], 16)
        }
    }
    return $null
}

# 1. Power Management
$standbyAc = Get-PowerAcIndex "SUB_SLEEP" "STANDBYIDLE"
$hibernateAc = Get-PowerAcIndex "SUB_SLEEP" "HIBERNATEIDLE"
if ($null -eq $standbyAc -or $null -eq $hibernateAc) {
    Add-CheckResult "Power (AC sleep/hibernate)" "WARN" "Could not parse powercfg output"
} elseif ($standbyAc -eq 0 -and $hibernateAc -eq 0) {
    Add-CheckResult "Power (AC sleep/hibernate)" "PASS" "Never sleep / never hibernate on AC"
} else {
    Add-CheckResult "Power (AC sleep/hibernate)" "FAIL" "Standby=${standbyAc}s, Hibernate=${hibernateAc}s (expected 0)"
}

$lidAc = Get-PowerAcIndex "4f971e89-eebd-4455-a8de-9e59040e7347" "5ca83367-6e45-459f-a27b-476b1d01c936"
if ($null -eq $lidAc) {
    Add-CheckResult "Power (Lid close AC)" "WARN" "Not available on this device (desktop or unsupported)"
} elseif ($lidAc -eq 0) {
    Add-CheckResult "Power (Lid close AC)" "PASS" "Do nothing on lid close (AC)"
} else {
    Add-CheckResult "Power (Lid close AC)" "FAIL" "Lid close AC action index=$lidAc (expected 0)"
}

# 2. Network Profile
$publicProfiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.NetworkCategory -eq "Public" })
if ($publicProfiles.Count -eq 0) {
    Add-CheckResult "Network Profile" "PASS" "No active Public profiles"
} else {
    $names = ($publicProfiles | ForEach-Object { "$($_.Name) ($($_.InterfaceAlias))" }) -join ", "
    Add-CheckResult "Network Profile" "WARN" "Public profile(s) found: $names"
}

# 3. OpenSSH Server & Firewall
$sshd = Get-Service -Name sshd -ErrorAction SilentlyContinue
if (-not $sshd) {
    Add-CheckResult "OpenSSH Service (sshd)" "FAIL" "Service not installed"
} elseif ($sshd.Status -eq "Running" -and $sshd.StartType -eq "Automatic") {
    Add-CheckResult "OpenSSH Service (sshd)" "PASS" "Running (StartupType: Automatic)"
} else {
    Add-CheckResult "OpenSSH Service (sshd)" "FAIL" "Status=$($sshd.Status), StartType=$($sshd.StartType)"
}

$fwRule = Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue
if ($fwRule -and $fwRule.Enabled -eq "True") {
    Add-CheckResult "Firewall (TCP 22)" "PASS" "Rule 'OpenSSH-Server-In-TCP' enabled"
} else {
    Add-CheckResult "Firewall (TCP 22)" "FAIL" "Rule 'OpenSSH-Server-In-TCP' missing or disabled"
}

# 4. SSH Authorized Keys
$expectedKeys = @()
if ($AuthorizedKeysFile -and (Test-Path $AuthorizedKeysFile)) {
    $expectedKeys = @(
        Get-Content $AuthorizedKeysFile -Encoding UTF8 -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith("#") }
    )
}
if ($expectedKeys.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($GitHubUser)) {
    try {
        $rawKeys = Invoke-RestMethod -Uri "https://github.com/$GitHubUser.keys" -UseBasicParsing -ErrorAction Stop
        $expectedKeys = @(
            ($rawKeys -split "`r?`n") |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith("#") }
        )
    } catch { }
}
if ($expectedKeys.Count -eq 0) {
    Add-CheckResult "SSH Authorized Keys" "WARN" "No reference keys available (local file missing & GitHub fetch unavailable)"
} else {
    $userKeyFile = "$env:USERPROFILE\.ssh\authorized_keys"
    $adminKeyFile = "C:\ProgramData\ssh\administrators_authorized_keys"
    $userLines = if (Test-Path $userKeyFile -ErrorAction SilentlyContinue) { @(Get-Content $userKeyFile -ErrorAction SilentlyContinue) } else { @() }
    $missingUser = @($expectedKeys | Where-Object { $userLines -notcontains $_ })

    $adminReadable = $true
    $missingAdmin = @()
    if (Test-Path $adminKeyFile -ErrorAction SilentlyContinue) {
        try {
            $adminLines = @(Get-Content $adminKeyFile -ErrorAction Stop)
            $missingAdmin = @($expectedKeys | Where-Object { $adminLines -notcontains $_ })
        } catch {
            $adminReadable = $false
        }
    } else {
        $missingAdmin = $expectedKeys
    }

    if ($missingUser.Count -eq 0 -and $adminReadable -and $missingAdmin.Count -eq 0) {
        Add-CheckResult "SSH Authorized Keys" "PASS" "$($expectedKeys.Count) key(s) present in user & admin key files"
    } elseif ($missingUser.Count -eq 0 -and -not $adminReadable) {
        Add-CheckResult "SSH Authorized Keys" "WARN" "User keys OK; run as Administrator to verify administrators_authorized_keys"
    } else {
        Add-CheckResult "SSH Authorized Keys" "FAIL" "Missing keys (user: $($missingUser.Count), admin: $($missingAdmin.Count))"
    }
}

# 5. WorkDir & Core Tools
if (Test-Path $WorkDir) {
    Add-CheckResult "Work Directory" "PASS" "$WorkDir exists"
} else {
    Add-CheckResult "Work Directory" "FAIL" "$WorkDir not found"
}

foreach ($tool in @("python", "git", "tailscale")) {
    $cmd = Get-Command $tool -ErrorAction SilentlyContinue
    if ($tool -eq "python" -and $cmd -and $cmd.Source -like "*\WindowsApps\python.exe") {
        Add-CheckResult "Tool: $tool" "FAIL" "Only WindowsApps Store stub found ($($cmd.Source))"
    } elseif ($cmd) {
        Add-CheckResult "Tool: $tool" "PASS" $cmd.Source
    } else {
        Add-CheckResult "Tool: $tool" "FAIL" "Not found in PATH"
    }
}

# 6. AGY CLI & Settings
$agyCmd = Get-Command agy -ErrorAction SilentlyContinue
if ($agyCmd) {
    $agyVer = (& $agyCmd.Source --version 2>&1) -join " "
    Add-CheckResult "AGY CLI" "PASS" "$agyVer ($($agyCmd.Source))"
} else {
    Add-CheckResult "AGY CLI" "FAIL" "agy not found in PATH"
}

if (Test-Path $AgyCfgPath -ErrorAction SilentlyContinue) {
    try {
        $cfg = Get-Content $AgyCfgPath -Raw | ConvertFrom-Json
        $permOk = ($cfg.toolPermission -eq "always-proceed") -or ($cfg.agent -and $cfg.agent.toolPermission -eq "always-proceed")
        $trusted = if ($cfg.trustedWorkspaces) { @($cfg.trustedWorkspaces) } else { @() }
        $wsOk = $trusted -contains $WorkDir
        if ($permOk -and $wsOk) {
            Add-CheckResult "AGY Settings" "PASS" "always-proceed & $WorkDir trusted"
        } else {
            Add-CheckResult "AGY Settings" "FAIL" "permOk=$permOk, trustedWorkspacesHasWorkDir=$wsOk"
        }
    } catch {
        Add-CheckResult "AGY Settings" "FAIL" "Invalid JSON at $AgyCfgPath"
    }
} else {
    Add-CheckResult "AGY Settings" "FAIL" "$AgyCfgPath not found"
}

# 7. Delayed Logon Scheduled Task
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if (-not $task) {
    Add-CheckResult "Scheduled Task" "FAIL" "Task '$TaskName' not found"
} elseif ($task.State -eq "Disabled") {
    Add-CheckResult "Scheduled Task" "FAIL" "Task '$TaskName' is Disabled"
} else {
    Add-CheckResult "Scheduled Task" "PASS" "Task '$TaskName' ($($task.State))"
}

# 8. Windows Auto-Logon (unattended reboot recovery)
$winlogonReg = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"
$autoLogonVal = (Get-ItemProperty -Path $winlogonReg -Name "AutoAdminLogon" -ErrorAction SilentlyContinue).AutoAdminLogon
$defaultUserVal = (Get-ItemProperty -Path $winlogonReg -Name "DefaultUserName" -ErrorAction SilentlyContinue).DefaultUserName
if ($autoLogonVal -eq "1" -and -not [string]::IsNullOrWhiteSpace($defaultUserVal)) {
    Add-CheckResult "Auto-Logon (Reboot)" "PASS" "Enabled for user '$defaultUserVal'"
} else {
    Add-CheckResult "Auto-Logon (Reboot)" "WARN" "Disabled (after power loss/reboot, AtLogOn tasks wait for manual sign-in)"
}

# Output Report
Write-Host "`n==================== agy-server-kit Verification ====================" -ForegroundColor Cyan
foreach ($r in $results) {
    $color = switch ($r.Status) {
        "PASS" { "Green" }
        "WARN" { "Yellow" }
        "FAIL" { "Red" }
    }
    Write-Host ("[{0,-4}] {1,-28} {2}" -f $r.Status, $r.Item, $r.Detail) -ForegroundColor $color
}

$passCount = @($results | Where-Object Status -eq "PASS").Count
$warnCount = @($results | Where-Object Status -eq "WARN").Count
$failCount = @($results | Where-Object Status -eq "FAIL").Count
Write-Host "---------------------------------------------------------------------" -ForegroundColor Cyan
Write-Host "Summary: PASS=$passCount  WARN=$warnCount  FAIL=$failCount" -ForegroundColor Cyan

if ($failCount -gt 0) { exit 1 } else { exit 0 }
