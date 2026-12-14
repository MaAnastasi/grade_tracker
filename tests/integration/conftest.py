"""Общие фикстуры интеграционных тестов.

Нужна чистая база PostgreSQL 16, созданная скриптами db/01–03
(как на stage). Переменные окружения:
  DATABASE_URL          — строка подключения к этой базе;
  DEMO_DEAN_PASSWORD, DEMO_TEACHER_PASSWORD,
  DEMO_STUDENT_PASSWORD — пароли демо-пользователей из db/03_demo.sql.
Тесты создают свои записи с уникальными именами и не меняют
демонстрационные оценки, поэтому порядок запуска не важен.
"""
import os
import uuid

import psycopg
import pytest
from fastapi.testclient import TestClient
from psycopg.rows import dict_row

from app.main import app

# login_attempts.source имеет тип inet, поэтому клиенту нужен IP-адрес
CLIENT_ADDRESS = ("127.0.0.1", 50000)


def make_client():
    return TestClient(app, client=CLIENT_ADDRESS)


def login(client, username, env_name):
    response = client.post("/api/login", json={"username": username, "password": os.environ[env_name]})
    assert response.status_code == 200, response.text
    return client


@pytest.fixture(scope="session")
def guest():
    """Клиент без входа. Открывает пул соединений приложения (lifespan) на всю сессию."""
    with TestClient(app, client=CLIENT_ADDRESS) as client:
        yield client


@pytest.fixture(scope="session")
def dean(guest):
    return login(make_client(), "dean", "DEMO_DEAN_PASSWORD")


@pytest.fixture(scope="session")
def teacher(guest):
    return login(make_client(), "teacher", "DEMO_TEACHER_PASSWORD")


@pytest.fixture(scope="session")
def student(guest):
    return login(make_client(), "student", "DEMO_STUDENT_PASSWORD")


@pytest.fixture
def fresh_client(guest):
    """Отдельный клиент со своими cookie (для проверки входа и выхода)."""
    return make_client()


@pytest.fixture(scope="session")
def db():
    """Прямое подключение к базе для проверки функций и процедур SQL."""
    with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True, row_factory=dict_row) as conn:
        yield conn


@pytest.fixture
def uid():
    """Уникальный суффикс, чтобы имена тестовых записей не пересекались."""
    return uuid.uuid4().hex[:8]


@pytest.fixture
def catalog(dean, uid):
    """Своя специальность, план, дисциплина (экзамен, 2 семестр, 90 ч) и группа."""
    specialty = dean.post("/api/specialties", json={"code": f"T-{uid}", "name": f"Специальность {uid}"})
    plan = dean.post("/api/plans", json={"name": f"План {uid}", "specialty_id": specialty.json()["id"]})
    discipline = dean.post("/api/disciplines", json={"name": f"Дисциплина {uid}"})
    plan_id, discipline_id = plan.json()["id"], discipline.json()["id"]
    item = dean.post("/api/plan-items", json={
        "plan_id": plan_id, "discipline_id": discipline_id,
        "semester": 2, "hours": 90, "assessment_id": "exam",
    })
    group = dean.post("/api/groups", json={"name": f"Г-{uid}", "plan_id": plan_id})
    for response in (specialty, plan, discipline, item, group):
        assert response.status_code == 201, response.text
    return {
        "plan_id": plan_id,
        "discipline_id": discipline_id,
        "item_id": item.json()["id"],
        "group_id": group.json()["id"],
    }


@pytest.fixture
def new_student(dean, catalog):
    """Функция: добавить студента в тестовую группу."""

    def create(last_name="Тестов", form_id="full_time"):
        response = dean.post("/api/students", json={
            "last_name": last_name, "first_name": "Тест", "admission_year": 2025,
            "form_id": form_id, "group_id": catalog["group_id"],
        })
        assert response.status_code == 201, response.text
        return response.json()["id"]

    return create


@pytest.fixture
def sheet(dean, teacher, catalog, new_student):
    """Ведомость по тестовой группе, закреплённая за преподавателем teacher (id 2)."""
    person = new_student()
    response = dean.post("/api/assignments", json={
        "teacher_id": 2, "group_id": catalog["group_id"], "item_id": catalog["item_id"],
    })
    assert response.status_code == 201, response.text
    response = teacher.post("/api/sheets", json={
        "group_id": catalog["group_id"], "item_id": catalog["item_id"], "academic_year": 2025,
    })
    assert response.status_code == 201, response.text
    return {"id": response.json()["id"], "student_id": person}
