import hashlib
import logging
import os
import secrets
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Annotated

import psycopg
from fastapi import Depends, FastAPI, HTTPException, Query, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from psycopg import sql
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool, PoolTimeout

from . import models

STATIC = Path(__file__).parent / "static"
COOKIE = "grade_session"
SESSION_SECONDS = 8 * 60 * 60
logger = logging.getLogger("grade_tracker")


@asynccontextmanager
async def lifespan(app):
    with ConnectionPool(
        os.environ["DATABASE_URL"], kwargs={"row_factory": dict_row},
        min_size=2, max_size=20, timeout=5, open=False,
    ) as pool:
        pool.wait(timeout=10)
        app.state.pool = pool
        yield


app = FastAPI(title="GradeTracker", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


@app.middleware("http")
async def protect_requests(request, call_next):
    if request.method in {"POST", "PUT", "PATCH", "DELETE"}:
        origin = request.headers.get("origin")
        expected = f"{request.url.scheme}://{request.url.netloc}"
        if origin is not None and origin != expected:
            return JSONResponse({"detail": "Откройте приложение по его основному адресу."}, status_code=403)
    response = await call_next(request)
    if request.url.path.startswith("/api/"):
        response.headers["Cache-Control"] = "no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = (
        "default-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'self'"
    )
    return response


@app.exception_handler(RequestValidationError)
async def invalid_request(request, exc):
    fields = ", ".join(dict.fromkeys(str(error["loc"][-1]) for error in exc.errors()))
    return JSONResponse({"detail": f"Проверьте обязательные поля и формат данных ({fields})."}, status_code=422)


@app.exception_handler(psycopg.Error)
async def database_error(request, exc):
    state = exc.sqlstate
    logger.warning("Ошибка PostgreSQL (SQLSTATE %s)", state)
    errors = {
        "23505": (409, "Такая запись уже существует. Проверьте введённые данные."),
        "23503": (409, "Запись связана с другими данными или ссылка отсутствует. Проверьте справочники и ведомости."),
        "23514": (422, "Значение выходит за допустимые пределы. Проверьте поля формы."),
        "40P01": (409, "Данные одновременно изменяются. Повторите операцию."),
        "40001": (409, "Данные одновременно изменяются. Повторите операцию."),
    }
    if state in {"GT403", "GT404", "GT422"}:
        status, message = int(state[2:]), exc.diag.message_primary
    else:
        status, message = errors.get(state, (503, "База данных временно недоступна. Повторите запрос."))
    return JSONResponse({"detail": message}, status_code=status)


@app.exception_handler(PoolTimeout)
async def pool_timeout(request, exc):
    logger.warning("Истекло время ожидания соединения с PostgreSQL")
    return JSONResponse({"detail": "База данных занята. Повторите запрос."}, status_code=503)


def connection(request: Request):
    with request.app.state.pool.connection() as db:
        yield db


DB = Annotated[psycopg.Connection, Depends(connection)]


def digest(token):
    return hashlib.sha256(token.encode()).hexdigest()


def current_user(request: Request, db: DB):
    token = request.cookies.get(COOKIE)
    if token:
        account = db.execute(
            """SELECT u.id,u.username,u.role,u.student_id,u.can_correct
               FROM sessions s JOIN users u ON u.id=s.user_id
               WHERE token_hash=%s AND expires_at>now()""", (digest(token),),
        ).fetchone()
        if account:
            return account
    raise HTTPException(401, "Войдите в систему, чтобы продолжить.")


User = Annotated[dict, Depends(current_user)]


def require(user, *roles):
    if user["role"] not in roles:
        raise HTTPException(403, "Эта операция недоступна для вашей роли.")


def one(cursor, message="Запись не найдена."):
    row = cursor.fetchone()
    if row is None:
        raise HTTPException(404, message)
    return row


