/** The equaliser in the audio graph, between the volume and the speakers. */
import type { Curve } from './curve';
import { EqualizerFilters } from './filters';

// AudioWorkletGlobalScope, which the DOM typings don't describe.
declare const sampleRate: number;
declare class AudioWorkletProcessor {
  readonly port: MessagePort;
}
declare function registerProcessor(name: string, processor: new () => AudioWorkletProcessor): void;

export interface EqualizerMessage {
  curve: Curve;
  balance: number;
}

class EqualizerProcessor extends AudioWorkletProcessor {
  private readonly filters = new EqualizerFilters(sampleRate);

  constructor() {
    super();
    this.port.onmessage = (e: MessageEvent<EqualizerMessage>) => this.filters.set(e.data.curve, e.data.balance);
  }

  process(inputs: Float32Array[][], outputs: Float32Array[][]): boolean {
    const [left, right] = outputs[0] ?? [];
    if (!left || !right) return true;
    const source = inputs[0];
    if (source?.[0]) {
      left.set(source[0]);
      right.set(source[1] ?? source[0]);
    }
    // With nothing coming in the outputs are silence, which still lets the filters ring out.
    this.filters.process(left, right);
    return true;
  }
}

registerProcessor('equalizer', EqualizerProcessor);
