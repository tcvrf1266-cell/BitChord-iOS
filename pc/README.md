# BitChord for the computer

Our version of BitChord for Windows 11 and 10. It is the official desktop app
([TeamBitChord/BitChord-PC](https://github.com/TeamBitChord/BitChord-PC), GPL-3.0) with the changes in
`patches/` and `src/` on top. It has its own app id (`com.music.bitchord.pc.plus`), folders and
updates, so it installs beside the official app and never touches it.

| Path | What it is |
| --- | --- |
| `upstream.txt` | The official commit the patches apply to |
| `patches/*.patch` | Our changes to its files, applied in name order |
| `src/` | The files of our own, copied over it |
| `prepare.sh` | Fetches that commit and puts the two on top: the complete source of our app |
| `../BitChordKit/Tests/SourcesTests/Fixtures/same_recording.json` | Which two rows are the same song: the cases the iPhone, the TV and the computer all answer in their own tests. `prepare.sh` copies it. Add a case there when a wrong song plays on any of them |
| `smoke.mjs` | Opens the built app, walks its pages and takes pictures |
| `publish.sh` | Adds the installer to the `pc` release |

## Italian

Upstream writes its English texts straight into the screens. `src/app/i18n-plugin.mjs` wraps them in
a call to `t` while the app is being built, wherever `src/app/src/i18n/it.json` translates them, so a new
official version costs no conflicts: a text that changed just stays English until `it.json` has it.
The app then speaks the system's language, and asks YouTube Music for its content in it too.

- `"{0}"` stands for a value, `"one||many"` gives two forms chosen by the first number.
- `"song|songs"` translates a pair the screen itself chooses from.
- `"jsx:of"` translates a common word only where it is text on the screen.

## Diagnostic log

`Music\BitChord\log\bitchord.log`, in the format and words of the iPhone's and the television's, so
`scripts/analyze-log.py` reads all three. Settings › Advanced › Diagnostic log turns it off or saves a copy in
Downloads; "Mark a problem here" is in the menu of the song that is playing. `src/desktop/src/diagnosticLog.ts`
writes it, `diagnostics.ts` beside it and `src/app/src/playback/diagnostics.ts` say what goes in.
A run that said no goodbye is explained by the next one: until when it was there (the file's time is renewed every
five minutes) and whether it crashed. Chromium's crash handler leaves its report in the app's own data folder, the
last three are kept, and none is ever sent (`crashReports.ts`).

## When something breaks

A page that fails says so in its own place, with a way back; the player and the queue stay
(`app/src/components/Contained.tsx`). A page process that dies is loaded again, three times in ten
minutes at most (`desktop/src/main.ts`). Files of the listener's are written whole and then renamed,
a damaged one is kept as `.bad` instead of being written over (`desktop/src/appPaths.ts`), and what is
unsaved is put away when Windows closes the app too, which ends it without `before-quit`.

## AI playlists

The iPhone's and the television's, with the same prompts and services (Gemini, Groq, OpenRouter) and
the listener's own free key. The page never sees a key again once it is saved: `src/desktop/src/secrets.ts`
seals it with Windows, and `ai.ts` beside it makes the requests, to those three addresses only.
`src/app/src/ai/` chooses the model, reads the answer as it is written and looks each song up.

## Profile sync

The iPhone's and the television's, on the same hidden Google Drive folder. `src/desktop/src/profile/`
holds the rules (`merge.ts`), the spelling of each value (`values.ts`), Google Drive (`drive.ts`) and
when to sync (`sync.ts`); `profile.ts` beside it says where each value lives in this app, and
`src/app/src/profile.ts` does the same for the page. A new setting that the phones have too goes in
`SETTINGS` and in `heldSettings`/`takeSettings`. The sign-in comes from the listener's iPhone
or iPad through Connect, once they say yes there (`connect/manager.ts`, messages `profileRequest` and
`profile`): Google refuses the hidden folder to the sign-in it has for TVs and other limited devices
(`invalid_scope`), whatever its documentation says.

## Connect

This computer calls, phones and televisions listen: nobody on the network can list it until it calls.
So it keeps looking every 12 seconds while its window is on screen, paired phones or not, and a phone
whose listener picked it there answers the hello with `invites: true`. `ConnectInvitation.tsx` then
asks here; a pairing never starts without that click, because anyone on the network can send the field.

## The iPhone's own choices

`src/app/src/state/preferences.ts` holds what the official app doesn't have: pure black, what Home leaves
out, a queue without duplicates and the hidden songs. The hidden songs are kept as the iPhone writes
them, so the profile carries one list (`values.ts` wraps it in the iPhone's property list).

## Karaoke's three models

The built-in one is upstream's (open-unmix). Two more are downloaded from Settings › Playback, and used whenever they
are on disk. All three become a mask for the same worklet; `app/src/playback/karaoke/masks.ts` has how each cuts the song.

| | Runs on | Download | Voice alone | Files |
| --- | --- | --- | --- | --- |
| Built-in | processor | 9 MB | 6.5 dB | upstream's `analysis/models.ts` |
| High-quality voice (SCNet, the iPhone's) | processor | 27 MB | about 10 dB | `voice.ts` |
| Best-quality voice (Kim's Mel-Band RoFormer) | graphics card, WebGPU | 464 MB | 12.6 dB | `topVoice.ts`, `top.worker.ts` |

(Median over MUSDB18 excerpts; the last two on 11 of them, SCNet 10.3 on the same.)

`separation.ts` says who plays. Each model has a lane of its own, a worker that separates one window at a time up to
30 s ahead. The card's model takes a while to open, so the next one down plays first and the card takes over once it
is a whole window ahead. It is never worse than without it: no card, an error, a card that is lost, two windows
slower than the music with little left, one that never comes, and the next model down starts while what is already
separated still plays. After that the card is left alone for ten minutes. A window's pace is counted on the song it
adds (7 s), not on what the model reads (8 s). The log says which card, how long its model took to open, the first
windows' times, each change of model and each fall with its reason.

The card's model runs on ONNX Runtime's JSPI build, 17 MB of WebAssembly more in the installer, kept in its own
worker so that it can't take the others down. It comes from its author's page on Hugging Face at a fixed revision,
checked against its SHA-256 like the others. `smoke.mjs` doesn't fetch it: GitHub's Windows has no graphics card.

## Replay

What was listened to is counted in the page (`app/src/playback/listening.ts`: the time that sounded,
half a song is a play) and summed by month in the main process (`desktop/src/listening/`), in the
files the iPhone and the television write. Each device shares only its own months, through the
profile sync, and the charts add them up when they are read. `artists.ts` looks up the artists'
pictures (YouTube Music) and genres (MusicBrainz, which can be turned off).

`app/src/replay/` is the Replay as a run of cards: `story.ts` says what each card holds, `poster.ts`
draws it on a 1080 × 1920 canvas at the iPhone's coordinates, and `ReplayStories.tsx` shows that same
picture on the screen, copies it and saves it.

## Explore and Radio

Explore puts YouTube Music's charts, new releases and moods on one page. Radio is the account's
mixes: `app/src/data/music/mixes.ts` tells the stations, the daily mixes and the moods apart, as the
iPhone does, with the English names asked beside the shown ones.

## Equaliser

The iPhone's (`BitChordKit/Sources/AudioDSP`), filter for filter: `app/src/playback/equalizer/`.
`curve.ts` holds the bands, the tone pad and the preamp, `filters.ts` runs them in an audio worklet,
`session.ts` puts it between the volume and the speakers while it is on and takes it out when it is
off, and `autoEq.ts` fits a headphone's correction to the seven bands. Its settings stay on each
computer. `restGraph` in `state/player.ts` suspends the audio graph ten seconds into a pause.

## Loudness and speed

`app/src/playback/loudness.ts` levels songs to the iPhone's -14 LKFS from YouTube's own figure, read
off the formats because each client answers against a different level (-14 or -7). A quiet song is
turned up only as far as the volume leaves room, so nothing needs a limiter. `speed.ts` is the
iPhone's 0.5× to 2×; Automix rests while it isn't 1×, Karaoke and Listen Together play at 1×.


## What reaches the headphones

Chromium hands Windows 32-bit float, so a song's 24 bits arrive whole at whatever format the device is set to in Windows.
The audio graph runs at the output's own rate, read when the first song starts: after changing to headphones with a higher
rate, opening the app again gives songs over 48 kHz their full rate. A headset in a call says 8 or 16 kHz, and the graph
then takes 48 (`playback/automix/index.ts`). Upstream hides WASAPI Exclusive (`BIT_PERFECT_HIDDEN`), and so do we: it
would silence Automix, Karaoke, the equaliser and every other program, only to skip Windows' own mixer.

## Videos upgraded by ear

`playback/align/` compares the two copies' sound before a swap. A video is only upgraded when asked by hand and only
when they line up for certain; `youtube/videoDeck.ts` then keeps the picture on YouTube's clock.

## Skip silence

`src/app/src/playback/skipSilence/`, off until asked for, with the iPhone's levels: a second below
-30 dBFS is a gap. Where it ends isn't known while a song streams, so `skipper.ts` runs through it
four times as fast and unheard, then goes back to just before the sound. `gate.ts` listens beside
the deck in an audio worklet. It stands back near a crossfade or an Automix blend.

## YouTube's visitor id

`playback/youtube/visitor.ts`: YouTube.js keeps the anonymous visitor id for good, but an id wears out and googlevideo
then answers 403 partway into songs. A new one is asked for at the start when the last is older than three hours, and
after a refusal, at most every ten minutes.

When YouTube takes the anonymous visitor for a bot ("sign in to confirm you're not a bot"), nothing is held against the
song: a signed-in listener's request goes out instead, as on the TV, and goes first for the next half hour; without an
account the app goes on as a new visitor. See `BotWallError` in `playback/youtube/resolver.ts`.

## Downloads that keep themselves up to date

`playback/autoDownload.ts`: "Download liked songs" and "Keep playlists updated", as on the iPhone. The two switches belong
to this computer (it is its disk they fill), so the profile doesn't carry them.

## Adapt to the connection

The phones' "Adatta alla connessione" (Settings > Audio Quality, on from the start). `desktop/src/connectionSpeed.ts` times what the add-ons send, counting only the wait for the bytes, and `playback/adaptiveQuality.ts` turns it into the highest step the connection carries, with the iPhone's numbers: 3 Mbit/s for Lossless, 0.9 for High, 0.3 for Medium, and half as much again to climb back. It only lowers the chosen quality, only for the songs that haven't started, and tries the best again five minutes after the last measurement. YouTube's servers never count, because they pace what they send.

## Top Picks and Find Your Mood

Home's two shelves are the iPhone's. `app/src/data/music/topPicks.ts` builds the picks from the account's
history and mixes, once per hour of the clock, and asks for a card's queue only when it is clicked. Moods
come from YouTube Music's mood categories: their ids change now and then, so a refused id is looked up again
by the category's English name.

## Best Part

`playback/bestPart.ts` is a port of the phones' BestPart, with the same test cases: YouTube's "Most replayed" curve, or
else the first chorus in the synced lyrics. `shell/BestPartButton.tsx` shows it in the full-screen player.

## Automix that respects the lyrics

The iPhone's "Respect the lyrics", off until chosen there or here (`automix_lyric_safe`). `playback/automix/words.ts`
says where a song is sung (synced lyrics, moved where the vocal model hears the voice, plus the model's own runs);
`engine/wordGuard.ts` measures what a planned blend does to those words and, if it loses any, takes the nearest one that
loses none: the same style moved by bars or shortened, a quick swap, a crossfade around the words, and last the next
song whole on the last word. `playback/automixWords.ts` fetches the lyrics. Its tests hold 300 random pairs to no word lost.
From BitChord-PC 1.12.1 (131a06f): no blend starts before the last quarter of the song, whatever dip the analysis took for an outro.

## When YouTube cuts a song off

On some connections VISIONOS plays every song's first megabyte and is then refused (403). The song goes on through
YTMUSIC with a gap; after two songs `noteRefusedMidSong` (`playback/youtube/resolver.ts`) puts YTMUSIC first for a week, and
there is none. A music video's picture follows: refused, it comes over SABR with a session of its own. Several SABR
sessions run at once (two decks, a picture), so `ShakaPlayerAdapter` marks each request with the adapter that made it.

A live broadcast plays from its HLS playlist, in the smallest rendition with the full sound.

## Listening quiz, tabs and sections

`shell/ListeningQuiz.tsx` asks three of the iPhone's five questions (a computer has no mobile data) once after sign-in; Settings
offers it again. `state/layout.ts` is the iPhone's `tab_layout_v1`, shared as it writes it: ids the iPhone doesn't know must
never go in there, or it drops the whole layout. What only computers have (New) is in `state/preferences.ts`.

## Pinned on Home

`state/pins.ts` is the iPhone's `home_pins_v2` (HomePins.swift), at most 20. The iPhone reads the list all or nothing, so only
its own two shapes are ever written, and a pin this app has no page for is kept and not shown.

## Music on a server of your own

`desktop/src/networkMusic.ts` is the iPhone's NetworkLibrary: a WebDAV folder (`network/webdav.ts`) or a folder shared on
the network (`network/share.ts`, only on Windows, which opens `\\server\share` by itself once it knows the password). It is set
up in Settings > Audio Quality > Addons and shown as a library beside Downloads (`app/src/network`, `pages/NetworkLibraryPage.tsx`).

Songs have the phones' ids (`webdav:…`, `smb:…`) and play through `bitchord-net:`, which adds the password in the main process
and reaches only the server that was set up. The address travels in the shared profile as `webdav_url`, `smb_host`…, the
password as `cred.webdav_password` and `cred.smb_password`; neither is in an exported file.

## Several songs at once

`components/music/SongSelection.tsx`, from "Select songs" in the menu of an album or playlist, as on the iPhone: added to a
playlist, downloaded, or taken out of one's own. An entry is known by its `setVideoId`, so of a song that is in the playlist
twice only the one picked goes. Only rows on screen count: a search that hides a picked song leaves it alone.

## Recent searches

`state/recentSearches.ts`, on the Search page: what was opened or played from the results, twenty at most, with Clear
and Undo as on the iPhone. They stay on this computer.

## Export and import

`desktop/src/backup.ts` writes and reads the phones' backup file (ReplayBackup.swift, Backup.kt). An import adds the months
of listening instead of replacing them, and never counts a month twice.

## Build

```bash
pc/prepare.sh /tmp/bitchord-pc
cd /tmp/bitchord-pc
npx pnpm@12.11.2 install --frozen-lockfile
npx pnpm@12.11.2 --filter @bitchord/app --filter @bitchord/desktop test
VITE_PARTY_SERVER_URL=https://… npx pnpm@12.11.2 --filter @bitchord/desktop build:app
```

It needs Node 22. The PC workflow makes the Windows installer, installs it, opens every page and
publishes it. To publish a new one, raise `version` in `patches/0001` (`desktop/package.json`).

The installer is not signed: Windows shows "Windows ha protetto il PC" once, and
*Ulteriori informazioni*, then *Esegui comunque* opens it.

## Translated lyrics

am-lyrics translates only into English. `app/src/lyrics/translate.ts` is the iPhone's own translator
(same service, same retry for Hindi written in Latin letters); `shell/LyricsPanel.tsx` writes its answer
into am-lyrics' lines. The language is the app's unless Settings > Covers & lyrics says otherwise, and that
choice is in the shared profile as `translation_language`.

## The iPhone's add-ons

An iPhone that shares its sources lends them through Connect, as it does to the TV: they are added by themselves, follow the phone's order and go when it no longer lists them (`app/src/connect/sharedSources.ts`). One added by hand is never touched, except once: versions up to 2.0.19 needed a click on "Add" and kept no note of it, so the first list a phone sends replaces the add-ons of the same name it no longer has. With the profile connected the profile brings them instead.

An add-on's row can state the length of the music video instead of the song's (Muzo does), and the right FLAC was refused for it. So the file decides: its header says how long it lasts (`app/src/addons/flacLength.ts`), for one such row per song, remembered afterwards. And an add-on that files its songs under YouTube's ids is asked by id, with no search at all, once a search has shown that it does (`app/src/addons/directLookups.ts`, the iPhone's `DirectLookups.swift`). The TV does both in `SourceResolver.kt` and `DirectLookups.kt`.

What is left of a Muzo account's day comes from the `X-RateLimit-*` headers of its answers and from its free account API (`app/src/addons/client.ts`). A file whose address is signed, or that several servers hold, is asked for its first bytes before it plays, so a server that refuses it costs a moment and the next one is tried (`app/src/addons/file.ts`; the TV does the same in `AddonFile.kt`). The log says who refused and why, never the id, key or signature. The song put back at opening asks the add-ons nothing until Play is pressed, so opening the app costs none of the day's requests.
