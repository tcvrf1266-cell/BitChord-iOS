import { FileText } from 'lucide-react';
import { useState } from 'react';
import { PageHeader } from '@/components/PageHeader';
import { desktop, useDesktopSettings, useSetDesktopSettings } from '@/desktop';
import { toast } from '@/state/toast';
import { Toggle } from './IntegrationSettings';
import { settingsUi } from './settingsStyles';

/** Whether the diagnostic log is kept, and how to get it. The iPhone app and the television have the same page. */
export default function DiagnosticLogPage() {
  const settings = useDesktopSettings();
  const set = useSetDesktopSettings();
  const [busy, setBusy] = useState(false);
  const on = settings.data?.diagnosticLog ?? true;

  async function take() {
    setBusy(true);
    const path = await desktop?.diagnostics?.handOver().catch(() => null);
    setBusy(false);
    toast(path ? 'Saved in Downloads' : 'The log could not be saved.');
  }

  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Diagnostic log" back fallback="/settings/advanced" />
      <div className={settingsUi.body}>
        <section className={settingsUi.group}>
          <Toggle
            label="Keep a diagnostic log"
            detail="Writes what the app does to a file on this computer. When something goes wrong, it helps work out why. It stays here and leaves only if you take it. Turning it off deletes the file."
            icon={<FileText size={18} />}
            checked={on}
            onChange={(next) => set.mutate({ diagnosticLog: next })}
          />
          {on && (
            <div className={settingsUi.row}>
              <span className={settingsUi.rowText}>
                <span>Take the file</span>
                <span className={settingsUi.rowDetail}>
                  Puts a copy in Downloads and shows it. Send it only to people you trust: it describes what you played and did in the app.
                </span>
              </span>
              <button type="button" className={`${settingsUi.secondaryButton} ml-4`} disabled={busy} onClick={() => void take()}>
                Save a copy
              </button>
            </div>
          )}
        </section>
        <p className={settingsUi.footer}>
          To say when a problem happened, open the menu of the song that is playing and choose “Mark a problem here”.
        </p>
      </div>
    </div>
  );
}
