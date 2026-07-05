// 관리자 로그인 — id/password 검증 후 비밀번호와 무관한 세션 토큰 반환 (sessionStorage 저장용)
import { NextResponse } from "next/server";

import {
  consumeAppleCallbackCode,
  createAppleAuthorizationUrl,
  createSession,
  createSessionFromAppleCallback,
  loginLockRemainingMs,
  recordLoginResult,
  verifyCredentials,
} from "../../../../lib/admin-auth";

function getOrigin(request: Request): string {
  const forwardedProto = request.headers.get("x-forwarded-proto");
  const forwardedHost = request.headers.get("x-forwarded-host");
  if (forwardedHost) return `${forwardedProto || "https"}://${forwardedHost}`;
  return new URL(request.url).origin;
}

function redirectWithAppleError(request: Request, error: string): Response {
  const url = new URL("/", request.url);
  url.searchParams.set("appleLogin", "error");
  url.searchParams.set("reason", error);
  return NextResponse.redirect(url, { status: 303 });
}

export async function GET(request: Request) {
  const url = new URL(request.url);
  if (url.searchParams.get("provider") !== "apple") {
    return NextResponse.json(
      { ok: false, error: "unsupported provider" },
      { status: 400 },
    );
  }

  const callbackCode = url.searchParams.get("callbackCode");
  if (callbackCode) {
    const token = consumeAppleCallbackCode(callbackCode);
    if (!token) {
      return NextResponse.json(
        { ok: false, error: "Apple 로그인 코드가 만료되었습니다." },
        { status: 401 },
      );
    }
    return NextResponse.json({ ok: true, token });
  }

  try {
    return NextResponse.redirect(createAppleAuthorizationUrl(getOrigin(request)));
  } catch (err) {
    const message = err instanceof Error ? err.message : "apple_auth_error";
    return NextResponse.json({ ok: false, error: message }, { status: 503 });
  }
}

export async function POST(request: Request) {
  const url = new URL(request.url);
  if (url.searchParams.get("provider") === "apple") {
    let form: FormData;
    try {
      form = await request.formData();
    } catch {
      return redirectWithAppleError(request, "invalid_callback");
    }

    const error = form.get("error");
    if (typeof error === "string" && error) {
      return redirectWithAppleError(request, error);
    }

    const code = form.get("code");
    const state = form.get("state");
    if (typeof code !== "string" || typeof state !== "string") {
      return redirectWithAppleError(request, "missing_code_or_state");
    }

    try {
      const result = await createSessionFromAppleCallback({
        origin: getOrigin(request),
        code,
        state,
      });
      const redirectUrl = new URL(result.returnTo, request.url);
      redirectUrl.searchParams.set("appleLogin", "success");
      redirectUrl.searchParams.set("callbackCode", result.callbackCode);
      return NextResponse.redirect(redirectUrl, { status: 303 });
    } catch (err) {
      const message = err instanceof Error ? err.message : "apple_auth_error";
      return redirectWithAppleError(request, message);
    }
  }

  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return NextResponse.json(
      { ok: false, error: "invalid JSON" },
      { status: 400 },
    );
  }

  if (typeof body !== "object" || body === null) {
    return NextResponse.json(
      { ok: false, error: "id / password 필수" },
      { status: 400 },
    );
  }

  const { id, password } = body as { id?: unknown; password?: unknown };
  if (typeof id !== "string" || typeof password !== "string") {
    return NextResponse.json(
      { ok: false, error: "id / password 필수" },
      { status: 400 },
    );
  }

  // 잠금 키 = 요청 IP + id. id 단독으로 키잉하면 임의 id 로 다른 관리자를 잠그는
  // targeted lockout(DoS)이 가능 + Map 무한 증식. IP(프록시 헤더 첫 값) 로 범위를 한정.
  const ip =
    request.headers.get("x-forwarded-for")?.split(",")[0]?.trim() || "unknown";
  const lockKey = `${ip}:${id}`;

  // 무차별 대입 방어 — (ip,id) 별 연속 실패 임계 초과 시 일정 시간 잠금(429).
  const lockMs = loginLockRemainingMs(lockKey);
  if (lockMs > 0) {
    return NextResponse.json(
      {
        ok: false,
        error: `로그인 시도 초과 — ${Math.ceil(lockMs / 1000)}초 후 다시 시도하세요.`,
      },
      { status: 429 },
    );
  }

  const ok = verifyCredentials(id, password);
  recordLoginResult(lockKey, ok);
  if (!ok) {
    return NextResponse.json(
      { ok: false, error: "관리자 ID 또는 비밀번호가 일치하지 않습니다." },
      { status: 401 },
    );
  }

  // 비밀번호와 무관한 랜덤 세션 토큰(서버측 TTL) — sessionStorage 저장 후 Authorization 헤더로 재사용.
  const token = createSession();
  return NextResponse.json({ ok: true, token });
}
