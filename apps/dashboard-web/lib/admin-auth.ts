// 관리자 인증 — 로그인 시 발급한 불투명 세션 토큰(서버측 TTL) 또는 직접 자격(id:pw) 검증.
// Apple OAuth 는 같은 세션 토큰을 발급하되, Apple id_token 검증 + 허용 이메일 게이트를 통과해야 한다.
import {
  createHmac,
  createPrivateKey,
  createPublicKey,
  createSign,
  createVerify,
  randomBytes,
  timingSafeEqual,
} from "node:crypto";

const ADMIN_ID = process.env.ADMIN_ID ?? "admin";
// 소스에 동작하는 기본 비밀번호를 넣지 않는다(fail-closed). 미설정 시 관리자 인증은 항상 거부.
// 데모/운영자는 .env.local 에 ADMIN_PASSWORD 를 직접 설정한다.
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD ?? "";
const APPLE_AUTH_CLIENT_ID = process.env.APPLE_AUTH_CLIENT_ID ?? "";
const APPLE_AUTH_TEAM_ID = process.env.APPLE_AUTH_TEAM_ID ?? "";
const APPLE_AUTH_KEY_ID = process.env.APPLE_AUTH_KEY_ID ?? "";
const APPLE_AUTH_PRIVATE_KEY = process.env.APPLE_AUTH_PRIVATE_KEY ?? "";
const APPLE_AUTH_PRIVATE_KEY_BASE64 =
  process.env.APPLE_AUTH_PRIVATE_KEY_BASE64 ?? "";
const APPLE_AUTH_REDIRECT_URI = process.env.APPLE_AUTH_REDIRECT_URI ?? "";
const APPLE_AUTH_STATE_SECRET = process.env.APPLE_AUTH_STATE_SECRET ?? "";
const APPLE_AUTH_ALLOWED_EMAILS = process.env.APPLE_AUTH_ALLOWED_EMAILS ?? "";
const APPLE_AUTH_ALLOWED_EMAIL_DOMAINS =
  process.env.APPLE_AUTH_ALLOWED_EMAIL_DOMAINS ?? "";

let warnedMissingPassword = false;

function safeEqual(a: string, b: string): boolean {
  const bufA = Buffer.from(a);
  const bufB = Buffer.from(b);
  if (bufA.length !== bufB.length) return false;
  return timingSafeEqual(bufA, bufB);
}

let warnedWeakPassword = false;

// id + password 직접 검증 — /api/admin/login 에서 호출
export function verifyCredentials(id: string, password: string): boolean {
  if (!ADMIN_PASSWORD) {
    if (!warnedMissingPassword) {
      console.warn(
        "[admin-auth] ADMIN_PASSWORD 미설정 — 관리자 인증 비활성(fail-closed). .env.local 에 설정하세요.",
      );
      warnedMissingPassword = true;
    }
    return false;
  }
  // 약한 비번 경고(비차단) — 공개 터널 공유 시 강한 비번 권장. brute-force 자체는 rate limit 으로 차단.
  if (ADMIN_PASSWORD.length < 12 && !warnedWeakPassword) {
    console.warn(
      "[admin-auth] ADMIN_PASSWORD 가 12자 미만 — 공개 URL 공유 시 더 긴 비번 권장(로그인 시도 제한은 적용됨).",
    );
    warnedWeakPassword = true;
  }
  return safeEqual(id, ADMIN_ID) && safeEqual(password, ADMIN_PASSWORD);
}

// ── 로그인 시도 제한(무차별 대입 방어) ──────────────────────────────────────
// 잠금 키(요청 IP + id)별 연속 실패 횟수를 세고, 임계 초과 시 일정 시간 잠근다(in-memory, 프로세스 단위).
// 공개 cloudflared 터널 URL 노출 시 약한 비번 사전대입을 실효성 없게 만든다.
// 키를 'ip:id' 로 두면 한 공격자가 임의 id 로 다른 관리자를 잠그는 targeted lockout(DoS)을 막는다.
const MAX_FAILS = 5;
const LOCKOUT_MS = 5 * 60 * 1000; // 5분
const MAX_ATTEMPT_ENTRIES = 5000; // Map 무한 증식 방지 상한

type AttemptRecord = { fails: number; lockedUntil: number };
const globalForAttempts = globalThis as typeof globalThis & {
  __safetyMonitorLoginAttempts?: Map<string, AttemptRecord>;
};
const loginAttempts: Map<string, AttemptRecord> =
  globalForAttempts.__safetyMonitorLoginAttempts ??
  (globalForAttempts.__safetyMonitorLoginAttempts = new Map());

