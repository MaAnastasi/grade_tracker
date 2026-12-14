from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field, StringConstraints

Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=150)]
Id = Annotated[int, Field(gt=0, le=2147483647)]
Year = Annotated[int, Field(ge=1900, le=9998)]
Semester = Annotated[int, Field(ge=1, le=12)]
Email = Annotated[str, StringConstraints(strip_whitespace=True, to_lower=True, max_length=254,
                                         pattern=r"^[^@\s]+@[^@\s]+\.[^@\s]+$")]


class Payload(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Login(Payload):
    username: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=150)]
    password: Annotated[str, StringConstraints(min_length=1, max_length=72)]


class Specialty(Payload):
    code: Name
    name: Name


class Discipline(Payload):
    name: Name


class Plan(Payload):
    name: Name
    specialty_id: Id


class Group(Payload):
    name: Name
    plan_id: Id


class PlanItem(Payload):
    plan_id: Id
    discipline_id: Id
    semester: Semester
    hours: Annotated[int, Field(gt=0, le=10000)]
    assessment_id: Name


class Student(Payload):
    last_name: Name
    first_name: Name
    patronymic: Name | None = None
    admission_year: Year
    form_id: Name
    group_id: Id
    email: Email | None = None


class Assignment(Payload):
    teacher_id: Id
    group_id: Id
    item_id: Id


class Sheet(Payload):
    group_id: Id
    item_id: Id
    academic_year: Year


class Grade(Payload):
    grade: Annotated[str, Field(max_length=32)] | None
    reason: Annotated[str, Field(max_length=1000)] | None = None
