\getenv dean_password DEMO_DEAN_PASSWORD
\getenv teacher_password DEMO_TEACHER_PASSWORD
\getenv student_password DEMO_STUDENT_PASSWORD
\getenv other_password DEMO_OTHER_PASSWORD
BEGIN;
INSERT INTO specialties(code,name) VALUES
    ('09.03.03','Прикладная информатика'), ('09.03.02','Информационные системы и технологии');
INSERT INTO disciplines(name) VALUES
    ('Базы данных'), ('Дискретная математика'), ('Программирование'),
    ('Английский язык'), ('Веб-технологии'), ('Информационная безопасность');
INSERT INTO plans(specialty_id,name) VALUES (1,'Прикладная информатика · 2025'),(2,'Информационные системы · 2025');
INSERT INTO plan_items(plan_id,discipline_id,semester,hours,assessment_id) VALUES
    (1,1,1,72,'exam'), (1,2,1,108,'exam'), (1,3,1,144,'graded_pass'),
    (1,4,1,72,'pass'), (1,5,2,108,'graded_pass'), (1,1,2,108,'pass'),
    (2,1,1,108,'graded_pass'), (2,6,2,72,'pass');
INSERT INTO student_groups(name,plan_id) VALUES ('251-361',1),('251-362',1),('251-371',2);
INSERT INTO students(last_name,first_name,patronymic,admission_year,form_id,group_id,plan_id,status) VALUES
    ('Волкова','Анна','Дмитриевна',2025,'full_time',1,1,'active'),
    ('Миронов','Илья','Алексеевич',2025,'full_time',1,1,'active'),
    ('Лебедева','Мария','Павловна',2025,'evening',2,1,'active'),
    ('Орлов','Денис',NULL,2025,'distance',3,2,'active'),
    ('Соколова','Елена','Игоревна',2025,'full_time',1,1,'archived');
INSERT INTO users(username,password_hash,role,student_id,can_correct) VALUES
    ('dean',crypt(:'dean_password',gen_salt('bf',10)),'dean',NULL,true),
    ('teacher',crypt(:'teacher_password',gen_salt('bf',10)),'teacher',NULL,false),
    ('student',crypt(:'student_password',gen_salt('bf',10)),'student',1,false),
    ('teacher2',crypt(:'other_password',gen_salt('bf',10)),'teacher',NULL,false);
INSERT INTO teaching_assignments(teacher_id,group_id,plan_id,item_id,discipline_id,semester,assessment_id,hours)
SELECT t.teacher_id,t.group_id,i.plan_id,i.id,i.discipline_id,i.semester,i.assessment_id,i.hours
FROM (VALUES (2,1,1),(2,1,2),(2,1,3),(2,1,4),(2,1,5),(2,1,6),(4,3,7)) AS t(teacher_id,group_id,item_id)
JOIN plan_items i ON i.id=t.item_id;
SELECT open_sheet(2,1,1,2025);
SELECT open_sheet(2,1,2,2025);
SELECT open_sheet(2,1,3,2025);
SELECT open_sheet(2,1,4,2025);
SELECT open_sheet(2,1,5,2025);
SELECT open_sheet(4,3,7,2025);
CALL save_grade(2,1,1,'5',NULL);
CALL save_grade(2,1,2,'2',NULL);
CALL close_sheet(2,1);
CALL save_grade(2,2,1,'4',NULL);
CALL save_grade(2,2,2,'2',NULL);
CALL save_grade(2,3,1,'5',NULL);
CALL save_grade(2,3,2,'2',NULL);
CALL save_grade(2,4,1,'зачтено',NULL);
CALL save_grade(2,4,2,'не зачтено',NULL);
CALL save_grade(4,6,4,'4',NULL);
COMMIT;
