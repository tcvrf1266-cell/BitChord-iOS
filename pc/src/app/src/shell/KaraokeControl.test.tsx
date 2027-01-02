// @vitest-environment happy-dom
import { act } from 'react';
import { createRoot, type Root } from 'react-dom/client';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { create } from 'zustand';

vi.mock('@/state/player', () => ({
  usePlayer: create(() => ({ nowPlaying: { videoId: 'a' }, automix: true, crossfadeSec: 0 })),
}));

import { resetKaraoke, setKaraokeFeature, useKaraoke } from '@/playback/karaoke/store';
import { LyricsFoot } from './KaraokeControl';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

describe('the microphone under the lyrics', () => {
  let root: Root;
  const mic = () => document.querySelector<HTMLButtonElement>('button[aria-pressed]')!;
  const slider = () => document.querySelector<HTMLElement>('[role=slider]');
  const press = (key: string) => act(() => void slider()!.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true })));

  beforeEach(() => {
    resetKaraoke();
    setKaraokeFeature(false);
    const host = document.body.appendChild(document.createElement('div'));
    root = createRoot(host);
    act(() => root.render(<LyricsFoot low />));
  });
  afterEach(() => {
    act(() => root.unmount());
    document.body.innerHTML = '';
  });

  it('is there before Karaoke was ever turned on, and asks first', () => {
    act(() => mic().click());
    expect(slider()).toBeNull();
    const buttons = document.querySelectorAll<HTMLButtonElement>('[role=alertdialog] button');
    act(() => buttons[buttons.length - 1]!.click());
    expect(useKaraoke.getState()).toMatchObject({ feature: true, open: true });
    expect(slider()).not.toBeNull();
  });

  it('moves with the arrows, both ways from the original mix, and keeps them from the player', () => {
    act(() => setKaraokeFeature(true));
    act(() => mic().click());
    const heard = vi.fn();
    window.addEventListener('keydown', heard);
    press('ArrowUp');
    expect(slider()!.getAttribute('aria-valuetext')).toBe('10% less music');
    press('End');
    expect(slider()!.getAttribute('aria-valuetext')).toBe('100% less voice');
    press('Enter');
    expect(slider()!.getAttribute('aria-valuetext')).toBe('Original mix');
    window.removeEventListener('keydown', heard);
    expect(heard).not.toHaveBeenCalled();
  });

  it('stays lit with the slider put away off its centre', () => {
    act(() => setKaraokeFeature(true));
    act(() => mic().click());
    press('End');
    act(() => mic().click());
    expect(slider()).toBeNull();
    expect(mic().getAttribute('aria-pressed')).toBe('true');
  });

  it('says which voice sings, and that a better one is on its way', () => {
    act(() => setKaraokeFeature(true));
    act(() => mic().click());
    const says = () => document.querySelector('[role=status]')!.textContent;
    act(() => useKaraoke.setState({ status: 'singing', quality: 'high', better: true }));
    expect(says()).toMatch(/^High-quality voiceThe best-quality voice is getting ready/);
    act(() => useKaraoke.setState({ quality: 'top', better: false }));
    expect(says()).toMatch(/^Best-quality voice/);
    expect(says()).not.toContain('getting ready');
  });
});
