[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('install', 'uninstall', 'start', 'stop', 'status', 'restart', 'help')]
    [string]$Action,
    [switch]$ConfirmUninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$taskName = 'Rclone NAS'
$taskPath = '\'
$vbsPath = Join-Path $env:USERPROFILE 'rclone-mount.vbs'
$logPath = Join-Path $env:USERPROFILE 'rclone-nas.log'
$wscriptPath = Join-Path ([Environment]::SystemDirectory) 'wscript.exe'
$permissions = '--file-perms 0777 --dir-perms 0777'
$mountArgs = 'mount nas: N: --no-console --vfs-cache-mode full --vfs-cache-max-size 5G --vfs-cache-max-age 24h --volname NAS {0} --log-file "{1}" --log-level INFO' -f $permissions, $logPath
$managedArgs = @($mountArgs, $mountArgs.Replace("$permissions ", ''))
$manualArgs = foreach ($line in $managedArgs) { $line.Replace('"' + $logPath + '"', $logPath) }
$rcPorts = 45859..45868
$restartCount = 255
$timeoutSeconds = 45

function Show-Help {
    @"
Skript pro vzdálený NAS nas: na N: v aktuální relaci Windows.
.\nas.ps1
.\nas.ps1 install
.\nas.ps1 uninstall -ConfirmUninstall
.\nas.ps1 start
.\nas.ps1 stop
.\nas.ps1 status
.\nas.ps1 restart
.\nas.ps1 help

Volba 7 v menu nastaví nebo změní přihlášení k WebDAV.
Ruční instalace nabídne nastavení při chybějícím profilu nebo odmítnutí přístupu.
"@
}

function Get-NasTask {
    Get-ScheduledTask | Where-Object { $_.TaskPath -eq $taskPath -and $_.TaskName -eq $taskName }
}

function ConvertTo-VbsString {
    param([string]$Value)
    '"' + $Value.Replace('"', '""') + '"'
}

function Test-RcPort {
    param([int]$Port)
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $Port)
    try {
        $probe.ExclusiveAddressUse = $true
        $probe.Start()
        return $true
    } catch [Net.Sockets.SocketException] {
        return $false
    } finally { $probe.Stop() }
}

function Get-InstallPort {
    param($Launcher, $Process)
    if ($Launcher -and $Launcher.Secret) {
        if ($Process -or (Test-RcPort $Launcher.Port)) { return $Launcher.Port }
    }
    foreach ($candidate in $rcPorts) {
        if (Test-RcPort $candidate) { return $candidate }
    }
    throw 'Pro místní řízení Rclone není dostupný žádný TCP port 45859–45868 na 127.0.0.1.'
}

function New-LauncherText {
    param([string]$Exe, [string]$Secret, [string]$Arguments = $mountArgs, [int]$Port)
    $lines = @('Set shell = CreateObject("WScript.Shell")')
    if ($Secret) {
        $lines += @(
            'Set env = shell.Environment("PROCESS")'
            'env("RCLONE_RC") = "true"'
            ('env("RCLONE_RC_ADDR") = "127.0.0.1:{0}"' -f $Port)
            'env("RCLONE_RC_USER") = "nas-local"'
            ('env("RCLONE_RC_PASS") = "{0}"' -f $Secret)
            'env("RCLONE_RC_NO_AUTH") = "false"'
            'env("RCLONE_RC_HTPASSWD") = ""'
            'env("RCLONE_RC_SERVE") = "false"'
        )
    }
    $lines += @(
        ('exe = ' + (ConvertTo-VbsString $Exe))
        ('args = ' + (ConvertTo-VbsString $Arguments))
    )
    if ($Secret) { $lines += 'On Error Resume Next' }
    $lines += 'exitCode = shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)'
    if ($Secret) { $lines += 'If Err.Number <> 0 Then WScript.Quit 1' }
    $lines += 'WScript.Quit exitCode'
    ($lines -join "`r`n") + "`r`n"
}

function Get-Launcher {
    if (-not (Test-Path -LiteralPath $vbsPath)) { return }
    $item = Get-Item -LiteralPath $vbsPath -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw [IO.InvalidDataException]::new('Cesta k VBS vede na složku nebo odkaz.')
    }
    try { $raw = [IO.File]::ReadAllText($vbsPath, [Text.UTF8Encoding]::new($false, $true)) }
    catch [Text.DecoderFallbackException] {
        $raw = Get-Content -LiteralPath $vbsPath -Raw -Encoding Default
    }
    $body = ($raw -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join "`r`n"
    if ($body -notmatch '(?m)^exe = "([A-Z]:\\[^"\r\n]+\\rclone\.exe)"\r?$') {
        throw [IO.InvalidDataException]::new('VBS nelze bezpečně rozpoznat. Soubor zůstal beze změny.')
    }
    $exe = $Matches[1]
    $secret = ''
    $port = 0
    if ($body -cmatch '(?m)^env\("RCLONE_RC_PASS"\) = "([0-9a-f]{64})"\r?$') {
        $secret = $Matches[1]
        if ($body -cmatch '(?m)^env\("RCLONE_RC_ADDR"\) = "127\.0\.0\.1:(\d{5})"\r?$') {
            $port = [int]$Matches[1]
        }
        if ($port -ne 55859 -and $port -notin $rcPorts) {
            throw [IO.InvalidDataException]::new('Neznámý port místního řízení ve VBS.')
        }
    }
    $variants = $managedArgs
    if (-not $secret) { $variants += $manualArgs }
    $expected = foreach ($variant in $variants) {
        (New-LauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant).TrimEnd()
    }
    if ($body -cnotin $expected) {
        throw [IO.InvalidDataException]::new('Obsah VBS neodpovídá očekávané konfiguraci. Soubor zůstal beze změny.')
    }
    [pscustomobject]@{ Exe = $exe; Secret = $secret; Port = $port; Text = $raw }
}

function Test-CurrentUser {
    param([string]$Account)
    if (-not $Account) { return $false }
    try {
        if ($Account -match '^S-1-') { return $Account -eq $identity.User.Value }
        if ($Account -notmatch '[\\@]') { $Account = "$env:COMPUTERNAME\$Account" }
        $sid = ([Security.Principal.NTAccount]$Account).Translate([Security.Principal.SecurityIdentifier])
        return $sid.Value -eq $identity.User.Value
    } catch { return $false }
}

