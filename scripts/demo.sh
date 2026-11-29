#!/usr/bin/env bash
set -euo pipefail
: "${DATABASE_URL:?Укажите DATABASE_URL}"
cd "$(dirname "$0")/.."
for role in DEAN TEACHER STUDENT OTHER; do
    name=DEMO_${role}_PASSWORD
    if [[ -z ${!name-} ]]; then
        printf -v "$name" '%s' "$(openssl rand -hex 12)"
    fi
    export "$name"
done
psql -X -q -v ON_ERROR_STOP=1 -d "$DATABASE_URL" -f db/03_demo.sql
printf 'Демонстрационные учётные записи\n'
printf 'dean      %s\nteacher   %s\nstudent   %s\nteacher2  %s\n' \
    "$DEMO_DEAN_PASSWORD" "$DEMO_TEACHER_PASSWORD" "$DEMO_STUDENT_PASSWORD" "$DEMO_OTHER_PASSWORD"
