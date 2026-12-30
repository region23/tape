// The home page follows the browser. Shared links (/en/ and /?lang=ru)
// take precedence for this visit. Only the language menu changes the preference.
(() => {
  const page = document.documentElement.lang;
  const root = new URL("./", document.currentScript.src);
  const directory = new URL("./", location.href).pathname;
  const slug = directory.slice(root.pathname.length).replace(/^en\//, "");
  const key = "tape.site.language";
  function browserLanguage() {
    for (const tag of [...(navigator.languages || []), navigator.language]) {
      const lang = (tag || "").toLowerCase().split(/[-_]/)[0];
      if (lang === "ru" || lang === "en") return lang;
    }
    return "en";
  }
  const resolve = mode => mode === "auto" ? browserLanguage() : mode;
  let mode = "auto";
  try {
    const saved = localStorage.getItem(key);
    if (saved === "ru" || saved === "en") mode = saved;
  } catch { /* Storage can be disabled. */ }
  const requested = new URL(location.href).searchParams.get("lang");
  if (["en", "ru", "auto"].includes(requested)) mode = requested;
  else if (page === "en" && resolve(mode) !== "en") mode = "en";

  function navigate(manual = false, saved = true) {
    const target = new URL((resolve(mode) === "en" ? "en/" : "./") + slug, root);
    if (location.protocol === "file:") target.pathname += "index.html";
    target.search = location.search;
    target.hash = location.hash;
    if (manual) {
      if (mode === "ru" || !saved) target.searchParams.set("lang", mode);
      else target.searchParams.delete("lang");
    }
    if (target.href !== location.href) location.replace(target.href);
  }
  // Run in <head>, before the wrong language can be painted.
  if (resolve(mode) !== page) return navigate();

  document.addEventListener("DOMContentLoaded", () => {
    // Keep an explicit visit in the requested language across the site's pages.
    for (const link of document.querySelectorAll("a[data-local]")) {
      const target = new URL(link.href);
      if (requested === mode) target.searchParams.set("lang", mode);
      if (location.protocol !== "file:") target.pathname = target.pathname.replace(/index\.html$/, "");
      link.href = target.href;
    }
    const picker = document.getElementById("language");
    const updateLabel = () => {
      const name = browserLanguage() === "ru" ? "Русский" : "English";
      picker.options[0].textContent = (page === "ru" ? "Авто" : "Auto") + " · " + name;
    };
    updateLabel();
    picker.value = mode;
    picker.parentElement.hidden = false;
    picker.addEventListener("change", () => {
      mode = picker.value;
      let saved = true;
      try {
        if (mode === "auto") localStorage.removeItem(key);
        else localStorage.setItem(key, mode);
      } catch { saved = false; }
      navigate(true, saved);
    });
    window.addEventListener("languagechange", () => {
      updateLabel();
      if (mode === "auto" && browserLanguage() !== page) navigate();
    });
  });
})();
