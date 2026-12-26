import type { ReplayPeriod } from '@/desktop';

/** How the Replay page, its story cards and the shared picture say their figures. */

export const grouped = (value: number) => Math.floor(value).toLocaleString();

/** Minutes, then hours, then minutes again: past a day they are read as an amount. */
export function time(ms: number): string {
  const minutes = Math.floor(ms / 60_000);
  if (minutes < 60) return `${minutes} min`;
  if (minutes < 1_440) return `${Math.floor(minutes / 60)} hr ${minutes % 60} min`;
  return `${grouped(minutes)} min`;
}

export const plays = (count: number) => (count === 1 ? '1 play' : `${count} plays`);
export const songCount = (count: number) => (count === 1 ? '1 song' : `${grouped(count)} songs`);
export const artistCount = (count: number) => (count === 1 ? '1 artist' : `${grouped(count)} artists`);

export const hour = (at: number) => new Date(2026, 0, 1, at).toLocaleTimeString(undefined, { hour: 'numeric' });
/** The same hour standing by itself: "21:00", not "21". */
export const clock = (at: number) => new Date(2026, 0, 1, at).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });

const dated = (iso: string) => new Date(`${iso}T12:00:00`);
export const day = (iso: string) => dated(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'long' });
export const monthName = (month: string) => dated(`${month}-01`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });

export function periodName(period: ReplayPeriod): string {
  const now = new Date();
  if (period === 'week') return 'This week';
  if (period === 'month') return now.toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
  return period === 'year' ? String(now.getFullYear()) : 'All time';
}
