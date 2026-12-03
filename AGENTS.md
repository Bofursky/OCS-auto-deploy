# AGENTS.md — OCS Inventory

## 1. Cel i zakres projektu

Projekt wdraża i konfiguruje OCS Inventory 3.0 u klienta. Każdy klient ma własny lokalny serwer i własną lokalną bazę w jednej lokalizacji. Nie projektuj centralnej, współdzielonej bazy dla wielu klientów.

Wymagania projektu i uzgodnione parametry znajdują się w `OCS.MD`. Przed zmianą architektury, wersji lub zakresu obsługiwanych systemów sprawdź ten dokument. Jeśli nie jest dostępny w workspace, korzystaj z wymagań poniżej i nie uzupełniaj braków domysłami.

- Serwer: Debian 13 amd64 z systemd, jedna VM u klienta.
- Rozmiar docelowy VM: 4 vCPU, 8 GiB RAM, 100 GiB dysku. To założenie bazowe, nie bezwarunkowy warunek instalacji.
- Skala: do 100 urządzeń plus serwer OCS.
- Baza: lokalna; obecny instalator używa PostgreSQL. Zmianę silnika uzasadnij zgodnością z OCS 3.0 i wymaganiami projektu.
- Kopia OCS: tylko baza danych, codziennie o 06:00 czasu `Europe/Warsaw`, retencja 14 dni. Kopię całej VM wykonuje osobne narzędzie, obecnie Veeam.
- DNS, VLAN-y, podsieci, certyfikaty i zasięgi skanowania różnią się u klientów. Pobieraj je jako parametry; nie koduj na stałe danych konkretnej lokalizacji.

## 2. Język i styl kodu

- Dokumentację, komentarze i komunikaty dla administratora pisz po polsku. Nazwy zmiennych i parametrów technicznych mogą pozostać po angielsku.
- Pliki tekstowe zapisuj jako UTF-8 bez BOM i z zakończeniami LF.
- Skrypty instalacyjne mają być samodzielne, interaktywne i czytelne. Zachowuj wzorzec z repozytoriów użytkownika: walidacja parametrów, podsumowanie, potwierdzenie zmian i `--dry-run`.
- Ograniczaj zmiany do zleconego zakresu. Nie dodawaj niezwiązanych funkcji.

## 3. Zasady zmian w instalatorze

- Projekt dotyczy OCS 3.0. Nie stosuj procedur OCS 2.x (np. MariaDB/Apache/Perl) bez wyraźnego zlecenia i sprawdzenia aktualnej dokumentacji.
- Instalator serwera ma konfigurować wyłącznie składniki OCS: oficjalne pakiety OCS 3.0, lokalną bazę, frontend/API, HTTPS, kopię bazy oraz opcjonalne składniki OCS wybrane przez użytkownika.
- Zabbix jest obecnie poza zakresem instalatora. Nie instaluj ani nie konfiguruj jego repozytorium, agenta, kluczy, hostów czy integracji OCS–Zabbix, dopóki użytkownik ponownie o to nie poprosi.
- Instalacja agentów na urządzeniach końcowych jest oddzielnym etapem. Uzgodnione platformy to Windows Server 2012 lub nowszy, Windows 10/11 oraz Debian, Rocky Linux, Oracle Linux i CentOS. Przed przygotowaniem wdrożenia agenta sprawdź zgodność OCS 3.0 z konkretnymi wersjami tych systemów.
- Preferowane metody instalacji agentów: GPO, PowerShell i ręcznie w Windows; skrypt `sh` w Linux.
- Konto do wdrażania pakietów ma być osobne i ograniczone uprawnieniami, jeśli OCS 3.0 pozwala tak skonfigurować jego profil. Nie używaj konta administratora jako konta wdrożeniowego.
- OCS SNMP Scanner jest opcjonalnym składnikiem OCS. Nie zakładaj jednak zakresów, VLAN-ów ani poświadczeń SNMP — mają być ustalane dla konkretnego klienta.
- OCS 3.0 rozdziela frontend i API. W aktualnym instalatorze używaj osobnych nazw DNS i certyfikatu z oboma nazwami SAN, chyba że zweryfikowana dokumentacja potwierdza poprawne działanie innej konfiguracji.
- Sprawdzaj wersje, zależności, nazwy pakietów, ścieżki konfiguracji i zachowanie instalatorów w oficjalnych źródłach OCS. Nie przypinaj ani nie zmieniaj wersji bez uzasadnienia.

## 4. Bezpieczeństwo i niezawodność

