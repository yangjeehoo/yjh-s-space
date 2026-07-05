// 관리자 — 신분증 사진 OCR (PoC-3, 교체 가능 모듈)
// ★ 실 OCR 엔진(네이버 CLOVA OCR 등)을 env(ID_OCR_API_URL / ID_OCR_API_KEY)로 연동한다.
//   미연동 시 ocrAvailable=false 를 반환하여 UI 가 수동 입력으로 전환한다(데이터 날조 금지).
//   주민번호는 추출되더라도 서버가 저장하지 않으며, 명부 저장 시 마스킹된다(roster API).
import { NextResponse } from "next/server";

import { verifyBasicAuth } from "../../../../lib/admin-auth";

type IdScanFields = {
  name: string | null;
  rrn: string | null;
  address: string | null;
  idType: string | null;
};

// 실 OCR 연동 지점 — env 설정 시 여기서 외부 OCR API 호출로 교체.
// (네이버 CLOVA OCR ID-card 도메인 등. 응답을 IdScanFields 로 매핑.)
async function runOcr(_image: ArrayBuffer): Promise<IdScanFields | null> {
  const url = process.env.ID_OCR_API_URL;
  const key = process.env.ID_OCR_API_KEY;
  if (!url || !key) return null; // 미연동 → 수동 입력 모드
  // TODO: 실 OCR 연동 시 fetch(url, { headers, body: image }) → 필드 매핑.
  return null;
}

export async function POST(request: Request) {
  if (!verifyBasicAuth(request)) {
    return NextResponse.json({ ok: false, error: "관리자 인증 필요" }, { status: 401 });
  }

  let file: File | null = null;
  try {
    const form = await request.formData();
    const f = form.get("file");
    if (f instanceof File) file = f;
  } catch {
    return NextResponse.json({ ok: false, error: "form-data 파싱 실패" }, { status: 400 });
  }
  if (!file) {
    return NextResponse.json({ ok: false, error: "신분증 이미지(file)가 필요합니다." }, { status: 400 });
  }

  const fields = await runOcr(await file.arrayBuffer());

  if (!fields) {
    // OCR 미연동 — 수동 입력으로 전환(빈 필드). 날조하지 않는다.
    return NextResponse.json({
      ok: true,
      ocrAvailable: false,
      fileName: file.name,
      fields: { name: null, rrn: null, address: null, idType: null },
      note: "OCR 미연동(ID_OCR_API_URL/KEY 미설정) — 수동 입력으로 진행하세요.",
    });
  }

  return NextResponse.json({ ok: true, ocrAvailable: true, fileName: file.name, fields });
}
