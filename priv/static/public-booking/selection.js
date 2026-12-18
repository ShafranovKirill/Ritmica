export const unique = (items, key) => [...new Map(items.map(item => [item[key], item])).values()];
export const entity = (items, key) => unique(items.map(item => item[key]), "id");

export function compactOffers(data) {
  const index = rows => new Map(rows.map(row => [row.id, row]));
  const branches = index(data.branches);
  const categories = index(data.categories);
  const services = index(data.services);
  const performers = index(data.performers);
  return data.offers.map(([branch, category, service, performer, duration, amount, currency, inherits_price]) => ({
    branch: branches.get(branch), category: categories.get(category), service: services.get(service),
    performer: performers.get(performer), duration_minutes: duration, price_minor: amount, currency, inherits_price
  }));
}


export function initialSelection({lookup, preset, scenario, booking, groupKind, groups, mode}) {
  const branch = lookup("branch", preset.branch_id);
  const service = lookup("service", preset.service_id || (scenario === "preselected" && booking.service_id));
  const performer = lookup("performer", preset.performer_id || (scenario === "preselected" && booking.performer_id));
  const groupMode = groupKind === "group" || groups && (scenario === "group_schedule" || mode === "groups" || !!preset.session_id);
  const modeChosen = groupKind !== "mixed" || mode === "groups" || !!preset.session_id;
  return {branch, service, performer, groupMode, modeChosen};
}

export function matchingOffers(offers, {branch, service, performer, groupMode}, {ignoreService = false, ignorePerformer = false} = {}) {
  return offers.filter(offer => (groupMode || offer.service.service_type !== "group") && (!branch || offer.branch.id === branch.id)
    && (ignoreService || !service || offer.service.id === service.id)
    && (ignorePerformer || !performer || performer.id === "any" || offer.performer.id === performer.id));
}
