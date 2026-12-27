import { RefreshCw, Sparkles, Zap } from 'lucide-react';
import { useEffect, useState, type FormEvent } from 'react';
import { AskFirstButton } from '@/components/ConfirmDialog';
import { PROVIDER_IDS, PROVIDERS, type Problem, type ProviderId } from '@/ai/models';
import { activeAi, changeAi, connectAi, disconnectAi, loadAiKeys, useAi } from '@/ai/store';
import { PRICING, problemText } from '@/ai/words';
import { PageHeader } from '@/components/PageHeader';
import { desktop } from '@/desktop';
import { Toggle } from './IntegrationSettings';
import { settingsUi } from './settingsStyles';

/** The AIs the listener has connected with keys of their own, and how a request behaves. */
export default function AiSettingsPage() {
  const settings = useAi((s) => s.settings);
  useEffect(() => void loadAiKeys(), []);
  return (
    <div className={settingsUi.centered}>
      <PageHeader title="AI for playlists" back fallback="/settings" />
      <div className={settingsUi.body}>
        <p className="mx-4 mb-5 type-callout text-secondary">
          BitChord uses your own API key, from a service with a free tier: Google AI Studio (Gemini), GroqCloud or OpenRouter. No card is needed.
          Requests go straight from this computer to the service.
        </p>
        {PROVIDER_IDS.map((id) => (
          <Account key={id} id={id} />
        ))}
        <h2 className={settingsUi.sectionHeader}>During a request</h2>
        <section className={settingsUi.group}>
          <Toggle
            icon={<RefreshCw size={18} />}
            label="Automatic retry"
            detail="If a model is busy, too slow, out of quota or not available, BitChord tries the next model and then your other connected AIs, without you doing anything."
            checked={settings.autoRetry}
            onChange={(autoRetry) => changeAi({ autoRetry })}
          />
          <Toggle
            icon={<Zap size={18} />}
            label="Fast answers"
            detail="Asks the AI to think only briefly before writing. Choosing songs needs little reasoning, so playlists arrive much sooner and cost less."
            checked={settings.fastAnswers}
            onChange={(fastAnswers) => changeAi({ fastAnswers })}
          />
        </section>
      </div>
    </div>
  );
}

function Account({ id }: { id: ProviderId }) {
  const { displayName, keyPage } = PROVIDERS[id];
  const { settings, keys } = useAi();
  const end = keys?.[id];
  const inUse = activeAi({ settings, keys }) === id;
  const [open, setOpen] = useState(false);
  const [key, setKey] = useState('');
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<Problem | null>(null);

  const connect = async (event: FormEvent) => {
    event.preventDefault();
    if (busy || !key.trim()) return;
    setBusy(true);
    setProblem(null);
    const said = await connectAi(id, key);
    setBusy(false);
    setProblem(said);
    if (said?.kind !== 'invalid-key') {
      setKey('');
      setOpen(false);
    }
  };

  return (
    <div className="mb-4">
      <section className={settingsUi.group}>
        <div className={settingsUi.integration}>
          <span className={settingsUi.rowIcon} aria-hidden="true">
            <Sparkles size={18} />
          </span>
          <span className={settingsUi.rowText}>
            <span>{displayName}</span>
            {end && inUse && <span className={settingsUi.rowDetail}>Used for playlists</span>}
          </span>
          <span className={settingsUi.value}>
            {end ? `•••• ${end}` : null}
            {end && !inUse && (
              <button type="button" className={settingsUi.inlineButton} onClick={() => changeAi({ preferred: id })}>
                Use for playlists
              </button>
            )}
            {end ? (
              <AskFirstButton label="Disconnect" className={settingsUi.inlineButton} title={`Disconnect ${displayName}?`} onConfirm={() => void disconnectAi(id)}>
                Its key is deleted here. To use it again you’ll have to paste the key again.
              </AskFirstButton>
            ) : (
              <button type="button" className={settingsUi.inlineButton} aria-expanded={open} onClick={() => setOpen(!open)}>
                Connect
              </button>
            )}
          </span>
        </div>
        {open && !end && (
          <form className="flex flex-col gap-3 px-4 py-3" onSubmit={(event) => void connect(event)}>
            <p className="type-callout text-secondary">
              1. Get a free key at{' '}
              <button type="button" className={settingsUi.inlineLink} onClick={() => desktop?.openExternal?.(`https://${keyPage}`)}>
                {keyPage}
              </button>
              . 2. Paste it here.
            </p>
            <div className="flex gap-2.5">
              <input
                type="password"
                className={settingsUi.inputWide}
                value={key}
                placeholder="Paste your API key"
                aria-label="Paste your API key"
                autoComplete="off"
                spellCheck={false}
                autoFocus
                onChange={(event) => setKey(event.currentTarget.value)}
              />
              <button type="submit" className={settingsUi.primaryButton} disabled={busy || !key.trim()}>
                {busy ? 'Checking the key…' : 'Connect'}
              </button>
            </div>
          </form>
        )}
      </section>
      {problem && (
        <p role="alert" className={settingsUi.footer}>
          {problem.kind === 'invalid-key' ? problemText(problem) : `Saved, but it couldn’t be checked: ${problemText(problem)}`}
        </p>
      )}
      {open && !end && <p className={settingsUi.footer}>{PRICING[id]}</p>}
    </div>
  );
}
