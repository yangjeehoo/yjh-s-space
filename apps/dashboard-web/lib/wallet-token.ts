export type WalletScanTokenPayload = {
  type?: string;
  version?: string;
  app?: string;
  role?: string;
  name?: string;
  employeeId?: string;
  phone?: string;
  department?: string;
  rank?: string;
  jobTitle?: string;
  workZone?: string;
  siteName?: string;
  hireDate?: string;
  expiryDate?: string;
  barcodeValue?: string;
  canteenPaymentId?: string;
  barcodePurpose?: string;
  qrPurpose?: string;
};

export function createWalletScanToken(payload: WalletScanTokenPayload) {
  const normalized: WalletScanTokenPayload = {
    ...payload,
    type: "vitalguard.id.verify",
    version: "1",
    app: payload.app || "VitAlGuard",
    barcodePurpose: payload.barcodePurpose || "site-terminal-cafeteria-payment",
    qrPurpose: payload.qrPurpose || "id-verification-attendance",
  };
  return base64UrlEncode(JSON.stringify(normalized));
}

export function parseWalletScanToken(token: string | undefined | null): WalletScanTokenPayload | null {
  if (!token) return null;
  try {
    const parsed = JSON.parse(base64UrlDecode(token)) as WalletScanTokenPayload;
    if (parsed.type !== "vitalguard.id.verify") return null;
    if (!safeText(parsed.employeeId)) return null;
    return parsed;
  } catch {
    return null;
  }
}

export function walletVerificationURL(payload: WalletScanTokenPayload, baseURL: string) {
  const url = new URL("/id/verify", normalizedBaseURL(baseURL));
  url.searchParams.set("token", createWalletScanToken(payload));
  url.searchParams.set("mode", "attendance");
  return url.toString();
}

export function normalizedBaseURL(value: string | undefined | null) {
  const raw = safeText(value) || "http://localhost:3000";
  return raw.replace(/\/+$/, "");
}

function base64UrlEncode(value: string) {
  return Buffer.from(value, "utf8")
    .toString("base64")
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
}

function base64UrlDecode(value: string) {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized.padEnd(Math.ceil(normalized.length / 4) * 4, "=");
  return Buffer.from(padded, "base64").toString("utf8");
}

function safeText(value: unknown) {
  return typeof value === "string" ? value.trim() : "";
}
