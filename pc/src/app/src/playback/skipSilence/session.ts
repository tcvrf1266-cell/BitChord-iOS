/** Puts a gate beside each deck while "Skip silence" is on, and takes them out when it is off. */
import { logTo } from '@/playback/trackLog';
import type { GateMessage } from './gate.worklet';
import workletUrl from './gate.worklet.ts?worker&url';
import type { Skipper } from './skipper';

export interface GatedDeck {
  audio: HTMLAudioElement;
  /** Where the deck's sound can be heard before its volume. */
  output: AudioNode;
  skipper: Skipper;
}

const STARTS = ['playing', 'seeked'] as const;

export interface SkipSilenceSession {
  sync: (on: boolean) => void;
}

export function createSkipSilence(ctx: AudioContext, decks: GatedDeck[]): SkipSilenceSession {
  let gates: { deck: GatedDeck; node: AudioWorkletNode; restart: () => void }[] = [];
  let wanted = false;
  let loading = false;

  async function enter() {
    loading = true;
    try {
      await ctx.audioWorklet.addModule(workletUrl);
      if (!wanted) return;
      gates = decks.map((deck) => {
        const node = new AudioWorkletNode(ctx, 'silence-gate', { numberOfOutputs: 0 });
        node.port.onmessage = ({ data }: MessageEvent<GateMessage>) =>
          deck.skipper.hear(data.event, Math.max(0, ctx.currentTime - data.at));
        // The silence before a song starts or lands somewhere is no part of it.
        const restart = () => {
          if (!deck.skipper.skipping) node.port.postMessage(null);
        };
        for (const event of STARTS) deck.audio.addEventListener(event, restart);
        deck.output.connect(node);
        return { deck, node, restart };
      });
      logTo('silence', 'info', 'on');
    } catch (error) {
      logTo('silence', 'error', `couldn't load: ${String(error)}`);
    } finally {
      loading = false;
    }
  }

  function leave() {
    for (const { deck, node, restart } of gates) {
      for (const event of STARTS) deck.audio.removeEventListener(event, restart);
      deck.skipper.stop();
      deck.output.disconnect(node);
      node.port.close();
    }
    if (gates.length) logTo('silence', 'info', 'off');
    gates = [];
  }

  return {
    sync(on) {
      wanted = on;
      if (!on) leave();
      else if (!gates.length && !loading) void enter();
    },
  };
}
