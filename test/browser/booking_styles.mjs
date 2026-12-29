import assert from "node:assert/strict";

export async function assertBookingStyles(page) {
  const paths = await page.evaluate(() => {
    const active = [];
    function collect(sheet) {
      if (!sheet || sheet.disabled || (sheet.media.mediaText && !matchMedia(sheet.media.mediaText).matches)) return;
      if (sheet.href) {
        const url = new URL(sheet.href);
        if (url.origin !== location.origin) return;
        active.push(url.pathname);
      }
      for (const rule of sheet.cssRules) {
        if (rule instanceof CSSImportRule && (!rule.media.mediaText || matchMedia(rule.media.mediaText).matches)) {
          collect(rule.styleSheet);
        }
      }
    }
    for (const sheet of document.styleSheets) collect(sheet);
    return active;
  });
  for (const name of ["loading", "dialog-close", "search", "text-links"]) {
    const path = `/work-assets/workplace/${name}.css`;
    assert.equal(paths.filter(value => value === path).length, 1, path);
  }
}
