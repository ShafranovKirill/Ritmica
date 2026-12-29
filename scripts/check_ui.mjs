import {readFileSync} from "node:fs";
import {createRequire} from "node:module";
import {execFileSync} from "node:child_process";
import assert from "node:assert/strict";

const postcss = createRequire(new URL("../assets/workplace/package.json", import.meta.url))("postcss");
const folder = "development/reports/ui-integrity";
const baseline = folder + "/audit.tsv";
const normalize = text => text.replace(/\s+/g, " ").trim();
const controls = /\b(?:action|control|trigger|picker|field|input|textarea|select|button|combobox|work-input|work-button|work-outline|work-primary|work-filter-(?:select|period)-trigger|booking-button|booking-field)\b/i;
const shared = "lib/ritmica_web/components/workplace_controls.ex";

function scan(file, source) {
  const rows = [];
  const add = (rule, line, detail) => rows.push({file, line, rule, detail: normalize(detail)});
  if (file.endsWith(".css")) {
    postcss.parse(source, {from:file}).walkDecls(d => {
      if (d.parent.type !== "rule") return;
      const {prop, value} = d;
      const selector = d.parent.selector;
      const context = [];
      for (let parent = d.parent.parent; parent; parent = parent.parent) {
        if (parent.type === "atrule") context.unshift("@" + parent.name + " " + parent.params);
      }
      const report = rule => add(rule, d.source.start.line,
        [...context, selector, prop + ": " + value].join(" | "));
      const control = controls.test(selector);
      // The page owns its outer gutter. Only the calendar and shift grid fill the viewport.
      if (/^(padding|margin)(-|$)/.test(prop) && selector.split(",").some(part =>
        /\.(?:work-main|admin-main)(?:[.#:][^\s]*)?$/.test(part.trim())) &&
        !(file === "priv/static/workplace/base.css" && selector === ".work-main") &&
        !(file === "priv/static/workplace/journal-workspace.css" && selector === ".work-main:has(#work-journal)"))
        report("forbidden");
      if (/^(padding|margin|border-radius)(-|$)/.test(prop) &&
          !["priv/static/workplace/data-tables.css", "priv/static/workplace/compact-lists.css"].includes(file) &&
          /\.(?:ops-table|data-table-scroll|data-table|ops-clients|work-card\.ops-table)\s*$/.test(selector))
        report("forbidden");
      if (prop.startsWith("padding") && !context.length &&
          file !== "priv/static/workplace/data-tables.css" &&
          /\.(?:data-table|work-table|ops-table|ops-clients|report-table|growth-table|finance-table|publication-table|team-table)\b[^{}]*\b(?:th|td)\b/.test(selector))
        report("forbidden");
      if (/^border(?:-[\w-]+)?-radius$/.test(prop) && /\d(?:px|r?em|v[hw]|%)/.test(value)) {
        if (!/^(50%|9999?px)$/.test(value) || control) report(control ? "control-radius" : "radius");
      }
      if (control && /^(?:min-)?height$/.test(prop) && /^\.?\d[\d.]*?(?:px|r?em)\b/.test(value))
        report("height");
      if (control && /^border(?:-(?:width|color|style))?$/.test(prop) &&
          !/^(?:var\(--(?:control-border-width|booking-control-width)\) solid var\(--(?:field-border|booking-control-border)\)|var\(--(?:field-border|error|booking-error)\))$/.test(value))
        report("border");
      if (!control && /^border(?:-(?:width|color))?$/.test(prop) &&
          /#[\da-f]{3,8}\b|\b(?:rgb|hsl|oklch)a?\(|\b(?:[2-9]|\d{2,})px\s+solid/.test(value))
        report("custom-border");
      if (control && /^(?:background(?:-color)?|color|outline|box-shadow)$/.test(prop) &&
          /#[\da-f]{3,8}\b|\b(?:rgb|hsl|oklch)a?\(/i.test(value)) report("color");
      if (/^--(?:(?:booking-)?control-|field-border$|radius$)/.test(prop) &&
          !["priv/static/workplace/theme.css","priv/static/booking-palette.css"].includes(file))
        report("token-override");
    });
    return rows;
  }
  // Ignore JSX examples in TypeScript documentation, preserving line numbers.
  if (/\.[jt]sx?$/.test(file))
    source = source.replace(/\/\*\*[\s\S]*?\*\//g, doc => doc.replace(/[^\n]/g, " "));
  const matches = (re, fn) => {
    for (const match of source.matchAll(re)) {
      const line = source.slice(0, match.index).split("\n").length;
      fn(match, line);
    }
  };
  // The two editable matrices have their own keyboard and scrolling contracts.
  if (file !== "lib/ritmica_web/components/data_table.ex") {
    matches(/<(?:table|(?:SaladUI\.)?Table\.table)(?=[\s/>])[^>]*>/gi, ([tag], n) => {
      if (file === "lib/ritmica_web/live/studio/work_schedule_live.ex" &&
          tag === "<SaladUI.Table.table class={table_class(@data)}>") return;
      if (file === "lib/ritmica_web/live/studio/staff_table.html.heex" &&
          tag.includes('"service-team-table"')) return;
      add("forbidden", n, "Use RitmicaWeb.DataTable.table");
    });
  }
  if (file.startsWith("lib/ritmica_web/live/")) {
    matches(/<main\b[^>]*>/g, ([tag], n) => {
      if (!/["'\s]work-main(?=["'\s])/.test(tag)) add("forbidden", n, "Missing work-main");
    });
    matches(/<[^<>]+\bclass="[^"]*\badmin-card\b[^"]*"[^>]*>\s*<(?:RitmicaWeb\.)?(?:CustomerTable|DataTable)\.table\b/g,
      (_, n) => add("forbidden", n, "Padded table frame"));
    matches(/\bclass="([^"]*)"/g, ([, names], n) => {
      const classes = names.split(/\s+/);
      if (classes.includes("admin-card") && classes.includes("ops-table")) add("forbidden", n, "Padded table frame");
    });
    matches(/\bclass\s*=\s*(?:"[^"]*"|'[^']*'|\{[^}]*\})/g, ([attr], n) => {
      for (const [, name] of attr.matchAll(/["'\s](work-shell|work-workspace|work-empty)(?=["'\s])/g))
        add("forbidden", n, name);
    });
  }
  matches(/\bSaladUI\.Input\b/g, (_, n) => add("forbidden", n, "SaladUI.Input"));
  matches(/\b(?:variant|data-style)\s*[:=]\s*\{?\s*["']ghost["']|\bghost\s*:\s*["']/g,
    (_, n) => add("forbidden", n, "ghost"));
  matches(/<(input|select|textarea|button|SaladUI\.Button\.button|SaladUI\.Select\.select|Button)(?=[\s/>])(?:[^>"'{}]|"[^"]*"|'[^']*'|\{(?:[^{}]|\{[^{}]*\})*\})*>/g, ([tag, name], n) => {
    if (/\btype=["']hidden["']/.test(tag)) return;
    const cls = tag.match(/\bclass(?:Name)?=("[^"]*"|'[^']*'|\{[^}]*\})/)?.[1] || "";
    const label = name + " " + (tag.match(/\btype=["']([^"']+)/)?.[1] || "") + " " + cls;
    if (name === "SaladUI.Select.select" && !file.endsWith("/components/select_field.ex"))
      add("select", n, label);
    if (["input","select","textarea","button"].includes(name) && file !== shared)
      add("native", n, label);
    if (["SaladUI.Button.button","Button"].includes(name) &&
        !/\b(?:work-button|work-inline-link|booking-button|ritmica-dialog-close|work-filter-period-trigger|work-nav-item)\b/.test(cls))
      add("button-class", n, label);
    if (/\bstyle=/.test(tag) && /(?:border|radius|background|height)/i.test(tag))
      add("inline", n, label);
  });
  matches(/\b(?:border-radius|borderRadius)\s*[:=]\s*["']?\.?\d[\d.]*?(?:px|rem|em|%)/g,
    ([literal], n) => add("inline-radius", n, literal));
  matches(/\b(?:rounded-(?:\[[^\]\n]+\]|xs|sm|md|lg|xl|\dxl|full)|border-\[[^\]\n]+\])(?=[\s"'])/g,
    ([utility], n) => add("utility", n, utility));
  matches(/\b(?:node|createElement)\(\s*["'](input|textarea|select|button)["']/g,
    ([,name], n) => add("created", n, name));
  return rows;
}

function counts(rows) {
  const map = new Map();
  for (const {file, rule, detail} of rows) {
    const key = [rule, file, detail].join("\t");
    map.set(key, (map.get(key) || 0) + 1);
  }
  return map;
}

function regressions(rows, allowed) {
  const left = new Map(allowed);
  return rows.filter(({file, rule, detail}) => {
    const key = [rule, file, detail].join("\t");
    if (rule === "forbidden" || !left.get(key)) return true;
    left.set(key, left.get(key) - 1);
    return false;
  });
}

if (process.argv.includes("--test")) {
  const css = scan("new.css", ".cash-input { border: 2px solid red; border-radius: 6px; min-height: 34px }");
  assert.deepEqual(css.map(x => x.rule), ["border","control-radius","height"]);
  assert.equal(scan("ok.css", ".work-input {border-radius:var(--control-radius)}").length, 0);
  const tags = scan("a.ex", '<input type="hidden"/><input\n readonly/><SaladUI.Input.input/><Button variant="ghost" className="work-button"/>');
  assert.equal(tags.filter(x => x.rule === "native").length, 1);
  assert.equal(regressions(tags, counts(tags)).length, 2);
  assert.equal(regressions([...css,...css], counts(css)).length, 3);
  assert.equal(regressions(scan("x.css", ".cash-input { border-radius: 6px }"), counts(css)).length, 1);
  assert.equal(scan("x.ex", '<SaladUI.Button.button class="cash-action" />')[0].rule, "button-class");
  assert.equal(scan("x.jsx", '<div style={{borderRadius: "8px"}} />')[0].rule, "inline-radius");
  assert.equal(scan("x.css", ".checkout {border:2px solid #fff}")[0].rule, "custom-border");
  assert.equal(scan("x.js", 'node("button", {})')[0].rule, "created");
  const view = "lib/ritmica_web/live/example.ex";
  assert.deepEqual(scan(view, '<WorkplaceSidebar.shell><WorkplaceControls.empty_state /></WorkplaceSidebar.shell>'), []);
  assert.deepEqual(scan(view, '<div class="admin-screen work-shell"><div class={["work-workspace"]}><div class="work-card work-empty">')
    .map(x => x.detail), ["work-shell", "work-workspace", "work-empty"]);
  assert.deepEqual(scan(view, '<div class="work-shell-startup">'), []);
  for (const sample of ["<table>", "<SaladUI.Table.table id={@id}>", "<main class='custom'>",
    '<div class="work-card admin-card"><RitmicaWeb.DataTable.table rows={@rows}>',
    '<section class="ops-table admin-card">'])
    assert.equal(scan(view, sample)[0].rule, "forbidden");
  assert.deepEqual(scan(view, '<main class="work-main"><div class="work-card ops-table"><RitmicaWeb.DataTable.table /></div></main>'), []);
  assert.equal(scan("x.css", "#foo .work-main {padding: 1rem} .ops-table {margin: 1rem}").length, 2);
  assert.equal(scan("x.css", ".report-table th, .report-table td { padding: 5px }")[0].rule, "forbidden");
  console.log("UI rule tests passed");
  process.exit(0);
}

const files = execFileSync("git", ["ls-files","-co","--exclude-standard","-z","--","lib","assets","priv/static"], {encoding:"utf8", maxBuffer: 8e6})
  .split("\0").filter(file => /\.(?:css|ex|heex|eex|[cm]?[jt]sx?)$/.test(file) &&
    !file.startsWith("priv/static/vendor/") && !file.endsWith("/salad-utilities.css")).sort();
const rows = files.flatMap(file => scan(file, readFileSync(file, "utf8")));
const inventory = "rule\tfile\tline\tdetail\n" +
  rows.map(r => [r.rule,r.file,r.line,r.detail].join("\t")).join("\n") + "\n";
if (process.argv.includes("--inventory")) {
  process.stdout.write(inventory);
  process.exit(0);
}
const allowed = counts(readFileSync(baseline, "utf8").trimEnd().split("\n").slice(1).map(line => {
  const [rule,file,,detail] = line.split("\t");
  return {rule,file,detail};
}));
const failures = regressions(rows, allowed);
const totals = Object.fromEntries([...new Set(rows.map(r => r.rule))].sort().map(k => [k, rows.filter(r => r.rule === k).length]));
console.log({files:files.length, findings:rows.length, affected:new Set(rows.map(r=>r.file)).size, totals, new: failures.length});
for (const r of failures) console.error(r.file + ":" + r.line + " [" + r.rule + "] " + r.detail);
if (failures.length) process.exitCode = 1;
