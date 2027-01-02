import { hexColor, isPalette } from '@/lib/accentPalette';
import { create } from 'zustand';
import { addonsEditor, ensureAddonsLoaded, MAX_LENGTH_SLACK_SEC, MIN_LENGTH_SLACK_SEC, useAddons, type AddonConfig } from '@/addons/store';
import { changeAi, useAi, type AiSettings } from '@/ai/store';
import { isProvider, PROVIDER_IDS } from '@/ai/models';
import { useAppleSettings } from '@/data/apple/motionArt';
import { useSpotifySettings } from '@/data/spotify/canvas';
import { desktop, type ProfileChanges, type ProfileView } from '@/desktop';
import { ytAuthQueryKey, ytAuthSnapshot } from '@/extension/useYtAuth';
import { queryClient } from '@/lib/queryClient';
import { useLyricsSettings } from '@/lyrics/settings';
import { useSongDelays } from '@/lyrics/songDelays';
import { useReplaySettings } from '@/playback/listening';
import { setKaraokeFeature, useKaraoke } from '@/playback/karaoke/store';
import { setSleepFadeOut, useSleepTimer } from '@/playback/sleepTimer';
import { QUALITY_STEPS, useQuality, type QualityStep } from '@/playback/quality';
import { useSkipSilence } from '@/playback/skipSilence/store';
import { CROSSFADE_CHOICES, isRemote, usePlayer, type RepeatMode } from '@/state/player';
import { useMuted } from '@/state/mutedArtists';
import { useHidden, usePreferences } from '@/state/preferences';
import { useLayout } from '@/state/layout';
import { usePins } from '@/state/pins';
import { useUi, type ThemePreference } from '@/state/ui';

/**
 * The page's half of the profile sync (desktop/src/profile.ts): what the player, the lyrics, the
 * add-ons and the looks are set to, in the names the iPhone and the television give the same
 * settings, and how to set them to what another device chose. The keys never come here.
 */
export const useProfile = create<{ view: ProfileView | null }>()(() => ({ view: null }));

export const profileOffered = (view: ProfileView | null) => !!view && view.status !== 'unavailable';

/** Media3's numbers, which the phones store. */
const REPEAT: RepeatMode[] = ['off', 'one', 'all'];

/** The length offered here that is nearest to another device's. */
const nearestCrossfade = (sec: number) => CROSSFADE_CHOICES.reduce((best, choice) => (Math.abs(choice - sec) < Math.abs(best - sec) ? choice : best));