// 만료된(잠금 풀린·실패 0) 항목 정리 + 상한 초과 시 오래된 항목 제거.
function sweepLoginAttempts(): void {
  const now = Date.now();
  for (const [key, rec] of loginAttempts) {
    // 잠금이 풀렸고 누적 실패도 없는 항목은 더 보관할 이유가 없다.
    if (rec.lockedUntil <= now && rec.fails === 0) loginAttempts.delete(key);
  }
  // 그래도 상한을 넘으면 삽입 순서가 오래된 항목부터 제거(Map 은 삽입 순서 유지).
  while (loginAttempts.size > MAX_ATTEMPT_ENTRIES) {
    const oldest = loginAttempts.keys().next().value;
    if (oldest === undefined) break;
    loginAttempts.delete(oldest);
  }
}

// 남은 잠금 시간(ms). 0 이면 잠기지 않음. key = 'ip:id'(login route 에서 조합).
export function loginLockRemainingMs(key: string): number {
  const rec = loginAttempts.get(key);
  if (!rec) return 0;
  const remaining = rec.lockedUntil - Date.now();
  return remaining > 0 ? remaining : 0;
}

// 로그인 결과 기록 — 성공 시 카운터 리셋, 실패 누적이 임계 도달 시 잠금. key = 'ip:id'.
export function recordLoginResult(key: string, ok: boolean): void {
  if (ok) {
    loginAttempts.delete(key);
    return;
  }
  const rec = loginAttempts.get(key) ?? { fails: 0, lockedUntil: 0 };
  rec.fails += 1;
  if (rec.fails >= MAX_FAILS) {
    rec.lockedUntil = Date.now() + LOCKOUT_MS;
    rec.fails = 0; // 잠금 발동 후 카운터 리셋(잠금 해제 시 다시 MAX_FAILS 기회)
  }
  loginAttempts.set(key, rec);
  sweepLoginAttempts();
}

// ── 세션 토큰 ─────────────────────────────────────────────────────────────
// 로그인 성공 시 비밀번호와 무관한 랜덤 불투명 토큰을 발급해 서버측에 TTL 과 함께 보관한다.
// 클라이언트는 이 토큰만 저장/재전송하므로 sessionStorage 노출(XSS 등) 시에도 평문 비밀번호는 새지 않고,
// TTL 만료 또는 프로세스 재시작으로 자동 폐기된다.
const SESSION_TTL_MS = 8 * 60 * 60 * 1000; // 8시간

const MAX_SESSION_ENTRIES = 10000; // 24/7 누수 방지 상한

type SessionStore = Map<string, number>; // token → expiresAt(ms)
const globalForSessions = globalThis as typeof globalThis & {
  __safetyMonitorAdminSessions?: SessionStore;
};
const sessions: SessionStore =
  globalForSessions.__safetyMonitorAdminSessions ??
  (globalForSessions.__safetyMonitorAdminSessions = new Map());

// 만료 토큰 일괄 정리 + 상한 초과 시 오래된 토큰 제거(lazy 삭제만으로는 24/7 누수).
function sweepSessions(): void {
  const now = Date.now();
  for (const [token, expiresAt] of sessions) {
    if (now > expiresAt) sessions.delete(token);
  }
  while (sessions.size > MAX_SESSION_ENTRIES) {
    const oldest = sessions.keys().next().value;
    if (oldest === undefined) break;
    sessions.delete(oldest);
  }
}

export function createSession(): string {
  sweepSessions();
  const token = randomBytes(32).toString("base64url");
  sessions.set(token, Date.now() + SESSION_TTL_MS);
  return token;
}

// ── Sign in with Apple ───────────────────────────────────────────────────
// OAuth state 는 서버 저장소/쿠키 없이 HMAC 서명된 짧은 수명 토큰으로 검증한다.
// Apple 의 form_post 콜백은 SameSite=Lax 쿠키가 빠질 수 있어서 쿠키 state 에 의존하지 않는다.
const APPLE_STATE_TTL_MS = 10 * 60 * 1000;
const APPLE_CALLBACK_TOKEN_TTL_MS = 2 * 60 * 1000;

type AppleStatePayload = {
  nonce: string;
  issuedAt: number;
  returnTo: string;
};

type AppleIdTokenPayload = {
  iss?: unknown;
  aud?: unknown;
  exp?: unknown;
  nonce?: unknown;
  email?: unknown;
  email_verified?: unknown;
};

type AppleJwk = {
  kid?: unknown;
  kty?: unknown;
  alg?: unknown;
  use?: unknown;
  n?: unknown;
  e?: unknown;
};

