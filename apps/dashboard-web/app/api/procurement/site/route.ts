// 조달청 공고번호 단건 상세 — 입찰공고 + 계약정보(보강) 병합한 현장정보(읽기 전용).
import { NextResponse } from "next/server";

import { siteByBidNo } from "../../../lib/procurement";

export async function GET(req: Request) {
  const bidNtceNo = new URL(req.url).searchParams.get("bidNtceNo")?.trim();
  if (!bidNtceNo) {
    return NextResponse.json({ error: "bidNtceNo required" }, { status: 400 });
  }
  const { source, site } = await siteByBidNo(bidNtceNo);
  if (!site) {
    return NextResponse.json({ source, site: null }, { status: 404 });
  }
  return NextResponse.json({ source, site });
}
