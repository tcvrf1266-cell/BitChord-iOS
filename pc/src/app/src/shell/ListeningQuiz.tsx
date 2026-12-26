import { AudioLines, BadgeCheck, Check, Headphones, ListMusic, MonitorPlay, Music, SkipForward, Sparkles, Speaker, type LucideIcon } from 'lucide-react';
import { useEffect, useState } from 'react';
import { useNavigate } from 'react-router';
import { create } from 'zustand';
import { Dialog, DialogButton } from '@/components/Dialog';
import { useSignedIn } from '@/data/music/queries';
import { useLoudness } from '@/playback/loudness';
import { useQuality } from '@/playback/quality';
import { useProfile } from '@/profile';
import { usePlayer } from '@/state/player';
import { usePreferences } from '@/state/preferences';
import { useUi } from '@/state/ui';

/**
 * The phones' listening quiz (ListeningQuiz.swift), with the questions a computer has: offered once
 * after sign-in, and again from the foot of Settings. The profile carries that it was answered, so
 * that another device of the same account doesn't ask.
 */
interface Option {
  id: string;
  Icon: LucideIcon;
  title: string;
  detail: string;
  apply?: () => void;
}

const transitions = (automix: boolean, seconds: number) => () => {
  const player = usePlayer.getState();
  // A crossfade turns Automix off, so it goes first.
  player.setCrossfade(seconds);
  if (usePlayer.getState().automix !== automix) player.setAutomix(automix);
};

export const QUESTIONS: { id: string; title: string; options: Option[] }[] = [
  {
    id: 'output',
    title: 'What do you usually listen with?',
    options: [
      { id: 'headphones', Icon: Headphones, title: 'Headphones or earbuds', detail: 'At the end you can pick your model: BitChord knows how to correct thousands of them' },
      { id: 'speakers', Icon: Speaker, title: 'Speakers', detail: 'The most faithful sound, no effects added' },
    ],
  },
  {
    id: 'transitions',
    title: 'How should one song lead into the next?',
    options: [
      {
        id: 'automix',
        Icon: Sparkles,
        title: 'Blended, like a DJ',
        detail: 'Automix finds where two songs fit together. While it listens to a new one, for about a minute, it can use up to 1 GB of memory',
        apply: transitions(true, 0),
      },
      { id: 'crossfade', Icon: AudioLines, title: 'A gentle crossfade', detail: 'Six seconds of overlap between songs', apply: transitions(false, 6) },
      { id: 'gapless', Icon: SkipForward, title: 'Straight on, as on the album', detail: 'No overlap: live albums and DJ sets stay seamless', apply: transitions(false, 0) },
    ],
  },
  {
    id: 'videos',
    title: 'Music videos, or just the songs?',
    options: [
      { id: 'audio', Icon: Music, title: 'Just the songs', detail: 'A music video plays as its official audio: cleaner sound, no talking', apply: () => usePlayer.getState().setPreferMusicOnly(true) },
      { id: 'video', Icon: MonitorPlay, title: 'Videos too', detail: 'Music videos play with their own soundtrack', apply: () => usePlayer.getState().setPreferMusicOnly(false) },
    ],
  },
];

/** What every answer shares: the best sound the connection allows, levelled. */
export function applyAnswers(chosen: Readonly<Record<string, string>>): void {
  useQuality.getState().setStep('LOSSLESS');
  usePreferences.getState().change({ adaptiveQuality: true });
  useLoudness.getState().setOn(true);
  for (const { id, options } of QUESTIONS) options.find((option) => option.id === chosen[id])?.apply?.();
}

const useQuiz = create<{ open: boolean }>()(() => ({ open: false }));
export const openListeningQuiz = () => useQuiz.setState({ open: true });

/** Long enough for the window to settle, and for the profile to say that another device was asked. */
const OFFER_AFTER_MS = 6_000;

