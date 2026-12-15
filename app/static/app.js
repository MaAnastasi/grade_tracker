"use strict";

const byId = (id) => document.getElementById(id);
const content = byId("content");
const dialog = byId("dialog");
const state = { user: null, page: "catalog" };
const roles = { dean: "Деканат", teacher: "Преподаватель", student: "Студент" };
const pages = {
  catalog: ["Дисциплины", "Открытый справочник учебных дисциплин", "▤", catalog],
  students: ["Студенты", "Контингент, учебные группы и формы обучения", "♙", students],
  plans: ["Учебные планы", "Дисциплины, семестры и формы аттестации", "▥", plans],
  grades: ["Успеваемость", "Ведомости и результаты аттестации", "✓", grades],
  reports: ["Отчёты", "Аналитика успеваемости и журнал изменений", "▦", reports],
};

function node(tag, properties = {}, ...children) {
  const element = document.createElement(tag);
  Object.assign(element, properties);
  for (const child of children.flat()) {
    if (child !== null && child !== undefined) element.append(child);
  }
  return element;
}

function button(label, action, kind = "quiet") {
  const element = node("button", { type: "button", className: kind, textContent: label });
  element.addEventListener("click", async () => {
    element.disabled = true;
    try {
      await action();
    } catch (error) {
      message(error.message, true);
    } finally {
      element.disabled = false;
    }
  });
  return element;
}

function message(text = "", error = false, target = byId("message")) {
  target.hidden = !text;
  target.className = error ? "notice error" : "notice";
  target.textContent = text;
}

async function api(path, method = "GET", body) {
  const response = await fetch("/api" + path, {
    method,
    headers: body === undefined ? {} : { "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (response.status === 204) return null;
  const result = await response.json();
  if (!response.ok) {
    if (response.status === 401 && state.user) {
      state.user = null;
      if (dialog.open) dialog.close();
      await navigate("catalog");
    }
    throw new Error(result.detail || "Повторите операцию.");
  }
  return result;
}

const dean = () => state.user?.role === "dean";
const fullName = (record) => [record.last_name, record.first_name, record.patronymic].filter(Boolean).join(" ");
const year = (value) => `${value}/${value + 1}`;
const clock = (value) => new Date(value).toLocaleString("ru-RU");
const badge = (text, tone = "") => node("span", { className: `status ${tone}`, textContent: text });
const sheetStatus = (record) => record.closed_at ? badge("Закрыта", "good") : badge("Открыта");
const mark = (value) => value ?? "Не выставлено";
const options = (rows, label = (row) => row.name, value = (row) => row.id) => rows.map((row) => [value(row), label(row)]);
const actions = (...buttons) => node("div", { className: "actions" }, buttons);
const query = (data) => "?" + new URLSearchParams(Object.entries(data).filter(([, value]) => value !== ""));

function table(headers, rows) {
  if (!rows.length) return node("p", { className: "empty", textContent: "Записей нет." });
  return node("div", { className: "table-wrap" }, node("table", {},
    node("thead", {}, node("tr", {}, headers.map((header) => node("th", { scope: "col", textContent: header })))),
    node("tbody", {}, rows.map((row) => node("tr", {}, row.map((cell) => node("td", {}, cell))))),
  ));
}

function panel(title, action, ...body) {
  return node("section", { className: "panel" },
    node("div", { className: "panel-top" }, node("h2", { textContent: title }), action), body);
}

function field(name, label, attributes = {}) {
  return { name, label, ...attributes };
}

function control(spec, value = "") {
  const input = spec.options
    ? node("select", { name: spec.name, required: spec.required !== false },
        spec.options.map(([id, label]) => node("option", { value: id, textContent: label })))
    : node("input", {
        name: spec.name, type: spec.type || "text", required: spec.required !== false,
        maxLength: spec.maxLength || 150,
        ...(spec.type === "number" ? { min: spec.min || 1, max: spec.max || 9998 } : {}),
        ...(spec.autocomplete ? { autocomplete: spec.autocomplete } : {}),
      });
  if (value !== "" || !spec.options) input.value = value ?? "";
  return node("label", { className: "field" }, node("span", { textContent: spec.label }), input);
}

function dataFrom(form, specs) {
  return Object.fromEntries(specs.map((spec) => {
    const value = form.elements[spec.name].value;
    return [spec.name, value === "" && spec.nullable ? null : spec.number || spec.type === "number" ? Number(value) : value];
  }));
}

function modal(title, specs, initial, submit, caption = "Сохранить", configure = () => {}) {
  const errorBox = node("p", { role: "alert", hidden: true });
  const save = node("button", { type: "submit", className: "primary", textContent: caption });
  const form = node("form", { className: "editor" },
    specs.map((spec) => control(spec, initial[spec.name])), errorBox, save);
  configure(form);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    save.disabled = true;
    message("", false, errorBox);
    try {
      const update = await submit(dataFrom(form, specs));
      dialog.close();
      if (update) await update();
    } catch (error) {
      message(error.message, true, dialog.open ? errorBox : byId("message"));
    } finally {
      save.disabled = false;
    }
  });
  byId("dialog-title").textContent = title;
  byId("dialog-body").replaceChildren(form);
  dialog.showModal();
}

function confirmAction(title, detail, submit, caption) {
  modal(title, [], {}, submit, caption, (form) => form.prepend(node("p", { className: "meta", textContent: detail })));
}

function editor(title, endpoint, specs, initial = {}, refresh = () => navigate(state.page), editing = Boolean(initial.id)) {
  modal(title, specs, initial, async (data) => {
    await api(endpoint, editing ? "PUT" : "POST", data);
    return refresh;
  });
}

function filters(specs, onSubmit) {
  const form = node("form", { className: "toolbar" }, specs.map((spec) => control(spec)),
    node("button", { className: "quiet", type: "submit", textContent: "Применить" }));
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    try {
      message();
      await onSubmit(Object.fromEntries(new FormData(form)));
    } catch (error) {
      message(error.message, true);
    }
  });
  return form;
}

