"""Run against a fresh database initialized by scripts/demo.sh."""
import http.cookiejar
import json
import os
import urllib.error
import urllib.request

BASE = os.environ.get("TEST_URL", "http://127.0.0.1:8000") + "/api"


class Client:
    def __init__(self):
        self.cookies = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.cookies))

    def call(self, path, code=200, method="GET", data=None, headers=None):
        request = urllib.request.Request(
            BASE + path, method=method, data=None if data is None else json.dumps(data).encode(),
            headers={"Content-Type": "application/json", **(headers or {})},
        )
        try:
            with self.opener.open(request, timeout=10) as response:
                actual, raw = response.code, response.read()
        except urllib.error.HTTPError as error:
            actual, raw = error.code, error.read()
        value = json.loads(raw) if raw else None
        assert actual == code, (method, path, code, actual, value)
        return value

    def login(self, user, password, code=200):
        return self.call("/login", code, "POST", {"username": user, "password": password})

    def put(self, path, body, code=200):
        return self.call(path, code, "PUT", body)

    def post(self, path, body=None, code=201):
        return self.call(path, code, "POST", body)


def verify(label):
    print("ПРОЙДЕНО", label, flush=True)


def main():
    guest, dean, teacher, student, other = (Client() for _ in range(5))
    assert len(guest.call("/disciplines")) == 6
    guest.call("/students", 401)
    guest.call("/reports/debts", 401)
    assert guest.login("unknown", "incorrect", 401) == guest.login("dean", "incorrect", 401)
    assert dean.login("dean", os.environ["DEMO_DEAN_PASSWORD"])["can_correct"]
    assert teacher.login("teacher", os.environ["DEMO_TEACHER_PASSWORD"])["role"] == "teacher"
    assert student.login("student", os.environ["DEMO_STUDENT_PASSWORD"])["role"] == "student"
    assert other.login("teacher2", os.environ["DEMO_OTHER_PASSWORD"])["role"] == "teacher"
    guest.call("/login", 403, "POST", {"username": "dean", "password": "any"}, {"Origin": "https://example.invalid"})
    verify("Гостевой каталог, четыре учётные записи, одинаковые ошибки входа и проверка Origin")

    assert [dean.call(f"/reports/students?form_id={form}")["count"]
            for form in ("full_time", "evening", "distance", "unknown")] == [2, 1, 1, 0]
    details = dean.call("/reports/discipline?discipline_id=1")
    assert [(row["plan_id"], row["semester"], row["hours"], row["assessment"]) for row in details] == [
        (2, 1, 108, "Дифференцированный зачёт"), (1, 1, 72, "Экзамен"), (1, 2, 108, "Зачёт"),
    ]
    assert dean.call("/reports/discipline?discipline_id=999") == []
    assert dean.call("/reports/average") == {"average": 3.43}
    assert dean.call("/reports/average?group_id=2") == {"average": None}
    assert len(dean.call("/reports/debts")) == 4
    assert len(dean.call("/students?q=%D0%B2%D0%BE%D0%BB%D0%BA")) == 1
    verify("Контрольные отчёты, пустые результаты, поиск и фильтрация")

    discipline = dean.post("/disciplines", {"name": "Тестовая дисциплина"})["id"]
    specialty = dean.post("/specialties", {"name": "Тестовая специальность", "code": "ТЕСТ"})["id"]
    plan_data = {"specialty_id": specialty, "name": "Тестовый план"}
    new_plan = dean.post("/plans", plan_data)["id"]
    dean.put(f"/plans/{new_plan}", plan_data | {"name": "Контрольный план"})
    item_data = {"plan_id": new_plan, "discipline_id": discipline, "semester": 2, "hours": 88, "assessment_id": "exam"}
    new_item = dean.post("/plan-items", item_data)["id"]
    dean.put(f"/plan-items/{new_item}", item_data | {"hours": 90})
    dean.put("/plan-items/1", {
        "plan_id": 1, "discipline_id": 1, "semester": 1, "hours": 999, "assessment_id": "exam",
    }, 409)
    new_group = dean.post("/groups", {"plan_id": new_plan, "name": "Т-1"})["id"]
    dean.put(f"/groups/{new_group}", {"plan_id": new_plan, "name": "Т-2"})
    person_data = {"last_name": "Тестова", "first_name": "Ольга", "admission_year": 2025,
                   "form_id": "evening", "group_id": new_group}
    new_person = dean.post("/students", person_data)["id"]
    dean.put(f"/students/{new_person}", person_data | {"form_id": "distance"})
    assert dean.call(f"/students?group_id={new_group}&form_id=distance")[0]["id"] == new_person
    dean.post("/assignments", {"teacher_id": 2, "group_id": new_group, "item_id": new_item})
    new_sheet = teacher.post("/sheets", {"group_id": new_group, "item_id": new_item, "academic_year": 2025})["id"]
    teacher.post("/sheets", {"group_id": new_group, "item_id": new_item, "academic_year": 2025}, 409)
    teacher.put(f"/sheets/{new_sheet}/results/{new_person}", {"grade": "5"}, 204)
    teacher.post(f"/sheets/{new_sheet}/close", code=204)
    dean.post(f"/students/{new_person}/archive", code=200)
    assert dean.call(f"/sheets/{new_sheet}")["results"][0]["grade"] == "5"
    dean.post("/students/4/archive", code=200)
    assert dean.call("/reports/students?form_id=distance")["count"] == 0
    verify("Создание и изменение справочников, группы, плана и студента, закрытие и архивирование с сохранением оценки")

    assert all(sheet["group_id"] in (1, new_group) for sheet in teacher.call("/sheets"))
    assert [sheet["id"] for sheet in other.call("/sheets")] == [6]
    teacher.call("/sheets/6", 404)
    other.put("/sheets/2/results/1", {"grade": "5"}, 403)
    teacher.post("/sheets", {"group_id": 3, "item_id": 7, "academic_year": 2026}, 403)
    teacher.call("/students", 403)
    teacher.post("/disciplines", {"name": "Запрет"}, 403)
    student.call("/sheets/1", 403)
    student.call("/students", 403)
    student.call("/reports/average", 403)
    own = student.call("/my-record")
    assert own["last_name"] == "Волкова" and len(own["results"]) == 5
    assert all(row["plan_id"] == 1 for row in student.call("/plan-items"))
    token = next(cookie.value for cookie in student.cookies if cookie.name == "grade_session")
    student.post("/logout", code=204)
    student.call("/me", 401)
    guest.call("/me", 401, headers={"Cookie": f"grade_session={token}"})
    verify("Границы ролей, собственные оценки и серверное прекращение сеанса")

    before = {sheet: dean.call(f"/sheets/{sheet}") for sheet in (1, 2, 3, 4, 5)}
    audit_before = dean.call("/reports/audit")
    teacher.put("/sheets/1/results/1", {"grade": "4", "reason": "Проверка"}, 403)
    teacher.put("/sheets/2/results/1", {"grade": "6"}, 422)
    teacher.put("/sheets/3/results/1", {"grade": "зачтено"}, 422)
    teacher.put("/sheets/4/results/1", {"grade": "5"}, 422)
    teacher.put("/sheets/2/results/4", {"grade": "5"}, 422)
    teacher.put("/sheets/2/results/1", {"grade": "5"}, 422)
    teacher.post("/sheets", {"group_id": 1, "item_id": 7, "academic_year": 2025}, 422)
    teacher.post("/sheets/5/close", code=422)
    dean.put("/sheets/1/results/1", {"grade": "4"}, 422)
    dean.put("/sheets/1/results/1", {"grade": None, "reason": "Проверка"}, 422)
    assert {sheet: dean.call(f"/sheets/{sheet}") for sheet in before} == before
    assert dean.call("/reports/audit") == audit_before
    dean.put("/sheets/1/results/1", {"grade": "4", "reason": "Сверка с протоколом"}, 204)
    change = dean.call("/reports/audit?sheet_id=1")[0]
    assert [change[key] for key in ("username", "old_grade", "new_grade", "reason")] == [
        "dean", "5", "4", "Сверка с протоколом",
    ]
    verify("Хуки отказа, откат без изменения результатов, исправление с аудитом")

    notice, = dean.call("/reports/notifications")
    assert (notice["student_id"], notice["debt_count"]) == (2, 4)
    teacher.put("/sheets/5/results/2", {"grade": "2"}, 204)
    updated, = dean.call("/reports/notifications")
    assert updated["id"] == notice["id"] and updated["debt_count"] == 5
    teacher.put("/sheets/5/results/2", {"grade": "2"}, 204)
    assert dean.call("/reports/notifications") == [updated]
    teacher.put("/sheets/5/results/2", {"grade": "4", "reason": "Пересдача"}, 204)
    teacher.put("/sheets/2/results/2", {"grade": "4", "reason": "Пересдача"}, 204)
    assert dean.call("/reports/notifications") == []
    teacher.put("/sheets/2/results/2", {"grade": "2", "reason": "Восстановление результата"}, 204)
    new_notice, = dean.call("/reports/notifications")
    assert new_notice["id"] != notice["id"] and new_notice["debt_count"] == 4
    verify("Порог задолженностей, отсутствие повторов, завершение и повторное открытие уведомления")

    for _ in range(5):
        guest.login("unknown", "incorrect", 401)
    guest.login("dean", os.environ["DEMO_DEAN_PASSWORD"], 429)
    verify("Временная блокировка входа после пяти ошибок")


if __name__ == "__main__":
    main()
