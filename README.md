# Windows NAS Mount Manager

Správce připojí existující WebDAV přes HTTPS jako disk `N:` (svazek `NAS`) pomocí profilu Rclone `nas:` a ovladače WinFsp. Nastavuje pouze klienta Windows. Místní mapování `Z:` (`\\ubuntuserver\storage` přes SMB) zůstává samostatné.

## Použité technologie

- **Windows PowerShell 5.1** – zobrazuje menu, spravuje připojení a kontroluje jeho stav.
- **WinGet** – po potvrzení nainstaluje chybějící Rclone a WinFsp.
- **WebDAV přes HTTPS** – umožňuje číst a zapisovat soubory na NASu přes šifrované spojení.
- **Rclone** – připojuje úložiště z profilu `nas:` jako disk `N:`.
- **WinFsp** – umožňuje aplikacím ve Windows pracovat s diskem `N:` jako s běžnou jednotkou.
- **VFS cache Rclone** – dočasně ukládá čtená a zapisovaná data na místní disk.
- **Rclone Remote Control (RC)** – umožňuje správci před odpojením zkontrolovat stav zápisů a poté ukončit Rclone.
- **Plánovač úloh Windows** – spouští připojení při přihlášení uživatele a opakuje pokus při selhání.
- **Windows Script Host a VBScript** – spouštějí Rclone na pozadí bez viditelného okna terminálu.

## Požadavky

- Windows 11 a Windows PowerShell 5.1. Spouštějte v běžné interaktivní relaci stejného účtu jako Průzkumník.
- Windows Script Host a součást VBScript. Pro automatické doplnění Rclone a WinFsp potřebujete WinGet (App Installer) a internet.
- Existující HTTPS adresa WebDAV, uživatelské jméno a heslo. Profil `nas:` lze vytvořit z menu. Naplánovaná úloha musí mít přístup ke konfiguraci Rclone pod stejným účtem bez interaktivního odemykání. Pro první připojení musí být jednotka `N:` volná.
- Instalace ověří dostupnost místního TCP portu na `127.0.0.1` a vybere první volný port z rozsahu `45859–45868`. Funkční port stávající instalace (včetně původního `55859`) zachová. Port a samostatné náhodné heslo pro místní řízení Rclone uloží do uživatelského VBS. Pokud Windows později port rezervuje, spusťte znovu volbu 1.

## První instalace na novém počítači

Zkopírujte `nas.bat` a `nas.ps1` do stejné místní složky mimo disk N:. Spusťte `nas.bat` jako běžný uživatel a zvolte **1**. Potvrďte instalaci chybějících balíčků zadáním `Y`. WinGet může zobrazit licenční podmínky a instalátor může požádat o oprávnění správce. Již dostupné programy správce nepřeinstaluje. Změny PATH načte pro aktuální proces.

