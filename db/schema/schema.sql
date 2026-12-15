--
-- PostgreSQL database dump
--

\restrict ss5YLckW5m9UGgVgdmewNmPCZwdKnx9Y1nfQh3HIc9PNOPnNvJeqVdShJQdyzvo

-- Dumped from database version 16.16 (Debian 16.16-1.pgdg13+1)
-- Dumped by pg_dump version 16.16 (Debian 16.16-1.pgdg13+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: average_grade(integer, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.average_grade(p_group integer, p_discipline integer, p_year integer) RETURNS numeric
    LANGUAGE sql STABLE
    AS $$
    SELECT round(avg(CASE WHEN r.grade IN ('2','3','4','5') THEN r.grade::integer END),2)
    FROM results r JOIN sheets s ON s.id=r.sheet_id
    WHERE (p_group IS NULL OR s.group_id=p_group)
      AND (p_discipline IS NULL OR r.discipline_id=p_discipline)
      AND (p_year IS NULL OR r.academic_year=p_year);
$$;


--
-- Name: close_sheet(integer, integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.close_sheet(IN p_actor integer, IN p_sheet integer)
    LANGUAGE plpgsql
    AS $$
DECLARE sheet sheets;
BEGIN
    SELECT * INTO sheet FROM sheets WHERE id=p_sheet FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='GT404', MESSAGE='Ведомость не найдена.';
    END IF;
    PERFORM sheet_access(p_actor,sheet);
    IF sheet.closed_at IS NOT NULL THEN RETURN; END IF;
    INSERT INTO results(sheet_id,student_id,plan_id,discipline_id,semester,assessment_id,academic_year)
    SELECT sheet.id,id,plan_id,sheet.discipline_id,sheet.semester,sheet.assessment_id,sheet.academic_year
    FROM students WHERE group_id=sheet.group_id AND status='active'
    ON CONFLICT (sheet_id,student_id) DO NOTHING;
    IF NOT EXISTS (SELECT FROM results WHERE sheet_id=p_sheet) OR EXISTS (
        SELECT FROM results WHERE sheet_id=p_sheet AND grade IS NULL
    ) THEN
        RAISE EXCEPTION USING ERRCODE='GT422', MESSAGE='Заполните результаты всех студентов перед закрытием ведомости.';
    END IF;
    UPDATE sheets SET closed_at=clock_timestamp(),closed_by=p_actor WHERE id=p_sheet;
END;
$$;


--
-- Name: count_active_students(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.count_active_students(p_form text) RETURNS bigint
    LANGUAGE sql STABLE
    AS $$
    SELECT count(*) FROM students WHERE form_id = p_form AND status = 'active';
$$;


--
-- Name: discipline_details(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.discipline_details(p_discipline integer) RETURNS TABLE(plan_id integer, plan text, semester smallint, hours integer, assessment text)
    LANGUAGE sql STABLE
    AS $$
    SELECT p.id,p.name,i.semester,i.hours,a.name
    FROM plan_items i JOIN plans p ON p.id=i.plan_id
    JOIN assessment_types a ON a.id=i.assessment_id
    WHERE i.discipline_id=p_discipline ORDER BY p.name,i.semester;
$$;


--
-- Name: open_sheet(integer, integer, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.open_sheet(p_actor integer, p_group integer, p_item integer, p_year integer) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE new_sheet sheets;
BEGIN
    SELECT g.id,g.plan_id,i.id,i.discipline_id,i.semester,i.assessment_id,i.hours,p_year
      INTO new_sheet.group_id,new_sheet.plan_id,new_sheet.item_id,new_sheet.discipline_id,
           new_sheet.semester,new_sheet.assessment_id,new_sheet.hours,new_sheet.academic_year
    FROM student_groups g JOIN plan_items i ON i.plan_id=g.plan_id
    WHERE g.id=p_group AND i.id=p_item;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='GT422', MESSAGE='Выберите дисциплину и семестр из учебного плана группы.';
    END IF;
    PERFORM sheet_access(p_actor,new_sheet);
    INSERT INTO sheets(group_id,plan_id,item_id,discipline_id,semester,assessment_id,hours,academic_year)
    VALUES (p_group,new_sheet.plan_id,p_item,new_sheet.discipline_id,new_sheet.semester,
        new_sheet.assessment_id,new_sheet.hours,p_year)
    RETURNING id INTO new_sheet.id;
    INSERT INTO results(sheet_id,student_id,plan_id,discipline_id,semester,assessment_id,academic_year)
    SELECT new_sheet.id,id,plan_id,new_sheet.discipline_id,new_sheet.semester,
        new_sheet.assessment_id,p_year
    FROM students WHERE group_id=p_group AND plan_id=new_sheet.plan_id AND status='active';
    RETURN new_sheet.id;
END;
$$;


--
-- Name: refresh_debt_notice(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refresh_debt_notice() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE debts integer;
BEGIN
    IF TG_OP = 'INSERT' AND NEW.grade IS NULL THEN RETURN NEW; END IF;
    SELECT count(*) INTO debts FROM results WHERE student_id=NEW.student_id AND grade IN ('2','не зачтено');
    IF debts>3 THEN
        INSERT INTO notifications(student_id,debt_count) VALUES (NEW.student_id,debts)
        ON CONFLICT (student_id) WHERE resolved_at IS NULL
        DO UPDATE SET debt_count=EXCLUDED.debt_count WHERE notifications.debt_count<>EXCLUDED.debt_count;
    ELSE
        UPDATE notifications SET resolved_at=clock_timestamp()
        WHERE student_id=NEW.student_id AND resolved_at IS NULL;
    END IF;
    RETURN NEW;
END;
$$;


--
-- Name: save_grade(integer, integer, integer, text, text); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.save_grade(IN p_actor integer, IN p_sheet integer, IN p_student integer, IN p_grade text, IN p_reason text)
    LANGUAGE plpgsql
    AS $$
DECLARE sheet sheets; actor users; person students; previous text;
BEGIN
    SELECT * INTO sheet FROM sheets WHERE id=p_sheet FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='GT404', MESSAGE='Ведомость не найдена.';
    END IF;
    actor := sheet_access(p_actor,sheet);
    IF sheet.closed_at IS NOT NULL AND NOT actor.can_correct THEN
        RAISE EXCEPTION USING ERRCODE='GT403', MESSAGE='Ведомость закрыта. Для исправления обратитесь в деканат.';
    END IF;
    IF p_grade IS NOT NULL AND NOT (
        (sheet.assessment_id='pass' AND p_grade IN ('зачтено','не зачтено')) OR
        (sheet.assessment_id<>'pass' AND p_grade IN ('2','3','4','5'))
    ) THEN
        RAISE EXCEPTION USING ERRCODE='GT422', MESSAGE=CASE WHEN sheet.assessment_id='pass'
            THEN 'Выберите «зачтено» или «не зачтено».'
            ELSE 'Введите целую оценку от 2 до 5.' END;
    END IF;
    IF sheet.closed_at IS NOT NULL AND p_grade IS NULL THEN
        RAISE EXCEPTION USING ERRCODE='GT422', MESSAGE='В закрытой ведомости укажите итоговый результат.';
    END IF;
    SELECT * INTO person FROM students WHERE id=p_student FOR UPDATE;
    IF NOT FOUND OR person.plan_id<>sheet.plan_id THEN
        RAISE EXCEPTION USING ERRCODE='GT422', MESSAGE='Дисциплина отсутствует в плане студента для этого семестра. Проверьте группу и план.';
    END IF;
    SELECT grade INTO previous FROM results WHERE sheet_id=p_sheet AND student_id=p_student;
    IF NOT FOUND THEN
        IF sheet.closed_at IS NOT NULL OR person.group_id<>sheet.group_id OR person.status<>'active' THEN
            RAISE EXCEPTION USING ERRCODE='GT422', MESSAGE='Студент отсутствует в списке ведомости. Проверьте группу и статус.';
        END IF;
        INSERT INTO results(sheet_id,student_id,plan_id,discipline_id,semester,assessment_id,academic_year)
        VALUES (p_sheet,p_student,sheet.plan_id,sheet.discipline_id,sheet.semester,sheet.assessment_id,sheet.academic_year);
    END IF;
    IF previous IS NOT DISTINCT FROM p_grade THEN RETURN; END IF;
    IF (actor.role='dean' OR previous IS NOT NULL) AND nullif(btrim(p_reason),'') IS NULL THEN
        RAISE EXCEPTION USING ERRCODE='GT422', MESSAGE='Укажите причину внесения или исправления результата.';
    END IF;
    UPDATE results SET grade=p_grade WHERE sheet_id=p_sheet AND student_id=p_student;
    INSERT INTO result_audit(actor_id,sheet_id,student_id,old_grade,new_grade,reason)
    VALUES(p_actor,p_sheet,p_student,previous,p_grade,coalesce(nullif(btrim(p_reason),''),'Первичный ввод'));
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: sheets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sheets (
    id integer NOT NULL,
    group_id integer NOT NULL,
    plan_id integer NOT NULL,
    item_id integer NOT NULL,
    discipline_id integer NOT NULL,
    semester smallint NOT NULL,
    assessment_id text NOT NULL,
    hours integer NOT NULL,
    academic_year integer NOT NULL,
    closed_at timestamp with time zone,
    closed_by integer,
    CONSTRAINT sheets_academic_year_check CHECK (((academic_year >= 1900) AND (academic_year <= 9998))),
    CONSTRAINT sheets_check CHECK (((closed_at IS NULL) = (closed_by IS NULL)))
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id integer NOT NULL,
    username text NOT NULL,
    password_hash text NOT NULL,
    role text NOT NULL,
    student_id integer,
    can_correct boolean DEFAULT false NOT NULL,
    CONSTRAINT users_check CHECK (((role = 'student'::text) = (student_id IS NOT NULL))),
    CONSTRAINT users_check1 CHECK (((NOT can_correct) OR (role = 'dean'::text))),
    CONSTRAINT users_username_check CHECK (((username = lower(btrim(username))) AND (username <> ''::text)))
);


--
-- Name: sheet_access(integer, public.sheets); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sheet_access(p_actor integer, p_sheet public.sheets) RETURNS public.users
    LANGUAGE plpgsql STABLE
    AS $$
DECLARE actor users;
BEGIN
    SELECT * INTO actor FROM users WHERE id=p_actor;
    IF actor.id IS NULL OR actor.role NOT IN ('dean','teacher') OR
       (actor.role='teacher' AND NOT EXISTS (
           SELECT FROM teaching_assignments a
           WHERE (a.teacher_id,a.group_id,a.item_id)=(p_actor,p_sheet.group_id,p_sheet.item_id)
       )) THEN
        RAISE EXCEPTION USING ERRCODE='GT403', MESSAGE='Ведомость недоступна для изменения.';
    END IF;
    RETURN actor;
END;
$$;


--
-- Name: assessment_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.assessment_types (
    id text NOT NULL,
    name text NOT NULL
);


--
-- Name: disciplines; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.disciplines (
    id integer NOT NULL,
    name text NOT NULL,
    CONSTRAINT disciplines_name_check CHECK ((btrim(name) <> ''::text))
);


--
-- Name: disciplines_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.disciplines ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.disciplines_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: login_attempts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.login_attempts (
    source inet NOT NULL,
    failures integer DEFAULT 0 NOT NULL,
    expires_at timestamp with time zone DEFAULT (now() + '00:15:00'::interval) NOT NULL
);


--
-- Name: notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notifications (
    id bigint NOT NULL,
    student_id integer NOT NULL,
    opened_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    resolved_at timestamp with time zone,
    debt_count integer NOT NULL,
    CONSTRAINT notifications_debt_count_check CHECK ((debt_count > 3))
);


--
-- Name: notifications_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.notifications ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.notifications_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: plan_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plan_items (
    id integer NOT NULL,
    plan_id integer NOT NULL,
    discipline_id integer NOT NULL,
    semester smallint NOT NULL,
    hours integer NOT NULL,
    assessment_id text NOT NULL,
    CONSTRAINT plan_items_hours_check CHECK ((hours > 0))
);


--
-- Name: plan_items_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.plan_items ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.plan_items_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: plans; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plans (
    id integer NOT NULL,
    specialty_id integer NOT NULL,
    name text NOT NULL,
    CONSTRAINT plans_name_check CHECK ((btrim(name) <> ''::text))
);


--
-- Name: plans_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.plans ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.plans_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: result_audit; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.result_audit (
    id bigint NOT NULL,
    actor_id integer NOT NULL,
    changed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    sheet_id integer NOT NULL,
    student_id integer NOT NULL,
    old_grade text,
    new_grade text,
    reason text NOT NULL,
    CONSTRAINT result_audit_reason_check CHECK ((btrim(reason) <> ''::text))
);


--
-- Name: result_audit_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.result_audit ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.result_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: results; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.results (
    sheet_id integer NOT NULL,
    student_id integer NOT NULL,
    plan_id integer NOT NULL,
    discipline_id integer NOT NULL,
    semester smallint NOT NULL,
    assessment_id text NOT NULL,
    academic_year integer NOT NULL,
    grade text,
    CONSTRAINT results_check CHECK (((grade IS NULL) OR ((assessment_id = 'pass'::text) AND (grade = ANY (ARRAY['зачтено'::text, 'не зачтено'::text]))) OR ((assessment_id = ANY (ARRAY['exam'::text, 'graded_pass'::text])) AND (grade = ANY (ARRAY['2'::text, '3'::text, '4'::text, '5'::text])))))
);


--
-- Name: roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.roles (
    id text NOT NULL
);


--
-- Name: semesters; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.semesters (
    id smallint NOT NULL,
    CONSTRAINT semesters_id_check CHECK (((id >= 1) AND (id <= 12)))
);


--
-- Name: sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sessions (
    token_hash text NOT NULL,
    user_id integer NOT NULL,
    expires_at timestamp with time zone NOT NULL
);


--
-- Name: sheets_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.sheets ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.sheets_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: specialties; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.specialties (
    id integer NOT NULL,
    code text NOT NULL,
    name text NOT NULL,
    CONSTRAINT specialties_code_check CHECK ((btrim(code) <> ''::text)),
    CONSTRAINT specialties_name_check CHECK ((btrim(name) <> ''::text))
);


--
-- Name: specialties_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.specialties ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.specialties_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: student_groups; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.student_groups (
    id integer NOT NULL,
    name text NOT NULL,
    plan_id integer NOT NULL,
    CONSTRAINT student_groups_name_check CHECK ((btrim(name) <> ''::text))
);


--
-- Name: student_groups_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.student_groups ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.student_groups_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: student_notes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.student_notes (
    id bigint NOT NULL,
    student_id integer NOT NULL,
    author_id integer NOT NULL,
    note text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: student_notes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.student_notes ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.student_notes_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: students; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.students (
    id integer NOT NULL,
    last_name text NOT NULL,
    first_name text NOT NULL,
    patronymic text,
    admission_year integer NOT NULL,
    form_id text NOT NULL,
    group_id integer NOT NULL,
    plan_id integer NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    email text,
    CONSTRAINT students_admission_year_check CHECK (((admission_year >= 1900) AND (admission_year <= 9998))),
    CONSTRAINT students_first_name_check CHECK ((btrim(first_name) <> ''::text)),
    CONSTRAINT students_last_name_check CHECK ((btrim(last_name) <> ''::text)),
    CONSTRAINT students_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text])))
);


--
-- Name: students_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.students ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.students_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: study_forms; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.study_forms (
    id text NOT NULL,
    name text NOT NULL
);


--
-- Name: teaching_assignments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teaching_assignments (
    teacher_id integer NOT NULL,
    teacher_role text GENERATED ALWAYS AS ('teacher'::text) STORED,
    group_id integer NOT NULL,
    plan_id integer NOT NULL,
    item_id integer NOT NULL,
    discipline_id integer NOT NULL,
    semester smallint NOT NULL,
    assessment_id text NOT NULL,
    hours integer NOT NULL
);


--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.users ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.users_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: assessment_types assessment_types_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.assessment_types
    ADD CONSTRAINT assessment_types_name_key UNIQUE (name);


--
-- Name: assessment_types assessment_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.assessment_types
    ADD CONSTRAINT assessment_types_pkey PRIMARY KEY (id);


--
-- Name: disciplines disciplines_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disciplines
    ADD CONSTRAINT disciplines_name_key UNIQUE (name);


--
-- Name: disciplines disciplines_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disciplines
    ADD CONSTRAINT disciplines_pkey PRIMARY KEY (id);


--
-- Name: login_attempts login_attempts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.login_attempts
    ADD CONSTRAINT login_attempts_pkey PRIMARY KEY (source);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- Name: plan_items plan_items_id_plan_id_discipline_id_semester_assessment_id__key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_items
    ADD CONSTRAINT plan_items_id_plan_id_discipline_id_semester_assessment_id__key UNIQUE (id, plan_id, discipline_id, semester, assessment_id, hours);


--
-- Name: plan_items plan_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_items
    ADD CONSTRAINT plan_items_pkey PRIMARY KEY (id);


--
-- Name: plan_items plan_items_plan_id_discipline_id_semester_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_items
    ADD CONSTRAINT plan_items_plan_id_discipline_id_semester_key UNIQUE (plan_id, discipline_id, semester);


--
-- Name: plans plans_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plans
    ADD CONSTRAINT plans_name_key UNIQUE (name);


--
-- Name: plans plans_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plans
    ADD CONSTRAINT plans_pkey PRIMARY KEY (id);


--
-- Name: result_audit result_audit_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.result_audit
    ADD CONSTRAINT result_audit_pkey PRIMARY KEY (id);


--
-- Name: results results_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.results
    ADD CONSTRAINT results_pkey PRIMARY KEY (sheet_id, student_id);


--
-- Name: results results_student_id_discipline_id_semester_academic_year_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.results
    ADD CONSTRAINT results_student_id_discipline_id_semester_academic_year_key UNIQUE (student_id, discipline_id, semester, academic_year);


--
-- Name: roles roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (id);


--
-- Name: semesters semesters_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.semesters
    ADD CONSTRAINT semesters_pkey PRIMARY KEY (id);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (token_hash);


--
-- Name: sheets sheets_group_id_item_id_academic_year_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sheets
    ADD CONSTRAINT sheets_group_id_item_id_academic_year_key UNIQUE (group_id, item_id, academic_year);


--
-- Name: sheets sheets_id_plan_id_discipline_id_semester_assessment_id_acad_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sheets
    ADD CONSTRAINT sheets_id_plan_id_discipline_id_semester_assessment_id_acad_key UNIQUE (id, plan_id, discipline_id, semester, assessment_id, academic_year);


--
-- Name: sheets sheets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sheets
    ADD CONSTRAINT sheets_pkey PRIMARY KEY (id);


--
-- Name: specialties specialties_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.specialties
    ADD CONSTRAINT specialties_code_key UNIQUE (code);


--
-- Name: specialties specialties_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.specialties
    ADD CONSTRAINT specialties_pkey PRIMARY KEY (id);


--
-- Name: student_groups student_groups_id_plan_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_groups
    ADD CONSTRAINT student_groups_id_plan_id_key UNIQUE (id, plan_id);


--
-- Name: student_groups student_groups_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_groups
    ADD CONSTRAINT student_groups_name_key UNIQUE (name);


--
-- Name: student_groups student_groups_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_groups
    ADD CONSTRAINT student_groups_pkey PRIMARY KEY (id);


--
-- Name: student_notes student_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_notes
    ADD CONSTRAINT student_notes_pkey PRIMARY KEY (id);


--
-- Name: students students_id_plan_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_id_plan_id_key UNIQUE (id, plan_id);


--
-- Name: students students_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_pkey PRIMARY KEY (id);


--
-- Name: study_forms study_forms_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_forms
    ADD CONSTRAINT study_forms_name_key UNIQUE (name);


--
-- Name: study_forms study_forms_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_forms
    ADD CONSTRAINT study_forms_pkey PRIMARY KEY (id);


--
-- Name: teaching_assignments teaching_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teaching_assignments
    ADD CONSTRAINT teaching_assignments_pkey PRIMARY KEY (teacher_id, group_id, item_id);


--
-- Name: users users_id_role_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_id_role_key UNIQUE (id, role);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: users users_student_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_student_id_key UNIQUE (student_id);


--
-- Name: users users_username_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_username_key UNIQUE (username);


--
-- Name: login_attempts_expiry_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX login_attempts_expiry_idx ON public.login_attempts USING btree (expires_at);


--
-- Name: notifications_active_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX notifications_active_idx ON public.notifications USING btree (student_id) WHERE (resolved_at IS NULL);


--
-- Name: plan_items_discipline_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX plan_items_discipline_idx ON public.plan_items USING btree (discipline_id);


--
-- Name: results_debt_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX results_debt_idx ON public.results USING btree (student_id) WHERE (grade = ANY (ARRAY['2'::text, 'не зачтено'::text]));


--
-- Name: sessions_expiry_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sessions_expiry_idx ON public.sessions USING btree (expires_at);


--
-- Name: student_notes_student_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX student_notes_student_idx ON public.student_notes USING btree (student_id);


--
-- Name: students_email_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX students_email_idx ON public.students USING btree (email);


--
-- Name: students_form_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX students_form_idx ON public.students USING btree (form_id, status);


--
-- Name: students_group_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX students_group_idx ON public.students USING btree (group_id, status);


--
-- Name: results result_debt_notice; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER result_debt_notice AFTER INSERT OR UPDATE OF grade ON public.results FOR EACH ROW EXECUTE FUNCTION public.refresh_debt_notice();


--
-- Name: notifications notifications_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id);


--
-- Name: plan_items plan_items_assessment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_items
    ADD CONSTRAINT plan_items_assessment_id_fkey FOREIGN KEY (assessment_id) REFERENCES public.assessment_types(id);


--
-- Name: plan_items plan_items_discipline_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_items
    ADD CONSTRAINT plan_items_discipline_id_fkey FOREIGN KEY (discipline_id) REFERENCES public.disciplines(id);


--
-- Name: plan_items plan_items_plan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_items
    ADD CONSTRAINT plan_items_plan_id_fkey FOREIGN KEY (plan_id) REFERENCES public.plans(id);


--
-- Name: plan_items plan_items_semester_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_items
    ADD CONSTRAINT plan_items_semester_fkey FOREIGN KEY (semester) REFERENCES public.semesters(id);


--
-- Name: plans plans_specialty_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plans
    ADD CONSTRAINT plans_specialty_id_fkey FOREIGN KEY (specialty_id) REFERENCES public.specialties(id);


--
-- Name: result_audit result_audit_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.result_audit
    ADD CONSTRAINT result_audit_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(id);


--
-- Name: result_audit result_audit_sheet_id_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.result_audit
    ADD CONSTRAINT result_audit_sheet_id_student_id_fkey FOREIGN KEY (sheet_id, student_id) REFERENCES public.results(sheet_id, student_id);


--
-- Name: results results_sheet_id_plan_id_discipline_id_semester_assessment_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.results
    ADD CONSTRAINT results_sheet_id_plan_id_discipline_id_semester_assessment_fkey FOREIGN KEY (sheet_id, plan_id, discipline_id, semester, assessment_id, academic_year) REFERENCES public.sheets(id, plan_id, discipline_id, semester, assessment_id, academic_year);


--
-- Name: results results_student_id_plan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.results
    ADD CONSTRAINT results_student_id_plan_id_fkey FOREIGN KEY (student_id, plan_id) REFERENCES public.students(id, plan_id);


--
-- Name: sessions sessions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: sheets sheets_closed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sheets
    ADD CONSTRAINT sheets_closed_by_fkey FOREIGN KEY (closed_by) REFERENCES public.users(id);


--
-- Name: sheets sheets_group_id_plan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sheets
    ADD CONSTRAINT sheets_group_id_plan_id_fkey FOREIGN KEY (group_id, plan_id) REFERENCES public.student_groups(id, plan_id);


--
-- Name: sheets sheets_item_id_plan_id_discipline_id_semester_assessment_i_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sheets
    ADD CONSTRAINT sheets_item_id_plan_id_discipline_id_semester_assessment_i_fkey FOREIGN KEY (item_id, plan_id, discipline_id, semester, assessment_id, hours) REFERENCES public.plan_items(id, plan_id, discipline_id, semester, assessment_id, hours);


--
-- Name: student_groups student_groups_plan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_groups
    ADD CONSTRAINT student_groups_plan_id_fkey FOREIGN KEY (plan_id) REFERENCES public.plans(id);


--
-- Name: student_notes student_notes_author_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_notes
    ADD CONSTRAINT student_notes_author_id_fkey FOREIGN KEY (author_id) REFERENCES public.users(id);


--
-- Name: student_notes student_notes_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_notes
    ADD CONSTRAINT student_notes_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id);


--
-- Name: students students_form_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_form_id_fkey FOREIGN KEY (form_id) REFERENCES public.study_forms(id);


--
-- Name: students students_group_id_plan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_group_id_plan_id_fkey FOREIGN KEY (group_id, plan_id) REFERENCES public.student_groups(id, plan_id);


--
-- Name: teaching_assignments teaching_assignments_group_id_plan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teaching_assignments
    ADD CONSTRAINT teaching_assignments_group_id_plan_id_fkey FOREIGN KEY (group_id, plan_id) REFERENCES public.student_groups(id, plan_id);


--
-- Name: teaching_assignments teaching_assignments_item_id_plan_id_discipline_id_semeste_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teaching_assignments
    ADD CONSTRAINT teaching_assignments_item_id_plan_id_discipline_id_semeste_fkey FOREIGN KEY (item_id, plan_id, discipline_id, semester, assessment_id, hours) REFERENCES public.plan_items(id, plan_id, discipline_id, semester, assessment_id, hours) ON UPDATE CASCADE;


--
-- Name: teaching_assignments teaching_assignments_teacher_id_teacher_role_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teaching_assignments
    ADD CONSTRAINT teaching_assignments_teacher_id_teacher_role_fkey FOREIGN KEY (teacher_id, teacher_role) REFERENCES public.users(id, role);


--
-- Name: users users_role_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_role_fkey FOREIGN KEY (role) REFERENCES public.roles(id);


--
-- Name: users users_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id);


--
-- PostgreSQL database dump complete
--

\unrestrict ss5YLckW5m9UGgVgdmewNmPCZwdKnx9Y1nfQh3HIc9PNOPnNvJeqVdShJQdyzvo

