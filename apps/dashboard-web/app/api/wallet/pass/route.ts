import { NextRequest } from "next/server";

import { generateWalletPassResponse, jsonError, parseWalletPayload } from "./wallet-pass-builder";

export const runtime = "nodejs";

export async function POST(request: NextRequest) {
  const payload = await parseWalletPayload(request);
  if (!payload) {
    return jsonError("invalid_json", "Wallet pass payload must be JSON.", 400);
  }

  return generateWalletPassResponse(payload, request.nextUrl.origin);
}
