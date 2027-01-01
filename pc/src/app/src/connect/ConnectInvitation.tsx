import { useEffect, useState } from 'react';
import { Dialog, DialogButton } from '@/components/Dialog';
import { isPairing, PairingCode, PairingFailure } from './Pairing';
import { cancelPairing, pairWith, useConnect } from './session';

/**
 * A phone whose listener picked this computer there: only the computer can
 * start a pairing, so it asks here. Nothing starts without the click, since
 * anyone on the network can send an invitation. Each is asked about once: the
 * phone takes it back when its screen closes, and a later one is a new one.
 */
export function ConnectInvitation() {
  const devices = useConnect((s) => s.snapshot?.devices);
  const pairing = useConnect((s) => s.snapshot?.pairing ?? null);
  const [answered, setAnswered] = useState<readonly string[]>([]);
  /** The phone said yes to here, until its pairing ends. */
  const [accepted, setAccepted] = useState<string | null>(null);

  const inviting = (devices ?? []).filter((d) => d.invites);
  const open = inviting.map((d) => d.id).join('\n');
  useEffect(() => setAnswered((before) => before.filter((id) => open.split('\n').includes(id))), [open]);

  const own = accepted !== null && pairing?.deviceId === accepted ? pairing : null;
  const done = own?.status === 'paired';
  useEffect(() => {
    if (done) setAccepted(null);
  }, [done]);

  if (accepted !== null && !done) {
    const name = own?.name ?? devices?.find((d) => d.id === accepted)?.name ?? '';
    const close = () => {
      if (isPairing(own)) void cancelPairing();
      setAccepted(null);
    };
    return (
      <Dialog title={`Pairing with ${name}`} keepOpen onClose={close} actions={<DialogButton onClick={close}>{isPairing(own) || !own ? 'Cancel' : 'Close'}</DialogButton>}>
        {own && !isPairing(own) ? (
          <PairingFailure pairing={own} />
        ) : (
          <div>
            <PairingCode code={own?.code ?? null} />
          </div>
        )}
      </Dialog>
    );
  }

  // One started from the devices panel shows its code there.
  const next = isPairing(pairing) ? undefined : inviting.find((d) => !answered.includes(d.id));
  if (!next) return null;
  const answer = () => setAnswered((before) => [...before, next.id]);
  return (
    <Dialog
      role="alertdialog"
      keepOpen
      title={`${next.name} wants to connect`}
      description="Pair them if it’s your phone: each can then play on the other and control it."
      onClose={answer}
      actions={
        <>
          <DialogButton onClick={answer}>Not now</DialogButton>
          <DialogButton
            tone="primary"
            onClick={() => {
              answer();
              setAccepted(next.id);
              void pairWith(next.id);
            }}
          >
            Pair
          </DialogButton>
        </>
      }
    />
  );
}
