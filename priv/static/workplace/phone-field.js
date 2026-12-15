// Display Russian numbers in groups, keeping the value sent by forms in international format.
export function phoneValue(text) {
  const value = text.trim().replace(/[\s().-]/g, "");
  if (!value || value === "+7") return "";
  if (/^[78]\d{10}$/.test(value)) return "+7" + value.slice(1);
  if (/^\d+$/.test(value)) return "+7" + value;
  return value;
}

function displayPhone(text) {
  const value = phoneValue(text);
  if (!value) return "+7";
  if (!/^\+7\d+$/.test(value)) return value;
  const digits = value.slice(2);
  let result = "+7 (" + digits.slice(0, 3);
  if (digits.length > 3) result += ") " + digits.slice(3, 6);
  if (digits.length > 6) result += "-" + digits.slice(6, 8);
  if (digits.length > 8) result += "-" + digits.slice(8);
  return result;
}

function replaceWithPhoneDisplay(field, display) {
  if (field.value === display) return;
  // Count digits from the right so inserting punctuation never jumps past unedited digits.
  const right = field.value.slice(field.selectionStart ?? field.value.length).replace(/\D/g, "").length;
  field.value = display;
  if (document.activeElement === field) {
    let pos = display.length;
    let remaining = right;
    while (remaining && pos > 0) {
      if (/\d/.test(display[--pos])) remaining--;
    }
    field.setSelectionRange(pos, pos);
  }
}

export function preparePhone(field) {
  if (!field.matches?.('input[type="tel"]')) return;
  replaceWithPhoneDisplay(field, displayPhone(field.value));
  const empty = !phoneValue(field.value);
  field.setCustomValidity(empty && field.required
    ? (document.documentElement.lang === "en" ? "Enter a phone number." : "Введите номер телефона.")
    : "");
}

const phoneSearch = 'input[type="search"][data-phone-search]';
const phoneSearchValues = new WeakMap();

function preparePhoneSearch(field) {
  const previous = phoneSearchValues.get(field);
  const text = field.value;
  if (text === previous?.display) return;
  const appended = previous && text.startsWith(previous.display);
  const original = appended ? previous.original + text.slice(previous.display.length) : text;
  if (!/^\+?[\d\s().-]*$/.test(text)) {
    // A numeric email address can look like a phone number until the user types a letter or @.
    if (appended) replaceWithPhoneDisplay(field, original);
    phoneSearchValues.delete(field);
    return;
  }

  const compact = text.replace(/[\s().-]/g, "");
  const markedPrefix = text.match(/^(?:[78][\s(.-]+|\+7)/);
  const national = markedPrefix ? "+7" + compact.slice(markedPrefix[0][0] === "+" ? 2 : 1) : compact;
  const hasFullNumber = /^[78]\d{10}$/.test(compact) ||
    /^[0-69]\d{9}$/.test(compact);

  if (!hasFullNumber && !(markedPrefix && /^\+7\d{1,10}$/.test(national))) {
    if (appended) phoneSearchValues.set(field, {display: text, original});
    else phoneSearchValues.delete(field);
    return;
  }

  const display = displayPhone(national);
  phoneSearchValues.set(field, {display, original});
  replaceWithPhoneDisplay(field, display);
}

export function installPhoneFields() {
  document.querySelectorAll('input[type="tel"]').forEach(preparePhone);
  document.addEventListener("input", event => {
    const field = event.target;
    if (field.matches?.(phoneSearch)) {
      if (!event.isComposing) preparePhoneSearch(field);
      return;
    }
    if (!field.matches?.('input[type="tel"]')) return;
    if (event.inputType === "insertText") {
      // A typed country code can replace the initial +7. Also accept the national trunk prefix.
      const digits = field.value.replace(/[\s().-]/g, "");
      if (digits === "+7+") field.value = "+";
      else if (/^\+7[78]\d{10}$/.test(digits)) field.value = "+7" + digits.slice(3);
    }
    preparePhone(field);
  }, true);
  document.addEventListener("change", event => {
    if (event.target.matches?.(phoneSearch)) preparePhoneSearch(event.target);
    else preparePhone(event.target);
  }, true);

  document.addEventListener("beforeinput", event => {
    const field = event.target;
    const formattedSearch = field.matches?.(phoneSearch) && field.value === phoneSearchValues.get(field)?.display;
    if ((!field.matches?.('input[type="tel"]') && !formattedSearch) || field.selectionStart !== field.selectionEnd) return;
    let start = field.selectionStart;
    let end = start;
    if (event.inputType === "deleteContentBackward" && start > 0 && /[() -]/.test(field.value[start - 1])) {
      while (start > 0 && /[() -]/.test(field.value[start - 1])) start--;
      field.setSelectionRange(Math.max(0, start - 1), end);
    } else if (event.inputType === "deleteContentForward" && /[() -]/.test(field.value[end] || "")) {
      while (end < field.value.length && /[() -]/.test(field.value[end])) end++;
      field.setSelectionRange(start, Math.min(end + 1, field.value.length));
    }
  }, true);

  document.addEventListener("paste", event => {
    const field = event.target;
    if (!field.matches?.('input[type="tel"]') || field.value !== "+7") return;
    const text = event.clipboardData?.getData("text");
    if (!text) return;
    event.preventDefault();
    field.value = text;
    field.dispatchEvent(new Event("input", {bubbles: true}));
  }, true);

  document.addEventListener("formdata", event => {
    for (const field of event.target.querySelectorAll('input[type="tel"][name]:enabled')) {
      if (event.formData.has(field.name)) event.formData.set(field.name, phoneValue(field.value));
    }
  }, true);
  document.addEventListener("reset", event => {
    requestAnimationFrame(() => event.target.querySelectorAll('input[type="tel"]').forEach(preparePhone));
  });
}
