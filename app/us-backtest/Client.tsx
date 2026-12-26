"use client";

import { useState } from "react";
import { Section } from "@/components/ui";
import { signClass } from "@/lib/format";
import detail from "./detail.json";

type SoldRow = [string, string, string, number, string]; // code, 매수일, 매도일, 수익률%, 사유
type HeldRow = [string, string, number | null, number | null];  // code, 매수일, 평가%, 비중%

const NAMES = detail.names as Record<string, string>;
const MDETAIL = detail.mdetail as unknown as Record<string, { sold: SoldRow[]; held: HeldRow[]; cash?: number | null }>;
const YDETAIL = detail.ydetail as unknown as Record<string, { sold: SoldRow[]; held: HeldRow[]; cash?: number | null }>;

// iret/imdd = S&P500 동일 규칙(부분연도 반영, 연중 고점 대비 MDD)
type YRow = { year: number; ret: number; mdd: number; iret: number | null; imdd: number | null; n: number; win: number; avg: number };
// [2026-12-27] 아래 두 상수는 예비값(7월 판)이다 — 정본은 detail.json 의 yearly · monthly(주간 생성기가 쓴다).
const YEARLY_FALLBACK: YRow[] = [
  { year: 2016, ret: -2.5, mdd: -2.8, iret: 9.5, imdd: -8.8, n: 5, win: 20, avg: -5.9 },
  { year: 2017, ret: 21.9, mdd: -8.3, iret: 19.4, imdd: -2.3, n: 22, win: 45, avg: 7.0 },
  { year: 2018, ret: 9.1, mdd: -7.3, iret: -7.0, imdd: -17.5, n: 27, win: 48, avg: 7.9 },
  { year: 2019, ret: 5.7, mdd: -3.0, iret: 30.3, imdd: -6.6, n: 14, win: 64, avg: 2.2 },
  { year: 2020, ret: 9.9, mdd: -6.9, iret: 14.3, imdd: -31.8, n: 34, win: 38, avg: 2.1 },
  { year: 2021, ret: -5.9, mdd: -16.1, iret: 28.7, imdd: -3.9, n: 43, win: 26, avg: 0.9 },
  { year: 2022, ret: -4.0, mdd: -8.9, iret: -19.4, imdd: -23.4, n: 32, win: 28, avg: -0.7 },
  { year: 2023, ret: 1.6, mdd: -4.2, iret: 24.2, imdd: -10.1, n: 14, win: 29, avg: -1.8 },
  { year: 2024, ret: 11.6, mdd: -9.9, iret: 25.2, imdd: -5.5, n: 33, win: 36, avg: 3.8 },
  { year: 2025, ret: 42.7, mdd: -9.5, iret: 16.1, imdd: -17.0, n: 33, win: 36, avg: 1.7 },
  { year: 2026, ret: 34.0, mdd: -9.1, iret: 6.1, imdd: -8.6, n: 32, win: 56, avg: 25.9 },
];

