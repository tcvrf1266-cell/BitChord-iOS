import { useMutation, useQueryClient } from '@tanstack/react-query';
import { Check, ListMusic, Sparkles, X } from 'lucide-react';
import { useEffect, useState, type FormEvent, type ReactNode } from 'react';
import { useNavigate } from 'react-router';
import { fraction } from '@/ai/builder';
import { attemptLabel, isLarge, MAX_MINUTES, MAX_SONGS, secondsOf, shortName } from '@/ai/models';
import { activeAi, changeAi, changeDraft, clearAiPlaylist, connectedAis, createAiPlaylist, loadAiKeys, refreshModels, sizeOf, useAi, type AiRequest, type AiSettings, type Draft } from '@/ai/store';
import { durationText, problemReason, problemText } from '@/ai/words';
import { PageHeader } from '@/components/PageHeader';
import { PrefetchLink } from '@/components/PrefetchLink';
import { Select } from '@/components/Select';
import { Artwork } from '@/components/music/Artwork';
import { detailButton } from '@/components/music/DetailHeader';
import { formatDuration } from '@/components/music/links';
import { playList, shuffleList } from '@/components/music/play';
import { createPlaylist, type PlaylistPrivacy } from '@/data/music/api';
import { useSignedIn } from '@/data/music/queries';
import { toast } from '@/state/toast';
import { SegmentedPills } from './AppearanceSettingsPage';
import { Toggle } from './IntegrationSettings';
import { LinkRow } from './SettingsPage';
import { settingsUi } from './settingsStyles';

/** What was typed, kept while the page is left: the request itself lives in the store. */
let typed = '';

/**
 * An AI playlist: what to make, how it is coming along, and what came out before it is saved. The
 * iPhone app's AIPlaylistSheet, and the television's page.
 */
export default function AiPlaylistPage() {
  const { request, settings, keys } = useAi();
  const [prompt, setPrompt] = useState(typed);
  const active = activeAi({ settings, keys });
  useEffect(() => void (typed = prompt), [prompt]);
  useEffect(() => void loadAiKeys().then(refreshModels), []);

  const create = () => {
    if (prompt.trim() && active) void createAiPlaylist(prompt);
  };

  return (
    <div className={settingsUi.centered}>
      <PageHeader title="AI playlist" />
      <div className={settingsUi.body}>
        {request.state === 'ready' ? (
          <Ready draft={request.draft} onSaved={() => setPrompt('')} />
        ) : request.state === 'taste' || request.state === 'working' ? (
          <Working request={request} />
        ) : keys === null ? null : !active ? (
          <>
            <p className="mx-4 mb-4 type-body-tall text-secondary">
              Describe a playlist in your own words and an AI chooses the songs. Connect one first: Gemini, Groq and OpenRouter have a free tier
              that asks for no card.
            </p>
            <PrefetchLink to="/settings/ai" className={`${detailButton.pill} ml-4 px-5`}>
              Connect an AI
            </PrefetchLink>
          </>
        ) : (
          <>
            {request.state === 'failed' && (
              <p role="alert" className="mx-4 mb-4 type-body-tall text-red">
                {`Couldn’t create the playlist: ${problemText(request.problem)}`}
              </p>
            )}
            <Order prompt={prompt} onPrompt={setPrompt} onCreate={create} again={request.state === 'failed'} />
          </>
        )}
      </div>
    </div>
  );
}

const SONG_STEPS = [5, 10, 15, 20, 25, 30, 40, 50, 75, 100, 150, MAX_SONGS];
const MINUTE_STEPS = [15, 30, 45, 60, 90, 120, 180, 240, 360, 480, MAX_MINUTES];
/** The iPhone app takes any number, so the one it left can be between two. */
const withOwn = (steps: number[], now: number) => [...new Set([...steps, now])].sort((a, b) => a - b);

