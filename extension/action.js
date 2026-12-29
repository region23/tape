// activeTab grants access to this document only after an explicit click.
chrome.action.onClicked.addListener(tab => {
  const valid = !tab.incognito && tab.url?.startsWith("https://");
  chrome.windows.create({
    type: "popup", width: 410, height: 360,
    url: chrome.runtime.getURL("session.html") + "#" + (valid ? tab.id : "")
  });
});
