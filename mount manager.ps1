[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('install', 'uninstall', 'start', 'stop', 'status', 'restart', 'help', 'install-sftp', 'uninstall-sftp', 'start-sftp', 'stop-sftp', 'restart-sftp', 'status-sftp', 'configure')]
    [string]$Action,
    [switch]$ConfirmUninstall,
    [switch]$ConfirmStop
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$taskPath = '\'
$wscriptPath = Join-Path ([Environment]::SystemDirectory) 'wscript.exe'
$rcPorts = 45859..45868
$restartCount = 255
$timeoutSeconds = 45
$capacityTimeoutSeconds = 15
$logRotateBytes = 10MB
# WebDAV and SFTP cannot poll for changes, so a short directory cache shows files created via SMB quickly.
$dirCacheTime = '10s'
$dirCacheArg = '--dir-cache-time ' + $dirCacheTime

function Get-DirCacheState {
    param([string]$CommandLine)
    if ($CommandLine -cmatch '(?:^|\s)--dir-cache-time(?:\s+|=)(\S+)') {
        if ($Matches[1] -ceq $dirCacheTime) { return "Používá se ($dirCacheTime)" }
        return "Jiná hodnota ($($Matches[1]))"
    }
    return 'Chybí'
}

function Set-MountProfile {
    param([ValidateSet('webdav','sftp')][string]$Name)
    $script:profileName = $Name
    if ($Name -eq 'sftp') {
        $script:taskName = 'Rclone NAS SFTP'
        $script:mountLabel = 'NAS-SFTP'
        $script:vbsPath = Join-Path $env:USERPROFILE 'rclone-sftp-mount.vbs'
        $script:logPath = Join-Path $env:USERPROFILE 'rclone-sftp.log'
        $script:remoteName = 'nas-sftp'
        $script:legacyRemoteNames = @('nas-sftp-remote')
        $script:drive = 'M:'
        $script:volumeName = 'NAS-SFTP'
        $script:mountArgs = 'mount nas-sftp:/srv/storage M: --network-mode {1} --no-console --vfs-cache-mode full --file-perms 0777 --dir-perms 0777 --volname NAS-SFTP --log-file "{0}" --log-level INFO' -f $script:logPath, $dirCacheArg
        $script:capacityEnabled = $false
        $script:installChoice = '1'
    } else {
        $script:taskName = 'Rclone NAS'
        $script:mountLabel = 'NAS-WEBDAV'
        $script:vbsPath = Join-Path $env:USERPROFILE 'rclone-mount.vbs'
        $script:logPath = Join-Path $env:USERPROFILE 'rclone-nas.log'
        $script:remoteName = 'nas-webdav'
        $script:legacyRemoteNames = @('nas')
        $script:drive = 'N:'
        $script:volumeName = 'NAS-WEBDAV'
        $script:mountArgs = 'mount nas-webdav: N: --network-mode {1} --no-console --vfs-cache-mode full --vfs-cache-max-size 5G --vfs-cache-max-age 24h --volname NAS-WEBDAV --file-perms 0777 --dir-perms 0777 --log-file "{0}" --log-level INFO' -f $script:logPath, $dirCacheArg
        $script:capacityEnabled = $true
        $script:installChoice = '5'
    }
    $script:acceptedMountArgs = @($script:mountArgs)
    if ($script:logPath -notmatch '\s') { $script:acceptedMountArgs += $script:mountArgs.Replace('"' + $script:logPath + '"', $script:logPath) }
    $legacyArgs = $script:mountArgs.Replace(' --network-mode', '')
    $script:acceptedMountArgs += $legacyArgs
    if ($script:logPath -notmatch '\s') { $script:acceptedMountArgs += $legacyArgs.Replace('"' + $script:logPath + '"', $script:logPath) }
    if ($Name -eq 'webdav') {
        $priorLabelArgs = $script:mountArgs.Replace('--volname NAS-WEBDAV ', '--volname NAS ')
        $script:acceptedMountArgs += $priorLabelArgs
        $script:acceptedMountArgs += $priorLabelArgs.Replace(' --network-mode', '')
        if ($script:logPath -notmatch '\s') {
            $script:acceptedMountArgs += $priorLabelArgs.Replace('"' + $script:logPath + '"', $script:logPath)
            $script:acceptedMountArgs += $priorLabelArgs.Replace(' --network-mode', '').Replace('"' + $script:logPath + '"', $script:logPath)
        }
    }
    # Launchers and processes created before --dir-cache-time was added are outdated, not foreign.
    $script:acceptedMountArgs += @($script:acceptedMountArgs | ForEach-Object { $_.Replace(' ' + $dirCacheArg, '') })
    if ($Name -eq 'webdav') {
        # Recognize launchers created before the remote was renamed from nas: to nas-webdav:.
        $script:acceptedMountArgs += @($script:acceptedMountArgs | ForEach-Object { $_.Replace('mount nas-webdav: ', 'mount nas: ') })
    } else {
        # Recognize launchers created before the remote was renamed from nas-sftp-remote: to nas-sftp:.
        $script:acceptedMountArgs += @($script:acceptedMountArgs | ForEach-Object { $_.Replace('mount nas-sftp:/', 'mount nas-sftp-remote:/') })
    }
}
Set-MountProfile 'webdav'

function Show-Help {
    @"
Správa nezávislých připojení WebDAV (N:) a SFTP (M:) v aktuální relaci Windows.
& '.\mount manager.ps1'
& '.\mount manager.ps1' install
& '.\mount manager.ps1' install-sftp
& '.\mount manager.ps1' uninstall -ConfirmUninstall
& '.\mount manager.ps1' uninstall-sftp -ConfirmUninstall
& '.\mount manager.ps1' start
& '.\mount manager.ps1' start-sftp
& '.\mount manager.ps1' stop [-ConfirmStop]
& '.\mount manager.ps1' stop-sftp [-ConfirmStop]
& '.\mount manager.ps1' status
& '.\mount manager.ps1' status-sftp
& '.\mount manager.ps1' restart [-ConfirmStop]
& '.\mount manager.ps1' restart-sftp [-ConfirmStop]
& '.\mount manager.ps1' configure
& '.\mount manager.ps1' help

Stop a restart se bez -ConfirmStop zeptají na potvrzení.
Příkaz configure (volba 10 v menu) nastaví nebo změní přihlášení k WebDAV. SFTP
použije aliasy SSH oracle a nas-remote z %USERPROFILE%\.ssh\config; tento soubor
automaticky nemění.
"@
}

