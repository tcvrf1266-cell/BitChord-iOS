import { useQuery } from '@tanstack/react-query';
import { FilePlus2, Headphones, SlidersHorizontal, TriangleAlert } from 'lucide-react';
import { useState, type CSSProperties, type KeyboardEvent, type PointerEvent } from 'react';
import { Dialog, DialogButton, dialogField } from '@/components/Dialog';
import { PageHeader } from '@/components/PageHeader';
import { Select } from '@/components/Select';
import { fetchCorrection, fetchHeadphones, fitBands, searchHeadphones, type Headphone } from '@/playback/equalizer/autoEq';
import { readCurveFile } from '@/playback/equalizer/curveFile';
import { BANDS_HZ, PRESETS, presetOf, RANGE_DB, snapGain, TONE_STEPS, type Preset } from '@/playback/equalizer/curve';
import { correctedFor, setEqualizer, useEqualizer, type EqualizerMode } from '@/playback/equalizer/store';
import { logTo } from '@/playback/trackLog';
import { SegmentedPills } from './AppearanceSettingsPage';
import { Toggle } from './IntegrationSettings';
import { settingsUi } from './settingsStyles';

const MODES: { value: EqualizerMode; label: string }[] = [
  { value: 'DYNAMIC', label: 'Dynamic' },
  { value: 'MANUAL', label: 'Manual' },
];

const WIDTHS: { value: 'BROAD' | 'FOCUSED'; label: string }[] = [
  { value: 'BROAD', label: 'Broad' },
  { value: 'FOCUSED', label: 'Focused' },
];

const PRESET_LABEL: Record<Preset | 'CUSTOM', string> = {
  FLAT: 'Flat',
  ACOUSTIC: 'Acoustic',
  BASS_BOOST: 'Bass boost',
  BASS_CUT: 'Bass cut',
  VOCAL: 'Vocal',
  TREBLE_BOOST: 'Treble boost',
  TREBLE_CUT: 'Treble cut',
  LOUDNESS: 'Loudness',
  SPOKEN_WORD: 'Spoken word',
  ELECTRONIC: 'Electronic',
  ROCK: 'Rock',
  HIP_HOP: 'Hip-hop',
  JAZZ: 'Jazz',
  CLASSICAL: 'Classical',
  SMALL_SPEAKERS: 'Small speakers',
  LATE_NIGHT: 'Late night',
  CUSTOM: 'Custom',
};

const signed = (value: number) => (value > 0 ? `+${value}` : `${value}`);
const frequency = (hz: number) => (hz < 1000 ? `${hz}` : `${hz / 1000}k`);
const range = [
  'cursor-pointer appearance-none bg-transparent outline-none',
  '[&::-webkit-slider-runnable-track]:rounded-[3px] [&::-webkit-slider-runnable-track]:[background:var(--track)]',
  '[&::-webkit-slider-thumb]:size-5 [&::-webkit-slider-thumb]:appearance-none [&::-webkit-slider-thumb]:rounded-full',
  '[&::-webkit-slider-thumb]:bg-white [&::-webkit-slider-thumb]:shadow-[0_1px_4px_rgb(0_0_0/0.45)]',
  'focus-visible:[&::-webkit-slider-thumb]:ring-2 focus-visible:[&::-webkit-slider-thumb]:ring-key/60',
].join(' ');

/** The track of a slider that starts from its middle: coloured from there to the knob's centre. */
function centredTrack(direction: 'to top' | 'to right', value: number, limit: number) {
  const knob = `calc(50% + ${value / limit} * (50% - 10px))`;
  const [from, to] = value < 0 ? [knob, '50%'] : ['50%', knob];
  const rest = 'var(--systemQuaternary)';
  return { '--track': `linear-gradient(${direction}, ${rest} ${from}, var(--keyColor) ${from} ${to}, ${rest} ${to})` } as CSSProperties;
}

