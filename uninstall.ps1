<#
.SYNOPSIS
  Uninstall Acrylic DNS-redirect: restore DNS, stop+remove the service, delete files.

.PARAMETER KeepFiles
  Restore DNS and remove the service but leave InstallDir on disk.

.EXAMPLE
  .\uninstall.ps1
.EXAMPLE
  irm https://raw.githubusercontent.com/fdoo24/acrylic-dns-unlock/main/uninstall.ps1 | iex
#>
param(
  [string]$InstallDir = "$env:LOCALAPPDATA\AcrylicDNS",
  [string]$RepoBase = 'https://raw.githubusercontent.com/fdoo24/acrylic-dns-unlock/main',
  [switch]$KeepFiles
)
$ErrorActionPreference = 'Continue'

function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  (New-Object Security.Principal.WindowsPrincipal $id).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not (Test-Admin)) {
  $tmp = Join-Path $env:TEMP 'acrylic-dns-unlock-uninstall.ps1'
  if ($PSCommandPath) { Copy-Item $PSCommandPath $tmp -Force }
  else { Invoke-WebRequest -UseBasicParsing "$RepoBase/uninstall.ps1" -OutFile $tmp }
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $tmp,
         '-InstallDir', $InstallDir, '-RepoBase', $RepoBase)
  if ($KeepFiles) { $a += '-KeepFiles' }
  Start-Process powershell -Verb RunAs -ArgumentList $a
  Write-Host 'Requesting elevation (UAC)...'
  return
}

Write-Host '=== Uninstall Acrylic DNS-redirect ===' -ForegroundColor Cyan

# 1. restore DNS first (so internet works even if removal fails)
$backupPath = Join-Path $InstallDir 'acrylic-backup.json'
if (Test-Path $backupPath) {
  try {
    $b = Get-Content $backupPath -Raw | ConvertFrom-Json
    Set-DnsClientServerAddress -InterfaceIndex $b.ifIndex -ResetServerAddresses
    Write-Host "DNS restored on ifIndex $($b.ifIndex)"
  } catch { Write-Host "Backup unreadable: $_" }
}
Get-DnsClientServerAddress -AddressFamily IPv4 |
  Where-Object { $_.ServerAddresses -contains '127.0.0.1' } |
  ForEach-Object { Set-DnsClientServerAddress -InterfaceIndex $_.InterfaceIndex -ResetServerAddresses }
ipconfig /flushdns | Out-Null

# 2. remove background tasks first - they run as SYSTEM and would keep firing (at a
#    deleted diagnose.ps1) long after the service is gone.
foreach ($taskName in @('AcrylicDNS-AutoSwitch', 'AcrylicDNS-AutoUpdate')) {
  $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
  if ($task) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Scheduled task removed: $taskName"
  } else {
    Write-Host "Scheduled task not present: $taskName"
  }
}

# 3. stop + remove the service through the SCM (AcrylicUI.exe is a GUI process and can
#    hang or flash a window when driven from a script).
Stop-Service AcrylicDNSProxySvc -Force -ErrorAction SilentlyContinue
Get-Process AcrylicService, AcrylicUI -ErrorAction SilentlyContinue |
  Stop-Process -Force -ErrorAction SilentlyContinue
if (Get-Service AcrylicDNSProxySvc -ErrorAction SilentlyContinue) {
  sc.exe delete AcrylicDNSProxySvc | Out-Null
  for ($i = 0; $i -lt 10; $i++) {
    if (-not (Get-Service AcrylicDNSProxySvc -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 500
  }
}
if (Get-Service AcrylicDNSProxySvc -ErrorAction SilentlyContinue) {
  Write-Host 'WARNING: service is still registered (in use). Reboot, then re-run uninstall.ps1.' -ForegroundColor Yellow
} else {
  Write-Host 'Service removed.'
}

# 4. delete files, then verify instead of claiming success
if (-not $KeepFiles -and (Test-Path $InstallDir)) {
  Remove-Item $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
  if (Test-Path $InstallDir) {
    Write-Host "WARNING: could not delete $InstallDir (files still in use)." -ForegroundColor Yellow
    Write-Host '         Close AcrylicUI.exe / AcrylicService.exe and delete the folder manually.'
  } else {
    Write-Host "Deleted $InstallDir"
  }
}
Write-Host 'Uninstall complete. DNS is back to DHCP/router.' -ForegroundColor Green
