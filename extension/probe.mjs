// Each function runs via chrome.scripting in the one user-selected document.
// No URLs, SDP, track IDs, device labels, peer addresses or page text leave it.
export function installProbe(key) {
  // Sites may keep the constructor from page load, so watch the method that
  // every call goes through instead of replacing the constructor.
  const shared = window.RTCPeerConnection?.prototype;
  const original = shared?.setRemoteDescription;
  if (!original || key in window) return false;
  const peers = new Set();
  let observing = true;
  function wrapped(...args) {
    if (observing && !peers.has(this)) {
      peers.add(this);
      this.addEventListener("connectionstatechange", () => {
        if (this.connectionState === "closed") peers.delete(this);
      });
    }
    return original.apply(this, args);
  }
  const restore = () => {
    observing = false;
    if (shared.setRemoteDescription === wrapped) shared.setRemoteDescription = original;
    peers.clear();
    delete window[key];
    window.removeEventListener("pagehide", restore);
  };
  Object.defineProperty(window, key, {
    configurable: true,
    value: async stop => {
      if (stop) { restore(); return; }
      let incoming = 0, linked = false;
      for (const pc of peers) {
        if (pc.connectionState !== "connected") continue;
        if (!pc.getReceivers().some(r => r.track?.kind === "audio" && r.track.readyState === "live")) continue;
        linked = true;
        const stats = await pc.getStats();
        stats.forEach(s => {
          if (s.type === "inbound-rtp" && s.kind === "audio" && Number.isSafeInteger(s.packetsReceived)) {
            incoming += s.packetsReceived;
          }
        });
      }
      return { linked, incoming };
    }
  });
  shared.setRemoteDescription = wrapped;
  window.addEventListener("pagehide", restore, { once:true });
  if (shared.setRemoteDescription !== wrapped) { restore(); return false; }
  return true;
}

export function networkState(key, stop) { return window[key]?.(stop); }

// Read controls independently in Chrome's isolated world. Ignore disabled,
// hidden and ambiguous controls and avoid reading any editable text or chats.
export function meetingControls() {
  let exits = 0, mics = 0;
  const exit = new Set(["выйти из встречи", "покинуть встречу", "завершить встречу",
    "завершить вызов", "отключиться от звонка", "завершить звонок", "выйти из конференции",
    "покинуть вебинар", "завершить вебинар", "покинуть тренинг", "завершить тренинг",
    "leave meeting", "leave call", "hang up", "end call", "leave conference",
    "finish meeting", "leave webinar", "finish webinar", "leave training", "finish training"]);
  const mic = new Set(["выключить микрофон", "отключить микрофон", "включить микрофон",
    "mute microphone", "unmute microphone", "turn off microphone", "turn on microphone", "mute", "unmute"]);
  for (const button of document.querySelectorAll("button,[role=button]")) {
    if (button.disabled || button.closest('[aria-disabled="true"],[aria-hidden="true"],[hidden]')) continue;
    if (!button.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) continue;
    const rect = button.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0 || rect.right <= 0 || rect.bottom <= 0 ||
        rect.left >= window.innerWidth || rect.top >= window.innerHeight) continue;
    const label = (button.getAttribute("aria-label") || button.title || "")
      .split(" (")[0].trim().toLowerCase();
    if (exit.has(label)) exits++;
    if (mic.has(label)) mics++;
  }
  return { leave: exits === 1, control: mics === 1 };
}

export function sourceURL(input) {
  const url = new URL(input);
  if (url.protocol !== "https:" || url.username || url.password) throw Error();
  return url.origin + url.pathname;
}