/** The app's own equaliser, the iPhone's: a tone pad or seven bands, headphone correction, balance. */
export default function EqualizerPage() {
  const eq = useEqualizer();
  const [picking, setPicking] = useState(false);
  const corrected = correctedFor(eq);
  const preset = presetOf(eq.bands);

  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Equalizer" back fallback="/settings/playback" />
      <div className={settingsUi.body}>
        <section className={settingsUi.group}>
          <Toggle
            label="Equalizer"
            detail="Shapes the sound inside BitChord. Off, the sound goes out untouched."
            icon={<SlidersHorizontal size={18} />}
            checked={eq.enabled}
            onChange={(enabled) => setEqualizer({ enabled })}
          />
          {eq.enabled && eq.failed && (
            <div className={settingsUi.controlRow}>
              <span className={settingsUi.rowIcon} aria-hidden="true">
                <TriangleAlert size={18} />
              </span>
              <span className={settingsUi.rowText}>
                <span>Not running right now</span>
                <span className={settingsUi.rowDetail}>The filters couldn’t start, so the music plays without them. Restart BitChord to try again.</span>
              </span>
            </div>
          )}
        </section>
        <p className={settingsUi.footer}>
          Boosts lower the whole song by as much, so nothing distorts. These settings stay on this computer, because they suit its
          speakers and headphones.
        </p>

        {/* Within reach while the equalizer is off: applying a correction turns it on. */}
        <section className={`${settingsUi.group} mt-5`}>
          <div className={settingsUi.controlRow}>
            <span className={settingsUi.rowIcon} aria-hidden="true">
              <Headphones size={18} />
            </span>
            <span className={settingsUi.rowText}>
              <span>Headphone correction</span>
              <span className={settingsUi.rowDetail}>
                {corrected ? `${corrected} applied` : 'Find your headphones and apply their measured correction (AutoEq)'}
              </span>
            </span>
            <button type="button" className={settingsUi.inlineButton} onClick={() => setPicking(true)}>
              Choose
            </button>
          </div>
        </section>

        <div inert={!eq.enabled} className={`transition-opacity duration-200 ${eq.enabled ? '' : 'opacity-40'}`}>
          <div className="mt-6 mb-3 flex justify-center">
            <SegmentedPills label="Equalizer" value={eq.mode} options={MODES} onChange={(mode) => setEqualizer({ mode })} />
          </div>

          {eq.mode === 'DYNAMIC' ? (
            <>
              <section className={`${settingsUi.group} flex flex-col items-center gap-4 p-5`}>
                <TonePad x={eq.toneX} y={eq.toneY} onChange={(toneX, toneY) => setEqualizer({ toneX, toneY })} />
                <SegmentedPills
                  label="Tone"
                  value={eq.focused ? 'FOCUSED' : 'BROAD'}
                  options={WIDTHS}
                  onChange={(width) => setEqualizer({ focused: width === 'FOCUSED' })}
                />
              </section>
              <p className={settingsUi.footer}>
                Drag left for a warmer sound and right for a brighter one; down scoops the middle, up brings it forward. Broad moves
                wide stretches of the spectrum at once, Focused changes less around what it moves. The arrow keys work too, and a
                double click goes back to the centre.
              </p>
            </>
          ) : (
            <>
              <section className={settingsUi.group}>
                <label className={settingsUi.controlRow}>
                  <span className={settingsUi.rowLabel}>Preset</span>
                  <Select<Preset | 'CUSTOM'>
                    label="Preset"
                    value={preset}
                    options={[...(Object.keys(PRESETS) as Preset[]), ...(preset === 'CUSTOM' ? (['CUSTOM'] as const) : [])].map((name) => ({
                      value: name,
                      label: PRESET_LABEL[name],
                    }))}
                    onChange={(name) => name !== 'CUSTOM' && setEqualizer({ bands: [...PRESETS[name]] })}
                  />
                </label>
                <div className="flex justify-between px-5 py-5" dir="ltr">
                  {BANDS_HZ.map((hz, i) => (
                    <Band
                      key={hz}
                      hz={hz}
                      value={eq.bands[i]!}
                      onChange={(db) => setEqualizer({ bands: eq.bands.map((old, n) => (n === i ? db : old)) })}
                    />
                  ))}
                </div>
              </section>
              <p className={settingsUi.footer}>
                {`From bass on the left to treble on the right, up to ${RANGE_DB} dB either way. Moving a band makes the curve your own; a double click sets it back to zero.`}
              </p>
            </>
          )}

          <h2 className={settingsUi.sectionHeader}>Balance</h2>
          <section className={`${settingsUi.group} flex items-center gap-4 px-5 py-4`} dir="ltr">
            <span className="type-body text-secondary">Left</span>
            <input
              type="range"
              min={-1}
              max={1}
              step={0.01}
              value={eq.balance}
              aria-label="Balance"
              className={`${range} h-5 min-w-0 flex-1 [&::-webkit-slider-runnable-track]:h-[5px] [&::-webkit-slider-thumb]:mt-[-7.5px]`}
              style={centredTrack('to right', eq.balance, 1)}
              onChange={(e) => {
                const balance = Number(e.currentTarget.value);
                setEqualizer({ balance: Math.abs(balance) < 0.04 ? 0 : balance });
              }}
              onDoubleClick={() => setEqualizer({ balance: 0 })}
            />
            <span className="type-body text-secondary">Right</span>
          </section>
          <p className={settingsUi.footer}>Shifts the sound towards one ear by quietening the other.</p>
        </div>
      </div>
      {picking && <HeadphonePicker onClose={() => setPicking(false)} />}
    </div>
  );
}