/** What to make: the request in words, how long, from what, and by whom. */
function Order({ prompt, onPrompt, onCreate, again }: { prompt: string; onPrompt: (text: string) => void; onCreate: () => void; again: boolean }) {
  const { settings, keys } = useAi();
  const active = activeAi({ settings, keys });
  if (!active) return null;
  const submit = (event: FormEvent) => {
    event.preventDefault();
    onCreate();
  };
  return (
    <form onSubmit={submit}>
      <h2 className={settingsUi.sectionHeaderFirst}>
        <label htmlFor="ai-prompt">What do you want to hear?</label>
      </h2>
      <textarea
        id="ai-prompt"
        className="block min-h-[88px] w-full resize-y rounded-[14px] border-0 bg-quinary px-4 py-3 type-title-3 text-primary ring-1 ring-white/10 outline-none placeholder:text-tertiary focus-visible:ring-2 focus-visible:ring-key/60"
        value={prompt}
        placeholder="e.g. jazz with voices only, no instruments"
        autoFocus
        onChange={(event) => onPrompt(event.currentTarget.value)}
        onKeyDown={(event) => {
          // Enter makes it, as in a search field; Shift+Enter starts a new line.
          if (event.key === 'Enter' && !event.shiftKey && !event.nativeEvent.isComposing) submit(event);
        }}
      />
      <button type="submit" className={`${detailButton.pill} mt-4 gap-2 px-5`} disabled={!prompt.trim()}>
        <Sparkles size={17} />
        {again ? 'Try again' : 'Create playlist'}
      </button>

      <h2 className={settingsUi.sectionHeader}>Length</h2>
      <section className={settingsUi.group}>
        <div className={`${settingsUi.row} gap-4`}>
          <SegmentedPills
            label="Length"
            value={settings.byMinutes ? 'time' : 'songs'}
            options={[
              { value: 'songs', label: 'By songs' },
              { value: 'time', label: 'By duration' },
            ]}
            onChange={(by) => changeAi({ byMinutes: by === 'time' })}
          />
          {settings.byMinutes ? (
            <Select
              label="By duration"
              value={settings.minutes}
              options={withOwn(MINUTE_STEPS, settings.minutes).map((value) => ({ value, label: durationText(value) }))}
              onChange={(minutes) => changeAi({ minutes })}
            />
          ) : (
            <Select
              label="By songs"
              value={settings.songs}
              options={withOwn(SONG_STEPS, settings.songs).map((value) => ({ value, label: `${value} songs` }))}
              onChange={(songs) => changeAi({ songs })}
            />
          )}
        </div>
      </section>
      {isLarge(sizeOf(settings)) && (
        <p className={settingsUi.footer}>
          A large playlist: it can take a few minutes, uses more of your key’s free quota or credit, and a few more songs may not be found.
        </p>
      )}

      <section className={`${settingsUi.group} mt-6`}>
        <Toggle
          label="Use my listening"
          detail={`Sends ${shortName(active)} your most played artists, genres and songs, what you played lately and some of your liked songs, so the playlist fits your taste. Nothing else about your account is sent.`}
          checked={settings.useTaste}
          onChange={(useTaste) => changeAi({ useTaste })}
        />
        <LinkRow to="/settings/ai" title="AI to ask first" value={shortName(active)} />
      </section>
      <p className={settingsUi.footer}>{fallbackText(settings, connectedAis(keys).length)}</p>
    </form>
  );
}

function fallbackText(settings: AiSettings, connected: number): string {
  if (!settings.autoRetry) return 'If it can’t answer, the request stops (Automatic retry is off).';
  return connected > 1
    ? 'If it’s busy, too slow or out of quota, the next model and then your other AIs are tried automatically.'
    : 'If it’s busy, too slow or out of quota, the next model is tried automatically.';
}

