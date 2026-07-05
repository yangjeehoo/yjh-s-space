// 주민등록번호 암호화 — 개인정보보호법 §24-2(주민번호 암호화 저장 의무) 대응.
// 일용직 신고에는 전체 주민번호가 필요하므로 평문 대신 AES-256-GCM 으로 암호화해 저장하고,
// 화면은 마스킹, 신고 시에만 인증된 관리자가 복호화 조회한다.
// 키 = env RRN_ENC_KEY(base64/hex 32바이트) 우선, 없으면 .runtime/rrn.key 자동 생성(로컬 전용).
// ★ 상용화 시 키는 KMS/HSM 으로 관리(현 .runtime 동거는 PoC 한정).
import crypto from "node:crypto";
import path from "node:path";
import fs from "node:fs";

let cachedKey: Buffer | null = null;

function loadKey(): Buffer {
  if (cachedKey) return cachedKey;
  const fromEnv = process.env.RRN_ENC_KEY;
  if (fromEnv) {
    const buf = /^[0-9a-fA-F]{64}$/.test(fromEnv)
      ? Buffer.from(fromEnv, "hex")
      : Buffer.from(fromEnv, "base64");
    if (buf.length !== 32) throw new Error("RRN_ENC_KEY 는 32바이트(hex 64자 또는 base64)여야 합니다.");
    cachedKey = buf;
    return buf;
  }
  // env 미설정 — 로컬 키 파일 사용/생성(.runtime, gitignore).
  const runtimeDir = path.resolve(process.cwd(), "..", "..", ".runtime");
  fs.mkdirSync(runtimeDir, { recursive: true });
  const keyPath = path.join(runtimeDir, "rrn.key");
  if (fs.existsSync(keyPath)) {
    cachedKey = Buffer.from(fs.readFileSync(keyPath, "utf8").trim(), "base64");
    if (cachedKey.length !== 32) throw new Error(".runtime/rrn.key 손상 — 삭제 후 재생성하세요.");
    return cachedKey;
  }
  const key = crypto.randomBytes(32);
  fs.writeFileSync(keyPath, key.toString("base64"), { mode: 0o600 });
  cachedKey = key;
  return key;
}

// 평문 주민번호(숫자 13자리) → "base64(iv|tag|ct)". 입력 정규화(숫자만).
export function encryptRrn(plain: string | null | undefined): string | null {
  if (!plain) return null;
  const digits = plain.replace(/[^0-9]/g, "");
  if (digits.length !== 13) return null; // 13자리 아니면 저장 안 함(부분 입력 방지)
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", loadKey(), iv);
  const ct = Buffer.concat([cipher.update(digits, "utf8"), cipher.final()]);
  const tag = cipher.getAuthTag();
  return Buffer.concat([iv, tag, ct]).toString("base64");
}

// "base64(iv|tag|ct)" → 평문 13자리. 실패 시 null.
export function decryptRrn(enc: string | null | undefined): string | null {
  if (!enc) return null;
  try {
    const raw = Buffer.from(enc, "base64");
    const iv = raw.subarray(0, 12);
    const tag = raw.subarray(12, 28);
    const ct = raw.subarray(28);
    const decipher = crypto.createDecipheriv("aes-256-gcm", loadKey(), iv);
    decipher.setAuthTag(tag);
    const plain = Buffer.concat([decipher.update(ct), decipher.final()]).toString("utf8");
    return plain;
  } catch {
    return null;
  }
}

// 표시용 포맷 — 전체 13자리를 "901010-1234567" 형태로.
export function formatRrn(digits: string | null): string | null {
  if (!digits || digits.length !== 13) return digits ?? null;
  return `${digits.slice(0, 6)}-${digits.slice(6)}`;
}
