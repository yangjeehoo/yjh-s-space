import { parseWalletScanToken } from "../../../../lib/wallet-token";

export const runtime = "nodejs";

type AttendanceAction = "clock-in" | "clock-out";

type AttendanceRecord = {
  employeeId: string;
  workerName: string;
  action: AttendanceAction;
  recordedAt: string;
  siteName: string;
};

const globalForAttendance = globalThis as typeof globalThis & {
  __vitalguardAttendanceRecords?: AttendanceRecord[];
};

const records =
  globalForAttendance.__vitalguardAttendanceRecords ??
  (globalForAttendance.__vitalguardAttendanceRecords = []);

export async function POST(request: Request) {
  const contentType = request.headers.get("content-type") ?? "";
  const body = contentType.includes("application/json")
    ? await request.json()
    : Object.fromEntries((await request.formData()).entries());

  const token = typeof body.token === "string" ? body.token : "";
  const action = normalizeAction(body.action);
  const payload = parseWalletScanToken(token);

  if (!payload || !action) {
    return htmlResponse("출퇴근 기록 실패", "QR 토큰 또는 출퇴근 동작이 올바르지 않습니다.", 400);
  }

  const record: AttendanceRecord = {
    employeeId: payload.employeeId?.trim() || "--",
    workerName: payload.name?.trim() || "VitAlGuard 작업자",
    action,
    recordedAt: new Date().toISOString(),
    siteName: payload.siteName?.trim() || "--",
  };
  records.unshift(record);
  records.splice(100);

  return htmlResponse(
    action === "clock-in" ? "출근 기록 완료" : "퇴근 기록 완료",
    `${record.workerName} / ${record.employeeId} / ${record.siteName}`,
  );
}

function normalizeAction(value: unknown): AttendanceAction | null {
  if (value === "clock-in" || value === "clock-out") return value;
  return null;
}

function htmlResponse(title: string, detail: string, status = 200) {
  return new Response(
    `<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${escapeHtml(title)}</title><style>body{margin:0;background:#0a0b0d;color:#fff;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;display:grid;min-height:100vh;place-items:center;padding:24px}main{max-width:420px;border:1px solid rgba(255,255,255,.14);background:rgba(255,255,255,.06);border-radius:24px;padding:24px}h1{margin:0;font-size:28px}p{color:rgba(255,255,255,.72);line-height:1.6}a{color:#fff;font-weight:800}</style></head><body><main><p>VitAlGuard Attendance</p><h1>${escapeHtml(title)}</h1><p>${escapeHtml(detail)}</p><p><a href="javascript:history.back()">ID카드로 돌아가기</a></p></main></body></html>`,
    {
      status,
      headers: {
        "Content-Type": "text/html; charset=utf-8",
        "Cache-Control": "no-store",
      },
    },
  );
}

function escapeHtml(value: string) {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}