/** The two or three steps of a request, and how long it has been going. */
function Working({ request }: { request: Extract<AiRequest, { state: 'taste' | 'working' }> }) {
  const { settings, keys } = useAi();
  const [now, setNow] = useState(Date.now);
  useEffect(() => {
    const timer = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(timer);
  }, []);
  const progress = request.state === 'working' ? request.progress : null;
  const provider = progress?.attempt.provider ?? activeAi({ settings, keys }) ?? 'gemini';
  const seconds = Math.max(0, Math.floor((now - request.startedAt) / 1000));
  const written = !progress
    ? null
    : !progress.writing
      ? `${progress.named} songs written`
      : progress.named === 0
        ? 'Thinking it over…'
        : `${Math.min(progress.named, progress.asked)} of ${progress.asked} written`;
  const done = progress ? fraction(progress) : 0.02;
  return (
    <div className="mx-4">
      <div role="progressbar" aria-label="AI playlist" aria-valuenow={Math.round(done * 100)} className="h-1 overflow-hidden rounded-full bg-quaternary">
        <div className="h-full rounded-full bg-key transition-transform duration-500" style={{ transform: `translateX(${(done - 1) * 100}%)` }} />
      </div>
      {progress?.failures.map(({ attempt, problem }, i) => (
        <p key={i} className="mt-3 type-callout text-secondary">
          {`${attemptLabel(attempt)}: ${problemReason(problem)} → trying the next one`}
        </p>
      ))}
      <ol className="mt-6 flex flex-col gap-5">
        {settings.useTaste && <Step title="Reading your listening" begun done={progress !== null} />}
        <Step title={`${shortName(provider)} chooses the songs`} begun={progress !== null} done={progress?.writing === false}>
          {progress && (
            <>
              <span>{written}</span>
              <span>
                {progress.planned > 1 ? `${progress.attempt.model} · try ${progress.number} of ${progress.planned}` : progress.attempt.model}
              </span>
            </>
          )}
        </Step>
        <Step title="Finding them on YouTube Music" begun={!!progress?.named} done={false}>
          {!!progress?.named && (
            <span>{`${Math.min(progress.found, progress.wanted)} of ${progress.wanted} found · ${progress.checked} checked`}</span>
          )}
        </Step>
      </ol>
      <p className="mt-6 type-callout tabular-nums text-secondary">{`${formatDuration(seconds) || '0:00'} elapsed`}</p>
      {isLarge(sizeOf(settings)) && <p className="mt-1 type-callout text-secondary">A long playlist can take a few minutes. You can leave this page meanwhile.</p>}
      <button type="button" className={`${settingsUi.secondaryButton} mt-6`} onClick={clearAiPlaylist}>
        Cancel
      </button>
    </div>
  );
}

function Step({ title, begun, done, children }: { title: string; begun: boolean; done: boolean; children?: ReactNode }) {
  return (
    <li className="flex gap-3.5 data-waiting:opacity-45" data-waiting={!begun || undefined}>
      <span className="grid size-5 flex-none place-items-center text-key" aria-hidden="true">
        {done ? <Check size={17} strokeWidth={2.6} /> : <span className="size-2 rounded-full bg-key" />}
      </span>
      <span className="flex min-w-0 flex-col">
        <span className="type-title-3">{title}</span>
        <span className="flex flex-col type-callout text-secondary">{children}</span>
      </span>
    </li>
  );
}

const PRIVACY: { value: PlaylistPrivacy; label: string }[] = [
  { value: 'PRIVATE', label: 'Private' },
  { value: 'UNLISTED', label: 'Unlisted' },
  { value: 'PUBLIC', label: 'Public' },
];

