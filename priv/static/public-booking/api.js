export function createApi({root, config, preview, getToken, paymentPolicy, selectionTotal, currency}) {
  let previewConflict = preview?.example === "conflict";

  async function api(path, body, key, signal) {
    if (preview) return previewRequest(path, body, signal);
    const headers = {"Accept": "application/json"};
    if (body) headers["Content-Type"] = "application/json";
    const token = getToken();
    if (token) headers.Authorization = "Bearer " + token;
    if (key) headers["Idempotency-Key"] = key;
    const response = await fetch(root.dataset.api + path, {
      method: body ? "POST" : "GET", headers, body: body && JSON.stringify(body), signal, cache: "no-store"
    });
    const result = await response.json();
    if (!response.ok || result.error) throw result;
    if (path === "/bookings" && body && Array.isArray(result.data)) {
      return {booking_ids: result.data, visits: result.visits || []};
    }
    return result.data;
  }

  async function previewRequest(path, body, signal) {
    if (body && path === "/bookings") {
      if (previewConflict) {
        previewConflict = false;
        throw {error: "unavailable"};
      }
      const policy = paymentPolicy();
      if (!body.pass_id && (preview.example === "payment" || policy)) {
        const amount = selectionTotal();
        return {payment_reference: "preview", status: "pending", amount_minor: amount,
          currency: currency()};
      }
      return [];
    }

    if (body && path === "/passes/applicable") return [{id: 1, available: 10}];
    if (!body && path === "/bookings") return [];
    if (body && path === "/login") return {token: "preview"};
    if (body && path === "/contact/email") return {id: "preview"};
    if (body && path === "/contact/email/verify") return {};
    if (body || !/^\/(catalog|availability)\?/.test(path)) throw {error: "not_found"};

    const url = new URL(root.dataset.api + path, location.origin);
    url.searchParams.set(preview.version ? "version" : "revision", preview.version || preview.revision);
    if (preview.target) url.searchParams.set("target", preview.target);
    if (preview.live) url.searchParams.set("live", preview.live);
    const response = await fetch(url, {headers: {"Accept": "application/json"}, signal, cache: "no-store"});
    const result = await response.json();
    if (!response.ok || result.error) throw result;
    const data = result.data;
    if (path.startsWith("/availability?")) {
      data.form_version = config.version;
      if (preview.example === "empty") {
        if (data.times) data.times = [];
        if (data.days) data.days = data.days.map(day => ({...day, available: false}));
        if (data.options) data.options = [];
        if (data.slots) data.slots = [];
        if (data.sessions) data.sessions = [];
      }
    }
    return data;
  }

  return api;
}
