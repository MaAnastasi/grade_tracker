#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
config_file="${GRADE_TRACKER_ENV_FILE:-.env}"
if [[ -f "$config_file" || -n "${GRADE_TRACKER_ENV_FILE:-}" ]]; then
    source "$config_file"
fi
: "${DATABASE_URL:?Укажите DATABASE_URL}"
: "${BACKUP_DIR:?Укажите BACKUP_DIR для копирования по завершении сеанса}"
if ! psql -X -w -qAt -v ON_ERROR_STOP=1 -d "$DATABASE_URL" \
    -c "SELECT to_regclass('public.users') IS NOT NULL AND to_regprocedure('public.count_active_students(text)') IS NOT NULL" | grep -qx t; then
    printf 'Проверьте DATABASE_URL в %s, готовность PostgreSQL и наличие схемы GradeTracker.\n' "$config_file" >&2
    exit 1
fi
python_path="${PYTHON_BIN:-app/venv/bin/python}"
server_status=0
"$python_path" -m uvicorn app.main:app --host "${APP_HOST:-127.0.0.1}" --port "${APP_PORT:-8000}" &
server_pid=$!
trap 'kill -TERM "$server_pid" 2>/dev/null || true' INT TERM
wait "$server_pid" || server_status=$?
if kill -0 "$server_pid" 2>/dev/null; then
    wait "$server_pid" || server_status=$?
fi
trap - INT TERM
case "$server_status" in
    0|130|143) scripts/backup.sh ;;
esac
exit "$server_status"
