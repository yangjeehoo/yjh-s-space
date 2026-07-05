import { createHash } from "node:crypto";
import { spawn } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { NextRequest } from "next/server";

import { walletVerificationURL } from "../../../../lib/wallet-token";
import { latestByWorker, workerProfiles } from "../../mock/store";

export type WalletIdentityPayload = {
  name?: string;
  employeeId?: string;
  phone?: string;
  department?: string;
  rank?: string;
  jobTitle?: string;
  workZone?: string;
  role?: string;
  siteName?: string;
  hireDate?: string;
  expiryDate?: string;
  barcodeValue?: string;
  canteenPaymentId?: string;
  barcodePurpose?: string;
  qrPurpose?: string;
  verificationToken?: string;
  qrVerificationURL?: string;
};

type ZipEntry = {
  name: string;
  data: Buffer;
  crc: number;
};

const passEnv = {
  passTypeIdentifier: process.env.VITALGUARD_PASS_TYPE_IDENTIFIER ?? "",
  teamIdentifier: process.env.VITALGUARD_TEAM_IDENTIFIER ?? "",
  organizationName: process.env.VITALGUARD_PASS_ORGANIZATION ?? "VitAlGuard",
  signerCertBase64: process.env.VITALGUARD_PASS_CERT_PEM_BASE64 ?? "",
  signerKeyBase64: process.env.VITALGUARD_PASS_KEY_PEM_BASE64 ?? "",
  signerKeyPassword: process.env.VITALGUARD_PASS_KEY_PASSWORD ?? "",
  wwdrCertBase64: process.env.VITALGUARD_WWDR_CERT_PEM_BASE64 ?? "",
  defaultSiteName: process.env.VITALGUARD_PASS_DEFAULT_SITE ?? "VitAlGuard 현장",
  publicBaseURL: process.env.VITALGUARD_PUBLIC_BASE_URL ?? process.env.NEXT_PUBLIC_BASE_URL ?? "",
};

export async function parseWalletPayload(request: NextRequest): Promise<WalletIdentityPayload | null> {
  try {
    return (await request.json()) as WalletIdentityPayload;
  } catch {
    return null;
  }
}

export function walletPayloadForWorkerId(workerId: string): WalletIdentityPayload | null {
  const id = safeText(decodeURIComponent(workerId));
  if (!id) return null;

  const latest = latestByWorker().find(
    (sample) => sample.workerId === id || safeText(sample.employeeId) === id,
  );
  const profileTitle = latest ? workerProfiles()[latest.workerId] : undefined;

  return {
    name: safeText(latest?.workerName) || safeText(latest?.employeeId) || id,
    employeeId: safeText(latest?.employeeId) || id,
    phone: safeText(latest?.guardianPhone),
    department: "",
    rank: "",
    jobTitle: safeText(profileTitle),
    workZone: "",
    role: "worker",
    siteName: passEnv.defaultSiteName,
    hireDate: "",
    expiryDate: nextYearDateString(),
    barcodeValue: safeText(latest?.employeeId) || id,
    canteenPaymentId: safeText(latest?.employeeId) || id,
    barcodePurpose: "site-terminal-cafeteria-payment",
    qrPurpose: "id-verification-attendance",
  };
}

export async function generateWalletPassResponse(payload: WalletIdentityPayload, baseURL?: string) {
  const missing = requiredEnvironmentKeys().filter((item) => item.missing);
  if (missing.length > 0) {
    return jsonError(
      "wallet_pass_signing_not_configured",
      `Wallet pass signing is not configured. Missing: ${missing.map((item) => item.key).join(", ")}`,
      503,
    );
  }

  const tempDir = await mkdtemp(path.join(tmpdir(), "vitalguard-pass-"));
  try {
    const files = await passFiles(payload, baseURL);
    const manifest = manifestFor(files);
    const manifestData = Buffer.from(JSON.stringify(manifest, null, 2));
    const signature = await signManifest(tempDir, manifestData);
    const archive = makeZip([
      ...files,
      { name: "manifest.json", data: manifestData },
      { name: "signature", data: signature },
    ]);

    return new Response(new Uint8Array(archive), {
      headers: {
        "Content-Type": "application/vnd.apple.pkpass",
        "Content-Disposition": `attachment; filename="VitAlGuard-${safeId(payload.employeeId) || "ID"}.pkpass"`,
        "Cache-Control": "no-store",
      },
    });
  } catch (error) {
    return jsonError(
      "wallet_pass_generation_failed",
      error instanceof Error ? error.message : "Wallet pass generation failed.",
      500,
    );
  } finally {
    await rm(tempDir, { recursive: true, force: true });
  }
}

