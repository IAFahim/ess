param([Parameter(Mandatory = $true)][string]$Ess, [switch]$VerifyUserPath)

if ($VerifyUserPath -and (!$IsWindows -or $env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted')) {
    throw 'User PATH verification requires a disposable GitHub-hosted Windows runner.'
}

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$binary = (Resolve-Path -LiteralPath $Ess).Path
$installScript = Join-Path $PSScriptRoot '../install.ps1'
$work = Join-Path ([IO.Path]::GetTempPath()) "ess smoke $([Guid]::NewGuid().ToString('N'))"
$project = Join-Path $work 'door-lamp'
$remote = Join-Path $work 'remote.git'
$smokeHome = Join-Path $work 'profile'
$stdout = Join-Path $work 'watch.out'
$stderr = Join-Path $work 'watch.err'
$watch = $null
$envBefore = @{}

function Write-SmokeEnv([string]$Name, $Value) {
    if ($null -eq $Value) { Remove-Item -LiteralPath "Env:$Name" -ErrorAction SilentlyContinue }
    else { Set-Item -LiteralPath "Env:$Name" -Value $Value }
}

function Set-SmokeEnv([string]$Name, $Value) {
    $envBefore[$Name] = [Environment]::GetEnvironmentVariable($Name)
    Write-SmokeEnv $Name $Value
}

function Run-Checked([string]$Exe, [string[]]$Arguments) {
    $text = (& $Exe @Arguments 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw "$([IO.Path]::GetFileName($Exe)) failed: $($text.Replace($work, '<temp>'))" }
    $text
}

function Expect([string]$Text, [string]$Needle, [string]$Check) {
    if (!$Text.Contains($Needle)) { throw "$Check did not report '$Needle': $($Text.Replace($work, '<temp>'))" }
}

function Wait-For([string]$Check, [scriptblock]$Ready) {
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds(60)
    while ([DateTimeOffset]::UtcNow -lt $deadline) {
        if ($watch.HasExited) { throw "Watch exited early while waiting for $Check." }
        if (& $Ready) { return }
        Start-Sleep -Milliseconds 250
    }
    throw "Timed out waiting for $Check."
}

function Remote-Head([string]$Ref = 'refs/heads/main') {
    (& git --git-dir="$remote" rev-parse --verify $Ref 2>$null | Out-String).Trim()
}

function Watch-Output {
    if (-not (Test-Path -LiteralPath $stdout)) { return '' }
    $reader = [IO.StreamReader]::new([IO.File]::Open($stdout, 'Open', 'Read', 'ReadWrite'))
    try { $reader.ReadToEnd() } finally { $reader.Dispose() }
}

function Read-UserPathValue($Key) {
    $name = $Key.GetValueNames() | Where-Object { $_ -ieq 'Path' } | Select-Object -First 1
    if ($null -eq $name) { return [pscustomobject]@{ Name = $null; Raw = $null; Kind = $null } }
    $kind = $Key.GetValueKind($name)
    $raw = $Key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    if ($kind -notin [Microsoft.Win32.RegistryValueKind]::String, [Microsoft.Win32.RegistryValueKind]::ExpandString -or
        $raw -isnot [string]) {
        throw 'Cannot snapshot the original user PATH as exact raw text.'
    }
    [pscustomobject]@{ Name = $name; Raw = $raw; Kind = $kind }
}

function Restore-UserPathValue($Key, $Prior) {
    if ($null -eq $Prior.Name) {
        $Key.DeleteValue('Path', $false)
    } else {
        $name = $Key.GetValueNames() | Where-Object { $_ -ieq 'Path' } | Select-Object -First 1
        if ($null -ne $name -and $name -cne $Prior.Name) { $Key.DeleteValue($name, $true) }
        $Key.SetValue($Prior.Name, $Prior.Raw, $Prior.Kind)
    }
    $restored = Read-UserPathValue $Key
    if ($restored.Name -cne $Prior.Name -or $restored.Raw -cne $Prior.Raw -or $restored.Kind -ne $Prior.Kind) {
        throw 'Could not restore the exact original user PATH.'
    }
}

function Verify-DefaultInstallUserPath([string]$Destination, [string]$Installed) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    if ($null -eq $key) { throw 'Cannot open the user environment registry key.' }
    try {
        $prior = Read-UserPathValue $key
        $processPath = [Environment]::GetEnvironmentVariable('Path', 'Process')
        $name = if ($null -eq $prior.Name) { 'Path' } else { $prior.Name }
        $seed = "$($Destination)-other;$work"
        $expected = "$seed;$Destination"
        Remove-Item -LiteralPath $Installed
        try {
            $key.SetValue($name, $seed, [Microsoft.Win32.RegistryValueKind]::String)
            for ($attempt = 1; $attempt -le 2; $attempt++) {
                $installOutput = (& $installScript 6>&1) -join "`n"
                Expect $installOutput 'Installed ess to' "Default offline install $attempt"
                if ((Read-UserPathValue $key).Raw -cne $expected -or
                    [Environment]::GetEnvironmentVariable('Path', 'User') -cne $expected) {
                    throw "Default offline install $attempt did not preserve prior user PATH entries and append the destination exactly once."
                }
                if ([Environment]::GetEnvironmentVariable('Path', 'Process') -cne $processPath) {
                    throw 'The installer changed process PATH.'
                }
                if ((Get-FileHash -LiteralPath $Installed).Hash -ne (Get-FileHash -LiteralPath $binary).Hash) {
                    throw 'The default installer executable differs from the published executable.'
                }
            }
            Expect (Run-Checked $Installed @('--version')) 'ess 0.' 'Default installed executable'
        } finally {
            try { Restore-UserPathValue $key $prior } finally {
                if ([Environment]::GetEnvironmentVariable('Path', 'Process') -cne $processPath) {
                    Write-SmokeEnv 'Path' $processPath
                    if ([Environment]::GetEnvironmentVariable('Path', 'Process') -cne $processPath) {
                        throw 'Could not restore the original process PATH.'
                    }
                }
            }
        }
    } finally { $key.Dispose() }
    Write-Host 'pass: default offline install persists user PATH once and restores the original value'
}

