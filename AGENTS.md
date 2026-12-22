# AGENTS.md - Mount Manager

## Projekt

- Implementace a opravy jsou výhradně v `mount manager.ps1`; referenční dokumentace je v `README.md`.
- Cíl: správa Rclone mountu WebDAV jako jednotky `N:` v Windows 11 bez viditelného terminálu.
- Neměnit serverovou konfiguraci. Jednotku `Z:` (`\\ubuntuserver\storage`) a data NASu zachovat.

## Pevná konfigurace

- Remote `nas-webdav:` (WebDAV HTTPS), svazek `NAS-WEBDAV`, jednotka `N:`.
- VBS: `$env:USERPROFILE\rclone-mount.vbs`.
- Log: `$env:USERPROFILE\rclone-nas.log`, UTF-8, úroveň INFO.
- Úloha: `Rclone NAS` v kořenové složce Plánovače, interaktivní relace aktuálního uživatele, bez zvýšení oprávnění.
- Spouštěč úlohy pouze: `wscript.exe "<cesta k rclone-mount.vbs>"`.
- Rclone spouštět přes VBS: `shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)`.
- WebDAV mount parametry zahrnují `--network-mode`: `mount nas-webdav: N: --network-mode --dir-cache-time 10s --no-console --vfs-cache-mode full --vfs-cache-max-size 5G --vfs-cache-max-age 24h --volname NAS-WEBDAV --file-perms 0777 --dir-perms 0777 --log-file "<log>" --log-level INFO`.
- Samostatný SFTP mount používá `mount nas-sftp:/srv/storage M: --network-mode --dir-cache-time 10s --no-console --vfs-cache-mode full --file-perms 0777 --dir-perms 0777 --volname NAS-SFTP --log-file "<sftp log>" --log-level INFO`; jeho log a cache jsou oddělené. `disable_hashcheck = true` zůstává v profilu Rclone.
- `--network-mode` musí být přítomen právě jednou v každém nově generovaném mount příkazu, včetně VBS pro ruční, restartované i automatické spuštění.
- `--dir-cache-time 10s` (hodnota definovaná ve skriptu na jednom místě) musí být přítomen právě jednou v obou generovaných mount příkazech. VBS a proces bez něj jsou vlastní zastaralá konfigurace, ne cizí; instalace parametr doplní do VBS, ale běžící mount kvůli němu sama nerestartuje. Nepřidávat `--poll-interval` (WebDAV ani SFTP polling nepodporují).

## Instalace

- Před implementací přečíst `README.md`.
- Ověřit Rclone, WinFsp, Windows Script Host, profil `nas-webdav:` a WebDAV přístup.
- Chybějící Rclone a WinFsp instalovat přes WinGet pouze po potvrzení.
- Cestu k Rclone získat dynamicky přes `Get-Command rclone.exe`; nepředpokládat konkrétní verzi ani cestu.
- Existující úlohu a VBS rozpoznat bezpečně. Cizí nebo nejednoznačnou konfiguraci nepřepisovat.
- Úlohu vytvářet nebo upravovat nativními cmdlety ScheduledTasks:
  `ExecutionTimeLimit PT0S`, `MultipleInstances IgnoreNew`, baterie povoleny,
  `StartWhenAvailable True`, `RunOnlyIfNetworkAvailable False`,
  restart po 1 minutě, `RestartCount 255`.
- Uložená nastavení ověřit. Při selhání zachovat nebo obnovit původní konfiguraci.

## Menu a příkazy

- Bez argumentu otevřít české textové menu a po každé akci obnovit stav.
- Neplatný vstup nemá ukončit program; volba `0` nesmí odpojit N:.
- `install`, `uninstall -ConfirmUninstall`, `start`, `stop`, `status`, `restart`, `help`.
- Příkazy mají společné implementační funkce; bez argumentu Action nesmí příkaz otevřít menu.
- Úspěch: kód 0. Chyba: nenulový kód.