function Assert-TaskOwnership {
    param($Task, $Launcher)
    if (-not $Task) { return }
    $actions = @($Task.Actions)
    $triggers = @($Task.Triggers)
    if (-not $Launcher -or $actions.Count -ne 1 -or $triggers.Count -ne 1 -or
        $actions[0].Execute -notin @('wscript.exe', $wscriptPath) -or
        $actions[0].Arguments -notin @($vbsPath, ('"{0}"' -f $vbsPath)) -or
        $triggers[0].CimClass.CimClassName -ne 'MSFT_TaskLogonTrigger' -or
        -not (Test-CurrentUser $triggers[0].UserId) -or
        -not (Test-CurrentUser $Task.Principal.UserId) -or $Task.Principal.LogonType -ne 'Interactive') {
        throw 'Úlohu Rclone NAS nelze bezpečně rozpoznat. Úloha zůstala beze změny.'
    }
}

function Get-MountProcesses {
    # Match the mount command in this session, then verify its user SID.
    $pattern = '^\s*(?:"[^"]+"|\S+)\s+mount\s+"?nas:"?\s+"?N:"?(?:\s|$)'
    foreach ($process in Get-CimInstance Win32_Process -Filter "Name='rclone.exe' AND SessionId=$sessionId") {
        if (-not $process.CommandLine) { throw 'Příkazovou řádku Rclone v této relaci nelze ověřit.' }
        if ($process.CommandLine -notmatch $pattern) { continue }
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwnerSid
        if ($owner.ReturnValue -ne 0) { throw 'Vlastníka procesu Rclone nelze ověřit.' }
        if ($owner.Sid -eq $identity.User.Value) { $process }
    }
}

function Test-ProjectProcess {
    param($Process, $Launcher)
    if (-not $Launcher) { return $false }
    $arguments = $Process.CommandLine -replace '^\s*(?:"[^"]+"|\S+)\s+', ''
    if ($arguments.TrimEnd() -notin ($managedArgs + $manualArgs)) { return $false }
    $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($Process.ParentProcessId)"
    if ($parent -and $parent.Name -eq 'wscript.exe' -and
        $parent.SessionId -eq $sessionId -and $parent.CreationDate -le $Process.CreationDate -and
        $parent.CommandLine -match ('\s+"?' + [regex]::Escape($vbsPath) + '"?\s*$')) {
        return $true
    }
    if ($Launcher.Secret) {
        try {
            Assert-RcProcess $Process $Launcher
            return $true
        } catch { return $false }
    }
    return $false
}

