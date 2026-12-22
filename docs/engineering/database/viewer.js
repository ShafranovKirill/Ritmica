"use strict";

const byId = id => document.getElementById(id);
const tables = new Map(database.tables.map(t => [t.name, t]));
const scope = byId("scope");
const query = byId("query");
const canvas = byId("canvas");
const edges = byId("edges");
const selected = byId("table");
const dialog = document.querySelector("dialog");
const content = byId("content");
const initial = "org_1.class_sessions";
let current;
let fields = new Map();
let neighbors = [];

function node(tag, text, parent, cls) {
  const element = document.createElement(tag);
  if (text != null) element.textContent = text;
  if (cls) element.className = cls;
  parent.append(element);
  return element;
}

byId("stats").textContent = "Таблицы · " + database.tables.length +
  "   /   Внешние ключи · " + database.links.length + "   /   PostgreSQL 17";
byId("version").textContent = "Миграция " + database.migration + " · Компания v" + database.version;
scope.add(new Option("Все схемы", ""));
const schemas = {org_1: "Эталонная компания", public: "Общие и прежние таблицы", platform: "Маршруты платформы"};
for (const [prefix, label] of Object.entries(schemas)) {
  scope.add(new Option(prefix + " · " + label, prefix));
}
const topics = node("optgroup", null, scope);
topics.label = "Основные таблицы разделов";
database.groups.forEach(([label], i) => topics.append(new Option(label, String(i))));

function list() {
  const term = query.value.toLowerCase().trim();
  const subset = database.groups[scope.value]?.[1];
  const nav = byId("tables");
  nav.replaceChildren();
  let total = 0;
  for (const {name, columns} of database.tables) {
    const [prefix, short] = name.split(".");
    if (subset ? !subset.includes(name) : scope.value && prefix !== scope.value) continue;
    const match = columns.find(([key]) => key.toLowerCase().includes(term));
    if (!name.includes(term) && !match) continue;
    const link = node("a", short, nav);
    link.href = "#" + name;
    if (name === current.name) link.setAttribute("aria-current", "page");
    node("small", prefix + (name.includes(term) ? "" : " · " + match[0]), link);
    total++;
  }
  byId("total").textContent = "Таблицы · " + total;
  if (!total) node("p", "Совпадений нет", nav);
}

function showNeighbors(id, label, pairs, incoming) {
  const section = byId(id);
  section.replaceChildren();
  node("div", label + " · " + pairs.length, section, "label");
  const groups = new Map();
  for (const [source, from, target, to] of pairs) {
    const name = incoming ? source : target;
    if (!groups.has(name)) groups.set(name, []);
    groups.get(name).push({source, from, target, to});
  }
  for (const [name, relations] of [...groups].sort(([a],[b]) => a.localeCompare(b))) {
    const link = node("a", null, section);
    link.href = "#" + name;
    const [prefix, short] = name.split(".");
    node("span", prefix + (name === current.name ? " · на себя" : ""), link);
    node("strong", short, link);
    const keys = new Set();
    for (const {from, to} of relations) {
      node("small", from.join(", ") + " → " + to.join(", "), link);
      for (const key of incoming ? to : from) keys.add(key);
    }
    const edge = {link, incoming};
    neighbors.push(edge);
    const mark = active => {
      for (const key of keys) fields.get(key)?.classList.toggle("highlight", active);
      edge.path?.classList.toggle("active", active);
    };
    for (const event of ["mouseenter", "focus"]) link.addEventListener(event, () => mark(true));
    for (const event of ["mouseleave", "blur"]) link.addEventListener(event, () => mark(false));
  }
}