Pokud instalátor požaduje restart nebo jednu instalaci zrušíte, po vyřešení problému zopakujte volbu 1. Úspěšně nainstalované programy zůstanou zachované. Bez WinGet lze ručně nainstalovat [Rclone](https://rclone.org/downloads/) do adresáře v PATH a [WinFsp](https://winfsp.dev/rel/). Potom správce znovu otevřete.

Přímý příkaz `install` při chybějících programech skončí s chybou bez interakce. Stav profilu v menu vyjadřuje jeho existenci. Přístup k serveru ověřuje volba 1.

## Použití

Dvojklikem na `nas.bat` nebo příkazem `.\nas.ps1` bez argumentů otevřete české menu. Zobrazuje stav úlohy, automatického spuštění, procesu Rclone a jednotky N:. Po provedení akce a stisku Enter stav znovu načte. Volba `0` zavře správce. Zastavení, restart a odinstalace v menu vyžadují potvrzení.

Volba **1 – Instalovat / aktualizovat** ověří přístup k WebDAV výpisem kořene bez změny souborů. Pokud profil chybí nebo server odmítne přístup, nabídne průvodce Rclone. Volba **7 – Nastavit přihlašovací údaje Rclone** otevře průvodce i samostatně. Při prvním nastavení použijte HTTPS adresu a typ služby svého WebDAV serveru. Při změně údajů ponechte adresu a typ služby, pokud zůstaly stejné. U položky `pass` zvolte `y` a nové heslo dvakrát zadejte. Rclone zadávané heslo nezobrazuje a údaje uloží do své konfigurace aktuálního účtu. Pokud ověření po uložení selže, můžete údaje opravit volbou 7. Nové údaje použije Rclone při příštím spuštění připojení.

### Menu a přímé příkazy

Příkazy spouštějte jednotlivě ze složky správce. Místo `.\nas.ps1` lze použít `.\nas.bat`. Dávkový soubor spustí Windows PowerShell bez profilu s `-ExecutionPolicy Bypass` pro daný proces a předá argumenty i návratový kód. Systémové nastavení nemění.

| Volba | Příkaz | Výsledek |
| --- | --- | --- |
| 1 | `.\nas.ps1 install` | Vytvoří nebo aktualizuje VBS a úlohu, povolí automatické spuštění a ověří připojení. |
| 2 | `.\nas.ps1 uninstall -ConfirmUninstall` | Odstraní pouze připojení a jeho automatické spouštění. |
| 3 | `.\nas.ps1 start` | Povolí úlohu a připojí N:. Běžící připojení neduplikuje. |
| 4 | `.\nas.ps1 stop` | Odpojí N: a ponechá automatické spuštění vypnuté i po restartu Windows. |
| 5 | `.\nas.ps1 restart` | Po úspěšném zastavení znovu připojí N: a povolí úlohu. |
| 6 | `.\nas.ps1 status` | Vypíše podrobnou diagnostiku. |
| 7 | Pouze menu | Nastaví profil WebDAV. |
| 8 | Pouze menu | Odstraní také místní konfiguraci, cache, log a programy. |
| 0 | Pouze menu | Zavře správce a ponechá připojení v aktuálním stavu. |
| — | `.\nas.ps1 help` | Vypíše nápovědu. |

Přímé příkazy neotevírají menu. `install` bez dostupných programů, funkčního profilu a přístupu k WebDAV skončí chybou. `uninstall` vyžaduje `-ConfirmUninstall`. Kód `0` znamená úspěch příkazu, nenulový kód chybu. U `status` znamená úspěch dokončenou diagnostiku, disk může být odpojený.

### Aktualizace připojení

Správce vyžaduje ve VBS i u běžícího procesu oba parametry `--file-perms 0777 --dir-perms 0777`. VBS bez nich odmítne a nepřepíše. Cestu k logu přijme bez uvozovek pouze tehdy, když neobsahuje mezery ani jiné bílé znaky.

Po aktualizaci správce nebo Rclone spusťte volbu **1**. Správce znovu zjistí cestu k `rclone.exe` v PATH a při generování VBS vždy doplní uvozovky kolem cesty k logu. Funkční připojení ponechá běžet. Nová cesta a změny profilu se projeví při příštím spuštění Rclone.

- **Dosavadní připojení se správou přes místní rozhraní** lze po dokončení zápisů obnovit volbou **5**.
- **Původní ruční připojení bez místního řízení** nelze přes správce čistě zastavit. Po aktualizaci dokončete zápisy a odesílání dat, odhlaste se z Windows a znovu se přihlaste. Potom ověřte připojení volbou **6**. Starý `rclone-mount.ps1` úloha nepoužívá.

### Bezpečné odpojení

**Před zastavením, restartem a odinstalací zavřete soubory na N: a počkejte na dokončení uploadů.** Fronta VFS nezahrnuje zápisy, které ještě drží otevřené aplikace. Přímé příkazy `stop` a `restart` nečekají na potvrzení.

Správce dočasně zakáže úlohu, ověří PID přes [místní rozhraní Rclone](https://rclone.org/rc/) (`core/pid`), zkontroluje frontu a chyby přes `vfs/stats` a požádá o ukončení přes `core/quit`. Ověří také zánik procesu a uvolnění N:. Samotné zastavení WScriptu nestačí. Při neúspěchu se pokusí obnovit původní stav úlohy. Restart ani odinstalace pak nepokračují. Správce procesy násilně neukončuje.

### Volba 2 – Odinstalace připojení

`uninstall` při úspěšném zastavení odstraní úlohu `Rclone NAS` a VBS vytvořený skriptem. Zachová původní ruční soubory, log, VFS cache, konfiguraci remote, Rclone, WinFsp, data a jednotku `Z:`.

### Volba 8 – Kompletní odinstalace

Volba 2 odstraní pouze automatické připojení. Volba 8 navíc smaže místní konfiguraci `rclone.conf` včetně přihlašovacích údajů WebDAV, log a cache `vfs\nas` a `vfsMeta\nas`. Poté přes WinGet odinstaluje Rclone a WinFsp. Tyto programy mohou používat i jiné aplikace nebo uživatelé. Windows může požádat o oprávnění správce.

Zavřete soubory na N: a počkejte na dokončení uploadů. V menu zvolte 8, zkontrolujte výpis a potvrďte volbu zadáním `Y` nebo `y`. Jiný vstup včetně samotného Enteru akci zruší. Kompletní odinstalace je dostupná jen v menu. Příkaz `uninstall` stále odpovídá volbě 2.

Skript odmítne další profily, jiný běžící proces Rclone a nestandardní cesty konfigurace nebo cache. Pokud odpojená cache obsahuje soubory, nejprve použijte volbu 1 a nechte doběhnout uploady. Při chybě WinGet již mohou být místní soubory smazané. Zkontrolujte stav v menu a po odstranění příčiny zopakujte volbu 8.

Skripty správce, původní ruční VBS, jednotka Z:, účet a data na serveru zůstanou zachované. Při nové instalaci volbou 1 bude potřeba znovu nastavit profil WebDAV.

## Soubory a nastavení

| Soubor | Účel |
| --- | --- |
| `nas.bat` a `nas.ps1` | Spouštěč a správce připojení |
| `$env:USERPROFILE\rclone-mount.vbs` | Generovaný spouštěč s absolutní cestou k EXE a údaji pro místní řízení. **Nesdílejte jeho obsah.** |
| `$env:USERPROFILE\rclone-nas.log` | Provozní log Rclone v UTF-8 |
| `$env:APPDATA\rclone\rclone.conf` | Výchozí konfigurace Rclone včetně profilu WebDAV |
| `$env:LOCALAPPDATA\rclone` | Výchozí umístění cache, zejména `vfs\nas` a `vfsMeta\nas` |

### Spuštění bez terminálového okna

Úloha `\Rclone NAS` spouští pouze `wscript.exe` s cestou k VBS v uvozovkách. VBS nastaví místní řízení v prostředí procesu, sestaví příkaz s uvozenou cestou k EXE a zavolá `shell.Run(command, 0, True)`. Hodnota `0` skryje okno, `True` počká na dokončení. `WScript.Quit` předá návratový kód Plánovači. Samotné `--no-console` ani `-WindowStyle Hidden` v původní konfiguraci viditelnému oknu nezabránily.

Příklad argumentů po rozbalení cest pro účet `radek`. Správce dosadí skutečný profil uživatele a ve VBS zdvojí vnitřní uvozovky.

```text
mount nas: N: --no-console --vfs-cache-mode full --vfs-cache-max-size 5G --vfs-cache-max-age 24h --volname NAS --file-perms 0777 --dir-perms 0777 --log-file "C:\Users\radek\rclone-nas.log" --log-level INFO
```

| [Parametry Rclone](https://rclone.org/commands/rclone_mount/) | Význam |
| --- | --- |
| `mount nas: N: --no-console` | Připojení vzdáleného profilu na N: s požadavkem na běh bez konzole |
| `--vfs-cache-mode full` | Místní cache pro čtení i zápis |
| `--vfs-cache-max-size 5G --vfs-cache-max-age 24h` | Cílová velikost cache a stáří nepoužívaných položek. Velikost může být dočasně překročena. |
| `--volname NAS` | Název svazku v Průzkumníku |
| `--file-perms 0777 --dir-perms 0777` | Režim souborů a složek na připojeném disku. Oprávnění na serveru WebDAV se nemění. |
| `--log-file … --log-level INFO` | Zápis do uživatelského logu na úrovni INFO |

### Plánovač úloh

| Nastavení | Hodnota |
| --- | --- |
| Spouštěč a účet | Při přihlášení aktuálního uživatele, `Interactive`, `Limited` |
| `ExecutionTimeLimit` / `MultipleInstances` | `PT0S` (bez limitu) / `IgnoreNew` |
| `DisallowStartIfOnBatteries` / `StopIfGoingOnBatteries` | `False` / `False` |
| `StartWhenAvailable` / `RunOnlyIfNetworkAvailable` | `True` / `False` |
| [RestartCount](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskschedulerschema-count-restarttype-element) / [RestartInterval](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskschedulerschema-interval-restarttype-element) | Až 255 pokusů po jedné minutě (`PT1M`) při selhání |

Po zápisu správce načte úlohu znovu a ověří uložená nastavení.

## Diagnostika a ověření

`status` vypisuje stav úlohy a poslední návratový kód, odpovídající PID, stav jednotky, cesty k EXE a logu a počet chyb v posledních řádcích logu. Stav úlohy `Running` může předcházet připojení svazku. Obsah logu si lze prohlédnout místně.

```powershell
Get-Content -LiteralPath "$env:USERPROFILE\rclone-nas.log" -Encoding UTF8 -Tail 30
```

Při funkčním připojení očekávejte úlohu `Running`, odpovídající PID a dostupný svazek `NAS` v Průzkumníku. Stav instalace může být také neúplný nebo neznámý, pokud nelze ověřit úlohu či VBS. Pro spuštění a jednotlivé fáze zastavení používá správce limit 45 sekund.

Doplňkové kontroly v PowerShellu pod stejným účtem jako Průzkumník:

```powershell
(Get-Command rclone.exe).Source
Get-ScheduledTask -TaskPath '\' -TaskName 'Rclone NAS' | Select-Object TaskName, State
(Get-ScheduledTask -TaskPath '\' -TaskName 'Rclone NAS').Settings | Format-List *
Get-ScheduledTaskInfo -TaskPath '\' -TaskName 'Rclone NAS'
Test-Path -LiteralPath 'N:\'
```

### Časté potíže

| Projev | Co zkontrolovat |
| --- | --- |
| `mountpoint path already exists: N:` | N: už může používat jiná jednotka. Ověřte vlastníka připojení. Správce cizí mapování nepřevezme. |
| Nerozpoznaná úloha nebo VBS | Prověřte původ souboru a akci úlohy. Správce cizí konfiguraci odmítne přepsat. |
| `80070002` při spuštění VBS | Ověřte cestu k EXE a spusťte volbu 1. Do argumentů úlohy patří jen uvozená cesta k VBS. |
| `0xC000013A` | Proces byl přerušen. Zkontrolujte historii úlohy a log ve stejném čase. Kód sám neurčuje příčinu. |
| `poll-interval is not supported` | Daný WebDAV nepodporuje tento způsob sledování změn. Ověřte dostupnost N: samostatně. |
| HTTP 401 nebo 403 | Volbou 7 ověřte účet a heslo. Zkontrolujte také oprávnění účtu na serveru. |
| Chyba HTTPS nebo časový limit | Zkontrolujte adresu, certifikát serveru a síť. Při nedostupném místním portu zopakujte volbu 1. |

### Rozsah ověření

Ve Windows PowerShellu 5.1 prošlo 14 izolovaných scénářů pro rozpoznání VBS a simulovaného procesu. Kontroly zahrnuly cesty s mezerami, chybějící nebo změněná oprávnění a cizí argumenty. V uživatelské relaci Windows správce rozpoznal existující VBS, běžící úlohu, proces i připojený disk N:. Menu se zavřelo volbou 0.

Při této úpravě se na živém NASu netestovala instalace, aktualizace cesty k EXE, spuštění bez okna, přihlášení po restartu Windows, zastavení, opětovné spuštění, kolize N:, restart po selhání ani odinstalace.
