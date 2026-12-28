import { ChartNoAxesColumn, CloudCog, Tags } from 'lucide-react';
import { PageHeader } from '@/components/PageHeader';
import { desktop } from '@/desktop';
import { useReplaySettings } from '@/playback/listening';
import { profileOffered, useProfile } from '@/profile';
import { BackupSection } from './BackupSection';
import { Toggle } from './IntegrationSettings';
import { LinkRow } from './SettingsPage';
import { settingsUi } from './settingsStyles';

/** The profile every device shares, the listening history, and a copy of both in a file. */
export default function YourDataSettingsPage() {
  const profile = useProfile((s) => s.view);
  const { genres, setGenres } = useReplaySettings();
  const offered = profileOffered(profile);
  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Your data" back fallback="/settings" />
      <div className={settingsUi.body}>
        {(offered || desktop?.listening) && (
          <section className={settingsUi.group}>
            {offered && (
              <LinkRow
                to="/settings/profile"
                icon={<span className={settingsUi.rowIcon}><CloudCog size={18} /></span>}
                title="Profile on every device"
                value={profile?.status === 'connected' ? 'On' : profile?.status === 'reconnect' ? 'Reconnect' : 'The same settings, keys and add-ons everywhere'}
              />
            )}
            {desktop?.listening && (
              <>
                <LinkRow to="/replay" icon={<span className={settingsUi.rowIcon}><ChartNoAxesColumn size={18} /></span>} title="Replay" value="What you listened to, month by month" />
                <Toggle
                  label="Genres in Replay"
                  detail="Asks MusicBrainz for the genres of the artists you listen to. Only the artist’s name is sent."
                  icon={<Tags size={18} />}
                  checked={genres}
                  onChange={setGenres}
                />
              </>
            )}
          </section>
        )}
        <BackupSection />
      </div>
    </div>
  );
}
