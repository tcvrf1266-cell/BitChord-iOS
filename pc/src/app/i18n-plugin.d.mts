import type { Plugin } from 'vite';

export function italian(): Plugin;
export function wrapTexts(file: string, code: string, found?: (text: string, node: unknown, code: string) => void): string | null;
export function italianPage(html: string): string;
