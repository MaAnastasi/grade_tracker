"""Интеграционные тесты подсистемы авторизации (ТЗ 4.2.5)."""
import os


def test_guest_sees_only_disciplines(guest):
    """Без входа доступен только справочник дисциплин (6 демо-дисциплин и тестовые)."""
    response = guest.get("/api/disciplines")
    assert response.status_code == 200
    names = {row["name"] for row in response.json()}
    assert {"Базы данных", "Программирование"} <= names
    assert guest.get("/api/students").status_code == 401


def test_login_error_does_not_reveal_field(guest):
    """Ошибка входа одинакова для неизвестного логина и неверного пароля."""
    unknown = guest.post("/api/login", json={"username": "nobody", "password": "wrong"})
    wrong = guest.post("/api/login", json={"username": "dean", "password": "wrong"})
    assert unknown.status_code == wrong.status_code == 401
    assert unknown.json() == wrong.json()


def test_roles_after_login(dean, teacher, student):
    """После входа определяется роль и доступные операции."""
    assert dean.get("/api/me").json()["role"] == "dean"
    assert teacher.get("/api/students").status_code == 403
    assert student.get("/api/reports/students", params={"form_id": "evening"}).status_code == 403
    record = student.get("/api/my-record").json()
    assert record["last_name"] == "Волкова"


def test_logout_ends_session(guest, fresh_client):
    """Выход завершает сеанс: старый cookie больше не работает."""
    client = fresh_client
    response = client.post("/api/login", json={
        "username": "student", "password": os.environ["DEMO_STUDENT_PASSWORD"],
    })
    assert response.status_code == 200
    token = client.cookies["grade_session"]
    assert client.post("/api/logout").status_code == 204
    assert guest.get("/api/me", headers={"Cookie": f"grade_session={token}"}).status_code == 401
