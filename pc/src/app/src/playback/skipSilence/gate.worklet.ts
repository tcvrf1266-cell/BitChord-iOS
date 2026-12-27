/** Listens to a deck beside its way to the speakers; nothing it does can be heard. */
import { SilenceGate, type GateEvent } from './gate';

// AudioWorkletGlobalScope, which the DOM typings don't describe.
declare const sampleRate: number;
declare const currentTime: number;
declare class AudioWorkletProcessor {
  readonly port: MessagePort;
}
declare function registerProcessor(name: string, processor: new () => AudioWorkletProcessor): void;

export interface GateMessage {
  event: GateEvent;
  /** On the audio clock. */
  at: number;
}

class GateProcessor extends AudioWorkletProcessor {
  private readonly gate = new SilenceGate(sampleRate);

  constructor() {
    super();
    this.port.onmessage = () => this.gate.reset();
  }

  process(inputs: Float32Array[][]): boolean {
    const event = this.gate.hear(inputs[0] ?? [], 128);
    if (event) this.port.postMessage({ event, at: currentTime } satisfies GateMessage);
    return true;
  }
}

registerProcessor('silence-gate', GateProcessor);
