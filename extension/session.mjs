import { installProbe, networkState, meetingControls, sourceURL } from "./probe.mjs";

const tabId = Number(location.hash.slice(1));
const key = "__tape_" + crypto.randomUUID();
const status = document.getElementById("status");
const choose = document.getElementById("choose");
const closeButton = document.getElementById("close");
const header = document.querySelector("header");
let selected, target, port, audio, playback, worklet, interval, timeout;
let closed = false, polling = false, epoch = 0, sequence = 0, pending = 0;
const streams = [];
const failed = "Утрачена связь со встречей или Tape. Проверьте вкладку, разрешения и настройку источника.";
const stopped = "Связь с Tape завершена. Закройте это окно.";

function run(world, func, args = []) {
  return chrome.scripting.executeScript({ target, world, func, args })
    .then(results => results[0]?.result);
}

function finish(message) {
  if (closed) return;
  closed = true;
  clearInterval(interval);
  clearTimeout(timeout);
  streams.forEach(stream => stream.getTracks().forEach(t => t.stop()));
  audio?.close();
  playback?.close();
  if (target) run("MAIN", networkState, [key, true]).catch(() => {});
  if (port) {
    try { port.postMessage({ op: "stop" }); } catch {}
    port.disconnect();
  }
  choose.hidden = true;
  header.dataset.state = "";
  closeButton.textContent = "Закрыть";
  status.textContent = message;
}

async function currentURL() {
  const tab = await chrome.tabs.get(tabId);
  if (tab.incognito || tab.discarded || tab.pendingUrl) throw Error();
  return sourceURL(tab.url);
}

async function probe() {
  if (closed || polling) return;
  polling = true;
  try {
    if (await currentURL() !== selected) throw Error();
    const [stats, controls] = await Promise.all([
      run("MAIN", networkState, [key, false]),
      run("ISOLATED", meetingControls)
    ]);
    if (closed) return;
    if (!stats || !Number.isSafeInteger(stats.incoming) || stats.incoming < 0 ||
        typeof stats.linked !== "boolean" || !controls) throw Error();
    port.postMessage({ op: "probe", linked: stats.linked, incoming: stats.incoming,
      leave: controls.leave === true, control: controls.control === true });
  } catch { finish(failed); }
  finally { polling = false; }
}

async function arm() {
  const [document] = await chrome.scripting.executeScript({
    target: { tabId }, world: "MAIN", func: installProbe, args: [key]
  });
  if (!document?.result || !document.documentId) throw Error();
  target = { tabId, documentIds: [document.documentId] };
  if (closed) { await run("MAIN", networkState, [key, true]); return; }
  status.textContent = "Войдите во встречу. Дождитесь красной кассеты. Если она не появилась во время разговора, используйте «Записать…» в Tape. Оставьте это окно открытым.";
  interval = setInterval(probe, 750);
  await probe();
}

async function media(audioOptions) {
  const stream = await navigator.mediaDevices.getUserMedia({ audio: audioOptions, video: false });
  if (closed || stream.getAudioTracks().length !== 1) {
    stream.getTracks().forEach(t => t.stop());
    throw Error();
  }
  streams.push(stream);
  stream.getAudioTracks()[0].addEventListener("ended", () => finish(failed));
  return stream;
}

function encode(samples) {
  return btoa(String.fromCharCode(...new Uint8Array(samples.buffer)));
}

function forward({ data }) {
  if (data.tick) { probe(); return; }
  if (closed || !epoch || data.epoch !== epoch) return;
  if (pending >= 20) { finish(failed); return; }
  pending++;
  try {
    port.postMessage({ op: "pcm", epoch, sequence: sequence++,
      mic: encode(data.mic), remote: encode(data.remote) });
  } catch { finish(failed); }
}

