import { ChevronDown, ChevronUp, GripVertical } from 'lucide-react';
import { useEffect, useState } from 'react';
import { PageHeader } from '@/components/PageHeader';
import { LiquidSwitch } from '@/components/LiquidSwitch';
import { useCategories } from '@/data/music/queries';
import { desktop } from '@/desktop';
import { shown, TAB, useLayout, type LayoutList } from '@/state/layout';
import { usePreferences } from '@/state/preferences';
import { settingsUi } from './settingsStyles';

interface Row {
  id: string | number;
  title: string;
  visible: boolean;
  /** Absent for what can't be put away. */
  onShow?: (visible: boolean) => void;
}

const arrow = 'grid size-6 place-items-center rounded-[7px] text-secondary hover:bg-quaternary hover:text-primary disabled:pointer-events-none disabled:opacity-25';

/** One list of the page: rows that are dragged, or moved with their arrows, and shown or put away. */
function Arrangement({ list, title, rows, last, footer }: { list: LayoutList; title: string; rows: Row[]; last?: Row; footer?: string }) {
  const { move } = useLayout.getState();
  const [dragged, setDragged] = useState<string | number | null>(null);
  const [over, setOver] = useState<string | number | null>(null);
  const drop = (target: string | number) => {
    if (dragged !== null && dragged !== target) {
      const from = rows.findIndex((row) => row.id === dragged);
      const to = rows.findIndex((row) => row.id === target);
      // Let go on a row further down, it goes after it.
      move(list, dragged, from < to ? (rows[to + 1]?.id ?? last?.id ?? null) : target);
    }
    setDragged(null);
    setOver(null);
  };
  return (
    <>
      <h2 className={settingsUi.sectionHeader}>{title}</h2>
      <section className={settingsUi.group}>
        {rows.map((row, at) => (
          <div
            key={row.id}
            className={`${settingsUi.row} gap-3 ${dragged === row.id ? 'opacity-40' : ''} ${over === row.id && dragged !== row.id ? 'bg-quaternary' : ''}`}
            draggable
            onDragStart={() => setDragged(row.id)}
            onDragEnd={() => setDragged(null)}
            onDragOver={(e) => {
              if (dragged === null) return;
              e.preventDefault();
              setOver(row.id);
            }}
            onDrop={() => drop(row.id)}
          >
            <GripVertical size={16} className="flex-none cursor-grab text-tertiary" aria-hidden="true" />
            <span className={`${settingsUi.rowText} ${row.visible ? '' : 'text-secondary'}`}>{row.title}</span>
            <span className="flex flex-none items-center">
              <button type="button" className={arrow} disabled={at === 0} aria-label={`Move ${row.title} up`} onClick={() => move(list, row.id, rows[at - 1]!.id)}>
                <ChevronUp size={16} />
              </button>
              <button
                type="button"
                className={arrow}
                disabled={at === rows.length - 1}
                aria-label={`Move ${row.title} down`}
                onClick={() => move(list, row.id, rows[at + 2]?.id ?? last?.id ?? null)}
              >
                <ChevronDown size={16} />
              </button>
            </span>
            {/* The same width without a switch, so the arrows stay in one column. */}
            <span className="grid w-[62px] flex-none place-items-center">
              {row.onShow && (
                <label aria-label={`Show ${row.title}`}>
                  <LiquidSwitch checked={row.visible} onChange={row.onShow} />
                </label>
              )}
            </span>
          </div>
        ))}
        {last && <div className={`${settingsUi.row} pl-11 text-secondary`}>{last.title}</div>}
      </section>
      {footer && <p className={settingsUi.footer}>{footer}</p>}
    </>
  );
}

const TAB_TITLES: Record<number, string> = { [TAB.home]: 'Home', [TAB.explore]: 'Explore', [TAB.radio]: 'Radio' };

/** Tabs and sections, as on the phones: the order and the presence of what the sidebar, Home and Explore are made of. */
export default function LayoutSettingsPage() {
  const { tabs, home, library, explore, show, reset, noteExplore } = useLayout();
  const { hideRecents, hideTopPicks, hideHomeMoods, hideNew, change } = usePreferences();
  // Only the sections YouTube Music still has: the list remembers the older ones, in other languages too.
  const { data: groups } = useCategories();
  useEffect(() => {
    if (groups) noteExplore(groups.map((group) => group.title));
  }, [groups, noteExplore]);
  const now = new Set(groups?.map((group) => group.title));

  const blocks: Record<string, Omit<Row, 'id'>> = {
    // The same choices as in Content Preference.
    pinned: { title: 'Pinned', visible: shown(home, 'pinned'), onShow: (on) => show('home', 'pinned', on) },
    recents: { title: 'Recently Played', visible: !hideRecents, onShow: (on) => change({ hideRecents: !on }) },
    topPicks: { title: 'Top Picks for You', visible: !hideTopPicks, onShow: (on) => change({ hideTopPicks: !on }) },
    moods: { title: 'Find Your Mood', visible: !hideHomeMoods, onShow: (on) => change({ hideHomeMoods: !on }) },
  };

  return (
    <div className={settingsUi.centered}>
      <PageHeader title="Tabs and sections" back fallback="/settings/appearance" />
      <div className={settingsUi.body}>
        <p className="mx-4 -mt-2 mb-1 type-callout text-secondary">
          Drag a row, or use its arrows, to move it; the switch hides it. It only changes what you see: nothing is deleted. With the profile on every
          device, the phones and the TV follow.
        </p>
        <Arrangement
          list="tabs"
          title="Sidebar"
          rows={tabs.flatMap(({ id, visible }) =>
            TAB_TITLES[id] ? [{ id, title: TAB_TITLES[id], ...(id === TAB.home ? { visible: true } : { visible, onShow: (on: boolean) => show('tabs', id, on) }) }] : [],
          )}
          footer="Search stays at the top. Home is always there too."
        />
        <section className={`${settingsUi.group} mt-3`}>
          {[
            { title: 'New', on: !hideNew, set: (on: boolean) => change({ hideNew: !on }) },
            { title: 'Downloads', on: shown(library, 'onDevice'), set: (on: boolean) => show('library', 'onDevice', on) },
            ...(desktop?.listening ? [{ title: 'Replay', on: shown(library, 'replay'), set: (on: boolean) => show('library', 'replay', on) }] : []),
          ].map(({ title, on, set }) => (
            <label key={title} className={settingsUi.controlRow}>
              <span className={settingsUi.rowText}>{title}</span>
              <LiquidSwitch checked={on} onChange={set} />
            </label>
          ))}
        </section>
        <Arrangement
          list="home"
          title="Home"
          rows={home.flatMap(({ id }) => (blocks[id] ? [{ id, ...blocks[id] }] : []))}
          last={{ id: 'feed', title: 'Recommendations', visible: true }}
          footer="Recommendations are YouTube Music’s endless shelves, so they always come last."
        />
        {now.size > 1 && (
          <Arrangement
            list="explore"
            title="Explore"
            rows={explore.flatMap(({ id, visible }) => (now.has(id) ? [{ id, title: id, visible, onShow: (on: boolean) => show('explore', id, on) }] : []))}
          />
        )}
        <button
          type="button"
          className={`${settingsUi.secondaryButton} mx-4 mt-6`}
          onClick={() => {
            reset();
            change({ hideRecents: false, hideTopPicks: false, hideHomeMoods: false, hideNew: false });
          }}
        >
          Back to how it was
        </button>
      </div>
    </div>
  );
}
