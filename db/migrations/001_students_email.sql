-- ЛР8. Миграция 001: e-mail студента.
-- Применяется к уже работающим базам (test, stage, prod), где скрипты db/01–03 уже выполнены.
-- Новые базы получают это поле сразу из db/01_schema.sql.
-- Ограничиваем время ожидания блокировок, чтобы миграция не «повесила» работающее приложение.
SET lock_timeout = '5s';
SET statement_timeout = '5min';

ALTER TABLE students ADD COLUMN IF NOT EXISTS email text;

-- CONCURRENTLY: индекс строится без блокировки записи в таблицу students.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS students_email_idx ON students(email);