@app.post("/api/login")
def login(body: models.Login, request: Request, response: Response, db: DB):
    source = request.client.host
    password = body.password
    # bcrypt accepts at most 72 bytes. Compare an invalid placeholder for oversized input.
    oversized = len(password.encode()) > 72 or "\x00" in password
    with db.transaction():
        db.execute("DELETE FROM login_attempts WHERE expires_at<=now()")
        db.execute("DELETE FROM sessions WHERE expires_at<=now()")
        attempt = db.execute(
            """INSERT INTO login_attempts(source) VALUES (%s)
               ON CONFLICT (source) DO UPDATE SET source=EXCLUDED.source
               RETURNING failures""", (source,),
        ).fetchone()
        if attempt["failures"] >= 5:
            raise HTTPException(429, "Слишком много попыток входа. Повторите через 15 минут.")
        account = db.execute(
            "SELECT id,username,role,student_id,can_correct,password_hash FROM users WHERE username=%s",
            (body.username.lower().replace("\x00", ""),),
        ).fetchone()
        encoded = account["password_hash"] if account else "$2a$10$d0pTyQuNiukot8tl.vDXz./gkcm0PuxBYyB5elC9EiK5b4S/EStzu"
        matches = db.execute("SELECT crypt(%s,%s)=%s AS valid", ("" if oversized else password, encoded, encoded)).fetchone()["valid"]
        if not account or not matches or oversized or "\x00" in body.username:
            db.execute(
                """UPDATE login_attempts SET failures=failures+1,
                   expires_at=CASE WHEN failures=0 THEN now()+interval '15 minutes' ELSE expires_at END
                   WHERE source=%s""", (source,),
            )
            account = None
        else:
            db.execute("UPDATE login_attempts SET failures=0 WHERE source=%s", (source,))
            previous = request.cookies.get(COOKIE)
            if previous:
                db.execute("DELETE FROM sessions WHERE token_hash=%s", (digest(previous),))
            token = secrets.token_urlsafe(32)
            db.execute("INSERT INTO sessions VALUES (%s,%s,now()+make_interval(secs=>%s))",
                       (digest(token), account["id"], SESSION_SECONDS))
    if account is None:
        raise HTTPException(401, "Проверьте логин и пароль.")
    response.set_cookie(COOKIE, token, httponly=True, samesite="strict",
                        secure=os.getenv("SECURE_COOKIE") == "1", max_age=SESSION_SECONDS)
    del account["password_hash"]
    return account


@app.post("/api/logout", status_code=204)
def logout(request: Request, response: Response, db: DB):
    token = request.cookies.get(COOKIE)
    if token:
        db.execute("DELETE FROM sessions WHERE token_hash=%s", (digest(token),))
    response.delete_cookie(COOKIE)


@app.get("/api/me")
def me(user: User):
    return user


@app.get("/api/health")
def health(db: DB):
    """Проверка работоспособности: используется при развёртывании на stage."""
    db.execute("SELECT 1").fetchone()
    return {"status": "ok", "database": "ok", "version": os.getenv("APP_VERSION", "dev")}


@app.get("/api/disciplines")
def disciplines(db: DB):
    return db.execute("SELECT id,name FROM disciplines ORDER BY name").fetchall()


@app.get("/api/references")
def references(user: User, db: DB):
    return {
        "forms": db.execute("SELECT * FROM study_forms ORDER BY array_position(ARRAY['full_time','evening','distance'],id)").fetchall(),
        "assessments": db.execute("SELECT * FROM assessment_types ORDER BY id").fetchall(),
        "semesters": db.execute("SELECT id FROM semesters ORDER BY id").fetchall(),
        "disciplines": disciplines(db),
    }


def write_catalog(db, user, table, body, record_id=None):
    require(user, "dean")
    fields = body.model_dump()
    columns = list(map(sql.Identifier, fields))
    if record_id is None:
        query = sql.SQL("INSERT INTO {} ({}) VALUES ({}) RETURNING id").format(
            sql.Identifier(table), sql.SQL(",").join(columns),
            sql.SQL(",").join(sql.Placeholder() for _ in columns),
        )
        return one(db.execute(query, list(fields.values())))
    query = sql.SQL("UPDATE {} SET {} WHERE id=%s RETURNING id").format(
        sql.Identifier(table), sql.SQL(",").join(sql.SQL("{}=%s").format(column) for column in columns),
    )
    return one(db.execute(query, [*fields.values(), record_id]))


@app.post("/api/disciplines", status_code=201)
def create_discipline(body: models.Discipline, user: User, db: DB):
    return write_catalog(db, user, "disciplines", body)


@app.get("/api/administration")
def administration(user: User, db: DB):
    require(user, "dean")
    return {
        "specialties": db.execute("SELECT * FROM specialties ORDER BY code").fetchall(),
        "groups": db.execute("SELECT * FROM student_groups ORDER BY name").fetchall(),
        "plans": db.execute("SELECT * FROM plans ORDER BY name").fetchall(),
        "teachers": db.execute("SELECT id,username AS name FROM users WHERE role='teacher' ORDER BY username").fetchall(),
        "assignments": db.execute("SELECT teacher_id,group_id,item_id FROM teaching_assignments ORDER BY teacher_id,group_id,item_id").fetchall(),
    }