function shell() {
  const sections = {
    dean: ["students", "plans", "grades", "reports", "catalog"],
    teacher: ["grades", "plans", "catalog"],
    student: ["grades", "plans", "catalog"],
  }[state.user?.role] || ["catalog"];
  byId("role-label").textContent = roles[state.user?.role] || "Гость";
  byId("navigation").replaceChildren(...sections.map((key) => {
    const element = button("", () => navigate(key), "nav-item");
    element.append(node("span", { className: "nav-icon", ariaHidden: "true", textContent: pages[key][2] }), pages[key][0]);
    if (key === state.page) element.setAttribute("aria-current", "page");
    return element;
  }));
  byId("session").replaceChildren(...(state.user
    ? [node("small", { textContent: state.user.username }), button("Выйти", async () => {
        await api("/logout", "POST");
        state.user = null;
        await navigate("catalog");
      })]
    : [button("Войти", login, "primary")]));
}

let navigation = 0;
async function navigate(key) {
  const current = ++navigation;
  state.page = key;
  shell();
  const [title, description, , render] = pages[key];
  byId("page-heading").replaceChildren(node("h1", { textContent: title }), node("p", { textContent: description }));
  message();
  content.replaceChildren(node("p", { className: "empty", textContent: "Загрузка…" }));
  content.setAttribute("aria-busy", "true");
  try {
    const blocks = await render();
    if (current === navigation) content.replaceChildren(...blocks);
  } catch (error) {
    if (current === navigation) {
      content.replaceChildren();
      message(error.message, true);
    }
  } finally {
    if (current === navigation) content.setAttribute("aria-busy", "false");
  }
}

function login() {
  modal("Вход в GradeTracker", [
    field("username", "Логин", { autocomplete: "username" }),
    field("password", "Пароль", { type: "password", autocomplete: "current-password", maxLength: 72 }),
  ], {}, async (data) => {
    state.user = await api("/login", "POST", data);
    return () => navigate(dean() ? "students" : "grades");
  }, "Войти");
}

