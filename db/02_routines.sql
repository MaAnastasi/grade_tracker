-- Ограничение ожидания блокировок и времени выполнения (замечание squawk)
SET lock_timeout = '5s';
SET statement_timeout = '5min';
BEGIN;
CREATE FUNCTION count_active_students(p_form text) RETURNS bigint
LANGUAGE sql STABLE AS $$
    SELECT count(*) FROM students WHERE form_id = p_form AND status = 'active';
$$;

CREATE FUNCTION discipline_details(p_discipline integer)
RETURNS TABLE(plan_id integer, plan text, semester smallint, hours integer, assessment text)
LANGUAGE sql STABLE AS $$
    SELECT p.id,p.name,i.semester,i.hours,a.name
    FROM plan_items i JOIN plans p ON p.id=i.plan_id
    JOIN assessment_types a ON a.id=i.assessment_id
    WHERE i.discipline_id=p_discipline ORDER BY p.name,i.semester;
$$;

CREATE FUNCTION average_grade(p_group integer, p_discipline integer, p_year integer)
RETURNS numeric LANGUAGE sql STABLE AS $$
    SELECT round(avg(CASE WHEN r.grade IN ('2','3','4','5') THEN r.grade::integer END),2)
    FROM results r JOIN sheets s ON s.id=r.sheet_id
    WHERE (p_group IS NULL OR s.group_id=p_group)
      AND (p_discipline IS NULL OR r.discipline_id=p_discipline)
      AND (p_year IS NULL OR r.academic_year=p_year);
$$;

CREATE FUNCTION sheet_access(p_actor integer, p_sheet sheets) RETURNS users
LANGUAGE plpgsql STABLE AS $$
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

CREATE FUNCTION open_sheet(p_actor integer,p_group integer,p_item integer,p_year integer)
RETURNS integer LANGUAGE plpgsql AS $$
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

CREATE FUNCTION refresh_debt_notice() RETURNS trigger LANGUAGE plpgsql AS $$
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
CREATE TRIGGER result_debt_notice AFTER INSERT OR UPDATE OF grade ON results
FOR EACH ROW
EXECUTE FUNCTION refresh_debt_notice();

CREATE PROCEDURE save_grade(p_actor integer,p_sheet integer,p_student integer,p_grade text,p_reason text)
LANGUAGE plpgsql AS $$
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

CREATE PROCEDURE close_sheet(p_actor integer,p_sheet integer) LANGUAGE plpgsql AS $$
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
COMMIT;