@app.post("/api/specialties", status_code=201)
def create_specialty(body: models.Specialty, user: User, db: DB):
    return write_catalog(db, user, "specialties", body)


@app.post("/api/groups", status_code=201)
def create_group(body: models.Group, user: User, db: DB):
    return write_catalog(db, user, "student_groups", body)


@app.put("/api/groups/{record_id}")
def update_group(record_id: models.Id, body: models.Group, user: User, db: DB):
    return write_catalog(db, user, "student_groups", body, record_id)


@app.post("/api/plans", status_code=201)
def create_plan(body: models.Plan, user: User, db: DB):
    return write_catalog(db, user, "plans", body)


@app.put("/api/plans/{record_id}")
def update_plan(record_id: models.Id, body: models.Plan, user: User, db: DB):
    return write_catalog(db, user, "plans", body, record_id)


@app.get("/api/plan-items")
def plan_items(user: User, db: DB):
    return db.execute(
        """SELECT i.*,p.name AS plan,d.name AS discipline,a.name AS assessment
           FROM plan_items i JOIN plans p ON p.id=i.plan_id
           JOIN disciplines d ON d.id=i.discipline_id JOIN assessment_types a ON a.id=i.assessment_id
           WHERE %s='dean'
              OR (%s='student' AND i.plan_id=(SELECT plan_id FROM students WHERE id=%s))
              OR EXISTS (SELECT FROM teaching_assignments t WHERE t.item_id=i.id AND t.teacher_id=%s)
           ORDER BY p.name,i.semester,d.name""",
        (user["role"], user["role"], user["student_id"], user["id"]),
    ).fetchall()


@app.post("/api/plan-items", status_code=201)
def create_plan_item(body: models.PlanItem, user: User, db: DB):
    return write_catalog(db, user, "plan_items", body)


@app.put("/api/plan-items/{record_id}")
def update_plan_item(record_id: models.Id, body: models.PlanItem, user: User, db: DB):
    return write_catalog(db, user, "plan_items", body, record_id)


@app.post("/api/assignments", status_code=201)
def add_assignment(body: models.Assignment, user: User, db: DB):
    require(user, "dean")
    return one(db.execute(
        """INSERT INTO teaching_assignments(teacher_id,group_id,plan_id,item_id,discipline_id,semester,assessment_id,hours)
           SELECT %(teacher_id)s,g.id,g.plan_id,i.id,i.discipline_id,i.semester,i.assessment_id,i.hours
           FROM student_groups g JOIN plan_items i ON i.plan_id=g.plan_id
           WHERE g.id=%(group_id)s AND i.id=%(item_id)s RETURNING teacher_id,group_id,item_id""",
        body.model_dump(),
    ), "Выберите дисциплину из плана группы.")


@app.get("/api/students")
def students(user: User, db: DB, q: str = Query("", max_length=150),
             group_id: models.Id | None = None, form_id: str = "", status: str = ""):
    require(user, "dean")
    return db.execute(
        """SELECT s.*,g.name AS group_name,f.name AS study_form FROM students s
           JOIN student_groups g ON g.id=s.group_id JOIN study_forms f ON f.id=s.form_id
           WHERE strpos(lower(concat_ws(' ',s.last_name,s.first_name,s.patronymic)),lower(%(q)s))>0
             AND (%(group)s::integer IS NULL OR s.group_id=%(group)s)
             AND (%(form)s='' OR s.form_id=%(form)s)
             AND (%(status)s='' OR s.status=%(status)s)
           ORDER BY s.last_name,s.first_name,s.id""",
        {"q": q, "group": group_id, "form": form_id, "status": status},
    ).fetchall()


def write_student(db, body, student_id=None):
    fields = body.model_dump()
    group = one(db.execute("SELECT plan_id FROM student_groups WHERE id=%s FOR KEY SHARE", (body.group_id,)),
                "Выберите существующую группу.")
    params = fields | group | {"id": student_id}
    if student_id is None:
        return one(db.execute(
            """INSERT INTO students(last_name,first_name,patronymic,admission_year,form_id,group_id,plan_id,email)
               VALUES (%(last_name)s,%(first_name)s,%(patronymic)s,%(admission_year)s,%(form_id)s,%(group_id)s,%(plan_id)s,%(email)s)
               RETURNING id""", params,
        ))
    return one(db.execute(
        """UPDATE students SET last_name=%(last_name)s,first_name=%(first_name)s,patronymic=%(patronymic)s,
           admission_year=%(admission_year)s,form_id=%(form_id)s,group_id=%(group_id)s,plan_id=%(plan_id)s,
           email=%(email)s
           WHERE id=%(id)s RETURNING id""", params,
    ))


