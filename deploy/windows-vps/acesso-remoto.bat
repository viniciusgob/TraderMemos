@echo off
rem ==========================================================================
rem  TraderMemos - acesso remoto a partir do Mac (Tailscale + OpenSSH)
rem  Rode com dois cliques na VPS. Pede permissao de Administrador sozinho.
rem  O resto deste arquivo, depois da marca, e um script PowerShell.
rem ==========================================================================
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Pedindo permissao de Administrador...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -Command "$m = '#'+'PS'+'_INICIO#'; $s = (Get-Content -LiteralPath '%~f0' -Raw) -split [regex]::Escape($m), 2; Invoke-Expression $s[1]"
echo.
pause
exit /b

#PS_INICIO#
# "Continue": tailscale.exe escreve o link de login no stderr, e o PowerShell 5.1
# transformaria isso em erro fatal. Cmdlets importantes usam -ErrorAction Stop.
$ErrorActionPreference = "Continue"
$PubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKkuIzxzSmiLAorCDjMb7mZ92GwqH7xKO7ETxAepc7r6 claude-code-mac->vps-mt5"
function Passo($t) { Write-Host ""; Write-Host "==> $t" -ForegroundColor Cyan }

try {
    # ---------------------------------------------------------------- Tailscale
    $ts = "C:\Program Files\Tailscale\tailscale.exe"
    if (-not (Test-Path $ts)) {
        Passo "Baixando e instalando o Tailscale"
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $msi = Join-Path $env:TEMP "tailscale-setup.msi"
        Invoke-WebRequest -UseBasicParsing -Uri "https://pkgs.tailscale.com/stable/tailscale-setup-latest-amd64.msi" -OutFile $msi -ErrorAction Stop
        $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /quiet /norestart TS_UNATTENDEDMODE=always" -Wait -PassThru
        if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { throw "instalador do Tailscale terminou com codigo $($p.ExitCode)" }
        for ($i = 0; $i -lt 30 -and (Get-Service Tailscale -ErrorAction SilentlyContinue).Status -ne "Running"; $i++) { Start-Sleep -Seconds 2 }
        Start-Sleep -Seconds 3
    } else {
        Passo "Tailscale ja instalado"
    }

    $ip = (& $ts ip -4 2>$null | Select-Object -First 1)
    if (-not $ip) {
        Passo "Conectando a VPS na sua conta Tailscale"
        Write-Host "    Abra o link 'https://login.tailscale.com/...' que vai aparecer abaixo" -ForegroundColor Yellow
        Write-Host "    (pode ser no navegador do Mac) e entre com a MESMA conta que vai usar no Mac." -ForegroundColor Yellow
        & $ts up --unattended --hostname "vps-mt5" 2>&1 | ForEach-Object { Write-Host "    $_" }
        $ip = (& $ts ip -4 | Select-Object -First 1)
    }
    if (-not $ip) { throw "o Tailscale nao conectou" }
    Write-Host "    IP Tailscale da VPS: $ip" -ForegroundColor Green

    # ---------------------------------------------------------------- OpenSSH
    Passo "Instalando o servidor SSH (pode levar alguns minutos)"
    $cap = Get-WindowsCapability -Online -Name "OpenSSH.Server*" -ErrorAction Stop | Select-Object -First 1
    if (-not $cap) { throw "este Windows nao oferece o OpenSSH Server" }
    if ($cap.State -ne "Installed") { Add-WindowsCapability -Online -Name $cap.Name -ErrorAction Stop | Out-Null }
    Set-Service sshd -StartupType Automatic -ErrorAction Stop
    Start-Service sshd -ErrorAction Stop

    Passo "Liberando o SSH somente para a rede Tailscale"
    $rule = Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue
    if ($rule) {
        Set-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -RemoteAddress 100.64.0.0/10 -Enabled True
    } else {
        New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (Tailscale)" `
            -Direction Inbound -Protocol TCP -LocalPort 22 -RemoteAddress 100.64.0.0/10 -Action Allow -ErrorAction Stop | Out-Null
    }

    Passo "PowerShell como shell padrao do SSH"
    New-Item -Path "HKLM:\SOFTWARE\OpenSSH" -Force | Out-Null
    New-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name DefaultShell `
        -Value "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -PropertyType String -Force | Out-Null

    Passo "Autorizando a chave SSH do Mac"
    $keys = "C:\ProgramData\ssh\administrators_authorized_keys"
    $existing = if (Test-Path $keys) { Get-Content $keys } else { @() }
    if ($existing -notcontains $PubKey) { Add-Content -Path $keys -Value $PubKey -Encoding ascii }
    icacls $keys /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F" | Out-Null
    Restart-Service sshd -ErrorAction Stop

    Write-Host ""
    Write-Host "==============================================================" -ForegroundColor Green
    Write-Host " Pronto. Envie para o Claude:" -ForegroundColor Green
    Write-Host "   IP Tailscale : $ip" -ForegroundColor Green
    Write-Host "   Usuario      : $env:USERNAME" -ForegroundColor Green
    Write-Host "==============================================================" -ForegroundColor Green
} catch {
    Write-Host ""
    Write-Host "ERRO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Tire um print desta janela e envie para o Claude." -ForegroundColor Red
}