function Band({ hz, value, onChange }: { hz: number; value: number; onChange: (db: number) => void }) {
  return (
    <div className="flex w-12 flex-col items-center gap-2 type-caption-1-emphasized tabular-nums">
      <span className={value ? 'text-key' : 'text-secondary'}>{signed(value)}</span>
      <input
        type="range"
        min={-RANGE_DB}
        max={RANGE_DB}
        step={0.5}
        value={value}
        aria-label={`${frequency(hz)} Hz`}
        aria-valuetext={`${signed(value)} dB`}
        className={`${range} h-[170px] w-5 [direction:rtl] [writing-mode:vertical-lr] [&::-webkit-slider-runnable-track]:w-[5px] [&::-webkit-slider-thumb]:ml-[-7.5px]`}
        style={centredTrack('to top', value, RANGE_DB)}
        onChange={(e) => onChange(snapGain(Number(e.currentTarget.value)))}
        onKeyDown={(e) => {
          // From zero one key press is half a decibel, which the detent around zero would undo.
          const by = { ArrowUp: 0.5, ArrowRight: 0.5, ArrowDown: -0.5, ArrowLeft: -0.5 }[e.key];
          if (!by) return;
          e.preventDefault();
          onChange(Math.min(RANGE_DB, Math.max(-RANGE_DB, value + by)));
        }}
        onDoubleClick={() => onChange(0)}
      />
      <span className="text-secondary">{frequency(hz)}</span>
    </div>
  );
}

const PAD_WIDTH = 440;
const PAD_HEIGHT = 230;
const PUCK = 19;
const padX = (x: number) => PUCK + ((x + TONE_STEPS) / (TONE_STEPS * 2)) * (PAD_WIDTH - PUCK * 2);
const padY = (y: number) => PUCK + ((TONE_STEPS - y) / (TONE_STEPS * 2)) * (PAD_HEIGHT - PUCK * 2);
const STEPS = Array.from({ length: TONE_STEPS * 2 + 1 }, (_, i) => i - TONE_STEPS);

