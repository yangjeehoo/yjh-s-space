// 조달청(1230000) 나라장터 — 공사 입찰공고 조회 클라이언트. 현장정보(SiteInfo) 자동연동용.
// 정책: PPS_SERVICE_KEY(없으면 KOSHA/KMA 키 폴백) 있으면 실 API, 없으면 목업(데모 무중단).
// 엔드포인트/필드는 라이브 호출로 확정(2026-06-15): ad/BidPublicInfoService/getBidPblancListInfoCnstwk.
import "server-only";

type CacheEntry<T> = { ts: number; data: T };
const g = globalThis as typeof globalThis & {
  __smPpsCache?: Map<string, CacheEntry<unknown>>;
};
const cache = g.__smPpsCache ?? (g.__smPpsCache = new Map());
const TTL_MS = 30 * 60 * 1000; // 입찰공고는 변동 적음 → 30분 캐시

function getCached<T>(k: string): T | null {
  const h = cache.get(k) as CacheEntry<T> | undefined;
  return h && Date.now() - h.ts < TTL_MS ? h.data : null;
}
function setCached<T>(k: string, d: T) {
  cache.set(k, { ts: Date.now(), data: d });
}

// 확정: 나라장터 입찰공고정보서비스(15129394) 공사 오퍼레이션.
const BID_BASE = "https://apis.data.go.kr/1230000/ad/BidPublicInfoService";
// 경로 확정 / ⚠️ 키 활용신청(15129427) 승인 필요 — 미승인 시 Forbidden(아래 graceful 폴백).
const CNTRCT_BASE = "https://apis.data.go.kr/1230000/ao/CntrctInfoService";

// 조달청 전용 키 우선, 없으면 같은 data.go.kr 계정 키(KOSHA/KMA) 폴백.
function serviceKey(): string | null {
  return (
    process.env.PPS_SERVICE_KEY?.trim() ||
    process.env.KOSHA_SERVICE_KEY?.trim() ||
    process.env.KMA_SERVICE_KEY?.trim() ||
    null
  );
}

// 현장정보 자동연동 결과(SiteInfo 호환 + 조달 메타). UI/AdminExportModal SiteInfo 와 형상 일치.
export type ProcurementSite = {
  siteName: string;        // 공사명(bidNtceNm)
  companyName: string;     // 공고기관(ntceInsttNm) — 시공사는 낙찰 후 계약데이터로 갱신
  constructionType: string;// 주공종(mainCnsttyNm) 또는 "공사"
  address: string;         // 공사현장 지역(cnstrtsiteRgnNm) → 없으면 수요기관(dminsttNm)
  startDate: string;       // 공고일(bidNtceDt 날짜부) — 착공은 계약데이터(향후)
  completionDate: string;  // 입찰마감(bidClseDt 날짜부) — 준공은 계약데이터(향후)
  client: string;          // 발주처(수요기관 dminsttNm)
  contractAmount: number | null; // 추정가격(presmptPrce) / 계약 보강 시 실 계약금액
  bidNtceNo: string;       // 입찰공고번호(출처 추적 키)
  detailUrl: string;       // g2b 상세 URL(bidNtceDtlUrl)
  contractAwarded?: boolean; // 계약정보서비스로 시공사·계약기간·계약금액 보강됨(낙찰/계약 체결)
};

