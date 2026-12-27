import { FileDown, FileUp } from 'lucide-react';
import { useState } from 'react';
import { desktop, type BackupFile, type BackupProblem } from '@/desktop';
import { heldSettings, takeSettings } from '@/profile';
import { toast } from '@/state/toast';
import { settingsUi } from './settingsStyles';

const PROBLEMS: Record<BackupProblem, string> = {
  'not-a-backup': 'This isn’t a BitChord backup.',
  'other-app': 'This backup is from another app.',
  newer: 'This backup was made by a newer BitChord. Update this one first.',
  failed: 'The file could not be read or written.',
};

const day = (iso: string) => {
  const at = new Date(iso);
  return Number.isNaN(at.getTime()) ? '?' : at.toLocaleDateString(undefined, { dateStyle: 'medium' });
};

/** Export and import of settings and listening history, the phones' "Your data". */
export function BackupSection() {
  const backup = desktop?.backup;
  const [busy, setBusy] = useState(false);
  /** A file that was opened and waits for a yes. */
  const [file, setFile] = useState<BackupFile | null>(null);
  if (!backup) return null;

  const during = (what: () => Promise<void>) => async () => {
    setBusy(true);
    await what().catch(() => toast(PROBLEMS.failed));
    setBusy(false);
  };
  const save = during(async () => {
    const done = await backup.save(heldSettings());
    if (done) toast(done.ok ? 'Settings and listening history exported' : PROBLEMS[done.problem]);
  });
  const open = during(async () => {
    const found = await backup.open();
    if (found?.ok) setFile(found);
    else if (found) toast(PROBLEMS[found.problem]);
  });
  const restore = during(async () => {
    setFile(null);
    const done = await backup.restore();
    if (!done.ok) return toast(PROBLEMS[done.problem]);
    takeSettings(done.settings);
    toast('Settings and listening history imported');
  });

  return (
    <>
      <h2 className={settingsUi.sectionHeader}>Your data</h2>
      <section className={settingsUi.group}>
        <div className={`${settingsUi.row} gap-4`}>
          <span className={settingsUi.rowIcon} aria-hidden="true">
            <FileUp size={18} />
          </span>
          <span className={settingsUi.rowText}>
            <span>Export data</span>
            <span className={settingsUi.rowDetail}>
              Settings and listening history, in one file. Keys and passwords aren’t in it. The iPhone app and the television read it too.
            </span>
          </span>
          <button type="button" className={`${settingsUi.secondaryButton}`} disabled={busy} onClick={() => void save()}>
            Export
          </button>
        </div>
        <div className={`${settingsUi.row} gap-4`}>
          <span className={settingsUi.rowIcon} aria-hidden="true">
            <FileDown size={18} />
          </span>
          <span className={settingsUi.rowText}>
            <span>{file ? 'Import this backup?' : 'Import data'}</span>
            <span className={settingsUi.rowDetail}>
              {file
                ? `Made on ${day(file.exportedAt)}, with ${file.months} months of listening. Your settings on this computer will be replaced.`
                : 'From a file made by Export data, here or on another device of yours. Its settings replace the ones here; its listening history is added, and nothing you have here is lost.'}
            </span>
          </span>
          {file && (
            <button type="button" className={`${settingsUi.secondaryButton}`} disabled={busy} onClick={() => setFile(null)}>
              Cancel
            </button>
          )}
          <button type="button" className={`${file ? settingsUi.primaryButton : settingsUi.secondaryButton}`} disabled={busy} onClick={() => void (file ? restore() : open())}>
            Import
          </button>
        </div>
      </section>
    </>
  );
}
