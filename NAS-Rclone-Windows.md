# Vzdálený NAS ve Windows 11 – Rclone a WinFsp

Dokumentace funkční konfigurace ze dne 10. 12. 2026.

## Přehled

- Lokální NAS: `Z:` → `\\ubuntuserver\storage` (SMB/Samba).
- Vzdálený NAS: `N:` → Rclone remote `nas:` (WebDAV přes HTTPS).
- Rclone: 1.76.0, instalovaný přes WinGet.
- WinFsp zajišťuje připojení virtuální jednotky.
- Automatické spuštění: Plánovač úloh Windows, úloha `Rclone NAS`.
- Uživatelský účet: `DESKTOP-EPTEMMK\radek`.
- Spouštění bez viditelného terminálu: Windows Script Host (`wscript.exe`) a VBScript.

## 1. Spouštěcí skript

Soubor: `C:\Users\radek\rclone-mount.vbs`

Otevření souboru v PowerShellu:

```powershell
notepad "$env:USERPROFILE\rclone-mount.vbs"
```

Kompletní funkční obsah:

```vbscript
Set shell = CreateObject("WScript.Shell")

exe = "C:\Users\radek\AppData\Local\Microsoft\WinGet\Packages\Rclone.Rclone_Microsoft.Winget.Source_8wekyb3d8bbwe\rclone-v1.76.0-windows-amd64\rclone.exe"

args = "mount nas: N: --no-console --vfs-cache-mode full --vfs-cache-max-size 5G --vfs-cache-max-age 24h --volname NAS --log-file C:\Users\radek\rclone-nas.log --log-level INFO"

exitCode = shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)

WScript.Quit exitCode
```

`Chr(34)` přidává uvozovky kolem cesty k EXE. Hodnota `0` požaduje skryté okno, `True` zajistí čekání na ukončení procesu. `WScript.Quit` předává návratový kód Plánovači úloh.

## 2. Nastavení Plánovače úloh

Existující úloha `Rclone NAS` má spouštěč při přihlášení uživatele `radek`. Akce spouští `wscript.exe` s argumentem `C:\Users\radek\rclone-mount.vbs`.

Nastavení akce existující úlohy (příkazy vkládat jednotlivě):

```powershell
$action = New-ScheduledTaskAction -Execute "wscript.exe" -Argument "C:\Users\radek\rclone-mount.vbs"
Set-ScheduledTask -TaskName "Rclone NAS" -Action $action
```

Nastavení úlohy:

| Parametr | Hodnota |
|---|---|
| ExecutionTimeLimit | PT0S (bez limitu) |
| MultipleInstances | IgnoreNew |
| DisallowStartIfOnBatteries | False |
| StopIfGoingOnBatteries | False |
| RunOnlyIfNetworkAvailable | False |
| RestartCount | 999 (nastavováno během konfigurace) |
| RestartInterval | PT1M |
| StartWhenAvailable | True |

Nastavení restartu bylo provedeno následujícími příkazy; výsledné hodnoty nebyly v závěru znovu vypsány, proto je vhodné je ověřit:

```powershell
$task = Get-ScheduledTask -TaskName "Rclone NAS"
$task.Settings.RestartCount = 999
$task.Settings.RestartInterval = "PT1M"
$task.Settings.StartWhenAvailable = $true
Set-ScheduledTask -InputObject $task
```

Kontrola nastavení:

```powershell
(Get-ScheduledTask -TaskName "Rclone NAS").Settings | Format-List *
```

## 3. Parametry Rclone

| Parametr | Význam |
|---|---|
| `mount nas: N:` | Připojení remote nas: jako jednotky N: |
| `--no-console` | Požadavek na běh bez konzole; samostatně problém nevyřešil |
| `--vfs-cache-mode full` | Lokální cache pro čtení i zápis |
| `--vfs-cache-max-size 5G` | Cílový maximální objem cache (může být dočasně překročen) |
| `--vfs-cache-max-age 24h` | Stáří nepoužívaných položek cache |
| `--volname NAS` | Název jednotky |
| `--log-file` | Cesta k diagnostickému logu |
| `--log-level INFO` | Úroveň logování |

## 4. Správa a diagnostika

Spuštění:

```powershell
Start-ScheduledTask -TaskName "Rclone NAS"
```

Kontrola úlohy, procesu a jednotky:

```powershell
Get-ScheduledTask -TaskName "Rclone NAS"
Get-ScheduledTaskInfo -TaskName "Rclone NAS"
Get-Process rclone -ErrorAction SilentlyContinue
Test-Path N:\
```

Očekávaný stav: `Running`, běžící Rclone, `True` a jednotka N: v Průzkumníku bez terminálového okna.

Log: `C:\Users\radek\rclone-nas.log`

```powershell
Get-Content "$env:USERPROFILE\rclone-nas.log" -Encoding UTF8 -Tail 30
```

Před zastavením úlohy ukončit práci se soubory a počkat na dokončení zápisů i uploadů z VFS cache.

```powershell
Stop-ScheduledTask -TaskName "Rclone NAS"
Get-Process rclone -ErrorAction SilentlyContinue
```

Pokud Rclone zůstane běžet, ověřit jeho PID a příkazovou řádku. Násilné ukončení konkrétního procesu používat jen jako krajní řešení po dokončení zápisů.

```powershell
Get-CimInstance Win32_Process -Filter "Name='rclone.exe'" | Select-Object ProcessId, ParentProcessId, CommandLine | Format-List
```

### Známé problémy

- `0xC000013A`: proces byl přerušen; původní příčina výpadku nebyla jednoznačně určena.
- `mountpoint path already exists: N:`: jednotku již drží jiný proces nebo existující připojení.
- `poll-interval is not supported`: WebDAV nepodporuje polling změn tímto mechanismem.
- `80070002` ve VBScriptu: předchozí varianta s předáváním příkazu jako argumentu selhala; funkční varianta obsahuje cestu přímo ve skriptu.
- Přímé spouštění EXE, `--no-console` a PowerShell `-WindowStyle Hidden` samostatně nezabránily zobrazení terminálu. Funkční je až uvedený VBScript.

## 5. Aktualizace a omezení

Po aktualizaci Rclone přes WinGet se může změnit cesta k EXE. Zjistit novou cestu:

```powershell
(Get-Command rclone.exe).Source
```

Poté upravit proměnnou `exe` ve VBScriptu. Původní soubor `rclone-mount.ps1` již finální úloha nepoužívá.

Tento dokument popisuje klientskou konfiguraci Windows. Neobsahuje kompletní serverovou konfiguraci WebDAV, HTTPS ani přihlašovací údaje. Remote `nas:` a WinFsp již musí být nakonfigurovány. Funkčnost finální varianty byla potvrzena ručním spuštěním; automatické spuštění této poslední varianty po restartu Windows ještě nebylo samostatně potvrzeno.
