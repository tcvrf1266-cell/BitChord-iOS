// @vitest-environment happy-dom
import { beforeEach, describe, expect, it } from 'vitest';
import { arranged, layoutFrom, shown, TAB, useLayout } from './layout';

beforeEach(() => {
  localStorage.clear();
  useLayout.setState({ text: '', ...layoutFrom('') });
});

describe('the layout shared with the phones', () => {
  it('is the usual one until somebody changes it, and then has all the iPhone needs to read it', () => {
    expect(useLayout.getState().text).toBe('');
    useLayout.getState().show('tabs', TAB.radio, false);
    const written = JSON.parse(useLayout.getState().text) as Record<string, unknown>;
    expect(Object.keys(written).sort()).toEqual(['explore', 'home', 'library', 'tabs']);
    expect(written.tabs).toEqual([0, 1, 4, 2, 3].map((id) => ({ id, visible: id !== 4 })));
    expect(written.library).toEqual(['replay', 'onDevice', 'account'].map((id) => ({ id, visible: true })));
  });

  it('puts back what an older one lacks, and drops what is no item', () => {
    const { home, explore } = layoutFrom('{"home":[{"id":"feed","visible":true},{"id":"moods","visible":false},{"id":"moods","visible":true},7],"explore":"no"}');
    expect(home.map((item) => item.id)).toEqual(['replay', 'pinned', 'recents', 'topPicks', 'feed', 'moods']);
    expect(shown(home, 'moods')).toBe(false);
    expect(explore).toEqual([]);
    expect(layoutFrom('null').tabs).toHaveLength(5);
  });

  it('moves a block, and keeps the endless feed last', () => {
    const { move } = useLayout.getState();
    move('home', 'moods', 'recents');
    move('home', 'topPicks', null);
    expect(useLayout.getState().home.map((item) => item.id)).toEqual(['replay', 'pinned', 'moods', 'recents', 'topPicks', 'feed']);
    move('home', 'gone', 'feed');
    expect(useLayout.getState().home).toHaveLength(6);
  });

  it("lists Explore's sections without calling that a change", () => {
    const { noteExplore, show } = useLayout.getState();
    noteExplore(['Moods', 'Genres']);
    expect(useLayout.getState().text).toBe('');
    show('explore', 'Moods', false);
    expect(arranged(['New', 'Moods', 'Genres'], (title) => title, useLayout.getState().explore)).toEqual(['Genres', 'New']);
  });
});
