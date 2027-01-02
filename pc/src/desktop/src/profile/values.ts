import { createHash } from 'node:crypto';
import type { Snapshot } from './merge';

/**
 * Everything the profile sync carries apart from the listening, in the keys and the spelling of
 * the iPhone's ProfileValues.swift and the television's ProfileValues.kt: `set.` a setting, `cred.`
 * a key or a sign-in, `src.` a music source, `def.` one of the iPhone's own lists. What this app has no place for stays in the shared
 * copy untouched.
 *
 * Left out: the YouTube Music sign-in, downloads, anything the app can fetch again, and what
 * describes one device: volume, the equaliser, windows and folders.
 */
export type Value = string | number | boolean;
export type SettingType = 'string' | 'int' | 'float' | 'bool';

/** An add-on as every device knows it, without what it says of itself. */
export interface SharedAddon {
  label: string;
  baseUrl: string;
  enabled: boolean;
  pickedQuality: string | null;
}

/** What one side of the app holds, and how to write to it. */
export interface Holding {
  settings: Record<string, Value>;
  credentials: Record<string, string>;
  addons: SharedAddon[];
  /**
   * The start of the keys whose store isn't there: a new installation's, or one that was lost.
   * Nothing is missing from it because somebody removed it.
   */
  lost: string[];
}

/** Changes to write; a null credential is removed, and `addons` is the whole list. */
export interface Changes {
  settings: Record<string, Value>;
  credentials: Record<string, string | null>;
  addons: SharedAddon[] | null;
}

const SETTING = 'set.';
const CREDENTIAL = 'cred.';
const DEFAULT = 'def.';
const ADDON = 'src.addon.';
const ADDON_ORDER = 'src.order';

export const AI_KEYS = ['gemini', 'groq', 'openrouter'].map((service) => `ai_playlist_key_${service}`);

/** This computer keeps it for BitChord Connect; it is made by the phone and never changed here. */
export const CONNECT_SECRET = 'connect_profile_secret';

const CREDENTIALS = new Set(['lastfm_session_key', 'lastfm_api_key', 'lastfm_secret', 'listenbrainz_token', 'spotify_spdc_token', 'webdav_password', 'smb_password', CONNECT_SECRET, ...AI_KEYS]);

const ofType = (type: SettingType, names: string) =>
  names
    .trim()
    .split(/\s+/)
    .map((name) => [name, type] as const);

/** The iPhone's lists shared as they are, held here as the text inside them. '' is a list never made. */
const LISTS = new Set(['hidden_songs_v1', 'muted_artists_v1', 'tab_layout_v1', 'home_pins_v2']);

/** The settings this app shares, with the type the phones store them as: a value of another type isn't taken. */
export const SETTINGS: ReadonlyMap<string, SettingType> = new Map<string, SettingType>([
  ...ofType(
    'string',
    `audio_quality_wifi theme_mode lastfm_username translation_language song_lyrics_offsets
     accent_palette custom_accent_hex ai_playlist_provider ai_playlist_model_gemini ai_playlist_model_groq ai_playlist_model_openrouter
     webdav_url webdav_username smb_host smb_share smb_base_path smb_username`,
  ),
  ...ofType(
    'int',
    `upgrade_length_slack_seconds crossfade_seconds automix_mix_bars repeat_mode lyrics_offset_ms scrobble_min_duration scrobble_delay_seconds
     ai_playlist_song_count ai_playlist_minutes`,
  ),
  ...ofType('float', 'scrobble_delay_percent'),
  ...ofType(
    'bool',
    `direct_source_stream smart_fade_enabled skip_silence autoplay pure_black pure_black_player hide_recents hide_home_videos hide_top_picks hide_home_moods queue_no_duplicates shuffle_library_when_empty show_best_part adaptive_audio_quality automix_lyric_safe automix_same_album onboarding_done
     dont_repeat_suggestions show_queue_history show_total_duration reduce_animation tinted_mini_player lyrics_blur sleep_timer_fade_out
     shuffle_enabled karaoke_separation prefer_music_only show_nerd_stats
     animated_canvas disable_spotify_canvas prioritize_syllable_sync replay_genres
     lastfm_scrobble_enabled lastfm_now_playing lastfm_primary_artist_only listenbrainz_enabled listenbrainz_primary_artist_only
     ai_playlist_auto_retry ai_playlist_fast_answers ai_playlist_use_taste ai_playlist_by_minutes`,
  ),
]);

