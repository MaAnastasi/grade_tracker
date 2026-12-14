"""Юнит-тесты вспомогательных функций app/main.py: digest, require, one."""
import pytest
from fastapi import HTTPException

from app.main import digest, one, require


class Cursor:
    """Заглушка курсора psycopg с одной строкой результата."""

    def __init__(self, row):
        self.row = row

    def fetchone(self):
        return self.row


def test_digest_is_sha256_hex():
    """Токен сеанса хранится в базе как SHA-256: 64 шестнадцатеричных символа, не сам токен."""
    value = digest("token-123")
    assert len(value) == 64
    assert value != "token-123"
    assert digest("token-123") == value
    assert digest("token-124") != value


def test_require_allows_role():
    """Разрешённая роль проходит проверку без исключения."""
    require({"role": "dean"}, "dean")
    require({"role": "teacher"}, "teacher", "dean")


@pytest.mark.parametrize("role", ["teacher", "student"])
def test_require_denies_other_roles(role):
    """Операции деканата недоступны преподавателю и студенту: код 403."""
    with pytest.raises(HTTPException) as error:
        require({"role": role}, "dean")
    assert error.value.status_code == 403


def test_one_returns_row():
    """Функция one возвращает найденную строку."""
    assert one(Cursor({"id": 5})) == {"id": 5}


def test_one_raises_404():
    """Если строки нет, возвращается 404 с понятным сообщением."""
    with pytest.raises(HTTPException) as error:
        one(Cursor(None), "Ведомость не найдена.")
    assert error.value.status_code == 404
    assert error.value.detail == "Ведомость не найдена."
