import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { installProbe, networkState, meetingControls, sourceURL } from "../extension/probe.mjs";

test("only temporary activeTab access, matching native whitelist", () => {
  const manifest = JSON.parse(readFileSync("extension/manifest.json"));
  assert.equal(manifest.host_permissions, undefined);
  assert.equal(manifest.content_scripts, undefined);
  assert.deepEqual(manifest.permissions.sort(), ["activeTab", "nativeMessaging", "scripting", "tabCapture"]);
  const hash = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex");
  const id = hash.slice(0,32).replace(/./g,c => String.fromCharCode(97+parseInt(c,16)));
  for (const path of ["native/bridge.m", "scripts/bridge-manifest.sh"]) {
    assert.ok(readFileSync(path,"utf8").includes("chrome-extension://" + id + "/"));
  }
});

test("drop tokens, reject credentials and non-HTTPS URLs", () => {
  assert.equal(sourceURL("https://CALL.example:443/j/1?token=abc#xyz"), "https://call.example/j/1");
  assert.equal(sourceURL("https://call.example:444/j/../other"), "https://call.example:444/other");
  assert.throws(() => sourceURL("https://user@call.example"));
  assert.throws(() => sourceURL("file:///path"));
  assert.throws(() => sourceURL("http://call.example"));
});

test("only connected PCs with a live audio receiver contribute inbound counts", async () => {
  class Peer {
    connectionState = "connecting";
    track = { kind: "audio", readyState: "live" };
    addEventListener(name, fn) { this.changed = fn; }
    async setRemoteDescription() { return "applied"; }
    getReceivers() { return [{ track: this.track }]; }
    async getStats() {
      return [
        { type:"inbound-rtp", kind:"video", packetsReceived:100 },
        { type:"outbound-rtp", kind:"audio", packetsReceived:500 },
        { type:"inbound-rtp", kind:"audio", packetsReceived:25 }
      ];
    }
  }
  global.window = { RTCPeerConnection: Peer, addEventListener() {}, removeEventListener() {} };
  const original = Peer.prototype.setRemoteDescription;
  // MTS Link keeps its own reference to the constructor from page load.
  const kept = window.RTCPeerConnection;
  assert.ok(installProbe("fixture"));
  const pc = new kept();
  assert.equal(await pc.setRemoteDescription(), "applied");
  const none = { linked:false, incoming:0 };
  assert.deepEqual(await networkState("fixture"), none);
  pc.connectionState = "connected";
  assert.deepEqual(await networkState("fixture"), { linked:true, incoming:25 });
  pc.track.kind = "video";
  assert.deepEqual(await networkState("fixture"), none);
  pc.track.kind = "audio";
  pc.track.readyState = "ended";
  assert.deepEqual(await networkState("fixture"), none);
  pc.connectionState = "closed";
  pc.changed();
  await networkState("fixture", true);
  assert.equal(Peer.prototype.setRemoteDescription, original);
  assert.equal("fixture" in window,false);
});

test("hidden and ambiguous leave controls do not establish a call", () => {
  const button = (label,visible=true) => ({
    checkVisibility: () => visible,
    getAttribute: () => label, closest: () => null,
    getBoundingClientRect: () => ({ top:10, left:5, width:50, height:50, bottom:60, right:55 })
  });
  const controls = [button("Войти во встречу"), button("Включить микрофон (⌘M)"), button("Выйти из встречи",false)];
  global.window = { innerWidth:800, innerHeight:600 };
  global.document = { querySelectorAll: () => controls };
  assert.deepEqual(meetingControls(), { leave:false, control:true });
  controls.push(button("Выйти из встречи"));
  assert.deepEqual(meetingControls(), { leave:true, control:true });
  controls.push(button("Leave call"));
  assert.deepEqual(meetingControls(), { leave:false, control:true });
});

test("MTS Link meeting, webinar and English controls are recognized", () => {
  const button = label => ({
    checkVisibility: () => true, getAttribute: () => label, closest: () => null,
    getBoundingClientRect: () => ({ top:10, left:5, width:50, height:50, bottom:60, right:55 })
  });
  global.window = { innerWidth:800, innerHeight:600 };
  for (const [exit, mic] of [["Покинуть встречу","Выключить микрофон"], ["Завершить встречу","Включить микрофон"],
    ["Покинуть вебинар","Выключить микрофон"], ["Leave meeting","Turn off microphone"], ["Finish webinar","Turn on microphone"]]) {
    global.document = { querySelectorAll: () => [button(exit), button(mic), button("Выбрать микрофон")] };
    assert.deepEqual(meetingControls(), { leave:true, control:true });
  }
});

test("production audio processor splits two channels, clips, discards across pause", async () => {
  let TapePCM, chunks = [];
  global.AudioWorkletProcessor = class {
    port = { postMessage: value => chunks.push(structuredClone(value)) };
  };
  global.registerProcessor = (name, handler) => { assert.equal(name,"tape-pcm"); TapePCM = handler; };
  await import("../extension/pcm.js");
  const node = new TapePCM();
  const input = (n,mic,tab) => [[new Float32Array(n).fill(mic)], [new Float32Array(n).fill(tab)]];
  const process = (n,mic,tab) => node.process(input(n,mic,tab), [[new Float32Array(n)]]);
  process(1600,1,1);
  assert.equal(chunks.length,0);
  node.port.onmessage({ data:1 });
  for (let i=0; i<13; i++) process(128,0.5,-0.25);
  assert.equal(chunks.length,1);
  assert.equal(chunks[0].epoch,1);
  assert.equal(chunks[0].mic.byteLength,3200);
  assert.ok(chunks[0].mic.every(s => s === 16384));
  assert.ok(chunks[0].remote.every(s => s === -8192));
  node.port.onmessage({ data:0 });
  process(1600,1,1);
  assert.equal(chunks.length,1);
  node.port.onmessage({ data:3 });
  process(1599,2,-2);
  assert.equal(chunks.length,1);
  process(1,2,-2);
  assert.equal(chunks[1].epoch,3);
  assert.ok(chunks[1].mic.every(s => s === 32767));
  assert.ok(chunks[1].remote.every(s => s === -32768));
  node.port.onmessage({ data:0 });
  process(6000,0,0);
  assert.deepEqual(chunks[2],{ tick:true });
  assert.equal(chunks.length,3);
});