const s = (v: unknown) => (v == null ? "" : String(v).trim());
const num = (v: unknown) => {
  const n = Number(String(v ?? "").replace(/[^0-9.]/g, ""));
  return Number.isFinite(n) && n > 0 ? n : null;
};
const datePart = (v: unknown) => s(v).slice(0, 10).replace(/\//g, "-"); // "2026-06-01 07:19" → "2026-06-01"

// data.go.kr 공통 tolerant 추출(kma.ts/typhoon.ts 동일 패턴).
function rowsOf(json: unknown): Record<string, unknown>[] {
  const body = (json as { response?: { body?: Record<string, unknown> } })?.response?.body ?? {};
  const itemsRaw = (body as { items?: unknown }).items ?? body;
  if (Array.isArray(itemsRaw)) return itemsRaw as Record<string, unknown>[];
  const it = (itemsRaw as { item?: unknown })?.item ?? itemsRaw;
  return Array.isArray(it) ? (it as Record<string, unknown>[]) : it ? [it as Record<string, unknown>] : [];
}
function resultCodeOf(json: unknown): string | undefined {
  return (json as { response?: { header?: { resultCode?: string } } })?.response?.header?.resultCode;
}

// ★ 필드 매핑 — 라이브로 확정된 실 필드명(2026-06-15). 스키마 변경 시 이 함수만 수정.
function mapRow(r: Record<string, unknown>): ProcurementSite {
  return {
    siteName: s(r.bidNtceNm),
    companyName: s(r.ntceInsttNm) || s(r.dminsttNm),
    constructionType: s(r.mainCnsttyNm) || "공사",
    address: s(r.cnstrtsiteRgnNm) || s(r.dminsttNm),
    startDate: datePart(r.bidNtceDt),
    completionDate: datePart(r.bidClseDt),
    client: s(r.dminsttNm),
    contractAmount: num(r.presmptPrce) ?? num(r.bdgtAmt),
    bidNtceNo: s(r.bidNtceNo),
    detailUrl: s(r.bidNtceDtlUrl),
  };
}

const MOCK: ProcurementSite[] = [
  {
    siteName: "○○ 물류센터 신축공사", companyName: "한국토지주택공사",
    constructionType: "건축 (물류창고)", address: "광주광역시 광산구",
    startDate: "2026-03-02", completionDate: "2027-02-26",
    client: "한국토지주택공사", contractAmount: 18500000000,
    bidNtceNo: "MOCK-2026-0001", detailUrl: "",
  },
];

function fmtDt(d: Date): string {
  return `${d.toISOString().slice(0, 10).replace(/-/g, "")}0000`; // YYYYMMDDHHMM
}

// 공사 입찰공고 검색 → 현장정보 후보. 공고명(query) 필터 + 최근 1년 공고 범위.
export async function searchConstructionSites(query: string): Promise<{
  source: "live" | "mock";
  sites: ProcurementSite[];
}> {
  const key = serviceKey();
  const q = query.trim();
  if (!key) {
    return { source: "mock", sites: MOCK.filter((m) => !q || m.siteName.includes(q)) };
  }

  const ck = `search:${q}`;
  const cached = getCached<ProcurementSite[]>(ck);
  if (cached) return { source: "live", sites: cached };

  try {
    const now = new Date();
    // 나라장터 입찰공고 조회는 inqry 기간 최대 1개월(초과 시 resultCode 07) → 최근 29일.
    const from = new Date(now.getTime() - 29 * 864e5);
    const url =
      `${BID_BASE}/getBidPblancListInfoCnstwk?serviceKey=${key}&type=json` +
      `&pageNo=1&numOfRows=50&inqryDiv=1` +
      `&inqryBgnDt=${fmtDt(from)}&inqryEndDt=${fmtDt(now)}` +
      (q ? `&bidNtceNm=${encodeURIComponent(q)}` : "");
    const res = await fetch(url, { cache: "no-store", signal: AbortSignal.timeout(8000) });
    const json = await res.json();
    if (resultCodeOf(json) !== "00") {
      return { source: "mock", sites: MOCK };
    }
    const sites = rowsOf(json)
      .map(mapRow)
      .filter((x) => x.bidNtceNo && x.siteName);
    setCached(ck, sites);
    return { source: "live", sites };
  } catch {
    return { source: "mock", sites: MOCK };
  }
}

async function callJson(url: string): Promise<unknown | null> {
  try {
    const res = await fetch(url, { cache: "no-store", signal: AbortSignal.timeout(8000) });
    return await res.json();
  } catch {
    return null; // 타임아웃/네트워크 → 상위에서 폴백
  }
}

// 계약정보(낙찰·계약 체결) 1행을 입찰공고 기반 현장정보에 덮어쓰기.
// ⚠️ 확인필요: 시공사·계약기간·계약금액 필드명은 활용신청 승인 후 라이브 probe로 확정(현재 Forbidden).
//    tolerant 추출 + 빈값 시 입찰값 유지라 필드명이 어긋나도 안전(보강 누락만 발생).
function applyContract(site: ProcurementSite, c: Record<string, unknown>): ProcurementSite {
  const corp = s(c.cntrctCorpNm ?? c.corpNm ?? c.cntrctCorpInfo ?? c.cntrctrNm);
  const amt = num(c.cntrctPrce ?? c.thtmCntrctAmt ?? c.totCntrctAmt ?? c.cntrctAmt);
  const beg = datePart(c.cntrctPrdBgnDate ?? c.cnstrctnPrdBgnDate ?? c.cntrctBgnDate);
  const end = datePart(c.cntrctPrdEndDate ?? c.cnstrctnPrdEndDate ?? c.cntrctEndDate);
  return {
    ...site,
    companyName: corp || site.companyName, // 시공사(계약상대자) — 낙찰 후
    contractAmount: amt ?? site.contractAmount, // 실 계약금액
    startDate: beg || site.startDate, // 실 착공(계약기간 시작)
    completionDate: end || site.completionDate, // 실 준공(계약기간 종료)
  };
}

// 공고번호 단건 상세 — 입찰공고(확정) + 계약정보(best-effort 보강). 현장정보 자동연동 최종값.
export async function siteByBidNo(bidNtceNo: string): Promise<{
  source: "live" | "mock";
  site: ProcurementSite | null;
}> {
  const key = serviceKey();
  const no = bidNtceNo.trim();
  if (!key || !no) {
    return { source: "mock", site: MOCK[0] ?? null };
  }

  const ck = `site:${no}`;
  const cached = getCached<ProcurementSite>(ck);
  if (cached) return { source: "live", site: cached };

  // 1) 입찰공고 단건(확정 — bidNtceNo 필터, 날짜창 불필요).
  const bidJson = await callJson(
    `${BID_BASE}/getBidPblancListInfoCnstwk?serviceKey=${key}&type=json` +
      `&pageNo=1&numOfRows=1&inqryDiv=2&bidNtceNo=${encodeURIComponent(no)}`,
  );
  if (!bidJson || resultCodeOf(bidJson) !== "00") {
    return { source: "mock", site: null };
  }
  const bidRow = rowsOf(bidJson)[0];
  if (!bidRow) return { source: "live", site: null };
  let site = mapRow(bidRow);

  // 2) 계약정보 보강(best-effort) — 활용신청 승인 시에만 rc 00. Forbidden/실패/빈값이면 입찰값 유지.
  const cJson = await callJson(
    `${CNTRCT_BASE}/getCntrctInfoListCnstwk?serviceKey=${key}&type=json` +
      `&pageNo=1&numOfRows=1&inqryDiv=2&bidNtceNo=${encodeURIComponent(no)}`,
  );
  if (cJson && resultCodeOf(cJson) === "00") {
    const cRow = rowsOf(cJson)[0];
    if (cRow) site = { ...applyContract(site, cRow), contractAwarded: true };
  }

  setCached(ck, site);
  return { source: "live", site };
}