async function catalog() {
  const records = await api("/disciplines");
  const add = dean() ? button("Добавить дисциплину", () => editor("Новая дисциплина", "/disciplines", [
    field("name", "Название"),
  ]), "primary") : null;
  const list = node("div", {}, table(["Дисциплина"], records.map((record) => [record.name])));
  const search = control(field("q", "Поиск по названию", { required: false }));
  search.addEventListener("input", (event) => {
    const value = event.target.value.trim().toLocaleLowerCase("ru");
    list.replaceChildren(table(["Дисциплина"], records.filter((record) =>
      record.name.toLocaleLowerCase("ru").includes(value)).map((record) => [record.name])));
  });
  return [panel("Справочник дисциплин", add, node("div", { className: "toolbar" }, search), list)];
}

async function students() {
  const [refs, admin, records] = await Promise.all([api("/references"), api("/administration"), api("/students")]);
  const studentFields = [
    field("last_name", "Фамилия"), field("first_name", "Имя"),
    field("patronymic", "Отчество", { nullable: true, required: false }),
    field("admission_year", "Год поступления", { type: "number", min: 1900 }),
    field("form_id", "Форма обучения", { options: options(refs.forms) }),
    field("group_id", "Группа", { options: options(admin.groups), number: true }),
    field("email", "E-mail", { type: "email", nullable: true, required: false, maxLength: 254 }),
  ];
  const tableFor = (rows) => table(["ФИО", "Группа", "Год поступления", "Форма обучения", "E-mail", "Статус", "Действия"], rows.map((student) => [
    fullName(student), student.group_name, student.admission_year, student.study_form, student.email || "—",
    student.status === "active" ? badge("Обучается", "good") : badge("В архиве"),
    actions(button("Изменить", () => editor("Изменение студента", `/students/${student.id}`, studentFields, student)),
      student.status === "active" ? button("Архивировать", () => confirmAction(
        "Архивировать студента?", fullName(student), async () => {
          await api(`/students/${student.id}/archive`, "POST");
          return () => navigate("students");
        }, "Архивировать")) : null),
  ]));
  const list = node("div", {}, tableFor(records));
  const filter = filters([
    field("q", "Поиск по ФИО", { required: false }),
    field("group_id", "Группа", { options: [["", "Все группы"], ...options(admin.groups)], required: false }),
    field("form_id", "Форма обучения", { options: [["", "Все формы"], ...options(refs.forms)], required: false }),
    field("status", "Статус", { options: [["", "Все статусы"], ["active", "Обучается"], ["archived", "В архиве"]], required: false }),
  ], async (data) => list.replaceChildren(tableFor(await api("/students" + query(data)))));
  const groupFields = [field("name", "Название группы"), field("plan_id", "Учебный план", { options: options(admin.plans), number: true })];
  const planNames = new Map(options(admin.plans));
  return [
    panel("Список студентов", button("Добавить студента", () => editor("Новый студент", "/students", studentFields,
      { admission_year: new Date().getFullYear() }), "primary"), filter, list),
    panel("Учебные группы", button("Добавить группу", () => editor("Новая группа", "/groups", groupFields)), table(
      ["Группа", "Учебный план", "Действия"], admin.groups.map((group) => [
        group.name, planNames.get(group.plan_id),
        button("Изменить", () => editor("Изменение группы", `/groups/${group.id}`, groupFields, group)),
      ]),
    )),
  ];
}

