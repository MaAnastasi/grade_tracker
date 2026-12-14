"""Юнит-тесты моделей входных данных (app/models.py). База данных не нужна."""
import pytest
from pydantic import ValidationError

from app import models

STUDENT = {
    "last_name": "Иванов",
    "first_name": "Пётр",
    "patronymic": "Сергеевич",
    "admission_year": 2025,
    "form_id": "evening",
    "group_id": 1,
}

PLAN_ITEM = {"plan_id": 1, "discipline_id": 1, "semester": 1, "hours": 72, "assessment_id": "exam"}


def test_student_valid_and_trimmed():
    """Корректные данные студента принимаются, пробелы по краям обрезаются."""
    student = models.Student(**(STUDENT | {"last_name": "  Иванов  "}))
    assert student.last_name == "Иванов"
    assert student.form_id == "evening"


def test_student_patronymic_is_optional():
    """Отчество необязательно (по ТЗ обязательны фамилия, имя, год, форма, группа)."""
    data = dict(STUDENT)
    del data["patronymic"]
    assert models.Student(**data).patronymic is None


@pytest.mark.parametrize("field", ["last_name", "first_name", "admission_year", "form_id", "group_id"])
def test_student_required_fields(field):
    """Без обязательного поля студент не создаётся."""
    data = dict(STUDENT)
    del data[field]
    with pytest.raises(ValidationError):
        models.Student(**data)


def test_student_empty_name_rejected():
    """Фамилия из одних пробелов считается пустой."""
    with pytest.raises(ValidationError):
        models.Student(**(STUDENT | {"last_name": "   "}))


@pytest.mark.parametrize("year", [1899, 9999])
def test_student_admission_year_range(year):
    """Год поступления вне диапазона 1900–9998 отклоняется."""
    with pytest.raises(ValidationError):
        models.Student(**(STUDENT | {"admission_year": year}))


def test_student_extra_field_rejected():
    """Лишние поля (например, status) запрещены — их нельзя подменить через API."""
    with pytest.raises(ValidationError):
        models.Student(**(STUDENT | {"status": "archived"}))


def test_student_email_optional_and_normalized():
    """E-mail необязателен; если указан, пробелы обрезаются и он приводится к нижнему регистру."""
    assert models.Student(**STUDENT).email is None
    assert models.Student(**(STUDENT | {"email": "  Ivanov@Example.RU "})).email == "ivanov@example.ru"


@pytest.mark.parametrize("email", ["ivanov", "ivanov@", "@example.ru", "iv anov@example.ru", "ivanov@example"])
def test_student_email_invalid(email):
    """Некорректный e-mail отклоняется."""
    with pytest.raises(ValidationError):
        models.Student(**(STUDENT | {"email": email}))


def test_plan_item_valid():
    """Корректная строка учебного плана принимается."""
    item = models.PlanItem(**PLAN_ITEM)
    assert (item.semester, item.hours, item.assessment_id) == (1, 72, "exam")


@pytest.mark.parametrize("semester", [0, 13])
def test_plan_item_semester_range(semester):
    """Семестр должен быть от 1 до 12."""
    with pytest.raises(ValidationError):
        models.PlanItem(**(PLAN_ITEM | {"semester": semester}))


@pytest.mark.parametrize("hours", [0, -10])
def test_plan_item_hours_positive(hours):
    """Количество часов по дисциплине должно быть больше нуля."""
    with pytest.raises(ValidationError):
        models.PlanItem(**(PLAN_ITEM | {"hours": hours}))


def test_login_password_too_long():
    """Пароль длиннее 72 символов отклоняется (ограничение bcrypt)."""
    with pytest.raises(ValidationError):
        models.Login(username="dean", password="x" * 73)


def test_grade_can_be_empty():
    """Оценка может быть пустой (результат ещё не внесён)."""
    assert models.Grade(grade=None).grade is None
