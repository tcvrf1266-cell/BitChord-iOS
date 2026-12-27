import type { ConnectAddon } from '@bitchord/shared/connect';
import { addonName, addonsEditor, duplicateOf, ensureAddonsLoaded, identifyAddon, useAddons, type AddonConfig } from '@/addons/store';
import { trackLog } from '@/playback/trackLog';
import { useProfile } from '@/profile';
import { toast } from '@/state/toast';

/**
 * The addons this computer plays from because an iPhone of the listener's
 * shares them (SharedSources.kt): added by themselves, kept in the phone's
 * order, and gone again when no phone lists them any more. One the listener
 * added here by hand is never touched.
 */

/** Which phones give each addon, by its id here. */
type Owners = Record<string, string[]>;

const KEY = 'bitchord:shared-addons';
const RETRY_MS = [0, 5_000, 30_000];

function load(): Owners | null {
  try {
    return JSON.parse(localStorage.getItem(KEY) ?? 'null') as Owners | null;
  } catch {
    return null;
  }
}

const save = (owners: Owners) => localStorage.setItem(KEY, JSON.stringify(owners));

/** Who gives each addon, once [peer] gives exactly [given]: one nobody gives is left out. */
export function ownersAfter(before: Owners, peer: string, given: Set<string>): Owners {
  const after: Owners = {};
  for (const [id, peers] of Object.entries(before)) {
    const now = given.has(id) ? [...new Set([...peers, peer])] : peers.filter((p) => p !== peer);
    if (now.length) after[id] = now;
  }
  return after;
}

/**
 * Before this list was kept, a phone's addon came in with "Add" and nothing
 * said whose it was. The first time, one here that has a given addon's name
 * and that the phone doesn't list is taken for its older address.
 */
function firstOwners(peer: string, addons: ConnectAddon[]): Owners {
  const names = new Set(addons.map((a) => a.name.trim().toLowerCase()).filter(Boolean));
  const ours = useAddons.getState().sources.filter((s) => names.has(addonName(s).trim().toLowerCase()));
  return Object.fromEntries(ours.map((s) => [s.id, [peer]]));
}

/** False when an addon could not be read yet. */
async function apply(peer: string, addons: ConnectAddon[]): Promise<boolean> {
  await ensureAddonsLoaded();
  // The profile brings the phone's addons by itself, and would take one removed
  // here for a removal everywhere: from then on they are the profile's.
  if (useProfile.getState().view?.status === 'connected') {
    save({});
    return true;
  }
  const wanted = addons.filter((a) => (a.kind ?? 'addon') === 'addon' && a.url.trim());
  let owners = load() ?? (wanted.length ? firstOwners(peer, wanted) : null);
  // Nothing given, and nothing ever was: the listener hasn't said yes there.
  if (!owners) return true;
  let complete = true;
  const given = new Set<string>();
  const added: AddonConfig[] = [];
  for (const addon of wanted) {
    let here = duplicateOf(addon.url);
    if (!here) {
      try {
        const found = await identifyAddon(addon.url);
        here = duplicateOf(found.baseUrl);
        if (!here) {
          here = { ...found, pickedQuality: found.qualityOptions.some((o) => o.value === addon.quality) ? addon.quality! : null };
          // Its owner first: an addon without one would stay for good.
          owners = { ...owners, [here.id]: [peer] };
          save(owners);
          addonsEditor.add(here);
          added.push(here);
        }
      } catch (error) {
        trackLog.w(`Connect: ${addon.name} can't be read yet (${error instanceof Error ? error.message : String(error)})`);
        complete = false;
        continue;
      }
    }
    if (owners[here.id]) given.add(here.id);
  }
  // An address that can't be read now may be the new one of an addon still here: nothing goes until all are in.
  const after = complete ? ownersAfter(owners, peer, given) : owners;
  const { sources } = useAddons.getState();
  const kept = sources.filter((s) => !owners[s.id] || after[s.id]);
  const ordered = [...given].map((id) => kept.find((s) => s.id === id)).filter((s): s is AddonConfig => !!s);
  // The phone's order among the ones it gives, in the places they hold here.
  const next = kept.map((s) => (given.has(s.id) ? ordered.shift()! : s));
  if (next.length !== sources.length || next.some((s, i) => s !== sources[i])) addonsEditor.replaceAll(next);
  save(after);
  trackLog.i(`Connect: plays from ${given.size} shared sources, ${sources.length - kept.length} taken back`);
  if (added.length) toast(`Added ${[...new Set(added.map(addonName))].join(', ')}`);
  return complete;
}

const runs = new Map<string, symbol>();
let line: Promise<unknown> = Promise.resolve();

/** What [peer] gives from now, as it says; an empty list takes back what it gave. */
export async function receivedSources(peer: string, addons: ConnectAddon[]): Promise<void> {
  const run = Symbol(peer);
  runs.set(peer, run);
  // A server that is down is asked again; after that, the next connection does.
  for (const wait of RETRY_MS) {
    if (wait) await new Promise((r) => setTimeout(r, wait));
    // One list at a time, whichever phone it is from.
    const turn = line.then(() => runs.get(peer) !== run || apply(peer, addons));
    line = turn.catch(() => {});
    if (await turn.catch(() => false)) return;
  }
}