@app.post("/api/students", status_code=201)
def create_student(body: models.Student, user: User, db: DB):
    require(user, "dean")
    return write_student(db, body)


@app.put("/api/students/{student_id}")
def update_student(student_id: models.Id, body: models.Student, user: User, db: DB):
    require(user, "dean")
    return write_student(db, body, student_id)


@app.post("/api/students/{student_id}/archive")
def archive_student(student_id: models.Id, user: User, db: DB):
    require(user, "dean")
    return one(db.execute("UPDATE students SET status='archived' WHERE id=%s RETURNING id,status", (student_id,)))


@app.get("/api/sheet-options")
def sheet_options(user: User, db: DB):
    require(user, "teacher", "dean")
    return db.execute(
        """SELECT g.id AS group_id,g.name AS group_name,i.id AS item_id,d.name AS discipline,
                  i.semester,a.name AS assessment
           FROM student_groups g JOIN plan_items i ON i.plan_id=g.plan_id
           JOIN disciplines d ON d.id=i.discipline_id JOIN assessment_types a ON a.id=i.assessment_id
           WHERE %s='dean' OR EXISTS (SELECT FROM teaching_assignments t
               WHERE (t.teacher_id,t.group_id,t.item_id)=(%s,g.id,i.id))
           ORDER BY g.name,i.semester,d.name""", (user["role"], user["id"]),
    ).fetchall()


SHEETS_QUERY = """
SELECT s.*,g.name AS group_name,d.name AS discipline,a.name AS assessment,p.name AS plan
FROM sheets s JOIN student_groups g ON g.id=s.group_id
JOIN disciplines d ON d.id=s.discipline_id JOIN assessment_types a ON a.id=s.assessment_id
JOIN plans p ON p.id=s.plan_id
WHERE (%(role)s='dean' OR EXISTS (SELECT FROM teaching_assignments t
    WHERE (t.teacher_id,t.group_id,t.item_id)=(%(actor)s,s.group_id,s.item_id)))
"""


@app.get("/api/sheets")
def sheets(user: User, db: DB, group_id: models.Id | None = None,
           discipline_id: models.Id | None = None, academic_year: models.Year | None = None):
    require(user, "teacher", "dean")
    return db.execute(
        SHEETS_QUERY + """ AND (%(group)s::integer IS NULL OR s.group_id=%(group)s)
                          AND (%(discipline)s::integer IS NULL OR s.discipline_id=%(discipline)s)
                          AND (%(year)s::integer IS NULL OR s.academic_year=%(year)s)
                          ORDER BY s.academic_year DESC,g.name,s.semester,d.name""",
        {"role": user["role"], "actor": user["id"], "group": group_id, "discipline": discipline_id, "year": academic_year},
    ).fetchall()


@app.post("/api/sheets", status_code=201)
def create_sheet(body: models.Sheet, user: User, db: DB):
    require(user, "teacher", "dean")
    return one(db.execute("SELECT open_sheet(%s,%s,%s,%s) AS id", (user["id"], body.group_id, body.item_id, body.academic_year)))


@app.get("/api/sheets/{sheet_id}")
def read_sheet(sheet_id: models.Id, user: User, db: DB):
    require(user, "teacher", "dean")
    sheet = one(db.execute(SHEETS_QUERY + " AND s.id=%(sheet)s",
                           {"role": user["role"], "actor": user["id"], "sheet": sheet_id}),
                "Ведомость не найдена или недоступна.")
    sheet["results"] = db.execute(
        """SELECT s.id AS student_id,s.last_name,s.first_name,s.patronymic,r.grade
           FROM students s LEFT JOIN results r ON r.student_id=s.id AND r.sheet_id=%s
           WHERE r.sheet_id IS NOT NULL OR (%s AND s.group_id=%s AND s.status='active')
           ORDER BY s.last_name,s.first_name,s.id""", (sheet_id, sheet["closed_at"] is None, sheet["group_id"]),
    ).fetchall()
    return sheet


