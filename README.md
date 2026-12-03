# OCS Inventory 3.0 – wdrożenie serwera

Skrypt `server/install-ocs-server.sh` wdraża pojedynczy serwer OCS Inventory 3.0 na nowej maszynie wirtualnej Debian 13 amd64. Zbiera parametry interaktywnie, pokazuje plan i wymaga potwierdzenia przed rozpoczęciem zmian.

## Uruchomienie

Najpierw sprawdź plan bez zmian w systemie:

```bash
bash server/install-ocs-server.sh --dry-run
```

Właściwą instalację uruchom jako root:

```bash
sudo bash server/install-ocs-server.sh
```

Skrypt pyta o FQDN panelu WWW i osobny FQDN API, sposób konfiguracji certyfikatu TLS, katalog kopii bazy oraz opcjonalny OCS SNMP Scanner. Nie instaluje ani nie konfiguruje innych systemów monitoringu.

Można wskazać istniejący certyfikat PEM z SAN dla obu nazw i odpowiadający mu klucz prywatny albo wygenerować samopodpisany certyfikat przez OpenSSL. Certyfikat samopodpisany jest przeznaczony do testów; przeglądarki i agenty nie ufają mu domyślnie. W produkcji użyj certyfikatu firmowego CA lub zaufanego CA i dopilnuj zaufania łańcucha certyfikacji na stacjach.

## Co konfiguruje

- oficjalne repozytorium i pakiet OCS Inventory 3.0 dla Debiana;
- PostgreSQL działający lokalnie, bazę `ocsdb` i osobne konto bazy `ocsuser`;
- konfigurację backendu oraz migrację schematu OCS;
- Nginx z HTTPS dla panelu i API, przekierowaniem HTTP na HTTPS oraz API dostępnym tylko przez lokalny backend na porcie 8081;
- w trybie testowym: certyfikat i klucz TLS generowane przez OpenSSL z SAN dla FQDN panelu i API;
- kopię bazy PostgreSQL codziennie o 06:00 czasu `Europe/Warsaw`, z retencją 14 dni;
- opcjonalny pakiet OCS 3.0 SNMP Scanner.

Docelowa VM: 4 vCPU, 8 GiB RAM i 100 GiB dysku. Skrypt wyświetla wykryte zasoby, ale ich nie blokuje. Jest przeznaczony dla nowej VM i nie nadpisuje wykrytych, obcych witryn Nginx.

## Po instalacji

- Obie nazwy DNS muszą wskazywać na VM, a certyfikat musi obejmować je jako SAN.
- Zezwól klientom na TCP/443. Dla SNMP Scanner uwzględnij dostęp do urządzeń w odpowiednich VLAN-ach, zwykle UDP/161.
- Skonfiguruj w OCS osobne konto wdrożeniowe z ograniczonym profilem.
- Skrypt kopiuje wyłącznie bazę OCS. Kopię całej VM wykonuje Veeam.

## Ograniczenia

Skrypt obsługuje Debian 13 amd64 i świeżą instalację. Nie konfiguruje routingu/VLAN-ów ani reguł zapory, bo te różnią się między klientami. Wymaga dostępności pakietów OCS 3.0.x w oficjalnym repozytorium.
