import { Loader2 } from 'lucide-react';
import type { ConnectPairing } from '@bitchord/shared/connect';

/** What a pairing looks like while it goes on, in the devices panel and in an invitation alike. */

export const isPairing = (pairing: ConnectPairing | null): pairing is ConnectPairing =>
  pairing?.status === 'connecting' || pairing?.status === 'waiting';

/** The six digits to compare; a spinner until both sides have their keys. */
export function PairingCode({ code }: { code: string | null }) {
  if (!code) return <Loader2 size={18} className="mt-2 animate-spin text-secondary" />;
  return (
    <>
      <div className="mt-1 font-mono text-[26px] leading-9 tracking-[0.2em] text-primary">
        {code.slice(0, 3)} {code.slice(3)}
      </div>
      <div className="type-footnote text-secondary">Check the phone shows the same code, and confirm there.</div>
    </>
  );
}

export function PairingFailure({ pairing, className = '' }: { pairing: ConnectPairing; className?: string }) {
  if (pairing.status !== 'declined' && pairing.status !== 'failed') return null;
  return (
    <div className={`${className} type-footnote text-secondary`}>
      {pairing.status === 'declined' ? `${pairing.name} said no.` : `Couldn’t pair with ${pairing.name}.`}
    </div>
  );
}