/** A puck over a dot grid: left to right tilts the spectrum, bottom to top moves its middle. */
function TonePad({ x, y, onChange }: { x: number; y: number; onChange: (x: number, y: number) => void }) {
  const step = (value: number) => Math.min(TONE_STEPS, Math.max(-TONE_STEPS, value));
  const move = (nextX: number, nextY: number) => {
    if (step(nextX) !== x || step(nextY) !== y) onChange(step(nextX), step(nextY));
  };
  const follow = (e: PointerEvent<SVGSVGElement>) => {
    const box = e.currentTarget.getBoundingClientRect();
    const across = (((e.clientX - box.left) / box.width) * PAD_WIDTH - PUCK) / (PAD_WIDTH - PUCK * 2);
    const down = (((e.clientY - box.top) / box.height) * PAD_HEIGHT - PUCK) / (PAD_HEIGHT - PUCK * 2);
    move(Math.round(across * TONE_STEPS * 2) - TONE_STEPS, TONE_STEPS - Math.round(down * TONE_STEPS * 2));
  };
  const onKeyDown = (e: KeyboardEvent) => {
    const by = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, 1], ArrowDown: [0, -1] }[e.key];
    if (!by || e.ctrlKey || e.metaKey || e.altKey) return;
    // The arrows are the pad's while it has the focus, not the volume's.
    e.preventDefault();
    e.stopPropagation();
    e.nativeEvent.stopImmediatePropagation();
    move(x + by[0]!, y + by[1]!);
  };
  return (
    <div className="flex w-full max-w-[440px] flex-col items-center gap-3">
      <svg
        viewBox={`0 0 ${PAD_WIDTH} ${PAD_HEIGHT}`}
        role="application"
        aria-label={`Tone: tilt ${signed(x)}, middle ${signed(y)}`}
        tabIndex={0}
        className="w-full cursor-pointer touch-none rounded-[14px] outline-none select-none focus-visible:ring-2 focus-visible:ring-key/60"
        onPointerDown={(e) => {
          e.currentTarget.setPointerCapture(e.pointerId);
          follow(e);
        }}
        onPointerMove={(e) => e.buttons === 1 && follow(e)}
        onDoubleClick={() => move(0, 0)}
        onKeyDown={onKeyDown}
      >
        {STEPS.flatMap((column) =>
          STEPS.map((row) => (
            <circle
              key={`${column},${row}`}
              cx={padX(column)}
              cy={padY(row)}
              r={2.5}
              fill="currentColor"
              opacity={column === 0 || row === 0 ? 0.5 : 0.22}
            />
          )),
        )}
        <circle
          r={PUCK}
          fill="#fff"
          className="drop-shadow-[0_1px_4px_rgb(0_0_0/0.5)] transition-transform duration-150 ease-out"
          style={{ transform: `translate(${padX(x)}px, ${padY(y)}px)` }}
        />
      </svg>
      <p className="type-callout text-secondary tabular-nums" aria-hidden="true">
        {`Tilt ${signed(x)} · Middle ${signed(y)}`}
      </p>
    </div>
  );
}

