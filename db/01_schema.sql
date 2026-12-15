-- Ограничение ожидания блокировок и времени выполнения (замечание squawk)
SET lock_timeout = '5s';
SET statement_timeout = '5min';
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE study_forms (id text PRIMARY KEY, name text UNIQUE NOT NULL);
INSERT INTO study_forms VALUES
    ('full_time','Очная'), ('evening','Очно-заочная'), ('distance','Заочная');

CREATE TABLE assessment_types (id text PRIMARY KEY, name text UNIQUE NOT NULL);
INSERT INTO assessment_types VALUES
    ('exam','Экзамен'), ('pass','Зачёт'), ('graded_pass','Дифференцированный зачёт');

CREATE TABLE semesters (id smallint PRIMARY KEY CHECK (id BETWEEN 1 AND 12));
INSERT INTO semesters SELECT generate_series(1,12);

CREATE TABLE specialties (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    code text UNIQUE NOT NULL CHECK (btrim(code) <> ''),
    name text NOT NULL CHECK (btrim(name) <> '')
);
CREATE TABLE disciplines (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name text UNIQUE NOT NULL CHECK (btrim(name) <> '')
);
CREATE TABLE plans (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    specialty_id integer NOT NULL REFERENCES specialties,
    name text UNIQUE NOT NULL CHECK (btrim(name) <> '')
);
CREATE TABLE plan_items (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    plan_id integer NOT NULL REFERENCES plans,
    discipline_id integer NOT NULL REFERENCES disciplines,
    semester smallint NOT NULL REFERENCES semesters,
    hours integer NOT NULL CHECK (hours > 0),
    assessment_id text NOT NULL REFERENCES assessment_types,
    UNIQUE (plan_id, discipline_id, semester),
    UNIQUE (id, plan_id, discipline_id, semester, assessment_id, hours)
);
CREATE INDEX plan_items_discipline_idx ON plan_items(discipline_id);
CREATE TABLE student_groups (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name text UNIQUE NOT NULL CHECK (btrim(name) <> ''),
    plan_id integer NOT NULL REFERENCES plans,
    UNIQUE (id, plan_id)
);
CREATE TABLE students (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    last_name text NOT NULL CHECK (btrim(last_name) <> ''),
    first_name text NOT NULL CHECK (btrim(first_name) <> ''),
    patronymic text,
    admission_year integer NOT NULL CHECK (admission_year BETWEEN 1900 AND 9998),
    form_id text NOT NULL REFERENCES study_forms,
    group_id integer NOT NULL,
    plan_id integer NOT NULL,
    status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','archived')),
    email text,
    FOREIGN KEY (group_id, plan_id) REFERENCES student_groups(id, plan_id),
    UNIQUE (id, plan_id)
);
CREATE INDEX students_group_idx ON students(group_id, status);
CREATE INDEX students_form_idx ON students(form_id, status);
CREATE UNIQUE INDEX students_email_idx ON students(email);

CREATE TABLE roles (id text PRIMARY KEY);
INSERT INTO roles VALUES ('dean'), ('teacher'), ('student');

CREATE TABLE users (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username text UNIQUE NOT NULL CHECK (username = lower(btrim(username)) AND username <> ''),
    password_hash text NOT NULL,
    role text NOT NULL REFERENCES roles,
    student_id integer UNIQUE REFERENCES students,
    can_correct boolean NOT NULL DEFAULT false,
    CHECK ((role = 'student') = (student_id IS NOT NULL)),
    CHECK (NOT can_correct OR role = 'dean'),
    UNIQUE (id, role)
);
CREATE TABLE sessions (
    token_hash text PRIMARY KEY,
    user_id integer NOT NULL REFERENCES users ON DELETE CASCADE,
    expires_at timestamptz NOT NULL
);
CREATE INDEX sessions_expiry_idx ON sessions(expires_at);
CREATE TABLE login_attempts (
    source inet PRIMARY KEY,
    failures integer NOT NULL DEFAULT 0,
    expires_at timestamptz NOT NULL DEFAULT now() + interval '15 minutes'
);
CREATE INDEX login_attempts_expiry_idx ON login_attempts(expires_at);