async function plans() {
  const items = await api("/plan-items");
  const headers = ["Учебный план", "Дисциплина", "Семестр", "Часы", "Форма отчётности"];
  const values = (item) => [item.plan, item.discipline, item.semester, item.hours, item.assessment];
  if (!dean()) return [panel("Дисциплины учебного плана", null, table(headers, items.map(values)))];
  const [refs, admin] = await Promise.all([api("/references"), api("/administration")]);
  const planFields = [field("name", "Название"), field("specialty_id", "Специальность", {
    options: options(admin.specialties, (row) => `${row.code} · ${row.name}`), number: true,
  })];
  const itemFields = [
    field("plan_id", "Учебный план", { options: options(admin.plans), number: true }),
    field("discipline_id", "Дисциплина", { options: options(refs.disciplines), number: true }),
    field("semester", "Семестр", { options: options(refs.semesters, (row) => row.id), number: true }),
    field("hours", "Академические часы", { type: "number", max: 10000 }),
    field("assessment_id", "Форма отчётности", { options: options(refs.assessments) }),
  ];
  const specialtyNames = new Map(options(admin.specialties));
  const groupNames = new Map(options(admin.groups));
  const teacherNames = new Map(options(admin.teachers));
  const itemNames = new Map(options(items, (item) => `${item.discipline} · семестр ${item.semester}`));
  function assign() {
    const specs = [
      field("teacher_id", "Преподаватель", { options: options(admin.teachers), number: true }),
      field("group_id", "Группа", { options: options(admin.groups), number: true }),
      field("item_id", "Дисциплина и семестр", { options: [], number: true }),
    ];
    modal("Закрепление преподавателя", specs, {}, async (data) => {
      await api("/assignments", "POST", data);
      return () => navigate("plans");
    }, "Закрепить", (form) => {
      const group = form.elements.group_id;
      function setItems() {
        const planId = admin.groups.find((entry) => entry.id === Number(group.value))?.plan_id;
        form.elements.item_id.replaceChildren(...items.filter((item) => item.plan_id === planId)
          .map((item) => node("option", { value: item.id, textContent: itemNames.get(item.id) })));
      }
      group.addEventListener("change", setItems);
      setItems();
    });
  }
  return [
    panel("Параметры аттестации", button("Добавить позицию", () => editor("Новая позиция плана", "/plan-items", itemFields), "primary"),
      table([...headers, "Действия"], items.map((item) => [...values(item),
        button("Изменить", () => editor("Изменение позиции", `/plan-items/${item.id}`, itemFields, item))]))),
    panel("Учебные планы", button("Добавить план", () => editor("Новый учебный план", "/plans", planFields)),
      table(["Название", "Специальность", "Действия"], admin.plans.map((plan) => [plan.name, specialtyNames.get(plan.specialty_id),
        button("Изменить", () => editor("Изменение плана", `/plans/${plan.id}`, planFields, plan))]))),
    panel("Специальности", button("Добавить специальность", () => editor("Новая специальность", "/specialties",
      [field("code", "Код специальности"), field("name", "Название")])),
      table(["Код", "Специальность"], admin.specialties.map((row) => [row.code, row.name]))),
    panel("Закрепления преподавателей", button("Закрепить преподавателя", assign),
      table(["Преподаватель", "Группа", "Дисциплина и семестр"], admin.assignments.map((row) =>
        [teacherNames.get(row.teacher_id), groupNames.get(row.group_id), itemNames.get(row.item_id)]))),
  ];
}