/** Mounted once: offers the quiz when it is due, and shows it when asked for. */
export function ListeningQuizHost() {
  const { open } = useQuiz();
  const signedIn = useSignedIn();
  const done = usePreferences((s) => s.onboardingDone);
  useEffect(() => {
    if (done || !signedIn) return;
    const timer = setInterval(() => {
      // Never over the full-screen player, nor while the profile is still being read.
      if (useUi.getState().fullScreen || useProfile.getState().view?.syncing) return;
      clearInterval(timer);
      openListeningQuiz();
    }, OFFER_AFTER_MS);
    return () => clearInterval(timer);
  }, [done, signedIn]);
  return open ? <ListeningQuiz /> : null;
}

const option = 'flex w-full items-center gap-3.5 rounded-[14px] bg-quinary px-4 py-3 text-start ring-key hover:bg-quaternary aria-pressed:ring-2';

function ListeningQuiz() {
  /** 0 is the introduction, then the questions, then the closing page. */
  const [step, setStep] = useState(0);
  const [chosen, setChosen] = useState<Record<string, string>>({});
  const navigate = useNavigate();
  const question = QUESTIONS[step - 1];
  const finished = step > QUESTIONS.length;

  const close = () => {
    usePreferences.getState().change({ onboardingDone: true });
    useQuiz.setState({ open: false });
  };
  const finish = (to?: string) => {
    applyAnswers(chosen);
    close();
    if (to) void navigate(to);
  };

  const back = step > 0 && <DialogButton onClick={() => setStep(step - 1)}>Back</DialogButton>;
  const skip = <DialogButton onClick={close}>Skip</DialogButton>;

  if (finished) {
    const headphones = chosen.output === 'headphones';
    return (
      <Dialog
        title="All set"
        description="BitChord will use the settings that suit how you listen. Each one can still be changed in Settings."
        keepOpen
        onClose={close}
        actions={
          <>
            {back}
            {headphones && <DialogButton onClick={() => finish('/settings/equalizer')}>Pick my headphones</DialogButton>}
            <DialogButton tone="primary" autoFocus onClick={() => finish()}>
              Start listening
            </DialogButton>
          </>
        }
      >
        <BadgeCheck size={40} className="text-key" aria-hidden="true" />
      </Dialog>
    );
  }
  if (!question) {
    return (
      <Dialog
        title="Set up your sound"
        description="A few questions about how you listen, and BitChord picks the quality and the transitions that suit you. You can skip it now and take it any time from the bottom of Settings."
        keepOpen
        onClose={close}
        actions={
          <>
            {skip}
            <DialogButton tone="primary" autoFocus onClick={() => setStep(1)}>
              Start
            </DialogButton>
          </>
        }
      >
        <p className="flex items-center gap-2 type-callout-emphasized text-secondary">
          <ListMusic size={16} aria-hidden="true" />
          Less than a minute · 3 questions
        </p>
      </Dialog>
    );
  }
  return (
    <Dialog
      title={question.title}
      description={`Question ${step} of ${QUESTIONS.length}`}
      keepOpen
      onClose={close}
      actions={
        <>
          {back}
          {skip}
        </>
      }
    >
      <div className="flex flex-col gap-2">
        {question.options.map(({ id, Icon, title, detail }) => (
          <button
            key={id}
            type="button"
            className={option}
            aria-pressed={chosen[question.id] === id}
            onClick={() => {
              setChosen({ ...chosen, [question.id]: id });
              setStep(step + 1);
            }}
          >
            <Icon size={22} strokeWidth={1.8} className="flex-none text-key" aria-hidden="true" />
            <span className="flex min-w-0 flex-1 flex-col gap-0.5">
              <span className="type-body-emphasized text-primary">{title}</span>
              <span className="type-callout text-secondary">{detail}</span>
            </span>
            {chosen[question.id] === id && <Check size={18} className="flex-none text-key" aria-hidden="true" />}
          </button>
        ))}
      </div>
    </Dialog>
  );
}
