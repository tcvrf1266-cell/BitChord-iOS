import { beforeEach, describe, expect, it } from 'vitest';
import { resetKaraoke, setKaraokeBalance, setKaraokeFeature, toggleKaraokeSlider, useKaraoke } from './store';

const now = () => {
  const { open, balance, on } = useKaraoke.getState();
  return { open, balance, on };
};

describe('the karaoke slider', () => {
  beforeEach(() => {
    resetKaraoke();
    setKaraokeFeature(true);
  });

  it('separates while it is open, or closed away from the centre', () => {
    toggleKaraokeSlider();
    expect(now()).toEqual({ open: true, balance: 0, on: true });
    setKaraokeBalance(-0.5);
    toggleKaraokeSlider();
    expect(now()).toEqual({ open: false, balance: -0.5, on: true });
    toggleKaraokeSlider();
    setKaraokeBalance(0);
    toggleKaraokeSlider();
    expect(now()).toEqual({ open: false, balance: 0, on: false });
  });

  it('snaps to the centre, and stays within its two ends', () => {
    toggleKaraokeSlider();
    for (const [asked, kept] of [[0.05, 0], [-0.05, 0], [0.07, 0.07], [3, 1], [-3, -1], [NaN, 0]] as const) {
      setKaraokeBalance(asked);
      expect(useKaraoke.getState().balance).toBe(kept);
    }
  });

  it('goes back to the original mix for another song, and when it is turned off', () => {
    toggleKaraokeSlider();
    setKaraokeBalance(1);
    resetKaraoke();
    expect(now()).toEqual({ open: false, balance: 0, on: false });
    toggleKaraokeSlider();
    setKaraokeBalance(1);
    setKaraokeFeature(false);
    expect(now()).toEqual({ open: false, balance: 0, on: false });
    toggleKaraokeSlider();
    expect(useKaraoke.getState().on).toBe(false);
  });
});