function Get-NasTask {
    # The root folder always exists, so listing it only fails on a real access problem.
    Get-ScheduledTask -TaskPath $taskPath -ErrorAction Stop | Where-Object { $_.TaskName -eq $taskName }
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
        ('logPath = ' + (ConvertTo-VbsString $logPath))
        'Set fso = CreateObject("Scripting.FileSystemObject")'
        'RotateLog'
        # A WinGet upgrade removes the versioned folder; fall back to the current PATH entry.
        'If Not fso.FileExists(exe) Then'
        '  whereText = ""'
        '  whereCode = RunCapture("where.exe rclone.exe", whereText)'
        '  exe = ""'
        '  If whereCode = 0 And Len(whereText) > 0 Then exe = Trim(Split(Replace(whereText, vbCr, ""), vbLf)(0))'
        '  If exe = "" Then'
        '    WriteLog "ERROR :", "rclone.exe was not found; run the NAS manager install again"'
        '    WScript.Quit 2'
        '  End If'
        '  If Not fso.FileExists(exe) Then'
        '    WriteLog "ERROR :", "rclone.exe was not found; run the NAS manager install again"'
        '    WScript.Quit 2'
        '  End If'
        '  WriteLog "NOTICE:", "rclone.exe from the launcher is missing; using the copy found in PATH"'
        'End If'
    )
    if ($capacityEnabled) {
        # Capacity is optional: outside the LAN the mount must still start over HTTPS.
        $lines += @(
            'capacityText = ""'
            'sshCode = RunCapture("ssh.exe -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 ubuntu@ubuntuserver.local " & Chr(34) & "timeout 10 df -B1 --output=size /srv/storage | tail -n 1" & Chr(34), capacityText)'
            'capacityText = Trim(Replace(Replace(capacityText, vbCr, ""), vbLf, ""))'
            'Set numberPattern = New RegExp'
            'numberPattern.Pattern = "^[1-9][0-9]{0,17}$"'
            'If sshCode = 0 And numberPattern.Test(capacityText) Then'
            '  args = args & " --vfs-disk-space-total-size " & capacityText & "B"'
            'Else'
            '  WriteLog "NOTICE:", "SSH capacity query failed (exit code " & CStr(sshCode) & "); mounting without disk size"'
            'End If'
        )
    }
    $lines += @(
        'exitCode = shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)'
        'WScript.Quit exitCode'
        'Function RunCapture(command, ByRef outputText)'
        '  On Error Resume Next'
        '  outputText = ""'
        '  tempBase = fso.BuildPath(fso.GetSpecialFolder(2), fso.GetTempName)'
        '  outPath = tempBase & ".out"'
        '  errPath = tempBase & ".err"'
        '  RunCapture = shell.Run("%ComSpec% /d /s /c " & Chr(34) & command & " > " & Chr(34) & outPath & Chr(34) & " 2> " & Chr(34) & errPath & Chr(34) & Chr(34), 0, True)'
        '  If Err.Number <> 0 Then RunCapture = -1'
        '  Err.Clear'
        '  If fso.FileExists(outPath) Then'
        '    If fso.GetFile(outPath).Size > 0 Then'
        '      Set outFile = fso.OpenTextFile(outPath, 1)'
        '      outputText = outFile.ReadAll'
        '      outFile.Close'
        '    End If'
        '    fso.DeleteFile outPath, True'
        '  End If'
        '  If fso.FileExists(errPath) Then fso.DeleteFile errPath, True'
        'End Function'
        'Sub WriteLog(level, message)'
        '  On Error Resume Next'
        '  Set logFile = fso.OpenTextFile(logPath, 8, True, 0)'
        '  logFile.WriteLine Year(Now) & "/" & Right("0" & Month(Now), 2) & "/" & Right("0" & Day(Now), 2) & " " & Right("0" & Hour(Now), 2) & ":" & Right("0" & Minute(Now), 2) & ":" & Right("0" & Second(Now), 2) & " " & level & " " & message'
        '  logFile.Close'
        'End Sub'
        'Sub RotateLog()'
        '  On Error Resume Next'
        '  If Not fso.FileExists(logPath) Then Exit Sub'
        ('  If fso.GetFile(logPath).Size <= {0} Then Exit Sub' -f $logRotateBytes)
        '  If fso.FileExists(logPath & ".old") Then fso.DeleteFile logPath & ".old", True'
        '  fso.MoveFile logPath, logPath & ".old"'
        'End Sub'
    )
    ($lines -join "`r`n") + "`r`n"
}

