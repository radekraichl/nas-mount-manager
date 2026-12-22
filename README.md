# Mount Manager

Správce připojí WebDAV přes HTTPS jako disk `N:` a SFTP jako disk `M:` pomocí dvou samostatných profilů a procesů Rclone. Oba mounty používají `--network-mode`, který zlepšuje kompatibilitu aplikací s virtuálními jednotkami WinFsp/Rclone, a `--dir-cache-time 10s`, aby se změny provedené jinou cestou (např. přes SMB na Z:) projevily do několika sekund. Nastavuje pouze klienta Windows. Místní mapování `Z:` (`\\ubuntuserver\storage` přes SMB) zůstává samostatné.

## Použité technologie

- **Windows PowerShell 5.1** – zobrazuje menu, spravuje připojení a kontroluje jeho stav.
- **WinGet** – po potvrzení nainstaluje chybějící Rclone a WinFsp.
- **WebDAV přes HTTPS** – umožňuje číst a zapisovat soubory na NASu přes šifrované spojení.
- **Rclone** – připojuje profil WebDAV `nas-webdav:` na `N:` a profil SFTP `nas-sftp:` na `M:`.
- **WinFsp** – poskytuje kompatibilní FUSE svazky Windows; některé aplikace používající specifické Win32 cesty nemusí z FUSE mountu spustit.
- **VFS cache Rclone** – dočasně ukládá čtená a zapisovaná data na místní disk.
- **Rclone Remote Control (RC)** – umožňuje správci před odpojením zkontrolovat stav zápisů a poté ukončit Rclone.
- **Plánovač úloh Windows** – spouští připojení při přihlášení uživatele a opakuje pokus při selhání.
- **Windows Script Host a VBScript** – spouštějí Rclone na pozadí bez viditelného okna terminálu.

## Požadavky

- Windows 11 a Windows PowerShell 5.1. Spouštějte v běžné interaktivní relaci stejného účtu jako Průzkumník.
- Windows Script Host a součást VBScript. Pro automatické doplnění Rclone a WinFsp potřebujete WinGet (App Installer) a internet.
- Windows OpenSSH Client (`ssh.exe`). WebDAV používá neinteraktivní klíč k `ubuntu@ubuntuserver.local`; SFTP používá aliasy `oracle` a `nas-remote` v `%USERPROFILE%\.ssh\config`. Privátní klíče zůstávají ve Windows.
- Existující HTTPS adresa WebDAV, uživatelské jméno a heslo. Profil `nas-webdav:` lze vytvořit z menu. Naplánovaná úloha musí mít přístup ke konfiguraci Rclone pod stejným účtem bez interaktivního odemykání. Před instalací musí být cílová jednotka `N:` (WebDAV) nebo `M:` (SFTP) volná.
- Instalace ověří dostupnost místního TCP portu na `127.0.0.1` a vybere první volný port z rozsahu `45859–45868`. Funkční port stávající instalace (včetně původního `55859`) zachová. Port a samostatné náhodné heslo pro místní řízení Rclone uloží do uživatelského VBS. Pokud Windows později port rezervuje, spusťte znovu instalaci příslušného připojení (volba 1 pro SFTP, 5 pro WebDAV).

## První instalace na novém počítači

Zkopírujte `mount manager.bat` a `mount manager.ps1` do stejné místní složky mimo disky N: a M:. Spusťte `mount manager.bat` jako běžný uživatel. Volba **1** nainstaluje SFTP na M:; volba **5** nainstaluje WebDAV na N:. Potvrďte instalaci chybějících balíčků zadáním `Y`. WinGet může zobrazit licenční podmínky a instalátor může požádat o oprávnění správce. Již dostupné programy správce nepřeinstaluje. Změny PATH načte pro aktuální proces.

