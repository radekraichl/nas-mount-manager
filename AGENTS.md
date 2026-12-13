# AGENTS.md — Windows NAS Mount Manager

## Cíl projektu

Vytvoř jednoduchý PowerShell skript `nas.ps1` pro instalaci, odinstalaci, spuštění a zastavení vzdáleného NASu ve Windows 11. Referenční dokumentace existující funkční konfigurace je `NAS-Rclone-Windows.md`. Před implementací ji přečti. Zachovej ověřený způsob připojení; nevytvářej novou serverovou konfiguraci.

## Rozhraní — interaktivní konzolové menu

Výchozí způsob použití je spuštění `.\nas.ps1` bez argumentů. Skript nejprve zjistí a vypíše skutečný stav instalace a připojení, potom nabídne očíslované menu. Použij běžnou textovou konzoli, nikoli GUI.

Příklad obrazovky (hodnoty jsou pouze ilustrativní):

```text
=== NAS Manager ===

Instalace:           Nainstalováno
Automatické spuštění: Zapnuto
Naplánovaná úloha:   Running
Rclone:              Běží
Disk N:              Připojen

1 - Instalovat / aktualizovat
2 - Odinstalovat
3 - Spustit
4 - Zastavit
5 - Restartovat
6 - Podrobný stav a diagnostika
0 - Ukončit

Vyberte akci:
```

- Stav zjišťuj při každém zobrazení menu, nikoli z uloženého příznaku. Rozlišuj nenainstalováno, nainstalováno, neúplná konfigurace a neznámý stav při chybě diagnostiky.
- Samostatně zobraz, zda je automatické spuštění povoleno, zda běží úloha a odpovídající proces a zda je N: skutečně připojen. Při nesouladu zobraz varování.
- Použij `Read-Host` a smyčku menu. Neplatný vstup nesmí skript ukončit. Po každé akci zobraz výsledek, umožni jeho přečtení a obnov stav i menu. Volba 0 ukončí pouze správce, nikoli připojení NASu.
- Nedostupné akce označ nebo odmítni s vysvětlením. Odinstalaci a rizikové operace potvrzuj.
- Uživatelské rozhraní bude česky. Menu je viditelné pouze při ručním spuštění správce; automatické připojení nadále běží bez okna a bez interakce.

Zachovej také volitelné přímé příkazy pro automatizaci:

```powershell
.\nas.ps1 install
.\nas.ps1 uninstall
.\nas.ps1 start
.\nas.ps1 stop
.\nas.ps1 status
.\nas.ps1 restart
.\nas.ps1 help
```

Použij volitelný parametr `Action` s validací. Bez argumentu otevři menu; s argumentem proveď příslušnou akci a skonči s odpovídajícím návratovým kódem. Sdílej stejné implementační funkce mezi menu a přímými příkazy. Přímé příkazy nesmí nečekaně otevřít menu; rizikové operace bez možnosti potvrzení bezpečně odmítni.

## Existující konfigurace

- Windows 11, PowerShell 5.1 (kompatibilita s PowerShell 7 vítána).
- Rclone remote: `nas:` (WebDAV přes HTTPS).
- Vzdálená jednotka: `N:`; název svazku: `NAS`.
- Lokální jednotka `Z:` (`\\ubuntuserver\storage`) nesmí být dotčena.
- Volba 1 nabídne po potvrzení instalaci pouze chybějících Rclone a WinFsp přes WinGet, obnoví PATH procesu a ověří výsledek. Bez WinGet nabídne ruční postup. Přímý příkaz `install` při chybě skončí bez interakce. V menu zobraz také stav obou programů a profilu WebDAV.
- Naplánovaná úloha: `Rclone NAS`, v kořenové složce Plánovače úloh.
- Spouštěcí soubor: `$env:USERPROFILE\rclone-mount.vbs`.
- Log: `$env:USERPROFILE\rclone-nas.log`, úroveň INFO.
- Úloha běží v interaktivní relaci aktuálního uživatele, při jeho přihlášení, bez zbytečného zvýšení oprávnění. Nepoužívej SYSTEM ani režim běhu bez přihlášeného uživatele.

## Zásadní požadavek: žádné terminálové okno

Přímé spuštění `rclone.exe`, samotný parametr `--no-console` a PowerShell `-WindowStyle Hidden` v tomto prostředí nevyřešily viditelné okno. Funkční řešení je `wscript.exe` a VBScript s `WScript.Shell.Run(command, 0, True)`. Zachovej tento mechanismus.

Generovaný VBScript musí odpovídat následující šabloně (zástupné hodnoty nahraď skutečnými cestami a správně escapuj VBScript řetězce):

```vbscript
Set shell = CreateObject("WScript.Shell")
exe = "<resolved absolute rclone.exe path>"
args = "<mount arguments with correctly quoted paths>"
exitCode = shell.Run(Chr(34) & exe & Chr(34) & " " & args, 0, True)
WScript.Quit exitCode
```

Parametry připojení:

```text
mount nas: N: --no-console --vfs-cache-mode full --vfs-cache-max-size 5G --vfs-cache-max-age 24h --volname NAS --log-file "<absolute log path>" --log-level INFO
```

Nevkládej celý příkaz Rclone jako argument naplánované úlohy: předchozí pokus selhal chybou 80070002 kvůli předávání uvozovek. Akce úlohy má spouštět pouze `wscript.exe` s řádně uvozenou cestou k VBS. Cestu k Rclone zjisti pomocí `Get-Command rclone.exe` a ověř, že soubor existuje. Nezakóduj konkrétní verzi WinGet ani jméno uživatele. Opakovaná instalace má umět obnovit cestu po aktualizaci Rclone.

