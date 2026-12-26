// @vitest-environment happy-dom
import { act } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { Dialog } from './Dialog';

Object.assign(globalThis, { IS_REACT_ACT_ENVIRONMENT: true });
const root = createRoot(document.createElement('div'));
afterEach(() => act(() => root.render(null)));

describe('a click beside the card', () => {
  it.each([false, true])('closes it, unless it stays open: %s', (keepOpen) => {
    const onClose = vi.fn();
    act(() => root.render(<Dialog title="Title" actions={null} onClose={onClose} keepOpen={keepOpen} />));
    const scrim = document.querySelector('[role=dialog]')!.parentElement!;
    act(() => void scrim.dispatchEvent(new Event('pointerdown', { bubbles: true })));
    expect(onClose).toHaveBeenCalledTimes(keepOpen ? 0 : 1);
    act(() => void window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' })));
    expect(onClose).toHaveBeenCalledTimes(keepOpen ? 1 : 2);
  });
});
