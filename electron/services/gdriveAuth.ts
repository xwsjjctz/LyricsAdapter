import crypto from 'crypto';
import http from 'http';
import type { AddressInfo } from 'net';
import { shell } from 'electron';
import { logger } from '../logger';
import { settingsStore } from './persistence/settingsStore';
import {
  GDRIVE_CONFIG_SETTING_KEY,
  GDRIVE_OAUTH_TOKENS_SETTING_KEY,
  type GDriveAuthErrorCode,
  type GDriveDisconnectOptions,
  type GDriveSaveConfigPayload,
  type GDriveStatus,
} from '../../src/shared/gdrive';

const GOOGLE_AUTH_ENDPOINT = 'https://accounts.google.com/o/oauth2/v2/auth';
const GOOGLE_TOKEN_ENDPOINT = 'https://oauth2.googleapis.com/token';
const GOOGLE_REVOKE_ENDPOINT = 'https://oauth2.googleapis.com/revoke';
const GOOGLE_USERINFO_ENDPOINT = 'https://www.googleapis.com/oauth2/v2/userinfo';

const DRIVE_OAUTH_SCOPE = 'https://www.googleapis.com/auth/drive.readonly openid email';
const AUTH_TIMEOUT_MS = 5 * 60_000;
const TOKEN_EXPIRY_SKEW_MS = 60_000;
const TOKEN_REQUEST_TIMEOUT_MS = 20_000;
const REVOKE_TIMEOUT_MS = 5_000;

const PERMANENT_REFRESH_ERRORS = new Set([
  'invalid_grant',
  'invalid_client',
  'unauthorized_client',
  'invalid_token',
]);

interface StoredGDriveConfig {
  clientId: string;
  clientSecret?: string | undefined;
  folderId?: string | undefined;
  folderName?: string | undefined;
}

interface StoredGDriveTokens {
  accessToken: string;
  refreshToken: string;
  expiresAt: number;
  scope: string;
  accountEmail?: string | undefined;
}

interface GoogleTokenResponse {
  access_token?: string;
  refresh_token?: string;
  expires_in?: number;
  scope?: string;
  token_type?: string;
  id_token?: string;
  error?: string;
  error_description?: string;
}

export class GDriveAuthError extends Error {
  constructor(
    public readonly code: GDriveAuthErrorCode,
    message: string,
  ) {
    super(message);
    this.name = 'GDriveAuthError';
  }
}

function base64UrlEncode(buffer: Buffer): string {
  return buffer
    .toString('base64')
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/g, '');
}