## Install

- Ověř dostupnost Rclone, WinFsp, Windows Script Host a remote `nas:`. Při chybě vypiš srozumitelnou diagnostiku; profil nas: vytvoř nebo uprav jen po potvrzení přes průvodce Rclone ve volbě 1 nebo 7.
- Zkontroluj existující úlohu, VBS a obsazení N:. Pokud konfigurace nepatří tomuto projektu nebo není bezpečně rozpoznatelná, nepřepisuj ji bez potvrzení. Existující popsanou konfiguraci podporuj jako migraci.
- Vygeneruj VBS a vytvoř nebo aktualizuj naplánovanou úlohu. Použij nativní cmdlety ScheduledTasks.
- Spouštěč: přihlášení aktuálního uživatele. Nastavení: ExecutionTimeLimit PT0S, MultipleInstances IgnoreNew, povolit běh na baterii, StartWhenAvailable True, RunOnlyIfNetworkAvailable False.
- Nastav restart při selhání po jedné minutě; ověř podporovaný rozsah RestartCount (původně bylo požadováno 999, skutečná uložená hodnota nebyla potvrzena). Nepředstírej úspěch při odmítnutí hodnoty.
- Po instalaci spusť úlohu a s omezeným timeoutem ověř dostupnost N: a stav procesu. Pokud je konfigurace již funkční a beze změn, zbytečně ji nerestartuj.
- Při selhání zachovej nebo obnov původní konfiguraci, pokud je to bezpečné; vypiš skutečný stav.

## Start / Stop / Restart

- `start`: spusť existující úlohu; pokud již správné připojení běží, nic neduplikuj. Pokud N: patří jinému procesu nebo mapování, skonči s chybou. Počkej s timeoutem na připojení.
- `stop`: upozorni na nutnost dokončit zápisy a uploady VFS cache. Navrhni a ověř bezpečný způsob odpojení; nepovažuj zastavení WScriptu za důkaz ukončení Rclone. Zabraň nechtěnému automatickému restartu při úmyslném zastavení. Ověř zmizení N: i příslušného procesu. Pokud nelze bezpečné ukončení potvrdit, oznam to; násilné ukončení pouze po výslovném souhlasu a s varováním o riziku ztráty dat.
- Identifikuj proces podle PID a příkazové řádky (remote `nas:`, mount `N:`), nikoli pouze podle názvu `rclone.exe`. Nikdy neukončuj všechny procesy Rclone.
- `restart`: proveď bezpečný stop a následně start pouze při úspěšném zastavení.
- Opakované start/stop musí být bezpečné a idempotentní. Po úspěšném `stop` ponech naplánovanou úlohu zakázanou, aby odpojení přetrvalo odhlášení i restart; při neúspěšném zastavení obnov její původní stav. `start`, `restart` a `install` úlohu znovu povolí a obnoví automatické připojení při příštím přihlášení.

## Uninstall

- Bezpečně zastav připojení; pokud se zastavení nezdaří, nepokračuj v destruktivních krocích.
- Odregistruj pouze úlohu `Rclone NAS` a odstraň pouze vlastní generovaný VBS.
- Zachovej Rclone, WinFsp, konfiguraci remote, log, VFS cache, data na NASu a všechny ostatní jednotky. Nemaž původní PowerShell skript bez výslovného požadavku.
- Opakovaná odinstalace nesmí skončit chybou jen proto, že již není co odstranit.

## Status a diagnostika

Zobraz existenci a stav úlohy, poslední návratový kód, odpovídající proces, dostupnost N:, cestu k EXE a logu. Rozlišuj stav Running od skutečně připojené jednotky. Log čti jako UTF-8. Nezobrazuj hesla ani obsah konfigurace remote.

## Pravidla implementace

- Jednoduchá architektura, jeden hlavní PowerShell skript a generovaný VBS. Bez zbytečných závislostí.
- Používej funkce, explicitní parametry, srozumitelné názvy, ošetření výjimek a smysluplné návratové kódy (0 úspěch, nenulový chyba).
- Komentáře v kódu anglicky. Dokumentace a příklady použití česky.
- Příkazy určené ke kopírování do terminálu uváděj na jednom řádku.
- Nevypínej globálně ExecutionPolicy, UAC ani bezpečnostní funkce Windows.
- Ověř chování použitých API a parametrů v dokumentaci. Neuváděj neprovedené testy jako úspěšné.
- Vytvoř `README.md` s požadavky, použitím, popisem souborů, diagnostikou a omezeními.

## Akceptační testy

Ověř také výchozí interaktivní menu, správné zobrazení všech stavů, obnovu po každé akci, neplatný vstup, ukončení menu bez odpojení NASu a přímé příkazy bez menu. Na skutečném Windows ověř: instalaci z čistého stavu i migraci existující konfigurace; opakovanou instalaci; start bez viditelného terminálu; dostupnost N: v Průzkumníku; připojení po odhlášení/přihlášení nebo restartu; stop bez osiřelého procesu; opětovný start; kolizi s cizím N:; restart při selhání; odinstalaci bez zásahu do Z: nebo dat; aktualizaci cesty k EXE. Testy s násilným ukončením prováděj jen na testovacích datech. Pokud Windows není dostupný, proveď dostupné statické kontroly a zbývající testy výslovně označ jako neprovedené.
