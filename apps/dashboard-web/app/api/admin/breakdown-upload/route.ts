// 관리자 — 공사 내역서(Excel/PDF) 업로드 → 안전관리비 항목 자동 인식 (PoC-2)
// 엑셀은 exceljs, PDF 는 unpdf 텍스트 추출로 "안전관리비/산업안전보건관리비" 비목 행을 찾고 금액 추출.
import { NextResponse } from "next/server";
import ExcelJS from "exceljs";
import { extractText, getDocumentProxy } from "unpdf";

import { verifyBasicAuth } from "../../../../lib/admin-auth";

// 안전관리비 비목 키워드 — 내역서 표기 편차 흡수.
const SAFETY_COST_KEYWORDS = [
  "산업안전보건관리비",
  "안전보건관리비",
  "안전관리비",
];

// 셀 텍스트 추출 — 문자열/숫자/리치텍스트/수식 결과 모두 평문화.
function cellText(value: ExcelJS.CellValue): string {
  if (value == null) return "";
  if (typeof value === "string") return value;
  if (typeof value === "number") return String(value);
  if (typeof value === "object") {
    const v = value as unknown as Record<string, unknown>;
    if (typeof v.text === "string") return v.text; // hyperlink/richtext
    if (typeof v.result === "number") return String(v.result); // formula
    if (typeof v.result === "string") return v.result;
    if (Array.isArray(v.richText)) {
      return (v.richText as Array<{ text?: string }>).map((r) => r.text ?? "").join("");
    }
  }
  return "";
}

// 셀에서 금액(숫자) 추출 — 숫자 셀 또는 "1,234,000" 같은 문자열.
function cellNumber(value: ExcelJS.CellValue): number | null {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  const t = cellText(value).replace(/[,\s₩원]/g, "");
  if (t === "") return null;
  const n = Number(t);
  return Number.isFinite(n) && n > 0 ? n : null;
}

type DetectedItem = {
  sheet: string;
  row: number;
  label: string; // 매칭된 비목 텍스트(행/라인)
  amount: number | null; // 행에서 추출한 최대 금액(=계상액 후보)
};

// PDF 텍스트에서 안전관리비 비목 추출.
// PDF 는 표 구조가 한 줄로 평탄화되는 경우가 많아, 키워드 "뒤"의 금액 후보(다음 비목 전까지의
// 윈도)에서 최대값을 금액으로 잡는다(라인 전체 최대값을 쓰면 인접 비목 금액을 오인식).
async function detectFromPdf(buf: ArrayBuffer): Promise<DetectedItem[]> {
  const pdf = await getDocumentProxy(new Uint8Array(buf));
  const res = await extractText(pdf, { mergePages: true });
  const fullText = Array.isArray(res.text) ? res.text.join("\n") : res.text;
  // 키워드(긴 것 우선)로 등장 위치 탐색. 매칭마다 뒤쪽 윈도에서 금액 추출.
  const re = new RegExp(SAFETY_COST_KEYWORDS.join("|"), "g");
  const items: DetectedItem[] = [];
  let m: RegExpExecArray | null;
  while ((m = re.exec(fullText)) !== null) {
    const start = m.index + m[0].length;
    const window = fullText.slice(start, start + 50); // 키워드 뒤 50자(수량·단가·금액)
    const nums = (window.match(/[0-9][0-9,]{2,}/g) ?? [])
      .map((s) => Number(s.replace(/,/g, "")))
      .filter((n) => Number.isFinite(n) && n > 0);
    // 금액은 보통 품명 직후 첫 6자리 이상(≥10만) 수치. 없으면 최대값 폴백.
    // (인접 비목 금액으로 새는 것을 줄임 — 최종은 UI 에서 관리자 확인.)
    const amount = nums.find((n) => n >= 100000) ?? (nums.length > 0 ? Math.max(...nums) : null);
    const lineNo = fullText.slice(0, m.index).split(/\r?\n/).length;
    items.push({ sheet: "PDF", row: lineNo, label: (m[0] + " " + window).trim().slice(0, 80), amount });
  }
  return items;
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
    return NextResponse.json({ ok: false, error: "엑셀 파일(file)이 필요합니다." }, { status: 400 });
  }

  const buf = await file.arrayBuffer();
  const isPdf =
    file.type === "application/pdf" || /\.pdf$/i.test(file.name);

  const items: DetectedItem[] = [];

  if (isPdf) {
    // PDF 경로 — unpdf 텍스트 추출.
    try {
      items.push(...(await detectFromPdf(buf)));
    } catch {
      return NextResponse.json(
        { ok: false, error: "PDF 를 읽을 수 없습니다(텍스트 PDF 인지 확인 — 스캔 이미지 PDF 는 OCR 필요)." },
        { status: 400 },
      );
    }
  } else {
    // 엑셀 경로 — exceljs.
    const wb = new ExcelJS.Workbook();
    try {
      await wb.xlsx.load(buf as Parameters<typeof wb.xlsx.load>[0]);
    } catch {
      return NextResponse.json(
        { ok: false, error: "엑셀 파일을 읽을 수 없습니다(.xlsx 형식 확인)." },
        { status: 400 },
      );
    }
    wb.eachSheet((ws) => {
      ws.eachRow((row, rowNumber) => {
        // 행 전체 텍스트에서 비목 키워드 탐색.
        let matchedLabel = "";
        let maxAmount: number | null = null;
        row.eachCell({ includeEmpty: false }, (cell) => {
          const text = cellText(cell.value).trim();
          if (!matchedLabel && text) {
            const hit = SAFETY_COST_KEYWORDS.find((k) => text.includes(k));
            if (hit) matchedLabel = text;
          }
          const n = cellNumber(cell.value);
          if (n != null && (maxAmount == null || n > maxAmount)) maxAmount = n;
        });
        if (matchedLabel) {
          items.push({ sheet: ws.name, row: rowNumber, label: matchedLabel, amount: maxAmount });
        }
      });
    });
  }

  // 계상액 후보 = 인식된 안전관리비 행들의 금액 중 최대(보통 총 안전관리비 합계 행).
  const amounts = items.map((i) => i.amount).filter((n): n is number => n != null);
  const suggestedTotal = amounts.length > 0 ? Math.max(...amounts) : null;

  return NextResponse.json({
    ok: true,
    fileName: file.name,
    detected: items,
    suggestedTotal,
  });
}
