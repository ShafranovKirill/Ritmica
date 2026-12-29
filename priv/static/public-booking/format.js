export function formatting(locale) {
  const today = zone => new Intl.DateTimeFormat("sv-SE", {timeZone: zone}).format(new Date());
  const clock = (value, zone) => new Intl.DateTimeFormat(locale, {
    hour: "2-digit", minute: "2-digit", hourCycle: "h23", timeZone: zone
  }).format(new Date(value));
  const dateLabel = (date, full = false) => new Intl.DateTimeFormat(locale, {
    day: "numeric", month: "long", ...(full ? {year: "numeric"} : {}), timeZone: "UTC"
  }).format(new Date(date + "T12:00:00Z"));
  const addDays = (date, count) => new Date(Date.parse(date + "T12:00:00Z") + count * 86400000)
    .toISOString().slice(0, 10);
  const money = (minor, currency) => new Intl.NumberFormat(locale, {
    style: "currency", currency, maximumFractionDigits: 2
  }).format(minor / 100);
  const serviceMoney = (minor, currency, {storefront = false} = {}) => {
    if (currency !== "RUB" && !storefront) return money(minor, currency);
    const minimumFractionDigits = currency === "RUB" && minor % 100 !== 0 ? 2 : 0;
    return new Intl.NumberFormat(locale, {style: "currency", currency, minimumFractionDigits}).format(minor / 100);
  };
  const ceiling = offer => offer.price_ceiling_minor ?? (offer.inherits_price ? offer.service?.price_max_minor : null);
  const price = offer => ceiling(offer) > offer.price_minor
    ? serviceMoney(offer.price_minor, offer.currency) + "–" + serviceMoney(ceiling(offer), offer.currency)
    : serviceMoney(offer.price_minor, offer.currency);
  return {today, clock, dateLabel, addDays, money, serviceMoney, ceiling, price};
}
