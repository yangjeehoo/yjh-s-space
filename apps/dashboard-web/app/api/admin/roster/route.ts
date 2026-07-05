// 관리자 — 일용직 명부 CRUD (신분증 스캔/수기). 주민번호는 마스킹 저장.
import { NextResponse } from "next/server";

import { verifyBasicAuth } from "../../../../lib/admin-auth";
import { addRoster, deleteRoster, listRoster } from "../../../../lib/db";

function unauthorized() {
  return NextResponse.json({ ok: false, error: "관리자 인증 필요" }, { status: 401 });
}

export async function GET(request: Request) {
  if (!verifyBasicAuth(request)) return unauthorized();
  return NextResponse.json({ ok: true, roster: listRoster() });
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
  const str = (v: unknown): string | null =>
    typeof v === "string" && v.trim() !== "" ? v.trim() : null;

  const name = str(raw.name);
  if (!name) {
    return NextResponse.json({ ok: false, error: "이름은 필수입니다." }, { status: 400 });
  }

  const row = addRoster({
    name,
    rrn: str(raw.rrn),
    address: str(raw.address),
    idType: str(raw.idType),
    phone: str(raw.phone),
  });
  return NextResponse.json({ ok: true, row });
}

export async function DELETE(request: Request) {
  if (!verifyBasicAuth(request)) return unauthorized();
  const id = Number(new URL(request.url).searchParams.get("id"));
  if (!Number.isInteger(id) || id <= 0) {
    return NextResponse.json({ ok: false, error: "유효한 id 필요" }, { status: 400 });
  }
  const changes = deleteRoster(id);
  return NextResponse.json({ ok: true, deleted: changes });
}
