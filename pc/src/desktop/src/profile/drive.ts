/**
 * The hidden folder Google Drive gives each app (`appDataFolder`), on the listener's own account.
 * Only this app's Google project can read it: the iPhone's and the television's folder is this one.
 *
 * The sign-in is Google's for other devices, as on the television: a short code to confirm on a
 * page of Google's, which this computer opens in the listener's own browser.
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
  /** The listener said no on Google's page. */
  | 'declined'
  /** The code ran out before anybody confirmed it. */
  | 'code-expired'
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

/** What to show while the listener confirms on Google's page. */
export interface Code {
  userCode: string;
  /** Google's page with the code already in it. */
  link: string;
  deviceCode: string;
  intervalMs: number;
  expiresAt: number;
}

interface Reply {
  status: number;
  bytes: Buffer;
}

type Json = Record<string, unknown>;

const SCOPE = 'https://www.googleapis.com/auth/drive.appdata';
const OAUTH = 'https://oauth2.googleapis.com';
const DRIVE = 'https://www.googleapis.com';
const TIMEOUT_MS = 60_000;
const MAX_WAIT_MS = 30_000;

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
    private readonly clientId: string,
    private readonly clientSecret: string,
    /** Kept sealed beside the listener's other keys. */
    private readonly token: { load: () => string | null; save: (token: string | null) => void },
    private readonly fetch: (url: string, init: RequestInit) => Promise<Response>,
    private readonly sleep: (ms: number) => Promise<void> = (ms) => new Promise((done) => setTimeout(done, ms)),
  ) {}

  get isSignedIn(): boolean {
    return !!this.token.load();
  }

  // ---- Sign-in ----------------------------------------------------------------

  async requestCode(): Promise<Code> {
    const reply = await this.form(`${OAUTH}/device/code`, { client_id: this.clientId, scope: SCOPE });
    if (reply.status !== 200) throw refusal(reply);
    const body = json(reply);
    const userCode = text(body.user_code);
    const deviceCode = text(body.device_code);
    if (!userCode || !deviceCode) throw new DriveError('refused', 'Google gave no code');
    const page = text(body.verification_url) ?? text(body.verification_uri) ?? 'https://www.google.com/device';
    return {
      userCode,
      deviceCode,
      link: `${page}?user_code=${encodeURIComponent(userCode)}`,
      intervalMs: (Number(body.interval) || 5) * 1_000,
      expiresAt: Date.now() + (Number(body.expires_in) || 1_800) * 1_000,
    };
  }

  /** Waits until [code] has been confirmed, and keeps the sign-in it gives. False when [cancelled] first. */
  async awaitApproval(code: Code, cancelled: () => boolean): Promise<boolean> {
    let wait = code.intervalMs;
    for (;;) {
      await this.sleep(wait);
      if (cancelled()) return false;
      if (Date.now() >= code.expiresAt) throw new DriveError('code-expired', 'The code ran out');
      let reply: Reply;
      try {
        reply = await this.form(`${OAUTH}/token`, {
          client_id: this.clientId,
          client_secret: this.clientSecret,
          device_code: code.deviceCode,
          grant_type: 'urn:ietf:params:oauth:grant-type:device_code',
        });
      } catch {
        // The network dropped while waiting: the code is still good.
        wait = Math.min(wait * 2, MAX_WAIT_MS);
        continue;
      }
      if (cancelled()) return false;
      if (reply.status === 200) {
        const body = json(reply);
        // Google's page can come back without the folder when it was left unticked.
        const scope = text(body.scope);
        if (scope && !scope.split(' ').includes(SCOPE)) throw new DriveError('declined', 'The folder was left unticked');
        const refresh = text(body.refresh_token);
        if (!refresh) throw new DriveError('refused', 'Google gave no lasting sign-in');
        this.token.save(refresh);
        this.keep(body);
        return true;
      }
      const reason = reasonOf(reply);
      if (reason === 'authorization_pending') wait = code.intervalMs;
      else if (reason === 'slow_down') wait += 5_000;
      else if (reason === 'access_denied') throw new DriveError('declined', 'The listener declined');
      else if (reason === 'expired_token' || reason === 'invalid_grant') throw new DriveError('code-expired', 'The code ran out');
      else if (reply.status < 500) throw refusal(reply);
    }
  }

  /** Forgets the sign-in here. Not revoked at Google: that would sign out every device of the profile. */
  signOut(): void {
    this.access = null;
    this.token.save(null);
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
    const refresh = this.token.load();
    if (!refresh) throw new DriveError('signed-out', 'No sign-in here');
    const reply = await this.form(`${OAUTH}/token`, {
      client_id: this.clientId,
      client_secret: this.clientSecret,
      refresh_token: refresh,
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