async function grades() {
  if (state.user.role === "student") {
    const record = await api("/my-record");
    return [
      panel(fullName(record), null, node("p", { className: "meta", textContent:
        `Группа ${record.group_name} · ${record.study_form} форма · ${record.admission_year} год поступления` }),
        node("p", { className: "meta", textContent: record.plan })),
      panel("Мои результаты", null, table(["Учебный год", "Семестр", "Дисциплина", "Форма отчётности", "Результат", "Ведомость"],
        record.results.map((result) => [year(result.academic_year), result.semester, result.discipline,
          result.assessment, mark(result.grade), sheetStatus(result)]))),
    ];
  }
  const [choices, records] = await Promise.all([api("/sheet-options"), api("/sheets")]);
  const groups = [...new Map(choices.map((row) => [row.group_id, row.group_name]))];
  function openEditor() {
    const specs = [
      field("group_id", "Группа", { options: groups, number: true }),
      field("item_id", "Дисциплина и семестр", { options: [], number: true }),
      field("academic_year", "Первый год учебного года", { type: "number", min: 1900 }),
    ];
    const today = new Date();
    modal("Новая ведомость", specs, { academic_year: today.getFullYear() - (today.getMonth() < 8 ? 1 : 0) },
      async (data) => {
        const { id } = await api("/sheets", "POST", data);
        return () => showSheet(id);
      }, "Создать", (form) => {
        const group = form.elements.group_id;
        function setItems() {
          form.elements.item_id.replaceChildren(...choices.filter((row) => row.group_id === Number(group.value))
            .map((row) => node("option", { value: row.item_id, textContent: `${row.discipline} · семестр ${row.semester}` })));
        }
        group.addEventListener("change", setItems);
        setItems();
      });
  }
  const tableFor = (rows) => table(["Группа", "Дисциплина", "Семестр", "Учебный год", "Форма отчётности", "Статус", "Действия"],
    rows.map((row) => [row.group_name, row.discipline, row.semester, year(row.academic_year), row.assessment,
      sheetStatus(row), button("Открыть", () => showSheet(row.id))]));
  const list = node("div", {}, tableFor(records));
  const disciplines = [...new Map(records.map((row) => [row.discipline_id, row.discipline]))];
  const filter = filters([
    field("group_id", "Группа", { options: [["", "Все группы"], ...groups], required: false }),
    field("discipline_id", "Дисциплина", { options: [["", "Все дисциплины"], ...disciplines], required: false }),
    field("academic_year", "Первый год учебного года", { type: "number", min: 1900, required: false }),
  ], async (data) => list.replaceChildren(tableFor(await api("/sheets" + query(data)))));
  return [panel("Ведомости", choices.length ? button("Создать ведомость", openEditor, "primary") : null, filter, list)];
}

async function showSheet(id) {
  const current = ++navigation;
  const sheet = await api(`/sheets/${id}`);
  if (current !== navigation) return;
  const canEdit = !sheet.closed_at || state.user.can_correct;
  const gradeOptions = sheet.assessment_id === "pass"
    ? ["зачтено", "не зачтено"] : ["2", "3", "4", "5"];
  function gradeEditor(record) {
    modal(`Результат — ${fullName(record)}`, [
      field("grade", "Результат", {
        options: [...(sheet.closed_at ? [] : [["", "Не выставлено"]]), ...gradeOptions.map((value) => [value, value])],
        nullable: true, required: Boolean(sheet.closed_at),
      }),
      field("reason", "Причина", { nullable: true, required: dean() || record.grade !== null, maxLength: 1000 }),
    ], record, async (data) => {
      await api(`/sheets/${id}/results/${record.student_id}`, "PUT", data);
      return async () => {
        await showSheet(id);
        message("Результат сохранён.");
      };
    });
  }
  const close = sheet.closed_at ? null : button("Закрыть ведомость", () => confirmAction(
    "Закрыть ведомость?", "Убедитесь, что выставлены все результаты. После закрытия исправления доступны деканату с соответствующим правом.",
    async () => {
      await api(`/sheets/${id}/close`, "POST");
      return () => showSheet(id);
    }, "Закрыть ведомость"), "primary");
  const roster = table(["Студент", "Результат", ...(canEdit ? ["Действия"] : [])],
    sheet.results.map((row) => [fullName(row), mark(row.grade), ...(canEdit
      ? [button(row.grade === null ? "Выставить" : "Исправить", () => gradeEditor(row))] : [])]));
  const caption = [
    `Группа ${sheet.group_name}`, year(sheet.academic_year), `семестр ${sheet.semester}`, sheet.assessment,
  ].join(" · ");
  message();
  content.setAttribute("aria-busy", "false");
  content.replaceChildren(
    actions(button("← К ведомостям", () => navigate("grades"))),
    panel(sheet.discipline, close, node("p", { className: "meta", textContent: caption }),
      node("p", { className: "meta" }, sheetStatus(sheet)), roster),
  );
}

