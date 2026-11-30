# Hosts IngatRX from this PC while the home server is down:
# starts the backend, opens a Cloudflare quick tunnel to it, writes the tunnel
# URL to tunnel.json and pushes it so GitHub Pages uses this PC.
# Run with host.bat. Close this window (or press Ctrl+C) to stop the tunnel.

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$port = 8000
$local = "http://127.0.0.1:$port/"
$tunnelLog = Join-Path $env:TEMP "ingat-cloudflared.log"

function Step($text) { Write-Host "`n== $text" -ForegroundColor Cyan }

function Test-Url($url) {
    try {
        return (Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200
    } catch {
        return $false
    }
}

function Find-Cloudflared {
    $command = Get-Command cloudflared -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $candidates = @(
        "${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe",
        "$env:ProgramFiles\cloudflared\cloudflared.exe"
    )
    $candidates += Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\Cloudflare.cloudflared*" `
        -Recurse -Filter cloudflared.exe -ErrorAction SilentlyContinue | ForEach-Object FullName
    foreach ($path in $candidates) {
        if ($path -and (Test-Path $path)) { return $path }
    }
    return $null
}

# 1. Backend
Step "Starting the backend"
if (Test-Url $local) {
    Write-Host "Already running on port $port."
} else {
    $backend = Start-Process cmd -ArgumentList "/k", "cd /d `"$root\src\scripts\py`" && uv run main.py" `
        -WorkingDirectory $root -PassThru
    Write-Host "Started in a new window. Waiting for it to load (can take a few minutes)..."
    $deadline = (Get-Date).AddMinutes(15)
    while (-not (Test-Url $local)) {
        if ($backend.HasExited) { throw "The backend window closed. Run run.bat to see the error." }
        if ((Get-Date) -gt $deadline) { throw "The backend did not start within 15 minutes." }
        Start-Sleep -Seconds 3
    }
    Write-Host "Backend is up at $local"
}

# 2. cloudflared
Step "Checking cloudflared"
$cloudflared = Find-Cloudflared
if (-not $cloudflared) {
    Write-Host "Not installed. Installing with winget (accept the Windows prompt if one appears)..."
    winget install --id Cloudflare.cloudflared -e --accept-source-agreements --accept-package-agreements
    $env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" +
        [Environment]::GetEnvironmentVariable("Path", "User")
    $cloudflared = Find-Cloudflared
    if (-not $cloudflared) { throw "cloudflared still not found after installing." }
}
Write-Host $cloudflared

# 3. Tunnel
Step "Opening the tunnel"
# Cloudflare rate limits quick tunnels (status 429), so wait and try again.
$url = $null
$maxTries = 10
for ($try = 1; -not $url; $try++) {
    Remove-Item $tunnelLog -ErrorAction SilentlyContinue
    $tunnel = Start-Process $cloudflared -ArgumentList "tunnel", "--url", "http://localhost:$port" `
        -RedirectStandardError $tunnelLog -NoNewWindow -PassThru
    $deadline = (Get-Date).AddSeconds(90)
    while (-not $url -and -not $tunnel.HasExited -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 1
        $log = Get-Content $tunnelLog -Raw -ErrorAction SilentlyContinue
        if ($log -match "https://[a-z0-9]+(-[a-z0-9]+)+\.trycloudflare\.com") { $url = $Matches[0] }
    }
    if ($url) { break }
    if (-not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id -Force }
    $reason = (Get-Content $tunnelLog -ErrorAction SilentlyContinue | Select-Object -Last 1)
    if ($try -ge $maxTries) { throw "No tunnel after $maxTries tries. Last error: $reason" }
    $wait = [Math]::Min(30 * $try, 300)
    Write-Host "Try $try failed ($reason). Retrying in $wait s..." -ForegroundColor Yellow
    Start-Sleep -Seconds $wait
}
Write-Host "Tunnel URL: $url"

# 4. Publish the URL
Step "Pushing tunnel.json to GitHub"
[IO.File]::WriteAllText((Join-Path $root "tunnel.json"), "{`"url`": `"$url`"}`r`n", (New-Object Text.UTF8Encoding $false))
git -C $root commit -m "Update tunnel URL" -- tunnel.json
if ($LASTEXITCODE -ne 0) { throw "git commit failed." }
git -C $root pull --rebase --autostash
if ($LASTEXITCODE -ne 0) { throw "git pull failed. Fix it, then run: git push" }
git -C $root push
if ($LASTEXITCODE -ne 0) { throw "git push failed." }

Step "Checking the tunnel from outside"
$deadline = (Get-Date).AddSeconds(60)
while (-not (Test-Url "$url/")) {
    if ((Get-Date) -gt $deadline) { Write-Host "Tunnel not answering yet. It may need another minute." -ForegroundColor Yellow; break }
    Start-Sleep -Seconds 3
}

Write-Host "`nHosting. https://outformilks.github.io/ingat-pre/ will use this PC in about a minute." -ForegroundColor Green
Write-Host "Keep this window and the backend window open. Close this window to stop the tunnel."
Wait-Process -Id $tunnel.Id
