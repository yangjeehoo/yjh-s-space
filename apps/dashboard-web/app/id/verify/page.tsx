import { parseWalletScanToken } from "../../../lib/wallet-token";

type VerifyPageProps = {
  searchParams?: Promise<Record<string, string | string[] | undefined>>;
};

export default async function VerifyPage({ searchParams }: VerifyPageProps) {
  const params = await searchParams;
  const token = firstValue(params?.token);
  const payload = parseWalletScanToken(token);

  if (!payload) {
    return (
      <main className="min-h-screen bg-zinc-950 px-5 py-10 text-white">
        <section className="mx-auto max-w-md rounded-2xl border border-red-400/30 bg-red-950/30 p-6">
          <p className="text-xs font-bold uppercase tracking-[0.24em] text-red-200">VitAlGuard ID</p>
          <h1 className="mt-3 text-2xl font-black">유효하지 않은 QR 토큰입니다</h1>
          <p className="mt-3 text-sm leading-6 text-red-100/80">
            VitAlGuard 앱에서 새 QR코드를 생성한 뒤 다시 스캔해 주세요.
          </p>
        </section>
      </main>
    );
  }

  const workerName = payload.name?.trim() || "VitAlGuard 작업자";
  const employeeId = payload.employeeId?.trim() || "--";
  const role = payload.role === "admin" ? "관리자" : "작업자";
  const barcodeValue = payload.barcodeValue?.trim() || employeeId;

  return (
    <main className="min-h-screen bg-[#0a0b0d] px-5 py-8 text-white">
      <section className="mx-auto max-w-md">
        <div className="rounded-[28px] border border-white/15 bg-gradient-to-br from-[#f58412] to-[#111827] p-5 shadow-2xl shadow-black/40">
          <div className="flex items-start justify-between gap-4">
            <div>
              <p className="text-xs font-black uppercase tracking-[0.22em] text-white/75">VitAlGuard</p>
              <h1 className="mt-2 text-3xl font-black leading-tight">{workerName}</h1>
              <p className="mt-1 text-sm font-bold text-white/80">{role} ID Card</p>
            </div>
            <div className="rounded-full border border-white/25 bg-white/15 px-3 py-1 text-xs font-black">
              VERIFIED
            </div>
          </div>

          <dl className="mt-8 grid grid-cols-2 gap-3 text-sm">
            <Info label="사원번호" value={employeeId} />
            <Info label="부서" value={payload.department} />
            <Info label="직급" value={payload.rank} />
            <Info label="직책" value={payload.jobTitle} />
            <Info label="작업구역" value={payload.workZone} />
            <Info label="현장명" value={payload.siteName} />
            <Info label="입사일" value={payload.hireDate} />
            <Info label="만료일" value={payload.expiryDate} />
          </dl>

          <div className="mt-5 rounded-2xl bg-black/35 p-4">
          <p className="text-xs font-bold uppercase tracking-[0.18em] text-white/55">Terminal / cafeteria</p>
            <p className="mt-1 font-mono text-lg font-black">{barcodeValue}</p>
          </div>
        </div>

        <div className="mt-5 grid grid-cols-2 gap-3">
          <AttendanceForm token={token ?? ""} action="clock-in" label="출근 기록" />
          <AttendanceForm token={token ?? ""} action="clock-out" label="퇴근 기록" />
        </div>

        <p className="mt-5 rounded-2xl border border-white/10 bg-white/[0.04] p-4 text-xs leading-5 text-white/60">
          QR코드와 바코드는 같은 검증 토큰을 담고 있어 ID카드 확인, 출퇴근 기록, 현장 단말 식별,
          구내식당 결제 식별에 함께 사용할 수 있습니다.
        </p>
      </section>
    </main>
  );
}

function Info({ label, value }: { label: string; value?: string }) {
  return (
    <div className="rounded-2xl bg-white/12 p-3">
      <dt className="text-[11px] font-black uppercase tracking-[0.14em] text-white/55">{label}</dt>
      <dd className="mt-1 min-h-5 text-sm font-bold text-white">{value?.trim() || "--"}</dd>
    </div>
  );
}

function AttendanceForm({
  token,
  action,
  label,
}: {
  token: string;
  action: "clock-in" | "clock-out";
  label: string;
}) {
  return (
    <form action="/api/attendance/scan" method="post">
      <input type="hidden" name="token" value={token} />
      <input type="hidden" name="action" value={action} />
      <button
        className="h-13 w-full rounded-2xl bg-white px-4 py-3 text-sm font-black text-zinc-950 shadow-lg shadow-black/25"
        type="submit"
      >
        {label}
      </button>
    </form>
  );
}

function firstValue(value: string | string[] | undefined) {
  return Array.isArray(value) ? value[0] : value;
}
