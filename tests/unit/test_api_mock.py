"""Юнит-тесты обработчиков API без настоящей базы.

Соединение с PostgreSQL и текущий пользователь подменяются заглушками
через dependency_overrides FastAPI. Клиент создаётся без lifespan,
поэтому пул соединений не открывается.
"""
import pytest
from fastapi.testclient import TestClient

from app.main import app, connection, current_user


class FakeCursor:
    def __init__(self, rows):
        self.rows = rows

    def fetchone(self):
        return self.rows[0] if self.rows else None

    def fetchall(self):
        return self.rows


class FakeDB:
    """Запоминает SQL-запросы и возвращает заранее заданные строки."""

    def __init__(self, rows=None):
        self.rows = rows or []
        self.calls = []

    def execute(self, query, params=None):
        self.calls.append((str(query), params))
        return FakeCursor(self.rows)


@pytest.fixture
def api():
    """Возвращает функцию настройки: роль пользователя и ответ базы."""

    def setup(role="dean", rows=None):
        db = FakeDB(rows)
        app.dependency_overrides[connection] = lambda: db
        if role is not None:
            app.dependency_overrides[current_user] = lambda: {"id": 1, "role": role, "student_id": None}
        return TestClient(app), db

    yield setup
    app.dependency_overrides.clear()


def test_count_students_calls_db_function(api):
    """Отчёт по форме обучения вызывает функцию count_active_students с выбранной формой."""
    client, db = api(rows=[{"count": 7}])
    response = client.get("/api/reports/students", params={"form_id": "evening"})
    assert response.status_code == 200
    assert response.json() == {"count": 7}
    query, params = db.calls[0]
    assert "count_active_students" in query
    assert params == ("evening",)


def test_count_students_forbidden_for_teacher(api):
    """Преподавателю отчёт по контингенту недоступен, база не вызывается."""
    client, db = api(role="teacher")
    response = client.get("/api/reports/students", params={"form_id": "evening"})
    assert response.status_code == 403
    assert db.calls == []


def test_discipline_report_returns_rows(api):
    """Отчёт по дисциплине возвращает все строки: план, семестр, часы, форма отчётности."""
    rows = [
        {"plan_id": 1, "plan": "План 1", "semester": 1, "hours": 72, "assessment": "Экзамен"},
        {"plan_id": 1, "plan": "План 1", "semester": 2, "hours": 108, "assessment": "Зачёт"},
    ]
    client, db = api(rows=rows)
    response = client.get("/api/reports/discipline", params={"discipline_id": 1})
    assert response.status_code == 200
    assert response.json() == rows
    assert "discipline_details" in db.calls[0][0]


def test_discipline_report_bad_id(api):
    """Неверный идентификатор дисциплины даёт 422 с сообщением на русском."""
    client, db = api()
    response = client.get("/api/reports/discipline", params={"discipline_id": 0})
    assert response.status_code == 422
    assert "Проверьте обязательные поля" in response.json()["detail"]
    assert db.calls == []


def test_protected_api_requires_login(api):
    """Без cookie сеанса защищённые функции возвращают 401."""
    client, _ = api(role=None)
    response = client.get("/api/students")
    assert response.status_code == 401


def test_foreign_origin_rejected(api):
    """Изменяющий запрос с чужого адреса (Origin) отклоняется middleware с кодом 403."""
    client, db = api(role=None)
    response = client.post("/api/login", json={"username": "dean", "password": "x"},
                           headers={"Origin": "https://evil.example"})
    assert response.status_code == 403
    assert db.calls == []


def test_health_and_security_headers(api):
    """/api/health отвечает ok, у ответов API есть защитные заголовки."""
    client, _ = api(role=None, rows=[{"?column?": 1}])
    response = client.get("/api/health")
    assert response.status_code == 200
    assert response.json()["status"] == "ok"
    assert response.headers["Cache-Control"] == "no-store"
    assert response.headers["X-Content-Type-Options"] == "nosniff"