function Test-DriveOccupied {
    ('N:\' -in [Environment]::GetLogicalDrives()) -or (Test-Path -LiteralPath 'HKCU:\Network\N')
}

function Test-LauncherRunning {
    $pattern = '\s+"?' + [regex]::Escape($vbsPath) + '"?\s*$'
    $hosts = Get-CimInstance Win32_Process -Filter "Name='wscript.exe' AND SessionId=$sessionId"
    return @($hosts | Where-Object { $_.CommandLine -match $pattern }).Count -gt 0
}

function Test-NasDrive {
    if ('N:\' -notin [Environment]::GetLogicalDrives()) { return $false }
    $drive = [IO.DriveInfo]::new('N')
    try {
        return $drive.IsReady -and $drive.DriveType -eq [IO.DriveType]::Fixed -and
            $drive.DriveFormat -eq 'FUSE-rclone' -and $drive.VolumeLabel -eq 'NAS'
    } catch [IO.IOException] { return $false }
}

function Get-OwnedMount {
    param($Launcher)
    $processes = @(Get-MountProcesses)
    if ($processes.Count -gt 1 -or ($processes.Count -eq 1 -and
        -not (Test-ProjectProcess $processes[0] $Launcher))) {
        throw 'V relaci běží nejednoznačný nebo cizí mount nas: na N:.'
    }
    if ($processes.Count) { $processes[0] }
}

function Invoke-NasRc {
    param($Launcher, [string]$Endpoint)
    $authorization = 'Basic ' + [Convert]::ToBase64String(
        [Text.Encoding]::ASCII.GetBytes('nas-local:' + $Launcher.Secret))
    $request = [Net.HttpWebRequest][Net.WebRequest]::Create("http://127.0.0.1:$($Launcher.Port)/$Endpoint")
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Method = 'POST'
    $request.ContentLength = 0
    $request.Timeout = 3000
    $request.ReadWriteTimeout = 3000
    $request.Headers.Add('Authorization', $authorization)
    $response = $null
    try {
        $response = $request.GetResponse()
        $reader = [IO.StreamReader]::new($response.GetResponseStream())
        try { $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    } catch {
        throw "Lokální příkaz Rclone $Endpoint selhal. Podrobnosti zkontrolujte v logu."
    } finally {
        if ($response) { $response.Dispose() }
    }
}

function Assert-RcProcess {
    param($Process, $Launcher)
    if (-not $Launcher.Secret) { throw 'Běží původní připojení bez lokálního řízení. Zvolte 1 - Instalovat / aktualizovat (příkaz install). Po dokončení zápisů a uploadů se odhlaste z Windows a znovu přihlaste.' }
    # Some Windows providers omit State. Match the bound endpoint and verify core/pid below.
    $listener = @(Get-NetTCPConnection -LocalPort $Launcher.Port -ErrorAction Stop |
        Where-Object { $_.RemotePort -eq 0 -and $_.LocalAddress -in @('127.0.0.1', '0.0.0.0') })
    if ($listener.Count -ne 1 -or $listener[0].LocalAddress -ne '127.0.0.1' -or
        $listener[0].OwningProcess -ne $Process.ProcessId) {
        throw 'Lokální řízení tohoto procesu nelze ověřit. Pokud ještě běží původní připojení po aktualizaci, dokončete zápisy a uploady, odhlaste se z Windows a znovu přihlaste.'
    }
    $result = Invoke-NasRc $Launcher 'core/pid'
    if ($result.pid -ne $Process.ProcessId) { throw 'PID vrácený rozhraním Rclone nesouhlasí.' }
}

function Start-Nas {
    param($Task, $Launcher)
    if (-not $Task -or -not $Launcher) { throw 'Nejprve spusťte install.' }
    $process = Get-OwnedMount $Launcher
    if (Test-DriveOccupied) {
        if ($process -and (Test-NasDrive)) {
            if ($Launcher.Secret) { Assert-RcProcess $process $Launcher }
            if ($Task.State -eq 'Disabled') {
                Enable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null
            }
            Write-Host 'NAS už je připojen na N:.'
            return
        }
        throw 'N: je obsazeno a nelze je ověřit jako připojení NAS.'
    }
    if (-not $process -and $Task.State -notin @('Running', 'Queued') -and
        $Launcher.Secret -and -not (Test-RcPort $Launcher.Port)) {
        throw "Port 127.0.0.1:$($Launcher.Port) je obsazený nebo rezervovaný. Spusťte volbu 1 pro výběr jiného portu."
    }
    if ($Task.State -eq 'Disabled') {
        Enable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null
    }
    $alreadyStarting = $process -or $Task.State -in @('Running', 'Queued')
    if (-not $alreadyStarting) {
        Start-ScheduledTask -TaskName $taskName -TaskPath $taskPath
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $process = Get-OwnedMount $Launcher
        if ($process -and (Test-NasDrive)) {
            if ($Launcher.Secret) {
                Assert-RcProcess $process $Launcher
            }
            Write-Host "NAS je dostupný na N: (PID $($process.ProcessId))."
            return
        }
        Start-Sleep -Milliseconds 500
    } while ($timer.Elapsed.TotalSeconds -lt $timeoutSeconds)
    throw 'Připojení N: se v časovém limitu nepotvrdilo. Spusťte status a zkontrolujte log.'
}

function Get-StoppableMount {
    param($Launcher)
    $process = Get-OwnedMount $Launcher
    if ($process) { Assert-RcProcess $process $Launcher }
    return $process
}

function Stop-Nas {
    param($Task, $Launcher)
    $process = Get-StoppableMount $Launcher
    $wasEnabled = $Task -and $Task.State -ne 'Disabled'
    if ($wasEnabled) {
        Disable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null
    }
    $stopped = $false
    try {
        $current = Get-OwnedMount $Launcher
        if ($current) {
            if (-not $process -or $current.ProcessId -ne $process.ProcessId -or
                $current.CreationDate -ne $process.CreationDate) {
                throw 'Proces se během zastavování změnil. Zopakujte stop.'
            }
            $timer = [Diagnostics.Stopwatch]::StartNew()
            do {
                $stats = Invoke-NasRc $Launcher 'vfs/stats'
                $cache = $stats.diskCache
                if ($stats.fs -ne 'nas:' -or $null -eq $cache.erroredFiles -or
                    $null -eq $cache.uploadsInProgress -or $null -eq $cache.uploadsQueued) {
                    throw 'Stav cache pro nas: nelze ověřit.'
                }
                $idle = $cache.erroredFiles -eq 0 -and $cache.uploadsInProgress -eq 0 -and $cache.uploadsQueued -eq 0
                if (-not $idle) { Start-Sleep -Seconds 1 }
            } until ($idle -or $timer.Elapsed.TotalSeconds -ge $timeoutSeconds)
            if (-not $idle) { throw 'VFS cache stále obsahuje čekající, probíhající nebo chybné uploady.' }
            Assert-RcProcess $current $Launcher
            Invoke-NasRc $Launcher 'core/quit' | Out-Null
        }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        do {
            $activeTask = Get-NasTask
            if (-not (Get-OwnedMount $Launcher) -and -not (Test-DriveOccupied) -and
                -not (Test-LauncherRunning) -and
                (-not $activeTask -or $activeTask.State -notin @('Running', 'Queued'))) {
                $stopped = $true
                Write-Host 'N: je odpojeno a odpovídající proces neběží.'
                return
            }
            Start-Sleep -Milliseconds 500
        } while ($timer.Elapsed.TotalSeconds -lt $timeoutSeconds)
        throw 'Ukončení procesu nebo uvolnění N: se nepotvrdilo. Spusťte status.'
    } finally {
        if ($wasEnabled -and -not $stopped) {
            Enable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null
        }
    }
}

function Get-RcloneExe {
    $command = Get-Command rclone.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
        $file = Get-Item -LiteralPath $command.Source -Force
        # WinGet may place a symbolic link on PATH.
        if ($file.LinkType -eq 'SymbolicLink' -and $file.Target) {
            $target = [string]@($file.Target)[0]
            if (-not [IO.Path]::IsPathRooted($target)) { $target = Join-Path $file.DirectoryName $target }
            if (Test-Path -LiteralPath $target -PathType Leaf) { $file = Get-Item -LiteralPath $target }
        }
        $file.FullName
    }
}

function Invoke-RcloneCheck {
    param([string]$Exe, [string]$Arguments, [switch]$CaptureOutput)

    $startInfo = [Diagnostics.ProcessStartInfo]::new($Exe, "$Arguments --ask-password=false")
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
    $startInfo.RedirectStandardError = $true
    $startInfo.EnvironmentVariables.Remove('RCLONE_LOG_FILE')
    $process = [Diagnostics.Process]::Start($startInfo)
    try {
        $errors = $process.StandardError.ReadToEndAsync()
        $output = if ($CaptureOutput) { $process.StandardOutput.ReadToEndAsync() }
        else { $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null) }
        if (-not $process.WaitForExit(20000)) {
            # Only terminate this read-only check, never the mounted process.
            if (-not $process.HasExited) { $process.Kill() }
            throw 'Kontrola WebDAV překročila časový limit. Zkontrolujte dostupnost serveru.'
        }
        $null = $output.GetAwaiter().GetResult()
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            ErrorText = $errors.GetAwaiter().GetResult()
            Output = if ($CaptureOutput) { $output.Result }
        }
    } finally { $process.Dispose() }
}

function Get-NasRemote {
    param([string]$Exe)

    $result = Invoke-RcloneCheck $Exe 'listremotes --json --exact --name nas' -CaptureOutput
    if ($result.ExitCode -ne 0) { throw 'Rclone nemohl načíst profily. Ověřte konfiguraci aktuálního účtu.' }
    $remotes = @($result.Output | ConvertFrom-Json | Where-Object { $_ })
    if (-not $remotes.Count) { return }
    if ($remotes.Count -ne 1 -or $remotes[0].name -cne 'nas' -or
        $remotes[0].type -ne 'webdav' -or $remotes[0].source -ne 'file') {
        throw 'Profil nas: není uložený profil WebDAV. Správce jej nepřepíše.'
    }
    $remotes[0]
}

