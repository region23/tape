// Optional local smoke test: node scripts/site_test.cjs (Playwright + Chromium).
// Static files are served from disk. No HTTP server, downloads or OS clipboard.
const { chromium } = require("playwright");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "../site");
const url = "https://tape.test/preview/";
const sitemap = fs.readFileSync(path.join(root, "sitemap.xml"), "utf8");
const errors = new Set();
const installers = {
  mac: "brew install --cask region23/tap/tape",
  windows: "scoop bucket add region23 https://github.com/region23/scoop-bucket\nscoop install region23/tape",
  flatpak: "flatpak install --user https://tape.makeitbeta.ru/tape.flatpakref",
  ubuntu: "wget -qO tape.sources https://tape.makeitbeta.ru/tape.sources &&\n" +
    "sudo install -m 644 tape.sources /etc/apt/sources.list.d/ &&\n" +
    "sudo apt update && sudo apt install tape-recorder"
};
async function open(browser, locale, options = {}) {
  const page = await browser.newPage({ locale, ...options });
  page.setDefaultTimeout(5000);
  page.on("pageerror", error => errors.add(error.message));
  await page.route("**/*", route => {
    const request = route.request().url();
    const name = new URL(request).pathname.slice("/preview/".length);
    const file = path.join(root, name, name === "" || name.endsWith("/") ? "index.html" : "");
    if (request.startsWith(url) && fs.existsSync(file)) return route.fulfill({ path: file });
    errors.add(request);
    return route.abort();
  });
  await page.addInitScript(() => {
    Object.defineProperty(navigator, "clipboard", {value: {writeText: text => { window.copied = text; }}});
  });
  return page;
}

async function checkLanguage(page, lang, mode) {
  const picker = page.locator(`html[lang="${lang}"] #language`);
  await picker.waitFor();
  assert.equal(await picker.inputValue(), mode);
  const canonical = await page.locator("link[rel=canonical]").getAttribute("href");
  assert.equal(canonical, await page.locator(`link[hreflang="${lang}"]`).getAttribute("href"));
  assert.ok(sitemap.includes(`<loc>${canonical}</loc>`));
}

async function chooseInstaller(page, method) {
  const linux = method === "flatpak" || method === "ubuntu";
  await page.click(`[data-os="${linux ? "linux" : method}"]`);
  assert.equal(await page.isVisible(".packages"), linux);
  if (linux) await page.click(`[data-package="${method}"]`);
  assert.equal(await page.isVisible(`[data-for="${method}"]`), true);
  assert.equal(await page.isVisible(".updates"), !linux);
}