const MONTHLY_FALLBACK: Record<string, Record<number, number>> = {
  "2016": { 1: 0.0, 2: 0.0, 3: 0.0, 4: 0.3, 5: -1.7, 6: -0.1, 7: 0.7, 8: -0.3, 9: -0.5, 10: -0.6, 11: -0.0, 12: -0.2 },
  "2017": { 1: 1.4, 2: -0.3, 3: 2.1, 4: 1.5, 5: 3.3, 6: -6.4, 7: 3.9, 8: 2.6, 9: 6.4, 10: 2.7, 11: 10.3, 12: -6.3 },
  "2018": { 1: 9.6, 2: -2.3, 3: -3.3, 4: -0.5, 5: 2.3, 6: 1.1, 7: -0.4, 8: 6.3, 9: 2.3, 10: -5.4, 11: 0.0, 12: 0.0 },
  "2019": { 1: 0.1, 2: 2.0, 3: 0.4, 4: -1.1, 5: -0.2, 6: 1.6, 7: 3.7, 8: -0.9, 9: -1.2, 10: 0.1, 11: -0.6, 12: 1.7 },
  "2020": { 1: 0.4, 2: -3.1, 3: -0.6, 4: 0.4, 5: 0.3, 6: 1.2, 7: 6.5, 8: 3.3, 9: -4.0, 10: 0.3, 11: 1.1, 12: 4.2 },
  "2021": { 1: 7.0, 2: -2.5, 3: -2.5, 4: -0.3, 5: -1.1, 6: 0.4, 7: -2.9, 8: 2.1, 9: -0.6, 10: 2.2, 11: -2.4, 12: -4.7 },
  "2022": { 1: -2.0, 2: 0.2, 3: 5.9, 4: -2.4, 5: 1.3, 6: -5.6, 7: 1.9, 8: 2.6, 9: -3.7, 10: 1.3, 11: -0.1, 12: -2.9 },
  "2023": { 1: 0.7, 2: -1.2, 3: 0.0, 4: 0.0, 5: -0.0, 6: 2.2, 7: 0.6, 8: -2.3, 9: -0.5, 10: -1.4, 11: 2.6, 12: 1.0 },
  "2024": { 1: -3.4, 2: 3.4, 3: 14.4, 4: -8.9, 5: 1.8, 6: -1.1, 7: 0.3, 8: 1.3, 9: -0.0, 10: 1.1, 11: 6.7, 12: -2.8 },
  "2025": { 1: -0.1, 2: -0.8, 3: -0.3, 4: -0.7, 5: -0.7, 6: 2.1, 7: 4.5, 8: 6.7, 9: 9.1, 10: 14.6, 11: -3.0, 12: 6.1 },
  "2026": { 1: 14.4, 2: 7.8, 3: -0.7, 4: 4.9, 5: 6.5, 6: -2.0 },
};

// [2026-12-27] 생성 파일이 정본 — 화면에 숫자를 박아 두면 주간 갱신이 닿지 않는다(6월에서 멈춘 사고).
//   지수 칸이 비면(지수 수집 실패) 같은 해 예비값을 쓴다. 생성 파일에 표가 없으면 예비값 전체를 쓴다.
const GEN = detail as unknown as { meta?: { end?: string }; monthly?: Record<string, number>; yearly?: YRow[] };
const YEARLY: YRow[] = GEN.yearly?.length
  ? GEN.yearly.map((r) => {
      const f = YEARLY_FALLBACK.find((x) => x.year === r.year);
      return { ...r, iret: r.iret ?? f?.iret ?? null, imdd: r.imdd ?? f?.imdd ?? null };
    })
  : YEARLY_FALLBACK;
const MONTHLY: Record<string, Record<number, number>> = GEN.monthly
  ? Object.entries(GEN.monthly).reduce((acc, [ym, v]) => {
      const [y, mo] = ym.split("-");
      (acc[y] ??= {})[Number(mo)] = v;
      return acc;
    }, {} as Record<string, Record<number, number>>)
  : MONTHLY_FALLBACK;
const END_DAY = GEN.meta?.end ?? "2026-06-30";   // 자산곡선 마지막 날
const LAST_YEAR = END_DAY.slice(0, 4);

const TH = "px-2 py-1.5 text-right font-medium whitespace-nowrap";
const TD = "px-2 py-1.5 text-right whitespace-nowrap tnum";
const fmt = (n: number | null | undefined) =>
  n === null || n === undefined ? "—" : `${n > 0 ? "+" : ""}${n.toFixed(1)}`;
const nm = (code: string) => {
  const n = NAMES[code];
  if (!n) return code;
  const short = n.length > 10 ? n.slice(0, 10) + "…" : n;
  return `${short} (${code})`;
};

const dshort = (d: string, y?: string) => (y ? d.slice(5) : d);   // 연도 패널: 항상 MM-DD

