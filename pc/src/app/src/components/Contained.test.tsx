// @vitest-environment happy-dom
import { act } from 'react';
import { createRoot, type Root } from 'react-dom/client';
import { createMemoryRouter, Outlet, RouterProvider } from 'react-router';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { Contained, PageFailed } from './Contained';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

let host: HTMLDivElement;
let root: Root;
let broken = true;
const Fragile = () => {
  if (broken) throw new Error('boom');
  return <p>fine</p>;
};

beforeEach(() => {
  broken = true;
  vi.spyOn(console, 'error').mockImplementation(() => {});
  host = document.createElement('div');
  document.body.append(host);
  root = createRoot(host);
});
afterEach(async () => {
  await act(async () => root.unmount());
  host.remove();
  vi.restoreAllMocks();
});

it('keeps the player when a page fails, and tries the page again', async () => {
  const router = createMemoryRouter([
    { element: <><Outlet /><footer>player</footer></>, children: [{ path: '/', element: <Fragile />, errorElement: <PageFailed /> }] },
  ]);
  await act(async () => root.render(<RouterProvider router={router} />));
  expect(host.textContent).toContain('boom');
  expect(host.querySelector('footer')?.textContent).toBe('player');
  broken = false;
  await act(async () => host.querySelector('button')!.click());
  expect(host.textContent).toBe('fineplayer');
});

it('closes what failed and lets it open again', async () => {
  const close = vi.fn(() => (broken = false));
  await act(async () => root.render(<Contained name="it" onFail={close}><Fragile /></Contained>));
  expect(close).toHaveBeenCalledTimes(1);
  expect(host.textContent).toBe('fine');
});

it('stays closed when it fails again at once', async () => {
  const close = vi.fn();
  await act(async () => root.render(<Contained name="it" onFail={close}><Fragile /></Contained>));
  expect(close).toHaveBeenCalledTimes(2);
  expect(host.textContent).toBe('');
});