/** What came out: its name, which can be changed, its songs, and who made it. */
function Ready({ draft, onSaved }: { draft: Draft; onSaved: () => void }) {
  const signedIn = useSignedIn();
  const navigate = useNavigate();
  const queries = useQueryClient();
  const [privacy, setPrivacy] = useState<PlaylistPrivacy>('PRIVATE');
  const { songs } = draft;
  const context = { source: { title: draft.title, type: 'other' as const, id: 'ai-draft' } };
  const save = useMutation({
    mutationFn: () => createPlaylist(draft.title.trim() || 'AI playlist', songs.map((song) => song.videoId), draft.description, privacy),
    onSuccess: (id) => {
      toast(`Saved “${draft.title}” to your library`);
      clearAiPlaylist();
      onSaved();
      void queries.invalidateQueries({ queryKey: ['music', 'library'] });
      void navigate(`/playlist/${encodeURIComponent(`VL${id}`)}`);
    },
  });
  const total = Math.round(songs.reduce((sum, song) => sum + secondsOf(song), 0) / 60);
  return (
    <>
      <input
        className={`${settingsUi.inputWide} w-full px-4 py-3 type-title-2-emphasized`}
        value={draft.title}
        aria-label="Playlist name"
        placeholder="Playlist name"
        onChange={(event) => changeDraft(() => ({ title: event.target.value }))}
      />
      {draft.description && <p className="mx-4 mt-3 type-body-tall text-secondary">{draft.description}</p>}
      <p className="mx-4 mt-2 type-callout text-secondary">
        {`${songs.length} songs · ${durationText(total)}`} · {`Made by ${attemptLabel(draft.madeBy)}`}
      </p>
      {draft.missed > 0 && (
        <p className="mx-4 mt-1 type-callout text-secondary">{`${draft.missed} suggestions weren’t found on YouTube Music and were left out.`}</p>
      )}

      <div className="mx-4 mt-5 flex flex-wrap items-center gap-2.5">
        <button type="button" className={settingsUi.primaryButton} disabled={!signedIn || !songs.length || save.isPending} onClick={() => save.mutate()}>
          {save.isPending ? 'Saving…' : 'Save to library'}
        </button>
        <Select label="Who can see it" value={privacy} options={PRIVACY} onChange={setPrivacy} />
        <span className="flex-1" />
        <button type="button" className={settingsUi.secondaryButton} disabled={!songs.length} onClick={() => playList(songs, 0, context)}>
          Play
        </button>
        <button type="button" className={settingsUi.secondaryButton} disabled={!songs.length} onClick={() => shuffleList(songs, context)}>
          Shuffle
        </button>
        <button type="button" className={settingsUi.secondaryButton} onClick={clearAiPlaylist}>
          Make another
        </button>
      </div>
      {save.isError && (
        <p role="alert" className="mx-4 mt-3 type-callout text-red">
          YouTube Music didn’t save the playlist. Try again.
        </p>
      )}
      <p className="mx-4 mt-3 type-callout text-secondary">
        {signedIn
          ? 'Not saved yet. Press a song to listen to it, or the cross beside it to take it out.'
          : 'Not saved yet: sign in with Google to put it in your library.'}
      </p>

      <ul className="mt-4">
        {songs.map((song, index) => (
          <li key={song.videoId} className="group flex items-center rounded-row hover:bg-tracklist-hover [content-visibility:auto] [contain-intrinsic-size:auto_54px]">
            <button type="button" className="flex min-w-0 flex-1 items-center gap-3 px-3 py-[7px] text-left" onClick={() => playList(songs, index, context)}>
              <span className="w-10 flex-none">
                {song.thumbnail ? <Artwork src={song.thumbnail} displayWidth={80} radius="6px" /> : <ListMusic size={20} />}
              </span>
              <span className="flex min-w-0 flex-1 flex-col">
                <span className="truncate type-body">{song.title}</span>
                <span className="truncate type-callout text-secondary">{song.artists.map((artist) => artist.name).join(', ')}</span>
              </span>
              <span className="type-body tabular-nums text-secondary">{formatDuration(song.durationSec)}</span>
            </button>
            <button
              type="button"
              className="mr-2 grid size-8 flex-none place-items-center rounded-full text-secondary hover:bg-quaternary hover:text-primary"
              aria-label={`Remove ${song.title}`}
              title="Remove"
              onClick={() => changeDraft((now) => ({ songs: now.songs.filter((one) => one !== song) }))}
            >
              <X size={16} />
            </button>
          </li>
        ))}
      </ul>
    </>
  );
}