export function heldSettings(): Record<string, string | number | boolean> {
  const player = usePlayer.getState();
  const addons = useAddons.getState();
  const lyrics = useLyricsSettings.getState();
  const ai = useAi.getState().settings;
  const preferences = usePreferences.getState();
  return {
    audio_quality_wifi: useQuality.getState().step,
    theme_mode: useUi.getState().theme.toUpperCase(),
    crossfade_seconds: player.crossfadeSec,
    automix_mix_bars: player.automixBars,
    skip_silence: useSkipSilence.getState().on,
    pure_black: preferences.pureBlack,
    pure_black_player: preferences.pureBlackPlayer,
    hide_recents: preferences.hideRecents,
    hide_home_videos: preferences.hideHomeVideos,
    hide_top_picks: preferences.hideTopPicks,
    hide_home_moods: preferences.hideHomeMoods,
    queue_no_duplicates: preferences.noDuplicates,
    shuffle_library_when_empty: preferences.shuffleWhenEmpty,
    show_best_part: preferences.bestPart,
    adaptive_audio_quality: preferences.adaptiveQuality,
    automix_lyric_safe: preferences.automixLyricSafe,
    // On from the start on the iPhone and off here: shared only once somebody has chosen.
    ...(preferences.albumMixChosen && { automix_same_album: player.automixSameAlbum }),
    dont_repeat_suggestions: preferences.dontRepeat,
    show_queue_history: preferences.queueHistory,
    show_total_duration: preferences.totalDuration,
    reduce_animation: preferences.reduceAnimation,
    tinted_mini_player: preferences.tintedPlayer,
    lyrics_blur: preferences.lyricsBlur,
    sleep_timer_fade_out: useSleepTimer.getState().fadeOut,
    onboarding_done: preferences.onboardingDone,
    accent_palette: preferences.palette,
    ...(preferences.customAccent && { custom_accent_hex: preferences.customAccent.toUpperCase() }),
    hidden_songs_v1: useHidden.getState().text,
    muted_artists_v1: useMuted.getState().text,
    tab_layout_v1: useLayout.getState().text,
    home_pins_v2: usePins.getState().text,
    smart_fade_enabled: player.automix,
    karaoke_separation: useKaraoke.getState().feature,
    autoplay: player.autoplay,
    prefer_music_only: player.preferMusicOnly,
    show_nerd_stats: player.showNerdStats,
    // While another device plays, these two say how that one is set.
    ...(!isRemote() && { shuffle_enabled: player.shuffle, repeat_mode: REPEAT.indexOf(player.repeat) }),
    upgrade_length_slack_seconds: addons.lengthSlackSec,
    direct_source_stream: addons.directSourceStream,
    prioritize_syllable_sync: lyrics.preferSyllables,
    lyrics_offset_ms: lyrics.offsetMs,
    song_lyrics_offsets: useSongDelays.getState().text,
    translation_language: lyrics.translateTo,
    replay_genres: useReplaySettings.getState().genres,
    animated_canvas: useAppleSettings.getState().motion,
    disable_spotify_canvas: !useSpotifySettings.getState().canvas,
    ai_playlist_provider: ai.preferred,
    ai_playlist_auto_retry: ai.autoRetry,
    ai_playlist_fast_answers: ai.fastAnswers,
    ai_playlist_use_taste: ai.useTaste,
    ai_playlist_by_minutes: ai.byMinutes,
    ai_playlist_song_count: ai.songs,
    ai_playlist_minutes: ai.minutes,
    ...Object.fromEntries(PROVIDER_IDS.map((id) => [`ai_playlist_model_${id}`, ai.models[id] ?? ''])),
  };
}

