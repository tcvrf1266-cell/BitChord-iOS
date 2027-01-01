import { useReducedMotion } from '@/data/spotify/canvas';
import { lazy, Suspense, useEffect, useMemo, useState } from 'react';
import { AudioLines, ChevronRight, Focus, Gauge, Languages, Link2, PenTool, Quote, ShieldCheck } from 'lucide-react';
import { config } from '@/config';
import { PageHeader } from '@/components/PageHeader';
import { Select } from '@/components/Select';
import { useAppleSettings, type MotionQuality } from '@/data/apple/motionArt';
import {
  checkSignatureHealth,
  isValidSignatureApiUrl,
  normalizeSignatureApiUrl,
  useArtistSignatureSettings,
} from '@/data/artistSignature';
import { useExtension } from '@/extension/useExtension';
import { queryClient } from '@/lib/queryClient';
import { appLanguage, languageName, translationLanguages } from '@/lyrics/languages';
import { useLyricsSettings } from '@/lyrics/settings';
import { usePreferences } from '@/state/preferences';
import { SegmentedPills } from './AppearanceSettingsPage';
import { AppleMusicToggles, LyricSourcesAccess, Toggle } from './IntegrationSettings';
import { settingsUi } from './settingsStyles';

const LyricsSettings = lazy(() => import('@/shell/LyricsSettings').then((m) => ({ default: m.LyricsSettings })));

const MOTION_QUALITY_OPTIONS: { value: MotionQuality; label: string }[] = [
  { value: 'auto', label: 'Auto' },
  { value: 'high', label: 'High' },
  { value: 'low', label: 'Low' },
];

/** Artist Signatures toggle + inline API URL editor mirroring Android's SignatureApiEditor. */
function ArtistSignatureSettings() {
  const { enabled, apiUrl, setEnabled, setApiUrl } = useArtistSignatureSettings();
  const [draft, setDraft] = useState(apiUrl);
  const [busy, setBusy] = useState(false);
  const [status, setStatus] = useState<{ text: string; ok: boolean } | null>(null);

  useEffect(() => {
    setDraft(apiUrl);
  }, [apiUrl]);

  const verify = async (saveOnSuccess: boolean) => {
    const normalized = normalizeSignatureApiUrl(draft);
    if (!isValidSignatureApiUrl(normalized)) {
      setStatus({ text: 'Enter a valid http:// or https:// URL.', ok: false });
      return;
    }
    setBusy(true);
    setStatus(null);
    const ok = await checkSignatureHealth(normalized);
    setBusy(false);
    setStatus({
      text: ok ? 'Connected' : 'Could not reach the API at that URL',
      ok,
    });
    if (ok && saveOnSuccess) {
      setApiUrl(normalized);
      void queryClient.invalidateQueries({ queryKey: ['artist-signature'] });
    }
  };

  const removeUrl = () => {
    setApiUrl('');
    setDraft('');
    setStatus(null);
    void queryClient.invalidateQueries({ queryKey: ['artist-signature'] });
  };

  return (
    <>
      <Toggle
        label="Artist Signatures"
        detail="Shows a handwritten signature when Apple Music has no title logo."
        icon={<PenTool size={18} />}
        checked={enabled}
        onChange={setEnabled}
      />
      {enabled && (
        <div className="relative flex flex-col items-stretch gap-2 px-4 py-[11px] hairline-[16px]">
          <div className="flex items-center gap-2">
            <span className={settingsUi.rowIcon} aria-hidden="true"><Link2 size={18} /></span>
            <input
              type="url"
              value={draft}
              onChange={(e) => {
                setDraft(e.target.value);
                setStatus(null);
              }}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && !busy && draft.trim()) void verify(true);
              }}
              placeholder="https://signatures.example.com"
              aria-label="Signature API URL"
              className={settingsUi.inputWide}
            />
            <div className="flex flex-none items-center gap-2">
              <button
                type="button"
                disabled={busy || !draft.trim()}
                onClick={() => void verify(false)}
                className={settingsUi.secondaryButton}
              >
                {busy ? 'Testing…' : 'Test'}
              </button>
              <button
                type="button"
                disabled={busy || !draft.trim()}
                onClick={() => void verify(true)}
                className={settingsUi.primaryButton}
              >
                Save
              </button>
              {apiUrl && (
                <button
                  type="button"
                  disabled={busy}
                  onClick={removeUrl}
                  className={`${settingsUi.secondaryButton} text-destructive!`}
                >
                  Remove
                </button>
              )}
            </div>
          </div>
          {status && (
            <p className={`pl-8 type-callout ${status.ok ? 'text-green' : 'text-destructive'}`}>
              {status.text}
            </p>
          )}
        </div>
      )}
    </>
  );
}