/** AutoEq's list of measured headphones, searched as you type; a pick sets the seven bands. */
function HeadphonePicker({ onClose }: { onClose: () => void }) {
  const [query, setQuery] = useState('');
  const [applying, setApplying] = useState<string | null>(null);
  const [failed, setFailed] = useState<string | null>(null);
  const list = useQuery({ queryKey: ['autoeq'], queryFn: fetchHeadphones, staleTime: Infinity, retry: 1 });
  const results = searchHeadphones(query, list.data ?? []);

  const use = (name: string, bands: number[]) => {
    setEqualizer({ enabled: true, mode: 'MANUAL', bands, headphones: { name, bands } });
    onClose();
  };

  const [fileFailed, setFileFailed] = useState(false);
  const applyFile = async (file: File) => {
    setFileFailed(false);
    const found = await readCurveFile(file).catch(() => null);
    if (!found) {
      logTo('equalizer', 'warn', 'no correction in the file picked');
      setFileFailed(true);
      return;
    }
    const bands = fitBands(found.points);
    logTo('equalizer', 'info', `from a file: ${bands.join(' ')}`);
    use(found.name ?? file.name.replace(/\.[^.]+$/, ''), bands);
  };

  const apply = async (headphone: Headphone) => {
    setApplying(headphone.path);
    setFailed(null);
    try {
      const bands = await fetchCorrection(headphone);
      logTo('equalizer', 'info', `${headphone.name} (${headphone.measuredBy}): ${bands.join(' ')}`);
      use(headphone.name, bands);
    } catch (error) {
      logTo('equalizer', 'warn', `${headphone.name}: ${String(error)}`);
      setApplying(null);
      setFailed(headphone.path);
    }
  };

  return (
    <Dialog
      title="Headphone correction"
      onClose={onClose}
      actions={
        <DialogButton onClick={onClose}>Close</DialogButton>
      }
    >
      <input
        type="search"
        autoFocus
        className={dialogField}
        placeholder="Headphones or earphones"
        aria-label="Headphones or earphones"
        spellCheck={false}
        value={query}
        onChange={(e) => setQuery(e.currentTarget.value)}
      />
      {!query.trim() && (
        <label className="flex cursor-pointer items-center gap-3 rounded-[8px] px-2 py-1.5 hover:bg-quinary has-focus-visible:bg-quinary">
          <FilePlus2 size={18} className="shrink-0 text-key" aria-hidden="true" />
          <span className="flex min-w-0 flex-col">
            <span className="type-body">Choose a file</span>
            <span className={`type-callout ${fileFailed ? 'text-destructive' : 'text-secondary'}`}>
              {fileFailed
                ? 'There is no correction to read in this file. It has to be a .txt from AutoEq, squig.link or Equalizer APO, or a .json preset from Poweramp.'
                : 'A correction from AutoEq, squig.link, Equalizer APO or Poweramp'}
            </span>
          </span>
          <input
            type="file"
            accept=".txt,.json"
            className="sr-only"
            onChange={(e) => {
              const file = e.currentTarget.files?.[0];
              // The same file again is a new pick.
              e.currentTarget.value = '';
              if (file) void applyFile(file);
            }}
          />
        </label>
      )}
      <div className="h-[280px] overflow-y-auto">
        {list.isPending ? (
          <p className="type-body text-secondary">Loading the headphone list…</p>
        ) : list.isError ? (
          <div className="flex flex-col items-start gap-3 type-body text-secondary">
            Couldn’t load the headphone list. Check the connection and try again.
            <DialogButton onClick={() => void list.refetch()}>Try again</DialogButton>
          </div>
        ) : !query.trim() ? (
          <p className="type-body text-secondary">Type the model, for example WH-1000XM4, AirPods Pro or HD 600.</p>
        ) : !results.length ? (
          <p className="type-body text-secondary">{`No headphones match ${query.trim()}`}</p>
        ) : (
          <ul>
            {results.map((headphone) => (
              <li key={headphone.path}>
                <button
                  type="button"
                  disabled={applying !== null}
                  className="flex w-full flex-col rounded-[8px] px-2 py-1.5 text-start hover:bg-quinary focus-visible:bg-quinary disabled:opacity-60"
                  onClick={() => void apply(headphone)}
                >
                  <span className="type-body">{headphone.name}</span>
                  <span className={`type-callout ${failed === headphone.path ? 'text-destructive' : 'text-secondary'}`}>
                    {failed === headphone.path
                      ? 'Couldn’t load this correction, click to try again'
                      : applying === headphone.path
                        ? 'Loading…'
                        : headphone.measuredBy}
                  </span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </div>
      <p className="type-callout text-secondary">
        Corrections come from AutoEq (github.com/jaakkopasanen/AutoEq), measured by oratory1990, crinacle and others, and are fitted to
        the equalizer’s seven bands: close to the original, not identical. You can still adjust the bands afterwards.
      </p>
    </Dialog>
  );
}
