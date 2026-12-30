# Extract only installer functions: do not run #Requires/admin checks or external tools.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput(
    [IO.File]::ReadAllText((Join-Path $root 'install.ps1')), [ref]$null, [ref]$errors)
if ($errors.Count -gt 0) { throw ($errors | Out-String) }
$names = @('Backup-ExistingConfig', 'Move-ExistingEntry', 'Copy-ConfigFiles')
foreach ($name in $names) {
    $functions = @($ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq $name
    }, $true))
    if ($functions.Count -ne 1) { throw "Expected one function: $name" }
    . ([scriptblock]::Create($functions[0].Extent.Text))
}

$PASS = 0
$FAIL = 0
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('install-backup-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot | Out-Null
function Assert-Equal($Name, $Want, $Got) {
    if ($Want -cne $Got) { throw "$Name want=[$Want] got=[$Got]" }
}
function Read-Text($Path) { [IO.File]::ReadAllText($Path) }
function Seed-User {
    foreach ($name in @('agents', 'commands', 'hooks')) {
        New-Item -ItemType Directory -Path (Join-Path $ClaudeDir $name) | Out-Null
        [IO.File]::WriteAllText((Join-Path $ClaudeDir "$name/personal"), "user $name")
    }
    [IO.File]::WriteAllText((Join-Path $ClaudeDir 'settings.json'), '{"personal":true}')
    [IO.File]::WriteAllText((Join-Path $ClaudeDir 'settings.local.json'), 'leave alone')
}
function Check-UserBackup($Folder) {
    foreach ($name in @('agents', 'commands', 'hooks')) {
        Assert-Equal "$name backup" "user $name" (Read-Text (Join-Path $Folder "$name/personal"))
        Assert-Equal "$name replacement" "new $name" (Read-Text (Join-Path $ClaudeDir "$name/new"))
    }
    Assert-Equal 'settings backup' '{"personal":true}' (Read-Text (Join-Path $Folder 'settings.json'))
    Assert-Equal 'settings replacement' '{"new":true}' (Read-Text (Join-Path $ClaudeDir 'settings.json'))
    Assert-Equal 'local untouched' 'leave alone' (Read-Text (Join-Path $ClaudeDir 'settings.local.json'))
}
function Get-Snapshot {
    # Include names, contents, attributes and timestamps, including empty dirs.
    @(Get-ChildItem -LiteralPath $ClaudeDir -Recurse -Force | Sort-Object FullName | ForEach-Object {
        $content = if (-not $_.PSIsContainer) { Read-Text $_.FullName } else { '' }
        "$($_.FullName)|$($_.Attributes)|$($_.LastWriteTimeUtc.Ticks)|$content"
    }) -join "`n"
}
function Run-Case([string]$Name, [string]$Want, [scriptblock]$Body) {
    $caseDir = Join-Path $tempRoot ([guid]::NewGuid().ToString('N'))
    $script:RepoDir = Join-Path $caseDir 'repo'
    $script:ClaudeDir = Join-Path $caseDir '.claude'
    $script:BackupDir = $null
    $script:WholeFolderMoved = $false
    $script:Upgrade = $true
    $script:DryRun = $false
    $script:BackupPath = Join-Path $ClaudeDir '.backup-20300102_030405'
    New-Item -ItemType Directory -Path $RepoDir, $ClaudeDir | Out-Null
    foreach ($entry in @('agents', 'rules', 'commands', 'scripts', 'skills', 'hooks', 'libs', 'reference', 'cc-chips', 'cc-chips-custom')) {
        New-Item -ItemType Directory -Path (Join-Path $RepoDir $entry) | Out-Null
        [IO.File]::WriteAllText((Join-Path $RepoDir "$entry/new"), "new $entry")
    }
    [IO.File]::WriteAllText((Join-Path $RepoDir 'settings.json'), '{"new":true}')
    $got = 'PASS'
    $detail = ''
    try { & $Body } catch { $got = 'BLOCK'; $detail = $_ | Out-String }
    if ($got -eq $Want) {
        Write-Host ('  ok   {0,-44} {1}' -f $Name, $got)
        $script:PASS++
    } else {
        Write-Host ('  FAIL {0,-44} want={1} got={2}' -f $Name, $Want, $got)
        Write-Host $detail
        $script:FAIL++
    }
}
# Fixed time forces the production collision path; no clock or network dependence.
function Get-Date { param($Format) '20300102_030405' }
function Read-Host { param($Prompt) 'n' }
try {
    Run-Case 'a: upgrade preserves user content' PASS {
        Seed-User
        Backup-ExistingConfig
        Copy-ConfigFiles
        Check-UserBackup $BackupPath
        Assert-Equal 'one backup' 1 @(Get-ChildItem $ClaudeDir -Force -Filter '.backup-*').Count
    }
    Run-Case 'b: declined prompt preserves content' PASS {
        $script:Upgrade = $false
        Seed-User
        Backup-ExistingConfig
        Copy-ConfigFiles
        Check-UserBackup $BackupPath
    }
    foreach ($operation in @('move', 'mkdir')) {
        Run-Case "c: $operation failure stops replacement" PASS {
            Seed-User
            if ($operation -eq 'move') {
                function Move-Item { throw 'injected move failure' }
            } else {
                function New-Item { throw 'injected mkdir failure' }
            }
            $caught = $null
            $continued = $false
            try {
                Copy-ConfigFiles
                $continued = $true
            } catch { $caught = $_ }
            finally {
                if ($operation -eq 'move') { Remove-Item Function:\Move-Item }
                else { Remove-Item Function:\New-Item }
            }
            if (-not $caught -or $continued) { throw 'Installer did not stop' }
            if (-not $caught.ToString().Contains((Join-Path $ClaudeDir 'agents'))) {
                throw 'Failure must identify the original path'
            }
            foreach ($name in @('agents', 'commands', 'hooks')) {
                Assert-Equal "$name untouched" "user $name" (Read-Text (Join-Path $ClaudeDir "$name/personal"))
            }
            Assert-Equal 'settings untouched' '{"personal":true}' (Read-Text (Join-Path $ClaudeDir 'settings.json'))
            if (Test-Path (Join-Path $ClaudeDir 'rules')) { throw 'Installer continued after failure' }
        }
    }
    Run-Case 'd: collisions and consecutive runs' PASS {
        Seed-User
        New-Item -ItemType Directory -Path $BackupPath | Out-Null
        [IO.File]::WriteAllText((Join-Path $BackupPath 'sentinel'), 'old backup')
        Copy-ConfigFiles
        Check-UserBackup "$BackupPath-2"
        # Copies from run 1 must themselves be backed up in a different directory.
        $script:BackupDir = $null
        Copy-ConfigFiles
        Assert-Equal 'old sentinel' 'old backup' (Read-Text (Join-Path $BackupPath 'sentinel'))
        Assert-Equal 'first backup' 'user agents' (Read-Text (Join-Path "$BackupPath-2" 'agents/personal'))
        Assert-Equal 'second backup' 'new agents' (Read-Text (Join-Path "$BackupPath-3" 'agents/new'))
    }
    Run-Case 'f: a link is moved, its target is untouched' PASS {
        $foreign = Join-Path (Split-Path -Parent $ClaudeDir) 'foreign'
        New-Item -ItemType Directory -Path $foreign | Out-Null
        [IO.File]::WriteAllText((Join-Path $foreign 'personal'), 'external')
        New-Item -ItemType SymbolicLink -Path (Join-Path $ClaudeDir 'agents') -Target $foreign | Out-Null
        Copy-ConfigFiles
        $moved = Get-Item -LiteralPath (Join-Path $BackupPath 'agents') -Force
        Assert-Equal 'moved link target' $foreign @($moved.Target)[0]
        Assert-Equal 'target content' 'external' (Read-Text (Join-Path $foreign 'personal'))
        Assert-Equal 'target entries' 1 @(Get-ChildItem -LiteralPath $foreign -Force).Count
        Assert-Equal 'replacement' 'new agents' (Read-Text (Join-Path $ClaudeDir 'agents/new'))
    }
    Run-Case 'g: dry-run changes no files' PASS {
        Seed-User
        $script:DryRun = $true
        # NTFS lists a folder's time late. Set every time first, so that any later write shows.
        Get-ChildItem -LiteralPath $ClaudeDir -Recurse -Force | ForEach-Object {
            $_.LastWriteTimeUtc = [datetime]'2030-01-01'
        }
        $before = Get-Snapshot
        Backup-ExistingConfig
        Copy-ConfigFiles
        Assert-Equal 'dry-run snapshot' $before (Get-Snapshot)
        if ($script:BackupDir) { throw 'Dry-run created a backup' }
    }
    Run-Case 'j: .claude links to the repository' PASS {
        Remove-Item -LiteralPath $ClaudeDir -Force
        New-Item -ItemType SymbolicLink -Path $ClaudeDir -Target $RepoDir | Out-Null
        $caught = $null
        try { Backup-ExistingConfig } catch { $caught = $_ }
        if ("$caught" -notmatch 'itself') { throw "Installer did not stop for this: $caught" }
        Assert-Equal 'repository untouched' 'new agents' (Read-Text (Join-Path $RepoDir 'agents/new'))
        # The same when the installer was started through the link.
        $script:RepoDir = $ClaudeDir
        $caught = $null
        try { Backup-ExistingConfig } catch { $caught = $_ }
        if ("$caught" -notmatch 'itself') { throw "Installer did not stop through the link: $caught" }
    }
    Run-Case 'j: .claude is the repository' PASS {
        $script:RepoDir = $ClaudeDir
        $caught = $null
        try { Backup-ExistingConfig } catch { $caught = $_ }
        if ("$caught" -notmatch 'itself') { throw "Installer did not stop for this: $caught" }
    }
    Run-Case 'k: dry-run answered y previews one move' PASS {
        Seed-User
        $script:Upgrade = $false
        $script:DryRun = $true
        function Read-Host { param($Prompt) 'y' }
        try { $shown = @(& { Backup-ExistingConfig; Copy-ConfigFiles } 6>&1 | ForEach-Object { "$_" }) }
        finally { function Read-Host { param($Prompt) 'n' } }
        Assert-Equal 'previewed moves' 1 @($shown | Where-Object { $_ -match 'would move' }).Count
    }
} finally {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force
}
Write-Host "`nPASS=$PASS FAIL=$FAIL"
if ($FAIL -gt 0) { exit 1 }