type AppleTokenResponse = {
  id_token?: unknown;
  error?: unknown;
  error_description?: unknown;
};

const globalForAppleCallbacks = globalThis as typeof globalThis & {
  __safetyMonitorAppleCallbackTokens?: Map<string, { token: string; expiresAt: number }>;
};
const appleCallbackTokens =
  globalForAppleCallbacks.__safetyMonitorAppleCallbackTokens ??
  (globalForAppleCallbacks.__safetyMonitorAppleCallbackTokens = new Map());

function base64url(input: Buffer | string): string {
  return Buffer.from(input)
    .toString("base64")
    .replace(/=/g, "")
    .replace(/\+/g, "-")
    .replace(/\//g, "_");
}

function fromBase64url(input: string): Buffer {
  const normalized = input.replace(/-/g, "+").replace(/_/g, "/");
  const padding = "=".repeat((4 - (normalized.length % 4)) % 4);
  return Buffer.from(normalized + padding, "base64");
}

function getAppleStateSecret(): string {
  if (APPLE_AUTH_STATE_SECRET) return APPLE_AUTH_STATE_SECRET;
  // ADMIN_PASSWORD 는 이미 서버 전용 비밀이며, 별도 state secret 미설정 시 fail-open 보다 낫다.
  return ADMIN_PASSWORD;
}

function getAppleRedirectUri(origin: string): string {
  return APPLE_AUTH_REDIRECT_URI || `${origin}/api/admin/login?provider=apple`;
}

function requireAppleConfig(origin: string): {
  clientId: string;
  teamId: string;
  keyId: string;
  privateKey: string;
  redirectUri: string;
  stateSecret: string;
} {
  const privateKey = getApplePrivateKey();
  const stateSecret = getAppleStateSecret();
  const missing = [
    ["APPLE_AUTH_CLIENT_ID", APPLE_AUTH_CLIENT_ID],
    ["APPLE_AUTH_TEAM_ID", APPLE_AUTH_TEAM_ID],
    ["APPLE_AUTH_KEY_ID", APPLE_AUTH_KEY_ID],
    ["APPLE_AUTH_PRIVATE_KEY or APPLE_AUTH_PRIVATE_KEY_BASE64", privateKey],
    ["APPLE_AUTH_STATE_SECRET or ADMIN_PASSWORD", stateSecret],
  ].filter(([, value]) => !value);

  if (missing.length > 0) {
    throw new Error(
      `apple_auth_not_configured:${missing.map(([key]) => key).join(",")}`,
    );
  }

  return {
    clientId: APPLE_AUTH_CLIENT_ID,
    teamId: APPLE_AUTH_TEAM_ID,
    keyId: APPLE_AUTH_KEY_ID,
    privateKey,
    redirectUri: getAppleRedirectUri(origin),
    stateSecret,
  };
}

function getApplePrivateKey(): string {
  if (APPLE_AUTH_PRIVATE_KEY_BASE64) {
    return Buffer.from(APPLE_AUTH_PRIVATE_KEY_BASE64, "base64").toString("utf8");
  }
  return APPLE_AUTH_PRIVATE_KEY.replace(/\\n/g, "\n");
}

function signAppleState(payload: AppleStatePayload, secret: string): string {
  const body = base64url(JSON.stringify(payload));
  const sig = base64url(createHmac("sha256", secret).update(body).digest());
  return `${body}.${sig}`;
}

function verifyAppleState(state: string, secret: string): AppleStatePayload {
  const [body, sig] = state.split(".");
  if (!body || !sig) throw new Error("invalid_state");
  const expected = base64url(createHmac("sha256", secret).update(body).digest());
  if (!safeEqual(sig, expected)) throw new Error("invalid_state_signature");

  const decoded = JSON.parse(fromBase64url(body).toString("utf8")) as unknown;
  if (typeof decoded !== "object" || decoded === null) {
    throw new Error("invalid_state_payload");
  }
  const payload = decoded as Partial<AppleStatePayload>;
  if (
    typeof payload.nonce !== "string" ||
    typeof payload.issuedAt !== "number" ||
    typeof payload.returnTo !== "string"
  ) {
    throw new Error("invalid_state_payload");
  }
  if (Date.now() - payload.issuedAt > APPLE_STATE_TTL_MS) {
    throw new Error("expired_state");
  }
  return {
    nonce: payload.nonce,
    issuedAt: payload.issuedAt,
    returnTo: payload.returnTo.startsWith("/") ? payload.returnTo : "/",
  };
}

export function createAppleAuthorizationUrl(origin: string): string {
  const config = requireAppleConfig(origin);
  const nonce = randomBytes(16).toString("base64url");
  const state = signAppleState(
    { nonce, issuedAt: Date.now(), returnTo: "/" },
    config.stateSecret,
  );
  const params = new URLSearchParams({
    response_type: "code",
    response_mode: "form_post",
    client_id: config.clientId,
    redirect_uri: config.redirectUri,
    scope: "name email",
    state,
    nonce,
  });
  return `https://appleid.apple.com/auth/authorize?${params.toString()}`;
}

function createAppleClientSecret(config: {
  clientId: string;
  teamId: string;
  keyId: string;
  privateKey: string;
}): string {
  const now = Math.floor(Date.now() / 1000);
  const header = base64url(JSON.stringify({ alg: "ES256", kid: config.keyId }));
  const payload = base64url(
    JSON.stringify({
      iss: config.teamId,
      iat: now,
      exp: now + 60 * 60,
      aud: "https://appleid.apple.com",
      sub: config.clientId,
    }),
  );
  const privateKey = createPrivateKey(config.privateKey);
  const signature = createSign("sha256")
    .update(`${header}.${payload}`)
    .end()
    .sign({ key: privateKey, dsaEncoding: "ieee-p1363" });
  return `${header}.${payload}.${base64url(signature)}`;
}

async function exchangeAppleCode(config: {
  clientId: string;
  teamId: string;
  keyId: string;
  privateKey: string;
  redirectUri: string;
}, code: string): Promise<string> {
  const body = new URLSearchParams({
    grant_type: "authorization_code",
    code,
    redirect_uri: config.redirectUri,
    client_id: config.clientId,
    client_secret: createAppleClientSecret(config),
  });
  const res = await fetch("https://appleid.apple.com/auth/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body,
  });
  const json = (await res.json()) as AppleTokenResponse;
  if (!res.ok || typeof json.id_token !== "string") {
    const detail =
      typeof json.error_description === "string"
        ? json.error_description
        : typeof json.error === "string"
          ? json.error
          : `HTTP ${res.status}`;
    throw new Error(`apple_token_exchange_failed:${detail}`);
  }
  return json.id_token;
}

