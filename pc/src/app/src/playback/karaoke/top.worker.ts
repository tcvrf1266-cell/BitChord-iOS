/**
 * BitChord: the graphics card's model in a worker of its own (topVoice.ts), answering as
 * karaoke.worker.ts does. Whatever stops it is said once, and the next model down goes on.
 */
import type { MaskRequest, MaskResponse } from './karaoke.worker';
import { type Card, openCard, TOP_MODEL, topMask } from './topVoice';

const say = (m: MaskResponse, transfer: Transferable[] = []) => postMessage(m, { transfer });
let opened: Promise<Card> | null = null;

const answer = async (e: MessageEvent<MaskRequest>) => {
  const { id, index, left, right, modelBase } = e.data;
  try {
    const from = performance.now();
    const first = !opened;
    opened ??= openCard(modelBase + TOP_MODEL, (why) => say({ gone: why }));
    const card = await opened;
    if (first) say({ note: `the graphics card is ${card.name}, its model opened in ${((performance.now() - from) / 1000).toFixed(1)}s` });
    const mask = await topMask(card, left, right);
    say({ id, index, values: mask.values, frames: mask.frames }, [mask.values.buffer as ArrayBuffer]);
  } catch (error) {
    say({ gone: error instanceof Error ? error.message : String(error) });
  }
};

// As in karaoke.worker.ts: not in the threads ONNX Runtime starts from this same file.
if (!self.name.startsWith('em-pthread')) self.onmessage = answer;
