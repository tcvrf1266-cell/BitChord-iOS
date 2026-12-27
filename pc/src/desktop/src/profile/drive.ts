/**
 * The hidden folder Google Drive gives each app (`appDataFolder`), on the listener's own account.
 * Only this app's Google project can read it: the iPhone's and the television's folder is this one.
 *
 * The sign-in is the listener's iPhone's or iPad's, handed over through Connect once they said yes
 * there (sync.ts): the one Google has for devices without a browser can't open this folder
 * (`invalid_scope`). It is a public client's, so there is no secret to it.
 */
export interface Owner {
  id: string;
  email: string;
}

/** A file of the shared copy, as a listing names it. */
export interface RemoteFile {
  id: string;
  name: string;
  properties: Record<string, string>;
}

/** Where the shared copy is kept: Google Drive, or a map in tests. */
export interface Remote {
  owner(): Promise<Owner>;
  list(): Promise<RemoteFile[]>;
  download(id: string): Promise<Buffer>;
  upload(bytes: Buffer, name: string, properties: Record<string, string>, replacing: string | null): Promise<void>;
  delete(id: string): Promise<void>;
}

export type DriveProblem =
  /** No sign-in here, or Google no longer accepts it. */
  | 'signed-out'
  | 'storage-full'
  | 'offline'
  | 'refused';

export class DriveError extends Error {
  constructor(
    readonly problem: DriveProblem,
    message: string,
    readonly status = 0,
  ) {
    super(message);
  }
}

/** A sign-in to the shared copy, and the Google client it was made with. */
export interface Grant {
  client: string;
  token: string;
}

interface Reply {
  status: number;
  bytes: Buffer;
}

type Json = Record<string, unknown>;

const OAUTH = 'https://oauth2.googleapis.com';
const DRIVE = 'https://www.googleapis.com';
const TIMEOUT_MS = 60_000;

const text = (value: unknown) => (typeof value === 'string' && value ? value : null);

function json({ bytes }: Reply): Json {
  try {
    const value = JSON.parse(bytes.toString('utf8')) as unknown;
    if (value && typeof value === 'object') return value as Json;
  } catch {
    // Said below.
  }
  throw new DriveError('refused', 'Google’s answer can’t be read');
}

/** `error` of the sign-in, or the reason inside a Drive refusal. */
function reasonOf(reply: Reply): string {
  try {
    const body = json(reply);
    if (typeof body.error === 'string') return body.error;
    const errors = (body.error as { errors?: { reason?: unknown }[] } | undefined)?.errors;
    return text(errors?.[0]?.reason) ?? text(body.error_code) ?? '';
  } catch {
    return '';
  }
}

function refusal(reply: Reply): DriveError {
  const reason = reasonOf(reply);
  return new DriveError(reason === 'storageQuotaExceeded' ? 'storage-full' : 'refused', `HTTP ${reply.status}${reason && `, ${reason}`}`, reply.status);
}

export class Drive implements Remote {
  /** Good for about an hour, never written down. */
  private access: { token: string; until: number } | null = null;
  private refreshing: Promise<string> | null = null;

  constructor(
    /** Kept sealed beside the listener's other keys. */
    private readonly grant: { load: () => Grant | null; save: (grant: Grant | null) => void },
    private readonly fetch: (url: string, init: RequestInit) => Promise<Response>,
  ) {}

  get isSignedIn(): boolean {
    return !!this.grant.load();
  }

  // ---- Sign-in ----------------------------------------------------------------

  /** Whether this is the sign-in already kept here. */
  holds({ client, token }: Grant): boolean {
    const kept = this.grant.load();
    return kept?.token === token && kept.client === client;
  }

  signIn(grant: Grant): void {
    this.access = null;
    this.grant.save(grant);
  }

  /** Forgets the sign-in here. Not revoked at Google: that would sign out every device of the profile. */
  signOut(): void {
    this.access = null;
    this.grant.save(null);
  }

  private keep(body: Json): string {
    const token = text(body.access_token);
    if (!token) throw new DriveError('refused', 'Google gave no token');
    this.access = { token, until: Date.now() + ((Number(body.expires_in) || 3_600) - 60) * 1_000 };
    return token;
  }

  private accessToken(): Promise<string> {
    if (this.access && this.access.until > Date.now()) return Promise.resolve(this.access.token);
    this.refreshing ??= this.refresh().finally(() => (this.refreshing = null));
    return this.refreshing;
  }

