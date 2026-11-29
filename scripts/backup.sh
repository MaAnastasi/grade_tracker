#!/usr/bin/env bash
set -euo pipefail
: "${DATABASE_URL:?Укажите DATABASE_URL}"
: "${BACKUP_DIR:?Укажите отдельный каталог BACKUP_DIR}"
umask 077
project="$(cd "$(dirname "$0")/.." && pwd -P)"
destination="$(realpath -m -- "$BACKUP_DIR")"
case "$destination/" in
    "$project/"*) printf 'Выберите каталог вне проекта.\n' >&2; exit 1 ;;
esac
mkdir -p -m 700 -- "$destination"
if [[ ! -O "$destination" || $(stat -c '%a' -- "$destination") != 700 ]]; then
    printf 'Каталог копий должен принадлежать оператору и иметь права 700.\n' >&2
    exit 1
fi
pending="$(mktemp -- "$destination/.grade-tracker-XXXXXXXX")"
trap 'rm -f -- "$pending"' EXIT
pg_dump --format=custom --no-owner --no-acl --no-password \
    --exclude-table-data=public.sessions --exclude-table-data=public.login_attempts \
    --file="$pending" --dbname="$DATABASE_URL"
pg_restore --list "$pending" >/dev/null
result="$destination/grade-tracker-$(date -u +%Y%m%dT%H%M%SZ)-${pending##*-}.dump"
mv -- "$pending" "$result"
printf '%s\n' "$result"