/** Covers and lyrics: moving covers, signatures, and where lyrics come from. */
export default function CoversLyricsSettingsPage() {
  const extension = useExtension();
  const present = extension.state === 'present';
  const [lyrics, setLyrics] = useState(false);
  const still = useReducedMotion();
  const motion = useAppleSettings((s) => s.motion);
  const motionQuality = useAppleSettings((s) => s.motionQuality);
  const setMotionQuality = useAppleSettings((s) => s.setMotionQuality);
  const { preferSyllables, setPreferSyllables, translateTo, setTranslateTo } = useLyricsSettings();
  const lyricsBlur = usePreferences((s) => s.lyricsBlur);
  const languages = useMemo(
    () => [{ value: '', label: `App language (${languageName(appLanguage())})` }, ...translationLanguages()],
    [],
  );

  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Covers & lyrics" back fallback="/settings" />
      <div className={settingsUi.body}>
        <h2 className={settingsUi.sectionHeaderFirst}>Covers</h2>
        <section className={settingsUi.group}>
          <AppleMusicToggles />
          {motion && (
            <div className={`${settingsUi.row} gap-4`}>
              <span className={settingsUi.rowIcon} aria-hidden="true"><Gauge size={18} /></span>
              <span className={settingsUi.rowText}>
                <span>Animated Artwork Quality</span>
                <span className={settingsUi.rowDetail}>
                  {still
                    ? 'Covers stay still because animation effects are off in Windows. Turn them on in Windows Settings, Accessibility, Visual effects.'
                    : 'Auto adjusts to your connection speed; High uses max quality with fallback.'}
                </span>
              </span>
              <SegmentedPills
                label="Animated Artwork Quality"
                value={motionQuality}
                options={MOTION_QUALITY_OPTIONS}
                onChange={setMotionQuality}
              />
            </div>
          )}
          <ArtistSignatureSettings />
        </section>

        <h2 className={settingsUi.sectionHeader}>Lyrics and translation</h2>
        <section className={settingsUi.group}>
          <button
            type="button"
            className={`${settingsUi.controlRow} w-full text-start`}
            onClick={() => setLyrics(true)}
          >
            <span className={settingsUi.rowIcon} aria-hidden="true"><Quote size={18} /></span>
            <span className={settingsUi.rowText}>
              <span>Lyric Sources</span>
              <span className={settingsUi.rowDetail}>Order and enabled providers</span>
            </span>
            <ChevronRight size={16} className={settingsUi.chevron} />
          </button>
          <Toggle
            label="Prefer syllable timing"
            detail="Keep looking past a line-timed answer for a word-timed one."
            icon={<AudioLines size={18} />}
            checked={preferSyllables}
            onChange={setPreferSyllables}
          />
          <Toggle
            label="Blur unfocused lyrics"
            detail="Keeps the spotlight on the current line."
            icon={<Focus size={18} />}
            checked={lyricsBlur}
            onChange={(on) => usePreferences.getState().change({ lyricsBlur: on })}
          />
          <div className={`${settingsUi.row} gap-4`}>
            <span className={settingsUi.rowIcon} aria-hidden="true"><Languages size={18} /></span>
            <span className={settingsUi.rowText}>
              <span>Translation language</span>
              <span className={settingsUi.rowDetail}>The language the translate button turns lyrics into.</span>
            </span>
            <Select label="Translation language" value={translateTo} options={languages} onChange={setTranslateTo} />
          </div>
        </section>

        {!config.desktop && (
          <section className={`${settingsUi.group} mt-3`}>
            <div className={settingsUi.integration}>
              <span className={settingsUi.rowIcon} aria-hidden="true"><ShieldCheck size={18} /></span>
              <span className={settingsUi.integrationName}>Lyric Sources Access</span>
              {present ? <LyricSourcesAccess /> : <span className={settingsUi.value}>Needs the extension</span>}
            </div>
          </section>
        )}
      </div>
      {lyrics && (
        <Suspense fallback={null}>
          <LyricsSettings onClose={() => setLyrics(false)} />
        </Suspense>
      )}
    </div>
  );
}
