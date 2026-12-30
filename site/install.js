(() => {
  const install = document.getElementById("install");
  const copy = install.querySelector(".copy");
  const original = copy.textContent;
  const windows = /win/i.test(navigator.userAgentData?.platform || navigator.platform);
  let timer;
  function choose(os) {
    for (const button of install.querySelectorAll("[data-os]"))
      button.setAttribute("aria-pressed", button.dataset.os === os);
    for (const panel of install.querySelectorAll("[data-for]"))
      panel.hidden = panel.dataset.for !== os;
    copy.textContent = original;
  }
  install.addEventListener("click", e => {
    if (e.target.dataset.os) choose(e.target.dataset.os);
  });
  copy.addEventListener("click", async () => {
    const code = install.querySelector("[data-for]:not([hidden]) code");
    clearTimeout(timer);
    try {
      await navigator.clipboard.writeText([...code.children].map(line => line.textContent).join("\n"));
      copy.textContent = copy.dataset.copied;
    } catch {
      getSelection().selectAllChildren(code);
      copy.textContent = copy.dataset.manual + (windows ? " Ctrl+C" : " ⌘C");
    }
    timer = setTimeout(() => { copy.textContent = original; }, 2000);
  });
  install.querySelector(".bar").hidden = false;
  choose(windows ? "windows" : "mac");
})();
