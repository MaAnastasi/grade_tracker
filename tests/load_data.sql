-- Только для отдельной чистой базы со схемой и процедурами.
\getenv load_password LOAD_PASSWORD
BEGIN;
INSERT INTO specialties(code,name) VALUES ('LOAD','Контрольный набор');
INSERT INTO plans(specialty_id,name) VALUES (1,'Контрольный план');
INSERT INTO disciplines(name) SELECT 'Дисциплина '||i FROM generate_series(1,20) i;
INSERT INTO plan_items(plan_id,discipline_id,semester,hours,assessment_id)
SELECT 1,id,1+mod(id,8),72,'exam' FROM disciplines;
INSERT INTO student_groups(name,plan_id) SELECT 'Группа '||i,1 FROM generate_series(1,20) i;
INSERT INTO students(last_name,first_name,admission_year,form_id,group_id,plan_id)
SELECT 'Студент '||i,'Тестовый',2025,(ARRAY['full_time','evening','distance'])[1+mod(i,3)],1+mod(i,20),1
FROM generate_series(1,1000) i;
INSERT INTO users(username,password_hash,role)
SELECT 'load'||i,crypt(:'load_password',gen_salt('bf',10)),'dean' FROM generate_series(1,50) i;
SELECT open_sheet(1,g.id,i.id,2025) FROM student_groups g CROSS JOIN plan_items i;
UPDATE results SET grade='4';
COMMIT;
ANALYZE;
