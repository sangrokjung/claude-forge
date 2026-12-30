# Run the whole install.ps1 on Windows against a throwaway profile, and check that
# what the user had is still there afterwards. Needs an elevated shell, like the installer.
# Usage: ./scripts/tests/test_install_windows.ps1 [-Installer <install.ps1 to compare>]
param([string]$Installer)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $Installer) { $Installer = Join-Path $root 'install.ps1' }
$shell = (Get-Process -Id $PID).Path
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('install-windows-test-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $tempRoot 'repo'
New-Item -ItemType Directory -Path $repo | Out-Null

# Work on a copy, so the checkout is never the thing being installed from.
foreach ($name in @('agents', 'rules', 'commands', 'scripts', 'skills', 'hooks', 'libs', 'reference',
        'cc-chips', 'cc-chips-custom', 'settings.json', 'mcp-servers.json')) {
    Copy-Item -LiteralPath (Join-Path $root $name) -Destination $repo -Recurse
}
$target = Join-Path $repo 'install.ps1'
if ($PSVersionTable.PSVersion.Major -lt 6) {
    # Windows PowerShell 5.1 reads a file without a BOM in the system code page, and on
    # Western code pages install.ps1 then does not parse at all. Only the test copy gets a BOM.
    [IO.File]::WriteAllText($target, [IO.File]::ReadAllText($Installer), (New-Object System.Text.UTF8Encoding $true))
} else {
    Copy-Item -LiteralPath $Installer -Destination $target
}

$PASS = 0
$FAIL = 0
function Assert-Equal($Name, $Want, $Got) {
    if ($Want -cne $Got) { throw "$Name want=[$Want] got=[$Got]" }
}
function Read-Text($Path) { [IO.File]::ReadAllText($Path) }
function Get-EntryCount($Path) { @(Get-ChildItem -LiteralPath $Path -Force).Count }

function Run-Case([string]$Name, [string[]]$Arguments, [string]$Answer, [bool]$WholeFolder) {
    $userProfile = Join-Path $tempRoot ([guid]::NewGuid().ToString('N'))
    $claude = Join-Path $userProfile '.claude'
    foreach ($dir in @('agents', 'commands', 'hooks')) {
        New-Item -ItemType Directory -Path (Join-Path $claude $dir) -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $claude "$dir/personal"), "user $dir")
    }
    [IO.File]::WriteAllText((Join-Path $claude 'settings.json'), '{"personal":true}')
    [IO.File]::WriteAllText((Join-Path $claude 'settings.local.json'), 'leave alone')

    $output = ''
    $savedProfile = $env:USERPROFILE
    try {
        $env:USERPROFILE = $userProfile
        try {
            # The second answer declines the MCP question, which appears only where claude is installed.
            $output = @($Answer, 'n') | & $shell -NoProfile -ExecutionPolicy Bypass -File $target @Arguments | Out-String
            $code = $LASTEXITCODE
        } finally { $env:USERPROFILE = $savedProfile }
        Assert-Equal 'exit code' 0 $code

        $inside = @(Get-ChildItem -LiteralPath $claude -Force -Filter '.backup-*')
        $beside = @(Get-ChildItem -LiteralPath $userProfile -Force -Filter '.claude.backup.*')
        if ($WholeFolder) {
            Assert-Equal 'backups beside .claude' 1 $beside.Count
            Assert-Equal 'backups inside .claude' 0 $inside.Count
            $backup = $beside[0].FullName
            Assert-Equal 'settings.local.json' 'leave alone' (Read-Text (Join-Path $backup 'settings.local.json'))
        } else {
            Assert-Equal 'backups beside .claude' 0 $beside.Count
            Assert-Equal 'backups inside .claude' 1 $inside.Count
            $backup = $inside[0].FullName
            Assert-Equal 'settings.local.json' 'leave alone' (Read-Text (Join-Path $claude 'settings.local.json'))
        }
        # The user has to be told where it went. Compare the name only: Windows may shorten the path.
        $told = @($output -split "`n" | Where-Object {
            $_ -notmatch '\(y/n\)' -and $_.Contains((Split-Path -Leaf $backup))
        })
        if ($told.Count -eq 0) { throw 'the backup location was not printed' }
        foreach ($dir in @('agents', 'commands', 'hooks')) {
            Assert-Equal "$dir backup" "user $dir" (Read-Text (Join-Path $backup "$dir/personal"))
            if (Test-Path -LiteralPath (Join-Path $claude "$dir/personal")) { throw "$dir was not replaced" }
            if ((Get-EntryCount (Join-Path $claude $dir)) -lt (Get-EntryCount (Join-Path $repo $dir))) {
                throw "$dir was not installed in full"
            }
        }
        Assert-Equal 'settings.json backup' '{"personal":true}' (Read-Text (Join-Path $backup 'settings.json'))
        Assert-Equal 'settings.json installed' (Read-Text (Join-Path $repo 'settings.json')) (Read-Text (Join-Path $claude 'settings.json'))
        Write-Host "  ok   $Name"
        $script:PASS++
    } catch {
        Write-Host "  FAIL $Name"
        Write-Host ($_ | Out-String)
        Write-Host $output
        $script:FAIL++
    }
}

try {
    Run-Case 'upgrade keeps the replaced entries' @('-Upgrade') 'n' $false
    Run-Case 'install, backup question answered n' @() 'n' $false
    Run-Case 'install, backup question answered y' @() 'y' $true
} finally {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force
}
Write-Host "`nPowerShell $($PSVersionTable.PSVersion): PASS=$PASS FAIL=$FAIL"
if ($FAIL -gt 0) { exit 1 }
