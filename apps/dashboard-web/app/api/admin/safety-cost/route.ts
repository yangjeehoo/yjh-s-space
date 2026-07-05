// 관리자 — 안전관리비 적정성 크로스체크 (PoC-1)
// GET: 계상액(plan) + 실집행 집계(워치 출역) 동시 반환. POST: 계상액 저장.
import { NextResponse } from "next/server";

import { verifyBasicAuth } from "../../../../lib/admin-auth";
import {
  aggregateSafetyExecution,
  getSafetyCostPlan,
  saveSafetyCostPlan,
  type SafetyCostPlan,
} from "../../../../lib/db";

// 기본 조회창 = 최근 30일(미지정 시). ISO 문자열.
function defaultRange(): { from: string; to: string } {
  const to = new Date();
  const from = new Date(to.getTime() - 30 * 24 * 60 * 60 * 1000);
  return { from: from.toISOString(), to: to.toISOString() };
}

function unauthorized() {
  return NextResponse.json({ ok: false, error: "관리자 인증 필요" }, { status: 401 });
}

export async function GET(request: Request) {
  if (!verifyBasicAuth(request)) return unauthorized();

  const url = new URL(request.url);
  const def = defaultRange();
  const from = url.searchParams.get("from") || def.from;
  const to = url.searchParams.get("to") || def.to;

  const plan = getSafetyCostPlan();
  const execution = aggregateSafetyExecution({ from, to });

  // 파생 지표 — 안전관리비 1인일당 환산(총 계상액 / 누적 worker-day).
  // "안전관리비가 작업자에게 1인·1일당 얼마씩 도달했나"의 실집행 단가.
  const perWorkerDayKrw =
    plan.total_krw != null && execution.totalWorkerDays > 0
      ? Math.round(plan.total_krw / execution.totalWorkerDays)
      : null;

  return NextResponse.json({
    ok: true,
    plan,
    execution,
    derived: { perWorkerDayKrw },
  });
}

// 숫자 필드만 추려 안전하게 파싱(빈값/문자열은 null).
function num(v: unknown): number | null {
  if (typeof v === "number" && Number.isFinite(v)) return v;
  if (typeof v === "string" && v.trim() !== "") {
    const n = Number(v.replace(/[,\s]/g, ""));
    return Number.isFinite(n) ? n : null;
  }
  return null;
}

export async function POST(request: Request) {
  if (!verifyBasicAuth(request)) return unauthorized();

  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return NextResponse.json({ ok: false, error: "invalid JSON" }, { status: 400 });
  }
  const raw = (body ?? {}) as Record<string, unknown>;

  const input: Partial<Omit<SafetyCostPlan, "updated_at">> = {
    total_krw: num(raw.total_krw),
    labor_krw: num(raw.labor_krw),
    facility_krw: num(raw.facility_krw),
    ppe_krw: num(raw.ppe_krw),
    edu_krw: num(raw.edu_krw),
    health_krw: num(raw.health_krw),
  };

  const plan = saveSafetyCostPlan(input);
  return NextResponse.json({ ok: true, plan });
}
