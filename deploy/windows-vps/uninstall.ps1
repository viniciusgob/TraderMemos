# Removes the scheduled tasks and firewall rule. Keeps the install folder
# (and the data\ database) unless -DeleteData is given.
param(
    [string]$InstallDir = "C:\TraderMemos",
    [switch]$DeleteData
)
$ErrorActionPreference = "Continue"
foreach ($name in "TraderMemos API", "TraderMemos Web") {
    Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
}
Get-Process tradermemos-api, caddy -ErrorAction SilentlyContinue | Stop-Process -Force
Remove-NetFirewallRule -DisplayName "TraderMemos Web" -ErrorAction SilentlyContinue
if ($DeleteData) {
    Remove-Item -Recurse -Force $InstallDir
    Write-Host "Removido $InstallDir (incluindo o banco de dados)."
} else {
    Write-Host "Tarefas removidas. Os dados continuam em $InstallDir\data."
}