function New-LegacyLauncherText {
    # Frozen generator of earlier launcher versions, used only to recognize them safely.
    param([string]$Exe, [string]$Secret, [string]$Arguments = $mountArgs, [int]$Port, [switch]$Legacy, [switch]$PriorDynamic, [switch]$PreNewlineFix, [switch]$PreByteSuffix, [switch]$WithUsedSize)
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
    if (-not $capacityEnabled) {
        $lines += 'exitCode = shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)'
        $lines += 'WScript.Quit exitCode'
    } elseif ($Legacy) {
        if ($Secret) { $lines += 'On Error Resume Next' }
        $lines += 'exitCode = shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)'
        if ($Secret) { $lines += 'If Err.Number <> 0 Then WScript.Quit 1' }
        $lines += 'WScript.Quit exitCode'
    } else {
        $lines += @(
            ('logPath = ' + (ConvertTo-VbsString $logPath))
            'Set fso = CreateObject("Scripting.FileSystemObject")'
            'sshCommand = "ssh.exe -o BatchMode=yes -o ConnectTimeout=8 ubuntu@ubuntuserver.local " & Chr(34) & "df -B1 --output=size /srv/storage | tail -n 1" & Chr(34)'
            'On Error Resume Next'
            'Set ssh = shell.Exec(sshCommand)'
            'If Err.Number <> 0 Then'
            '  WriteFailure "SSH could not be started"'
            '  WScript.Quit 20'
            'End If'
            'On Error GoTo 0'
            'startedAt = Timer'
            "Do While ssh.Status = 0"
            '  If Timer - startedAt < 0 Then startedAt = startedAt - 86400'
            ('  If Timer - startedAt >= {0} Then' -f $capacityTimeoutSeconds)
            '    On Error Resume Next'
            '    ssh.Terminate'
            '    On Error GoTo 0'
            '    WriteFailure "SSH capacity query timed out"'
            '    WScript.Quit 21'
            '  End If'
            '  WScript.Sleep 100'
            'Loop'
            'capacityText = ssh.StdOut.ReadAll'
            'If Right(capacityText, 2) = vbCrLf Then'
            '  capacityText = Left(capacityText, Len(capacityText) - 2)'
            'ElseIf Right(capacityText, 1) = vbLf Or Right(capacityText, 1) = vbCr Then'
            '  capacityText = Left(capacityText, Len(capacityText) - 1)'
            'End If'
            'capacityText = Trim(capacityText)'
            'sshError = ssh.StdErr.ReadAll'
            'If ssh.ExitCode <> 0 Then'
            '  failureMessage = "SSH capacity query failed; exit code " & CStr(ssh.ExitCode)'
            '  If InStr(1, sshError, "Could not resolve hostname", vbTextCompare) > 0 Then'
            '    failureMessage = "SSH hostname resolution failed"'
            '  ElseIf InStr(1, sshError, "Host key verification failed", vbTextCompare) > 0 Then'
            '    failureMessage = "SSH host key verification failed"'
            '  ElseIf InStr(1, sshError, "Permission denied", vbTextCompare) > 0 Then'
            '    failureMessage = "SSH authentication failed"'
            '  ElseIf InStr(1, sshError, "Connection timed out", vbTextCompare) > 0 Or InStr(1, sshError, "No route to host", vbTextCompare) > 0 Then'
            '    failureMessage = "SSH connection failed or timed out"'
            '  End If'
            '  WriteFailure failureMessage'
            '  WScript.Quit 22'
            'End If'
            'Set numberPattern = New RegExp'
            'numberPattern.Pattern = "^[0-9]+$"'
            'numberPattern.Global = False'
            'If Not numberPattern.Test(capacityText) Or Len(capacityText) > 19 Then'
            '  WriteFailure "SSH capacity query returned invalid output"'
            '  WScript.Quit 23'
            'End If'
            'Do While Len(capacityText) > 1 And Left(capacityText, 1) = "0"'
            '  capacityText = Mid(capacityText, 2)'
            'Loop'
            'If Len(capacityText) = 19 And StrComp(capacityText, "9223372036854775807", 0) > 0 Then'
            '  WriteFailure "SSH capacity value is out of range"'
            '  WScript.Quit 23'
            'End If'
            'If capacityText = "0" Then'
            '  WriteFailure "SSH capacity value must be positive"'
            '  WScript.Quit 23'
            'End If'
            $(if ($WithUsedSize) { 'args = args & " --vfs-disk-space-total-size " & capacityText & "B --vfs-used-is-size"' } else { 'args = args & " --vfs-disk-space-total-size " & capacityText & "B"' })
            'exitCode = shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)'
            'WScript.Quit exitCode'
            'Sub WriteFailure(message)'
            '  On Error Resume Next'
            '  Set logStream = CreateObject("ADODB.Stream")'
            '  logStream.Type = 2'
            '  logStream.Charset = "utf-8"'
            '  logStream.Open'
            '  If fso.FileExists(logPath) Then'
            '    logStream.LoadFromFile logPath'
            '    logStream.Position = logStream.Size'
            '    logStream.WriteText vbCrLf'
            '  End If'
            '  logStream.WriteText Year(Now) & "/" & Right("0" & Month(Now), 2) & "/" & Right("0" & Day(Now), 2) & " " & Right("0" & Hour(Now), 2) & ":" & Right("0" & Minute(Now), 2) & ":" & Right("0" & Second(Now), 2) & " ERROR: " & message, 1'
            '  logStream.SaveToFile logPath, 2'
            '  logStream.Close'
            'End Sub'
        )
    }
    $text = ($lines -join "`r`n") + "`r`n"
    if ($PriorDynamic) {
        $currentFailureBlock = @(
            '  failureMessage = "SSH capacity query failed; exit code " & CStr(ssh.ExitCode)'
            '  If InStr(1, sshError, "Could not resolve hostname", vbTextCompare) > 0 Then'
            '    failureMessage = "SSH hostname resolution failed"'
            '  ElseIf InStr(1, sshError, "Host key verification failed", vbTextCompare) > 0 Then'
            '    failureMessage = "SSH host key verification failed"'
            '  ElseIf InStr(1, sshError, "Permission denied", vbTextCompare) > 0 Then'
            '    failureMessage = "SSH authentication failed"'
            '  ElseIf InStr(1, sshError, "Connection timed out", vbTextCompare) > 0 Or InStr(1, sshError, "No route to host", vbTextCompare) > 0 Then'
            '    failureMessage = "SSH connection failed or timed out"'
            '  End If'
            '  WriteFailure failureMessage'
            '  WScript.Quit 22'
            'End If'
        ) -join "`r`n"
        $priorFailureBlock = @(
            '  WriteFailure "SSH capacity query failed; exit code " & CStr(ssh.ExitCode)'
            '  WScript.Quit 22'
            'End If'
        ) -join "`r`n"
        $text = $text.Replace($currentFailureBlock, $priorFailureBlock)
        $text = $text.Replace((@(
            'Do While Len(capacityText) > 1 And Left(capacityText, 1) = "0"'
            '  capacityText = Mid(capacityText, 2)'
            'Loop'
        ) -join "`r`n"), '')
    }
    if ($PriorDynamic -or $PreByteSuffix) {
        $text = $text.Replace('capacityText & "B --vfs-used-is-size"', 'capacityText & " --vfs-used-is-size"')
    }
    if ($PreNewlineFix) {
        $text = $text.Replace((@(
            'capacityText = ssh.StdOut.ReadAll'
            'If Right(capacityText, 2) = vbCrLf Then'
            '  capacityText = Left(capacityText, Len(capacityText) - 2)'
            'ElseIf Right(capacityText, 1) = vbLf Or Right(capacityText, 1) = vbCr Then'
            '  capacityText = Left(capacityText, Len(capacityText) - 1)'
            'End If'
            'capacityText = Trim(capacityText)'
        ) -join "`r`n"), 'capacityText = Trim(ssh.StdOut.ReadAll)')
    }
    $text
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
    # Only variants whose exact args line is present can match; the full comparison below stays strict.
    $candidateArgs = @($acceptedMountArgs | Where-Object { $body.Contains('args = ' + (ConvertTo-VbsString $_)) })
    $expected = foreach ($variant in $candidateArgs) {
        foreach ($candidate in @(
            (New-LauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant)
            (New-LegacyLauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant)
            (New-LegacyLauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant -WithUsedSize)
            (New-LegacyLauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant -PreByteSuffix)
            (New-LegacyLauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant -PreNewlineFix)
            (New-LegacyLauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant -PreNewlineFix -PreByteSuffix)
            (New-LegacyLauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant -PriorDynamic)
            (New-LegacyLauncherText -Exe $exe -Secret $secret -Port $port -Arguments $variant -Legacy)
        )) {
            ($candidate -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join "`r`n"
        }
    }
    if ($body -cnotin $expected) {
            throw [IO.InvalidDataException]::new('Obsah VBS neodpovídá očekávané konfiguraci. Zkontrolujte povinné parametry --network-mode, --file-perms 0777 a --dir-perms 0777. Soubor zůstal beze změny.')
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
    # A missing VBS is allowed: the action itself must still point to this manager's VBS path.
    if ($actions.Count -ne 1 -or $triggers.Count -ne 1 -or
        $actions[0].Execute -notin @('wscript.exe', $wscriptPath) -or
        $actions[0].Arguments -notin @($vbsPath, ('"{0}"' -f $vbsPath)) -or
        $triggers[0].CimClass.CimClassName -ne 'MSFT_TaskLogonTrigger' -or
        -not (Test-CurrentUser $triggers[0].UserId) -or
        -not (Test-CurrentUser $Task.Principal.UserId) -or $Task.Principal.LogonType -ne 'Interactive') {
        throw "Úlohu $taskName nelze bezpečně rozpoznat. Úloha zůstala beze změny."
    }
}

function Get-MountProcesses {
    # Match the mount command in this session, then verify its user SID.
    $remotePattern = (@($remoteName) + $legacyRemoteNames | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $pattern = '^\s*(?:"[^"]+"|\S+)\s+mount\s+"?(?:' + $remotePattern + ')' + [regex]::Escape($(if ($profileName -eq 'sftp') { ':/srv/storage' } else { ':' })) + '"?\s+"?' + [regex]::Escape($drive) + '"?(?:\s|$)'
    foreach ($process in Get-CimInstance Win32_Process -Filter "Name='rclone.exe' AND SessionId=$sessionId") {
        if (-not $process.CommandLine) {
            Start-Sleep -Milliseconds 100
            $current = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.ProcessId)" -ErrorAction SilentlyContinue
            if (-not $current) { continue }
            $process = $current
            if (-not $process.CommandLine) { throw 'Příkazovou řádku běžícího procesu Rclone v této relaci nelze ověřit.' }
        }
        if ($process.CommandLine -notmatch $pattern) { continue }
        try { $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwnerSid -ErrorAction Stop }
        catch {
            $current = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.ProcessId)" -ErrorAction SilentlyContinue
            if (-not $current) { continue }
            throw 'Vlastníka běžícího procesu Rclone nelze ověřit.'
        }
        if ($owner.ReturnValue -ne 0) {
            $current = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.ProcessId)" -ErrorAction SilentlyContinue
            if (-not $current) { continue }
            throw 'Vlastníka běžícího procesu Rclone nelze ověřit.'
        }
        if ($owner.Sid -eq $identity.User.Value) { $process }
    }
}

