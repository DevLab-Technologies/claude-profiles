# claude-profile: one Claude Code login and settings per account, for Windows
# (PowerShell 5.1+ and PowerShell 7 on any OS).
# Each profile is a CLAUDE_CONFIG_DIR at ~\.claude-profiles\<profile>\claude-code
# (the same layout as the macOS/Linux script and claude-profiles.app).
param(
    [Parameter(Position = 0)][string]$Command = 'help',
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]]$Rest = @()
)

$ErrorActionPreference = 'Stop'
$Version = '1.0.0'
$Root = if ($env:CLAUDE_PROFILES_HOME) { $env:CLAUDE_PROFILES_HOME } else { Join-Path $HOME '.claude-profiles' }
$Self = $MyInvocation.MyCommand.Path

function Fail([string]$Message) {
    [Console]::Error.WriteLine("claude-profile: $Message")
    exit 1
}

function Get-Slug([string]$Name) {
    (($Name.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-'))
}

function Get-ConfigDir([string]$Name) { Join-Path (Join-Path $Root $Name) 'claude-code' }

function Get-Profiles {
    if (-not (Test-Path -LiteralPath $Root)) { return @() }
    @(Get-ChildItem -LiteralPath $Root -Directory |
        Where-Object { -not $_.Name.StartsWith('.') -and (Test-Path -LiteralPath (Join-Path $_.FullName 'claude-code')) } |
        Sort-Object Name | ForEach-Object { $_.Name })
}

function Assert-Profile([string]$Name) {
    if (-not $Name) { Fail 'missing profile name' }
    if (-not (Test-Path -LiteralPath (Get-ConfigDir $Name))) { Fail "no profile named '$Name' (see: claude-profile list)" }
}

function Get-Current {
    if (-not $env:CLAUDE_CONFIG_DIR) { return $null }
    foreach ($p in Get-Profiles) { if ($env:CLAUDE_CONFIG_DIR -eq (Get-ConfigDir $p)) { return $p } }
    return $null
}

function Show-Usage {
    @'
usage: claude-profile <command>

  add <name>            create a profile (command: claude-<name>)
  list                  list profiles; * marks the one active in this session
  run <name> [args...]  run Claude Code with that profile
  remove <name> [-y]    delete a profile's Claude Code login and settings
  path <name>           print the profile's config directory
  current               print the profile active in this session, if any
  init                  print PowerShell setup (the installer adds it to $PROFILE)
  version
'@
}

switch ($Command) {
    { $_ -in 'add', 'create' } {
        if ($Rest.Count -lt 1) { Fail 'usage: claude-profile add <name>' }
        $slug = Get-Slug ($Rest -join ' ')
        if (-not $slug) { Fail 'the name needs at least one letter or number' }
        $dir = Get-ConfigDir $slug
        if (Test-Path -LiteralPath $dir) { "Profile $slug already exists." }
        else { New-Item -ItemType Directory -Path $dir -Force | Out-Null; "Created profile $slug." }
        "Open a new terminal, then run: claude-$slug   (sign in once)"
    }
    { $_ -in 'list', 'ls' } {
        $active = Get-Current
        $all = Get-Profiles
        if ($all.Count -eq 0) { 'No profiles yet. Create one: claude-profile add work' }
        foreach ($p in $all) { $(if ($p -eq $active) { '* ' } else { '  ' }) + "claude-$p" }
    }
    'run' {
        $name = $Rest | Select-Object -First 1
        Assert-Profile $name
        if (-not (Get-Command claude -ErrorAction SilentlyContinue)) { Fail 'claude is not on PATH (install Claude Code first)' }
        $previous = $env:CLAUDE_CONFIG_DIR
        $env:CLAUDE_CONFIG_DIR = Get-ConfigDir $name
        try { & claude @($Rest | Select-Object -Skip 1) }
        finally { $env:CLAUDE_CONFIG_DIR = $previous }
        exit $LASTEXITCODE
    }
    { $_ -in 'remove', 'rm' } {
        $name = $Rest | Select-Object -First 1
        Assert-Profile $name
        $dir = Get-ConfigDir $name
        if ($Rest -notcontains '-y') {
            $answer = Read-Host "Delete the Claude Code login and settings of $name ($dir)? [y/N]"
            if ($answer -notin 'y', 'Y', 'yes') { 'Kept.'; exit 0 }
        }
        Remove-Item -LiteralPath $dir -Recurse -Force
        $folder = Join-Path $Root $name
        if (-not (Get-ChildItem -LiteralPath $folder -Force)) { Remove-Item -LiteralPath $folder }
        "Removed $name."
    }
    'path' {
        $name = $Rest | Select-Object -First 1
        Assert-Profile $name
        Get-ConfigDir $name
    }
    'current' { Get-Current }
    'init' {
        $selfQuoted = "'" + $Self.Replace("'", "''") + "'"
        "# claude-profile $Version"
        "function claude-profile { & $selfQuoted @args }"
        foreach ($p in Get-Profiles) {
            $dir = "'" + (Get-ConfigDir $p).Replace("'", "''") + "'"
            "function claude-$p { `$previous = `$env:CLAUDE_CONFIG_DIR; `$env:CLAUDE_CONFIG_DIR = $dir; try { & claude @args } finally { `$env:CLAUDE_CONFIG_DIR = `$previous } }"
        }
    }
    { $_ -in 'version', '--version', '-v' } { "claude-profile $Version" }
    { $_ -in 'help', '--help', '-h' } { Show-Usage }
    default { Show-Usage; exit 2 }
}
