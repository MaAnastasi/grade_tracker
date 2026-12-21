#!/bin/sh
# ЛР8. Сверка схем двух баз PostgreSQL и перенос отличий с помощью Liquibase.
# Эталон (REF) -> целевая база (TARGET):
#   sh deploy/db-sync.sh stage   TEST  -> STAGE (конфигурация Build, ветка dev)
#   sh deploy/db-sync.sh prod    STAGE -> PROD  (конфигурация Deploy PROD)
# Переменные окружения (задаются в TeamCity):
#   REF_URL, TARGET_URL          — JDBC-адреса баз, например jdbc:postgresql://192.168.64.202:15432/grade_tracker
#   REF_PASSWORD, TARGET_PASSWORD — пароли пользователя grade_app (параметры типа Password)
# Liquibase запускается в контейнере liquibase:4.33 (в образ 4.x уже входит драйвер PostgreSQL).
set -eu
NAME="${1:?Укажите цель: stage или prod}"
: "${REF_URL:?}" "${TARGET_URL:?}" "${REF_PASSWORD:?}" "${TARGET_PASSWORD:?}"
DB_USER="${DB_USER:-grade_app}"
IMAGE="${LIQUIBASE_IMAGE:-liquibase:4.33}"
OUT="$PWD/reports/liquibase"
# Служебные таблицы Liquibase есть только в базах, куда он уже применял изменения, — их не сравниваем.
EXCLUDE="databasechangelog,databasechangeloglock"
mkdir -p "$OUT"

# Флаги JVM — как у агента TeamCity: без них Java в эмуляции (UTM/QEMU) падает.
liquibase() {
  docker run --rm -u 0 --network host \
    -v "$OUT:/liquibase/changelog" \
    -e JAVA_TOOL_OPTIONS="-XX:-TieredCompilation -XX:+UseSerialGC" \
    -e LIQUIBASE_SHOW_BANNER=false \
    -e LIQUIBASE_COMMAND_USERNAME="$DB_USER" \
    -e LIQUIBASE_COMMAND_PASSWORD="$TARGET_PASSWORD" \
    "$@"
}
with_reference() {
  liquibase -e LIQUIBASE_COMMAND_REFERENCE_USERNAME="$DB_USER" \
            -e LIQUIBASE_COMMAND_REFERENCE_PASSWORD="$REF_PASSWORD" "$@"
}

# Переносим изменения в два прохода: сначала таблицы и столбцы, потом индексы и ключи.
# В одном changelog Liquibase может поставить создание индекса раньше добавления столбца,
# на котором индекс строится (так упала сборка Deploy PROD #34: индекс по students.email раньше столбца email).
STAMP="$(date +%Y%m%d-%H%M%S)"
for PASS in "1-tables:tables,columns,primarykeys,sequences,views" \
            "2-keys:tables,columns,indexes,uniqueconstraints,foreignkeys"; do
  PNAME="${PASS%%:*}"
  TYPES="${PASS#*:}"
  FILE="$NAME-$STAMP-$PNAME.postgresql.sql"
  echo "=== 1. Сверка схем ($TYPES): эталон $REF_URL -> цель $TARGET_URL"
  with_reference "$IMAGE" --search-path=/liquibase \
    diff-changelog --reference-url="$REF_URL" --url="$TARGET_URL" --changelog-file="changelog/$FILE" \
    --diff-types="$TYPES" --exclude-objects="$EXCLUDE"
  if [ -f "$OUT/$FILE" ] && grep -Eq -- '^--[[:space:]]*changeset' "$OUT/$FILE"; then
    echo "=== 2. Найдены отличия ($TYPES), сгенерирован changelog $FILE:"
    cat "$OUT/$FILE"
    echo "=== 3. Применяем изменения к $NAME"
    liquibase "$IMAGE" --search-path=/liquibase \
      update --url="$TARGET_URL" --changelog-file="changelog/$FILE"
  else
    echo "=== 2-3. Отличий нет ($TYPES)"
  fi
done
ls -la "$OUT"

echo "=== 4. Повторная сверка схем"
with_reference "$IMAGE" --search-path=/liquibase diff --reference-url="$REF_URL" --url="$TARGET_URL" \
  --exclude-objects="$EXCLUDE" > "$OUT/$NAME-check.txt"
cat "$OUT/$NAME-check.txt"
# Отсутствующие или лишние объекты после применения — ошибка, сборка падает.
if grep -E '^(Missing|Unexpected) .*\(s\):' "$OUT/$NAME-check.txt" | grep -qv 'NONE'; then
  echo "##teamcity[buildProblem description='Схемы БД $NAME и эталона отличаются']"
  exit 1
fi
echo "=== Схемы совпадают"
