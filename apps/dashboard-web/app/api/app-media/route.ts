import { NextResponse } from "next/server";

import { addMediaEvent, recentMediaEvents, type AppMediaEventKind } from "../mock/store";

export const runtime = "nodejs";

const MAX_PREVIEW_BYTES = 2_500_000;

function verifyUploadToken(request: Request) {
  const expected = process.env.APP_UPLOAD_TOKEN;
  if (!expected) return false;
  const auth = request.headers.get("authorization") ?? "";
  const bearer = auth.match(/^Bearer\s+(.+)$/i)?.[1];
  const direct = request.headers.get("x-app-upload-token");
  return bearer === expected || direct === expected;
}

function textValue(value: FormDataEntryValue | null, fallback = "") {
  return typeof value === "string" ? value.trim() : fallback;
}

function safeKind(value: string): AppMediaEventKind {
  if (value === "photo" || value === "work-log" || value === "patrol-log") return value;
  return "document";
}

function safeAttachments(value: unknown) {
  if (!Array.isArray(value)) return undefined;
  return value
    .filter((item): item is Record<string, unknown> => typeof item === "object" && item !== null)
    .slice(0, 12)
    .map((item) => ({
      kind: typeof item.kind === "string" ? item.kind : "file",
      title: typeof item.title === "string" ? item.title : "첨부 파일",
      fileName: typeof item.fileName === "string" ? item.fileName : "attachment",
      mimeType: typeof item.mimeType === "string" ? item.mimeType : "application/octet-stream",
      byteSize: typeof item.byteSize === "number" ? item.byteSize : 0,
      localPath: typeof item.localPath === "string" ? item.localPath : undefined,
      capturedAt: typeof item.capturedAt === "string" ? item.capturedAt : undefined,
      note: typeof item.note === "string" ? item.note : undefined,
    }));
}

export async function GET(request: Request) {
  const url = new URL(request.url);
  const requestedLimit = Number(url.searchParams.get("limit") ?? "60");
  const limit = Number.isFinite(requestedLimit)
    ? Math.min(200, Math.max(1, Math.floor(requestedLimit)))
    : 60;
  return NextResponse.json({
    ok: true,
    events: recentMediaEvents(limit),
  });
}

export async function POST(request: Request) {
  if (!verifyUploadToken(request)) {
    return NextResponse.json({ ok: false, error: "APP_UPLOAD_TOKEN 인증 필요" }, { status: 401 });
  }

  const contentType = request.headers.get("content-type") ?? "";
  if (contentType.toLowerCase().includes("application/json")) {
    let body: Record<string, unknown>;
    try {
      body = await request.json();
    } catch {
      return NextResponse.json({ ok: false, error: "JSON 파싱 실패" }, { status: 400 });
    }

    const kind = safeKind(typeof body.kind === "string" ? body.kind : "document");
    const title = typeof body.title === "string" && body.title.trim()
      ? body.title.trim()
      : kind === "work-log"
        ? "근무일지"
        : kind === "patrol-log"
          ? "순찰일지"
          : "앱 캘린더 이벤트";
    const ocrText = typeof body.ocrText === "string" ? body.ocrText.trim() : "";
    const journalContent = typeof body.journalContent === "string" ? body.journalContent.trim() : "";
    const textSize = Buffer.byteLength(ocrText || journalContent || title, "utf8");

    const event = addMediaEvent({
      id: crypto.randomUUID(),
      kind,
      title,
      fileName: typeof body.fileName === "string" ? body.fileName : `${kind}-${Date.now()}.txt`,
      mimeType: typeof body.mimeType === "string" ? body.mimeType : "text/plain; charset=utf-8",
      byteSize: typeof body.byteSize === "number" ? body.byteSize : textSize,
      uploadedAt: typeof body.uploadedAt === "string" ? body.uploadedAt : new Date().toISOString(),
      capturedAt: typeof body.capturedAt === "string" ? body.capturedAt : new Date().toISOString(),
      workerId: typeof body.workerId === "string" ? body.workerId : undefined,
      workerName: typeof body.workerName === "string" ? body.workerName : undefined,
      source: typeof body.source === "string" ? body.source : "VitAlGuard-iPhone",
      ocrText: ocrText || journalContent,
      journalType: typeof body.journalType === "string" ? body.journalType : undefined,
      journalArea: typeof body.journalArea === "string" ? body.journalArea : undefined,
      journalContent: journalContent || undefined,
      attachments: safeAttachments(body.attachments),
      nfcTagText: typeof body.nfcTagText === "string" ? body.nfcTagText : undefined,
      calendarURL: typeof body.calendarURL === "string" ? body.calendarURL : undefined,
    });

    return NextResponse.json({ ok: true, event });
  }

  let form: FormData;
  try {
    form = await request.formData();
  } catch {
    return NextResponse.json({ ok: false, error: "multipart/form-data 파싱 실패" }, { status: 400 });
  }

  const file = form.get("file");
  if (!(file instanceof File)) {
    return NextResponse.json({ ok: false, error: "file 필드가 필요합니다." }, { status: 400 });
  }

  const kind = safeKind(textValue(form.get("kind"), "document"));
  const capturedAt = textValue(form.get("capturedAt"), new Date().toISOString());
  const uploadedAt = new Date().toISOString();
  const ocrText = textValue(form.get("ocrText"));
  const title =
    textValue(form.get("title")) ||
    (kind === "photo" ? "사진 촬영 증빙" : "OCR 문서 스캔");

  let previewDataUrl: string | undefined;
  if (file.type.startsWith("image/") && file.size <= MAX_PREVIEW_BYTES) {
    const buffer = Buffer.from(await file.arrayBuffer());
    previewDataUrl = `data:${file.type};base64,${buffer.toString("base64")}`;
  }

  const event = addMediaEvent({
    id: crypto.randomUUID(),
    kind,
    title,
    fileName: file.name,
    mimeType: file.type || "application/octet-stream",
    byteSize: file.size,
    uploadedAt,
    capturedAt,
    workerId: textValue(form.get("workerId")) || undefined,
    workerName: textValue(form.get("workerName")) || undefined,
    source: textValue(form.get("source"), "VitAlGuard-iPhone"),
    ocrText,
    previewDataUrl,
  });

  return NextResponse.json({ ok: true, event });
}
