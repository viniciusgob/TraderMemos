# Starts one TraderMemos process with the variables from .env.
#   run-api.ps1 -Component api    -> tradermemos-api.exe (API on 127.0.0.1:TM_HTTP_PORT)
#   run-api.ps1 -Component web    -> caddy.exe (web UI + /api proxy on TM_WEB_ADDR)
# install.ps1 registers both as scheduled tasks that start with Windows and
# restart on failure; you can also run this by hand to see the logs.
param(
    [ValidateSet("api", "web")]
    [string]$Component = "api"
)
# Not "Stop": Windows PowerShell 5.1 turns every stderr line of a native
# program into an error record, and both binaries log to stderr. cmd.exe does
# the redirection so the logs are written as plain bytes.
$ErrorActionPreference = "Continue"
Set-Location -LiteralPath $PSScriptRoot

if (Test-Path ".env") {
    foreach ($line in Get-Content ".env") {
        $t = $line.Trim()
        if ($t -eq "" -or $t.StartsWith("#")) { continue }
        $i = $t.IndexOf("=")
        if ($i -lt 1) { continue }
        [Environment]::SetEnvironmentVariable($t.Substring(0, $i).Trim(), $t.Substring($i + 1).Trim(), "Process")
    }
}

New-Item -ItemType Directory -Force -Path "data", "logs" | Out-Null

if ($Component -eq "api") {
    cmd.exe /c "tradermemos-api.exe >> logs\api.log 2>&1"
} else {
    cmd.exe /c "caddy.exe run --config Caddyfile --adapter caddyfile >> logs\web.log 2>&1"
}
exit $LASTEXITCODE
