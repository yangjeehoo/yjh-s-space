// AED 점검 NFC URL 서명 — 서명된 태그에서 온 제출만 허용해 위조(임의 인터넷 POST)를 차단(서버 전용 비밀).
// 비밀은 AED_INSPECT_SECRET(env). 공개 저장소에 노출될 수 있는 기본값은 두지 않는다.
import { createHmac, timingSafeEqual } from "node:crypto";

const SECRET = process.env.AED_INSPECT_SECRET?.trim() ?? "";

export function isAedSigningConfigured(): boolean {
  return SECRET.length >= 32;
}

// aedId 에 대한 안정적 서명(태그 URL 의 ?sig= 값). 장비당 고정.
export function aedInspectSig(aedId: string): string {
  if (!isAedSigningConfigured()) {
    throw new Error("AED_INSPECT_SECRET must be set to sign AED inspection URLs.");
  }
  return createHmac("sha256", SECRET).update(aedId).digest("base64url");
}

// 제출된 sig 가 aedId 의 정당한 서명인지 timing-safe 비교.
export function verifyAedSig(aedId: string, sig: string): boolean {
  if (!isAedSigningConfigured()) return false;
  if (!sig) return false;
  const expected = Buffer.from(aedInspectSig(aedId));
  const got = Buffer.from(sig);
  return expected.length === got.length && timingSafeEqual(expected, got);
}
