"""Интеграционные тесты обязательных функций ТЗ 4.2.4: API + PostgreSQL."""


def count(client, form):
    response = client.get("/api/reports/students", params={"form_id": form})
    assert response.status_code == 200
    return response.json()["count"]


def test_count_unknown_form_is_zero(dean):
    """Функция 1: для формы обучения без студентов возвращается 0."""
    assert count(dean, "unknown") == 0


def test_count_students_by_form(dean, new_student):
    """Функция 1: добавление студента вечерней формы увеличивает счётчик на 1,
    архивирование уменьшает обратно (учитываются только действующие студенты)."""
    before = count(dean, "evening")
    person = new_student(form_id="evening")
    assert count(dean, "evening") == before + 1
    assert dean.post(f"/api/students/{person}/archive").status_code == 200
    assert count(dean, "evening") == before


def test_count_matches_sql_function(dean, db):
    """API и функция пакета count_active_students дают одинаковый результат."""
    row = db.execute("SELECT count_active_students('full_time') AS count").fetchone()
    assert count(dean, "full_time") == row["count"]


def test_discipline_details_demo(dean):
    """Функция 2: «Базы данных» (id 1) есть в двух планах с разными часами и формами отчётности —
    возвращаются все строки с названием плана и семестром."""
    response = dean.get("/api/reports/discipline", params={"discipline_id": 1})
    assert response.status_code == 200
    rows = [(r["plan_id"], r["semester"], r["hours"], r["assessment"]) for r in response.json()]
    assert rows == [
        (2, 1, 108, "Дифференцированный зачёт"),
        (1, 1, 72, "Экзамен"),
        (1, 2, 108, "Зачёт"),
    ]


def test_discipline_details_unknown(dean):
    """Функция 2: для дисциплины, которой нет в планах, возвращается пустой список."""
    assert dean.get("/api/reports/discipline", params={"discipline_id": 999999}).json() == []


def test_average_excludes_pass_results(dean):
    """Средний балл группы 251-361 по демо-данным: (5+2+4+2+5+2)/6 = 3.33,
    результаты «зачтено/не зачтено» не учитываются."""
    response = dean.get("/api/reports/average", params={"group_id": 1})
    assert response.json() == {"average": 3.33}


def test_debts_list(dean):
    """Список задолженностей группы 251-361: у Миронова три «2» и один «не зачтено»."""
    debts = dean.get("/api/reports/debts", params={"group_id": 1}).json()
    assert len(debts) == 4
    assert {row["last_name"] for row in debts} == {"Миронов"}