CREATE TABLE teaching_assignments (
    teacher_id integer NOT NULL,
    teacher_role text GENERATED ALWAYS AS ('teacher'::text) STORED,
    group_id integer NOT NULL,
    plan_id integer NOT NULL,
    item_id integer NOT NULL,
    discipline_id integer NOT NULL,
    semester smallint NOT NULL,
    assessment_id text NOT NULL,
    hours integer NOT NULL,
    PRIMARY KEY (teacher_id,group_id,item_id),
    FOREIGN KEY (teacher_id,teacher_role) REFERENCES users(id,role),
    FOREIGN KEY (group_id,plan_id) REFERENCES student_groups(id,plan_id),
    FOREIGN KEY (item_id,plan_id,discipline_id,semester,assessment_id,hours)
        REFERENCES plan_items(id,plan_id,discipline_id,semester,assessment_id,hours) ON UPDATE CASCADE
);
CREATE TABLE sheets (
    id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    group_id integer NOT NULL,
    plan_id integer NOT NULL,
    item_id integer NOT NULL,
    discipline_id integer NOT NULL,
    semester smallint NOT NULL,
    assessment_id text NOT NULL,
    hours integer NOT NULL,
    academic_year integer NOT NULL CHECK (academic_year BETWEEN 1900 AND 9998),
    closed_at timestamptz,
    closed_by integer REFERENCES users,
    FOREIGN KEY (group_id,plan_id) REFERENCES student_groups(id,plan_id),
    FOREIGN KEY (item_id,plan_id,discipline_id,semester,assessment_id,hours)
        REFERENCES plan_items(id,plan_id,discipline_id,semester,assessment_id,hours),
    CHECK ((closed_at IS NULL) = (closed_by IS NULL)),
    UNIQUE (group_id,item_id,academic_year),
    UNIQUE (id,plan_id,discipline_id,semester,assessment_id,academic_year)
);
CREATE TABLE results (
    sheet_id integer NOT NULL,
    student_id integer NOT NULL,
    plan_id integer NOT NULL,
    discipline_id integer NOT NULL,
    semester smallint NOT NULL,
    assessment_id text NOT NULL,
    academic_year integer NOT NULL,
    grade text,
    PRIMARY KEY (sheet_id,student_id),
    FOREIGN KEY (student_id,plan_id) REFERENCES students(id,plan_id),
    FOREIGN KEY (sheet_id,plan_id,discipline_id,semester,assessment_id,academic_year)
        REFERENCES sheets(id,plan_id,discipline_id,semester,assessment_id,academic_year),
    CHECK (grade IS NULL OR
        (assessment_id = 'pass' AND grade IN ('зачтено','не зачтено')) OR
        (assessment_id IN ('exam','graded_pass') AND grade IN ('2','3','4','5'))),
    UNIQUE (student_id,discipline_id,semester,academic_year)
);
CREATE INDEX results_debt_idx ON results(student_id) WHERE grade IN ('2','не зачтено');
CREATE TABLE result_audit (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    actor_id integer NOT NULL REFERENCES users,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    sheet_id integer NOT NULL,
    student_id integer NOT NULL,
    old_grade text,
    new_grade text,
    reason text NOT NULL CHECK (btrim(reason) <> ''),
    FOREIGN KEY (sheet_id,student_id) REFERENCES results
);
CREATE TABLE notifications (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    student_id integer NOT NULL REFERENCES students,
    opened_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    resolved_at timestamptz,
    debt_count integer NOT NULL CHECK (debt_count > 3)
);
CREATE UNIQUE INDEX notifications_active_idx ON notifications(student_id) WHERE resolved_at IS NULL;
CREATE TABLE student_notes (
    id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    student_id integer NOT NULL REFERENCES students,
    author_id integer NOT NULL REFERENCES users,
    note text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX student_notes_student_idx ON student_notes(student_id);
COMMIT;