function Install-FromLocalArchive {
    $dist = Join-Path $work 'release archive'
    $staged = Join-Path $work 'to-zip'
    $destination = Join-Path $work 'installed'
    New-Item -ItemType Directory -Path $dist, $staged | Out-Null
    $arch = if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64') { 'arm64' } else { 'x64' }
    $inputBinary = Join-Path $staged 'ess.exe'
    Copy-Item -LiteralPath $binary -Destination $inputBinary
    Compress-Archive -LiteralPath $inputBinary -DestinationPath (Join-Path $dist "ess-win-$arch.zip")
    Set-SmokeEnv 'ESS_BASE_URL' ([Uri]::new($dist).AbsoluteUri)
    Set-SmokeEnv 'ESS_INSTALL_DIR' $destination
    function Invoke-WebRequest { throw 'The offline installer tried to use the network.' }
    function gh {
        if (($args -join ' ') -ne 'auth status') { throw 'The offline installer tried to use GitHub.' }
        $global:LASTEXITCODE = 1
    }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $installOutput = (& $installScript -SkipPath 6>&1) -join "`n"
    Expect $installOutput 'PATH unchanged (-SkipPath).' 'Offline installer'
    if ([Environment]::GetEnvironmentVariable('Path', 'User') -cne $userPath) { throw 'The installer changed user PATH.' }
    $installed = Join-Path $destination 'ess.exe'
    if ((Get-FileHash -LiteralPath $installed).Hash -ne (Get-FileHash -LiteralPath $binary).Hash) {
        throw 'The installed executable differs from the published executable.'
    }
    if ($IsWindows) { Expect (Run-Checked $installed @('--version')) 'ess 0.' 'Installed executable' }
    Write-Host 'pass: installed exact ZIP bytes from file:// without updating user PATH'
    if ($VerifyUserPath) { Verify-DefaultInstallUserPath $destination $installed }
}

