// 조달청 나라장터 공사 입찰공고 검색 → 현장정보 자동연동 후보 반환(읽기 전용).
import { NextResponse } from "next/server";

import { searchConstructionSites } from "../../../lib/procurement";

export async function GET(req: Request) {
  const query = new URL(req.url).searchParams.get("query")?.trim() ?? "";
  const { source, sites } = await searchConstructionSites(query);
  return NextResponse.json({ source, sites });
}
