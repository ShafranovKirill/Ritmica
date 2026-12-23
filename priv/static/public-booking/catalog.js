import {node, action, bindSelect} from "./dom.js";

export function catalogList({catalog, state, save, t, serviceCard, fetchPage, loading}) {
  const template = id => document.getElementById(id).content.firstElementChild.cloneNode(true);
  const search = template("booking-search");
  search.querySelector("[data-search-label]").textContent = t("Поиск по названию");
  const input = search.querySelector("input");
  input.value = state.q || "";
  const field = template("booking-category-picker");
  const sample = field.querySelector("[role=option]");
  for (const category of catalog.categories) {
    const option = sample.cloneNode(true);
    option.querySelector("input").value = option.dataset.value = String(category.id);
    option.dataset.filterSelectOption = t(category.name);
    option.lastElementChild.textContent = t(category.name);
    sample.parentElement.append(option);
  }
  const sync = bindSelect(field, value => filter(value));
  sync(state.category || "");
  input.oninput = () => filter(state.category || "");
  const count = node("p", {role: "status"});
  const list = node("div", {class: "store-services catalog-list"});
  const tail = node("div");
  let generation = 0;
  function filter(category) {
    Object.assign(state, {category, q: input.value, pages: 1, scroll: 0});
    save();
    list.replaceChildren();
    load(0);
  }
  async function load(offset) {
    const current = ++generation;
    count.textContent = "";
    tail.replaceChildren(loading("list", t("Загружаем услуги…")));
    try {
      const page = await fetchPage(offset);
      if (current !== generation || !tail.isConnected) return;
      append(page);
      if (offset) list.children[offset]?.querySelector("button").focus({preventScroll: true});
    } catch {
      if (current === generation && tail.isConnected) tail.replaceChildren(
        node("p", {role: "alert"}, [t("Не удалось загрузить услуги")]),
        action(t("Повторить"), () => load(offset)));
    }
  }
  function append(page) {
    count.textContent = t("Найдено") + " · " + page.matched;
    list.append(...page.items.map(serviceCard));
    tail.replaceChildren();
    if (page.remaining) tail.append(action(t("Показать ещё") + " · " + page.remaining, () => load(list.children.length)));
    if (!page.matched) tail.append(node("p", {}, [t("Ничего не найдено")]), action(t("Сбросить фильтры"), () => {
      input.value = "";
      sync("");
      filter("");
      input.focus();
    }));
    if (page.offset) {
      state.pages = (state.pages || 1) + 1;
      save();
    }
  }
  append(catalog);
  return [node("div", {class: "catalog-filters"}, [search, field]), count, list, tail];
}