function encode(type: SettingType, value: Value): string | null {
  const fits =
    type === 'string' ? typeof value === 'string' : type === 'bool' ? typeof value === 'boolean' : typeof value === 'number' && Number.isFinite(value);
  if (!fits) return null;
  return JSON.stringify({ type, value: String(type === 'int' ? Math.round(value as number) : value) });
}

function decode(name: string, text: string): Value | null {
  try {
    const { type, value } = JSON.parse(text) as { type?: unknown; value?: unknown };
    if (type !== SETTINGS.get(name) || typeof value !== 'string') return null;
    if (type === 'string') return value;
    if (type === 'bool') return value === 'true' ? true : value === 'false' ? false : null;
    const number = Number(value);
    return value.trim() && Number.isFinite(number) ? (type === 'int' ? Math.round(number) : number) : null;
  } catch {
    return null;
  }
}

/** Which device it is, or whose account: not for a file that may go to somebody else. */
const NOT_IN_A_FILE = new Set(['lastfm_username', 'webdav_url', 'webdav_username', 'smb_host', 'smb_share', 'smb_base_path', 'smb_username']);

/** [settings] as the phones' exported file writes them (Backup.kt, ReplayBackup.swift): each with its type. */
export function settingsForFile(settings: Record<string, Value>): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(settings).flatMap(([name, value]) => {
      const type = SETTINGS.get(name);
      const text = type && !NOT_IN_A_FILE.has(name) ? encode(type, value) : null;
      return text ? [[name, JSON.parse(text) as unknown]] : [];
    }),
  );
}

/** The settings of such a file that this app has too. */
export function settingsOfFile(raw: unknown): Record<string, Value> {
  if (!raw || typeof raw !== 'object') return {};
  return Object.fromEntries(
    Object.entries(raw).flatMap(([name, held]) => {
      const value = NOT_IN_A_FILE.has(name) ? null : decode(name, JSON.stringify(held));
      return value === null ? [] : [[name, value]];
    }),
  );
}

const PLIST = 'bplist00';

/** [text] as the iPhone's UserDefaults share a piece of data: a binary property list holding only that. */
export function plistOf(text: string): string {
  const data = Buffer.from(text, 'utf8');
  const { length } = data;
  let head: Buffer;
  if (length < 15) head = Buffer.of(0x40 | length);
  else if (length < 0x100) head = Buffer.of(0x4f, 0x10, length);
  else if (length < 0x1_0000) head = Buffer.of(0x4f, 0x11, length >> 8, length & 0xff);
  else {
    head = Buffer.alloc(6, 0x4f);
    head[1] = 0x12;
    head.writeUInt32BE(length, 2);
  }
  const start = PLIST.length;
  // One object, at `start`; then the table of its offset, as wide as the table's own, and the
  // trailer that finds it.
  const table = start + head.length + length;
  const width = table < 0x100 ? 1 : table < 0x1_0000 ? 2 : 4;
  const offset = Buffer.alloc(width);
  offset.writeUIntBE(start, 0, width);
  const trailer = Buffer.alloc(32);
  trailer[6] = width;
  trailer[7] = 1;
  trailer.writeUInt32BE(1, 12);
  trailer.writeUInt32BE(table, 28);
  return Buffer.concat([Buffer.from(PLIST), head, data, offset, trailer]).toString('base64');
}

/** The text of a property list that holds one piece of data, or null for anything else. */
export function textOfPlist(base64: string): string | null {
  const bytes = Buffer.from(base64, 'base64');
  if (bytes.length < 42 || bytes.toString('latin1', 0, 8) !== PLIST || (bytes[8]! & 0xf0) !== 0x40) return null;
  let start = 9;
  let length = bytes[8]! & 0x0f;
  if (length === 0x0f) {
    const size = 1 << (bytes[9]! & 0x0f);
    if ((bytes[9]! & 0xf0) !== 0x10 || size > 4) return null;
    length = bytes.readUIntBE(10, size);
    start = 10 + size;
  }
  return start + length <= bytes.length - 32 ? bytes.toString('utf8', start, start + length) : null;
}

