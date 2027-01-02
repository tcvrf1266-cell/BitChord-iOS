// @vitest-environment happy-dom
import { beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('@/extension/bridge', () => ({ getBridge: () => ({ call: async () => ({}) }) }));

const { heldSettings, takeAddons, takeSettings } = await import('./profile');
const { useAddons } = await import('@/addons/store');
const { useAi } = await import('@/ai/store');
const { useQuality } = await import('@/playback/quality');
const { usePlayer } = await import('@/state/player');
const { usePreferences } = await import('@/state/preferences');

describe('the page’s half of the profile', () => {
  beforeEach(() => usePlayer.setState({ automix: false, crossfadeSec: 0, repeat: 'off', shuffle: false }));

  it('takes settings in the phones’ names and says them back the same', () => {
    const taken = {
      audio_quality_wifi: 'HIGH',
      crossfade_seconds: 6,
      automix_mix_bars: 4,
      smart_fade_enabled: true,
      repeat_mode: 1,
      shuffle_enabled: true,
      karaoke_separation: true,
      dont_repeat_suggestions: true,
      show_queue_history: true,
      show_total_duration: true,
      reduce_animation: true,
      tinted_mini_player: true,
      lyrics_blur: false,
      sleep_timer_fade_out: false,
      disable_spotify_canvas: true,
      lyrics_offset_ms: 300,
      replay_genres: false,
      ai_playlist_song_count: 40,
      ai_playlist_model_groq: 'llama',
    };
    takeSettings(taken);
    expect(heldSettings()).toMatchObject(taken);
    expect(useQuality.getState().step).toBe('HIGH');
    expect(usePlayer.getState()).toMatchObject({ repeat: 'one', automix: true, crossfadeSec: 6 });
    expect(useAi.getState().settings).toMatchObject({ songs: 40, models: { groq: 'llama' } });
  });

  it('a crossfade alone leaves Automix as it is, and lands on a length offered here', () => {
    usePlayer.setState({ automix: true });
    takeSettings({ crossfade_seconds: 11 });
    expect(usePlayer.getState()).toMatchObject({ automix: true, crossfadeSec: 12 });
  });

  it('reads any blend length it does not offer as eight bars', () => {
    usePlayer.getState().setAutomixBars(4);
    takeSettings({ automix_mix_bars: 16 });
    expect(heldSettings()).toMatchObject({ automix_mix_bars: 8 });
  });

  it('shares Mix Album Tracks only once it has been chosen, here or elsewhere', () => {
    usePreferences.getState().change({ albumMixChosen: false });
    expect(heldSettings()).not.toHaveProperty('automix_same_album');
    takeSettings({ automix_same_album: true });
    expect(usePlayer.getState().automixSameAlbum).toBe(true);
    expect(heldSettings()).toMatchObject({ automix_same_album: true });
    usePlayer.getState().setAutomixSameAlbum(false);
    expect(heldSettings()).toMatchObject({ automix_same_album: false });
  });

  it('ignores what makes no sense', () => {
    const before = heldSettings();
    takeSettings({ audio_quality_wifi: 'ATMOS', theme_mode: 3, repeat_mode: 9, ai_playlist_provider: 'someone' });
    expect(heldSettings()).toEqual(before);
  });

  it('keeps what only this computer knows of an add-on', () => {
    const muzo = { id: '1', label: 'Muzo', baseUrl: 'https://a.example/1', enabled: true, qualityOptions: [{ value: 'x', label: 'X' }], pickedQuality: null, bitchordAuth: false };
    useAddons.setState({ sources: [muzo as never] });
    takeAddons([
      { label: 'New', baseUrl: 'https://a.example/2', enabled: true, pickedQuality: null },
      { label: 'Muzo', baseUrl: 'https://a.example/1', enabled: false, pickedQuality: 'x' },
    ]);
    const [added, kept] = useAddons.getState().sources;
    expect(kept).toEqual({ ...muzo, enabled: false, pickedQuality: 'x' });
    expect(added).toMatchObject({ label: 'New', qualityOptions: [] });
    expect(added!.id).not.toBe('1');
  });
});