async function prepare() {
  status.textContent = "Проверьте разрешение на микрофон в Chrome. Идёт проверка звука вкладки.";
  timeout = setTimeout(() => finish(failed), 45000);
  const mic = await media(true);
  if (await currentURL() !== selected || closed) throw Error();
  const id = await chrome.tabCapture.getMediaStreamId({ targetTabId: tabId });
  const tab = await media({ mandatory: { chromeMediaSource: "tab", chromeMediaSourceId: id } });
  // Chrome diverts captured tab audio. Restore only that stream to the
  // speakers at the output device's native rate. Never play the microphone.
  playback.createMediaStreamSource(tab).connect(playback.destination);
  await audio.audioWorklet.addModule("pcm.js");
  if (closed || audio.sampleRate !== 16000 || audio.state !== "running" || playback.state !== "running") throw Error();
  worklet = new AudioWorkletNode(audio, "tape-pcm", {
    numberOfInputs: 2, numberOfOutputs: 1, channelCount: 1, channelCountMode: "explicit"
  });
  audio.createMediaStreamSource(mic).connect(worklet, 0, 0);
  audio.createMediaStreamSource(tab).connect(worklet, 0, 1);
  worklet.connect(audio.destination);
  worklet.port.onmessage = forward;
  worklet.onprocessorerror = () => finish(failed);
  // Once audio is live, take the heartbeat from the capture clock. Timers
  // in a background extension window can be delayed by the browser.
  clearInterval(interval);
  port.postMessage({ op: "available" });
}

async function command(value) {
  if (closed) return;
  try {
    if (value === "armed") { clearTimeout(timeout); await arm(); return; }
    if (value === "prepare") { await prepare(); return; }
    if (value === "pause" || /^go:[1-9]\d*$/.test(value)) {
      clearTimeout(timeout);
      epoch = value === "pause" ? 0 : Number(value.slice(3));
      sequence = pending = 0;
      worklet.port.postMessage(epoch);
      header.dataset.state = epoch ? "recording" : "";
      status.textContent = epoch
        ? "Идёт запись звука этой вкладки и микрофона. Пауза и остановка доступны в меню Tape."
        : "Запись приостановлена. Продолжить можно в меню Tape.";
      return;
    }
    if (value === "ack:" + epoch && pending > 0) pending--;
  } catch { finish(failed); }
}

choose.addEventListener("click", async () => {
  choose.hidden = true;
  closeButton.textContent = "Остановить";
  status.textContent = "Подтвердите выбранную встречу в Tape.";
  try {
    // Unlock the contexts with a user gesture. No tracks are opened here.
    audio = new AudioContext({ sampleRate: 16000 });
    playback = new AudioContext();
    await Promise.all([audio.resume(), playback.resume()]);
    if (closed || await currentURL() !== selected) throw Error();
    port = chrome.runtime.connectNative("local.tape.recorder");
    timeout = setTimeout(() => finish(failed), 90000);
    port.onMessage.addListener(command);
    port.onDisconnect.addListener(() => finish(chrome.runtime.lastError || !target ? failed : stopped));
    port.postMessage({ op: "arm", site: selected });
  } catch { finish(failed); }
});

closeButton.addEventListener("click", () => { finish(stopped); window.close(); });
window.addEventListener("pagehide", () => finish(stopped));
chrome.tabs.onRemoved.addListener(id => { if (id === tabId) finish(stopped); });
chrome.tabs.onReplaced.addListener((_, id) => { if (id === tabId) finish(stopped); });
chrome.tabs.onUpdated.addListener((id, change) => {
  if (id === tabId && (change.status === "loading" || change.discarded || change.url)) finish(stopped);
});

if (tabId > 0) {
  try {
    selected = await currentURL();
    document.getElementById("site").textContent = new URL(selected).origin;
    status.textContent = "До входа во встречу выберите вкладку. Tape запросит согласие на её звук и ваш микрофон, затем дождётся подключения к звонку.";
    choose.hidden = false;
  } catch { finish(failed); }
}