async function reports() {
  const [refs, admin, notices, outstanding, events] = await Promise.all([
    api("/references"), api("/administration"), api("/reports/notifications"), api("/reports/debts"), api("/reports/audit"),
  ]);
  const initialForm = refs.forms[0].id;
  const initialDiscipline = refs.disciplines[0]?.id;
  const [count, average, detail] = await Promise.all([
    api("/reports/students" + query({ form_id: initialForm })),
    api("/reports/average"),
    initialDiscipline ? api("/reports/discipline" + query({ discipline_id: initialDiscipline })) : [],
  ]);
  const metric = (value) => node("p", { className: "metric", textContent: value ?? "—" });
  const countValue = metric(count.count);
  const averageValue = metric(average.average);
  const groups = [["", "Все группы"], ...options(admin.groups)];
  const disciplines = options(refs.disciplines);
  const groupFilter = field("group_id", "Группа", { options: groups, required: false });
  const averageFilter = filters([
    groupFilter,
    field("discipline_id", "Дисциплина", { options: [["", "Все дисциплины"], ...disciplines], required: false }),
    field("academic_year", "Первый год учебного года", { type: "number", min: 1900, required: false }),
  ], async (data) => {
    averageValue.textContent = (await api("/reports/average" + query(data))).average ?? "—";
  });
  const countFilter = filters([field("form_id", "Форма обучения", { options: options(refs.forms) })], async (data) => {
    countValue.textContent = (await api("/reports/students" + query(data))).count;
  });
  const detailTable = (rows) => table(["Учебный план", "Семестр", "Академические часы", "Форма отчётности"],
    rows.map((row) => [row.plan, row.semester, row.hours, row.assessment]));
  const detailList = node("div", {}, detailTable(detail));
  const disciplineFilter = initialDiscipline ? filters([field("discipline_id", "Дисциплина", { options: disciplines })],
    async (data) => detailList.replaceChildren(detailTable(await api("/reports/discipline" + query(data))))) : null;
  const debtsTable = (rows) => table(["Студент", "Группа", "Дисциплина", "Учебный год", "Семестр", "Результат"],
    rows.map((row) => [fullName(row), row.group_name, row.discipline, year(row.academic_year), row.semester,
      badge(row.grade, "alert")]));
  const debtList = node("div", {}, debtsTable(outstanding));
  const debtFilter = filters([groupFilter], async (data) => debtList.replaceChildren(debtsTable(await api("/reports/debts" + query(data)))));
  const auditTable = (rows) => table(["Время", "Кто изменил", "Ведомость", "Студент", "Было", "Стало", "Причина"],
    rows.map((row) => [clock(row.changed_at), row.username, row.sheet_id, fullName(row),
      mark(row.old_grade), mark(row.new_grade), row.reason]));
  const auditList = node("div", {}, auditTable(events));
  let offset = 0;
  const previous = button("← Новее", () => auditPage(Math.max(0, offset - 100)));
  const next = button("Старее →", () => auditPage(offset + 100));
  async function auditPage(index) {
    const rows = await api("/reports/audit" + query({ offset: index }));
    offset = index;
    auditList.replaceChildren(auditTable(rows));
    previous.hidden = offset === 0;
    next.hidden = rows.length < 100;
  }
  previous.hidden = true;
  next.hidden = events.length < 100;
  return [
    node("div", { className: "cards" }, panel("Действующий контингент", null, countFilter, countValue),
      panel("Средний балл", null, averageFilter, averageValue)),
    panel("Часы и формы отчётности", null, disciplineFilter, detailList),
    panel("Уведомления деканата", null, table(["Студент", "Задолженности", "С какого времени"],
      notices.map((row) => [fullName(row), badge(row.debt_count, "alert"), clock(row.opened_at)]))),
    panel("Академические задолженности", null, debtFilter, debtList),
    panel("Журнал изменений результатов", actions(previous, next), auditList),
  ];
}

byId("dialog-close").addEventListener("click", () => dialog.close());
byId("home").addEventListener("click", (event) => {
  event.preventDefault();
  navigate(dean() ? "students" : state.user ? "grades" : "catalog");
});
(async () => {
  let startupError;
  try {
    state.user = await api("/me");
  } catch (error) {
    if (error.message !== "Войдите в систему, чтобы продолжить.") startupError = error;
  }
  await navigate(dean() ? "students" : state.user ? "grades" : "catalog");
  if (startupError) message(startupError.message, true);
})();
