import { Cloud, HardDrive } from 'lucide-react';
import { useEffect, useState } from 'react';
import { ConfirmDialog } from '@/components/ConfirmDialog';
import { Dialog, DialogButton, dialogField } from '@/components/Dialog';
import { PrefetchLink } from '@/components/PrefetchLink';
import { desktop, type NetworkKind, type NetworkState } from '@/desktop';
import { settingsUi } from '@/pages/settingsStyles';
import { toast } from '@/state/toast';
import { failureText, KIND_NAMES, NETWORK_KINDS, useNetwork, watchNetwork } from './library';

/** The iPhone's Sources, for the listener's own servers: WebDAV and a shared folder. */
const ABOUT: Record<NetworkKind, string> = {
  webdav: 'Point BitChord at a WebDAV music folder: your Nextcloud Music directory or any server speaking WebDAV.',
  smb: 'Point BitChord at a shared music folder: a NAS or a Windows share speaking SMB.',
};

interface Field {
  /** As the phones call it; `password` is never read back. */
  name: string;
  label: string;
  hint: string;
  needed?: boolean;
}

const FIELDS: Record<NetworkKind, Field[]> = {
  webdav: [
    { name: 'webdav_url', label: 'Server address', hint: 'https://cloud.example.com/remote.php/dav/files/user/Music', needed: true },
    { name: 'webdav_username', label: 'Username', hint: '' },
    { name: 'password', label: 'Password', hint: '' },
  ],
  smb: [
    { name: 'smb_host', label: 'Server name or address', hint: 'nas.local', needed: true },
    { name: 'smb_share', label: 'Share name', hint: 'Music', needed: true },
    { name: 'smb_base_path', label: 'Folder inside the share (optional)', hint: 'media/music' },
    { name: 'smb_username', label: 'Username', hint: '' },
    { name: 'password', label: 'Password', hint: '' },
  ],
};

const ICONS = { webdav: Cloud, smb: HardDrive } as const;

function summary(kind: NetworkKind, { set, fields }: NetworkState): string {
  if (!set[kind]) return kind === 'webdav' ? 'Music on your server' : 'Music on a file share';
  const parts = kind === 'webdav' ? [fields.webdav_url, fields.webdav_username] : [fields.smb_host, fields.smb_share, fields.smb_username];
  return parts.filter(Boolean).join(' · ');
}

export function ServerSettings() {
  const state = useNetwork((s) => s.state);
  useEffect(watchNetwork, []);
  const [editing, setEditing] = useState<NetworkKind | null>(null);
  const [leaving, setLeaving] = useState<NetworkKind | null>(null);
  if (!state) return null;
  return (
    <>
      <h2 className={settingsUi.sectionHeader}>Your Server</h2>
      <section className={settingsUi.group}>
        {NETWORK_KINDS.filter((kind) => state.can[kind]).map((kind) => {
          const Icon = ICONS[kind];
          return (
            <div key={kind} className={settingsUi.integration}>
              <span className={settingsUi.rowIcon}>
                <Icon size={19} strokeWidth={1.8} />
              </span>
              <span className={`${settingsUi.rowText} min-w-0`}>
                {state.set[kind] ? (
                  <PrefetchLink to={`/network/${kind}`} className="truncate hover:underline">
                    {KIND_NAMES[kind]}
                  </PrefetchLink>
                ) : (
                  <span>{KIND_NAMES[kind]}</span>
                )}
                <span className={`${settingsUi.rowDetail} truncate`}>{summary(kind, state)}</span>
              </span>
              <span className={settingsUi.value}>
                <button type="button" className={settingsUi.inlineButton} onClick={() => setEditing(kind)}>
                  {state.set[kind] ? 'Edit' : 'Connect'}
                </button>
                {state.set[kind] && (
                  <button type="button" className={settingsUi.inlineButton} onClick={() => setLeaving(kind)}>
                    Disconnect
                  </button>
                )}
              </span>
            </div>
          );
        })}
      </section>
      <p className={settingsUi.footer}>
        The music you keep on a NAS or a server of your own, as a library beside Downloads. Songs play straight from there, in the
        quality of the file. The password stays on this computer, encrypted, and travels only with your synced profile.
      </p>
      {editing && <ServerEditor kind={editing} state={state} onClose={() => setEditing(null)} />}
      {leaving && (
        <ConfirmDialog
          title={`Disconnect ${KIND_NAMES[leaving]}?`}
          confirmLabel="Disconnect"
          onConfirm={() => {
            void desktop?.network?.clear(leaving);
            setLeaving(null);
          }}
          onCancel={() => setLeaving(null)}
        >
          BitChord forgets the address and the password. The music on the server isn’t touched.
        </ConfirmDialog>
      )}
    </>
  );
}

function ServerEditor({ kind, state, onClose }: { kind: NetworkKind; state: NetworkState; onClose: () => void }) {
  const [values, setValues] = useState<Record<string, string>>(() => ({ ...state.fields }));
  const [result, setResult] = useState<{ good: boolean; text: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const fields = FIELDS[kind];
  const ready = !busy && fields.every(({ name, needed }) => !needed || values[name]?.trim());

  const test = async () => {
    setBusy(true);
    setResult(null);
    const answer = await desktop?.network?.test(kind, values).catch(() => null);
    setBusy(false);
    const good = !!answer?.ok;
    setResult({ good, text: good ? 'It works' : `Couldn’t reach it: ${failureText(answer && !answer.ok ? answer : { ok: false, reason: '', status: null })}` });
    return good;
  };
  // What doesn't answer isn't kept: the message says why, and what was typed stays.
  const save = async () => {
    if (!ready || !(await test())) return;
    await desktop?.network?.save(kind, values);
    toast(`${KIND_NAMES[kind]} connected`);
    onClose();
  };

  return (
    <Dialog
      title={KIND_NAMES[kind]}
      description={ABOUT[kind]}
      onClose={onClose}
      onSubmit={() => void save()}
      actions={
        <>
          <DialogButton onClick={() => void test()} disabled={!ready}>
            Test
          </DialogButton>
          <DialogButton onClick={onClose}>Cancel</DialogButton>
          <DialogButton tone="primary" type="submit" disabled={!ready}>
            {busy ? 'Checking…' : 'Save'}
          </DialogButton>
        </>
      }
    >
      <div className="flex flex-col gap-2.5">
        {fields.map(({ name, label, hint }, i) => (
          <label key={name} className="flex flex-col gap-1 type-callout text-secondary">
            {label}
            <input
              className={dialogField}
              type={name === 'password' ? 'password' : 'text'}
              value={values[name] ?? ''}
              placeholder={name === 'password' && state.password[kind] ? 'Saved' : hint}
              spellCheck={false}
              autoComplete="off"
              autoFocus={i === 0}
              disabled={busy}
              onChange={(event) => {
                const { value } = event.currentTarget;
                setValues((all) => ({ ...all, [name]: value }));
                setResult(null);
              }}
            />
          </label>
        ))}
        {result && (
          <span role="status" className={`type-callout ${result.good ? 'text-key' : 'text-red'}`}>
            {result.text}
          </span>
        )}
      </div>
    </Dialog>
  );
}
