import { Component, useEffect, type ReactNode } from 'react';
import { useLocation, useNavigate, useRouteError } from 'react-router';
import { LoadError } from '@/components/music/States';
import { trackLog } from '@/playback/trackLog';

/**
 * A fault in one part of the window ends that part, not the window: without these, React takes down
 * everything it drew, the player's controls included, while the song plays on.
 */
const tell = (where: string, error: unknown) =>
  trackLog.e(`${where} failed: ${error instanceof Error ? (error.stack ?? error.message) : String(error)}`);

/** In place of a page that failed. The sidebar and the player stay, and going elsewhere clears it. */
export function PageFailed() {
  const error = useRouteError();
  const here = useLocation();
  const navigate = useNavigate();
  useEffect(() => tell('the page', error), [error]);
  return <LoadError error={error} onRetry={() => void navigate(here, { replace: true })} />;
}

/** In place of the window itself, for a fault nothing nearer caught. */
export function WindowFailed() {
  const error = useRouteError();
  useEffect(() => tell('the window', error), [error]);
  return <LoadError error={error} onRetry={() => location.reload()} />;
}

/** Failing again this soon, it would fail for ever. */
const AGAIN_MS = 5000;

/** Something that opens over the window: a fault closes it, and it can be opened again. */
export class Contained extends Component<{ name: string; onFail: () => void; children: ReactNode }, { failed: boolean }> {
  override state = { failed: false };
  private failedAt = -Infinity;

  static getDerivedStateFromError() {
    return { failed: true };
  }

  override componentDidCatch(error: unknown) {
    tell(this.props.name, error);
    this.props.onFail();
    const before = this.failedAt;
    this.failedAt = performance.now();
    if (this.failedAt - before > AGAIN_MS) this.setState({ failed: false });
  }

  override render() {
    return this.state.failed ? null : this.props.children;
  }
}