function Get-NasRemoteAccess {
    param([string]$Exe)

    if (-not (Get-NasRemote $Exe)) { return 'Missing' }
    $config = Invoke-RcloneCheck $Exe 'config redacted nas' -CaptureOutput
    $url = [regex]::Match($config.Output, '(?m)^url[ \t]*=[ \t]*(\S+)[ \t]*\r?$').Groups[1].Value
    if ($env:RCLONE_CONFIG_NAS_URL) { $url = $env:RCLONE_CONFIG_NAS_URL }
    elseif ($env:RCLONE_WEBDAV_URL) { $url = $env:RCLONE_WEBDAV_URL }
    $uri = $null
    if ($config.ExitCode -ne 0 -or -not [uri]::TryCreate($url, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https') {
        throw 'Profil nas: musí mít platnou HTTPS adresu WebDAV. Opravte ji volbou 7.'
    }
    $result = Invoke-RcloneCheck $Exe 'lsf nas: --max-depth 1 --contimeout 5s --timeout 10s --retries 1 --low-level-retries 1 --stats 0'
    if ($result.ExitCode -eq 0) { return 'Ready' }
    if ($result.ErrorText -match '\b(?:401\s+Unauthorized|403\s+Forbidden)\b') { return 'AccessDenied' }
    if ($result.ErrorText -match 'x509:|tls:|certificate') {
        throw 'Ověření WebDAV selhalo při navazování HTTPS. Zkontrolujte adresu a certifikát serveru.'
    }
    if ($result.ErrorText -match 'timeout|deadline exceeded|no such host|dial tcp') {
        throw 'Server WebDAV není dostupný. Zkontrolujte síť a adresu serveru.'
    }
    throw "Přístup k WebDAV nelze ověřit (kód Rclone $($result.ExitCode)). Zkontrolujte server a nastavení profilu."
}

function Set-NasRemote {
    param([string]$Exe)

    if ((Read-Host 'Otevřít průvodce Rclone pro profil nas:? [Y/N]') -ine 'y') {
        Write-Host 'Nastavení zrušeno.'
        return $false
    }
    if (Get-NasRemote $Exe) {
        Write-Host 'Ponechte adresu a typ služby, pokud se nezměnily. Zadejte uživatelské jméno a nové heslo.'
        $arguments = 'config update nas'
    } else {
        Write-Host 'Zadejte existující HTTPS adresu WebDAV, typ služby, uživatelské jméno a heslo.'
        $arguments = 'config create nas webdav'
    }
    # Inherit the console so prompts without a newline and hidden password input work.
    $startInfo = [Diagnostics.ProcessStartInfo]::new($Exe, "$arguments --all --no-output --ask-password=false")
    $startInfo.UseShellExecute = $false
    $startInfo.EnvironmentVariables.Remove('RCLONE_LOG_FILE')
    $process = [Diagnostics.Process]::Start($startInfo)
    try {
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw 'Průvodce Rclone nedokončil nastavení profilu nas:.' }
    } finally { $process.Dispose() }
    try {
        if ((Get-NasRemoteAccess $Exe) -ne 'Ready') { throw 'Server odmítl přístup nebo profil chybí.' }
    } catch {
        throw "Přístup po ukončení průvodce nebyl ověřen. Uložené nastavení můžete upravit volbou 7. $($_.Exception.Message)"
    }
    Write-Host 'Přístup k WebDAV byl ověřen. Běžící připojení načte nové údaje při příštím spuštění Rclone.'
    return $true
}

function Assert-Prerequisites {
    param([string]$Exe)
    if (-not $Exe) { throw 'rclone.exe nebyl nalezen v PATH nebo jeho soubor neexistuje.' }
    if (-not (Test-Path -LiteralPath (Join-Path ([Environment]::SystemDirectory) 'vbscript.dll') -PathType Leaf)) { throw 'Chybí volitelná součást VBScript.' }
    if (-not (Test-Path -LiteralPath $wscriptPath -PathType Leaf)) { throw 'Chybí Windows Script Host (wscript.exe).' }
    foreach ($key in @('HKCU:\Software\Microsoft\Windows Script Host\Settings',
                        'HKLM:\Software\Microsoft\Windows Script Host\Settings')) {
        if (-not (Test-Path -LiteralPath $key)) { continue }
        $settingsKey = Get-Item -LiteralPath $key
        try { $enabled = $settingsKey.GetValue('Enabled') }
        finally { $settingsKey.Dispose() }
        if ($null -ne $enabled -and $enabled -eq 0) {
            throw 'Windows Script Host je zakázán.'
        }
    }
    if (-not (Test-WinFsp)) { throw 'WinFsp nebo jeho knihovny nebyly nalezeny.' }
}

function Test-WinFsp {
    $registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry32')
    try {
        $winFsp = $registry.OpenSubKey('SOFTWARE\WinFsp')
        $directory = if ($winFsp) { try { $winFsp.GetValue('InstallDir') } finally { $winFsp.Dispose() } }
        if (-not $directory -or -not @(Get-ChildItem -LiteralPath (Join-Path $directory 'bin') -Filter 'winfsp-*.dll' -File -ErrorAction SilentlyContinue).Count) {
            return $false
        }
        return $true
    } finally { $registry.Dispose() }
}

function Test-TaskSettings {
    param($Task)
    if (-not $Task) { return $false }
    $settings = $Task.Settings
    $Task.Actions[0].Execute -eq $wscriptPath -and $Task.Actions[0].Arguments -ceq ('"{0}"' -f $vbsPath) -and
        $Task.Principal.RunLevel -eq 'Limited' -and $Task.Triggers[0].Enabled -and
        $settings.RestartCount -eq $restartCount -and
        [Xml.XmlConvert]::ToTimeSpan($settings.RestartInterval) -eq [TimeSpan]::FromMinutes(1) -and
        [Xml.XmlConvert]::ToTimeSpan($settings.ExecutionTimeLimit) -eq [TimeSpan]::Zero -and
        $settings.MultipleInstances -eq 'IgnoreNew' -and $settings.StartWhenAvailable -and
        -not $settings.DisallowStartIfOnBatteries -and -not $settings.StopIfGoingOnBatteries -and
        -not $settings.RunOnlyIfNetworkAvailable
}