- W skryptach Bash stosuj `set -Eeuo pipefail`, `umask 077`, `set +x` i systemowy `PATH`. Sprawdzaj system, architekturę, systemd i wymagane uprawnienia przed zmianami.
- `--dry-run` służy wyłącznie do odczytu i pokazania planu. Nie może pobierać plików, aktualizować indeksów APT, instalować pakietów, zapisywać konfiguracji ani uruchamiać usług.
- Przed instalacją wypisz brakujące bezpośrednie zależności i wymagaj potwierdzenia. Pozwól APT dobrać zależności pośrednie.
- Używaj neutralnych danych przykładowych. Waliduj dane wejściowe przed użyciem w konfiguracji, ścieżkach, SQL lub poleceniach systemowych.
- Hasła i klucze generuj kryptograficznie, zapisuj z minimalnymi uprawnieniami i nie wypisuj ich do logów, raportów testów, zgłoszeń ani commitów.
- Nie nadpisuj istniejących baz, ról, plików ani usług bez jawnego, bezpiecznego planu. Przy nieoczekiwanym stanie zatrzymaj skrypt i podaj administratorowi konkretny komunikat.
- Przy zmianach konfiguracji zachowuj kopie plików. Rozważ awarię i ponowne uruchomienie instalatora po częściowym wdrożeniu; nie usuwaj automatycznie istniejących danych w celu „naprawy”.
- Zmieniaj wyłącznie zasoby należące do wdrożenia OCS. Nie modyfikuj obcych witryn Nginx, tras, VLAN-ów ani reguł zapory klienta.
- Przed zgłoszeniem sukcesu sprawdź konfigurację aplikacji/web i stan wymaganych usług.

## 5. Testy

- Dla zmian Bash uruchom `bash -n`; jeśli dostępne, użyj też ShellCheck i Gitleaks.
- Dobierz kontrole do zmiany. Dla instalatora sprawdzaj `--help`, `--dry-run`, przerwanie przy odmowie, brakujące pakiety i bezpieczne zachowanie po częściowym wdrożeniu.
- Pełną instalację, migrację bazy, uruchomienie usług, HTTPS oraz endpointy OCS sprawdzaj wyłącznie na odizolowanej, jednorazowej VM Debian 13 amd64.
- Raportuj osobno wyniki kontroli statycznych, dry-run i pełnej instalacji. Nie deklaruj testu, którego faktycznie nie wykonano.

## 6. Git i publikacja

- Główną gałęzią projektu jest `main`. Dla nowej funkcji, poprawki lub większej zmiany używaj osobnej gałęzi roboczej. Nazwy gałęzi zapisuj po angielsku, np. `feature/ocs-server-installer`, `fix/backup-retention` albo `docs/agent-guidelines`.
- Nie wykonuj bezpośrednich commitów do `main`, z wyjątkiem pierwszej publikacji po wyraźnym poleceniu użytkownika.
- Nie usuwaj gałęzi i nie używaj `git rebase`, `git reset --hard`, `git push --force` ani innych poleceń przepisujących historię bez osobnej, wyraźnej zgody.
- Stosuj Conventional Commits. Dozwolone prefiksy: `feat:`, `fix:`, `docs:`, `test:`, `ci:`, `refactor:`, `chore:`. Opis po prefiksie pisz po polsku, np. `feat: dodanie instalatora serwera OCS 3.0` albo `docs: opis zasad commitowania`.
- Jeden commit powinien zawierać jedną logiczną zmianę. Nie dodawaj podpisów AI ani współautorstwa, chyba że wymaga tego użytkownik lub narzędzie.

### Obowiązkowa procedura przed commitem

1. Dokończ zmianę objętą zleceniem.
2. Uruchom dostępne kontrole i testy zgodnie z sekcją 5.
3. Przedstaw listę zmienionych plików i wyniki testów, w tym testy niewykonane oraz ograniczenia.
4. Zaproponuj dokładny opis commita zgodny z Conventional Commits.
5. Poczekaj na wyraźną akceptację użytkownika.
6. Dopiero po akceptacji wykonaj commit. Jeśli użytkownik poda własny opis, użyj go dokładnie.

Nie wykonuj automatycznych commitów. Zgoda na commit nie oznacza zgody na push.

### Push, Pull Request i merge

- Przed pushem wskaż repozytorium i gałąź docelową; wykonaj push wyłącznie po wyraźnym poleceniu użytkownika.
- Po pierwszej publikacji preferuj Pull Requesty do `main`, ale nie twórz PR-a ani nie wykonuj merge bez odpowiedniego polecenia.
- Nie omijaj zabezpieczeń repozytorium ani nie zmieniaj ustawień GitHuba bez zgody.
- Nie dodawaj ani nie uruchamiaj GitHub Actions bez osobnego zlecenia; na tym etapie kontrole wykonuj lokalnie.

## 7. Dokumentacja i raportowanie

- `README.md` opisuje uruchomienie instalatora i czynności po instalacji. Jeśli pojawią się wymagania szczegółowe, umieść je w osobnej specyfikacji.
- Po zmianie podaj zakres, zmienione pliki, faktycznie wykonane kontrole oraz znane ograniczenia. Jeśli zmiana jest gotowa do commita, podaj jego proponowany dokładny opis; nie commituj przed akceptacją użytkownika.
