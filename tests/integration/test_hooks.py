"""Интеграционные тесты обработчиков исключительных ситуаций (хуков) ТЗ 4.2.3."""
import psycopg
import pytest


def put_grade(client, sheet, grade, reason=None):
    return client.put(f"/api/sheets/{sheet['id']}/results/{sheet['student_id']}",
                      json={"grade": grade, "reason": reason})


@pytest.mark.parametrize("grade", ["6", "1", "зачтено"])
def test_hook_grade_range(teacher, dean, sheet, grade):
    """Хук 2: для экзамена допустимы только 2–5; база не меняется."""
    response = put_grade(teacher, sheet, grade)
    assert response.status_code == 422
    assert "от 2 до 5" in response.json()["detail"]
    results = dean.get(f"/api/sheets/{sheet['id']}").json()["results"]
    assert results[0]["grade"] is None


def test_hook_closed_sheet(teacher, dean, sheet):
    """Хук 1: закрытую ведомость преподаватель изменить не может (403),
    деканат может только с указанием причины."""
    put_grade(teacher, sheet, "3")
    assert teacher.post(f"/api/sheets/{sheet['id']}/close").status_code == 204
    assert put_grade(teacher, sheet, "4", "Пересдача").status_code == 403
    assert put_grade(dean, sheet, "4").status_code == 422
    assert put_grade(dean, sheet, "4", "Сверка с протоколом").status_code == 204
    assert dean.get(f"/api/sheets/{sheet['id']}").json()["results"][0]["grade"] == "4"


def test_hook_discipline_not_in_plan(teacher, sheet):
    """Хук 3: студент Волкова (id 1) учится по другому плану — запись отклоняется."""
    response = teacher.put(f"/api/sheets/{sheet['id']}/results/1", json={"grade": "5"})
    assert response.status_code == 422
    assert "отсутствует в плане" in response.json()["detail"]


def test_hook_debt_notification(dean, db):
    """Хук 4: у Миронова (id 2) четыре задолженности — у деканата одно уведомление.
    Повторная проверка того же состояния не создаёт дубликат."""
    notices = [n for n in dean.get("/api/reports/notifications").json() if n["student_id"] == 2]
    assert [n["debt_count"] for n in notices] == [4]
    db.execute("UPDATE results SET grade=grade WHERE student_id=2")
    again = [n for n in dean.get("/api/reports/notifications").json() if n["student_id"] == 2]
    assert [n["id"] for n in again] == [notices[0]["id"]]


def test_save_grade_procedure_error_code(db, sheet):
    """Процедура save_grade в базе выдаёт собственный код ошибки GT422 для неверной оценки."""
    with pytest.raises(psycopg.Error) as error:
        db.execute("CALL save_grade(2, %s, %s, '7', NULL)", (sheet["id"], sheet["student_id"]))
    assert error.value.sqlstate == "GT422"
