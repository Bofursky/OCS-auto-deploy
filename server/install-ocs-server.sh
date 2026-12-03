#!/usr/bin/env bash
# OCS Inventory 3.0 server deployment for Debian 13 (amd64, systemd).
# Interactive prompts and dry-run plan follow the user's existing auto-deploy style.
# Intended for a fresh VM.
set +x
set -Eeuo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

readonly OCS_VERSION='3.0.0'
readonly OCS_KEY_URL='https://deb-v3.ocsinventory-ng.org/repo-signing-key.gpg'
readonly OCS_SOURCE_FILE='/etc/apt/sources.list.d/ocsinventory.list'
readonly OCS_KEYRING='/usr/share/keyrings/ocs-archive-keyring.gpg'
readonly DB_NAME='ocsdb'
readonly DB_USER='ocsuser'
readonly DB_HOST='127.0.0.1'
readonly DB_PORT='5432'
readonly BACKUP_JOB='/usr/local/sbin/ocs-db-backup.sh'
readonly BACKUP_CRON='/etc/cron.d/ocs-db-backup'
readonly OCS_BACKEND_PYTHON='/usr/lib/ocsinventory-backend/venv/bin/python'

fail() { printf 'Błąd: %s\n' "$*" >&2; exit 1; }
is_installed() { dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null | grep -qx installed; }

read_value() {
    local label=$1 default=${2-} value
    if [[ -n $default ]]; then
        IFS= read -r -p "$label [$default]: " value || fail 'Przerwano wprowadzanie danych.'
        REPLY=${value:-$default}
    else
        IFS= read -r -p "$label: " REPLY || fail 'Przerwano wprowadzanie danych.'
    fi
}

ask_yes_no() {
    local label=$1 default=$2 answer
    while :; do
        if [[ $default == yes ]]; then
            IFS= read -r -p "$label [T/n] " answer || fail 'Przerwano wprowadzanie danych.'
            [[ -n $answer ]] || answer=t
        else
            IFS= read -r -p "$label [t/N] " answer || fail 'Przerwano wprowadzanie danych.'
            [[ -n $answer ]] || answer=n
        fi
        case "$answer" in
            t|T|tak|Tak|TAK|y|Y|yes|YES) REPLY=yes; return ;;
            n|N|nie|Nie|NIE|no|NO) REPLY=no; return ;;
            *) printf 'Wpisz t/tak albo n/nie.\n' >&2 ;;
        esac
    done
}

valid_path() { [[ $1 == /* && $1 =~ ^/[A-Za-z0-9_./+-]+$ && $1 != *'/../'* && $1 != */.. ]]; }
valid_fqdn() { [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && $1 == *.* && $1 != *..* ]]; }

validate_tls_certificate() {
    [[ -f $cert_file && -r $cert_file ]] || fail "Nie znaleziono certyfikatu lub brak odczytu: $cert_file"
    [[ -f $key_file && -r $key_file ]] || fail "Nie znaleziono klucza lub brak odczytu: $key_file"
    openssl x509 -in "$cert_file" -noout -checkend 0 >/dev/null || fail 'Certyfikat jest niepoprawny albo wygasł.'
    openssl x509 -in "$cert_file" -noout -checkhost "$frontend_fqdn" >/dev/null || fail 'Certyfikat nie zawiera FQDN panelu WWW.'
    openssl x509 -in "$cert_file" -noout -checkhost "$api_fqdn" >/dev/null || fail 'Certyfikat nie zawiera FQDN API.'
    cert_pub=$(openssl x509 -in "$cert_file" -pubkey -noout | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}')
    key_pub=$(openssl pkey -in "$key_file" -pubout -outform DER 2>/dev/null | sha256sum | awk '{print $1}')
    [[ -n $cert_pub && $cert_pub == "$key_pub" ]] || fail 'Klucz prywatny nie pasuje do certyfikatu.'
}

psycopg_driver_healthy() {
    "$OCS_BACKEND_PYTHON" -c \
        'import psycopg2; version = getattr(psycopg2, "__version__", None); assert isinstance(version, str) and version.strip()' \
        >/dev/null 2>&1
}

