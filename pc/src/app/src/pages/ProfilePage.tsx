import { CloudCog } from 'lucide-react';
import { useEffect } from 'react';
import { PageHeader } from '@/components/PageHeader';
import { PrefetchLink } from '@/components/PrefetchLink';
import { useConnect } from '@/connect/session';
import { desktop, type ProfileView } from '@/desktop';
import { useProfile } from '@/profile';
import { settingsUi } from './settingsStyles';

/** One profile on every device of the listener's. The iPhone app and the television have the same page. */
export default function ProfilePage() {
  const view = useProfile((s) => s.view);
  // Nobody is waiting any more: a yes given later still counts, without this page.
  useEffect(() => () => desktop?.profile?.do('cancel'), []);
  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Profile on every device" back fallback="/settings/your-data" />
      <div className={settingsUi.body}>{view && (view.status === 'connected' ? <Connected view={view} /> : <Connect view={view} />)}</div>
    </div>
  );
}

const PROBLEMS: Record<NonNullable<ProfileView['problem']>, string> = {
  offline: 'No connection right now. It carries on by itself when it’s back.',
  'storage-full': 'Your Google Drive is full: free some space to go on syncing.',
  'newer-version': 'Another device has a newer BitChord. Update this one to go on syncing.',
  refused: 'The last sync didn’t go through. It tries again by itself.',
};

const REFUSALS = {
  declined: 'You said no on the iPhone or iPad. If you change your mind, try again.',
  unavailable:
    'That iPhone or iPad isn’t connected to a profile yet. On it, open Settings, Your data, Profile on every device, and continue with Google. Then try again here.',
  'no-connection': 'Couldn’t connect. Check the connection and try again.',
};

function Connect({ view: { status, hasAccount, signIn } }: { view: ProfileView }) {
  const asking = signIn.state === 'looking' || signIn.state === 'asking';
  const busy = signIn.state === 'joining';
  const findable = useConnect((s) => s.snapshot?.enabled ?? true);
  return (
    <>
      <p className={INTRO}>
        {status === 'reconnect'
          ? 'This device’s sign-in to your profile no longer works. Take it from your iPhone or iPad again: nothing has been lost.'
          : 'Settings, API keys, connected accounts, add-ons and Replay: every device of yours finds everything as you left it. What you change on one changes on the others too, by itself.'}
      </p>
      <p className={INTRO}>
        It’s kept in a hidden folder of your own Google Drive, reserved for BitChord. Only you can get to it, and BitChord can’t see your other files.
      </p>
      <section className={settingsUi.group}>
        {asking ? (
          <div className="flex flex-col items-start gap-3 px-4 py-4">
            <p>
              {signIn.state === 'asking'
                ? `Now on ${signIn.name}: open BitChord and choose “Share my profile”.`
                : findable
                  ? 'On your iPhone or iPad, open the latest BitChord on the same network as this computer. If you’ve never paired the two, do it in “Connect to Phone”.'
                  : 'This computer isn’t looking for phones: first turn on “Find Phones on This Network” in “Connect to Phone”.'}
            </p>
            <p className="type-callout text-secondary">This page goes on by itself.</p>
            <div className="flex gap-2.5">
              {signIn.state === 'looking' && (
                <PrefetchLink to="/settings/connect" className={settingsUi.secondaryButton}>
                  Connect to Phone
                </PrefetchLink>
              )}
              <button type="button" className={settingsUi.secondaryButton} onClick={() => desktop?.profile?.do('cancel')}>
                Cancel
              </button>
            </div>
          </div>
        ) : (
          <div className={settingsUi.row}>
            <span className={settingsUi.rowIcon} aria-hidden="true">
              <CloudCog size={18} />
            </span>
            <span className={settingsUi.rowText}>
              <span>Your profile, on every device</span>
              <span className={settingsUi.rowDetail}>
                {hasAccount
                  ? 'Your iPhone or iPad, already connected to the profile, gives it to this computer: you only say yes there. It’s needed only once.'
                  : 'Sign in to YouTube Music first: the profile belongs to that account.'}
              </span>
            </span>
            <button
              type="button"
              className={`${settingsUi.primaryButton} ml-4`}
              disabled={busy || !hasAccount}
              onClick={() => desktop?.profile?.do('sign-in')}
            >
              {busy ? 'Looking for your profile…' : 'Take it from my iPhone or iPad'}
            </button>
          </div>
        )}
      </section>
      {signIn.state === 'refused' && (
        <p role="alert" className={settingsUi.footer}>
          {REFUSALS[signIn.reason]}
        </p>
      )}
    </>
  );
}

function Connected({ view: { email, syncing, lastSync, problem } }: { view: ProfileView }) {
  return (
    <>
      <p className={INTRO}>This device shares its settings, keys, connected accounts, add-ons and Replay with your others. There’s nothing to do.</p>
      <section className={settingsUi.group}>
        <div className={settingsUi.row}>
          <span className={settingsUi.rowText}>Google account</span>
          <span className={settingsUi.value}>{email}</span>
        </div>
        <div className={settingsUi.row}>
          <span className={settingsUi.rowText}>
            <span>Last sync</span>
            {problem && <span className={settingsUi.rowDetail}>{PROBLEMS[problem]}</span>}
          </span>
          <span className={settingsUi.value}>
            {syncing ? 'Syncing…' : lastSync ? new Date(lastSync).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : null}
          </span>
          <button type="button" className={`${settingsUi.secondaryButton} ml-4`} disabled={syncing} onClick={() => desktop?.profile?.do('sync')}>
            Sync now
          </button>
        </div>
      </section>
      <section className={settingsUi.group}>
        <div className={settingsUi.row}>
          <span className={settingsUi.rowText}>
            <span>Disconnect this device</span>
            <span className={settingsUi.rowDetail}>
              Everything stays on this device and in your Google Drive, but changes no longer travel. If you connect it again, it takes the profile as it is
              then.
            </span>
          </span>
          <button type="button" className={`${settingsUi.secondaryButton} ml-4`} onClick={() => desktop?.profile?.do('disconnect')}>
            Disconnect
          </button>
        </div>
      </section>
    </>
  );
}

const INTRO = 'mx-4 mb-5 type-callout text-secondary';