async function fetchAppleSigningKey(kid: string): Promise<AppleJwk> {
  const res = await fetch("https://appleid.apple.com/auth/keys", {
    headers: { accept: "application/json" },
  });
  const json = (await res.json()) as { keys?: unknown };
  if (!Array.isArray(json.keys)) throw new Error("apple_jwks_invalid");
  const key = json.keys.find((item): item is AppleJwk => {
    if (typeof item !== "object" || item === null) return false;
    const candidate = item as AppleJwk;
    return candidate.kid === kid && candidate.kty === "RSA";
  });
  if (!key) throw new Error("apple_signing_key_not_found");
  return key;
}

async function verifyAppleIdToken(
  idToken: string,
  clientId: string,
): Promise<AppleIdTokenPayload> {
  const [encodedHeader, encodedPayload, encodedSignature] = idToken.split(".");
  if (!encodedHeader || !encodedPayload || !encodedSignature) {
    throw new Error("invalid_apple_id_token");
  }
  const header = JSON.parse(fromBase64url(encodedHeader).toString("utf8")) as {
    alg?: unknown;
    kid?: unknown;
  };
  if (header.alg !== "RS256" || typeof header.kid !== "string") {
    throw new Error("unsupported_apple_id_token_alg");
  }
  const jwk = await fetchAppleSigningKey(header.kid);
  const publicKey = createPublicKeyFromJwk(jwk);
  const verified = createVerify("RSA-SHA256")
    .update(`${encodedHeader}.${encodedPayload}`)
    .end()
    .verify(publicKey, fromBase64url(encodedSignature));
  if (!verified) throw new Error("invalid_apple_id_token_signature");

  const payload = JSON.parse(
    fromBase64url(encodedPayload).toString("utf8"),
  ) as AppleIdTokenPayload;
  if (payload.iss !== "https://appleid.apple.com") {
    throw new Error("invalid_apple_issuer");
  }
  if (payload.aud !== clientId) throw new Error("invalid_apple_audience");
  if (typeof payload.exp !== "number" || payload.exp * 1000 <= Date.now()) {
    throw new Error("expired_apple_id_token");
  }
  return payload;
}

