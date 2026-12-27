import { FileText, Flame, Gauge } from 'lucide-react';
import { PageHeader } from '@/components/PageHeader';
import { config } from '@/config';
import { usePlayer } from '@/state/player';
import { usePreferences } from '@/state/preferences';
import { Toggle } from './IntegrationSettings';
import { LinkRow } from './SettingsPage';
import { settingsUi } from './settingsStyles';

/** What few people look for: the best part, what is playing in figures, the diagnostic log. */
export default function AdvancedSettingsPage() {
  const bestPart = usePreferences((s) => s.bestPart);
  const showNerdStats = usePlayer((s) => s.showNerdStats);
  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Advanced" back fallback="/settings" />
      <div className={settingsUi.body}>
        <section className={settingsUi.group}>
          <Toggle
            label="Best Part button"
            detail="A button in the full-screen player that jumps to the part of the song people replay the most."
            icon={<Flame size={18} />}
            checked={bestPart}
            onChange={(on) => usePreferences.getState().change({ bestPart: on })}
          />
          <Toggle
            label="Show Stats for Nerds"
            detail="Codec, bitrate and sample rate under the artist in the full-screen player, and what Automix is doing."
            icon={<Gauge size={18} />}
            checked={showNerdStats}
            onChange={usePlayer.getState().setShowNerdStats}
          />
          {config.desktop && (
            <LinkRow to="/settings/diagnostic-log" icon={<span className={settingsUi.rowIcon}><FileText size={18} /></span>} title="Diagnostic log" value="Helps find bugs" />
          )}
        </section>
      </div>
    </div>
  );
}
