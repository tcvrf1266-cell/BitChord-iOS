import { Music4, Puzzle, Signal } from 'lucide-react';
import { useEffect } from 'react';
import { ensureAddonsLoaded, useAddons } from '@/addons/store';
import { PageHeader } from '@/components/PageHeader';
import { Select } from '@/components/Select';
import { config } from '@/config';
import { lowerStep, speedText, useConnection } from '@/playback/adaptiveQuality';
import { QUALITY_STEPS, useQuality, type QualityStep } from '@/playback/quality';
import { usePreferences } from '@/state/preferences';
import { Toggle } from './IntegrationSettings';
import { LinkRow } from './SettingsPage';
import { settingsUi } from './settingsStyles';

const QUALITY_LABEL: Record<QualityStep, string> = { LOSSLESS: 'Lossless', HIGH: 'High', MEDIUM: 'Medium', LOW: 'Low' };
const QUALITY_DETAIL: Record<QualityStep, string> = {
  LOSSLESS: 'FLAC from your addons, from CD quality up to 24-bit/192 kHz. About 450 MB an hour, 1 GB or more in Hi-Res.',
  HIGH: 'Compressed at 256 to 320 kbps, from your addons. About 115 to 145 MB an hour.',
  MEDIUM: 'YouTube Music only, usually about 130 kbps. About 60 MB an hour.',
  LOW: 'YouTube Music at its smallest, about 64 kbps. About 30 MB an hour.',
};

/** Settings -> Addons, with how many are on. */
function AddonsLinkRow() {
  const sources = useAddons((s) => s.sources);
  const loaded = useAddons((s) => s.loaded);
  useEffect(() => void ensureAddonsLoaded(), []);
  const on = sources.filter((s) => s.enabled).length;
  const value = !loaded ? null : sources.length === 0 ? 'None' : on === 1 ? '1 on' : `${on} on`;
  return <LinkRow to="/settings/addons" icon={<span className={settingsUi.rowIcon}><Puzzle size={18} /></span>} title="Addons" value={value} />;
}

/** Where songs come from and how good they sound. */
export default function AudioQualitySettingsPage() {
  const quality = useQuality((s) => s.step);
  const adaptive = usePreferences((s) => s.adaptiveQuality);
  const connection = useConnection();
  const limited = adaptive && connection.cap && lowerStep(quality, connection.cap) !== quality ? connection.cap : null;
  const connectionWords = ['Plays a lighter copy while the connection is too slow for your choice, never a heavier one.'];
  if (adaptive && connection.kbps !== null) connectionWords.push(`Measured now: ${speedText(connection.kbps)}.`);
  if (limited) connectionWords.push(`Limited to ${QUALITY_LABEL[limited]}.`);

  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Audio Quality" back fallback="/settings" />
      <div className={settingsUi.body}>
        <section className={settingsUi.group}>
          {config.desktop && <AddonsLinkRow />}
          <label className={settingsUi.controlRow}>
            <span className={settingsUi.rowIcon} aria-hidden="true">
              <Music4 size={18} />
            </span>
            <span className={settingsUi.rowText}>
              <span>Audio Quality</span>
              <span className={settingsUi.rowDetail}>{QUALITY_DETAIL[quality]}</span>
            </span>
            <Select
              label="Audio Quality"
              value={quality}
              options={QUALITY_STEPS.map((step) => ({ value: step, label: QUALITY_LABEL[step] }))}
              onChange={useQuality.getState().setStep}
            />
          </label>
          <Toggle
            label="Adapt to the connection"
            detail={connectionWords.join(' ')}
            icon={<Signal size={18} />}
            checked={adaptive}
            onChange={(on) => usePreferences.getState().change({ adaptiveQuality: on })}
          />
        </section>
      </div>
    </div>
  );
}