export function takeSettings(settings: ProfileChanges['settings']): void {
  const has = <T extends 'string' | 'number' | 'boolean'>(name: string, type: T) =>
    (typeof settings[name] === type ? settings[name] : undefined) as { string: string; number: number; boolean: boolean }[T] | undefined;
  const on = (name: string, apply: (on: boolean) => void, now?: boolean) => {
    const value = has(name, 'boolean');
    if (value !== undefined && value !== now) apply(value);
  };
  const player = usePlayer.getState();

  const step = has('audio_quality_wifi', 'string');
  if (step && QUALITY_STEPS.includes(step as QualityStep)) useQuality.getState().setStep(step as QualityStep);
  const theme = has('theme_mode', 'string')?.toLowerCase();
  if (theme === 'light' || theme === 'dark' || theme === 'system') useUi.getState().setTheme(theme satisfies ThemePreference);

  // Setting a crossfade turns Automix off here, which nobody asked for.
  const automix = has('smart_fade_enabled', 'boolean') ?? player.automix;
  const crossfade = has('crossfade_seconds', 'number');
  if (crossfade !== undefined) player.setCrossfade(nearestCrossfade(crossfade));
  if (usePlayer.getState().automix !== automix) player.setAutomix(automix);

  const bars = has('automix_mix_bars', 'number');
  if (bars !== undefined && bars !== player.automixBars) player.setAutomixBars(bars === 4 ? 4 : 8);

  on('skip_silence', useSkipSilence.getState().setOn, useSkipSilence.getState().on);
  const { change } = usePreferences.getState();
  on('pure_black', (pureBlack) => change({ pureBlack }));
  on('pure_black_player', (pureBlackPlayer) => change({ pureBlackPlayer }));
  on('hide_recents', (hideRecents) => change({ hideRecents }));
  on('hide_home_videos', (hideHomeVideos) => change({ hideHomeVideos }));
  on('hide_top_picks', (hideTopPicks) => change({ hideTopPicks }));
  on('hide_home_moods', (hideHomeMoods) => change({ hideHomeMoods }));
  on('queue_no_duplicates', (noDuplicates) => change({ noDuplicates }));
  on('shuffle_library_when_empty', (shuffleWhenEmpty) => change({ shuffleWhenEmpty }));
  on('show_best_part', (bestPart) => change({ bestPart }));
  on('adaptive_audio_quality', (adaptiveQuality) => change({ adaptiveQuality }));
  on('automix_lyric_safe', (automixLyricSafe) => change({ automixLyricSafe }));
  on('automix_same_album', player.setAutomixSameAlbum);
  on('dont_repeat_suggestions', (dontRepeat) => change({ dontRepeat }));
  on('show_queue_history', (queueHistory) => change({ queueHistory }));
  on('show_total_duration', (totalDuration) => change({ totalDuration }));
  on('reduce_animation', (reduceAnimation) => change({ reduceAnimation }));
  on('tinted_mini_player', (tintedPlayer) => change({ tintedPlayer }));
  on('lyrics_blur', (lyricsBlur) => change({ lyricsBlur }));
  on('sleep_timer_fade_out', setSleepFadeOut, useSleepTimer.getState().fadeOut);
  on('onboarding_done', (onboardingDone) => change({ onboardingDone }));
  const palette = has('accent_palette', 'string');
  if (isPalette(palette)) change({ palette });
  const customAccent = hexColor(has('custom_accent_hex', 'string') ?? '');
  if (customAccent) change({ customAccent });
  const hidden = has('hidden_songs_v1', 'string');
  if (hidden !== undefined) useHidden.getState().take(hidden);
  const muted = has('muted_artists_v1', 'string');
  if (muted !== undefined) useMuted.getState().take(muted);
  const layout = has('tab_layout_v1', 'string');
  if (layout !== undefined) useLayout.getState().take(layout);
  const pins = has('home_pins_v2', 'string');
  if (pins !== undefined) usePins.getState().take(pins);
  on('karaoke_separation', setKaraokeFeature, useKaraoke.getState().feature);
  on('autoplay', player.setAutoplay, player.autoplay);
  on('prefer_music_only', player.setPreferMusicOnly, player.preferMusicOnly);
  on('show_nerd_stats', player.setShowNerdStats);
  if (!isRemote()) {
    on('shuffle_enabled', player.toggleShuffle, player.shuffle);
    const repeat = REPEAT[has('repeat_mode', 'number') ?? -1];
    if (repeat && repeat !== player.repeat) player.setRepeat(repeat);
  }

  const addons = useAddons.getState();
  const slack = has('upgrade_length_slack_seconds', 'number');
  if (slack !== undefined) addons.setLengthSlackSec(Math.min(MAX_LENGTH_SLACK_SEC, Math.max(MIN_LENGTH_SLACK_SEC, slack)));
  on('direct_source_stream', addons.setDirectSourceStream);

  on('prioritize_syllable_sync', useLyricsSettings.getState().setPreferSyllables);
  const offset = has('lyrics_offset_ms', 'number');
  if (offset !== undefined) useLyricsSettings.getState().setOffsetMs(offset);
  const songDelays = has('song_lyrics_offsets', 'string');
  if (songDelays !== undefined) useSongDelays.getState().take(songDelays);
  const language = has('translation_language', 'string');
  if (language !== undefined) useLyricsSettings.getState().setTranslateTo(language);
  on('replay_genres', useReplaySettings.getState().setGenres);
  on('animated_canvas', useAppleSettings.getState().setMotion);
  on('disable_spotify_canvas', (off) => useSpotifySettings.getState().setCanvas(!off));

  const ai: Partial<AiSettings> = {};
  const provider = has('ai_playlist_provider', 'string');
  if (provider && isProvider(provider)) ai.preferred = provider;
  on('ai_playlist_auto_retry', (value) => (ai.autoRetry = value));
  on('ai_playlist_fast_answers', (value) => (ai.fastAnswers = value));
  on('ai_playlist_use_taste', (value) => (ai.useTaste = value));
  on('ai_playlist_by_minutes', (value) => (ai.byMinutes = value));
  ai.songs = has('ai_playlist_song_count', 'number') ?? useAi.getState().settings.songs;
  ai.minutes = has('ai_playlist_minutes', 'number') ?? useAi.getState().settings.minutes;
  const models = { ...useAi.getState().settings.models };
  for (const id of PROVIDER_IDS) {
    const model = has(`ai_playlist_model_${id}`, 'string');
    if (model) models[id] = model;
    else if (model === '') delete models[id];
  }
  changeAi({ ...ai, models });
}

