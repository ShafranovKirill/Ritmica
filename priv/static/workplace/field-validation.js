// Use the native validity rules, but present feedback in the page language.
(() => {
  const template = document.getElementById("ritmica-field-error-template");
  const errors = new WeakMap();
  let sequence = 0;
  let firstInvalid;

  function message(field) {
    const en = document.documentElement.lang.startsWith("en");
    const copy = (ru, english) => en ? english : ru;
    const v = field.validity;
    if (field.type === "email") {
      return v.valueMissing ? copy("Введите почту.", "Enter your email address.")
        : copy("Введите адрес в формате name@example.com.", "Enter an address such as name@example.com.");
    }
    if (field.autocomplete === "one-time-code") return copy("Введите шестизначный код.", "Enter the six-digit code.");
    if (v.valueMissing) {
      if (field.autocomplete === "current-password") return copy("Введите пароль.", "Enter your password.");
      if (field.autocomplete === "new-password") return copy("Введите новый пароль.", "Enter a new password.");
      if (field.type === "checkbox") return copy("Установите этот флажок, чтобы продолжить.", "Select this checkbox to continue.");
      if (field.type === "radio" || field.tagName === "SELECT") return copy("Выберите вариант.", "Choose an option.");
      if (field.name === "email" && field.type === "text") return copy("Введите телефон или почту.", "Enter your phone number or email.");
      return copy("Заполните это поле.", "Complete this field.");
    }
    if (v.tooShort) return copy(`Введите минимум ${field.minLength} символов.`, `Enter at least ${field.minLength} characters.`);
    if (v.tooLong) return copy(`Допустимо до ${field.maxLength} символов.`, `Enter up to ${field.maxLength} characters.`);
    if (v.rangeUnderflow) return copy(`Минимальное значение — ${field.min}.`, `Minimum value: ${field.min}.`);
    if (v.rangeOverflow) return copy(`Максимальное значение — ${field.max}.`, `Maximum value: ${field.max}.`);
    if (v.stepMismatch) return copy(`Допустимый шаг — ${field.step}.`, `Use increments of ${field.step}.`);
    if (field.type === "url") return copy("Введите ссылку целиком, например https://example.com.", "Enter a full URL, such as https://example.com.");
    if (v.badInput && field.type === "number") return copy("Введите число.", "Enter a number.");
    return copy("Проверьте формат значения.", "Check the format of this value.");
  }

  function clear(field) {
    const record = errors.get(field);
    if (!record) return;
    const ids = (field.getAttribute("aria-describedby") || "").split(/\s+/).filter(id => id && id !== record.node.id);
    if (ids.length) field.setAttribute("aria-describedby", ids.join(" "));
    else field.removeAttribute("aria-describedby");
    if (record.previousInvalid === null) field.removeAttribute("aria-invalid");
    else field.setAttribute("aria-invalid", record.previousInvalid);
    record.node.remove();
    errors.delete(field);
  }

  document.addEventListener("invalid", event => {
    const field = event.target;
    if (!field.validity || !template?.content.firstElementChild) return;
    event.preventDefault();
    if (field.type === "radio" && field.name && field.form) {
      const first = Array.from(field.form.elements).find(option =>
        option.type === "radio" && option.name === field.name && !option.disabled);
      if (first !== field) return;
    }
    const anchor = field.closest("label") || field;
    let record = errors.get(field);
    if (!record?.node.isConnected) {
      clear(field);
      const node = template.content.firstElementChild.cloneNode(true);
      node.id = "ritmica-validation-" + ++sequence;
      record = {node, previousInvalid: field.getAttribute("aria-invalid")};
      errors.set(field, record);
      field.setAttribute("aria-invalid", "true");
      field.setAttribute("aria-describedby", [field.getAttribute("aria-describedby"), node.id].filter(Boolean).join(" "));
      anchor.after(node);
    }
    record.node.textContent = message(field);
    if (!firstInvalid) {
      firstInvalid = field;
      requestAnimationFrame(() => { firstInvalid.focus(); firstInvalid = null; });
    }
  }, true);

  function update(event) {
    const field = event.target;
    if (field.type === "radio" && field.checked) {
      for (const option of field.form?.elements || []) {
        if (option.type === "radio" && option.name === field.name) clear(option);
      }
    }
    if (!errors.has(field)) return;
    if (field.validity.valid) clear(field);
    else errors.get(field).node.textContent = message(field);
  }
  document.addEventListener("input", update);
  document.addEventListener("change", update);
  document.addEventListener("reset", event => {
    for (const field of event.target.elements) clear(field);
  });
})();
