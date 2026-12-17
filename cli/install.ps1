# Installs claude-profile for PowerShell and loads it from $PROFILE.
# Usage (from a clone):  powershell -ExecutionPolicy Bypass -File cli\install.ps1
$ErrorActionPreference = 'Stop'

$binDir = Join-Path (Join-Path $HOME '.claude-profiles') 'bin'
New-Item -ItemType Directory -Path $binDir -Force | Out-Null
$target = Join-Path $binDir 'claude-profile.ps1'
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'claude-profile.ps1') -Destination $target -Force
"Installed $target"

$line = "Invoke-Expression ((& '$($target.Replace("'", "''"))' init) -join [Environment]::NewLine)"
if (-not (Test-Path -LiteralPath $PROFILE)) {
    New-Item -ItemType File -Path $PROFILE -Force | Out-Null
}
if ((Get-Content -LiteralPath $PROFILE -Raw) -like "*claude-profile.ps1*") {
    "Already set up in $PROFILE"
} else {
    Add-Content -LiteralPath $PROFILE -Value "`n# claude-profile: claude-<profile> commands for Claude Code`n$line"
    "Added setup to $PROFILE"
}
'Open a new PowerShell window, then: claude-profile add work'
