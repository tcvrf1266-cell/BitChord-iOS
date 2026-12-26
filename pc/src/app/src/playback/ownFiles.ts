/**
 * Songs that YouTube knows nothing about, told by their id: an add-on's (`src:`), a file of this
 * computer's (`disk:`), or one on the listener's own server, under the same ids as on the phones.
 */
export const isNetworkId = (videoId: string) => /^(webdav|smb):/.test(videoId);
export const isOffYouTube = (videoId: string) => /^(src|disk|webdav|smb):/.test(videoId);

/** Served by the desktop app (desktop/src/networkMusic.ts). */
export const networkSongUrl = (id: string) => `bitchord-net://song/${encodeURIComponent(id)}`;
export const networkCoverUrl = (id: string) => `bitchord-net://cover/${encodeURIComponent(id)}`;

export const networkName = (id: string) => (id.startsWith('smb:') ? 'SMB' : 'WebDAV');
