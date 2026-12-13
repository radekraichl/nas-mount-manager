# Windows NAS Mount Manager

Skript nastavuje profil Rclone `nas:` a spravuje připojení přes WebDAV/HTTPS na jednotku `N:` se svazkem `NAS`. Původní konfiguraci popisuje [NAS-Rclone-Windows.md](NAS-Rclone-Windows.md).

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

Přímé příkazy jsou dostupné také přes `nas.bat`. Každý příkaz spouštějte samostatně ze složky se skriptem.

```powershell
.\nas.ps1 install
.\nas.ps1 uninstall -ConfirmUninstall
.\nas.ps1 start
.\nas.ps1 stop
.\nas.ps1 status
.\nas.ps1 restart
.\nas.ps1 help
```

Pro přímou odinstalaci je nutný přepínač `-ConfirmUninstall`. Návratový kód `0` značí úspěch a nenulový kód chybu. Pokud výchozí ExecutionPolicy spouštění blokuje a místní pravidla to dovolují, lze použít výjimku omezenou na proces spuštěný tímto příkazem.

Přímý příkaz `install` běží bez dotazů. Při chybějícím profilu nebo odmítnutí přístupu skončí s chybou a odkáže na volbu 7.

```powershell
.\nas.bat install
```

`install` vytváří nebo obnovuje klientskou úlohu a přihlašovací spouštěč. Rozpozná původní konfiguraci podle referenčního dokumentu. Pokud stará instance právě běží a svazek je dostupný, instalace ji ponechá běžet. Dokončete zápisy a uploady, odhlaste se a přihlaste. Až nová instance pod novým VBS nabídne lokální kontrolu cache a řízené odpojení. Po aktualizaci Rclone zopakujte `install`. Pokud běží instance se starou cestou, nová cesta se použije při příštím spuštění úlohy. `install` také znovu povolí automatické připojení, pokud bylo vypnuté volbou `stop`.

`stop` a `restart` vyžadují zavření aplikací a souborů používajících `N:` a dokončení zápisů. Skript ověří PID lokálního rozhraní, počká na prázdnou frontu VFS bez hlášených chyb a požádá Rclone o čisté ukončení. Stav fronty nezahrnuje zápisy, které ještě drží otevřené aplikace. Po úspěšném `stop` zůstane úloha zakázaná i po odhlášení nebo restartu počítače; menu proto ukáže automatické spuštění jako vypnuté. Připojení obnoví volba `start`, `restart` nebo `install`. Při neúspěšném zastavení skript vrátí úloze její předchozí stav. Pokud se uvolnění `N:` a ukončení procesu nepotvrdí, `restart` ani `uninstall` nepokračují. Skript nenabízí násilné ukončení. [Rclone Remote Control](https://rclone.org/rc/) · [Implementace čistého ukončení v Rclone](https://github.com/rclone/rclone/blob/v1.76.0/fs/rc/internal.go)

`uninstall` při úspěšném zastavení odstraní úlohu `Rclone NAS` a VBS vytvořený skriptem. Zachová původní ruční soubory, log, VFS cache, konfiguraci remote, Rclone, WinFsp, data a jednotku `Z:`.

### Volba 8 – Kompletní odinstalace

Volba 2 odstraní pouze automatické připojení. Volba 8 navíc smaže místní konfiguraci `rclone.conf` včetně přihlašovacích údajů WebDAV, log a cache `vfs\nas` a `vfsMeta\nas`. Poté přes WinGet odinstaluje Rclone a WinFsp. Tyto programy mohou používat i jiné aplikace nebo uživatelé. Windows může požádat o oprávnění správce.

Zavřete soubory na N: a počkejte na dokončení uploadů. V menu zvolte 8, zkontrolujte výpis a potvrďte volbu zadáním `Y` nebo `y`. Jiný vstup včetně samotného Enteru akci zruší. Kompletní odinstalace je dostupná jen v menu. Příkaz `uninstall` stále odpovídá volbě 2.

Skript odmítne další profily, jiný běžící proces Rclone a nestandardní cesty konfigurace nebo cache. Pokud odpojená cache obsahuje soubory, nejprve použijte volbu 1 a nechte doběhnout uploady. Při chybě WinGet již mohou být místní soubory smazané. Zkontrolujte stav v menu a po odstranění příčiny zopakujte volbu 8.

Skripty správce, původní ruční VBS, jednotka Z:, účet a data na serveru zůstanou zachované. Při nové instalaci volbou 1 bude potřeba znovu nastavit profil WebDAV.

## Soubory a nastavení

Pro soubory a složky na N: používá správce [parametry Rclone](https://rclone.org/commands/rclone_mount/) `--file-perms 0777 --dir-perms 0777`. Oprávnění na serveru WebDAV se tím nemění. Starší VBS aktualizujte volbou **1**. Pokud připojení zůstalo aktivní, počkejte na dokončení zápisů a odesílání dat a zvolte **5** pro restart připojení.

| Položka | Účel |
| --- | --- |
| `nas.ps1` | Správa klientské automatizace |
| `$env:USERPROFILE\rclone-mount.vbs` | Skryté spuštění Rclone přes `wscript.exe` a předání jeho návratového kódu |
| `$env:USERPROFILE\rclone-nas.log` | Log Rclone na úrovni INFO |
| `\Rclone NAS` | Úloha v kořeni Plánovače, běží při přihlášení aktuálního uživatele s běžnými právy |

Úloha nemá časový limit, povoluje běh na baterii a čeká na dostupnost plánovaného spuštění. Souběžné spuštění ignoruje. Po selhání je nastaveno až 255 pokusů po jedné minutě. Hodnota 255 odpovídá maximální hodnotě typu ve schématu Plánovače. Skript po zápisu čte nastavení zpět. [Počet opakování](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskschedulerschema-count-restarttype-element) · [Interval opakování](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskschedulerschema-interval-restarttype-element)

## Diagnostika a ověření

`status` vypisuje stav úlohy a poslední návratový kód, odpovídající PID, stav jednotky, cesty k EXE a logu a počet chyb v posledních řádcích logu. Stav úlohy `Running` může předcházet připojení svazku. Obsah logu si lze prohlédnout místně.

```powershell
Get-Content -LiteralPath "$env:USERPROFILE\rclone-nas.log" -Encoding UTF8 -Tail 30
```

Při kolizi s cizím `N:` nebo s nerozpoznanou úlohou či VBS skript operaci odmítne. Pro spuštění a jednotlivé fáze zastavení používá čekací limit 45 sekund. Nedostupný server, blokované Windows API nebo obsazený lokální port se mohou projevit chybou nebo nepotvrzeným stavem.

Ve Windows PowerShellu 5.1 byla ověřena syntaxe, nápověda, rozpoznání původního a generovaného VBS, uvozování cest s mezerami, atomická výměna souboru a odmítnutí cizího VBS v izolovaném testu. Simulace ověřila opakovaný start, odmítnutí cizí jednotky a pořadí kroků čistého zastavení. V dostupném prostředí Plánovač i dotaz na procesy odmítly přístup a Rclone nebylo v `PATH`. Akceptační scénáře s živým NASem proto nebyly provedeny. Patří sem čistá instalace, živá migrace a opakovaná instalace, spuštění bez terminálu, ověření v Průzkumníku, připojení po přihlášení či restartu Windows, stop a nový start, kolize `N:`, restart při selhání, odinstalace a obnova cesty k EXE.