New-Item -ItemType Directory -Path $project, $smokeHome | Out-Null
try {
    foreach ($key in 'HOME', 'USERPROFILE', 'LOCALAPPDATA', 'TEMP', 'TMP', 'TMPDIR', 'XDG_CONFIG_HOME', 'GH_CONFIG_DIR') {
        Set-SmokeEnv $key $smokeHome
    }
    Set-SmokeEnv 'ESS_HOME' (Join-Path $smokeHome 'ess')
    Set-SmokeEnv 'GIT_CONFIG_GLOBAL' (Join-Path $smokeHome 'gitconfig')
    Set-SmokeEnv 'GIT_CONFIG_NOSYSTEM' '1'
    Set-SmokeEnv 'GIT_ALLOW_PROTOCOL' 'file'
    Set-SmokeEnv 'GIT_TERMINAL_PROMPT' '0'
    Set-SmokeEnv 'GH_PROMPT_DISABLED' '1'
    Set-SmokeEnv 'LC_ALL' 'C'
    foreach ($key in 'GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN', 'GIT_DIR', 'GIT_WORK_TREE') {
        Set-SmokeEnv $key $null
    }

    Run-Checked git @('config', '--global', 'user.name', 'ESS smoke') | Out-Null
    Run-Checked git @('config', '--global', 'user.email', 'smoke@example.invalid') | Out-Null
    Run-Checked git @('init', '--bare', '-q', '-b', 'main', $remote) | Out-Null

    Push-Location -LiteralPath $project
    try {
        Expect (Run-Checked $binary @('--version')) 'ess 0.' 'Published executable'
        $output = Run-Checked $binary @('n')
        Expect $output 'StateSmith is ready.' 'Fresh StateSmith install'
        Expect $output 'made DoorLampSm.cs' 'Fresh .NET generation'
        if ($output.Contains([char]27)) { throw 'New command emitted an ANSI escape.' }
        foreach ($file in 'DoorLampSm.plantuml', 'DoorLampSm.cs', 'DoorLampSm.md', 'DoorLampSm.sim.html') {
            if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Generation did not create $file." }
        }
        $toolName = if ($IsWindows) { 'ss.cli.exe' } else { 'ss.cli' }
        if (!(Get-ChildItem -LiteralPath $env:ESS_HOME -Filter $toolName -File -Recurse)) {
            throw 'StateSmith was not unpacked in the isolated ESS_HOME.'
        }
        Write-Host 'pass: fresh pinned StateSmith install, generated files, readable output'

        Run-Checked git @('init', '-q', '-b', 'main') | Out-Null
        Run-Checked git @('remote', 'add', 'origin', $remote) | Out-Null
        Expect (Run-Checked $binary @('g')) 'Pushed to GitHub.' 'Local initial push'
        Expect (Run-Checked $binary @('g')) 'Nothing new.' 'Local repeated push'
        $pages = Run-Checked git @("--git-dir=$remote", 'ls-tree', '-r', '--name-only', 'gh-pages')
        if (@(Compare-Object @('.nojekyll', 'DoorLampSm.sim.html', 'index.html') ($pages -split '\r?\n')).Count -ne 0) {
            throw 'The local gh-pages tree did not contain exactly the simulator and index files.'
        }
        $beforePages = Remote-Head 'refs/heads/gh-pages'
        $before = Remote-Head
        if (!$before) { throw 'The local bare remote did not receive main.' }
        Write-Host 'pass: local bare git save, no-op repeat and isolated simulator page'
    } finally {
        Pop-Location
    }

    $diagram = Join-Path $project 'DoorLampSm.plantuml'
    $generated = Join-Path $project 'DoorLampSm.cs'
    $starter = [IO.File]::ReadAllText($diagram)
    $good = $starter.Replace('[*] --> Off', '[*] --> On')
    if ($good -ceq $starter) { throw 'The starter no longer has the expected Off transition.' }
    $beforeCode = (Get-FileHash -LiteralPath $generated).Hash
    $stdin = Join-Path $work 'watch.in'
    New-Item -ItemType File -Path $stdin | Out-Null
    $watch = Start-Process -FilePath $binary -ArgumentList 'w' -WorkingDirectory $project -PassThru -NoNewWindow -RedirectStandardInput $stdin -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    Wait-For 'initial watch make' { (Watch-Output).Contains('Nothing new.') }
    $rewriteAfter = [DateTimeOffset]::MinValue
    Wait-For 'the good watched save and push' {
        if ((Remote-Head) -ne $before) { return $true }
        if ([DateTimeOffset]::UtcNow -ge $rewriteAfter) {
            [IO.File]::WriteAllText($diagram, $good)
            $script:rewriteAfter = [DateTimeOffset]::UtcNow.AddSeconds(2)
        }
        return $false
    }
    $saved = Remote-Head
    $savedDiagram = Run-Checked git @("--git-dir=$remote", 'show', "$($saved):DoorLampSm.plantuml")
    Expect $savedDiagram '[*] --> On' 'Committed good diagram'
    if ((Get-FileHash -LiteralPath $generated).Hash -eq $beforeCode) { throw 'The good diagram did not regenerate C#.' }
    Wait-For 'the good watch update to Git Pages' { (Remote-Head 'refs/heads/gh-pages') -ne $beforePages }
    $goodPages = Remote-Head 'refs/heads/gh-pages'
    $goodCode = (Get-FileHash -LiteralPath $generated).Hash
    [IO.File]::WriteAllText($diagram, $good.Replace('[*] --> On', '[*] --> Off #brown'))
    Wait-For 'the broken watched save to be rejected' { (Watch-Output).Contains('Nothing was saved to git.') }
    Expect (Watch-Output) 'no viable alternative' 'StateSmith rejection reason'
    if ((Remote-Head) -ne $saved -or (Run-Checked git @('-C', $project, 'rev-parse', 'HEAD')) -ne $saved) {
        throw 'The broken diagram changed git history.'
    }
    if ((Remote-Head 'refs/heads/gh-pages') -ne $goodPages) { throw 'The broken diagram changed the simulator page.' }
    if ((Get-FileHash -LiteralPath $generated).Hash -ne $goodCode) { throw 'The broken diagram changed generated code.' }
    Write-Host 'pass: watch regenerates valid input and rejects broken input without committing'
    Install-FromLocalArchive
} catch {
    foreach ($log in $stdout, $stderr) {
        if (Test-Path -LiteralPath $log) { Write-Host ((Get-Content -LiteralPath $log -Tail 30 | Out-String).Replace($work, '<temp>')) }
    }
    throw
} finally {
    if ($null -ne $watch) {
        if (!$watch.HasExited) { $watch.Kill($true) }
        if (!$watch.WaitForExit(15000)) { throw 'The temporary watch process did not exit.' }
        $watch.Dispose()
    }
    foreach ($entry in $envBefore.GetEnumerator()) {
        Write-SmokeEnv $entry.Key $entry.Value
    }
    Remove-Item -LiteralPath $work -Recurse -Force
}