check_api_endpoint() {
    local http_status
    http_status=$(curl --silent --show-error --insecure \
        --connect-timeout 5 --max-time 15 \
        --resolve "${api_fqdn}:443:127.0.0.1" \
        --output /dev/null --write-out '%{http_code}' \
        "https://${api_fqdn}/login/") || fail 'Nie udało się połączyć z lokalnym endpointem API OCS.'
    [[ $http_status == 200 ]] || fail "Endpoint API OCS zwrócił HTTP $http_status zamiast HTTP 200; sprawdź logi Django/uWSGI."
    printf 'Kontrola endpointu API OCS: HTTP %s.\n' "$http_status"
}

dry_run=no
if (( $# > 1 )); then fail 'Użyj --help albo --dry-run.'; fi
if (( $# == 1 )); then
    case "$1" in
        --help|-h)
            cat <<'HELP'
Użycie: bash install-ocs-server.sh [--dry-run]
Instaluje OCS Inventory 3.0 na Debianie 13 amd64.
Parametry instalacji zbiera interaktywnie.

  --dry-run   pokazuje plan i brakujące pakiety bez zmian w systemie
  --help      wyświetla tę pomoc

Uruchom instalację jako root. Skrypt jest przeznaczony dla nowej VM.
HELP
            exit 0 ;;
        --dry-run) dry_run=yes ;;
        *) fail 'Nieznany parametr. Użyj --help albo --dry-run.' ;;
    esac
fi

[[ -r /etc/os-release ]] || fail 'Nie można odczytać /etc/os-release.'
# shellcheck source=/dev/null
source /etc/os-release
[[ ${ID:-} == debian && ${VERSION_ID:-} == 13 ]] || fail 'Wymagany jest Debian 13.'
[[ $(dpkg --print-architecture) == amd64 ]] || fail 'Wymagana jest architektura amd64.'
[[ -d /run/systemd/system ]] || fail 'Wymagany jest działający systemd.'
[[ $dry_run == yes || $EUID == 0 ]] || fail 'Uruchom instalację jako root.'
cpu_count=$(nproc)
memory_gib=$(awk '/^MemTotal:/ {printf "%.0f", $2/1024/1024}' /proc/meminfo)
root_disk_gib=$(df -BG --output=size / | awk 'NR==2 {gsub(/G/, ""); print $1}')

for package in ocsinventory-server ocsinventory-backend ocsinventory-frontend; do
    is_installed "$package" && fail "Pakiet $package już istnieje. Skrypt obsługuje tylko nową instalację."
done
printf 'Parametry instalacji OCS Inventory 3.0\n'
printf 'VM: %s vCPU, %s GiB RAM, %s GiB dysku systemowego (zalecane: 4 / 8 / 100).\n' "$cpu_count" "$memory_gib" "$root_disk_gib"
while :; do
    read_value 'FQDN panelu WWW (np. ocs.firma.local)' ''
    valid_fqdn "$REPLY" && { frontend_fqdn=$(printf '%s' "$REPLY" | tr '[:upper:]' '[:lower:]'); break; }
    printf 'Podaj poprawną nazwę DNS, np. ocs.firma.local.\n' >&2
done
while :; do
    read_value 'FQDN API (np. ocs-api.firma.local)' ''
    valid_fqdn "$REPLY" && { api_fqdn=$(printf '%s' "$REPLY" | tr '[:upper:]' '[:lower:]'); break; }
    printf 'Podaj poprawną nazwę DNS, np. ocs-api.firma.local.\n' >&2
done
[[ $frontend_fqdn != "$api_fqdn" ]] || fail 'Panel WWW i API muszą mieć różne nazwy DNS.'
ask_yes_no 'Wygenerować samopodpisany certyfikat testowy przez OpenSSL?' no
generate_self_signed=$REPLY
if [[ $generate_self_signed == yes ]]; then
    printf 'Certyfikat samopodpisany nie będzie automatycznie zaufany przez przeglądarki ani agenty.\n'
    read_value 'Ścieżka do generowanego certyfikatu PEM' '/etc/ssl/certs/ocsinventory-selfsigned.pem'
    while ! valid_path "$REPLY"; do
        printf 'Podaj bezwzględną ścieżkę bez spacji i znaków powłoki.\n' >&2
        read_value 'Ścieżka do generowanego certyfikatu PEM' '/etc/ssl/certs/ocsinventory-selfsigned.pem'
    done
    cert_file=$REPLY
    read_value 'Ścieżka do generowanego klucza prywatnego PEM' '/etc/ssl/private/ocsinventory-selfsigned.key'
    while ! valid_path "$REPLY"; do
        printf 'Podaj bezwzględną ścieżkę bez spacji i znaków powłoki.\n' >&2
        read_value 'Ścieżka do generowanego klucza prywatnego PEM' '/etc/ssl/private/ocsinventory-selfsigned.key'
    done
    key_file=$REPLY
else
while :; do
    read_value 'Bezwzględna ścieżka do certyfikatu PEM (SAN dla obu nazw)' ''
    valid_path "$REPLY" && { cert_file=$REPLY; break; }
    printf 'Podaj bezwzględną ścieżkę bez spacji i znaków powłoki.\n' >&2
done
while :; do
    read_value 'Bezwzględna ścieżka do klucza prywatnego PEM' ''
    valid_path "$REPLY" && { key_file=$REPLY; break; }
    printf 'Podaj bezwzględną ścieżkę bez spacji i znaków powłoki.\n' >&2
done
fi
[[ $cert_file != "$key_file" ]] || fail 'Ścieżka certyfikatu i klucza musi być różna.'
read_value 'Katalog kopii bazy danych' '/var/backups/ocsinventory/database'
while ! valid_path "$REPLY"; do
    printf 'Użyj bezwzględnej ścieżki bez spacji i znaków powłoki.\n' >&2
    read_value 'Katalog kopii bazy danych' '/var/backups/ocsinventory/database'
done
backup_dir=$REPLY

ask_yes_no 'Zainstalować pakiet OCS 3.0 SNMP Scanner?' no
install_snmp=$REPLY

if [[ $dry_run == no ]]; then
    if [[ $generate_self_signed == yes ]]; then
        [[ ! -e $cert_file && ! -L $cert_file ]] || fail "Plik certyfikatu już istnieje i nie zostanie nadpisany: $cert_file"
        [[ ! -e $key_file && ! -L $key_file ]] || fail "Plik klucza już istnieje i nie zostanie nadpisany: $key_file"
    else
        [[ -f $cert_file && -r $cert_file ]] || fail "Nie znaleziono certyfikatu lub brak odczytu: $cert_file"
        [[ -f $key_file && -r $key_file ]] || fail "Nie znaleziono klucza lub brak odczytu: $key_file"
        if command -v openssl >/dev/null 2>&1; then
            validate_tls_certificate
        else
            printf 'Walidacja certyfikatu OpenSSL odbędzie się po instalacji brakującego pakietu openssl.\n'
        fi
    fi
fi

missing=''
for package in ca-certificates curl gpg openssl postgresql postgresql-contrib cron; do
    is_installed "$package" || missing="$missing $package"
done
if [[ $install_snmp == yes ]]; then is_installed ocsinventory-snmp-scanner || missing="$missing ocsinventory-snmp-scanner"; fi
for package in ocsinventory-server ocsinventory-backend ocsinventory-frontend; do
    is_installed "$package" || missing="$missing $package"
done

if [[ $dry_run == yes ]]; then
    printf '\nTryb dry-run: skrypt nie zapisze plików, nie pobierze danych i nie zainstaluje pakietów.\n'
    printf '  System: Debian 13 amd64 / systemd\n  OCS Inventory: %s, oficjalne repozytorium Debian\n' "$OCS_VERSION"
    printf '  VM: %s vCPU, %s GiB RAM, %s GiB dysku systemowego (cel: 4 / 8 / 100)\n' "$cpu_count" "$memory_gib" "$root_disk_gib"
    printf '  Panel WWW: https://%s/\n  API: https://%s/\n' "$frontend_fqdn" "$api_fqdn"
    if [[ $generate_self_signed == yes ]]; then
        printf '  Certyfikat: samopodpisany testowy, zostanie wygenerowany w %s\n  Klucz: %s\n' "$cert_file" "$key_file"
        printf '  Zaufanie: przeglądarki/agenty nie będą ufać mu bez dodania certyfikatu do magazynu zaufanych.\n'
    else
        printf '  Certyfikat: %s (musi zawierać obie nazwy SAN)\n  Klucz: %s\n' "$cert_file" "$key_file"
    fi
    printf '  Lokalna baza: PostgreSQL / %s / %s@%s\n' "$DB_NAME" "$DB_USER" "$DB_HOST"
    printf '  Kopia bazy: %s, codziennie 06:00 Europe/Warsaw, retencja 14 dni\n' "$backup_dir"
    printf '  OCS SNMP Scanner: %s\n' "$install_snmp"
    printf '  Brakujące pakiety/repozytorium do przygotowania:%s\n' "${missing:- brak}"
    exit 0
fi

if [[ $generate_self_signed == yes ]]; then
    printf '\nUWAGA: certyfikat samopodpisany nadaje się do testów. Klienci nie będą mu ufać, dopóki nie dodasz certyfikatu do ich magazynów zaufanych.\n'
fi
printf '\nInstalator przygotuje system i wdroży OCS 3.0. Kontynuować? [t/N] '
IFS= read -r confirm || fail 'Przerwano.'
[[ $confirm == t || $confirm == T || $confirm == tak || $confirm == TAK || $confirm == y || $confirm == Y ]] || fail 'Instalacja anulowana.'

stage='instalacja narzędzi bazowych z repozytorium Debiana'
bootstrap_packages=()
for package in ca-certificates curl gpg; do
    is_installed "$package" || bootstrap_packages+=("$package")
done
if (( ${#bootstrap_packages[@]} )); then
    apt-get update
    apt-get install -y --no-remove "${bootstrap_packages[@]}"
fi

stage='repozytorium OCS Inventory'
install -d -o root -g root -m 0755 /usr/share/keyrings
key_tmp=$(mktemp)
trap 'rm -f -- "$key_tmp"' EXIT
curl -fsSL "$OCS_KEY_URL" -o "$key_tmp" || fail 'Nie udało się pobrać klucza repozytorium OCS.'
gpg --dearmor --yes -o "$OCS_KEYRING" "$key_tmp"
chmod 0644 "$OCS_KEYRING"
printf 'deb [signed-by=%s] https://deb-v3.ocsinventory-ng.org/ %s main\n' "$OCS_KEYRING" "$VERSION_CODENAME" > "$OCS_SOURCE_FILE"
chmod 0644 "$OCS_SOURCE_FILE"
apt-get update

stage='instalacja brakujących pakietów'
packages=(ca-certificates curl gpg openssl postgresql postgresql-contrib cron)
ocs_package_version=$(apt-cache madison ocsinventory-server | awk '$3 ~ /^3[.]0[.]/ { print $3; exit }')
[[ -n $ocs_package_version ]] || fail 'Repozytorium nie udostępnia pakietu OCS 3.0.x; przerwano przed instalacją pakietów.'
packages+=("ocsinventory-server=$ocs_package_version")
if [[ $install_snmp == yes ]]; then packages+=(ocsinventory-snmp-scanner); fi
apt-get install -y "${packages[@]}"

if [[ $generate_self_signed == yes ]]; then
    stage='generowanie samopodpisanego certyfikatu testowego'
    cert_dir=$(dirname "$cert_file")
    key_dir=$(dirname "$key_file")
    [[ -d $cert_dir ]] || install -d -o root -g root -m 0755 "$cert_dir"
    [[ -d $key_dir ]] || install -d -o root -g root -m 0700 "$key_dir"
    openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 365 \
        -keyout "$key_file" -out "$cert_file" -subj "/CN=$frontend_fqdn" \
        -addext "subjectAltName=DNS:$frontend_fqdn,DNS:$api_fqdn"
    chown root:root "$cert_file" "$key_file"
    chmod 0644 "$cert_file"
    chmod 0600 "$key_file"
fi
validate_tls_certificate

stage='walidacja konfiguracji Nginx'
[[ -d /usr/share/ocsinventory-frontend ]] || fail 'Nie znaleziono katalogu plików frontendu OCS.'
[[ -f /etc/nginx/sites-available/ocsinventory-backend ]] || fail 'Nie znaleziono konfiguracji Nginx backendu OCS.'
for enabled in /etc/nginx/sites-enabled/*; do
    [[ -e $enabled || -L $enabled ]] || continue
    target=$(readlink -f -- "$enabled" 2>/dev/null || true)
    case "$target" in
        /etc/nginx/sites-available/default|/etc/nginx/sites-available/ocsinventory-frontend|/etc/nginx/sites-available/ocsinventory-backend) ;;
        *) fail "Wykryto inną aktywną witrynę Nginx ($enabled). Skrypt nie nadpisze istniejącej konfiguracji." ;;
    esac
done

stage='lokalna baza PostgreSQL'
systemctl enable --now postgresql
if runuser -u postgres -- psql -Atqc "SELECT 1 FROM pg_database WHERE datname='$DB_NAME'" postgres | grep -qx 1; then
    fail "Baza $DB_NAME już istnieje; nie zmieniono jej zawartości."
fi
if runuser -u postgres -- psql -Atqc "SELECT 1 FROM pg_roles WHERE rolname='$DB_USER'" postgres | grep -qx 1; then
    fail "Rola PostgreSQL $DB_USER już istnieje; nie zmieniono jej uprawnień."
fi
db_password=$(openssl rand -hex 32)
runuser -u postgres -- psql -v ON_ERROR_STOP=1 postgres <<SQL
CREATE ROLE $DB_USER WITH LOGIN PASSWORD '$db_password';
CREATE DATABASE $DB_NAME OWNER $DB_USER;
GRANT ALL PRIVILEGES ON DATABASE $DB_NAME TO $DB_USER;
SQL
runuser -u postgres -- psql -v ON_ERROR_STOP=1 "$DB_NAME" <<SQL
GRANT USAGE, CREATE ON SCHEMA public TO $DB_USER;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO $DB_USER;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO $DB_USER;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON FUNCTIONS TO $DB_USER;
SQL
install -d -o root -g root -m 0700 /root/.pgpass.d
pgpass_file='/root/.pgpass.d/ocsinventory'
printf '%s:%s:%s:%s:%s\n' "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_USER" "$db_password" > "$pgpass_file"
chown root:root "$pgpass_file"
chmod 0600 "$pgpass_file"

stage='konfiguracja backendu i migracja schematu OCS'
[[ -x /usr/share/ocsinventory-backend/tools/configure-ocsinventory-backend.sh ]] || fail 'Nie znaleziono oficjalnego konfiguratora backendu OCS.'
printf '1\n%s\n%s\n%s\n%s\n%s\n' "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_USER" "$db_password" \
    | /usr/share/ocsinventory-backend/tools/configure-ocsinventory-backend.sh
unset db_password

stage='kontrola sterownika PostgreSQL w venv OCS'
[[ -x $OCS_BACKEND_PYTHON ]] || fail "Nie znaleziono interpretera venv backendu OCS: $OCS_BACKEND_PYTHON"
if psycopg_driver_healthy; then
    printf 'Sterownik PostgreSQL w venv OCS działa i udostępnia __version__.\n'
else
    printf 'Sterownik PostgreSQL w venv OCS jest uszkodzony lub niekompletny; wymuszam jego reinstalację.\n'
    if ! "$OCS_BACKEND_PYTHON" -m pip install \
        --force-reinstall --no-cache-dir 'psycopg2-binary>=2.9.9'; then
        fail 'Nie udało się ponownie zainstalować psycopg2-binary w venv backendu OCS.'
    fi
    psycopg_driver_healthy || fail 'Kontrola psycopg2 nadal nie przechodzi po wymuszonej reinstalacji.'
    printf 'Sterownik PostgreSQL został ponownie zainstalowany i przechodzi kontrolę importu.\n'
fi

stage='konfiguracja HTTPS, nazw DNS i API'
backend_conf='/etc/nginx/sites-available/ocsinventory-backend'
backend_backup="${backend_conf}.pre-ocs-deploy.$(date +%Y%m%d%H%M%S)"
cp -a -- "$backend_conf" "$backend_backup"
python3 - "$backend_conf" "$api_fqdn" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
if s.count('listen 8081;') != 1:
    raise SystemExit('Konfiguracja backendu nie zawiera dokładnie jednego "listen 8081;"; zachowano oryginał.')
s = s.replace('listen 8081;', 'listen 127.0.0.1:8081;', 1)
if s.count('server_name _;') != 1:
    raise SystemExit('Nie znaleziono oczekiwanego server_name w konfiguracji backendu; zachowano oryginał.')
s = s.replace('server_name _;', 'server_name ' + sys.argv[2] + ';', 1)
p.write_text(s)
PY

site_tmp=$(mktemp /etc/nginx/sites-available/.ocs-inventory.XXXXXXXX)
cat > "$site_tmp" <<NGINX
server {
    listen 80;
    listen [::]:80;
    server_name $frontend_fqdn $api_fqdn;
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name $frontend_fqdn;
    ssl_certificate $cert_file;
    ssl_certificate_key $key_file;
    ssl_protocols TLSv1.2 TLSv1.3;
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;
    root /usr/share/ocsinventory-frontend;
    index index.html;
    location / {
        try_files \$uri \$uri/ /index.html;
    }
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name $api_fqdn;
    ssl_certificate $cert_file;
    ssl_certificate_key $key_file;
    ssl_protocols TLSv1.2 TLSv1.3;
    add_header X-Content-Type-Options nosniff always;
    location / {
        proxy_pass http://127.0.0.1:8081;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
    }
}
NGINX
install -o root -g root -m 0644 "$site_tmp" /etc/nginx/sites-available/ocs-inventory
rm -f -- "$site_tmp"
for site in default ocsinventory-frontend; do
    link="/etc/nginx/sites-enabled/$site"
    if [[ -L $link ]]; then
        target=$(readlink -f -- "$link" 2>/dev/null || true)
        [[ $target == "/etc/nginx/sites-available/$site" ]] && unlink -- "$link"
    elif [[ -e $link ]]; then
        fail "Nieoczekiwany plik $link; nie zostanie usunięty."
    fi
done
ln -sfn /etc/nginx/sites-available/ocs-inventory /etc/nginx/sites-enabled/ocs-inventory
python3 - "$frontend_fqdn" "$api_fqdn" <<'PY'
import json, pathlib, sys, tempfile, os
p = pathlib.Path('/usr/share/ocsinventory-frontend/config/config.json')
data = json.loads(p.read_text())
data['BACKEND_API_ROUTE'] = 'https://' + sys.argv[2] + '/'
fd, tmp = tempfile.mkstemp(prefix='.config.json.', dir=str(p.parent), text=True)
try:
    with os.fdopen(fd, 'w') as f:
        json.dump(data, f, indent=2)
        f.write('\n')
    os.chmod(tmp, p.stat().st_mode & 0o777)
    os.chown(tmp, p.stat().st_uid, p.stat().st_gid)
    os.replace(tmp, p)
finally:
    if os.path.exists(tmp): os.unlink(tmp)
PY
env_file='/usr/share/ocsinventory-backend/.env'
[[ -f $env_file ]] || fail "Nie znaleziono konfiguracji backendu $env_file."
if grep -q '^FRONTEND_REDIRECT=' "$env_file"; then
    sed -i "s|^FRONTEND_REDIRECT=.*|FRONTEND_REDIRECT='https://$frontend_fqdn'|" "$env_file"
else
    printf "\nFRONTEND_REDIRECT='https://%s'\n" "$frontend_fqdn" >> "$env_file"
fi
nginx -t
systemctl enable --now nginx
systemctl restart uwsgi
systemctl reload nginx
check_api_endpoint

stage='harmonogram kopii bazy'
install -d -o root -g root -m 0700 "$backup_dir"

backup_tmp=$(mktemp)
cat > "$backup_tmp" <<'BACKUP'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
readonly backup_dir='@@BACKUP_DIR@@'
readonly pgpass_file='/root/.pgpass.d/ocsinventory'
readonly database='ocsdb'
readonly log_file='/var/log/ocsinventory-db-backup.log'
export PGPASSFILE="$pgpass_file"
exec >>"$log_file" 2>&1
printf '[%s] Rozpoczynam kopię bazy %s.\n' "$(date --iso-8601=seconds)" "$database"
stamp=$(date +%Y%m%d-%H%M%S)
tmp=$(mktemp "$backup_dir/.ocsdb-$stamp.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
pg_dump --host=127.0.0.1 --port=5432 --username=ocsuser --format=custom --compress=6 --no-owner --file="$tmp" "$database"
pg_restore --list "$tmp" >/dev/null
chmod 0600 "$tmp"
mv -fT -- "$tmp" "$backup_dir/ocsdb-$stamp.dump"
trap - EXIT
find "$backup_dir" -maxdepth 1 -type f -name 'ocsdb-*.dump' -mtime +13 -delete
printf '[%s] Kopia zapisana; retencja: 14 dni.\n' "$(date --iso-8601=seconds)"
BACKUP
sed -i "s|@@BACKUP_DIR@@|$backup_dir|" "$backup_tmp"
install -o root -g root -m 0700 "$backup_tmp" "$BACKUP_JOB"
rm -f -- "$backup_tmp"
cat > "$BACKUP_CRON" <<CRON
CRON_TZ=Europe/Warsaw
0 6 * * * root $BACKUP_JOB
CRON
chmod 0644 "$BACKUP_CRON"
systemctl enable --now cron

stage='kontrola usług'
for service in postgresql nginx uwsgi cron; do
    systemctl is-active --quiet "$service" || fail "Usługa $service nie działa; sprawdź journalctl -u $service."
done

installed_ocs_version=$(dpkg-query -W -f='${Version}' ocsinventory-server)
printf '\nZainstalowano OCS Inventory (pakiet %s).\n' "$installed_ocs_version"
printf 'Panel: https://%s/\nAPI dla agentów i konsoli: https://%s/\n' "$frontend_fqdn" "$api_fqdn"
printf 'Baza: PostgreSQL lokalnie (%s); dane połączenia zapisane w konfiguracji backendu OCS.\n' "$DB_NAME"
printf 'Kopia DB: %s, codziennie 06:00 Europe/Warsaw, retencja 14 dni. Całą VM kopiuje Veeam.\n' "$backup_dir"
printf 'Nginx udostępnia tylko HTTPS na 443 i przekierowuje HTTP na HTTPS. Backend 8081 jest związany z localhost.\n'
if [[ $install_snmp == yes ]]; then
    printf '\nZainstalowano pakiet SNMP Scanner. Uzupełnij jego zakresy i dane SNMP zgodnie z VLAN-ami klienta.\n'
fi
printf '\nUtwórz pierwsze konto administratora OCS zgodnie z kreatorem 3.0, a następnie osobne konto wdrożeniowe z ograniczonym profilem.\n'
printf 'Do agentów kieruj endpoint API: https://%s/\n' "$api_fqdn"
printf 'Wymagane rekordy DNS obu nazw muszą wskazywać na tę VM. Dopuść z sieci zarządzającej TCP/443; nie otwieraj PostgreSQL na sieć.\n'