async function passFiles(
  payload: WalletIdentityPayload,
  baseURL?: string,
): Promise<Array<{ name: string; data: Buffer }>> {
  const encoded = encodedIdentity(payload);
  const employeeId = safeText(payload.employeeId) || encoded;
  const role = displayRole(payload.role);
  const siteName = safeText(payload.siteName) || safeText(payload.workZone) || "--";
  const hireDate = safeText(payload.hireDate) || "--";
  const expiryDate = safeText(payload.expiryDate) || "--";
  const barcodeValue = safeText(payload.barcodeValue) || employeeId;
  const qrVerificationURL = safeText(payload.qrVerificationURL) || walletVerificationURL({
    ...payload,
    employeeId,
    barcodeValue,
    canteenPaymentId: safeText(payload.canteenPaymentId) || barcodeValue,
  }, baseURL || passEnv.publicBaseURL);
  const sharedScanValue = qrVerificationURL;
  const pass = {
    formatVersion: 1,
    passTypeIdentifier: passEnv.passTypeIdentifier,
    serialNumber: `vitalguard-${safeId(employeeId)}-${Date.now()}`,
    teamIdentifier: passEnv.teamIdentifier,
    organizationName: passEnv.organizationName,
    description: "VitAlGuard Wallet ID Pass",
    logoText: "VitAlGuard",
    foregroundColor: "rgb(255, 255, 255)",
    backgroundColor: "rgb(245, 132, 18)",
    labelColor: "rgb(255, 244, 225)",
    sharingProhibited: true,
    expirationDate: isoDateOrUndefined(expiryDate),
    generic: {
      primaryFields: [
        { key: "name", label: "NAME", value: safeText(payload.name) || "VitAlGuard ID" },
      ],
      secondaryFields: [
        { key: "employeeId", label: "EMPLOYEE ID", value: employeeId },
        { key: "role", label: "ROLE", value: role },
        { key: "siteName", label: "SITE", value: siteName },
      ],
      auxiliaryFields: [
        { key: "department", label: "DEPARTMENT", value: safeText(payload.department) || "--" },
        { key: "workZone", label: "WORK ZONE", value: safeText(payload.workZone) || "--" },
        { key: "expiryDate", label: "EXPIRES", value: expiryDate },
      ],
      backFields: [
        { key: "phone", label: "PHONE", value: safeText(payload.phone) || "--" },
        { key: "hireDate", label: "HIRE DATE", value: hireDate },
        { key: "expiryDateBack", label: "EXPIRY DATE", value: expiryDate },
        { key: "rank", label: "RANK", value: safeText(payload.rank) || "--" },
        { key: "jobTitle", label: "POSITION", value: safeText(payload.jobTitle) || "--" },
        { key: "barcodeValue", label: "TERMINAL / CAFETERIA SCAN", value: sharedScanValue },
        { key: "qrPurpose", label: "QR PURPOSE", value: "ID verification / attendance" },
        { key: "payload", label: "VITALGUARD PAYLOAD", value: encoded },
      ],
    },
    barcodes: [
      {
        format: "PKBarcodeFormatQR",
        message: sharedScanValue,
        messageEncoding: "utf-8",
      },
      {
        format: "PKBarcodeFormatCode128",
        message: sharedScanValue,
        messageEncoding: "utf-8",
      },
    ],
    barcode: {
      format: "PKBarcodeFormatQR",
      message: sharedScanValue,
      messageEncoding: "utf-8",
    },
  };

  const icon = await readBrandImage("vitalguard-logo-light.png");
  const logo = await readBrandImage("vitalguard-logo-dark.png");
  return [
    { name: "pass.json", data: Buffer.from(JSON.stringify(pass, null, 2)) },
    { name: "icon.png", data: icon },
    { name: "icon@2x.png", data: icon },
    { name: "logo.png", data: logo },
    { name: "logo@2x.png", data: logo },
  ];
}

function manifestFor(files: Array<{ name: string; data: Buffer }>) {
  return Object.fromEntries(
    files.map((file) => [file.name, createHash("sha1").update(file.data).digest("hex")]),
  );
}

async function signManifest(tempDir: string, manifestData: Buffer): Promise<Buffer> {
  const manifestPath = path.join(tempDir, "manifest.json");
  const certPath = path.join(tempDir, "pass-cert.pem");
  const keyPath = path.join(tempDir, "pass-key.pem");
  const wwdrPath = path.join(tempDir, "wwdr.pem");
  const signaturePath = path.join(tempDir, "signature");

  await writeFile(manifestPath, manifestData);
  await writeFile(certPath, Buffer.from(passEnv.signerCertBase64, "base64"));
  await writeFile(keyPath, Buffer.from(passEnv.signerKeyBase64, "base64"), { mode: 0o600 });
  await writeFile(wwdrPath, Buffer.from(passEnv.wwdrCertBase64, "base64"));

  const args = [
    "smime",
    "-binary",
    "-sign",
    "-certfile",
    wwdrPath,
    "-signer",
    certPath,
    "-inkey",
    keyPath,
    "-in",
    manifestPath,
    "-out",
    signaturePath,
    "-outform",
    "DER",
  ];
  if (passEnv.signerKeyPassword) {
    args.push("-passin", `pass:${passEnv.signerKeyPassword}`);
  }

  await runOpenSSL(args);
  return readFile(signaturePath);
}