## Start, zastavení, restart

- `start`: neduplikovat běžící správný mount. Cizí obsazení N: odmítnout.
- `stop/restart/uninstall`: upozornit na zápisy a uploady; potvrdit rizikovou akci.
- Identifikovat Rclone podle PID a příkazové řádky `nas-webdav:` + `N:`, nikdy po názvu procesu.
- Používat Rclone RC pro frontu VFS a `core/quit`; zastavení WScriptu není důkazem ukončení procesu.
- Po stopu ponechat úlohu zakázanou. Při neúspěchu obnovit původní stav úlohy.
- Restart pokračovat pouze po ověřeném ukončení a uvolnění N:. Násilné ukončení jen po výslovném souhlasu.

## Odinstalace

- Neúspěšné zastavení má zastavit destruktivní kroky.
- Odstranit pouze úlohu `Rclone NAS` a vlastní VBS.
- Zachovat Rclone, WinFsp, remote, log, cache, data NASu, Z: a `mount manager.ps1`.
- Opakovaná odinstalace musí být idempotentní.

## Stav a diagnóza

- Rozlišovat stav úlohy, běh Rclone, připojenou jednotku N: a automatické spuštění.
- Při nesouladu zobrazit varování. Číst log jako UTF-8.
- Nezobrazovat hesla ani obsah konfigurace remote.
- Zobrazit cesty k EXE a logu, PID, poslední kód úlohy a stav N:.

## Implementace a ověření

- Jednoduchý PowerShell 5.1, bez zbytečných závislostí. Funkce, explicitní parametry, výjimky a srozumitelné kódy.
- Komentáře anglicky, uživatelský text česky.
- Společný kód menu a přímých příkazů. Nevypínat ExecutionPolicy, UAC ani bezpečnostní funkce.
- Ověřit skutečné API i uložená nastavení; neuvádět neprovedené testy jako proběhlé.
- Minimálně ověřit menu, neplatný vstup, exit 0, start/stop/restart, kolizi N:, stav po aktualizaci a odinstalaci.
- Na nefunkčním Windows uvést zbývající testy jako neprovedené.

## Požadavky na přístup k NAS

NAS musí podporovat všechny níže uvedené způsoby připojení. Lokální přístup probíhá přes domácí LAN; vzdálený přístup musí být zabezpečený. SMB se nesmí vystavovat přímo do internetu — vzdálené SMB připojení z Windows musí probíhat přes WireGuard VPN.

| Klient / způsob připojení | Lokálně | Vzdáleně |
|---|---|---|
| Windows Explorer – SMB (Samba) | Ano, přes LAN | Ano, přes WireGuard VPN |
| Windows – WebDAV (Rclone + WinFsp, jednotka N:) | Ano, přes LAN/HTTPS | Ano, přes HTTPS |
| Solid Explorer – SFTP | Ano, přes LAN | Ano, přes WireGuard VPN |
| Solid Explorer – WebDAV | Ano, přes LAN/HTTPS | Ano, přes HTTPS |
| FileBrowser Quantum – webové rozhraní | Ano, přes lokální adresu NAS | Ano, přes `https://nas.rainfo.cz` |

### Povinné serverové služby

- **Samba (SMB):** nutná pro klasické síťové sdílení ve Windows Exploreru.
- **OpenSSH (SFTP):** nutný pro přístup aplikace Solid Explorer přes SFTP.
- **FileBrowser Quantum:** poskytuje webové rozhraní a WebDAV.
- **WireGuard:** zajišťuje zabezpečený vzdálený přístup k interním službám NAS.

Všechny služby musí pracovat se stejnými daty NAS (`/srv/storage`) a respektovat nastavená oprávnění. Zachovat stávající funkční způsoby připojení; odstranění nebo změna serverové služby nesmí způsobit výpadek některého z uvedených scénářů.

