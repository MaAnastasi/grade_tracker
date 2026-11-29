#!/usr/bin/env bash
set -euo pipefail
: "${RESTORE_DATABASE_URL:?Укажите подключение к новой отдельной базе}"
if [[ $# != 1 || ! -f $1 ]]; then
    printf 'Использование: scripts/restore.sh ПУТЬ_К_КОПИИ\n' >&2
    exit 1
fi
empty="$(psql -X -w -Aqt -v ON_ERROR_STOP=1 -d "$RESTORE_DATABASE_URL" -c "
    SELECT NOT EXISTS (
        SELECT FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='public' AND c.relkind IN ('r','p','v','m','f','S')
    )")"
if [[ "$empty" != t ]]; then
    printf 'Целевая база уже содержит объекты в схеме public. Создайте пустую базу.\n' >&2
    exit 1
fi
pg_restore --single-transaction --exit-on-error --no-owner --no-acl --no-password \
    --dbname="$RESTORE_DATABASE_URL" -- "$1"
printf 'Копия восстановлена. Выполните контрольные запросы из протокола.\n'