function createPublicKeyFromJwk(jwk: AppleJwk): ReturnType<typeof createPublicKey> {
  if (typeof jwk.n !== "string" || typeof jwk.e !== "string") {
    throw new Error("invalid_apple_jwk");
  }
  const key = {
    kty: "RSA",
    n: jwk.n,
    e: jwk.e,
  } as const;
  return createPublicKey({ key, format: "jwk" });
}

function isAppleEmailAllowed(email: string): boolean {
  const allowedEmails = APPLE_AUTH_ALLOWED_EMAILS.split(",")
    .map((item) => item.trim().toLowerCase())
    .filter(Boolean);
  const allowedDomains = APPLE_AUTH_ALLOWED_EMAIL_DOMAINS.split(",")
    .map((item) => item.trim().toLowerCase().replace(/^@/, ""))
    .filter(Boolean);

  if (allowedEmails.length === 0 && allowedDomains.length === 0) {
    throw new Error("apple_allowed_email_not_configured");
  }

  const lowerEmail = email.toLowerCase();
  const domain = lowerEmail.split("@")[1] ?? "";
  return allowedEmails.includes(lowerEmail) || allowedDomains.includes(domain);
}

function sweepAppleCallbackTokens(): void {
  const now = Date.now();
  for (const [code, rec] of appleCallbackTokens) {
    if (now > rec.expiresAt) appleCallbackTokens.delete(code);
  }
}

function createAppleCallbackCode(token: string): string {
  sweepAppleCallbackTokens();
  const code = randomBytes(24).toString("base64url");
  appleCallbackTokens.set(code, {
    token,
    expiresAt: Date.now() + APPLE_CALLBACK_TOKEN_TTL_MS,
  });
  return code;
}

export function consumeAppleCallbackCode(code: string): string | null {
  sweepAppleCallbackTokens();
  const rec = appleCallbackTokens.get(code);
  if (!rec) return null;
  appleCallbackTokens.delete(code);
  return rec.token;
}

export async function createSessionFromAppleCallback({
  origin,
  code,
  state,
}: {
  origin: string;
  code: string;
  state: string;
}): Promise<{ callbackCode: string; returnTo: string; email: string }> {
  const config = requireAppleConfig(origin);
  const verifiedState = verifyAppleState(state, config.stateSecret);
  const idToken = await exchangeAppleCode(config, code);
  const payload = await verifyAppleIdToken(idToken, config.clientId);

  if (payload.nonce !== verifiedState.nonce) {
    throw new Error("invalid_apple_nonce");
  }
  if (payload.email_verified !== true && payload.email_verified !== "true") {
    throw new Error("apple_email_not_verified");
  }
  if (typeof payload.email !== "string" || !isAppleEmailAllowed(payload.email)) {
    throw new Error("apple_email_not_allowed");
  }

  const token = createSession();
  return {
    callbackCode: createAppleCallbackCode(token),
    returnTo: verifiedState.returnTo,
    email: payload.email,
  };
}

function validateSession(token: string): boolean {
  const expiresAt = sessions.get(token);
  if (expiresAt === undefined) return false;
  if (Date.now() > expiresAt) {
    sessions.delete(token);
    return false;
  }
  return true;
}

// Authorization 헤더 검증 — 보호된 API route 에서 호출. 스킴별로 받는 자격을 분리한다.
//  - Bearer <token> : 로그인 발급 불투명 세션 토큰만(비밀번호 미포함). base64(id:pw) 는 거부.
//  - Basic <value>  : 세션 토큰(AdminExportModal 이 Basic 으로 전송) 또는 base64(id:pw)(curl 등 직접 호출).
// (이전엔 Bearer 로도 base64(id:pw) 가 복호 통과돼 평문 자격을 Bearer 로 우회 전송 가능했음 → 차단.)
export function verifyBasicAuth(request: Request): boolean {
  const header = request.headers.get("authorization");
  if (!header) return false;
  const match = header.match(/^(basic|bearer)\s+(.+)$/i);
  if (!match) return false;
  const scheme = match[1]?.toLowerCase();
  const value = match[2]?.trim();
  if (!value) return false;

  // 세션 토큰은 두 스킴 모두 허용(기존 클라이언트 호환: 대시보드=Bearer, 관리자 모달=Basic).
  if (validateSession(value)) return true;

  // base64(id:pw) 직접 자격은 Basic 스킴에서만 허용 — Bearer 로의 자격 우회 전송을 막는다.
  if (scheme !== "basic") return false;
  try {
    const decoded = Buffer.from(value, "base64").toString("utf8");
    const sep = decoded.indexOf(":");
    if (sep < 0) return false;
    return verifyCredentials(decoded.slice(0, sep), decoded.slice(sep + 1));
  } catch {
    return false;
  }
}