function createPkcePair(): { verifier: string; challenge: string } {
  const verifier = base64UrlEncode(crypto.randomBytes(48));
  const challenge = base64UrlEncode(crypto.createHash('sha256').update(verifier).digest());
  return { verifier, challenge };
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function renderCallbackPage(title: string, message: string, success: boolean): string {
  const accent = success ? '#16a34a' : '#dc2626';
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>${escapeHtml(title)} — LyricsAdapter</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center; background: #111318; color: #f3f4f6; }
    .card { max-width: 420px; padding: 28px 32px; border-radius: 14px; background: #1b1f27; border: 1px solid rgba(255,255,255,0.08); text-align: center; }
    h1 { margin: 0 0 10px; font-size: 18px; color: ${accent}; }
    p { margin: 0; font-size: 14px; line-height: 1.5; color: #cbd5e1; }
  </style>
</head>
<body>
  <main class="card">
    <h1>${escapeHtml(title)}</h1>
    <p>${escapeHtml(message)}</p>
  </main>
</body>
</html>`;
}

function extractEmailFromIdToken(idToken: string | undefined): string | undefined {
  if (!idToken) return undefined;
  const parts = idToken.split('.');
  if (parts.length < 2 || !parts[1]) return undefined;
  try {
    const padded = parts[1].replace(/-/g, '+').replace(/_/g, '/');
    const json = Buffer.from(padded, 'base64').toString('utf8');
    const payload = JSON.parse(json) as Record<string, unknown>;
    return typeof payload['email'] === 'string' && payload['email'].length > 0
      ? payload['email']
      : undefined;
  } catch {
    return undefined;
  }
}

async function fetchAccountEmail(accessToken: string): Promise<string | undefined> {
  try {
    const res = await fetch(GOOGLE_USERINFO_ENDPOINT, {
      method: 'GET',
      headers: { Authorization: `Bearer ${accessToken}` },
      signal: AbortSignal.timeout(10_000),
    });
    if (!res.ok) return undefined;
    const data = await res.json() as Record<string, unknown>;
    return typeof data['email'] === 'string' && data['email'].length > 0
      ? data['email']
      : undefined;
  } catch {
    return undefined;
  }
}

function sanitizeOAuthError(payload: GoogleTokenResponse | null, status: number): string {
  const code = typeof payload?.error === 'string' ? payload.error : `http_${status}`;
  const desc = typeof payload?.error_description === 'string'
    ? payload.error_description.slice(0, 200)
    : '';
  return desc ? `${code}: ${desc}` : code;
}

/**
 * Manages Google Drive BYO OAuth 2.0 credentials, PKCE loopback sign-in,
 * safeStorage-backed persistence, and single-flight access-token refresh.
 *
 * Security invariants:
 * - Stored in SQLite `settings` table encrypted by safeStorage via `settingsStore`.
 * - Never exposes `clientSecret`, `accessToken`, `refreshToken`, or auth codes
 *   to renderer code or application logs.
 */
export class GDriveAuthService {
  private refreshInFlight: Promise<string> | null = null;
  /** Aborts the refresh request whose result must be discarded. */
  private refreshAbort: AbortController | null = null;
  private activeAuthCancel: (() => void) | null = null;
  /**
   * Monotonic credential epoch. Bumped whenever the stored tokens no longer
   * match the configuration they were issued for (client id/secret change,
   * disconnect, a new sign-in); a refresh started under an older epoch must
   * never write its result back.
   */
  private authGeneration = 0;

  private readConfig(): StoredGDriveConfig | null {
    const raw = settingsStore.get(GDRIVE_CONFIG_SETTING_KEY);
    if (!raw) return null;
    try {
      const parsed = JSON.parse(raw) as Record<string, unknown>;
      if (!parsed || typeof parsed !== 'object') return null;
      const clientId = typeof parsed['clientId'] === 'string' ? parsed['clientId'].trim() : '';
      const clientSecret = typeof parsed['clientSecret'] === 'string' && parsed['clientSecret'].length > 0
        ? parsed['clientSecret']
        : undefined;
      const folderId = typeof parsed['folderId'] === 'string' && parsed['folderId'].length > 0
        ? parsed['folderId']
        : undefined;
      const folderName = typeof parsed['folderName'] === 'string' && parsed['folderName'].length > 0
        ? parsed['folderName']
        : undefined;
      return {
        clientId,
        ...(clientSecret !== undefined ? { clientSecret } : {}),
        ...(folderId !== undefined ? { folderId } : {}),
        ...(folderName !== undefined ? { folderName } : {}),
      };
    } catch {
      logger.warn('[GDriveAuth] Stored config could not be parsed; ignoring');
      return null;
    }
  }

  private writeConfig(config: StoredGDriveConfig): void {
    const persisted = settingsStore.set(GDRIVE_CONFIG_SETTING_KEY, JSON.stringify(config));
    if (!persisted) {
      logger.warn('[GDriveAuth] safeStorage unavailable; config kept in session memory only');
    }
  }

  private readTokens(): StoredGDriveTokens | null {
    const raw = settingsStore.get(GDRIVE_OAUTH_TOKENS_SETTING_KEY);
    if (!raw) return null;
    try {
      const parsed = JSON.parse(raw) as Record<string, unknown>;
      if (!parsed || typeof parsed !== 'object') return null;
      const accessToken = typeof parsed['accessToken'] === 'string' ? parsed['accessToken'] : '';
      const refreshToken = typeof parsed['refreshToken'] === 'string' ? parsed['refreshToken'] : '';
      const expiresAt = typeof parsed['expiresAt'] === 'number' && Number.isFinite(parsed['expiresAt'])
        ? parsed['expiresAt']
        : 0;
      const scope = typeof parsed['scope'] === 'string' ? parsed['scope'] : '';
      const accountEmail = typeof parsed['accountEmail'] === 'string' && parsed['accountEmail'].length > 0
        ? parsed['accountEmail']
        : undefined;
      if (!accessToken && !refreshToken) return null;
      return {
        accessToken,
        refreshToken,
        expiresAt,
        scope,
        ...(accountEmail !== undefined ? { accountEmail } : {}),
      };
    } catch {
      logger.warn('[GDriveAuth] Stored tokens could not be parsed; ignoring');
      return null;
    }
  }

  private writeTokens(tokens: StoredGDriveTokens): void {
    const persisted = settingsStore.set(GDRIVE_OAUTH_TOKENS_SETTING_KEY, JSON.stringify(tokens));
    if (!persisted) {
      logger.warn('[GDriveAuth] safeStorage unavailable; tokens kept in session memory only');
    }
  }

  private clearTokens(): void {
    settingsStore.delete(GDRIVE_OAUTH_TOKENS_SETTING_KEY);
  }

  /**
   * Starts a new credential epoch: aborts any in-flight refresh and makes every
   * older refresh promise discard its result instead of writing it back.
   */
  private beginAuthGeneration(): number {
    this.authGeneration += 1;
    this.abortInFlightRefresh();
    return this.authGeneration;
  }

  /** Aborts and forgets the in-flight refresh; its awaiters reject as cancelled. */
  private abortInFlightRefresh(): void {
    const controller = this.refreshAbort;
    this.refreshAbort = null;
    this.refreshInFlight = null;
    controller?.abort();
  }

  /** Throws when the credentials changed after `generation` was captured. */
  private assertAuthGeneration(generation: number): void {
    if (generation !== this.authGeneration) {
      throw new GDriveAuthError('AUTH_CANCELLED', 'Google Drive credentials changed during the operation');
    }
  }

  getStatus(): GDriveStatus {
    const config = this.readConfig();
    const tokens = this.readTokens();
    const hasUsableToken = Boolean(
      tokens && (tokens.refreshToken || (tokens.accessToken && tokens.expiresAt > Date.now())),
    );
    return {
      configured: Boolean(config?.clientId),
      hasClientSecret: Boolean(config?.clientSecret),
      authorized: Boolean(config?.clientId) && hasUsableToken,
      accountEmail: hasUsableToken ? (tokens?.accountEmail ?? null) : null,
      clientId: config?.clientId ?? '',
      folderId: config?.folderId ?? null,
      folderName: config?.folderName ?? null,
    };
  }

  getSelectedFolderId(): string | null {
    return this.readConfig()?.folderId ?? null;
  }

  saveConfig(patch: GDriveSaveConfigPayload): GDriveStatus {
    const existing = this.readConfig();
    const nextClientId = patch.clientId !== undefined
      ? patch.clientId.trim()
      : (existing?.clientId ?? '');

    let nextSecret = existing?.clientSecret;
    if (patch.clearClientSecret) {
      nextSecret = undefined;
    } else if (typeof patch.clientSecret === 'string' && patch.clientSecret.trim().length > 0) {
      nextSecret = patch.clientSecret.trim();
    }

    let nextFolderId = existing?.folderId;
    let nextFolderName = existing?.folderName;
    if (patch.folderId !== undefined) {
      nextFolderId = patch.folderId === null || patch.folderId.trim() === ''
        ? undefined
        : patch.folderId.trim();
    }
    if (patch.folderName !== undefined) {
      nextFolderName = patch.folderName === null || patch.folderName.trim() === ''
        ? undefined
        : patch.folderName.trim();
    }

    const clientChanged = Boolean(existing?.clientId && nextClientId && existing.clientId !== nextClientId);
    // A secret change invalidates the tokens just as a client-id change does.
    const credentialsChanged = (existing?.clientId ?? '') !== nextClientId
      || (existing?.clientSecret ?? '') !== (nextSecret ?? '');

    this.writeConfig({
      clientId: nextClientId,
      ...(nextSecret !== undefined ? { clientSecret: nextSecret } : {}),
      ...(nextFolderId !== undefined ? { folderId: nextFolderId } : {}),
      ...(nextFolderName !== undefined ? { folderName: nextFolderName } : {}),
    });

    // Tokens issued to a previous OAuth client cannot be refreshed by a different
    // clientId, and a token refresh that started before this save must not write
    // its result back over the new credentials.
    if (credentialsChanged) {
      this.beginAuthGeneration();
      this.clearTokens();
      if (clientChanged) {
        logger.info('[GDriveAuth] Client ID changed; cleared previous OAuth tokens');
      } else {
        logger.info('[GDriveAuth] OAuth credentials changed; cleared previous tokens');
      }
    }

    return this.getStatus();
  }

  cancelPendingAuth(): void {
    if (this.activeAuthCancel) {
      const cancel = this.activeAuthCancel;
      this.activeAuthCancel = null;
      cancel();
    }
  }

  /**
   * Starts an OAuth 2.0 PKCE (S256) authorization flow using an ephemeral
   * 127.0.0.1 loopback server and opens the system browser.
   */
  async authorize(): Promise<GDriveStatus> {
    const config = this.readConfig();
    if (!config?.clientId) {
      throw new GDriveAuthError('NOT_CONFIGURED', 'Please configure Google OAuth Client ID first');
    }

    // Cancel any stale pending sign-in flow before opening a new loopback server.
    this.cancelPendingAuth();
    // A new sign-in supersedes any token refresh still running for old tokens.
    const generation = this.beginAuthGeneration();

    const { verifier, challenge } = createPkcePair();
    const expectedState = crypto.randomBytes(24).toString('hex');

    const { code, redirectUri } = await this.runLoopbackFlow(config.clientId, challenge, expectedState);

    const tokenBody = new URLSearchParams({
      client_id: config.clientId,
      code,
      code_verifier: verifier,
      grant_type: 'authorization_code',
      redirect_uri: redirectUri,
    });
    if (config.clientSecret) {
      tokenBody.set('client_secret', config.clientSecret);
    }

    const response = await fetch(GOOGLE_TOKEN_ENDPOINT, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: tokenBody.toString(),
      signal: AbortSignal.timeout(TOKEN_REQUEST_TIMEOUT_MS),
    });

    let tokenJson: GoogleTokenResponse | null = null;
    try {
      tokenJson = await response.json() as GoogleTokenResponse;
    } catch {
      tokenJson = null;
    }

    if (!response.ok || !tokenJson?.access_token) {
      const reason = sanitizeOAuthError(tokenJson, response.status);
      logger.warn('[GDriveAuth] Token exchange failed:', reason);
      throw new GDriveAuthError('AUTH_FAILED', `Google OAuth token exchange failed (${reason})`);
    }

    const existingTokens = this.readTokens();
    const refreshToken = tokenJson.refresh_token || existingTokens?.refreshToken || '';
    const expiresInSec = typeof tokenJson.expires_in === 'number' && tokenJson.expires_in > 0
      ? tokenJson.expires_in
      : 3600;
    const expiresAt = Date.now() + expiresInSec * 1000;
    const scope = tokenJson.scope || DRIVE_OAUTH_SCOPE;

    const accountEmail =
      extractEmailFromIdToken(tokenJson.id_token)
      ?? await fetchAccountEmail(tokenJson.access_token)
      ?? existingTokens?.accountEmail;

    // Disconnect/saveConfig during the sign-in must keep their state: drop this
    // token set instead of reviving an account the user just replaced.
    this.assertAuthGeneration(generation);
    // Claim a fresh epoch for the new tokens, so any refresh that started while
    // the browser was open is stale from here on.
    this.beginAuthGeneration();

    this.writeTokens({
      accessToken: tokenJson.access_token,
      refreshToken,
      expiresAt,
      scope,
      ...(accountEmail ? { accountEmail } : {}),
    });

    logger.info('[GDriveAuth] Authorization succeeded');
    return this.getStatus();
  }

  private runLoopbackFlow(
    clientId: string,
    codeChallenge: string,
    expectedState: string,
  ): Promise<{ code: string; redirectUri: string }> {
    return new Promise((resolve, reject) => {
      let settled = false;
      let timeoutHandle: ReturnType<typeof setTimeout> | null = null;
      let redirectUri = '';

      const server = http.createServer((req, res) => {
        const requestUrl = new URL(req.url || '/', 'http://127.0.0.1');
        if (requestUrl.pathname !== '/callback') {
          res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
          res.end('Not Found');
          return;
        }

        const sendHtml = (statusCode: number, title: string, message: string, ok: boolean) => {
          res.writeHead(statusCode, {
            'Content-Type': 'text/html; charset=utf-8',
            'Cache-Control': 'no-store',
            'X-Content-Type-Options': 'nosniff',
          });
          res.end(renderCallbackPage(title, message, ok));
        };

        const errorParam = requestUrl.searchParams.get('error');
        const stateParam = requestUrl.searchParams.get('state');
        const codeParam = requestUrl.searchParams.get('code');

        // `state` is verified before either the success or the error path: an
        // unauthenticated local request must not be able to settle (or DoS) the
        // sign-in that is still waiting for the browser.
        if (!stateParam || stateParam !== expectedState) {
          logger.warn('[GDriveAuth] Ignored an OAuth callback with a missing or mismatched state');
          sendHtml(400, 'Invalid Authorization Response', 'State verification failed. You may close this browser tab and retry.', false);
          return;
        }

        if (errorParam) {
          const isCancelled = errorParam === 'access_denied';
          sendHtml(
            200,
            'Authorization Failed',
            isCancelled
              ? 'Google Drive sign-in was cancelled. You may close this browser tab.'
              : `Google Drive sign-in returned an error (${errorParam}). You may close this browser tab.`,
            false,
          );
          finishWithError(
            new GDriveAuthError(
              isCancelled ? 'AUTH_CANCELLED' : 'AUTH_FAILED',
              isCancelled ? 'Google Drive authorization was cancelled' : `Google Drive authorization failed (${errorParam})`,
            ),
          );
          return;
        }

        if (!codeParam) {
          sendHtml(400, 'Invalid Authorization Response', 'The callback carried no authorization code. You may close this browser tab and retry.', false);
          finishWithError(new GDriveAuthError('AUTH_FAILED', 'OAuth callback had no authorization code'));
          return;
        }

        sendHtml(200, 'Connected to Google Drive', 'Authorization completed. You may close this browser tab and return to LyricsAdapter.', true);
        finishWithSuccess({ code: codeParam, redirectUri });
      });

      const cleanup = () => {
        if (timeoutHandle) {
          clearTimeout(timeoutHandle);
          timeoutHandle = null;
        }
        if (this.activeAuthCancel === cancelFlow) {
          this.activeAuthCancel = null;
        }
        try {
          server.close();
        } catch {
          // ignore close errors
        }
      };

      const finishWithSuccess = (result: { code: string; redirectUri: string }) => {
        if (settled) return;
        settled = true;
        cleanup();
        resolve(result);
      };

      const finishWithError = (error: Error) => {
        if (settled) return;
        settled = true;
        cleanup();
        reject(error);
      };

      const cancelFlow = () => {
        finishWithError(new GDriveAuthError('AUTH_CANCELLED', 'Google Drive authorization was cancelled'));
      };
      this.activeAuthCancel = cancelFlow;

      server.on('error', (err) => {
        finishWithError(new GDriveAuthError('AUTH_FAILED', `Loopback server error: ${err.message}`));
      });

      server.listen(0, '127.0.0.1', () => {
        const address = server.address() as AddressInfo | null;
        if (!address || typeof address.port !== 'number') {
          finishWithError(new GDriveAuthError('AUTH_FAILED', 'Could not allocate loopback callback port'));
          return;
        }

        redirectUri = `http://127.0.0.1:${address.port}/callback`;
        const authUrl = new URL(GOOGLE_AUTH_ENDPOINT);
        authUrl.searchParams.set('client_id', clientId);
        authUrl.searchParams.set('redirect_uri', redirectUri);
        authUrl.searchParams.set('response_type', 'code');
        authUrl.searchParams.set('scope', DRIVE_OAUTH_SCOPE);
        authUrl.searchParams.set('code_challenge', codeChallenge);
        authUrl.searchParams.set('code_challenge_method', 'S256');
        authUrl.searchParams.set('state', expectedState);
        authUrl.searchParams.set('access_type', 'offline');
        authUrl.searchParams.set('prompt', 'consent');

        timeoutHandle = setTimeout(() => {
          finishWithError(new GDriveAuthError('AUTH_TIMEOUT', 'Google Drive authorization timed out'));
        }, AUTH_TIMEOUT_MS);

        shell.openExternal(authUrl.toString()).catch((err: unknown) => {
          const message = err instanceof Error ? err.message : String(err);
          finishWithError(new GDriveAuthError('AUTH_FAILED', `Failed to open browser: ${message}`));
        });
      });
    });
  }

  /**
   * Returns a valid access token. When expired or forced (after HTTP 401),
   * coordinates concurrent callers through a single-flight refresh lock.
   */
  async getValidAccessToken(options?: { forceRefresh?: boolean; failedToken?: string }): Promise<string> {
    const tokens = this.readTokens();
    if (!tokens) {
      throw new GDriveAuthError('NOT_AUTHORIZED', 'Google Drive is not authorized');
    }

    const forceRefresh = Boolean(options?.forceRefresh);
    // If another concurrent request already refreshed past the token that got 401,
    // reuse the fresh token immediately without issuing another refresh.
    if (
      forceRefresh
      && options?.failedToken
      && tokens.accessToken
      && tokens.accessToken !== options.failedToken
      && Date.now() < tokens.expiresAt - TOKEN_EXPIRY_SKEW_MS
    ) {
      return tokens.accessToken;
    }

    if (!forceRefresh && tokens.accessToken && Date.now() < tokens.expiresAt - TOKEN_EXPIRY_SKEW_MS) {
      return tokens.accessToken;
    }

    return this.refreshAccessTokenSingleFlight();
  }

  private refreshAccessTokenSingleFlight(): Promise<string> {
    if (this.refreshInFlight) {
      return this.refreshInFlight;
    }

    const generation = this.authGeneration;
    const run = this.executeTokenRefresh(generation).finally(() => {
      if (this.refreshInFlight === run) {
        this.refreshInFlight = null;
      }
    });
    this.refreshInFlight = run;
    return run;
  }

  /**
   * Refreshes the access token for one credential epoch.
   *
   * The epoch is captured by the caller; after the network round-trip nothing
   * is written unless it still matches, so a refresh that raced a disconnect or
   * a client-id change can never revive the old account.
   */
  private async executeTokenRefresh(generation: number): Promise<string> {
    this.assertAuthGeneration(generation);
    const config = this.readConfig();
    const tokens = this.readTokens();

    if (!config?.clientId) {
      throw new GDriveAuthError('NOT_CONFIGURED', 'Google OAuth Client ID is not configured');
    }
    if (!tokens?.refreshToken) {
      this.clearTokens();
      throw new GDriveAuthError('REAUTH_REQUIRED', 'Google Drive session expired; please sign in again');
    }

    const body = new URLSearchParams({
      client_id: config.clientId,
      grant_type: 'refresh_token',
      refresh_token: tokens.refreshToken,
    });
    if (config.clientSecret) {
      body.set('client_secret', config.clientSecret);
    }

    const controller = new AbortController();
    this.refreshAbort = controller;
    let response: Response | null = null;
    try {
      response = await fetch(GOOGLE_TOKEN_ENDPOINT, {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: body.toString(),
        signal: AbortSignal.any([controller.signal, AbortSignal.timeout(TOKEN_REQUEST_TIMEOUT_MS)]),
      });
    } catch (error) {
      if (generation !== this.authGeneration) {
        throw new GDriveAuthError('AUTH_CANCELLED', 'Google Drive credentials changed during token refresh');
      }
      const message = error instanceof Error ? error.message : String(error);
      throw new GDriveAuthError('AUTH_FAILED', `Google Drive token refresh failed (${message})`);
    } finally {
      if (this.refreshAbort === controller) this.refreshAbort = null;
    }
    if (!response) {
      throw new GDriveAuthError('AUTH_FAILED', 'Google Drive token refresh returned no response');
    }

    let tokenJson: GoogleTokenResponse | null = null;
    try {
      tokenJson = await response.json() as GoogleTokenResponse;
    } catch {
      tokenJson = null;
    }

    // From here on every branch mutates credentials, so a stale epoch must stop.
    this.assertAuthGeneration(generation);

    if (!response.ok || !tokenJson?.access_token) {
      const oauthError = typeof tokenJson?.error === 'string' ? tokenJson.error : '';
      const reason = sanitizeOAuthError(tokenJson, response.status);
      logger.warn('[GDriveAuth] Token refresh failed:', reason);

      if (PERMANENT_REFRESH_ERRORS.has(oauthError) || response.status === 400 || response.status === 401) {
        this.clearTokens();
        throw new GDriveAuthError(
          'REAUTH_REQUIRED',
          `Google Drive authorization expired (${oauthError || response.status}); please sign in again`,
        );
      }

      throw new GDriveAuthError('AUTH_FAILED', `Google Drive token refresh failed (${reason})`);
    }

    // Belt and braces: the epoch covers saveConfig/disconnect, but a direct
    // settings write must not let a token from another client land either.
    const currentConfig = this.readConfig();
    const currentTokens = this.readTokens();
    if (currentConfig?.clientId !== config.clientId
      || currentConfig?.clientSecret !== config.clientSecret
      || currentTokens?.refreshToken !== tokens.refreshToken) {
      throw new GDriveAuthError('AUTH_CANCELLED', 'Google Drive credentials changed during token refresh');
    }

    const expiresInSec = typeof tokenJson.expires_in === 'number' && tokenJson.expires_in > 0
      ? tokenJson.expires_in
      : 3600;

    const updated: StoredGDriveTokens = {
      accessToken: tokenJson.access_token,
      refreshToken: tokenJson.refresh_token || tokens.refreshToken,
      expiresAt: Date.now() + expiresInSec * 1000,
      scope: tokenJson.scope || tokens.scope || DRIVE_OAUTH_SCOPE,
      ...(tokens.accountEmail ? { accountEmail: tokens.accountEmail } : {}),
    };
    this.assertAuthGeneration(generation);
    this.writeTokens(updated);
    logger.debug('[GDriveAuth] Access token refreshed');
    return updated.accessToken;
  }

  /**
   * Revokes the stored token at Google (best-effort) and removes local tokens.
   * Keeps clientId/clientSecret by default unless `options.clearConfig` is true.
   */
  async disconnect(options?: GDriveDisconnectOptions): Promise<GDriveStatus> {
    this.cancelPendingAuth();
    // Bump first: a refresh already in flight must discard its result instead
    // of writing the token back after the account was disconnected.
    this.beginAuthGeneration();
    const tokens = this.readTokens();
    const tokenToRevoke = tokens?.refreshToken || tokens?.accessToken;

    if (tokenToRevoke) {
      try {
        await fetch(GOOGLE_REVOKE_ENDPOINT, {
          method: 'POST',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: new URLSearchParams({ token: tokenToRevoke }).toString(),
          signal: AbortSignal.timeout(REVOKE_TIMEOUT_MS),
        });
      } catch {
        logger.debug('[GDriveAuth] Token revoke request did not complete; proceeding with local cleanup');
      }
    }

    this.clearTokens();
    if (options?.clearConfig) {
      settingsStore.delete(GDRIVE_CONFIG_SETTING_KEY);
    }

    // A refresh may have started during the revoke round-trip with the tokens
    // read above; bump again so its result is discarded instead of resurrecting
    // the account that was just disconnected.
    this.beginAuthGeneration();

    logger.info('[GDriveAuth] Disconnected Google Drive account');
    return this.getStatus();
  }
}

export const gdriveAuth = new GDriveAuthService();
