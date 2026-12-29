// Two synchronized mono channels at 16 kHz, serialized independently.
// AudioWorklet runs outside the browser's main thread. The output is silent.
class TapePCM extends AudioWorkletProcessor {
  constructor() {
    super();
    this.epoch = 0;
    this.elapsed = 0;
    this.pos = 0;
    this.buffers = [new Int16Array(1600), new Int16Array(1600)];
    this.port.onmessage = event => {
      this.epoch = event.data;
      this.pos = 0;
      this.buffers.forEach(b => b.fill(0));
    };
  }
  process(inputs, outputs) {
    this.elapsed += outputs[0][0].length;
    if (this.elapsed >= 12000) {
      this.port.postMessage({ tick:true });
      this.elapsed -= 12000;
    }
    if (!this.epoch) return true;
    const [mic, tab] = inputs;
    if (!mic.length || !tab.length || mic[0].length !== tab[0].length) return true;
    for (let i = 0; i < mic[0].length; i++) {
      for (let ch = 0; ch < 2; ch++) {
        const sample = inputs[ch][0][i];
        this.buffers[ch][this.pos] = Math.max(-32768, Math.min(32767, Math.round(sample * 32768)));
      }
      if (++this.pos === 1600) {
        this.port.postMessage({ epoch: this.epoch, mic: this.buffers[0], remote: this.buffers[1] });
        this.pos = 0;
      }
    }
    return true;
  }
}
registerProcessor("tape-pcm", TapePCM);