function Set-LauncherFile {
    param([byte[]]$Bytes)
    # Stage a complete file next to the destination and atomically replace it.
    $temporary = Join-Path ([IO.Path]::GetDirectoryName($vbsPath)) ('.rclone-mount-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllBytes($temporary, $Bytes)
        if ([IO.File]::Exists($vbsPath)) {
            [IO.File]::Replace($temporary, $vbsPath, [NullString]::Value)
        } else {
            [IO.File]::Move($temporary, $vbsPath)
        }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

function Update-NasPath {
    # Preserve process-specific entries and append newly registered directories.
    foreach ($scope in 'Machine', 'User') {
        foreach ($dir in ([Environment]::GetEnvironmentVariable('Path', $scope) -split ';')) {
            if ($dir -and $dir -notin ($env:Path -split ';')) {
                $env:Path += ";$dir"
            }
        }
    }
}

function Install-NasDependencies {
    param([switch]$Interactive)
    Update-NasPath
    $missing = @()
    if (-not (Get-RcloneExe)) { $missing += 'Rclone.Rclone' }
    if (-not (Test-WinFsp)) { $missing += 'WinFsp.WinFsp' }
    if (-not $missing.Count) { return }

    $names = $missing -join ', '
    if (-not $Interactive) { throw "Chybí $names. Pro instalaci spusťte menu a zvolte 1." }
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $winget) {
        throw "WinGet není dostupný. Nainstalujte App Installer z Microsoft Store nebo doplňte $names ručně (https://rclone.org/downloads/ a https://winfsp.dev/rel/). Poté znovu otevřete správce."
    }
    if ((Read-Host "Nainstalovat přes WinGet chybějící balíčky $($names)? Windows může požádat o oprávnění správce. [Y/N]") -ine 'y') {
        throw 'Instalace nebyla potvrzena.'
    }
    foreach ($id in $missing) {
        & $winget.Source install --id $id --exact --source winget --no-upgrade | Out-Host
        $code = $LASTEXITCODE
        Update-NasPath
        if ($code -ne 0) { throw "WinGet nedokončil instalaci $id (kód $code). Zkontrolujte výpis výše a opakujte volbu 1." }
        if (($id -eq 'Rclone.Rclone' -and -not (Get-RcloneExe)) -or
            ($id -eq 'WinFsp.WinFsp' -and -not (Test-WinFsp))) {
            throw "Po instalaci nelze ověřit $id. Pokud instalátor požaduje restart Windows, proveďte jej. Potom znovu spusťte správce a zvolte 1."
        }
    }
}

function Write-MenuStatus {
    param([string]$Label, [string]$Value)
    $color = switch -Regex ($Value) {
        '^(Nainstalováno|Nastaveno|Zapnuto|Running|Připojen)$|^Běží ' { 'Green'; break }
        '^(Neúplná konfigurace|Obsazen|Nelze ověřit)' { 'Red'; break }
        default { 'Yellow' }
    }
    Write-Host $Label.PadRight(22) -NoNewline
    Write-Host $Value -ForegroundColor $color
}

function Show-NasDependencies {
    $profileState = 'Neověřeno'
    try {
        $exe = Get-RcloneExe
        $rcloneState = if ($exe) { 'Nainstalováno' } else { 'Nenalezeno v PATH' }
    } catch { $rcloneState = 'Neznámý stav'; $exe = $null }
    try {
        $fspState = if (Test-WinFsp) { 'Nainstalováno' } else { 'Nenalezeno' }
    } catch { $fspState = 'Neznámý stav' }
    if ($exe) {
        try {
            $profileState = if (Get-NasRemote $exe) { 'Nastaveno' } else { 'Nenastaveno' }
        } catch { $profileState = 'Nelze ověřit. ' + $_.Exception.Message }
    }
    Write-MenuStatus 'Rclone:' $rcloneState
    Write-MenuStatus 'WinFsp:' $fspState
    Write-MenuStatus 'WebDAV profil nas:' $profileState
}

function Install-Nas {
    param($Task, $Launcher, [switch]$Interactive)
    Install-NasDependencies -Interactive:$Interactive
    $exe = Get-RcloneExe
    Assert-Prerequisites $exe
    $process = Get-OwnedMount $Launcher
    $mounted = $process -and (Test-NasDrive)
    if ((Test-DriveOccupied) -and -not $mounted) { throw 'N: je obsazeno cizí nebo neověřenou jednotkou.' }
    $access = Get-NasRemoteAccess $exe
    if ($access -ne 'Ready') {
        $reason = if ($access -eq 'Missing') { 'Profil nas: chybí.' }
        else { 'Server WebDAV odmítl přístup. Ověřte přihlašovací údaje a oprávnění.' }
        if (-not $Interactive) { throw "$reason Nastavte přihlášení v menu volbou 7." }
        Write-Warning $reason
        if (-not (Set-NasRemote $exe)) { return }
    }
    if ($Launcher -and $Launcher.Secret) {
        $secret = $Launcher.Secret
    } else {
        $random = [Security.Cryptography.RandomNumberGenerator]::Create()
        try {
            $bytes = New-Object byte[] 32
            $random.GetBytes($bytes)
            $secret = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
        } finally { $random.Dispose() }
    }
    $port = Get-InstallPort $Launcher $process
    Write-Host "Místní řízení Rclone: 127.0.0.1:$port"
    $content = New-LauncherText -Exe $exe -Secret $secret -Port $port
    $changeFile = -not $Launcher -or $Launcher.Text -cne $content
    $changeTask = -not (Test-TaskSettings $Task)
    if (-not $changeFile -and -not $changeTask) {
        Start-Nas $Task $Launcher
        return
    }

    $oldBytes = if ($Launcher) { ,([IO.File]::ReadAllBytes($vbsPath)) }
    $fileWritten = $false
    $taskWritten = $false
    $startAttempted = $false
    try {
        if ($changeFile) {
            $encoding = [Text.Encoding]::Unicode
            Set-LauncherFile ($encoding.GetPreamble() + $encoding.GetBytes($content))
            $fileWritten = $true
        }
        if ($changeTask) {
            $state = @{
                TaskName = $taskName
                TaskPath = $taskPath
                Action = New-ScheduledTaskAction -Execute $wscriptPath -Argument ('"{0}"' -f $vbsPath)
                Trigger = New-ScheduledTaskTrigger -AtLogOn -User $identity.User.Value
                Principal = New-ScheduledTaskPrincipal -UserId $identity.User.Value -LogonType Interactive -RunLevel Limited
                Settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
                    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
                    -RestartCount $restartCount -RestartInterval ([TimeSpan]::FromMinutes(1))
            }
            if ($Task) { Set-ScheduledTask @state | Out-Null }
            else { Register-ScheduledTask @state | Out-Null }
            $taskWritten = $true
        }
        $newTask = Get-NasTask
        $newLauncher = Get-Launcher
        Assert-TaskOwnership $newTask $newLauncher
        if (-not (Test-TaskSettings $newTask)) { throw 'Plánovač neuložil požadované nastavení úlohy.' }
        $startAttempted = -not $mounted
        Start-Nas $newTask $newLauncher
        if ($mounted -and (-not $Launcher -or -not $Launcher.Secret -or $Launcher.Exe -ne $exe)) {
            Write-Host 'Běžící připojení zůstalo aktivní. Nový VBS se použije při příštím spuštění úlohy.'
        }
        Write-Host "Instalace ověřena. Opakování po selhání: $restartCount pokusů po jedné minutě."
    } catch {
        $reason = $_.Exception.Message
        try {
            $rollbackTask = Get-NasTask
            if ($startAttempted -and $rollbackTask) {
                Assert-TaskOwnership $rollbackTask (Get-Launcher)
                Stop-Nas $rollbackTask (Get-Launcher)
            }
            if ($fileWritten) {
                if ($Launcher) { Set-LauncherFile $oldBytes }
                else { Remove-Item -LiteralPath $vbsPath }
            }
            if ($taskWritten) {
                if ($Task) {
                    Set-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Action $Task.Actions `
                        -Trigger $Task.Triggers -Principal $Task.Principal -Settings $Task.Settings | Out-Null
                } else {
                    Unregister-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Confirm:$false
                }
            } elseif ($startAttempted -and $Task -and $Task.State -ne 'Disabled') {
                Enable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null
            }
            Write-Warning 'Původní klientská konfigurace byla zachována nebo obnovena.'
        } catch {
            Write-Warning ('Obnovení konfigurace se nepodařilo bezpečně dokončit. Spusťte status. ' + $_.Exception.Message)
        }
        throw $reason
    }
}

function Uninstall-Nas {
    param($Task, $Launcher, [switch]$Complete)
    if ($Task -or ($Launcher -and $Launcher.Secret)) {
        Stop-Nas $Task $Launcher
    }
    if ($Task) {
        try {
            Unregister-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Confirm:$false
        } catch {
            if ($Task.State -ne 'Disabled') {
                Enable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null
            }
            throw
        }
    }
    if ($Launcher -and $Launcher.Secret) { Remove-Item -LiteralPath $vbsPath }
    if (-not $Complete) { Write-Host 'Odinstalace dokončena.' }
}

function Get-PurgeFiles {
    param([string]$Path, [switch]$Directory)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Odkaz v cestě: $Path" }
    $parent = if ($item.PSIsContainer) { $item.Parent } else { $item.Directory }
    for ($node = $parent; $node; $node = $node.Parent) {
        if ($node.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Nelze odstranit odkaz ani jeho obsah: $Path"
        }
    }
    if ($item.PSIsContainer -ne [bool]$Directory) { throw "Neočekávaný typ položky: $Path" }
    if ($Directory) {
        foreach ($child in Get-ChildItem -LiteralPath $Path -Force) {
            Get-PurgeFiles $child.FullName -Directory:$child.PSIsContainer
        }
    }
    $item
}

function Get-PurgePlan {
    param($Mount)
    foreach ($root in $env:APPDATA, $env:LOCALAPPDATA, $env:USERPROFILE) {
        if ($root -notmatch '^[A-Za-z]:\\' -or $root -match '^[NZ]:' -or
            [IO.DriveInfo]::new($root).DriveType -ne 'Fixed') {
            throw 'Kompletní odinstalace vyžaduje místní složky uživatele.'
        }
    }
    foreach ($other in Get-CimInstance Win32_Process -Filter "Name='rclone.exe'") {
        if (-not $Mount -or $other.ProcessId -ne $Mount.ProcessId) {
            throw 'Běží další proces Rclone. Nejprve jej bezpečně ukončete.'
        }
    }
    $config = Join-Path $env:APPDATA 'rclone\rclone.conf'
    $cache = Join-Path $env:LOCALAPPDATA 'rclone'
    $exe = Get-RcloneExe
    $packages = @()
    if ($exe) {
        $paths = Invoke-RcloneCheck $exe 'config paths' -CaptureOutput
        $lines = $paths.Output -split '\r?\n'
        if ($paths.ExitCode -ne 0 -or "Config file: $config" -notin $lines -or
            "Cache dir: $cache" -notin ($lines -replace '^Cache dir:\s+', 'Cache dir: ')) {
            throw 'Nelze ověřit standardní cesty konfigurace a cache Rclone.'
        }
        $profiles = Invoke-RcloneCheck $exe 'listremotes --json' -CaptureOutput
        if ($profiles.ExitCode -ne 0 -or $profiles.Output.Trim() -notmatch '^\[') {
            throw 'Nelze ověřit profily Rclone.'
        }
        $all = @(foreach ($profile in ($profiles.Output | ConvertFrom-Json)) { $profile })
        if ($all.Count -gt 1 -or ($all.Count -eq 1 -and ($all[0].name -cne 'nas' -or
            $all[0].type -ne 'webdav' -or $all[0].source -ne 'file'))) {
            throw 'Rclone obsahuje jiný profil. Kompletní odinstalace byla odmítnuta.'
        }
        $packages += 'Rclone.Rclone'
    } elseif (Test-Path -LiteralPath $config) {
        throw 'Bez Rclone nelze bezpečně ověřit obsah konfigurace. Obnovte Rclone v PATH.'
    }
    if (Test-WinFsp) { $packages += 'WinFsp.WinFsp' }
    if ($packages.Count -and -not (Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'Pro kompletní odinstalaci je potřeba WinGet.'
    }
    $files = @(
        foreach ($folder in 'vfs\nas', 'vfsMeta\nas') {
            Get-PurgeFiles (Join-Path $cache $folder) -Directory
        }
        Get-PurgeFiles $logPath
        Get-PurgeFiles $config
    )
    $hash = if (Test-Path -LiteralPath $config) { (Get-FileHash -LiteralPath $config).Hash }
    [pscustomobject]@{ Files = $files; Packages = $packages; Config = $config; Cache = $cache; Hash = $hash }
}

function Assert-PurgeCache {
    param($Plan, $Mount)
    if (-not $mount -and @($plan.Files | Where-Object {
        -not $_.PSIsContainer -and $_.FullName -notin @($plan.Config, $logPath)
    }).Count) {
        throw 'Odpojená cache obsahuje soubory. Nejprve připojte NAS volbou 1 a dokončete uploady.'
    }
}

function Uninstall-NasComplete {
    param($Task, $Launcher)
    $mount = Get-StoppableMount $Launcher
    $plan = Get-PurgePlan $mount
    Assert-PurgeCache $plan $mount
    if ($Launcher -and -not $Launcher.Secret) { Write-Warning 'Původní ruční VBS zůstane zachován.' }
    if (-not $Task -and -not $Launcher -and -not $plan.Files.Count -and -not $plan.Packages.Count) {
        Write-Host 'Není co odinstalovat.'
        return
    }
    if ($Task) { Write-Host "Odstraní se úloha $taskName." }
    if ($Launcher -and $Launcher.Secret) { Write-Host "Odstraní se $vbsPath" }
    if ($plan.Packages.Count) { Write-Host "Odinstalují se balíčky $($plan.Packages -join ', ')." }
    Write-Host "Odstraní se existující profil nas: včetně přihlášení a konfigurace $($plan.Config)"
    Write-Host "Odstraní se log $logPath a cache vfs\nas a vfsMeta\nas v $($plan.Cache)."
    Write-Warning 'Rclone a WinFsp mohou používat i jiné aplikace a uživatelé. Zavřete soubory na N: a dokončete uploady.'
    $reply = [string](Read-Host 'Provést kompletní odinstalaci včetně konfigurace a přihlašovacích údajů? [Y/N]')
    if ($reply.Trim() -ine 'y') {
        Write-Host 'Akce zrušena.'
        return
    }
    $current = Get-PurgePlan $mount
    Assert-PurgeCache $current $mount
    if ($mount) {
        $live = Get-StoppableMount $Launcher
        if (-not $live -or $live.ProcessId -ne $mount.ProcessId -or $live.CreationDate -ne $mount.CreationDate) {
            throw 'Proces Rclone se změnil. Opakujte volbu 8.'
        }
    }
    if ($current.Hash -ne $plan.Hash -or ($current.Packages -join ',') -ne ($plan.Packages -join ',')) {
        throw 'Konfigurace se změnila. Opakujte volbu 8.'
    }
    Uninstall-Nas $Task $Launcher -Complete
    $current = Get-PurgePlan $null
    Assert-PurgeCache $current $mount
    if ($current.Hash -ne $plan.Hash) { throw 'Konfigurace se změnila. Soubory zůstaly zachovány.' }
    foreach ($file in $current.Files) {
        if ($file.PSIsContainer) { [IO.Directory]::Delete($file.FullName, $false) }
        else { [IO.File]::Delete($file.FullName) }
    }
    foreach ($id in $plan.Packages) {
        & winget.exe uninstall --id $id --exact --source winget --disable-interactivity | Out-Host
        $code = $LASTEXITCODE
        Update-NasPath
        if ($code -ne 0 -or ($id -eq 'Rclone.Rclone' -and (Get-RcloneExe)) -or
            ($id -eq 'WinFsp.WinFsp' -and (Test-WinFsp))) {
            throw "Odinstalaci $id nelze potvrdit (kód $code). Zkontrolujte zbývající programy v menu."
        }
    }
    $remaining = Get-PurgePlan $null
    $remainingLauncher = Get-Launcher
    if ((Get-NasTask) -or ($remainingLauncher -and $remainingLauncher.Secret) -or $remaining.Files.Count -or $remaining.Packages.Count) {
        throw 'Některé součásti zůstaly v systému. Zkontrolujte stav.'
    }
    Write-Host 'Kompletní odinstalace dokončena.'
}

function Show-Status {
    $task = $null
    $readFailed = $false
    try { $task = Get-NasTask } catch {
        $readFailed = $true
        Write-Warning ('Stav úlohy nelze načíst. ' + $_.Exception.Message)
    }
    if ($task) {
        Write-Host "Úloha: $($task.State)"
        try {
            $info = Get-ScheduledTaskInfo -TaskName $taskName -TaskPath $taskPath
            Write-Host ('Poslední návratový kód: {0} (0x{0:X8})' -f $info.LastTaskResult)
        } catch { Write-Warning 'Poslední návratový kód úlohy nelze načíst.' }
    } else { Write-Host 'Úloha nebyla nalezena nebo není přístupná.' }
    try {
        $launcher = Get-Launcher
        if ($launcher) { Write-Host "EXE ve VBS: $($launcher.Exe)" }
    } catch { Write-Warning $_.Exception.Message }
    $exe = Get-RcloneExe
    if ($exe) { Write-Host "EXE v PATH: $exe" }
    else { Write-Host 'EXE v PATH nebylo nalezeno.' }

    $processes = @()
    try { $processes = @(Get-MountProcesses) } catch {
        $readFailed = $true
        Write-Warning ('Proces nelze ověřit. ' + $_.Exception.Message)
    }
    if ($processes.Count) {
        foreach ($process in $processes) { Write-Host "Mount nas: N: odpovídá PID $($process.ProcessId)." }
    } else { Write-Host 'Odpovídající proces nebyl nalezen nebo jej nelze ověřit.' }
    Write-Host "N: je evidováno ve Windows: $(Test-DriveOccupied)"
    Write-Host "N: je dostupné jako svazek NAS: $(Test-NasDrive)"
    Write-Host "Log: $logPath"
    if (Test-Path -LiteralPath $logPath -PathType Leaf) {
        $lines = @(Get-Content -LiteralPath $logPath -Encoding UTF8 -Tail 20)
        $errors = @($lines | Where-Object { $_ -match '^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d (ERROR|CRITICAL|Fatal error):' }).Count
        Write-Host "Chybové záznamy v posledních $($lines.Count) řádcích logu: $errors"
        Write-Host 'Posledních 20 řádků logu lze zobrazit příkazem:'
        Write-Host 'Get-Content -LiteralPath "$env:USERPROFILE\rclone-nas.log" -Encoding UTF8 -Tail 20'
    }
    if ($readFailed) { throw 'Diagnostika je neúplná.' }
}

function Invoke-NasAction {
    param([string]$Command, [switch]$UninstallConfirmed, [switch]$Interactive)
    if ($Command -eq 'status') { Show-Status; return }
    if ($Command -eq 'uninstall' -and -not $UninstallConfirmed) {
        throw 'Odinstalaci potvrďte v menu nebo příkazem .\nas.ps1 uninstall -ConfirmUninstall.'
    }
    $mutex = [Threading.Mutex]::new($false, ('Global\RcloneNas-' + $identity.User.Value))
    $locked = $false
    try {
        try { $locked = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { throw 'Jiný příkaz nas.ps1 právě mění konfiguraci nebo připojení.' }
        if ($Command -eq 'configure') {
            $exe = Get-RcloneExe
            if (-not $exe) { throw 'rclone.exe nebyl nalezen v PATH nebo jeho soubor neexistuje.' }
            $null = Set-NasRemote $exe
            return
        }
        $task = Get-NasTask
        $launcher = Get-Launcher
        Assert-TaskOwnership $task $launcher
        switch ($Command) {
            'purge' {
                if (-not $Interactive) { throw 'Kompletní odinstalace vyžaduje volbu 8 v menu.' }
                Uninstall-NasComplete $task $launcher
            }
            'install'   { Install-Nas $task $launcher -Interactive:$Interactive }
            'uninstall' { Uninstall-Nas $task $launcher }
            'start'     { Start-Nas $task $launcher }
            'stop'      { Stop-Nas $task $launcher }
            'restart'   {
                if (-not $task) { throw 'Nejprve spusťte install.' }
                Stop-Nas $task $launcher
                Start-Nas (Get-NasTask) $launcher
            }
        }
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Show-MenuStatus {
    $task = $null
    $launcher = $null
    $installation = 'Neznámý stav'
    $taskState = 'Neznámý stav'
    $autoStart = 'Neznámý stav'
    $processState = 'Neznámý stav'
    $driveState = 'Neznámý stav'
    $warnings = [Collections.Generic.List[string]]::new()

    try {
        $task = Get-NasTask
        $taskState = if ($task) { [string]$task.State } else { 'Chybí' }
        $autoStart = 'Vypnuto'
        if ($task -and $task.State -ne 'Disabled') {
            $autoStart = 'Neověřeno'
        }
        try {
            $launcher = Get-Launcher
            if ($task -and $launcher) {
                try {
                    Assert-TaskOwnership $task $launcher
                    $installation = if (Test-Path -LiteralPath $launcher.Exe -PathType Leaf) {
                        'Nainstalováno'
                    } else { 'Neúplná konfigurace' }
                    $autoStart = if ($task.State -ne 'Disabled' -and $task.Settings.Enabled -and $task.Triggers[0].Enabled) {
                        'Zapnuto'
                    } else { 'Vypnuto' }
                } catch {
                    $installation = 'Neúplná konfigurace'
                    $warnings.Add($_.Exception.Message)
                }
            } elseif ($task -or $launcher) {
                $installation = 'Neúplná konfigurace'
            } else {
                $installation = 'Nenainstalováno'
            }
        } catch [IO.InvalidDataException] {
            $installation = 'Neúplná konfigurace'
            $warnings.Add($_.Exception.Message)
        } catch { $warnings.Add('VBS nelze načíst. ' + $_.Exception.Message) }
    } catch { $warnings.Add('Stav úlohy nelze načíst. ' + $_.Exception.Message) }

    $process = $null
    try {
        $process = Get-OwnedMount $launcher
        $processState = if ($process) { "Běží (PID $($process.ProcessId))" } else { 'Neběží' }
    } catch { $warnings.Add('Proces NASu nelze ověřit. ' + $_.Exception.Message) }

    try {
        $occupied = Test-DriveOccupied
        if (-not $occupied) {
            $driveState = 'Nepřipojen'
        } elseif ($process -and (Test-NasDrive)) {
            $driveState = 'Připojen'
        } else {
            $driveState = 'Obsazen nebo připojení NASu nelze ověřit'
        }
        if (($taskState -eq 'Running' -or $process -or $occupied) -and
            -not ($taskState -eq 'Running' -and $process -and $driveState -eq 'Připojen')) {
            $warnings.Add('Stav úlohy, procesu a jednotky N: se neshoduje.')
        }
    } catch { $warnings.Add('Stav jednotky N: nelze ověřit. ' + $_.Exception.Message) }

    Write-Host "`n=== NAS Manager ===`n" -ForegroundColor Cyan
    Show-NasDependencies
    Write-MenuStatus 'Instalace NAS:' $installation
    Write-MenuStatus 'Automatické spuštění:' $autoStart
    Write-MenuStatus 'Naplánovaná úloha:' $taskState
    Write-MenuStatus 'Proces Rclone:' $processState
    Write-MenuStatus 'Disk N:' $driveState
    foreach ($warning in $warnings) { Write-Warning $warning }
}

function Show-NasMenu {
    $commands = @{
        '1' = 'install'
        '2' = 'uninstall'
        '3' = 'start'
        '4' = 'stop'
        '5' = 'restart'
        '6' = 'status'
        '7' = 'configure'
        '8' = 'purge'
    }
    while ($true) {
        Show-MenuStatus
        Write-Host
        Write-Host '1 - Instalovat / aktualizovat' -ForegroundColor Green
        Write-Host '2 - Odinstalovat pouze připojení NAS' -ForegroundColor Yellow
        Write-Host '3 - Spustit' -ForegroundColor Green
        Write-Host '4 - Zastavit' -ForegroundColor Yellow
        Write-Host '5 - Restartovat' -ForegroundColor Yellow
        Write-Host '6 - Podrobný stav a diagnostika' -ForegroundColor Cyan
        Write-Host '7 - Nastavit přihlašovací údaje Rclone' -ForegroundColor Cyan
        Write-Host '8 - Kompletní odinstalace' -ForegroundColor Red
        Write-Host '0 - Ukončit'
        Write-Host
        $choice = Read-Host 'Vyberte akci'
        if ($null -eq $choice -or $choice.Trim() -eq '0') { return }
        $command = $commands[$choice.Trim()]
        if (-not $command) {
            Write-Warning 'Neplatná volba. Zadejte číslo 0 až 8.'
            continue
        }
        if ($command -in @('uninstall', 'stop', 'restart')) {
            try {
                $task = Get-NasTask
                $launcher = Get-Launcher
                Assert-TaskOwnership $task $launcher
                if ($command -eq 'restart' -and -not $task) { throw 'Nejprve zvolte 1 - Instalovat / aktualizovat.' }
                $null = Get-StoppableMount $launcher
            } catch {
                Write-Warning ('Akce nyní není dostupná. ' + $_.Exception.Message)
                $null = Read-Host 'Stiskněte Enter pro návrat do menu'
                continue
            }
            Write-Warning 'Zavřete soubory na N: a počkejte na dokončení zápisů a uploadů.'
            $question = switch ($command) {
                'uninstall' { 'Odinstalovat klientskou automatizaci? [Y/N]' }
                'stop'      { 'Odpojit NAS? [Y/N]' }
                'restart'   { 'Odpojit a znovu připojit NAS? [Y/N]' }
            }
            $reply = [string](Read-Host $question)
            if ($reply.Trim() -ine 'y') {
                Write-Host 'Akce zrušena.'
                continue
            }
        }
        try { Invoke-NasAction $command -Interactive -UninstallConfirmed:($command -eq 'uninstall') }
        catch { Write-Warning ('Akce selhala. ' + $_.Exception.Message) }
        $null = Read-Host 'Stiskněte Enter pro návrat do menu'
    }
}

if ($Action -eq 'help') { Show-Help; exit 0 }
try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    if ($PSBoundParameters.ContainsKey('Action')) {
        if ($Action -in @('stop', 'restart') -or ($Action -eq 'uninstall' -and $ConfirmUninstall)) {
            Write-Warning 'Zavřete soubory na N: a počkejte na dokončení zápisů a uploadů.'
        }
        Invoke-NasAction $Action -UninstallConfirmed:$ConfirmUninstall
    } else {
        Show-NasMenu
    }
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
