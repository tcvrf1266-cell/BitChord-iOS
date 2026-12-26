import { CloudCog } from 'lucide-react';
import { useEffect } from 'react';
import { PageHeader } from '@/components/PageHeader';
import { desktop, type ProfileView } from '@/desktop';
import { useProfile } from '@/profile';
import { settingsUi } from './settingsStyles';

/** One profile on every device of the listener's. The iPhone app and the television have the same page. */
export default function ProfilePage() {
  const view = useProfile((s) => s.view);
  // Leaving the page with a code still to confirm gives it up.
  useEffect(() => () => desktop?.profile?.do('cancel'), []);
  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Profile on every device" back fallback="/settings" />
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

function Connect({ view: { status, hasAccount, signIn } }: { view: ProfileView }) {
  const waiting = signIn.state === 'code' ? signIn : null;
  const busy = signIn.state === 'asking' || signIn.state === 'joining';
  return (
    <>
      <p className={INTRO}>
        {status === 'reconnect'
          ? 'Google asks you to sign in again to keep this device in step. Nothing has been lost.'
          : 'Settings, API keys, connected accounts, add-ons and Replay: every device of yours finds everything as you left it. What you change on one changes on the others too, by itself.'}
      </p>
      <p className={INTRO}>
        It’s kept in a hidden folder of your own Google Drive, reserved for BitChord. Only you can get to it, and BitChord can’t see your other files.
      </p>
      <section className={settingsUi.group}>
        {waiting ? (
          <div className="flex flex-col gap-3 px-4 py-4">
            <p>Google’s page has opened in your browser. Confirm this code there:</p>
            <p className="type-title-2-emphasized tracking-widest select-text">{waiting.code}</p>
            <p className="type-callout text-secondary">
              Pick the same Google account you chose on your iPhone, and leave the permission ticked. This page goes on by itself.
            </p>
            <div className="flex gap-2.5">
              <button type="button" className={settingsUi.secondaryButton} onClick={() => desktop?.openExternal?.(waiting.link)}>
                Open Google’s page again
              </button>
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
                  ? 'Choose the same Google account on every device. It’s needed only once on each.'
                  : 'Sign in to YouTube Music first: the profile belongs to that account.'}
              </span>
            </span>
            <button
              type="button"
              className={`${settingsUi.primaryButton} ml-4`}
              disabled={busy || !hasAccount}
              onClick={() => desktop?.profile?.do('sign-in')}
            >
              {busy ? 'Looking for your profile…' : status === 'reconnect' ? 'Reconnect' : 'Continue with Google'}
            </button>
          </div>
        )}
      </section>
      {signIn.state === 'refused' && (
        <p role="alert" className={settingsUi.footer}>
          {signIn.declined
            ? 'Google didn’t give access to the hidden folder. Try again and leave the permission ticked.'
            : 'Couldn’t connect. Check the connection and try again.'}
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