Pokud instalátor požaduje restart nebo jednu instalaci zrušíte, po vyřešení problému zopakujte příslušnou volbu. Úspěšně nainstalované programy zůstanou zachované. Bez WinGet lze ručně nainstalovat [Rclone](https://rclone.org/downloads/) do adresáře v PATH a [WinFsp](https://winfsp.dev/rel/). Potom správce znovu otevřete.

Přímé příkazy `install` a `install-sftp` při chybějících programech skončí s chybou bez interakce. SFTP instalace ověří SSH připojení a dostupnost `/srv/storage`; WebDAV instalace ověří HTTPS přístup.

## Použití

Dvojklikem na `mount manager.bat` nebo příkazem `& '.\mount manager.ps1'` bez argumentů otevřete české menu. Zobrazuje samostatný stav SFTP a WebDAV včetně automatického spuštění, naplánované úlohy, procesu Rclone, parametrů `--network-mode` a `--dir-cache-time` a disku. Po akci se menu vrátí a znovu načte stav. Volba `0` zavře správce. Zastavení, restart a odebrání připojení vyžadují potvrzení.

Volba **10 – Nastavit přihlašovací údaje WebDAV** otevře průvodce Rclone. Při prvním nastavení použijte HTTPS adresu a typ služby WebDAV serveru. Při změně údajů ponechte adresu a typ služby, pokud se nezměnily. U položky `pass` zvolte `y` a nové heslo dvakrát zadejte. Rclone heslo nezobrazuje a uloží je do konfigurace aktuálního účtu. Instalace SFTP WebDAV profil ani jeho přihlašovací údaje nemění.

### Menu a přímé příkazy

Příkazy spouštějte jednotlivě ze složky správce. Místo `& '.\mount manager.ps1'` lze použít `& '.\mount manager.bat'`. Dávkový soubor spustí Windows PowerShell bez profilu s `-ExecutionPolicy Bypass` pro daný proces a předá argumenty i návratový kód. Bez argumentů otevře menu v novém okně Windows Terminalu o velikosti 110 × 46 znaků u horního okraje obrazovky, aby se vešlo celé i s logem; bez Windows Terminalu zvětší aktuální okno konzole. Systémové nastavení nemění.

| Volba | Příkaz | Výsledek |
| --- | --- | --- |
| 1 | `install-sftp` | Nainstaluje/aktualizuje SFTP na M: a zapne jeho automatické spuštění. |
| 2–4 | `start-sftp`, `stop-sftp`, `restart-sftp` | Ovládají pouze SFTP na M:. |
| 5 | `install` | Nainstaluje/aktualizuje WebDAV na N: a zapne jeho automatické spuštění. |
| 6–8 | `start`, `stop`, `restart` | Ovládají pouze WebDAV na N:. |
| 9 | `status` | V menu vypíše diagnostiku obou připojení. |
| 10 | `configure` | Nastaví přihlašovací údaje WebDAV. |
| 11 | Pouze menu | Po potvrzení zastaví oba mounty a odstraní jejich úlohy a vlastní VBS. Konfiguraci, logy a cache zachová. |
| 0 | Pouze menu | Zavře správce a ponechá připojení v aktuálním stavu. |
| — | `help` | Vypíše nápovědu. |

Přímé příkazy neotevírají menu. `install` a `install-sftp` bez dostupných programů nebo funkčního připojení skončí chybou. `uninstall` a `uninstall-sftp` vyžadují `-ConfirmUninstall`. Kód `0` znamená úspěch příkazu, nenulový kód chybu. `status` a `status-sftp` vypisují diagnostiku příslušného mountu.

### Aktualizace připojení

Správce ve VBS i u běžícího procesu ověřuje `--network-mode --file-perms 0777 --dir-perms 0777`. Při instalaci aktualizuje existující VBS bez změny konfigurace druhého připojení; pokud běžící mount parametr `--network-mode` ještě nemá, bezpečně jej restartuje. VBS nebo běžící proces bez `--dir-cache-time 10s` správce rozpozná jako vlastní zastaralou konfiguraci: instalace parametr doplní do VBS, ale běžící mount kvůli němu nerestartuje a vypíše, že se změna projeví po restartu (`restart` nebo `restart-sftp`). Cestu k logu přijme bez uvozovek pouze tehdy, když neobsahuje mezery ani jiné bílé znaky.

Po aktualizaci správce nebo Rclone spusťte příslušnou instalaci: volbu **1** pro SFTP nebo **5** pro WebDAV. Správce znovu zjistí cestu k `rclone.exe` v PATH a obnoví vlastní VBS a úlohu. Funkční připojení ponechá běžet a změny argumentů se projeví po restartu daného mountu. Jedinou výjimkou je chybějící `--network-mode`, kvůli kterému instalace mount bezpečně restartuje sama. Opakovaná instalace parametry nezdvojí.

- Běžící WebDAV lze po dokončení zápisů bezpečně restartovat volbou **8** nebo příkazem `restart`; SFTP volbou **4** nebo příkazem `restart-sftp`.
- Původní ruční mount bez místního RC řízení nelze bezpečně zastavit; dokončete zápisy, odhlaste se z Windows a znovu přihlaste.

### Bezpečné odpojení

**Před zastavením, restartem a odinstalací zavřete soubory na N: i M: a počkejte na dokončení uploadů.** Fronta VFS nezahrnuje zápisy, které ještě drží otevřené aplikace. Přímé příkazy `stop`, `stop-sftp`, `restart` a `restart-sftp` se zeptají na potvrzení; v neinteraktivním skriptu je potvrďte přepínačem `-ConfirmStop`, jinak akce skončí kódem 1 bez odpojení.

Správce zakáže pouze úlohu odpovídajícího mountu, ověří jeho PID přes [místní rozhraní Rclone](https://rclone.org/rc/) (`core/pid`), zkontroluje příslušnou VFS frontu a požádá o ukončení přes `core/quit`. Poté ověří zánik procesu a uvolnění N: nebo M:. Samotné zastavení WScriptu nestačí. Při neúspěchu se obnoví původní stav úlohy a restart nepokračuje. Procesy se násilně neukončují.

### Odinstalace připojení

Přímé příkazy `uninstall -ConfirmUninstall` a `uninstall-sftp -ConfirmUninstall` odstraní příslušnou úlohu a vlastní VBS po bezpečném zastavení. Volba 11 v menu nejprve zastaví všechna nainstalovaná připojení (nenainstalované přeskočí, takže jejich písmeno jednotky může používat jiné zařízení) a teprve potom odstraní obě úlohy a oba vlastní VBS. Pokud se některé zastavení nepodaří, nic se neodstraní a připojení, která už byla zastavena, se znovu spustí. Opakovaná odinstalace nic nemění. Odstraňuje se jen VBS s místním řízením Rclone; starší VBS bez něj zůstane na disku. Profily Rclone, přihlašovací údaje, logy, VFS cache, Rclone, WinFsp, data a SMB jednotka Z: zůstanou zachované.

## Soubory a nastavení

| Soubor | Účel |
| --- | --- |
| `mount manager.bat` a `mount manager.ps1` | Spouštěč a správce připojení |
| `$env:USERPROFILE\rclone-mount.vbs` | Generovaný spouštěč s absolutní cestou k EXE a údaji pro místní řízení. **Nesdílejte jeho obsah.** |
| `$env:USERPROFILE\rclone-nas.log` | Provozní log Rclone v UTF-8 |
| `$env:USERPROFILE\rclone-sftp-mount.vbs` | Vlastní generovaný spouštěč SFTP s odděleným RC přístupem |
| `$env:USERPROFILE\rclone-sftp.log` | Oddělený provozní log SFTP v UTF-8 |
| `$env:APPDATA\rclone\rclone.conf` | Výchozí konfigurace Rclone včetně profilů `nas-webdav` a `nas-sftp` |
| `$env:LOCALAPPDATA\rclone` | Výchozí umístění cache, zejména `vfs\nas-webdav`, `vfsMeta\nas-webdav`, `vfs\nas-sftp` a `vfsMeta\nas-sftp` |

### Spuštění bez terminálového okna

Každá úloha spouští pouze `wscript.exe` s cestou k vlastnímu VBS v uvozovkách. VBS nastaví místní řízení procesu, log nad 10 MB přesune do `.old`, a pokud `rclone.exe` z VBS po aktualizaci Rclone chybí, použije `rclone.exe` z PATH. Pro WebDAV navíc skrytě (přes `cmd.exe` se skrytým oknem) a neinteraktivně zjistí kapacitu přes `ssh.exe`. Když SSH není dostupné (například mimo LAN), zapíše do logu `NOTICE` a připojí WebDAV přes HTTPS bez `--vfs-disk-space-total-size`. Oba generované příkazy obsahují právě jedno `--network-mode` a právě jedno `--dir-cache-time 10s`. Rclone spustí přes `shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)`. Hodnota `0` skryje okno, `True` počká na dokončení. `WScript.Quit` předá návratový kód Plánovači.

Příklad argumentů po rozbalení cest pro účet `radek`. Správce dosadí skutečný profil uživatele a ve VBS zdvojí vnitřní uvozovky.

```text
mount nas-webdav: N: --network-mode --dir-cache-time 10s --no-console --vfs-cache-mode full --vfs-cache-max-size 5G --vfs-cache-max-age 24h --volname NAS-WEBDAV --file-perms 0777 --dir-perms 0777 --log-file "C:\Users\radek\rclone-nas.log" --log-level INFO --vfs-disk-space-total-size <bajty_z_ssh>B
```

Příkaz SFTP používá `mount nas-sftp:/srv/storage M: --network-mode --dir-cache-time 10s --no-console --vfs-cache-mode full --file-perms 0777 --dir-perms 0777 --volname NAS-SFTP` a vlastní cestu k logu.

Při každém skutečném spuštění WebDAV mountu se nejprve provede tento příkaz:

```text
ssh -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 ubuntu@ubuntuserver.local "timeout 10 df -B1 --output=size /srv/storage | tail -n 1"
```

Pro zjištění kapacity je potřeba OpenSSH Client, funkční klíč pro účet `ubuntu` a důvěryhodný host key v běžném `known_hosts`. Ověřování host key zůstává zapnuté. Navázání spojení je omezeno na 8 sekund a dotaz na serveru na 10 sekund. VBS ověří návratový kód a přijme jen kladné celé číslo o nejvýše 18 číslicích. Při chybě zapíše do `rclone-nas.log` záznam `NOTICE` a Rclone spustí bez údaje o kapacitě.

`--vfs-disk-space-total-size` dostává aktuální velikost v bajtech ze souborového systému, na kterém leží `/srv/storage`; nejde o kvótu NAS. Za číselnou hodnotu se připojí `B`, protože Rclone jinak interpretuje holé celé číslo jako KiB. Parametr `--vfs-used-is-size` se nepoužívá: ten by obsazení přepočítal pouze ze souborů dostupných přes WebDAV a rozdělil by údaj o volném místu od celého oddílu. Rclone nyní ponechá kapacitu z WebDAV `quota-used-bytes` / `quota-available-bytes`; aby N: odpovídal Z:, server musí tyto vlastnosti poskytovat pro celý souborový systém `/srv/storage`, nikoli jen kvótu WebDAV adresáře.

| [Parametry Rclone](https://rclone.org/commands/rclone_mount/) | Význam |
| --- | --- |
| `--network-mode` | Kompatibilita některých aplikací se síťovými/virtuálními jednotkami WinFsp; používá jej WebDAV i SFTP |
| `--dir-cache-time 10s` | Doba, po kterou Rclone považuje výpis adresáře za platný. WebDAV ani SFTP nepodporují oznamování změn (polling), proto krátká hodnota zajistí, že soubory vytvořené jinou cestou (např. přes SMB na Z:) se na N: a M: objeví zhruba do 10 sekund místo výchozích 5 minut. Používá jej WebDAV i SFTP. |
| `mount nas-webdav: N: --network-mode --no-console` | Připojení WebDAV profilu na N: s požadavkem na běh bez konzole |
| `--vfs-cache-mode full` | Místní cache pro čtení i zápis |
| `--vfs-cache-max-size 5G --vfs-cache-max-age 24h` | Cílová velikost cache a stáří nepoužívaných položek. Velikost může být dočasně překročena. |
| `--volname NAS-WEBDAV` | Název WebDAV svazku v Průzkumníku |
| `--file-perms 0777 --dir-perms 0777` | Režim souborů a složek na připojeném disku. Oprávnění na serveru WebDAV se nemění. |
| `--log-file … --log-level INFO` | Zápis do uživatelského logu na úrovni INFO |
| `--vfs-disk-space-total-size <bajty>B` | Celková kapacita oddílu z SSH `df`; `B` vynutí bajty a obsazené i volné místo zůstává z hodnot WebDAV |

### Plánovač úloh

| Nastavení | Hodnota |
| --- | --- |
| Spouštěč a účet | Při přihlášení aktuálního uživatele, `Interactive`, `Limited` |
| Úloha WebDAV | `\Rclone NAS`, VBS `rclone-mount.vbs`, log `rclone-nas.log`, disk N: |
| Úloha SFTP | `\Rclone NAS SFTP`, VBS `rclone-sftp-mount.vbs`, log `rclone-sftp.log`, disk M: |
| `ExecutionTimeLimit` / `MultipleInstances` | `PT0S` (bez limitu) / `IgnoreNew` |
| `DisallowStartIfOnBatteries` / `StopIfGoingOnBatteries` | `False` / `False` |
| `StartWhenAvailable` / `RunOnlyIfNetworkAvailable` | `True` / `False` |
| [RestartCount](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskschedulerschema-count-restarttype-element) / [RestartInterval](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskschedulerschema-interval-restarttype-element) | Až 255 pokusů po jedné minutě (`PT1M`) při selhání |

Po zápisu správce načte úlohu znovu a ověří uložená nastavení.

## Diagnostika a ověření

`status` vypisuje pro zvolené připojení stav úlohy a poslední návratový kód, odpovídající PID, stav jednotky, cesty k EXE a logu, chyby v logu a zda příkaz běžícího Rclone obsahuje `--network-mode` a `--dir-cache-time 10s`. Hlavní menu zobrazuje tyto údaje samostatně pro WebDAV i SFTP. Stav úlohy `Running` může předcházet připojení svazku. Obsah logu si lze prohlédnout místně.

```powershell
Get-Content -LiteralPath "$env:USERPROFILE\rclone-nas.log" -Encoding UTF8 -Tail 30
```

Při funkčním připojení očekávejte odpovídající PID, stav `--network-mode: Používá se`, `--dir-cache-time: Používá se (10s)` a dostupný disk N: nebo M:. Windows může pro jednotku v `--network-mode` vykazovat typ `Network` a prázdný štítek, i když příkaz Rclone zachovává odpovídající `--volname`. Pokud diagnostika u `--network-mode` ukáže `Chybí`, spusťte instalaci/aktualizaci odpovídajícího připojení; správce nejprve bezpečně zastaví starý mount a poté použije nový VBS. Pokud `Chybí` ukáže u `--dir-cache-time`, instalace jen aktualizuje VBS a mount je potřeba restartovat ručně (`restart` nebo `restart-sftp`). Stav `Jiná hodnota` znamená proces s jinou hodnotou parametru, který správce nepovažuje za vlastní. Stav instalace může být také neúplný nebo neznámý, pokud nelze ověřit úlohu či VBS. Pro spuštění a jednotlivé fáze zastavení používá správce limit 45 sekund.

Doplňkové kontroly v PowerShellu pod stejným účtem jako Průzkumník:

```powershell
(Get-Command rclone.exe).Source
Get-ScheduledTask -TaskPath '\' -TaskName 'Rclone NAS' | Select-Object TaskName, State
(Get-ScheduledTask -TaskPath '\' -TaskName 'Rclone NAS').Settings | Format-List *
Get-ScheduledTaskInfo -TaskPath '\' -TaskName 'Rclone NAS'
Get-ScheduledTaskInfo -TaskPath '\' -TaskName 'Rclone NAS SFTP'
Test-Path -LiteralPath 'N:\'
Test-Path -LiteralPath 'M:\'
```

Při nesouladu kapacity jednotky `N:` a `Z:` ověřte nejprve obě hodnoty přes
WMI. Pro příklad 15. 12. 2026 měl po bezpečném restartu mount NAS i SMB svazek
celkem 219,56 GB, volných 172,68 GB a obsazených 46,88 GB:

```powershell
Get-CimInstance Win32_LogicalDisk |
    Where-Object DeviceID -In 'N:','Z:' |
    Select-Object DeviceID,Size,FreeSpace,VolumeName,ProviderName
```

Zastaralou hodnotu `Statfs` lze odstranit pouze bezpečným restartem procesu
Rclone; zastavení WScriptu samo o sobě nestačí. Použijte proto volbu
**8 – Restartovat WebDAV** nebo příkaz `& '.\mount manager.ps1' restart` po zavření souborů na N: a
dokončení uploadů. Kapacitu porovnávejte znovu až po obnovení Rclone a dotazu
WebDAV, nikoli podle výsledku ze momentu před restartem.

### Časté potíže

| Projev | Co zkontrolovat |
| --- | --- |
| `mountpoint path already exists: N:` | N: už může používat jiná jednotka. Ověřte vlastníka připojení. Správce cizí mapování nepřevezme. |
| Nerozpoznaná úloha nebo VBS | Prověřte původ souboru a akci úlohy. Správce cizí konfiguraci odmítne přepsat. |
| `80070002` při spuštění VBS | Ověřte cestu k EXE a spusťte instalaci odpovídajícího připojení (SFTP volba 1, WebDAV volba 5). Do argumentů úlohy patří jen uvozená cesta k VBS. |
| Jednotka N: hlásí nesprávnou kapacitu | V logu vyhledejte `SSH capacity query failed`. Připojení proběhlo bez údaje o kapacitě; ověřte `ssh.exe`, DNS a síť, klíč i host key v `known_hosts` pod stejným účtem Windows. Interaktivní autentizace se nepoužívá. |
| `0xC000013A` | Proces byl přerušen. Zkontrolujte historii úlohy a log ve stejném čase. Kód sám neurčuje příčinu. |
| `ERROR_UNRECOGNIZED_VOLUME` (1005) při spuštění EXE z N: nebo M: | Některé aplikace narazí na WinFsp-FUSE při zjišťování úplné cesty souboru. Spusťte aplikaci a potřebné vstupní soubory z místního disku C:. |
| Soubor vytvořený přes Z: není hned vidět na N: nebo M: | WebDAV ani SFTP neoznamují změny, Rclone proto drží výpis adresáře v cache. Počkejte 10 sekund a v Průzkumníku stiskněte F5. Příkazem `status` (resp. `status-sftp`) ověřte, že parametr `--dir-cache-time` hlásí `Používá se (10s)`. Pokud hlásí `Chybí`, spusťte `install` (resp. `install-sftp`) a po dokončení zápisů `restart` (resp. `restart-sftp`). |
| `poll-interval is not supported` | Daný WebDAV nepodporuje tento způsob sledování změn. Ověřte dostupnost N: samostatně. |
| HTTP 401 nebo 403 | Volbou 10 ověřte přihlašovací údaje WebDAV a oprávnění účtu na serveru. |
| Chyba HTTPS nebo časový limit | Zkontrolujte adresu, certifikát a síť. Opakujte instalaci WebDAV volbou 5. |

### Rozsah ověření

Ve Windows PowerShellu 5.1 byla ověřena syntaxe, menu, neplatná volba, ukončení volbou 0, generování obou VBS, konfigurace SFTP a SSH přístup k `/srv/storage`. SFTP i WebDAV byly nainstalovány, současně připojeny a bezpečně restartovány. Ověřený štítek jednotek je `NAS-SFTP` pro M: a dříve `NAS` pro N:; nové WebDAV mounty používají `NAS-WEBDAV`. Jednotka Z: ani serverová konfigurace nebyly změněny.

Pro `--dir-cache-time 10s` byly v izolovaném prostředí s náhradními funkcemi (bez zásahu do živých mountů) ověřeny:
- generování obou VBS a jejich opakovaná instalace bez zdvojení parametru;
- rozpoznání starého VBS a procesu bez parametru jako vlastních;
- odmítnutí VBS a procesů s cizím argumentem nebo jinou hodnotou;
- vypsání upozornění bez automatického restartu;
- průběh volby 11 včetně přeskočení nenainstalovaného připojení a obnovení po neúspěšném zastavení.

Po přeinstalaci obou připojení stav v menu ukázal u obou běžících mountů `Používá se (10s)`. Zatím nebylo prakticky ověřeno, že se soubor vytvořený přes Z: objeví na N: a M: do 10 sekund.

## Spouštění aplikací z mountu Rclone

Některé aplikace mohou při práci se standardní FUSE jednotkou WinFsp narazit na nekompatibilitu. Rclone proto pro oba mounty trvale používá `--network-mode`. Praktické ověření potvrdilo spuštění UNetbootinu z N: i M: a běžné kopírování, přejmenování a mazání souborů.

Parametr zachovává stávající oprávnění a VFS cache. Je součástí VBS, takže se používá při ručním spuštění, restartu i automatickém přihlášení Windows; naplánované úlohy nadále spouštějí pouze odpovídající VBS.

## Konfigurace SFTP
SFTP očekává Windows OpenSSH a existující `%USERPROFILE%\.ssh\config` s aliasy `oracle` a `nas-remote`. Klíče zůstávají ve Windows. Při instalaci správce ověří konfiguraci profilu `nas-sftp`, SSH připojení a adresář `/srv/storage`. Chybějící profil vytvoří pouze tehdy, když oba aliasy SSH existují; soubor SSH konfigurace se nikdy nemění. Profil musí používat host `nas-remote`, uživatele `ubuntu`, port `22`, `shell_type = unix`, `ssh = ssh nas-remote` a `disable_hashcheck = true`.

SFTP mount používá `/srv/storage`, svazek `NAS-SFTP`, VFS cache `full` a oprávnění `0777`; log a cache jsou oddělené od WebDAV. Příkazy jsou `install-sftp`, `start-sftp`, `stop-sftp`, `restart-sftp` a `status-sftp`. Volba 9 v menu vypíše diagnostiku obou připojení. Volba 11 odstraní po potvrzení obě vlastní úlohy a VBS, ale zachová Rclone, oba profily, logy a cache.