function connect() {
  edges.replaceChildren();
  if (!edges.clientWidth) return;
  const root = edges.getBoundingClientRect();
  const center = selected.getBoundingClientRect();
  function draw(tag, attrs) {
    const element = document.createElementNS("http://www.w3.org/2000/svg", tag);
    for (const [key, value] of Object.entries(attrs)) element.setAttribute(key, value);
    edges.append(element);
    return element;
  }
  for (const edge of neighbors) {
    const card = edge.link.getBoundingClientRect();
    const left = edge.incoming;
    const x = (left ? card.right : center.right) - root.left;
    const end = (left ? center.left : card.left) - root.left;
    const y = card.top + card.height / 2 - root.top;
    const port = Math.max(center.top + 26, Math.min(center.bottom - 20, card.top + card.height / 2)) - root.top;
    const startY = left ? y : port;
    const endY = left ? port : y;
    const mid = (x + end) / 2;
    const color = left ? "#3479c3" : "#12846e";
    edge.path = draw("path", {stroke: color, d: "M" + x + " " + startY + " C" + mid + " " +
      startY + " " + mid + " " + endY + " " + (end-6) + " " + endY});
    draw("polygon", {fill: color, points: [end,endY,end-7,endY-4,end-7,endY+4].join(" ")});
  }
}

function center() {
  canvas.scrollTop = Math.max(0, selected.offsetTop - 38);
  canvas.scrollLeft = Math.max(0, selected.offsetLeft + (selected.offsetWidth - canvas.clientWidth) / 2);
}

function render() {
  current = tables.get(location.hash.slice(1)) || tables.get(initial) || database.tables[0];
  const name = current.name;
  const incoming = database.links.filter(r => r[2] === name);
  const outgoing = database.links.filter(r => r[0] === name);
  const foreign = new Set(outgoing.flatMap(r => r[1]));
  byId("title").textContent = name;
  document.title = name + " · Ritmica";
  fields.clear();
  neighbors = [];
  selected.replaceChildren();
  const head = node("div", null, selected, "card-head");
  node("strong", name.split(".")[1], head);
  node("small", "Поля · " + current.columns.length, head);
  for (const [key,type,nullable,value] of current.columns) {
    const row = node("div", null, selected, "row");
    fields.set(key, row);
    node("code", key + (nullable ? "" : " *"), row);
    if (current.pk.includes(key)) node("b", "PK", row);
    if (foreign.has(key)) node("b", "FK", row, "fk");
    node("small", type, row);
    if (value != null) row.title = "По умолчанию — " + value;
  }
  showNeighbors("incoming", "Ссылаются на таблицу", incoming, true);
  showNeighbors("outgoing", "Таблица ссылается на", outgoing, false);
  list();
  connect();
  center();
}

byId("details").onclick = () => {
  content.replaceChildren();
  node("h2", current.name, content);
  node("h3", "Индексы · " + current.indexes.length, content);
  for (const index of current.indexes) node("code", index, content);
  node("h3", "Ограничения · " + current.constraints.length, content);
  for (const [name, sql] of current.constraints) node("code", name + "\n" + sql, content);
  dialog.showModal();
};
byId("info").onclick = () => {
  content.replaceChildren();
  node("h2", "Как читать карту", content);
  for (const line of [
    "В центре выбрана одна таблица. Слева показаны ссылки на неё, справа — её внешние ключи. Для каждой связи указаны все поля в порядке ключа.",
    "Наведите курсор на карточку, чтобы подсветить поля. Нажмите на неё для перехода. Кнопка браузера «Назад» возвращает предыдущую таблицу.",
    "Для поиска по таблицам и полям нажмите /. Фильтр ограничивает только список слева. Граф всегда показывает все связи выбранной таблицы.",
    "org_1 — пример отдельной компании. public содержит общие таблицы и прежнюю модель хранения. platform связывает компании с их схемами.",
    "Карта получена через tbls на чистой базе после миграций. Данных клиентов здесь нет. Чтобы обновить снимок, выполните scripts/db_diagram.sh в корне Ritmica и перезагрузите страницу."
  ]) node("p", line, content);
  dialog.showModal();
};
query.oninput = list;
scope.onchange = () => {
  query.value = "";
  list();
  const first = byId("tables").querySelector("a");
  if (first) location.hash = first.hash;
};
byId("focus").onclick = center;
window.addEventListener("keydown", event => {
  if (event.key === "/" && !dialog.open && event.target !== query) {
    event.preventDefault();
    query.focus();
  }
});
window.addEventListener("hashchange", render);
new ResizeObserver(connect).observe(byId("graph"));
render();
