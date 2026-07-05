import {
  generateWalletPassResponse,
  jsonError,
  walletPayloadForWorkerId,
} from "../wallet-pass-builder";

export const runtime = "nodejs";

type RouteContext = {
  params: Promise<{ workerId?: string }>;
};

export async function GET(request: Request, context: RouteContext) {
  const { workerId } = await context.params;
  const payload = walletPayloadForWorkerId(workerId ?? "");

  if (!payload) {
    return jsonError("worker_id_required", "workerId is required.", 400);
  }

  return generateWalletPassResponse(payload, new URL(request.url).origin);
}