function Test-ProjectProcess {
    param($Process, $Launcher)
    if (-not $Launcher) { return $false }
    $arguments = $Process.CommandLine -replace '^\s*(?:"[^"]+"|\S+)\s+', ''
    $recognizedArguments = $false
    foreach ($expected in $acceptedMountArgs) {
        if ($arguments.TrimEnd() -ceq $expected -or
        $arguments.TrimEnd() -cmatch ('^' + [regex]::Escape($expected) + ' --vfs-disk-space-total-size [1-9][0-9]{0,18}B?(?: --vfs-used-is-size)?$')) {
            $recognizedArguments = $true
            break
        }
    }
    if (-not $recognizedArguments) { return $false }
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
    (($drive + '\') -in [Environment]::GetLogicalDrives()) -or (Test-Path -LiteralPath ('HKCU:\Network\' + $drive.Substring(0,1)))
}

function Test-LauncherRunning {
    $pattern = '\s+"?' + [regex]::Escape($vbsPath) + '"?\s*$'
    $hosts = Get-CimInstance Win32_Process -Filter "Name='wscript.exe' AND SessionId=$sessionId"
    return @($hosts | Where-Object { $_.CommandLine -match $pattern }).Count -gt 0
}

function Test-NasDrive {
    if (($script:drive + '\') -notin [Environment]::GetLogicalDrives()) { return $false }
    $driveInfo = [IO.DriveInfo]::new($script:drive.Substring(0,1))
    try {
        $knownLabels = @($script:volumeName)
        if ($script:profileName -eq 'webdav') { $knownLabels += 'NAS' }
        $driveTypeKnown = $driveInfo.DriveType -eq [IO.DriveType]::Fixed -and $driveInfo.VolumeLabel -in $knownLabels
        # Network-mode FUSE drives can report Network with no volume label.
        $networkModeDrive = $driveInfo.DriveType -eq [IO.DriveType]::Network -and
            ([string]::IsNullOrWhiteSpace($driveInfo.VolumeLabel) -or $driveInfo.VolumeLabel -in $knownLabels)
        return $driveInfo.IsReady -and $driveInfo.DriveFormat -eq 'FUSE-rclone' -and
            ($driveTypeKnown -or $networkModeDrive)
    } catch [IO.IOException] { return $false }
}

function Get-OwnedMount {
    param($Launcher)
    $processes = @(Get-MountProcesses)
    if ($processes.Count -gt 1 -or ($processes.Count -eq 1 -and
        -not (Test-ProjectProcess $processes[0] $Launcher))) {
        throw "V relaci běží nejednoznačný nebo cizí mount $remoteName na $drive."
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
    if (-not $Launcher.Secret) { throw "Běží původní připojení bez lokálního řízení. Zvolte $installChoice - Instalovat / aktualizovat. Po dokončení zápisů a uploadů se odhlaste z Windows a znovu přihlaste." }
    # Some Windows providers omit State. Match the bound endpoint and verify core/pid below.
    # No listener is reported as an error, which the count check below turns into a clear message.
    $listener = @(Get-NetTCPConnection -LocalPort $Launcher.Port -ErrorAction SilentlyContinue |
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
    if (-not $Task -or -not $Launcher) { throw "Nejprve nainstalujte připojení volbou $installChoice." }
    $process = Get-OwnedMount $Launcher
    if (Test-DriveOccupied) {
        if ($process -and (Test-NasDrive)) {
            if ($Launcher.Secret) { Assert-RcProcess $process $Launcher }
            if ($Task.State -eq 'Disabled') {
                Enable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null
            }
            Write-Host "$mountLabel už je připojen na $drive."
            return
        }
        throw "$drive je obsazeno a nelze je ověřit jako připojení NAS."
    }
    if (-not $process -and $Task.State -notin @('Running', 'Queued') -and
        $Launcher.Secret -and -not (Test-RcPort $Launcher.Port)) {
        throw "Port 127.0.0.1:$($Launcher.Port) je obsazený nebo rezervovaný. Spusťte volbu $installChoice pro výběr jiného portu."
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
            Write-Host "$mountLabel je dostupný na $drive (PID $($process.ProcessId))."
            return
        }
        Start-Sleep -Milliseconds 500
    } while ($timer.Elapsed.TotalSeconds -lt $timeoutSeconds)
    $launcherResult = $null
    try { $launcherResult = (Get-ScheduledTaskInfo -TaskName $taskName -TaskPath $taskPath).LastTaskResult } catch { }
    if ($launcherResult -in @(20, 21, 22, 23)) {
        throw "Starší VBS ukončil spuštění kvůli selhání dotazu SSH na kapacitu (kód $launcherResult). Aktualizujte jej volbou $installChoice."
    }
    throw "Připojení na $drive se v časovém limitu nepotvrdilo. Spusťte status a zkontrolujte log."
}

function Get-StoppableMount {
    param($Launcher)
    $process = Get-OwnedMount $Launcher
    if ($process) { Assert-RcProcess $process $Launcher }
    return $process
}

function Stop-Nas {
    param($Task, $Launcher, [switch]$Quiet)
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
                $fsSuffix = if ($profileName -eq 'sftp') { ':/srv/storage' } else { ':' }
                $expectedFs = @(@($remoteName) + $legacyRemoteNames | ForEach-Object { $_ + $fsSuffix })
                if ($stats.fs -notin $expectedFs -or $null -eq $cache.erroredFiles -or
                    $null -eq $cache.uploadsInProgress -or $null -eq $cache.uploadsQueued) {
                    throw "Stav cache pro ${remoteName}: nelze ověřit."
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
                if (-not $Quiet) { Write-Host "$mountLabel ($drive) je odpojen a odpovídající proces neběží." }
                return
            }
            Start-Sleep -Milliseconds 500
        } while ($timer.Elapsed.TotalSeconds -lt $timeoutSeconds)
        throw "Ukončení procesu nebo uvolnění $drive se nepotvrdilo. Spusťte status."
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
            throw 'Kontrola Rclone překročila časový limit. Zkontrolujte dostupnost serveru.'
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

    $result = Invoke-RcloneCheck $Exe ('listremotes --json --exact --name ' + $remoteName) -CaptureOutput
    if ($result.ExitCode -ne 0) { throw 'Rclone nemohl načíst profily. Ověřte konfiguraci aktuálního účtu.' }
    $remotes = @($result.Output | ConvertFrom-Json | Where-Object { $_ })
    if (-not $remotes.Count) { return }
    $expectedType = if ($profileName -eq 'sftp') { 'sftp' } else { 'webdav' }
    if ($remotes.Count -ne 1 -or $remotes[0].name -cne $remoteName -or
        $remotes[0].type -ne $expectedType -or $remotes[0].source -ne 'file') {
        throw "Profil ${remoteName}: neodpovídá očekávanému typu $expectedType. Správce jej nepřepíše."
    }
    $remotes[0]
}

function Get-NasRemoteAccess {
    param([string]$Exe)

    if (-not (Get-NasRemote $Exe)) { return 'Missing' }
    if ($profileName -eq 'sftp') {
        # Read the selected remote in memory because `config redacted` masks host and user as XXX.
        $config = Invoke-RcloneCheck $Exe ('config show ' + $remoteName) -CaptureOutput
        $profileLines = @{}
        foreach ($line in ($config.Output -split '\r?\n')) {
            if ($line -match '^\s*([^#=]+?)\s*=\s*(.*?)\s*$') { $profileLines[$matches[1].Trim()] = $matches[2].Trim() }
        }
        $profileMismatch = $config.ExitCode -ne 0 -or $profileLines['host'] -cne 'nas-remote' -or
            $profileLines['user'] -cne 'ubuntu' -or $profileLines['port'] -cne '22' -or
            $profileLines['shell_type'] -cne 'unix' -or $profileLines['disable_hashcheck'] -ine 'true' -or
            $profileLines['ssh'] -cne 'ssh nas-remote'
        if ($profileMismatch) {
            throw 'Profil SFTP má odlišné nebo chybějící hodnoty host, user, port, shell_type, ssh či disable_hashcheck. Nebyl změněn.'
        }
        $ssh = Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $ssh) { throw 'Windows OpenSSH Client (ssh.exe) nebyl nalezen.' }
        $sshInfo = [Diagnostics.ProcessStartInfo]::new($ssh.Source, '-F "' + (Join-Path $env:USERPROFILE '.ssh\config') + '" -o BatchMode=yes -o ConnectTimeout=10 nas-remote "test -d /srv/storage"')
        $sshInfo.UseShellExecute = $false; $sshInfo.CreateNoWindow = $true
        $sshInfo.RedirectStandardOutput = $true; $sshInfo.RedirectStandardError = $true
        $probe = [Diagnostics.Process]::Start($sshInfo)
        try {
            $err = $probe.StandardError.ReadToEndAsync(); $null = $probe.StandardOutput.ReadToEndAsync()
            if (-not $probe.WaitForExit(15000)) { if (-not $probe.HasExited) { $probe.Kill() }; throw 'Ověření SSH SFTP překročilo časový limit.' }
            if ($probe.ExitCode -ne 0) { throw ('SSH na nas-remote nebo vzdálený adresář /srv/storage není dostupný: ' + $err.Result.Trim()) }
        } finally { $probe.Dispose() }
        return 'Ready'
    }
    $config = Invoke-RcloneCheck $Exe 'config redacted nas-webdav' -CaptureOutput
    $url = [regex]::Match($config.Output, '(?m)^url[ \t]*=[ \t]*(\S+)[ \t]*\r?$').Groups[1].Value
    if ($env:RCLONE_CONFIG_NAS_WEBDAV_URL) { $url = $env:RCLONE_CONFIG_NAS_WEBDAV_URL }
    elseif ($env:RCLONE_WEBDAV_URL) { $url = $env:RCLONE_WEBDAV_URL }
    $uri = $null
    if ($config.ExitCode -ne 0 -or -not [uri]::TryCreate($url, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https') {
        throw 'Profil nas-webdav: musí mít platnou HTTPS adresu WebDAV. Opravte ji volbou 10.'
    }
    $result = Invoke-RcloneCheck $Exe 'lsf nas-webdav: --max-depth 1 --contimeout 5s --timeout 10s --retries 1 --low-level-retries 1 --stats 0'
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

    if ($profileName -eq 'sftp') {
        if (Get-NasRemote $Exe) { return }
        $sshConfig = Join-Path $env:USERPROFILE '.ssh\config'
        if (-not (Test-Path -LiteralPath $sshConfig -PathType Leaf)) { throw "SSH konfigurace chybí: $sshConfig. Správce ji automaticky nevytváří." }
        $text = Get-Content -LiteralPath $sshConfig -Raw
        foreach ($alias in 'oracle','nas-remote') {
            if ($text -notmatch ('(?im)^\s*Host\s+(?:[^#\r\n]*\s)?' + [regex]::Escape($alias) + '(?:\s|$)')) { throw "V SSH konfiguraci chybí alias $alias. Soubor nebyl změněn." }
        }
        $create = 'config create nas-sftp sftp host nas-remote user ubuntu port 22 shell_type unix ssh "ssh nas-remote" disable_hashcheck true'
        $result = Invoke-RcloneCheck $Exe $create
        if ($result.ExitCode -ne 0 -or (Get-NasRemoteAccess $Exe) -ne 'Ready') { throw 'Nelze vytvořit nebo ověřit profil SFTP.' }
        Write-Host 'Profil SFTP byl vytvořen a SSH přístup k /srv/storage ověřen.'
        return $true
    }

    if ((Read-Host 'Otevřít průvodce Rclone pro profil nas-webdav:? [Y/N]') -ine 'y') {
        Write-Host 'Nastavení zrušeno.'
        return $false
    }
    if (Get-NasRemote $Exe) {
        Write-Host 'Ponechte adresu a typ služby, pokud se nezměnily. Zadejte uživatelské jméno a nové heslo.'
        $arguments = 'config update nas-webdav'
    } else {
        Write-Host 'Zadejte existující HTTPS adresu WebDAV, typ služby, uživatelské jméno a heslo.'
        $arguments = 'config create nas-webdav webdav'
    }
    # Inherit the console so prompts without a newline and hidden password input work.
    $startInfo = [Diagnostics.ProcessStartInfo]::new($Exe, "$arguments --all --no-output --ask-password=false")
    $startInfo.UseShellExecute = $false
    $startInfo.EnvironmentVariables.Remove('RCLONE_LOG_FILE')
    $process = [Diagnostics.Process]::Start($startInfo)
    try {
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw 'Průvodce Rclone nedokončil nastavení profilu nas-webdav:.' }
    } finally { $process.Dispose() }
    try {
        if ((Get-NasRemoteAccess $Exe) -ne 'Ready') { throw 'Server odmítl přístup nebo profil chybí.' }
    } catch {
        throw "Přístup po ukončení průvodce nebyl ověřen. Uložené nastavení můžete upravit volbou 10. $($_.Exception.Message)"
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
    # Unset intervals come back empty; treat them as a mismatch instead of failing.
    if ([string]::IsNullOrEmpty($settings.RestartInterval) -or [string]::IsNullOrEmpty($settings.ExecutionTimeLimit)) { return $false }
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
    if (-not $Interactive) { throw "Chybí $names. Pro instalaci spusťte menu a zvolte $installChoice." }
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
        if ($code -ne 0) { throw "WinGet nedokončil instalaci $id (kód $code). Zkontrolujte výpis výše a opakujte volbu $installChoice." }
        if (($id -eq 'Rclone.Rclone' -and -not (Get-RcloneExe)) -or
            ($id -eq 'WinFsp.WinFsp' -and -not (Test-WinFsp))) {
            throw "Po instalaci nelze ověřit $id. Pokud instalátor požaduje restart Windows, proveďte jej. Potom znovu spusťte správce a zvolte $installChoice."
        }
    }
}

function Write-MenuStatus {
    param([string]$Label, [string]$Value)
    $color = switch -Regex ($Value) {
        '^(Nainstalováno|Nastaveno|Zapnuto|Running|Připojen)$|^Běží |^Používá se' { 'Green'; break }
        '^(Neúplná konfigurace|Obsazen|Nelze ověřit|Jiná hodnota)' { 'Red'; break }
        default { 'Yellow' }
    }
    Write-Host $Label.PadRight(24) -NoNewline
    Write-Host $Value -ForegroundColor $color
}

function Show-NasDependencies {
    try {
        $exe = Get-RcloneExe
        $rcloneState = if ($exe) { 'Nainstalováno' } else { 'Nenalezeno v PATH' }
    } catch { $rcloneState = 'Neznámý stav'; $exe = $null }
    try {
        $fspState = if (Test-WinFsp) { 'Nainstalováno' } else { 'Nenalezeno' }
    } catch { $fspState = 'Neznámý stav' }
    Write-MenuStatus 'Rclone:' $rcloneState
    Write-MenuStatus 'WinFsp:' $fspState
}

function Install-Nas {
    param($Task, $Launcher, [switch]$Interactive)
    Install-NasDependencies -Interactive:$Interactive
    $exe = Get-RcloneExe
    Assert-Prerequisites $exe
    $process = Get-OwnedMount $Launcher
    $mounted = $process -and (Test-NasDrive)
    if ((Test-DriveOccupied) -and -not $mounted) { throw "$drive je obsazeno cizí nebo neověřenou jednotkou." }
    $access = Get-NasRemoteAccess $exe
    if ($access -ne 'Ready') {
        $reason = if ($access -eq 'Missing') { "Profil ${remoteName}: chybí." }
        else { 'Server WebDAV odmítl přístup. Ověřte přihlašovací údaje a oprávnění.' }
        $hint = if ($profileName -eq 'sftp') { "Vytvořte jej v menu volbou $installChoice." } else { 'Nastavte přihlášení v menu volbou 10.' }
        if (-not $Interactive) { throw "$reason $hint" }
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
    Write-Host "Místní řízení Rclone pro ${mountLabel}: 127.0.0.1:$port"
    $content = New-LauncherText -Exe $exe -Secret $secret -Port $port
    $changeFile = -not $Launcher -or $Launcher.Text -cne $content
    $changeTask = -not (Test-TaskSettings $Task)
    $requiresNetworkModeRestart = $mounted -and $process.CommandLine -notmatch '(?:^|\s)--network-mode(?:\s|$)'
    # A missing --dir-cache-time alone never restarts a running mount; the user restarts it when convenient.
    $dirCacheNotice = if ($mounted -and -not $requiresNetworkModeRestart -and
        (Get-DirCacheState $process.CommandLine) -ne "Používá se ($dirCacheTime)") {
        if ($Launcher -and $Launcher.Secret) {
            "Běžící připojení nepoužívá $dirCacheArg. Změna se projeví po restartu připojení (příkaz restart$(if ($profileName -eq 'sftp') { '-sftp' }))."
        } else {
            # A mount without local RC cannot be restarted safely by this manager.
            "Běžící připojení nepoužívá $dirCacheArg. Změna se projeví po odhlášení z Windows a novém přihlášení."
        }
    }
    if (-not $changeFile -and -not $changeTask) {
        Start-Nas $Task $Launcher
        if ($dirCacheNotice) { Write-Host $dirCacheNotice -ForegroundColor Yellow }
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
        $startAttempted = -not $mounted -or $requiresNetworkModeRestart
        if ($requiresNetworkModeRestart) {
            Stop-Nas $Task $Launcher
            $newTask = Get-NasTask
        }
        Start-Nas $newTask $newLauncher
        if ($mounted -and -not $requiresNetworkModeRestart -and (-not $Launcher -or -not $Launcher.Secret -or $Launcher.Exe -ne $exe)) {
            Write-Host 'Běžící připojení zůstalo aktivní. Nový VBS se použije při příštím spuštění úlohy.'
        }
        if ($dirCacheNotice) { Write-Host $dirCacheNotice -ForegroundColor Yellow }
        Write-Host "Instalace $mountLabel ověřena. Opakování po selhání: $restartCount pokusů po jedné minutě."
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
            if ($requiresNetworkModeRestart -and $Launcher) {
                if ($Task -and $Task.State -ne 'Disabled') {
                    Enable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null
                }
                $restoredTask = Get-NasTask
                $restoredLauncher = Get-Launcher
                Start-Nas $restoredTask $restoredLauncher
            }
            Write-Warning 'Původní klientská konfigurace byla zachována nebo obnovena.'
        } catch {
            Write-Warning ('Obnovení konfigurace se nepodařilo bezpečně dokončit. Spusťte status. ' + $_.Exception.Message)
        }
        throw $reason
    }
}

function Uninstall-Nas {
    param($Task, $Launcher, [switch]$AlreadyStopped)
    if ($Task -or ($Launcher -and $Launcher.Secret)) {
        # Re-verify even after a preceding stop; only the duplicate success message is suppressed.
        Stop-Nas $Task $Launcher -Quiet:$AlreadyStopped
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
    Write-Host "Odinstalace $mountLabel (úloha $taskName) dokončena."
}

function Show-Status {
    $task = $null
    $readFailed = $false
    try { $task = Get-NasTask } catch {
        $readFailed = $true
        Write-Warning ('Stav úlohy nelze načíst. ' + $_.Exception.Message)
    }
    if ($task) {
        $taskColor = if ($task.State -eq 'Ready') { 'Green' } elseif ($task.State -eq 'Disabled') { 'Yellow' } else { 'Cyan' }
        Write-Host ('Úloha:'.PadRight(38)) -NoNewline; Write-Host $task.State -ForegroundColor $taskColor
        try {
            $info = Get-ScheduledTaskInfo -TaskName $taskName -TaskPath $taskPath
            Write-Host ('Poslední kód úlohy:'.PadRight(38)) -NoNewline
            Write-Host ('{0} (0x{0:X8})' -f $info.LastTaskResult) -ForegroundColor $(if ($info.LastTaskResult -eq 0) { 'Green' } else { 'Yellow' })
        } catch { Write-Warning 'Poslední návratový kód úlohy nelze načíst.' }
    } else { Write-Host ('Úloha:'.PadRight(38)) -NoNewline; Write-Host 'Nenalezena nebo nepřístupná' -ForegroundColor Yellow }
    try {
        $launcher = Get-Launcher
        if ($launcher) { Write-Host ('EXE ve VBS:'.PadRight(38)) -NoNewline; Write-Host $launcher.Exe -ForegroundColor Gray }
    } catch { Write-Warning $_.Exception.Message }
    $exe = Get-RcloneExe
    if ($exe) { Write-Host ('EXE v PATH:'.PadRight(38)) -NoNewline; Write-Host $exe -ForegroundColor Gray }
    else { Write-Host ('EXE v PATH:'.PadRight(38)) -NoNewline; Write-Host 'Nenalezeno' -ForegroundColor Red }
    try {
        $profileState = if ($exe -and (Get-NasRemote $exe)) { 'Nastaveno' } elseif ($exe) { 'Nenastaveno' } else { 'Neověřeno' }
        Write-Host (('Profil {0}:' -f $remoteName).PadRight(38)) -NoNewline
        Write-Host $profileState -ForegroundColor $(if ($profileState -eq 'Nastaveno') { 'Green' } else { 'Yellow' })
    } catch { Write-Host (('Profil {0}:' -f $remoteName).PadRight(38)) -NoNewline; Write-Host 'Nelze ověřit' -ForegroundColor Red }

    $processes = @()
    try { $processes = @(Get-MountProcesses) } catch {
        $readFailed = $true
        Write-Warning ('Proces nelze ověřit. ' + $_.Exception.Message)
    }
    if ($processes.Count) {
        foreach ($process in $processes) { Write-Host ('Proces Rclone:'.PadRight(38)) -NoNewline; Write-Host ("Běží (PID {0})" -f $process.ProcessId) -ForegroundColor Green }
    } else { Write-Host ('Proces Rclone:'.PadRight(38)) -NoNewline; Write-Host 'Neběží nebo nelze ověřit' -ForegroundColor Yellow }
    $networkModeState = if (-not $processes.Count) { 'Proces neběží' } elseif ($processes | Where-Object { $_.CommandLine -notmatch '(?:^|\s)--network-mode(?:\s|$)' }) { 'Chybí' } else { 'Používá se' }
    Write-Host ('Parametr --network-mode:'.PadRight(38)) -NoNewline
    Write-Host $networkModeState -ForegroundColor $(if ($networkModeState -eq 'Používá se') { 'Green' } elseif ($networkModeState -eq 'Chybí') { 'Red' } else { 'Yellow' })
    $dirCacheStates = @($processes | ForEach-Object { Get-DirCacheState $_.CommandLine } | Select-Object -Unique)
    $dirCacheState = if (-not $processes.Count) { 'Proces neběží' } elseif ($dirCacheStates.Count -eq 1) { $dirCacheStates[0] } else { $dirCacheStates -join ', ' }
    Write-Host ('Parametr --dir-cache-time:'.PadRight(38)) -NoNewline
    Write-Host $dirCacheState -ForegroundColor $(if ($dirCacheState -ceq "Používá se ($dirCacheTime)") { 'Green' } elseif ($dirCacheState -eq 'Proces neběží') { 'Yellow' } else { 'Red' })
    if ($processes.Count -and $dirCacheState -cne "Používá se ($dirCacheTime)") {
        Write-Host "Změna adresářů provedená mimo $drive (např. přes Z:) se může projevit se zpožděním (výchozí cache adresářů je 5 minut). Spusťte install$(if ($profileName -eq 'sftp') { '-sftp' }) a potom restart$(if ($profileName -eq 'sftp') { '-sftp' })." -ForegroundColor Yellow
    }
    $occupied = Test-DriveOccupied
    $mounted = Test-NasDrive
    Write-Host (('Disk {0}' -f $drive).PadRight(38)) -NoNewline
    Write-Host $(if ($mounted) { 'Připojen' } elseif ($occupied) { 'Obsazen nebo neověřen' } else { 'Nepřipojen' }) -ForegroundColor $(if ($mounted) { 'Green' } elseif ($occupied) { 'Red' } else { 'Yellow' })
    Write-Host ('Log:'.PadRight(38)) -NoNewline; Write-Host $logPath -ForegroundColor Gray
    if (Test-Path -LiteralPath $logPath -PathType Leaf) {
        $lines = @(Get-Content -LiteralPath $logPath -Encoding UTF8 -Tail 20)
        # Rclone pads the level (for example "ERROR :"). Skip the harmless notice about the mount root symlink.
        $errors = @($lines | Where-Object {
            $_ -match '^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d (ERROR|CRITICAL|Fatal error)\s*:' -and
            $_ -notmatch 'symlinks not supported without the --links flag'
        }).Count
        Write-Host ('Chyby v posledních {0} řádcích:' -f $lines.Count).PadRight(38) -NoNewline
        Write-Host $errors -ForegroundColor $(if ($errors) { 'Red' } else { 'Green' })
        Write-Host ('Zobrazit log:'.PadRight(38)) -NoNewline
        Write-Host ('Get-Content -LiteralPath "{0}" -Encoding UTF8 -Tail 20' -f $logPath) -ForegroundColor Gray
    }
    if ($readFailed) { throw 'Diagnostika je neúplná.' }
}

function Invoke-NasAction {
    param([string]$Command, [switch]$UninstallConfirmed, [switch]$Interactive)
    if ($Command -match '-sftp$') { Set-MountProfile 'sftp'; $Command = $Command -replace '-sftp$','' }
    else { Set-MountProfile 'webdav' }
    if ($Command -eq 'status') {
        Show-Status
        return
    }
    if ($Command -in @('uninstall', 'uninstall-all') -and -not $UninstallConfirmed) {
        throw "Odinstalaci potvrďte v menu nebo příkazem & '.\mount manager.ps1' uninstall -ConfirmUninstall."
    }
    $mutex = [Threading.Mutex]::new($false, ('Global\RcloneNas-' + $identity.User.Value))
    $locked = $false
    try {
        try { $locked = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { throw 'Jiný příkaz mount manager.ps1 právě mění konfiguraci nebo připojení.' }
        if ($Command -eq 'configure') {
            $exe = Get-RcloneExe
            if (-not $exe) { throw 'rclone.exe nebyl nalezen v PATH nebo jeho soubor neexistuje.' }
            $null = Set-NasRemote $exe
            return
        }
        if ($Command -eq 'uninstall-all') {
            # Stop both mounts first so a failed stop prevents every destructive step.
            $stoppedMounts = [Collections.Generic.List[object]]::new()
            try {
                foreach ($mountProfile in 'webdav', 'sftp') {
                    Set-MountProfile $mountProfile
                    $task = Get-NasTask; $launcher = Get-Launcher
                    Assert-TaskOwnership $task $launcher
                    # A profile that is not installed has nothing to stop; its drive letter may belong to another device.
                    if (-not $task -and -not ($launcher -and $launcher.Secret)) { continue }
                    $wasRunning = [bool](Get-OwnedMount $launcher)
                    Stop-Nas $task $launcher
                    $stoppedMounts.Add([pscustomobject]@{ Profile = $mountProfile; Task = $task; Launcher = $launcher; WasRunning = $wasRunning })
                }
            } catch {
                $reason = $_.Exception.Message
                # Restore mounts that were already stopped by this uninstall.
                foreach ($stopped in $stoppedMounts) {
                    try {
                        Set-MountProfile $stopped.Profile
                        if ($stopped.Task -and $stopped.Task.State -ne 'Disabled') {
                            if ($stopped.WasRunning) { Start-Nas (Get-NasTask) $stopped.Launcher }
                            else { Enable-ScheduledTask -TaskName $taskName -TaskPath $taskPath | Out-Null }
                        }
                    } catch { Write-Warning ("Připojení $mountLabel se nepodařilo obnovit. Spusťte status. " + $_.Exception.Message) }
                }
                throw $reason
            }
            foreach ($mountProfile in 'webdav', 'sftp') {
                Set-MountProfile $mountProfile
                $task = Get-NasTask; $launcher = Get-Launcher
                Assert-TaskOwnership $task $launcher
                Uninstall-Nas $task $launcher -AlreadyStopped
            }
            return
        }
        $task = Get-NasTask
        $launcher = Get-Launcher
        Assert-TaskOwnership $task $launcher
        switch ($Command) {
            'install'   { Install-Nas $task $launcher -Interactive:$Interactive }
            'uninstall' { Uninstall-Nas $task $launcher }
            'start'     { Start-Nas $task $launcher }
            'stop'      { Stop-Nas $task $launcher }
            'restart'   {
                if (-not $task) { throw "Nejprve nainstalujte připojení volbou $installChoice." }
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
    param([switch]$MenuProfile, [string]$SectionName)
    $task = $null
    $launcher = $null
    $installation = 'Neznámý stav'
    $taskState = 'Neznámý stav'
    $autoStart = 'Neznámý stav'
    $processState = 'Neznámý stav'
    $networkModeState = 'Neznámý stav'
    $dirCacheState = 'Neznámý stav'
    $driveState = 'Neznámý stav'
    $profileState = 'Neověřeno'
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
                    } else {
                        $warnings.Add("Rclone uvedený ve VBS už neexistuje (pravděpodobně po aktualizaci). Spouštěč použije rclone.exe z PATH; cestu aktualizujte volbou $installChoice.")
                        'Neúplná konfigurace'
                    }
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
        $networkModeState = if (-not $process) { 'Proces neběží' } elseif ($process.CommandLine -match '(?:^|\s)--network-mode(?:\s|$)') { 'Používá se' } else { 'Chybí' }
        $dirCacheState = if (-not $process) { 'Proces neběží' } else { Get-DirCacheState $process.CommandLine }
    } catch { $warnings.Add('Proces NASu nelze ověřit. ' + $_.Exception.Message) }

    try {
        $exe = Get-RcloneExe
        if ($exe) { $profileState = if (Get-NasRemote $exe) { 'Nastaveno' } else { 'Nenastaveno' } }
        else { $profileState = 'Rclone nenalezeno' }
    } catch { $profileState = 'Nelze ověřit'; $warnings.Add('Profil Rclone nelze ověřit. ' + $_.Exception.Message) }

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
            $warnings.Add("Stav úlohy, procesu a jednotky $drive se neshoduje.")
        }
    } catch { $warnings.Add("Stav jednotky $drive nelze ověřit. " + $_.Exception.Message) }

    if (-not $MenuProfile) {
        Write-Host "`n=== Mount Manager ===`n" -ForegroundColor Cyan
        Show-NasDependencies
    }
    if ($SectionName) {
        $sectionColor = switch -Regex ($driveState) {
            '^Připojen$' { 'Green'; break }
            '^Obsazen' { 'Red'; break }
            '^Nepřipojen$' { 'Yellow'; break }
            default { 'Cyan' }
        }
        Write-Host "--- $SectionName ($drive $driveState) ---" -ForegroundColor $sectionColor
    }
    Write-MenuStatus ("{0} profil:" -f $(if ($profileName -eq 'sftp') { 'SFTP' } else { 'WebDAV' })) $profileState
    Write-MenuStatus 'Automatické spuštění:' $autoStart
    Write-MenuStatus 'Naplánovaná úloha:' $taskState
    Write-MenuStatus 'Proces Rclone:' $processState
    Write-MenuStatus '--network-mode:' $networkModeState
    Write-MenuStatus '--dir-cache-time:' $dirCacheState
    foreach ($warning in $warnings) { Write-Warning $warning }
}

function Show-Logo {
    $pixels = @(
        '####++++.####++.###.++.####++.####++......####++++.##++++.####++.##++++.###+++.###+++.##++++'
        '....+.++.###.++.###.++.....++..##+............+.++.....++.....++.....++.##+....##+.++.....++'
        '###.+.++.###.++.##+.++.###.++..##+........###.+.++.##+.++.###.++.##+.++.##+.++.##++...##+.++'
        '##+.+.++.##+.++.##+.++.##+.++..#++........##+.+.++.###+++.##+.++.###+++.##+..+.#++..+.#++++.'
        '#++.+.++.#+++++.#+++++.#++.++..#++........#++.+.++.#++.++.#++.++.#++.++.##++++.#+++++.#++.++'
        '............................................................................................'
    )
    $colors = @{ '#' = 'Red'; '+' = 'DarkRed' }
    $upper = [string][char]0x2580   # upper half block
    $lower = [string][char]0x2584   # lower half block
    $full  = [string][char]0x2588   # full block

    # Two pixel rows make one text row.
    for ($y = 0; $y -lt $pixels.Count; $y += 2) {
        for ($x = 0; $x -lt $pixels[$y].Length; $x++) {
            $top    = $colors[[string]$pixels[$y][$x]]
            $bottom = $colors[[string]$pixels[$y + 1][$x]]

            if (-not $top -and -not $bottom) { Write-Host ' ' -NoNewline }
            elseif (-not $bottom)            { Write-Host $upper -NoNewline -ForegroundColor $top }
            elseif (-not $top)               { Write-Host $lower -NoNewline -ForegroundColor $bottom }
            elseif ($top -eq $bottom)        { Write-Host $full -NoNewline -ForegroundColor $top }
            else { Write-Host $upper -NoNewline -ForegroundColor $top -BackgroundColor $bottom }
        }
        Write-Host ''
    }
}

function Show-NasMenu {
    $commands = @{
        '1' = 'install-sftp'
        '2' = 'start-sftp'
        '3' = 'stop-sftp'
        '4' = 'restart-sftp'
        '5' = 'install'
        '6' = 'start'
        '7' = 'stop'
        '8' = 'restart'
        '9' = 'status'
        '10' = 'configure'
        '11' = 'uninstall-all'
    }
    while ($true) {
        Write-Host
        Show-Logo
        Write-Host
        Set-MountProfile 'sftp'
        Show-NasDependencies
        Write-Host
        Show-MenuStatus -MenuProfile -SectionName 'SFTP'
        Write-Host
        Write-Host '1 - Instalovat / aktualizovat SFTP' -ForegroundColor Green
        Write-Host '2 - Spustit SFTP' -ForegroundColor Green
        Write-Host '3 - Zastavit SFTP' -ForegroundColor Yellow
        Write-Host '4 - Restartovat SFTP' -ForegroundColor Yellow
        Write-Host
        Set-MountProfile 'webdav'; Show-MenuStatus -MenuProfile -SectionName 'WebDAV'
        Write-Host
        Write-Host '5 - Instalovat / aktualizovat WebDAV' -ForegroundColor Green
        Write-Host '6 - Spustit WebDAV' -ForegroundColor Green
        Write-Host '7 - Zastavit WebDAV' -ForegroundColor Yellow
        Write-Host '8 - Restartovat WebDAV' -ForegroundColor Yellow
        Write-Host
        Write-Host '9  - Podrobný stav a diagnostika' -ForegroundColor Cyan
        Write-Host '10 - Nastavit přihlašovací údaje WebDAV' -ForegroundColor Cyan
        Write-Host '11 - Kompletní odinstalace' -ForegroundColor Red
        Write-Host '0 - Ukončit'
        Write-Host
        $choice = Read-Host 'Vyberte akci'
        if ($null -eq $choice -or $choice.Trim() -eq '0') { return }
        $command = $commands[$choice.Trim()]
        if (-not $command) {
            Write-Warning 'Neplatná volba. Zadejte číslo 0 až 11.'
            continue
        }
        if ($choice.Trim() -eq '9') {
            foreach ($mountProfile in 'sftp','webdav') {
                Set-MountProfile $mountProfile
                Write-Host "`n--- $($mountProfile.ToUpperInvariant()) ($drive) ---" -ForegroundColor Cyan
                try { Show-Status } catch { Write-Warning $_.Exception.Message }
            }
            Write-Host
            $null = Read-Host 'Stiskněte Enter pro návrat do menu'
            continue
        }
        if ($command -eq 'uninstall-all') {
            Write-Warning 'Odstraní obě naplánované úlohy a vlastní spouštěče. Rclone, přihlašovací údaje, logy a cache zůstanou zachovány.'
            if ((Read-Host 'Pokračovat? [Y/N]') -ine 'y') { continue }
            try {
                Invoke-NasAction 'uninstall-all' -Interactive -UninstallConfirmed
                Write-Host 'Obě automatizace byly odstraněny.'
            } catch { Write-Warning ('Odinstalace byla zastavena. ' + $_.Exception.Message) }
            $null = Read-Host 'Stiskněte Enter pro návrat do menu'
            continue
        }
        if ($command -in @('stop', 'restart', 'stop-sftp', 'restart-sftp')) {
            if ($command -match '-sftp$') { Set-MountProfile 'sftp' } else { Set-MountProfile 'webdav' }
            try {
                $task = Get-NasTask
                $launcher = Get-Launcher
                Assert-TaskOwnership $task $launcher
                if ($command -like 'restart*' -and -not $task) { throw 'Nejprve nainstalujte příslušné připojení.' }
                $null = Get-StoppableMount $launcher
            } catch {
                Write-Warning ('Akce nyní není dostupná. ' + $_.Exception.Message)
                $null = Read-Host 'Stiskněte Enter pro návrat do menu'
                continue
            }
            Write-Warning "Zavřete soubory na $drive a počkejte na dokončení zápisů a uploadů."
            $question = switch ($command) {
                { $_ -like 'stop*' } { "Odpojit NAS na ${drive}? [Y/N]" }
                default { "Odpojit a znovu připojit NAS na ${drive}? [Y/N]" }
            }
            $reply = "$(Read-Host $question)"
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
        $actionDrive = if ($Action -like '*-sftp') { 'M:' } else { 'N:' }
        if ($Action -match '^(stop|restart)(-sftp)?$' -or ($Action -match '^uninstall(-sftp)?$' -and $ConfirmUninstall)) {
            Write-Warning "Zavřete soubory na $actionDrive a počkejte na dokončení zápisů a uploadů."
        }
        if ($Action -match '^(stop|restart)(-sftp)?$' -and -not $ConfirmStop) {
            # Read-Host fails without a console, which safely aborts the risky action.
            $reply = "$(Read-Host "Odpojit NAS na ${actionDrive}? [Y/N]")"
            if ($reply.Trim() -ine 'y') { throw 'Akce zrušena.' }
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
