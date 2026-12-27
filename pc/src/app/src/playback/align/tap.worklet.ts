/** Hands over what two decks play, frame for frame together; nothing it does can be heard. */

// AudioWorkletGlobalScope, which the DOM typings don't describe.
declare class AudioWorkletProcessor {
  readonly port: MessagePort;
}
declare function registerProcessor(name: string, processor: new () => AudioWorkletProcessor): void;

/** Every STEP samples become their average: enough of the sound to compare, a quarter of the numbers. */
export const STEP = 4;
/** Samples of each deck in one message, after averaging. */
const BATCH = 1_024;

export type TapMessage = [Float32Array, Float32Array];

class TapProcessor extends AudioWorkletProcessor {
  private takes: TapMessage = [new Float32Array(BATCH), new Float32Array(BATCH)];
  private filled = 0;

  process(inputs: Float32Array[][]): boolean {
    for (let at = 0; at < 128; at += STEP) {
      for (const n of [0, 1] as const) {
        const channels = inputs[n] ?? [];
        let sum = 0;
        for (const channel of channels) for (let i = at; i < at + STEP; i++) sum += channel[i]!;
        this.takes[n][this.filled] = channels.length ? sum / (channels.length * STEP) : 0;
      }
      if (++this.filled < BATCH) continue;
      this.port.postMessage(this.takes, [this.takes[0].buffer, this.takes[1].buffer]);
      this.takes = [new Float32Array(BATCH), new Float32Array(BATCH)];
      this.filled = 0;
    }
    return true;
  }
}

registerProcessor('copy-tap', TapProcessor);
