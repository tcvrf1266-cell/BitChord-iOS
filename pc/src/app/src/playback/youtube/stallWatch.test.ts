import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { STALL_MS, watchStall } from './stallWatch';

class FakeAudio extends EventTarget {
  paused = false;
  ended = false;
  readyState = 2;
}

describe('watchStall', () => {
  let audio: FakeAudio;
  const stalled = vi.fn();

  beforeEach(() => {
    vi.useFakeTimers();
    stalled.mockReset();
    audio = new FakeAudio();
    watchStall(audio as unknown as HTMLAudioElement, stalled);
  });
  afterEach(() => vi.useRealTimers());

  const wait = (ms: number) => vi.advanceTimersByTime(ms);

  it('reports a song that got no bytes for the whole time, once', () => {
    audio.dispatchEvent(new Event('waiting'));
    wait(STALL_MS - 1);
    expect(stalled).not.toHaveBeenCalled();
    wait(1);
    wait(STALL_MS);
    expect(stalled).toHaveBeenCalledTimes(1);
  });

  it.each(['playing', 'pause', 'emptied', 'ended'])('says nothing when %s comes first', (event) => {
    audio.dispatchEvent(new Event('waiting'));
    wait(1000);
    audio.dispatchEvent(new Event(event));
    wait(STALL_MS);
    expect(stalled).not.toHaveBeenCalled();
  });

  it('says nothing when the bytes are there', () => {
    audio.dispatchEvent(new Event('waiting'));
    audio.readyState = 4;
    wait(STALL_MS);
    expect(stalled).not.toHaveBeenCalled();
  });
});
