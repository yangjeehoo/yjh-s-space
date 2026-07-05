// 관리자 — 일용직 명부 전체 주민번호 조회(복호화). 일용직 신고 시에만 사용.
// 화면 기본 표시는 마스킹이며, 이 라우트로만 인증된 관리자가 전체 번호를 확인한다.
import { NextResponse } from "next/server";

import { verifyBasicAuth } from "../../../../../lib/admin-auth";
import { revealRrn } from "../../../../../lib/db";

export async function GET(request: Request) {
  if (!verifyBasicAuth(request)) {
    return NextResponse.json({ ok: false, error: "관리자 인증 필요" }, { status: 401 });
  }
  const id = Number(new URL(request.url).searchParams.get("id"));
  if (!Number.isInteger(id) || id <= 0) {
    return NextResponse.json({ ok: false, error: "유효한 id 필요" }, { status: 400 });
  }
  const rrn = revealRrn(id);
  if (!rrn) {
    return NextResponse.json({ ok: false, error: "주민번호 미등록 또는 복호화 실패" }, { status: 404 });
  }
  return NextResponse.json({ ok: true, id, rrn });
}
