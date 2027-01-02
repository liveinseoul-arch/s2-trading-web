# -*- coding: utf-8 -*-
r"""★파킹 자산 가격 CSV 갱신 — run_eod.ps1 이 export_eod.py 「앞에서」 부른다 (2026-08-12)

[왜 필요한가] `export_eod.py` 의 `S2_CASH_PARK` 는 가격을
 `quant_infra/data/kr_bond_etf/<티커>_*.csv` 에서 읽는다.
 ⚠️★**DB 를 못 쓰는 이유** — `stock_cache*.db` 의 ETF 는 **2019-03-08 에서 끊긴다**
 (2019-03-11 수집 경로 전환 때 적재 필터가 ETF 를 배제. 생존편향과 같은 뿌리).

[설계 원칙] ★**실패해도 EOD 를 죽이지 않는다.**
 못 받으면 **기존 CSV 를 그대로 두고 rc=3 으로 끝낸다**(2027-01-02 · 종전 rc=0 은 로그 한 줄뿐이라 눈에 안 띄었다).
 `run_eod.ps1` 은 이 rc 를 `[RC]` 줄로 적기만 하고 멈추지 않는다.
 가격이 낡으면 `export_eod.py` 가 주문계획 note 에 경고를 붙인다(5일 초과).

[안전] ★기존 CSV 를 덮어쓰기 전에 **행이 줄지 않았는지** 확인한다.
 줄었으면 쓰지 않는다(부분 응답으로 이력을 날리는 것을 막는다).

[2027-01-02 수리 · 인계 #135] 네이버 차트(sise.nhn)가 한 번에 3,000건을 넘는 요청을 403 으로 거절한다
 (12-30 밤까지 됨 · 12-31 밤부터 0건). FDR 0.9.202 는 짧은 구간도 늘 6,000건을 달라고 해 0건이 된다.
 같은 네이버의 날짜 지정 주소(siseJson)로 받는다 — 겹치는 날의 값은 같다.
 시작일은 기존 CSV 의 첫 날짜다(있던 이력이 그대로 남는다).
 ★되돌리기 — `S2_PARK_DIRECT=0`(종전 FDR · 실패해도 rc=0)
"""
import io
import os
import sys

sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", line_buffering=True)

TK = os.environ.get("S2_CASH_PARK", "").strip()
DIR = os.environ.get("S2_CASH_PARK_DIR", r"c:\aifounders\quant_infra\data\kr_bond_etf")
START = "2014-01-01"
DIRECT = os.environ.get("S2_PARK_DIRECT", "1") == "1"
RC_FAIL = 3 if DIRECT else 0


def naver_daily(code, start, end, retries=3):
    """네이버 날짜 지정 주소로 일봉을 받는다 — FDR 과 같은 열 · 자료형. 못 받으면 예외."""
    import re
    import time

    import pandas as pd
    import requests
    for i in range(retries):
        try:
            r = requests.get("https://api.finance.naver.com/siseJson.naver", timeout=20, params={
                "symbol": code, "requestType": "1", "timeframe": "day",
                "startTime": start.strftime("%Y%m%d"), "endTime": end.strftime("%Y%m%d")})
            r.raise_for_status()
            rows = re.findall(r'\["(\d{8})"' + r",\s*([\d.]+)" * 5, r.text)
            if not rows:
                raise ValueError("0건")
            break
        except Exception:                        # noqa: BLE001
            if i == retries - 1:
                raise
            time.sleep(2 ** i)
    df = pd.read_csv(io.StringIO("\n".join("|".join(x) for x in rows)), sep="|", header=None,
                     dtype={0: str}, names=["Date", "Open", "High", "Low", "Close", "Volume"])
    df["Date"] = pd.to_datetime(df["Date"], format="%Y%m%d")
    df = df.set_index("Date").sort_index()
    df["Change"] = df["Close"].pct_change()
    return df

if not TK:
    print("  [park-price] S2_CASH_PARK 미설정 — skip")
    raise SystemExit(0)

try:
    import glob

    import pandas as pd

    hits = glob.glob(os.path.join(DIR, "%s_*.csv" % TK))
    if not hits:
        print("  ⚠️[park-price] %s 의 CSV 가 %s 에 없다 — skip" % (TK, DIR))
        raise SystemExit(0)
    path = hits[0]
    old = pd.read_csv(path)
    old["date"] = pd.to_datetime(old["date"])

    if DIRECT:
        new = naver_daily(TK, old["date"].min(), pd.Timestamp.now())
    else:
        import FinanceDataReader as fdr
        new = fdr.DataReader(TK, START)
    if new is None or not len(new):
        print("  ⚠️[park-price] FDR 빈 응답 — 기존 CSV 유지(%d행, %s)"
              % (len(old), str(old["date"].max())[:10]))
        raise SystemExit(RC_FAIL)
    new = new.reset_index()
    dc = new.columns[0]
    new = new.rename(columns={dc: "date"})
    new["date"] = pd.to_datetime(new["date"])
    new.columns = [str(c).lower() for c in new.columns]

    # ★행이 줄면 쓰지 않는다 — 부분 응답으로 이력을 날리지 않기 위해
    if len(new) < len(old):
        print("  ⚠️[park-price] 응답 %d행 < 기존 %d행 — ★쓰지 않는다(기존 유지)"
              % (len(new), len(old)))
        raise SystemExit(RC_FAIL)

    # ★★[2026-08-23 · CAND-2026-08-22-95 · 해달별님 승인] ★원자적 교체 + 사이드카
    #   ★결함 — 종전에는 `to_csv(path)` 로 ★직접 덮어썼다.
    #     ⚠️★쓰다 죽으면 ★반쯤 쓰인 CSV 가 남고, ★그것을 EOD 가 그대로 읽는다.
    #   ★형제 `update_crash_density.py:138-139` 는 ★이미 `os.replace` 를 쓴다 — ★맞춘다.
    #   ★사이드카 — ★언제·몇 행을 썼는지 ★만든 쪽이 알려 준다(§7-4b 교훈).
    import os as _os, json as _json, time as _time
    _tmp = str(path) + ".tmp"
    new.to_csv(_tmp, index=False, encoding="utf-8-sig")
    _os.replace(_tmp, path)                 # ★원자적 — 반쯤 쓰인 CSV 를 안 남긴다
    try:
        with open(str(path) + ".meta.json", "w", encoding="utf-8") as _f:
            _json.dump(dict(ts=_time.strftime("%Y-%m-%dT%H:%M:%S"), ticker=TK,
                            rows_old=int(len(old)), rows_new=int(len(new)),
                            last_date=str(new["date"].max())[:10]),
                       _f, ensure_ascii=False, indent=1)
    except Exception:                        # noqa: BLE001
        pass                                 # ★사이드카가 본 기능을 깨뜨리면 안 된다
    print("  [park-price] %s %d행 → %d행 · 최신 %s 종가 %s원"
          % (TK, len(old), len(new), str(new["date"].max())[:10],
             format(round(float(new["close"].iloc[-1])), ",")))
except SystemExit:
    raise
except Exception as e:
    # ★어떤 예외도 EOD 를 죽이지 않는다
    print("  ⚠️[park-price] 갱신 실패(%s: %s) — 기존 CSV 로 진행한다"
          % (type(e).__name__, str(e)[:80]))
    raise SystemExit(RC_FAIL)