/**
 * An add-on is known by its address (hashed: it can hold a private key), so the same one set up by
 * hand on two devices is one source and not two.
 */
export const addonKey = (baseUrl: string) => ADDON + createHash('sha256').update(`ADDON ${baseUrl}`).digest('hex').slice(0, 20);

/** Without the id, which is each device's own; the keys in the order the iPhone writes them. */
const encodeAddon = ({ baseUrl, enabled, label, pickedQuality }: SharedAddon) =>
  JSON.stringify({ baseUrl, enabled, id: '', kind: 'ADDON', label, ...(pickedQuality !== null && { pickedQuality }) });

function decodeAddon(text: string): SharedAddon | null {
  try {
    const raw = JSON.parse(text) as Record<string, unknown>;
    if (raw.kind !== 'ADDON' || typeof raw.baseUrl !== 'string' || !/^https?:\/\//i.test(raw.baseUrl)) return null;
    return {
      baseUrl: raw.baseUrl,
      label: typeof raw.label === 'string' ? raw.label : '',
      enabled: raw.enabled !== false,
      pickedQuality: typeof raw.pickedQuality === 'string' ? raw.pickedQuality : null,
    };
  } catch {
    return null;
  }
}

export function snapshotOf(held: Holding): Snapshot {
  const values: Record<string, string> = {};
  for (const [name, value] of Object.entries(held.settings)) {
    if (LISTS.has(name)) {
      if (typeof value === 'string' && value) values[DEFAULT + name] = plistOf(value);
      continue;
    }
    const type = SETTINGS.get(name);
    const text = type && encode(type, value);
    if (text) values[SETTING + name] = text;
  }
  for (const [name, value] of Object.entries(held.credentials)) if (value && CREDENTIALS.has(name)) values[CREDENTIAL + name] = value;
  for (const addon of held.addons) values[addonKey(addon.baseUrl)] = encodeAddon(addon);
  values[ADDON_ORDER] = held.addons.map((addon) => addonKey(addon.baseUrl)).join(',');
  const known = (key: string) => {
    if (key.startsWith(SETTING)) return SETTINGS.has(key.slice(SETTING.length));
    if (key.startsWith(DEFAULT)) return LISTS.has(key.slice(DEFAULT.length));
    if (key.startsWith(CREDENTIAL)) return CREDENTIALS.has(key.slice(CREDENTIAL.length));
    return key === ADDON_ORDER || key.startsWith(ADDON);
  };
  return { values, known };
}

/** The [changes] of a plan as something to write, given what is [held] now. */
export function changesOf(changes: Record<string, string | null>, held: Holding): Changes {
  const out: Changes = { settings: {}, credentials: {}, addons: null };
  const addons = new Map(held.addons.map((addon) => [addonKey(addon.baseUrl), addon]));
  let order: string[] | null = null;
  for (const [key, value] of Object.entries(changes)) {
    if (key.startsWith(SETTING)) {
      const name = key.slice(SETTING.length);
      const decoded = value === null ? null : decode(name, value);
      if (decoded !== null) out.settings[name] = decoded;
    } else if (key.startsWith(DEFAULT)) {
      const name = key.slice(DEFAULT.length);
      const text = value === null ? '' : textOfPlist(value);
      if (LISTS.has(name) && text !== null) out.settings[name] = text;
    } else if (key.startsWith(CREDENTIAL)) {
      out.credentials[key.slice(CREDENTIAL.length)] = value || null;
    } else if (key === ADDON_ORDER) {
      order = value ? value.split(',') : [];
    } else if (key.startsWith(ADDON)) {
      const addon = value === null ? null : decodeAddon(value);
      if (addon) addons.set(addonKey(addon.baseUrl), addon);
      else if (value === null) addons.delete(key);
    }
  }
  if (Object.keys(changes).some((key) => key === ADDON_ORDER || key.startsWith(ADDON))) {
    const rank = (key: string) => {
      const at = order?.indexOf(key) ?? -1;
      return at < 0 ? Number.MAX_SAFE_INTEGER : at;
    };
    const list = [...addons];
    if (order) list.sort(([a], [b]) => rank(a) - rank(b));
    out.addons = list.map(([, addon]) => addon);
  }
  return out;
}