test("run the production extension action and session with synthetic Chrome APIs", async t => {
  const events = {};
  const register = name => ({ addListener(handler) { events[name] = handler; } });
  const button = () => ({
    dataset:{}, hidden:false,
    addEventListener(event, callback) { this[event] = callback; }
  });
  const ui = { header:button(), site:button(), status:button(), choose:button(), close:button() };
  const writes = [], streams = [], routes = [];
  let worklet, popup, disconnected = false;
  const port = {
    onMessage:register("command"), onDisconnect:register("disconnect"),
    postMessage(data) { writes.push(data); }, disconnect() { disconnected = true; }
  };
  global.chrome = {
    action:{ onClicked:register("selected") },
    windows:{ create(args) { popup = args; } },
    tabs:{
      onRemoved:register("removed"), onReplaced:register("replaced"), onUpdated:register("updated"),
      async get(id) {
        assert.equal(id, 72);
        return { url:"https://test.example/j/1?secret=ignored" };
      }
    },
    tabCapture:{
      async getMediaStreamId({ targetTabId }) { assert.equal(targetTabId,72); return "tab-72"; }
    },
    runtime:{
      getURL: name => "chrome-extension://test/" + name,
      connectNative(name) { assert.equal(name,"ru.makeitbeta.tape"); return port; }
    },
    scripting:{
      async executeScript({ target, world, func }) {
        assert.equal(target.tabId,72);
        if (func === installProbe) {
          assert.equal(world,"MAIN");
          return [{ documentId:"one", result:true }];
        }
        assert.deepEqual(target.documentIds, ["one"]);
        if (func === networkState) {
          assert.equal(world,"MAIN");
          return [{ result:{ linked:true, incoming:450 } }];
        }
        assert.equal(world,"ISOLATED");
        assert.equal(func,meetingControls);
        return [{ result:{ leave:true, control:true } }];
      }
    }
  };
  await import("../extension/action.js");
  events.selected({id:72,url:"https://test.example/j/1?secret=ignored"});
  assert.equal(popup.url,"chrome-extension://test/session.html#72");
  global.location = new URL(popup.url);
  global.document = { getElementById:id => ui[id], querySelector:name => ui[name] };
  global.window = { addEventListener() {} };
  global.AudioContext = class {
    constructor(opts = {}) { this.sampleRate = opts.sampleRate || 48000; }
    async resume() { this.state = "running"; }
    close() { this.state = "closed"; }
    destination = "output";
    audioWorklet = { async addModule(name) { assert.equal(name,"pcm.js"); } };
    createMediaStreamSource(stream) {
      return { connect(node, _, index) { routes.push([stream.kind, node === worklet ? index : node]); } };
    }
  };
  global.AudioWorkletNode = class {
    constructor(_, name) { assert.equal(name,"tape-pcm"); worklet = this; }
    port = { postMessage: value => { this.epoch = value; } };
    connect() {}
  };
  Object.defineProperty(navigator,"mediaDevices",{
    configurable:true,
    value:{ async getUserMedia({ audio, video }) {
      assert.equal(video,false);
      const kind = audio === true ? "mic" : "tab";
      if (kind === "tab") assert.deepEqual(audio.mandatory, { chromeMediaSource:"tab", chromeMediaSourceId:"tab-72" });
      const track = { stopped:false, stop() { this.stopped = true; }, addEventListener() {} };
      const stream = { kind, getAudioTracks:() => [track], getTracks:() => [track] };
      streams.push(stream);
      return stream;
    }}
  });
  await import("../extension/session.mjs");
  t.after(() => events.removed(72));
  await ui.choose.click();
  assert.deepEqual(writes, [{ op:"arm", site:"https://test.example/j/1" }]);
  await events.command("armed");
  assert.deepEqual(writes.at(-1), { op:"probe", linked:true, incoming:450, leave:true, control:true });
  assert.equal(streams.length,0);
  await events.command("prepare");
  assert.equal(streams.length,2);
  assert.deepEqual(routes, [["tab","output"], ["mic",0], ["tab",1]]);
  assert.equal(writes.at(-1).op,"available");
  const frame = epoch => worklet.port.onmessage({ data:{
    epoch, mic:new Int16Array(1600).fill(1), remote:new Int16Array(1600).fill(2)
  }});
  frame(1);
  assert.equal(writes.at(-1).op,"available");
  await events.command("go:1");
  frame(1);
  assert.equal(writes.at(-1).mic.length,4268);
  assert.equal(writes.at(-1).sequence,0);
  assert.notEqual(writes.at(-1).mic,writes.at(-1).remote);
  await events.command("ack:1");
  await events.command("pause");
  const count = writes.length;
  frame(1);
  await events.command("go:3");
  frame(1);
  assert.equal(writes.length,count);
  frame(3);
  assert.equal(writes.at(-1).sequence,0);
  assert.equal(writes.at(-1).epoch,3);
  events.removed(73);
  assert.equal(disconnected,false);
  events.updated(72,{status:"loading"});
  assert.equal(writes.at(-1).op,"stop");
  assert.equal(disconnected,true);
  assert.ok(streams.every(s => s.getTracks()[0].stopped));
});