@app.put("/api/sheets/{sheet_id}/results/{student_id}", status_code=204)
def save_result(sheet_id: models.Id, student_id: models.Id, body: models.Grade, user: User, db: DB):
    require(user, "teacher", "dean")
    db.execute("CALL save_grade(%s,%s,%s,%s,%s)", (user["id"], sheet_id, student_id, body.grade, body.reason))


@app.post("/api/sheets/{sheet_id}/close", status_code=204)
def finish_sheet(sheet_id: models.Id, user: User, db: DB):
    require(user, "teacher", "dean")
    db.execute("CALL close_sheet(%s,%s)", (user["id"], sheet_id))


@app.get("/api/my-record")
def my_record(user: User, db: DB):
    require(user, "student")
    student = one(db.execute(
        """SELECT s.last_name,s.first_name,s.patronymic,s.admission_year,s.status,
                  f.name AS study_form,g.name AS group_name,p.name AS plan
           FROM students s JOIN student_groups g ON g.id=s.group_id JOIN plans p ON p.id=s.plan_id
           JOIN study_forms f ON f.id=s.form_id WHERE s.id=%s""", (user["student_id"],),
    ))
    student["results"] = db.execute(
        """SELECT r.academic_year,r.semester,d.name AS discipline,a.name AS assessment,r.grade,s.closed_at
           FROM results r JOIN sheets s ON s.id=r.sheet_id JOIN disciplines d ON d.id=r.discipline_id
           JOIN assessment_types a ON a.id=r.assessment_id WHERE r.student_id=%s
           ORDER BY r.academic_year DESC,r.semester,d.name""", (user["student_id"],),
    ).fetchall()
    return student


@app.get("/api/reports/students")
def student_count(form_id: str, user: User, db: DB):
    require(user, "dean")
    return one(db.execute("SELECT count_active_students(%s) AS count", (form_id,)))


@app.get("/api/reports/discipline")
def discipline_report(discipline_id: models.Id, user: User, db: DB):
    require(user, "dean")
    return db.execute("SELECT * FROM discipline_details(%s)", (discipline_id,)).fetchall()


@app.get("/api/reports/average")
def average(user: User, db: DB, group_id: models.Id | None = None,
            discipline_id: models.Id | None = None, academic_year: models.Year | None = None):
    require(user, "dean")
    return one(db.execute("SELECT average_grade(%s,%s,%s) AS average", (group_id, discipline_id, academic_year)))


@app.get("/api/reports/debts")
def debts(user: User, db: DB, group_id: models.Id | None = None):
    require(user, "dean")
    return db.execute(
        """SELECT r.student_id,r.sheet_id,s.last_name,s.first_name,s.patronymic,g.name AS group_name,
                  d.name AS discipline,r.semester,r.academic_year,r.grade
           FROM results r JOIN students s ON s.id=r.student_id JOIN sheets sh ON sh.id=r.sheet_id
           JOIN student_groups g ON g.id=sh.group_id JOIN disciplines d ON d.id=r.discipline_id
           WHERE r.grade IN ('2','не зачтено') AND (%s::integer IS NULL OR sh.group_id=%s)
           ORDER BY s.last_name,s.first_name,s.id,r.academic_year,r.semester,d.name""", (group_id, group_id),
    ).fetchall()


@app.get("/api/reports/notifications")
def notifications(user: User, db: DB):
    require(user, "dean")
    return db.execute(
        """SELECT n.*,s.last_name,s.first_name,s.patronymic FROM notifications n
           JOIN students s ON s.id=n.student_id WHERE n.resolved_at IS NULL
           ORDER BY n.opened_at DESC""",
    ).fetchall()


@app.get("/api/reports/audit")
def audit(user: User, db: DB, sheet_id: models.Id | None = None,
          limit: int = Query(100, ge=1, le=500), offset: int = Query(0, ge=0)):
    require(user, "dean")
    return db.execute(
        """SELECT a.*,u.username,s.last_name,s.first_name,s.patronymic FROM result_audit a
           JOIN users u ON u.id=a.actor_id JOIN students s ON s.id=a.student_id
           WHERE (%s::integer IS NULL OR a.sheet_id=%s)
           ORDER BY a.id DESC LIMIT %s OFFSET %s""", (sheet_id, sheet_id, limit, offset),
    ).fetchall()


@app.get("/", include_in_schema=False)
def index():
    return FileResponse(STATIC / "index.html")


app.mount("/assets", StaticFiles(directory=STATIC), name="assets")