function HeldTable({ rows, stripYear }: { rows: HeldRow[]; stripYear?: string }) {
  if (!rows.length) return <div className="text-xs text-muted">없음</div>;
  const wsum = rows.reduce((s, h) => s + (h[3] ?? 0), 0);
  return (
    <div className="max-h-80 overflow-auto">
      <table className="w-full text-xs text-muted">
        <thead>
          <tr className="border-b border-[var(--color-borderc)]">
            <th className="px-2 py-1 text-left font-medium">종목</th>
            <th className={TH}>매수일</th>
            <th className={TH}>평가 (%)</th>
            <th className={TH}>비중 (%)</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((h, i) => (
            <tr key={i} className="border-b border-[var(--color-borderc)] last:border-0">
              <td className="px-2 py-1 whitespace-nowrap">{nm(h[0])}</td>
              <td className={TD}>{dshort(h[1], stripYear)}</td>
              <td className={`${TD} ${signClass(h[2] ?? 0)}`}>{fmt(h[2])}</td>
              <td className={`${TD} font-medium`}>{h[3] === null ? "—" : h[3].toFixed(1)}</td>
            </tr>
          ))}
        </tbody>
        <tfoot>
          <tr className="border-t border-[var(--color-borderc)]">
            <td className="px-2 py-1 text-muted" colSpan={3}>표시 보유 합계</td>
            <td className={`${TD} font-medium`}>{wsum.toFixed(1)}</td>
          </tr>
        </tfoot>
      </table>
    </div>
  );
}

