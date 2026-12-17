# Installs TraderMemos on a Windows VPS. Run in an elevated PowerShell from the
# unzipped folder:
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
# Options:
#   -InstallDir C:\TraderMemos   where to install (default)
#   -OpenFirewall                listen on every interface and open TCP 3000
#                                (only if you accept exposing the UI publicly)
param(
    [string]$InstallDir = "C:\TraderMemos",
    [switch]$OpenFirewall
)
$ErrorActionPreference = "Stop"

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Abra o PowerShell como Administrador e rode de novo."
}

$src = $PSScriptRoot
Write-Host "==> Instalando em $InstallDir"
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

# Stop running tasks before replacing the binaries (upgrade path).
foreach ($name in "TraderMemos API", "TraderMemos Web") {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    }
}
Get-Process tradermemos-api, caddy -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1

foreach ($item in "tradermemos-api.exe", "caddy.exe", "Caddyfile", "run-api.ps1", "uninstall.ps1", ".env.example", "LEIA-ME.md") {
    Copy-Item -LiteralPath (Join-Path $src $item) -Destination $InstallDir -Force
}
if (Test-Path (Join-Path $InstallDir "web")) { Remove-Item -Recurse -Force (Join-Path $InstallDir "web") }
Copy-Item -Recurse -LiteralPath (Join-Path $src "web") -Destination (Join-Path $InstallDir "web")
Copy-Item -Recurse -Force -LiteralPath (Join-Path $src "mql5") -Destination $InstallDir

# .env is created once and kept on upgrades (it holds the JWT secret).
$envFile = Join-Path $InstallDir ".env"
if (-not (Test-Path $envFile)) {
    $bytes = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $secret = -join ($bytes | ForEach-Object { $_.ToString("x2") })
    (Get-Content (Join-Path $InstallDir ".env.example")) -replace "^TM_JWT_SECRET=.*$", "TM_JWT_SECRET=$secret" |
        Set-Content -Encoding ascii $envFile
    Write-Host "    .env criado com um TM_JWT_SECRET aleatorio"
}
if ($OpenFirewall) {
    (Get-Content $envFile) -replace "^TM_WEB_ADDR=.*$", "TM_WEB_ADDR=:3000" | Set-Content -Encoding ascii $envFile
    if (-not (Get-NetFirewallRule -DisplayName "TraderMemos Web" -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName "TraderMemos Web" -Direction Inbound -Protocol TCP -LocalPort 3000 -Action Allow | Out-Null
    }
    Write-Host "    Porta 3000 aberta no firewall do Windows"
}

# Two scheduled tasks: start at boot as SYSTEM, restart on failure, no time limit.
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero)
$trigger = New-ScheduledTaskTrigger -AtStartup
$runAs = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$runner = Join-Path $InstallDir "run-api.ps1"
foreach ($pair in @(@("TraderMemos API", "api"), @("TraderMemos Web", "web"))) {
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -WorkingDirectory $InstallDir `
        -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$runner`" -Component $($pair[1])"
    Register-ScheduledTask -TaskName $pair[0] -Action $action -Trigger $trigger -Settings $settings `
        -Principal $runAs -Force | Out-Null
    Start-ScheduledTask -TaskName $pair[0]
    Write-Host "    Tarefa '$($pair[0])' registrada e iniciada"
}

Write-Host "==> Aguardando a API responder..."
$port = ((Get-Content $envFile | Where-Object { $_ -match "^TM_HTTP_PORT=" }) -replace "^TM_HTTP_PORT=", "")
if (-not $port) { $port = "8080" }
$ok = $false
for ($i = 0; $i -lt 30; $i++) {
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$port/healthz" -TimeoutSec 2 | Out-Null
        $ok = $true; break
    } catch { Start-Sleep -Seconds 1 }
}
if ($ok) {
    Write-Host "OK: API no ar em http://127.0.0.1:$port"
    Write-Host "    Abra http://127.0.0.1:3000 no navegador da VPS e crie sua conta no assistente."
} else {
    Write-Warning "A API nao respondeu em 30s. Veja $InstallDir\logs\api.log"
}
