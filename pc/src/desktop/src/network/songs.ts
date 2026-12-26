/**
 * What a music library behind a server is made of, whatever the protocol: the names, the ids and
 * the covers of the iPhone's NetworkLibrary (RemoteSongMapping.swift, RemoteArtworkPick.swift), so
 * that a song is the same one on every device.
 */
export type NetworkKind = 'webdav' | 'smb';

/** One song of a listing, as the page gets it. */
export interface NetworkSong {
  /** `webdav:<address>` or `smb:<server>/<share>/<path>`. */
  id: string;
  title: string;
  artist: string | null;
  /** Its place in the album, when the name of the file begins with it. */
  number: number | null;
  /** The folder it is in. */
  album: string | null;
  /** The id of the picture beside it. */
  cover: string | null;
  ext: string;
}

/** A file met on the way: [id] as above, [name] readable, [folder] the id of the one it is in. */
export interface FoundFile {
  id: string;
  name: string;
  folder: string;
  /** What to call the folder, or null for the library's own. */
  folderName: string | null;
}

/** Past this many songs a listing stops, as on the phones. */
export const MAX_SONGS = 10_000;

const AUDIO = new Set(['mp3', 'm4a', 'flac', 'ogg', 'opus', 'aac', 'wav', 'wma', 'aif', 'aiff', 'webm']);
const IMAGES = new Set(['jpg', 'jpeg', 'png', 'webp']);
const COVER_NAMES = ['cover', 'folder', 'front', 'albumart', 'album', 'artwork'];

export const extensionOf = (name: string) => (name.includes('.') ? name.slice(name.lastIndexOf('.') + 1).toLowerCase() : '');
export const isAudioName = (name: string) => AUDIO.has(extensionOf(name));
export const isImageName = (name: string) => IMAGES.has(extensionOf(name));

/** Folders a server keeps for itself: thumbnails, bins, snapshots. */
export const isPrivateFolder = (name: string) => /^([.@#$].*|System Volume Information|lost\+found)$/i.test(name);

export function decoded(text: string): string {
  try {
    return decodeURIComponent(text);
  } catch {
    return text;
  }
}

const stemOf = (name: string) => (name.lastIndexOf('.') > 0 ? name.slice(0, name.lastIndexOf('.')) : name);

/**
 * "Artist - Title.ext" is a title and who sings it; anything else is a title. A number in front
 * ("03 - Title", "03. Artist - Title") is the song's place in the album, and nobody's name.
 */
export function namesFrom(fileName: string): { title: string; artist: string | null; number: number | null } {
  const stem = stemOf(fileName);
  const [, digits, rest] = /^(\d{1,3})(?:\.\s*|\s+-\s+)(\S.*)$/.exec(stem) ?? [];
  const named = rest ?? stem;
  const number = digits ? Number(digits) : null;
  const cut = named.indexOf(' - ');
  if (cut < 0) return { title: named, artist: null, number };
  return { title: named.slice(cut + 3).trim() || named, artist: named.slice(0, cut).trim() || null, number };
}

/** The picture that is a cover: one called so before any other, and then by name. */
export function pickCover(pictures: readonly FoundFile[]): FoundFile | null {
  const rank = (file: FoundFile) => {
    const at = COVER_NAMES.findIndex((name) => file.name.toLowerCase().startsWith(name));
    return at < 0 ? COVER_NAMES.length : at;
  };
  return [...pictures].sort((a, b) => rank(a) - rank(b) || a.name.localeCompare(b.name))[0] ?? null;
}

export function songsOf(audio: readonly FoundFile[], pictures: readonly FoundFile[]): NetworkSong[] {
  const beside = new Map<string, FoundFile[]>();
  for (const picture of pictures) beside.set(picture.folder, [...(beside.get(picture.folder) ?? []), picture]);
  const covers = new Map([...beside].map(([folder, files]) => [folder, pickCover(files)?.id ?? null]));
  return audio.map((file) => ({
    id: file.id,
    ...namesFrom(file.name),
    album: file.folderName,
    cover: covers.get(file.folder) ?? null,
    ext: extensionOf(file.name),
  }));
}

/** Walks folders from [root], a few at a time; [read] tells the folders and the files of one. */
export async function walk<Folder>(
  root: Folder,
  key: (folder: Folder) => string,
  read: (folder: Folder) => Promise<{ folders: Folder[]; files: FoundFile[] }>,
  { atOnce = 6, maxSongs = MAX_SONGS } = {},
): Promise<{ songs: NetworkSong[]; unread: number }> {
  const audio = new Map<string, FoundFile>();
  const pictures = new Map<string, FoundFile>();
  const seen = new Set([key(root)]);
  let unread = 0;
  const take = async (folder: Folder): Promise<Folder[]> => {
    const { folders, files } = await read(folder);
    for (const file of files) {
      if (isAudioName(file.name)) {
        if (audio.size < maxSongs) audio.set(file.id, file);
      } else if (isImageName(file.name)) pictures.set(file.id, file);
    }
    return folders.filter((next) => !seen.has(key(next)) && seen.add(key(next)));
  };
  // The library's own folder has to answer; one of the others may be closed to this user.
  const waiting = await take(root);
  while (waiting.length && audio.size < maxSongs) {
    const next = await Promise.all(
      waiting.splice(0, atOnce).map((folder) =>
        take(folder).catch(() => {
          unread += 1;
          return [];
        }),
      ),
    );
    waiting.push(...next.flat());
  }
  return { songs: songsOf([...audio.values()], [...pictures.values()]), unread };
}

/** Why a server couldn't be used, for the page to put in words. */
export type Reason = 'address' | 'signIn' | 'notFound' | 'certificate' | 'timeout' | 'unreachable' | 'port' | 'status';

export class NetworkMusicError extends Error {
  constructor(
    readonly reason: Reason,
    readonly status: number | null = null,
  ) {
    super(status ? `${reason} ${status}` : reason);
  }
}
