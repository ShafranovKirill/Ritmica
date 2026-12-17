// Local synthetic demo only. The runner supplies browser and demo authentication.
const fs = require("node:fs");
const root = "/admin/organizations/3/";
const groups =
  process.argv[4] === "extra"
    ? [
        "branches/1/groups?day=2026-12-22&record_kind=group&record=196&record_tab=history branches/1/personal-schedule?day=2026-12-17&schedule=1",
        "operations/clients?branch=1&exchange=1 operations/visit_exchange operations/audit advertising/connections advertising/sources",
        "settings/team settings/rules network/branches?branch=1&edit_branch=1&panel=spaces settings/services?branch=1&service_info=1",
        "finance/passes?branch=1&detail=1&tab=history finance/certificates?branch=1&detail=1&tab=history reports/personal_stats",
        "/admin/invite /admin/initial-password /operator/drafts/1 /operator?owner_setup=1",
      ]
    : [
        "branches/1/groups?day=2026-12-17 branches/1/personal-schedule?day=2026-12-17 branches/1/journal?day=2026-12-17 branches/1/journal?day=2026-12-17&mode=windows visits/61 branches/1/day-overview operations/windows",
        "operations/clients operations/clients?branch=1&q=ZZZZZ operations/clients?branch=1&client=1&tab=notes operations/waitlist operations/notifications crm/categories crm/segments crm/segments?branch=1&name=ZZZZZ crm/funnel crm/funnel?branch=1&name=ZZZZZ crm/campaigns network/advertising/conversions network/advertising/sources network/advertising/connections advertising/conversions",
        "/admin /admin/organizations/3 network network/branches network/branches?branch=1&add_branch=1 network/settings network/settings/profile network/services/categories network/services network/team network/team/roles network/team/1 settings settings/service settings/branches settings/categories settings/services settings/services?branch=1&q=ZZZZZ settings/promotions settings/schedule branches/1/staff/1 branches/1/work-schedule network/records network/customers network/customer-history?branch=1&customer=1&all_dates=1 network/services?location=1 network/team/members/7",
        "finance/payments finance/payments?branch=1&all_dates=1 finance/cash finance/receipts finance/checkout finance/types?branch=1&kind=pass finance/types?branch=1&kind=certificate finance/passes finance/certificates crm/loyalty crm/loyalty?branch=1&name=ZZZZZ crm/bonuses crm/bonuses?branch=1&name=ZZZZZ loyalty network/loyalty/promotions network/loyalty/pass network/loyalty/certificate network/settings/payments network/payments network/overview network/analytics/network network/analytics/staff network/payroll_rules reports/branch_report reports/network_report reports/payroll_calculation reports/payroll_rules reports/payroll_history",
        "online-booking online-booking?form=1&branch=1&tab=scenario online-booking?form=1&branch=1&tab=preview /admin/organizations/3/booking-preview/1 online-booking/availability online-booking/release network/channels/site network/channels/app /admin/sign-in /admin/password /admin/register /operator/sign-in /operator/password /operator/register /operator /operator/counterparties /operator/counterparties/13 /operator/integrations /operator/organizations/3 /operator/organizations/3/payment-stores /operator/organizations/3/site /operator/organizations/3/site/editor /public/sorella-space/form",
      ];
module.exports = async (browser, login) => {
  const rows = [];
  for (const role of ["sorella.owner", "owner", "guest", "sorella.admin"]) {
    const p = await browser.newPage();
    if (role !== "guest") await login(p, role);
    for (const [i, group] of groups.entries())
      for (const slug of group.split(" ")) {
        const path = slug.startsWith("/")
          ? slug
          : root + slug + (slug.includes("?") ? "" : "?branch=1");
        const guest =
          /sign-in|password|public|register|invite|initial-password/.test(path);
        const who = guest
          ? "guest"
          : path.startsWith("/operator")
            ? "owner"
            : "sorella.owner";
        if (
          role === "sorella.admin"
            ? ![
                "operations/clients",
                "network/team/roles",
                "finance/cash",
                "branches/1/groups?day=2026-12-17",
                "online-booking",
              ].includes(slug)
            : role !== who
        )
          continue;
        const row = { task: i + 1, role, path };
        rows.push(row);
        try {
          const res = await p.goto("http://127.0.0.1:4000" + path);
          row.status = res.status();
          if (!guest && !path.includes("booking-preview") && res.ok())
            await p.waitForSelector(".phx-connected", { timeout: 4000 });
          row.to = new URL(p.url()).pathname;
          row.heading = await p.locator("h1:visible,main h2:visible").count();
          row.alert = await p.locator("[role=alert]:visible").count();
          row.checks = [];
          for (const [width, colorScheme] of [
            [390, "light"],
            [390, "dark"],
            [639, "light"],
            [640, "light"],
            [641, "light"],
            [1440, "light"],
            [1440, "dark"],
          ]) {
            await p.setViewportSize({
              width,
              height: width === 390 ? 844 : 900,
            });
            await p.emulateMedia({ colorScheme });
            await p.keyboard.press("Tab");
            await p.keyboard.press("Shift+Tab");
            const check = await p.evaluate(async () => {
              await new Promise((resolve) =>
                requestAnimationFrame(() => requestAnimationFrame(resolve)),
              );
              const wide = [
                ...document.querySelectorAll(
                  ".report-table,.data-table-scroll",
                ),
              ].filter((x) => x.scrollWidth > x.clientWidth);
              for (const el of wide) el.scrollLeft = el.scrollWidth;
              const missing = wide.some(
                (el) => el.scrollWidth - el.scrollLeft > el.clientWidth + 1,
              );
              for (const el of wide) el.scrollLeft = 0;
              return [
                document.documentElement.scrollWidth - innerWidth,
                document.documentElement.dataset.theme || "custom",
                wide.length,
                missing,
              ];
            });
            row.checks.push(check);
          }
          await p.reload();
          if (!guest && !path.includes("booking-preview") && res.ok())
            await p.waitForSelector(".phx-connected", { timeout: 4000 });
        } catch (e) {
          row.error = e.message.split("\n")[0];
        }
        console.log(
          path,
          row.heading,
          row.status,
          row.alert,
          row.error || "",
          row.checks?.map((c) => c[0]).join(","),
        );
      }
    await p.close();
  }
  fs.writeFileSync(
    process.argv[3],
    rows.map((r) => JSON.stringify(r)).join("\n") + "\n",
  );
};
