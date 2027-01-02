(() => {
  const install = document.getElementById("install");
  const copy = install.querySelector(".copy");
  const original = copy.textContent;
  const platform = navigator.userAgentData?.platform || navigator.platform;
  const linux = /^linux/i.test(platform) && !navigator.userAgentData?.mobile && !/Android|CrOS/i.test(navigator.userAgent);
  const system = linux ? "linux" : /^win/i.test(platform) ? "windows" : "mac";
  let linuxPackage = /\bUbuntu\b/i.test(navigator.userAgent) ? "ubuntu" : "flatpak";
  let timer;
  function choose(os) {
    for (const button of install.querySelectorAll("[data-os]"))
      button.setAttribute("aria-pressed", button.dataset.os === os);
    install.querySelector(".packages").hidden = os !== "linux";
    for (const button of install.querySelectorAll("[data-package]"))
      button.setAttribute("aria-pressed", button.dataset.package === linuxPackage);
    const method = os === "linux" ? linuxPackage : os;
    for (const panel of install.querySelectorAll("[data-for]"))
      panel.hidden = panel.dataset.for !== method;
    install.querySelector(".updates").hidden = os === "linux";
    copy.textContent = original;
  }
  install.addEventListener("click", e => {
    if (e.target.dataset.os) choose(e.target.dataset.os);
    if (e.target.dataset.package) {
      linuxPackage = e.target.dataset.package;
      choose("linux");
    }
  });
  copy.addEventListener("click", async () => {
    const code = install.querySelector("[data-for]:not([hidden]) code");
    clearTimeout(timer);
    try {
      await navigator.clipboard.writeText([...code.children].map(line => line.textContent).join("\n"));
      copy.textContent = copy.dataset.copied;
    } catch {
      getSelection().selectAllChildren(code);
      copy.textContent = copy.dataset.manual + (system === "mac" ? " ⌘C" : " Ctrl+C");
    }
    timer = setTimeout(() => { copy.textContent = original; }, 2000);
  });
  install.querySelector(".bar").hidden = false;
  choose(system);
})();
