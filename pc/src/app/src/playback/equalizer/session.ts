/**
 * Puts the equaliser in the player's Web Audio graph while it is on, and takes it out
 * again when it is off: with it off the sound reaches the speakers untouched.
 */
import { logTo } from '@/playback/trackLog';
import { flatCurve } from './curve';
import type { EqualizerMessage } from './equalizer.worklet';
import workletUrl from './equalizer.worklet.ts?worker&url';
import { curveOf, useEqualizer } from './store';

/** Long enough for the filters to glide to flat before they are taken out. */
const GLIDE_OUT_MS = 250;

export interface EqualizerSession {
  /** Follows the settings; harmless when nothing changed. */
  sync: () => void;
}

export function createEqualizer(ctx: AudioContext, master: AudioNode): EqualizerSession {
  let node: AudioWorkletNode | null = null;
  let loading = false;
  /** Filters that stopped once are not tried again on this visit. */
  let broken = false;
  let leaving: ReturnType<typeof setTimeout> | undefined;

  const post = (message: EqualizerMessage) => node?.port.postMessage(message);

  function sync() {
    const settings = useEqualizer.getState();
    if (settings.enabled) {
      clearTimeout(leaving);
      leaving = undefined;
      if (node) post({ curve: curveOf(settings), balance: settings.balance });
      else if (!loading && !broken) void enter();
    } else if (node && leaving === undefined) {
      post({ curve: flatCurve(), balance: 0 });
      leaving = setTimeout(leave, GLIDE_OUT_MS);
    }
  }

  async function enter() {
    loading = true;
    try {
      await ctx.audioWorklet.addModule(workletUrl);
      const made = new AudioWorkletNode(ctx, 'equalizer', { outputChannelCount: [2] });
      made.onprocessorerror = () => {
        logTo('equalizer', 'error', 'the filters stopped; playing without them');
        broken = true;
        leave();
        useEqualizer.setState({ failed: true });
      };
      made.connect(ctx.destination);
      master.disconnect();
      master.connect(made);
      node = made;
      useEqualizer.setState({ failed: false });
      logTo('equalizer', 'info', `on at ${ctx.sampleRate} Hz`);
    } catch (error) {
      logTo('equalizer', 'error', `couldn't load: ${String(error)}`);
      useEqualizer.setState({ failed: true });
      return;
    } finally {
      loading = false;
    }
    sync();
  }

  function leave() {
    leaving = undefined;
    if (!node) return;
    master.disconnect();
    master.connect(ctx.destination);
    node.disconnect();
    node.port.close();
    node = null;
    logTo('equalizer', 'info', 'off');
  }

  return { sync };
}