/** The profile's add-ons, keeping what only this computer knows of the ones it already has. */
export function takeAddons(shared: NonNullable<ProfileChanges['addons']>): void {
  const here = new Map(useAddons.getState().sources.map((source) => [source.baseUrl, source]));
  addonsEditor.replaceAll(
    shared.map(({ label, baseUrl, enabled, pickedQuality }): AddonConfig => {
      const known = here.get(baseUrl) ?? { id: crypto.randomUUID(), qualityOptions: [], bitchordAuth: null, downloadsAllowed: null };
      return { ...known, label, baseUrl, enabled, pickedQuality };
    }),
  );
}

function report(answering?: number): void {
  const { sources, listRead } = useAddons.getState();
  const { signedIn, active } = ytAuthSnapshot();
  desktop?.profile?.report(
    {
      account: signedIn && active ? active.id : null,
      settings: heldSettings(),
      addons: sources.map(({ label, baseUrl, enabled, pickedQuality }) => ({ label, baseUrl, enabled, pickedQuality })),
      addonsRead: listRead,
    },
    answering,
  );
}

/** Runs only in the desktop app, for as long as the window lives. */
export function startProfile(): (() => void) | undefined {
  const api = desktop?.profile;
  if (!api) return;
  const stops: (() => void)[] = [api.onView((view) => useProfile.setState({ view }))];
  let stopped = false;
  void api.view().then(async (view) => {
    useProfile.setState({ view });
    if (stopped || !profileOffered(view)) return;
    await ensureAddonsLoaded();
    if (stopped) return;
    let last = '';
    let waiting: number | undefined;
    // The player's store changes with every second of a song: only what the profile holds counts.
    const look = () => {
      window.clearTimeout(waiting);
      waiting = window.setTimeout(() => {
        const now = JSON.stringify([heldSettings(), useAddons.getState().sources, ytAuthSnapshot().active?.id, ytAuthSnapshot().signedIn]);
        if (now !== last) {
          last = now;
          report();
        }
      }, 500);
    };
    stops.push(
      api.onWrite((id, { settings, addons }) => {
        takeSettings(settings);
        if (addons) takeAddons(addons);
        report(id);
      }),
      ...[usePlayer, useQuality, useUi, useAddons, useLyricsSettings, useAppleSettings, useSpotifySettings, useAi, useReplaySettings, useSkipSilence, usePreferences, useHidden, useMuted, useLayout, usePins, useSongDelays, useKaraoke, useSleepTimer].map((store) => store.subscribe(look)),
      queryClient.getQueryCache().subscribe((event) => {
        if (event.type === 'updated' && event.query.queryHash === JSON.stringify(ytAuthQueryKey)) look();
      }),
    );
    look();
  });
  return () => {
    stopped = true;
    stops.forEach((stop) => stop());
  };
}