function runOpenSSL(args: string[]) {
  return new Promise<void>((resolve, reject) => {
    const child = spawn("openssl", args, { stdio: ["ignore", "ignore", "pipe"] });
    const chunks: Buffer[] = [];
    child.stderr.on("data", (chunk) => chunks.push(Buffer.from(chunk)));
    child.on("error", reject);
    child.on("close", (code) => {
      if (code === 0) {
        resolve();
      } else {
        reject(new Error(Buffer.concat(chunks).toString("utf8") || `openssl exited with ${code}`));
      }
    });
  });
}

async function readBrandImage(filename: string) {
  return readFile(path.join(process.cwd(), "public", "brand", filename));
}

function requiredEnvironmentKeys() {
  return [
    { key: "VITALGUARD_PASS_TYPE_IDENTIFIER", missing: !passEnv.passTypeIdentifier },
    { key: "VITALGUARD_TEAM_IDENTIFIER", missing: !passEnv.teamIdentifier },
    { key: "VITALGUARD_PASS_CERT_PEM_BASE64", missing: !passEnv.signerCertBase64 },
    { key: "VITALGUARD_PASS_KEY_PEM_BASE64", missing: !passEnv.signerKeyBase64 },
    { key: "VITALGUARD_WWDR_CERT_PEM_BASE64", missing: !passEnv.wwdrCertBase64 },
  ];
}

function encodedIdentity(payload: WalletIdentityPayload) {
  return JSON.stringify({
    type: "vitalguard.wallet.id",
    name: safeText(payload.name),
    employeeId: safeText(payload.employeeId),
    phone: safeText(payload.phone),
    department: safeText(payload.department),
    rank: safeText(payload.rank),
    jobTitle: safeText(payload.jobTitle),
    workZone: safeText(payload.workZone),
    role: safeText(payload.role),
    siteName: safeText(payload.siteName),
    hireDate: safeText(payload.hireDate),
    expiryDate: safeText(payload.expiryDate),
    barcodeValue: safeText(payload.barcodeValue),
    canteenPaymentId: safeText(payload.canteenPaymentId),
    barcodePurpose: safeText(payload.barcodePurpose) || "site-terminal-cafeteria-payment",
    qrPurpose: safeText(payload.qrPurpose) || "id-verification-attendance",
    qrVerificationURL: safeText(payload.qrVerificationURL),
  });
}

function safeText(value: unknown) {
  return typeof value === "string" ? value.trim() : "";
}

function safeId(value: unknown) {
  return safeText(value).replace(/[^A-Za-z0-9._-]/g, "-").slice(0, 64);
}

function displayRole(value: unknown) {
  const role = safeText(value).toLowerCase();
  if (role === "admin") return "관리자";
  if (role === "worker") return "작업자";
  return safeText(value) || "작업자";
}

function isoDateOrUndefined(value: string) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return undefined;
  return `${value}T23:59:59+09:00`;
}

function nextYearDateString() {
  const date = new Date();
  date.setFullYear(date.getFullYear() + 1);
  return date.toISOString().slice(0, 10);
}

export function jsonError(code: string, message: string, status: number) {
  return Response.json({ code, message }, { status });
}

function makeZip(inputFiles: Array<{ name: string; data: Buffer }>) {
  const files: ZipEntry[] = inputFiles.map((file) => ({
    name: file.name,
    data: file.data,
    crc: crc32(file.data),
  }));
  const localParts: Buffer[] = [];
  const centralParts: Buffer[] = [];
  let offset = 0;

  for (const file of files) {
    const name = Buffer.from(file.name);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0, 6);
    local.writeUInt16LE(0, 8);
    local.writeUInt16LE(0, 10);
    local.writeUInt16LE(0, 12);
    local.writeUInt32LE(file.crc, 14);
    local.writeUInt32LE(file.data.length, 18);
    local.writeUInt32LE(file.data.length, 22);
    local.writeUInt16LE(name.length, 26);
    local.writeUInt16LE(0, 28);
    localParts.push(local, name, file.data);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0, 8);
    central.writeUInt16LE(0, 10);
    central.writeUInt16LE(0, 12);
    central.writeUInt16LE(0, 14);
    central.writeUInt32LE(file.crc, 16);
    central.writeUInt32LE(file.data.length, 20);
    central.writeUInt32LE(file.data.length, 24);
    central.writeUInt16LE(name.length, 28);
    central.writeUInt16LE(0, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(0, 38);
    central.writeUInt32LE(offset, 42);
    centralParts.push(central, name);
    offset += local.length + name.length + file.data.length;
  }

  const central = Buffer.concat(centralParts);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(0, 4);
  end.writeUInt16LE(0, 6);
  end.writeUInt16LE(files.length, 8);
  end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(central.length, 12);
  end.writeUInt32LE(offset, 16);
  end.writeUInt16LE(0, 20);

  return Buffer.concat([...localParts, central, end]);
}

function crc32(data: Buffer) {
  let crc = 0xffffffff;
  for (const byte of data) {
    crc = (crc >>> 8) ^ (crcTable[(crc ^ byte) & 0xff] ?? 0);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

const crcTable = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i += 1) {
    let c = i;
    for (let k = 0; k < 8; k += 1) {
      c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c >>> 0;
  }
  return table;
})();
