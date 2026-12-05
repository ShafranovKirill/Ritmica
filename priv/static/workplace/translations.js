const catalog = JSON.parse(document.querySelector('meta[name="workplace-messages"]')?.content || "{}");

export function t(message) {
  return catalog[message] ?? message;
}