async function run(browser) {
  for (const [platform, userAgent, expected, method] of [
    ["Win32", "Windows", "windows"], ["MacIntel", "Macintosh", "mac"],
    ["Linux x86_64", "Linux", "linux", "flatpak"],
    ["Linux aarch64", "Ubuntu; Linux", "linux", "ubuntu"],
    ["Linux aarch64", "Linux Android", "mac"]
  ]) {
    const page = await open(browser, "ru-RU", { userAgent });
    await page.addInitScript(platform => {
      Object.defineProperty(navigator, "userAgentData", {value: undefined});
      Object.defineProperty(navigator, "platform", {value: platform});
    }, platform);
    await page.goto(url);
    assert.equal(await page.getAttribute("[data-os][aria-pressed=true]", "data-os"), expected);
    if (expected === "linux") {
      assert.equal(await page.getAttribute("[data-package][aria-pressed=true]", "data-package"), method);
      await page.evaluate(() => { navigator.clipboard.writeText = () => Promise.reject(); });
      await page.click(".copy");
      assert.equal(await page.textContent(".copy"), "Нажмите Ctrl+C");
      assert.equal(await page.evaluate(() => getSelection().toString()), installers[method]);
    }
    await page.close();
  }
  for (const [locale, lang, other] of [["ru-RU", "ru", "en"], ["en-GB", "en", "ru"]]) {
    const page = await open(browser, locale, { colorScheme: lang === "en" ? "dark" : "light" });
    await page.goto(url + "?utm_source=test#install", {waitUntil: "commit"});
    await checkLanguage(page, lang, "auto");
    const intro = await page.innerText(".about");
    const version = intro.match(/Tape \d+\.\d+\.\d+/)?.[0];
    assert.ok(version);
    assert.match(intro, lang === "ru" ? /Язык интерфейса/ : /Interface language/);
    await page.selectOption("#language", other);
    await checkLanguage(page, other, other);
    assert.equal(new URL(page.url()).searchParams.get("utm_source"), "test");
    assert.equal(new URL(page.url()).hash, "#install");
    await page.goto(url, {waitUntil: "commit"});
    await checkLanguage(page, other, other);
    await page.goto(url + (lang === "en" ? "en/" : "?lang=ru"));
    await checkLanguage(page, lang, lang);
    await page.goto(url, {waitUntil: "commit"});
    await checkLanguage(page, other, other);
    await page.selectOption("#language", "auto");
    await checkLanguage(page, lang, "auto");
    for (const width of [320, 375, 780, 781, 860, 1280]) {
      await page.setViewportSize({width, height: 900});
      for (const method of Object.keys(installers)) {
        await chooseInstaller(page, method);
        const bounds = await page.evaluate(() => document.documentElement.scrollWidth);
        assert.equal(bounds, width, `${lang} ${method} ${width}px, content ${bounds}px`);
      }
    }
    for (const [method, commands] of Object.entries(installers)) {
      await chooseInstaller(page, method);
      await page.click(".copy");
      assert.equal(await page.textContent(".copy"), lang === "ru" ? "Готово" : "Copied");
      assert.equal(await page.evaluate(() => window.copied), commands);
    }
    assert.equal(await page.textContent("[data-for=flatpak] kbd"), "flatpak run io.github.region23.Tape");
    assert.equal(await page.getAttribute("a[href$='.flatpakref']", "href"), "https://tape.makeitbeta.ru/tape.flatpakref");
    await page.evaluate(() => { for (const img of document.images) img.loading = "eager"; });
    await page.waitForFunction(() => Array.from(document.images).every(img => img.complete));
    if (process.argv[2]) {
      await page.click("[data-os=mac]");
      await page.evaluate(() => scrollTo(0, 0));
      for (const width of [1280, 375]) {
        await page.setViewportSize({width, height: 900});
        await page.screenshot({path: path.join(process.argv[2], `${lang}-${width}.png`), fullPage: true});
      }
    }
    await page.click(".guide-link");
    await checkLanguage(page, lang, "auto");
    assert.ok(page.url().endsWith("/transcribe/"));
    const guide = await page.innerText("article");
    assert.ok(guide.includes(version));
    assert.match(guide, /Flatpak/);
    assert.match(guide, lang === "ru" ? /Язык итогов/ : /Summary language/);
    if (lang === "en") assert.doesNotMatch(guide, /[а-яё]/i);
    const menu = page.locator("figure img");
    assert.equal(await menu.evaluate(img => img.src), page.url() + "menu.png");
    await menu.evaluate(img => img.decode());
    for (const width of [320, 375, 1280]) {
      await page.setViewportSize({width, height: 900});
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
      if (process.argv[2] && width !== 320) {
        await page.screenshot({path: path.join(process.argv[2], `guide-${lang}-${width}.png`), fullPage: true});
      }
    }
    await page.selectOption("#language", other);
    await checkLanguage(page, other, other);
    assert.ok(new URL(page.url()).pathname.endsWith("/transcribe/"));
    await page.click(".guide-link");
    await checkLanguage(page, other, other);
    assert.equal(new URL(page.url()).hash, "#install");
    await page.close();
  }
  const blocked = await open(browser, "fr-FR");
  await blocked.addInitScript(() => Object.defineProperty(window, "localStorage", {
    get() { throw new Error("Disabled"); }
  }));
  await blocked.goto(url, {waitUntil: "commit"});
  await checkLanguage(blocked, "en", "auto");
  await blocked.selectOption("#language", "ru");
  await checkLanguage(blocked, "ru", "ru");
  await blocked.reload();
  await checkLanguage(blocked, "ru", "ru");
  await blocked.click(".guide-link");
  await checkLanguage(blocked, "ru", "ru");
  await blocked.click(".language a[data-local]");
  await checkLanguage(blocked, "ru", "ru");
  await blocked.selectOption("#language", "auto");
  await checkLanguage(blocked, "en", "auto");
  await blocked.close();

  const plain = await open(browser, "en-GB", {javaScriptEnabled: false});
  await plain.goto(url);
  for (const lang of ["en", "ru"]) {
    await plain.click(`noscript a[lang="${lang}"]`);
    await plain.locator(`html[lang="${lang}"] h1`).waitFor();
    assert.equal(await plain.locator("#install code:visible").count(), 4);
    assert.equal(await plain.textContent("[data-for=flatpak] code"), installers.flatpak);
    await plain.click(".guide-link");
    await plain.locator(`html[lang="${lang}"] article`).waitFor();
    await plain.click(".language a[data-local]");
  }
  await plain.close();
  assert.deepEqual([...errors], []);
  console.log("Site OK: language, persistence, direct links, layout, installer, guide, sitemap, storage and JavaScript fallbacks.");
}

(async () => {
  const menu = locale => fs.readFileSync(path.join(root, locale, "transcribe/menu.png"));
  assert.ok(!menu("en").equals(menu("")), "Each guide needs its own localized menu");
  const browser = await chromium.launch({args: ["--disable-background-networking", "--disable-webgl"]});
  try { await run(browser); } finally { await browser.close(); }
})();
