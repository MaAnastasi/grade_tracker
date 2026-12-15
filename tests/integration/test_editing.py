"""Интеграционные тесты добавления и изменения данных (функции 3–4 варианта)."""

import uuid


def test_create_and_update_student(dean, catalog, new_student):
    """Студент добавляется и изменяется; изменения видны в списке с фильтром по группе."""
    person = new_student(last_name="Петрова", form_id="evening")
    response = dean.put(f"/api/students/{person}", json={
        "last_name": "Петрова", "first_name": "Анна", "patronymic": "Ивановна",
        "admission_year": 2024, "form_id": "distance", "group_id": catalog["group_id"],
    })
    assert response.status_code == 200
    rows = dean.get("/api/students", params={"group_id": catalog["group_id"]}).json()
    row = next(r for r in rows if r["id"] == person)
    assert (row["first_name"], row["admission_year"], row["form_id"]) == ("Анна", 2024, "distance")
    assert row["study_form"] == "Заочная"


def test_student_email_saved_and_unique(dean, catalog, new_student):
    """E-mail студента сохраняется; второй студент с тем же e-mail не добавляется (409)."""
    email = f"student-{uuid.uuid4().hex[:8]}@example.ru"
    data = {"last_name": "Почтова", "first_name": "Анна", "admission_year": 2025,
            "form_id": "full_time", "group_id": catalog["group_id"], "email": email}
    response = dean.post("/api/students", json=data)
    assert response.status_code == 201, response.text
    person = response.json()["id"]
    row = next(r for r in dean.get("/api/students", params={"group_id": catalog["group_id"]}).json()
               if r["id"] == person)
    assert row["email"] == email
    duplicate = dean.post("/api/students", json=data | {"last_name": "Дублёва"})
    assert duplicate.status_code == 409


def test_student_without_required_field(dean, catalog):
    """Студент без фамилии не добавляется: 422 и сообщение об ошибке."""
    response = dean.post("/api/students", json={
        "first_name": "Тест", "admission_year": 2025, "form_id": "evening", "group_id": catalog["group_id"],
    })
    assert response.status_code == 422
    assert "last_name" in response.json()["detail"]


def test_update_plan_item(dean, catalog):
    """Изменение часов в учебном плане сразу видно в отчёте по дисциплине (функция 2)."""
    response = dean.put(f"/api/plan-items/{catalog['item_id']}", json={
        "plan_id": catalog["plan_id"], "discipline_id": catalog["discipline_id"],
        "semester": 2, "hours": 120, "assessment_id": "exam",
    })
    assert response.status_code == 200
    rows = dean.get("/api/reports/discipline", params={"discipline_id": catalog["discipline_id"]}).json()
    assert [(r["semester"], r["hours"], r["assessment"]) for r in rows] == [(2, 120, "Экзамен")]


def test_duplicate_plan_item_rejected(dean, catalog):
    """Повтор той же дисциплины в том же семестре плана отклоняется: 409."""
    response = dean.post("/api/plan-items", json={
        "plan_id": catalog["plan_id"], "discipline_id": catalog["discipline_id"],
        "semester": 2, "hours": 10, "assessment_id": "pass",
    })
    assert response.status_code == 409


def test_journal_open_sheet_and_save_grade(dean, teacher, sheet):
    """Журнал: преподаватель открывает ведомость, вносит оценку 5; оценка в ведомости и в журнале аудита."""
    response = teacher.put(f"/api/sheets/{sheet['id']}/results/{sheet['student_id']}", json={"grade": "5"})
    assert response.status_code == 204
    results = dean.get(f"/api/sheets/{sheet['id']}").json()["results"]
    assert [r["grade"] for r in results] == ["5"]
    audit = dean.get("/api/reports/audit", params={"sheet_id": sheet["id"]}).json()
    assert (audit[0]["username"], audit[0]["old_grade"], audit[0]["new_grade"]) == ("teacher", None, "5")


def test_close_sheet_requires_all_grades(teacher, sheet):
    """Ведомость не закрывается, пока не внесены все результаты; после ввода — закрывается."""
    assert teacher.post(f"/api/sheets/{sheet['id']}/close").status_code == 422
    teacher.put(f"/api/sheets/{sheet['id']}/results/{sheet['student_id']}", json={"grade": "4"})
    assert teacher.post(f"/api/sheets/{sheet['id']}/close").status_code == 204