  private async refresh(): Promise<string> {
    const grant = this.grant.load();
    if (!grant) throw new DriveError('signed-out', 'No sign-in here');
    const reply = await this.form(`${OAUTH}/token`, {
      client_id: grant.client,
      refresh_token: grant.token,
      grant_type: 'refresh_token',
    });
    if (reply.status === 200) return this.keep(json(reply));
    throw reasonOf(reply) === 'invalid_grant' ? new DriveError('signed-out', 'Google no longer accepts the sign-in') : refusal(reply);
  }

  // ---- Files --------------------------------------------------------------------

  async owner(): Promise<Owner> {
    const { user } = json(await this.call('GET', '/drive/v3/about', { fields: 'user(permissionId,emailAddress)' })) as { user?: Json };
    const email = text(user?.emailAddress) ?? '';
    const id = text(user?.permissionId) ?? email;
    if (!id) throw new DriveError('refused', 'Google Drive didn’t say whose it is');
    return { id, email };
  }

  async list(): Promise<RemoteFile[]> {
    const files: RemoteFile[] = [];
    let page: string | null = null;
    do {
      const body = json(
        await this.call('GET', '/drive/v3/files', {
          spaces: 'appDataFolder',
          pageSize: '1000',
          orderBy: 'createdTime',
          fields: 'nextPageToken,files(id,name,appProperties)',
          ...(page && { pageToken: page }),
        }),
      );
      for (const file of (body.files as Json[] | undefined) ?? []) {
        const id = text(file.id);
        if (id) files.push({ id, name: text(file.name) ?? '', properties: (file.appProperties as Record<string, string> | undefined) ?? {} });
      }
      page = text(body.nextPageToken);
    } while (page);
    return files;
  }

  async download(id: string): Promise<Buffer> {
    return (await this.call('GET', `/drive/v3/files/${encodeURIComponent(id)}`, { alt: 'media' })).bytes;
  }

  async upload(bytes: Buffer, name: string, properties: Record<string, string>, replacing: string | null): Promise<void> {
    const metadata = JSON.stringify({ name, appProperties: properties, ...(!replacing && { parents: ['appDataFolder'] }) });
    const boundary = `bitchord-${crypto.randomUUID()}`;
    const body = Buffer.concat([
      Buffer.from(
        `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${metadata}\r\n--${boundary}\r\nContent-Type: application/octet-stream\r\n\r\n`,
      ),
      bytes,
      Buffer.from(`\r\n--${boundary}--\r\n`),
    ]);
    await this.call(
      replacing ? 'PATCH' : 'POST',
      `/upload/drive/v3/files${replacing ? `/${encodeURIComponent(replacing)}` : ''}`,
      { uploadType: 'multipart', fields: 'id' },
      { body: new Uint8Array(body), type: `multipart/related; boundary=${boundary}` },
    );
  }

  async delete(id: string): Promise<void> {
    try {
      await this.call('DELETE', `/drive/v3/files/${encodeURIComponent(id)}`, {});
    } catch (error) {
      // Another device got there first.
      if (!(error instanceof DriveError && error.status === 404)) throw error;
    }
  }

  // ---- Plumbing -------------------------------------------------------------------

  private async call(
    method: string,
    path: string,
    query: Record<string, string>,
    content?: { body: Uint8Array<ArrayBuffer>; type: string },
  ): Promise<Reply> {
    for (let retried = false; ; retried = true) {
      const reply = await this.send(`${DRIVE}${path}?${new URLSearchParams(query)}`, {
        method,
        headers: { Authorization: `Bearer ${await this.accessToken()}`, ...(content && { 'Content-Type': content.type }) },
        ...(content && { body: content.body }),
      });
      if (reply.status >= 200 && reply.status < 300) return reply;
      // The hour ran out early: once more with a fresh token.
      if (reply.status !== 401 || retried) throw refusal(reply);
      this.access = null;
    }
  }

  private form(url: string, fields: Record<string, string>): Promise<Reply> {
    return this.send(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams(fields).toString(),
    });
  }

  private async send(url: string, init: RequestInit): Promise<Reply> {
    try {
      const response = await this.fetch(url, { ...init, credentials: 'omit', signal: AbortSignal.timeout(TIMEOUT_MS) });
      return { status: response.status, bytes: Buffer.from(await response.arrayBuffer()) };
    } catch (error) {
      throw new DriveError('offline', error instanceof Error ? error.message : String(error));
    }
  }
}