function SoldTable({ rows, stripYear }: { rows: SoldRow[]; stripYear?: string }) {
  if (!rows.length) return <div className="text-xs text-muted">없음</div>;
  return (
    <div className="max-h-80 overflow-auto">
      <table className="w-full text-xs text-muted">
        <thead>
          <tr className="border-b border-[var(--color-borderc)]">
            <th className="px-2 py-1 text-left font-medium">종목</th>
            <th className={TH}>매수일</th>
            <th className={TH}>매도일</th>
            <th className={TH}>수익률 (%)</th>
            <th className="px-2 py-1 text-left font-medium">사유</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((s, i) => (
            <tr key={i} className="border-b border-[var(--color-borderc)] last:border-0">
              <td className="px-2 py-1 whitespace-nowrap">{nm(s[0])}</td>
              <td className={TD}>{dshort(s[1], stripYear)}</td>
              <td className={TD}>{dshort(s[2], stripYear)}</td>
              <td className={`${TD} ${signClass(s[3])}`}>{fmt(s[3])}</td>
              <td className="px-2 py-1 whitespace-nowrap">{s[4]}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function CashLine({ cash }: { cash?: number | null }) {
  if (cash === undefined || cash === null) return null;
  return (
    <div className="mb-1 text-xs text-muted">
      기말 현금 비중: <span className="tnum font-medium">{cash.toFixed(1)}%</span>
      {cash < 0 && " (마진 차입 사용 중)"}
    </div>
  );
}

function DetailPanel({ title, d, variant, year }: { title: string; d: { sold: SoldRow[]; held: HeldRow[]; cash?: number | null }; variant: "month" | "year"; year?: string }) {
  const wins = d.sold.filter((s) => s[3] > 0);
  const losses = d.sold.filter((s) => s[3] <= 0);
  return (
    <div className="mt-3 rounded-xl border border-[var(--color-borderc)] bg-surface p-3">
      <div className="mb-2 text-sm font-bold text-accent">{title}</div>
      {variant === "month" ? (
        <div className="grid gap-4 md:grid-cols-2">
          <div>
            <div className="mb-1 text-xs font-medium text-muted">
              월말 보유 종목 ({d.held.length}) — 평가는 매수가 대비 월말 종가
            </div>
            <CashLine cash={d.cash} />
            <HeldTable rows={d.held} stripYear={year} />
          </div>
          <div>
            <div className="mb-1 text-xs font-medium text-muted">청산 거래 ({d.sold.length})</div>
            <SoldTable rows={d.sold} stripYear={year} />
          </div>
        </div>
      ) : (
        <>
          <div className="mb-1 text-xs font-medium text-muted">
            기말 보유 종목 ({d.held.length}) — 평가는 매수가 대비 기말 종가
          </div>
          <CashLine cash={d.cash} />
          <HeldTable rows={d.held} stripYear={year} />
          <div className="mt-3 grid gap-4 md:grid-cols-2">
            <div>
              <div className="mb-1 text-xs font-medium text-muted">수익 청산 ({wins.length})</div>
              <SoldTable rows={wins} stripYear={year} />
            </div>
            <div>
              <div className="mb-1 text-xs font-medium text-muted">손실 청산 ({losses.length})</div>
              <SoldTable rows={losses} stripYear={year} />
            </div>
          </div>
        </>
      )}
    </div>
  );
}

export default function UsBacktestClient() {
  const [selYear, setSelYear] = useState<string | null>(null);
  const [selMonth, setSelMonth] = useState<string | null>(null);
  const years = Object.keys(MONTHLY).sort().reverse();
  const yd = selYear ? YDETAIL[selYear] : null;
  const md = selMonth ? MDETAIL[selMonth] : null;

  return (
    <>
      <Section title="연도별 성과" sub={`연도를 클릭하면 그 해의 거래기록·연말 보유 현황. 2017·${LAST_YEAR}은 부분연도.`}>
        <div className="overflow-x-auto">
          <table className="w-full text-sm text-muted">
            <thead>
              <tr className="border-b border-[var(--color-borderc)] text-accent">
                <th className="px-2 py-1.5 text-left font-medium">연도</th>
                <th className={TH}>수익률 (%)</th>
                <th className={TH}>연중 MDD (%)</th>
                <th className={TH}>S&P500 (%)</th>
                <th className={TH}>지수 MDD (%)</th>
                <th className={TH}>거래수</th>
                <th className={TH}>승률 (%)</th>
                <th className={TH}>평균수익 (%)</th>
              </tr>
            </thead>
            <tbody>
              {[...YEARLY].reverse().map((y) => (
                <tr
                  key={y.year}
                  onClick={() => { setSelYear(selYear === String(y.year) ? null : String(y.year)); setSelMonth(null); }}
                  className={`cursor-pointer border-b border-[var(--color-borderc)] last:border-0 hover:bg-bg ${selYear === String(y.year) ? "bg-bg" : ""}`}
                >
                  <td className="px-2 py-1.5 font-medium text-accent">{y.year}</td>
                  <td className={`${TD} ${signClass(y.ret)}`}>{fmt(y.ret)}</td>
                  <td className={TD}>{y.mdd.toFixed(1)}</td>
                  <td className={`${TD} ${signClass(y.iret)}`}>{fmt(y.iret)}</td>
                  <td className={TD}>{y.imdd == null ? "—" : y.imdd.toFixed(1)}</td>
                  <td className={TD}>{y.n}</td>
                  <td className={TD}>{y.win}</td>
                  <td className={`${TD} ${signClass(y.avg)}`}>{fmt(y.avg)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {yd && selYear && (
          <DetailPanel variant="year" year={selYear} title={`${selYear}년 거래기록 · ${selYear === LAST_YEAR ? END_DAY : "연말"} 보유`} d={yd} />
        )}
      </Section>

      <Section title="월별 수익률 (%)" sub="월 수익률을 클릭하면 그 달의 매도 종목·월말 보유 현황. 월말 평가자산 기준.">
        <div className="overflow-x-auto">
          <table className="w-full text-sm text-muted">
            <thead>
              <tr className="border-b border-[var(--color-borderc)] text-accent">
                <th className="px-2 py-1.5 text-left font-medium">연도</th>
                {Array.from({ length: 12 }, (_, i) => (
                  <th key={i} className={TH}>{i + 1}월</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {years.map((y) => (
                <tr key={y} className="border-b border-[var(--color-borderc)] last:border-0">
                  <td className="px-2 py-1.5">{y}</td>
                  {Array.from({ length: 12 }, (_, i) => {
                    const v = MONTHLY[y][i + 1];
                    const key = `${y}-${String(i + 1).padStart(2, "0")}`;
                    const clickable = v !== undefined;
                    return (
                      <td
                        key={i}
                        onClick={() => { if (clickable) { setSelMonth(selMonth === key ? null : key); setSelYear(null); } }}
                        className={`${TD} ${v === undefined ? "" : signClass(v)} ${clickable ? "cursor-pointer hover:bg-bg" : ""} ${selMonth === key ? "bg-bg font-bold" : ""}`}
                      >
                        {fmt(v)}
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {md && selMonth && <DetailPanel variant="month" year={selMonth.slice(0, 4)} title={`${selMonth} 보유·청산`} d={md} />}
      </Section>
    </>
  );
}
