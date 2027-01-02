# [2026-08-16 랙 수리·추가] 인코딩 정정: 파일 선두에 UTF-8 BOM 추가.
#   수리 커밋 da3abef 가 이 파일을 「BOM 없는 UTF-8 + LF 전용」으로 재저장 → Windows PowerShell 5.1 이
#   CP949 로 오독, 「가드」처럼 잔여 선두바이트로 끝나는 주석이 뒤 LF 를 삼켜 다음 줄 $skipHours = 18 이
#   주석에 흡수돼 있었다(18시간 가드 무력화 · run_kr_perf_weekly.ps1 의 BT_MARKET 삼킴과 동일 기전).
#   BOM 이 있으면 PS 5.1 이 UTF-8 로 정독한다. CRLF 시절엔 CR 이 희생돼 무사고였다.
#   되돌리기: 선두 BOM(EF BB BF) 3바이트 제거 + 이 주석 블록 삭제. 단 되돌리면 위 오독이 재발한다. 끝.
# 매주 금요일 18:00 KST — KR + JP 데이터 갱신 + 부분 Supabase 동기화.
#
# 단계:
#   1) Rebuild_weekly_cache.py     : KR _bt_daily → _kr_weekly 재구성
#   2) 14_RS_KR_pykrx.py            : KR 종목·OHLCV·RS 임계값
#   3) 15_RS_JP_screen.py           : JP 종목·OHLCV  (2 와 병렬)
#   4) export_rs_weekly --market KR --full-universe
#   5) export_rs_weekly --market JP --full-universe
#   6) add_etfs --market KR         : ETF 재적재 (export 가 universe 전체 삭제)
#   7) classify_rs96_gemini --market KR --weeks 1
#   8) classify_rs96_gemini --market JP --weeks 1
#
# 한미일 통합 분류 (classify_global_themes) 는 US 데이터 준비 후 토 07:00 잡에서.
#
# 한국 시장 마감 15:30 KST, 일본 시장 마감 15:00 KST → 16:00 이후 안전.
# 권장 시각 18:00 KST (데이터 안정화 + 사용자 활동 시간대).
#
# 18시간 가드 — 같은 일과 내 재실행 방지.

$ErrorActionPreference = "Continue"
$root = (Get-Item $PSScriptRoot).Parent.Parent.FullName   # s2_method
Set-Location $root
$log = Join-Path $PSScriptRoot "rs_kr_jp.log"
# ★★[2026-11-08 · CAND-2026-10-26-32 · 해달별님 「착수」] 로그 인코딩 통일 — run_eod.ps1:6-30(S2_EOD_LOG_UTF8 · f914b46) 이식.
#   ⚠️문제 — 헤더 · Log 는 `Out-File -Encoding utf8`(UTF-8)인데 파이썬 출력은 `*>> $log` 로 붙고
#     PS5.1 의 `>>` 는 UTF-16LE 로 쓴다 ⇒ 한 파일에 두 인코딩. 파이썬 stdout 은 CP949 라 한글이 한 번 더 깨진다.
#   실측(2026-10-26) — NUL 비율 rs_kr_jp.log 46.8% · rs_us.log 43.7% · `[supabase-swap]` 이 UTF-8 단독 판독으로 0건(혼합 판독 8 · 4건).
#   세 줄 — (1) PYTHONIOENCODING 파이썬이 UTF-8 로 뱉게 (2) [Console]::OutputEncoding PS 가 UTF-8 로 읽게 (3) $PSDefaultParameterValues `*>>` 가 UTF-8 로 쓰게.
#   기본 on 근거 — 기록만 바꾸고 결정 경로를 안 건드린다(RS 파이프라인 파이썬 13개에 subprocess · stdout 인코딩 의존 0 · 2026-11-08 실측 · 선례 S2_EOD_LOG_UTF8).
#   되돌리기 — S2_RS_LOG_UTF8=0 한 줄(종전 동작 · 프로브로 로그 바이트 동일 확인).
#   ⚠️들여쓰기 의도 — 줄 시작 $env: 개수(ENV_CARD 검산)가 안 바뀌게(선례와 같다).
#   ⚠️JP 체인은 별 Job(별 프로세스)이라 그 스크립트블록에 같은 블록을 따로 둔다 — env 는 상속되나 Console 인코딩 · $PSDefaultParameterValues 는 상속되지 않는다.
#   ⚠️이미 쌓인 로그는 혼합 상태로 남는다 — 앞으로만 고친다(옛 구간 판독은 check_docs 검사 52).
if ($env:S2_RS_LOG_UTF8 -ne "0") {
    $env:PYTHONIOENCODING = "utf-8"
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $PSDefaultParameterValues['Out-File:Encoding'] = 'utf8'
}
$qb  = "C:\quantBacktest"
$env:BT_OUTPUT_DIR = "$qb\screen"

# ★★★[2026-09-05 · CAND-2026-09-05-1 · 해달별님 승인] RS_MCAP_ROLL — KR 시총 게이트 수리.
#   ⚠️★결함 — export_rs_weekly.py 의 KR 시총이 `shares_out[그 시점] x close[그 주차]` 인데
#     `_kr_weekly_cache.pkl` 의 close 는 ★수정주가(현재 스케일)이고 shares_out 은 ★그 시점
#     주식수(과거 스케일)다. ★한쪽만 조정된 두 값을 곱한다(DATA_SPEC §2-b).
#   ★실측 — 삼성전자 2018-04-27 = 128,386,494 x 53,000 = ★6.8조 (실제 ★332.6조 · ★48.9배).
#     게이트 판정 뒤집힘 ★17,460건 = 6.92%(113주차 x 252,333 종목-주차 · 익스포터 실경로).
#   ★정본 = mktcap[스냅샷] x (close[주차] / close[스냅샷]) — 캐시의 mktcap 은 KRX 원본이라 정확하다.
#   ★관문 — off 재현 ★비트동일(sha256 d816ffb8604ac34f · 4,474,801 bytes) ·
#     원장 차이 ★rs96 265 → 266 · ★공통 261(98.5%) · 이탈 4 · 진입 5.
#   ⚠️★성과가 아니라 ★무결성 근거로 켠다 — ΔCAGR 을 인용하지 말 것.
#   ★되돌리기 — 아래 한 줄을 "0" 으로 두거나 지운다.
$env:RS_MCAP_ROLL = "1"
# ★★[2026-08-24 · CAND-2026-08-24-221 · 해달별님 승인 「(가) 켠다」] RS 임계값 표 ★행 지문.
#   ★무엇을 — 표에 새 주차를 넣을 때 ★그 행이 ★어느 밑판(_kr_weekly_cache.pkl)으로 ·
#     ★어느 라이터로 계산됐는지를 `DataFrame.attrs['_row_fp']` 에 남긴다.
#   ★왜 — 이 pkl 은 ★주차별 증분 누적본이라 행마다 밑판이 다른데, 지금은 ★저장 행의
#     50.5%만 잔존 백업으로 역산되고 ★49.5%는 영구 불명이다.
#   ⚠️★★라이터가 ★둘이다 — 금 `14_RS_KR_pykrx.py`(태그 `k14` · 상폐 ★포함) ·
#     토 `17_88_cmp_sf1.py`(태그 `s17` · 상폐 ★제외). ★밑판 파일이 같아 지문 값만으로는
#     구별이 안 되므로 ★태그를 붙였다(CAND-2026-08-22-110 이중 라이터·이중 모집단).
#   ★계산 무변경 — `.values` 가 attrs 유무와 완전 동일함을 실측 확인(np.array_equal) ·
#     off재현 파일해시 일치 · pandas 2.3.3 <-> 3.0.3 교차 읽기 양방향 확인.
#   ★되돌리기 — 아래 1줄 삭제(기본 0 = 지문 안 남김 = 종전 동작).
$env:BT_RS_ROW_FP = "1"
# [2026-08-25 해달별님 승인 「켜기」] RS 오분류 가드 2종 — 17_88_cmp_sf1.py:1668·1725.
#   BT_DELIST_SPAC_FIX(CAND-2026-08-24-211) — 폐지사유 '스팩소멸합병' 2행을 상폐사전에서 뺀다.
#   BT_DELIST_SUFFIX_FIX(CAND-2026-08-24-212) — 사전 키 suffix 교정 + 현재거래중 가드(신규차단 0/8 확인).
#   ★둘 다 off재현 검증 완료(§ RS_UNIVERSE_SUFFIXFIX_ROWGUARD_2026-08-24.md) · 되돌리기 = 아래 2줄 삭제.
$env:BT_DELIST_SPAC_FIX = "1"
$env:BT_DELIST_SUFFIX_FIX = "1"
# [2026-08-26 해달별님 승인 「통합패치 적용해 -23-910·-24-210 둘 다 켠다」] — 17_88_cmp_sf1.py:1677.
#   BT_DELIST_TRANSFER_FIX(CAND-2026-08-23-910/CAND-2026-08-24-210) — 이전상장 구표기
#   '증권거래소 상장'(21행)·'한국증권거래소 상장'(5행)·'코스닥시장 상장'(4행)을 transfer_mask 에 추가.
#   살아 있는데 상폐로 오분류돼 차단되던 19종목(예: HD한국조선해양·NCSOFT·이수페타시스·코웨이)이
#   해제된다 · 034300(신세계건설·2025-02-24 진짜상폐)은 :1687 행가드가 보존(회귀 아님, 검증 완료).
#   off재현 해시 2026-08-24 참조값과 비트동일 재확인(archive/_2026-08-26_transfer_fix_enable_verify.py)
#   · 되돌리기 = 아래 1줄 삭제.
$env:BT_DELIST_TRANSFER_FIX = "1"
# [2026-08-28 해달별님 승인 「point-in-time 통일 게이트를 켠다」] — CAND-2026-08-22-110 이중
#   라이터·이중 모집단(금 14_RS_KR_pykrx.py=상폐 항상포함 · 토 17_88_cmp_sf1.py=상폐 전기간제외)
#   충돌을 해소한다. run_kr_perf_weekly.ps1(토)에도 같은 줄이 들어가 있다 — 반드시 짝으로 유지할 것
#   (한쪽만 켜면 오히려 더 갈라진다). 캐시충돌방지 설계상 자동으로 별도 파일
#   (kr_screen_rs_table_pitdel.pkl)에 쓰게 돼 두 라이터가 그 새 파일 위에서 통일된다.
#   ★off재현 검증 — 이 줄을 빼면 기존 동작(kr_screen_rs_table.pkl 그대로)과 완전히 같다.
#   되돌리기: 아래 1줄 삭제.
$env:BT_RS_PCTILE_PIT_DELIST = "1"

# ★★★[2026-09-14 · CAND-2026-09-14-4 · ★해달별님 승인] 단계별 치명도 분리 ★개방.
#   ⚠️★실측 사고(2026-09-12 01:06) — 7단계 테마 분류가 Gemini 429(monthly spending cap)로
#     exit=1 을 내자 ★잡 전체가 [ABORT] 로 중단됐다. ★앞 단계는 전부 성공했는데(ETF 2,632건 적재)
#     ★테마 라벨만 못 붙이고 ★잡이 죽었다. ⚠️주간 잡이라 ★다음 실행 09-18 = ★6일 공백.
#   ★이 줄이 켜지면 ★`-NonFatal` 이 붙은 단계(현재 ★7 classify KR ★하나뿐)는
#     ★실패해도 ★알림만 내보내고 ★잡을 계속한다. ★수집·계산 단계는 ★그대로 치명이다.
#   ⚠️★★2026-08-16 「전체 패키지」를 ★뒤집는 것이 아니다 — ★그 규칙의 표적은
#     ★「데이터가 안 들어왔는데 ★조용히 끝나는 것」이고 ★7단계는 ★라벨링이다.
#     ★★알림은 ★그대로 나간다(★침묵하지 않는다).
#   ★★되돌리기 — ★이 한 줄을 지운다(기본 미설정 = ★종전 비트동일).
#   근거: quant_infra/2026-09/SUMMARY_2026-09-14.md §①1-b · 커밋 61aea70
$env:RS_STAGE_NONFATAL = "1"

# ★★[2026-10-27 채택 · 해달별님 「권고대로」 · CAND-2026-10-26-19] ★ABORT 경로의 JP 실패 전파
#   ★결함 — 메인 합류 경로(:365)에는 $jpFail 판정이 있는데 FinishJP 함수에는 없어
#     ★KR 이 ABORT 하면 JP 가 실패해도 로그 병합만 하고 조용히 지나갔다(침묵 실패).
#   ⚠️★코드는 -eq "1" 만 본다 — "on"·"true"·"yes" 는 안 먹는다. 정확히 "1".
#   ⚠️★외부 전송 — 켜면 Notify 로 텔레그램 1건이 늘어난다(KR ABORT ★그리고 JP FAIL 인 날에만).
#     ★그래서 §4-6 「그래도 언제나 묻는 것」이었고 2026-10-27 에 결재받았다.
#   ★코드 기본값은 off 로 남긴다 — 뒤집으면 모든 호출자의 기본 동작이 한꺼번에 바뀌고
#     ★그것이 §0-5b 가 경고하는 「대조 팔이 처치군이 되는」 모양이다.
#   ★★되돌리기 — 이 한 줄을 "0" 으로 두거나 지운다(기본 미설정 = 종전 비트동일).
#   근거: quant_infra/2026-10/R12_laneD_2026-10-26.md §0-3 ①
$env:RS_JP_FAIL_ON_ABORT = "1"

# 절대경로 사용 — Start-Job 은 새 세션에서 시작되어 부모의 CWD 를 상속하지 않는다.
# (상대경로였을 때 JP 잡이 ~\Documents 기준으로 풀려 매번 즉시 실패했음: 2026-07-17 확인)
$silent = Join-Path $root "s2-trading-web\scripts\silent_run.py"

function Log($m) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" | Out-File -Append -Encoding utf8 $log
}

function RunPy($label, [string[]]$pyArgs) {
    Log "[$label] start  ($($pyArgs -join ' '))"
    try {
        & C:\Python314\python.exe @pyArgs *>> $log
        Log "[$label] done (exit=$LASTEXITCODE)"
    } catch {
        Log "[$label] FAILED: $_"
    }
}

# [2026-08-16 랙 수리] 침묵 실패 관문 — KR 체인 각 단계 exit≠0 → 즉시 중단 + 텔레그램 RS 채널 알림.
#   4주간(07-25 – 08-15) Rebuild 가 매주 즉사했는데 잡은 exit 0 완주라 무감지였다
#   (근거: quant_infra/2026-08/RS_LEDGER_LAG_2026-08-16.md §0 「침묵 요인」).
#   ⚠️중단 시 병렬 JP 잡도 함께 종료된다(즉시 중단 사양 — 알림을 받으면 수동 재실행).
#   승인: 해달별님 2026-08-16 「전체 패키지」
#   되돌리기: 이 블록(변수 2개 · 함수 2개)을 삭제하고, KR 체인의 RunPyGate 호출을 구 RunPy 로 복원.
$venvPy = "C:\quantBacktest\venv\Scripts\python.exe"

# ★★★[2026-09-12 · CAND-2026-09-12-2 · 해달별님 승인] RS_EXPORT_PY — KR export 인터프리터 통일.
#   ⚠★결함 — 시총 캐시 `_bt_mktcap_cache_kr.pkl` 이 2026-09-05 08:52 에 pandas 3.0.3 으로
#     재저장돼 C:\Python314(pandas 2.3.3)가 NotImplementedError 로 못 읽는다.
#     `load_mktcap_cache` 가 예외를 삼키고 빈 dict 를 돌려 ★시총 게이트가 전 종목을 탈락시킨다
#     → top96 56주 전부 0건 → 「적재할 row 없음」 가드로 Supabase 생략 → ★exit=0 (★조용한 실패).
#   ★실측(2026-09-12) — 시총 캐시 0개/top96 0건(2.3.3) 대 ★3,358개/top96 3,410건(3.0.3).
#   ★쓰는 쪽(0·1단계 venv 3.0.3)과 읽는 쪽(4·6단계)의 pandas 가 달랐던 것이 뿌리다.
#   ★되돌리기 — RS_EXPORT_PY=legacy 한 줄(종전 C:\Python314 사용).
#   ⚠★2단계(14_RS_KR)·7단계(classify)는 그대로 둔다 — 그 둘은 이 캐시를 안 읽고
#     7단계는 venv 에 google-genai 유무가 미검증이다.
$rsExportPy = if ($env:RS_EXPORT_PY -eq "legacy") { "C:\Python314\python.exe" } else { $venvPy }
$notifyPy = Join-Path $root "s2-trading-web\scripts\notify_rs_telegram.py"
function Notify($msg) {
    try { & $venvPy $notifyPy $msg *>> $log } catch { Log "[notify] FAILED: $_" }
}
# ★★★[2026-09-14 신설 · CAND-2026-09-14-4] 단계별 치명도 분리 — RS_STAGE_NONFATAL
#   ⚠️★실측 사고(2026-09-12 01:06) — 7단계 테마 분류가 Gemini 429(monthly spending cap)로
#     exit=1 을 내자 ★잡 전체가 [ABORT] 로 중단됐다. ★그런데 앞 단계는 전부 성공했다 —
#     ETF 행 ★2,632건 적재 완료 · 분포 캐시 56개. ★즉 RS 값·순위는 들어왔고
#     ★테마 라벨만 빠졌는데 ★잡이 죽었다. ⚠️주간 잡이라 다음 실행이 09-18 = ★6일 공백.
#   ★★설계 — 단계마다 치명도가 다르다:
#     ★수집·계산(0·1·2·4·6) = ★치명. 데이터가 안 들어오면 뒤가 전부 틀린다.
#     ★표시용 부가(7 classify) = ★비치명. 라벨이 없어도 RS 값은 쓸 수 있다.
#   ⚠️★★2026-08-16 「전체 패키지」(전 단계 관문화 · 침묵 실패 차단)를 ★뒤집는 것이 아니다 —
#     ★그 규칙의 표적은 ★「데이터가 안 들어왔는데 조용히 끝나는 것」이고,
#     ★7단계는 ★데이터가 들어온 뒤의 ★라벨링이다. ★알림은 ★그대로 나간다(침묵하지 않는다).
#   ★★기본 off("0"이 아닐 때만 작동) → ★안 켜면 ★종전과 비트 동일이다.
#   ★되돌리기 — RS_STAGE_NONFATAL 을 지우거나 0 으로.
# -- [2026-09-26 신설 · CAND-2026-09-26-1] ★KR 이 중단돼도 ★JP 는 끝까지 살린다 ------
#   ⚠️★★실측 사고(2026-09-25 17:11) — ★KR 1단계가 28초 만에 ABORT 하면서
#     ★`exit 1` 로 부모가 죽었고, ★병렬로 띄운 JP 잡이 ★함께 죽었다(done 줄 0개).
#     ★JP 는 그 주 목·금이 거래일이라 ★데이터가 멀쩡했는데 ★한 주를 통째로 잃었다.
#   ★★이것은 이 파일의 설계 의도와 정면으로 어긋난다 — ★:219 주석이
#     「JP 가 KR 완료를 기다려 ★KR 이 실패하면 JP 까지 막혔다 → 2026-07-17 수정」이라 적혀 있다.
#     ★병렬로 만든 이유가 ★바로 이 사고를 막으려던 것인데 ★ABORT 경로가 그것을 무효화했다.
#   ★되돌리기 — $env:RS_JP_SURVIVE_KR_ABORT='0' (구 동작 = KR 중단 시 JP 도 함께 죽는다)
function FinishJP {
    if ($env:RS_JP_SURVIVE_KR_ABORT -eq "0") { return }
    if (-not $script:jobJP) { return }
    Log "[JP chain] ★KR 중단 — ★JP 잡은 기다렸다 마무리한다(JP 는 KR 과 독립이다)"
    Wait-Job -Job $script:jobJP -Timeout 3600 | Out-Null
    Log "[JP chain] done (job state=$($script:jobJP.State))"
    Remove-Job -Job $script:jobJP -Force -ErrorAction SilentlyContinue
    # ── ★★[2026-10-26 신설 · CAND-2026-10-25-17] ★ABORT 경로에서도 ★JP 실패를 ★FAIL 로 찍는다 ──
    #   ⚠️★★결함 — ★메인 합류 경로(:365)에는 `$jpFail` 판정이 ★있는데 ★이 함수에는 ★없었다.
    #     ★즉 ★KR 이 ABORT 하면 ★JP 가 ★실패해도 ★로그 병합만 하고 ★조용히 지나갔다.
    #     ★부모 exit 1 은 ★KR 사유라 ★JP 실패는 ★어디에도 안 남는다(★침묵 실패).
    #   ★★기본 off("1" 일 때만 작동) → ★안 켜면 ★종전과 비트 동일이다.
    #   ★판정 사양은 ★메인 경로(:365-372)와 ★똑같다 — `done (exit≠0)` 또는 `FAILED:`.
    #   ★되돌리기 — $env:RS_JP_FAIL_ON_ABORT 를 지우거나 0 으로.
    $jpFail = $false
    if ($script:logJP -and (Test-Path $script:logJP)) {
        "--- $script:logJP (★KR 중단 후 JP 마무리) ---" | Out-File -Append -Encoding utf8 $log
        Get-Content $script:logJP -Encoding utf8 | Out-File -Append -Encoding utf8 $log
        if ($env:RS_JP_FAIL_ON_ABORT -eq "1") {
            $jpLines = Get-Content $script:logJP -Encoding utf8
            $jpBad = $jpLines | Select-String -Pattern 'done \(exit=(-?\d+)\)' | Where-Object { $_.Matches[0].Groups[1].Value -ne '0' }
            if ($jpBad -or ($jpLines | Select-String -SimpleMatch 'FAILED:')) { $jpFail = $true }
        }
        Remove-Item $script:logJP -Force -ErrorAction SilentlyContinue
    }
    $script:jobJP = $null
    if ($jpFail) {
        Log "[JP chain] 단계 실패 감지 (KR 중단 경로) — 텔레그램 알림 (부모는 KR 사유로 exit 1)"
        Notify "[rs_kr_jp] JP 체인 단계 실패 감지 (KR 중단 경로) — 로그: rs_kr_jp.log"
        Log "===== rs_kr_jp done (JP FAIL · KR ABORT) ====="
    }
}

function RunPyGate($label, $exe, [string[]]$pyArgs, [switch]$NonFatal) {
    Log "[$label] start  ($exe $($pyArgs -join ' '))"
    try {
        & $exe @pyArgs *>> $log
    } catch {
        Log "[$label] FAILED: $_"
        Notify "[rs_kr_jp] $label 단계 예외 — 잡 중단. 로그: rs_kr_jp.log"
        FinishJP        # ★[2026-09-26] KR 중단이어도 JP 는 살린다
        exit 1
    }
    Log "[$label] done (exit=$LASTEXITCODE)"
    if ($LASTEXITCODE -ne 0) {
        if ($NonFatal -and $env:RS_STAGE_NONFATAL -eq "1") {
            # ★비치명 단계 — 실패를 ★알리되 ★잡은 계속한다(앞 단계 산출을 살린다)
            Log "[WARN-NONFATAL] $label exit=$LASTEXITCODE — ★비치명 단계라 계속 진행(RS_STAGE_NONFATAL=1)"
            Notify "[rs_kr_jp] $label 단계 실패(exit=$LASTEXITCODE) — ★비치명이라 잡은 계속했다. 로그: rs_kr_jp.log"
            return
        }
        Log "[ABORT] $label exit=$LASTEXITCODE — 중단 + 텔레그램 알림"
        Notify "[rs_kr_jp] $label 단계 실패(exit=$LASTEXITCODE) — 잡 중단. 로그: rs_kr_jp.log"
        FinishJP        # ★[2026-09-26] KR 중단이어도 JP 는 살린다
        exit 1
    }
}
# [2026-08-16 랙 수리] 끝

function StartPyJob($label, [string[]]$pyArgs, $jobLog) {
    Log "[$label] start (job)  ($($pyArgs -join ' ')) → $jobLog"
    # $wd 를 명시 전달 후 Set-Location — Start-Job 은 CWD 를 상속하지 않으므로
    # 스크립트 내부의 상대경로(캐시·설정 파일 등)도 부모와 동일하게 풀리도록 맞춘다.
    Start-Job -Name $label -ScriptBlock {
        param($args2, $jobLog2, $wd)
        Set-Location $wd
        $env:BT_OUTPUT_DIR = "C:\quantBacktest\screen"
        try { & C:\Python314\python.exe @args2 *>> $jobLog2 } catch { "FAILED: $_" | Out-File -Append -Encoding utf8 $jobLog2 }
    } -ArgumentList (,$pyArgs), $jobLog, $root
}

"`n===== $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') rs_kr_jp start =====" | Out-File -Append -Encoding utf8 $log

# 18시간 가드
# ── ★[2026-11-05 신설 · CAND-2026-11-05-1 · OBS-2026-10-26-31] KR ABORT 줄을 「완료」로 읽지 않는다 ──
#   ⚠️결함 — RS_JP_FAIL_ON_ABORT=1 이면 FinishJP 가 「rs_kr_jp done (JP FAIL · KR ABORT)」를 쓰는데
#     이 가드가 그 줄을 「완료」로 읽어 18시간 안 수동 재실행이 [SKIP] + exit 0 이 됐다(KR 은 끝나지 않았다).
#   RS_SKIP_GUARD_STRICT=1 이면 「KR ABORT」 가 든 done 줄을 건너뛴다. 그 밖의 done 줄은 종전 그대로.
#   ★되돌리기 — 아래 env 한 줄을 "0" 으로 두거나 지운다(미설정 = 종전 비트동일).
$env:RS_SKIP_GUARD_STRICT = "1"
$skipHours = 18
if (Test-Path $log) {
    $lastDone = (Get-Content $log -ErrorAction SilentlyContinue) | Select-String -Pattern "rs_kr_jp done" -SimpleMatch |
        Where-Object { $env:RS_SKIP_GUARD_STRICT -ne "1" -or $_.Line -notmatch 'KR ABORT' } | Select-Object -Last 1
    if ($lastDone) {
        $tsText = $lastDone.Line.Substring(0, 19)
        try {
            $lastTs = [DateTime]::ParseExact($tsText, "yyyy-MM-dd HH:mm:ss", $null)
            $age = (Get-Date) - $lastTs
            if ($age.TotalHours -lt $skipHours) {
                Log "[SKIP] 마지막 실행 $($lastTs) ($([int]$age.TotalHours)h 전) → 건너뜀"
                "===== rs_kr_jp skipped =====" | Out-File -Append -Encoding utf8 $log
                exit 0
            }
        } catch { }
    }
}

# JP 스크리닝 (15_RS_JP) 은 KR 과 독립 — 1 단계와 병렬 시작.
$logJP = Join-Path $PSScriptRoot "rs_kr_jp_jp.log"
# -- [2026-09-18 오탐 수리 · CAND-2026-09-18-3] 런 시작 시 직전 JP 잡 로그를 비운다 ------
#   ★기제 - 이 파일의 삭제(Remove-Item $logJP)가 ★마지막 병합 단계에만 있어서,
#   ★런이 완주 전에 죽으면 잡 로그가 살아남고 ★다음 런이 그 옛 done(exit!=0) 줄을
#   ★그대로 스캔해 ($jpFail) ★영구히 JP FAIL 로 찍혔다.
#   ★실측 - 09-12 05:50 런이 Gemini spend cap 으로 죽으며 남긴 [8 classify JP] done (exit=1)
#          한 줄이 ★6일 뒤 09-18 17:11 런을 rc=1 로 만들었다. ★그날 JP 3단계는 전부 exit=0.
#   ★잔해는 지우지 않고 메인 로그에 보존한 뒤 비운다(증거 손실 0).
#   ★되돌리기 = $env:RS_JP_LOG_RESET="0"  (구 동작 = 시작 시 안 지움)
if ($env:RS_JP_LOG_RESET -ne "0") {
    if (Test-Path $logJP) {
        Log "[JP chain] ★직전 런의 JP 로그가 남아 있다(완주 전 종료) - 아래에 보존하고 새로 시작"
        "--- $logJP (★직전 런 잔해 · RS_JP_LOG_RESET) ---" | Out-File -Append -Encoding utf8 $log
        Get-Content $logJP -Encoding utf8 | Out-File -Append -Encoding utf8 $log
        Remove-Item $logJP -Force -ErrorAction SilentlyContinue
    }
}
# ── JP 체인 전체를 하나의 잡으로 (스크리닝 → export → 분류) ────────────
# JP 는 KR 과 데이터·스크리닝·적재가 완전히 독립이다. Supabase 삭제도 market 단위로
# 격리되어(`?market=eq.KR` / `?market=eq.JP`) KR export 와 행이 겹치지 않으므로
# 안전하게 병렬 실행 가능. (이전 구조는 JP export 가 KR 완료를 기다려, KR 이 지연·실패하면
#  JP 웹 갱신까지 함께 막혔음 — 2026-07-17 수정)
$jobJP = Start-Job -Name "JP chain" -ScriptBlock {
    param($wd, $silent2, $qb2, $jobLog2, $gmodel)
    Set-Location $wd
    # ★★[2026-11-08 · CAND-2026-10-26-32] 로그 인코딩 통일 — 메인 블록(파일 머리 $log 바로 아래)과 같다.
    #   별 프로세스라 따로 둔다 — S2_RS_LOG_UTF8 env 는 상속되므로 되돌리기 한 줄이 메인 · JP 를 함께 끈다.
    if ($env:S2_RS_LOG_UTF8 -ne "0") {
        $env:PYTHONIOENCODING = "utf-8"
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        $PSDefaultParameterValues['Out-File:Encoding'] = 'utf8'
    }
    $env:BT_OUTPUT_DIR = "$qb2\screen"
    $env:RS_MCAP_ROLL  = "1"   # ★CAND-2026-09-05-1 — KR 경로 전용이나 잡에도 명시(§0-5b)
    $env:GEMINI_MODEL  = $gmodel
    # ★★CAND-2026-10-20-29 — 스테이징 swap. ⚠️★JP 는 ★별 Job(별 프로세스)이라 ★여기 ★따로 박는다
    #   (★메인에 넣고 ★상속을 믿으면 ★JP 만 ★종전 경로로 돌 수 있다 — §0-5b 와 같은 계열).
    $env:S2_RS_SWAP    = "1"
    # ★★[2026-10-24 · CAND-2026-09-30-2 처치③ · 해달별님 2026-10-23 승인] ★시총 결측 탈락을 ★로그에 낸다(★적재 무변경).
    $env:RS_LOG_MCAP_GAP = "1"
    # ★★★[2026-10-24 채택 · CAND-2026-10-24-36 · ★★해달별님 결정] ★KR 야후 접미사 중복 수리 — ★KR 일봉 EMA 폴백이 ★한 번도 성공한 적이 없었다(`000400.KS.KS` 꼴 · ★라이브 6요청 ★현행 0/6 → ★수리 3/3).
    #   ⚠️★미실시 — 종결조건 ②의 ★원문 방법(`--dry-run` 1런)은 ★안 돌렸다 ⇒ ★★「그 런에서 404 가 0 이 안 되면 ★이 close 는 무효」가 ★재개방 조건이다.
    #   ★되돌리기 — ★이 줄(과 다른 2자리)을 지우면 ★기본 "0" = 종전.
    $env:RS_YF_SUFFIX_FIX = "1"
    function J($label, [string[]]$a) {
        "$(Get-Date -Format 'HH:mm:ss')  [$label] start" | Out-File -Append -Encoding utf8 $jobLog2
        try { & C:\Python314\python.exe @a *>> $jobLog2 } catch { "[$label] FAILED: $_" | Out-File -Append -Encoding utf8 $jobLog2 }
        "$(Get-Date -Format 'HH:mm:ss')  [$label] done (exit=$LASTEXITCODE)" | Out-File -Append -Encoding utf8 $jobLog2
    }
    J "3 15_RS_JP"   @($silent2, "$qb2\15_RS_JP_screen.py")
    J "5 export JP"  @("s2-trading-web\scripts\export_rs_weekly.py", "--market", "JP", "--weeks", "56", "--full-universe")
    J "8 classify JP" @("s2-trading-web\scripts\classify_rs96_gemini.py", "--market", "JP", "--weeks", "1")
# ★★[2026-09-18 · 해달별님 지시] ★flash 고정 → ★pro 로 되돌렸다.
#   ★근거 — ★월 지출 캡이 ₩4,000 → ★₩24,000 으로 6배 올랐다(2026-09-12 19:15),
#     ★실측 2026-09-18 — ★₩6,132 사용 · ★pro 프로브 HTTP 200.
#   ⚠️★★[2026-09-18 정정 · 해달별님 지적] ★캡을 낮춰
#     ★「₩20,000 초과면 flash」를 구현하려던 ★B 안은 ★틀렸다 — ★철회.
#   ★근거 — ★지출 캡 429 는 ★모델별이 아니라 ★★프로젝트 단위다:
#     'Your project has exceeded its monthly spending cap.'  (2026-09-12 실측 로그)
#     ★즉 캡에 닿으면 ★flash 도 ★똑같이 막힌다 — ★캡을 낮추면
#     ★더 빨리 ★탈출구 없이 죽는다.
#   ⚠️★★따라서 ★아래 FALLBACK 은 ★지출 캡에는 ★도움이 되지 않는다 —
#     ★모델별 한도(RPM·TPM) 429 에만 유효하다. ★그만큼은 이득이라 ★남겨 둔다.
#   ★「₩20,000 초과면 flash」는 ★하드 캡 ★전에 전환해야 하므로
#     ★월 소진액을 ★아는 장치가 필요하다 — ★미구현(결정 대기).
#   ★★안전망 — `classify_rs96_gemini.py` 가 ★429 RESOURCE_EXHAUSTED 에서
#     ★대기 없이 ★flash 로 내려간다(`FALLBACK_MODEL`). ★즉 캡을 때려도 ★죽지 않는다.
#   ★되돌리기 — 이 리터럴을 "gemini-2.5-flash" 로. ★또는 $env:GEMINI_MODEL 한 줄.
} -ArgumentList $root, $silent, $qb, $logJP, "gemini-2.5-pro"
Log "[JP chain] start (job) → $logJP  (KR 과 병렬)"

# ── KR 체인 (메인 스레드) — append → rebuild → RS → export → ETF → 분류 ──────────
# [2026-08-16 랙 수리] 세 가지를 바꿨다 (근거: quant_infra/2026-08/RS_LEDGER_LAG_2026-08-16.md):
#   ① 단계 [0] 신설 — KR 일봉 live 캐시(_bt_daily_cache_kr_live.pkl) 주간 연장.
#      원본 _bt_daily_cache_kr.pkl 은 읽기 전용 유지(CLAUDE.md 0-3) — 어펜더가 live 만 append.
#      (임무 원안의 _ext.pkl 이름은 2026-07-06 「2008 확장」 산출물이 이미 점유 → live 로 명명)
#   ② [1 Rebuild] 실행자 C:\Python314(pandas 2.3.3) → venv(pandas 3.0.3) 교체 —
#      07-24 재저장이 pandas3 StringDtype 피클이라 Python314 는 4주 연속 NotImplementedError 즉사.
#      BT_DAILY_CACHE_KR env 로 live 캐시를 지정(Rebuild_weekly_cache.py 가 env 지원 · 기본값 원본).
#   ③ 전 단계 RunPyGate 관문화 — exit≠0 → 즉시 중단 + 텔레그램 RS 알림 (침묵 실패 차단).
#   승인: 해달별님 2026-08-16 「전체 패키지」
#   되돌리기: 아래 신설 블록(RunPyGate 호출부)을 지우고 다음 구 호출 5줄의 주석을 해제.
# RunPy "1 Rebuild"    @("$qb\Rebuild_weekly_cache.py")
# RunPy "2 14_RS_KR"   @($silent, "$qb\14_RS_KR_pykrx.py")
# RunPy "4 export KR"  @("s2-trading-web\scripts\export_rs_weekly.py", "--market", "KR", "--weeks", "56", "--full-universe")
# RunPy "6 add KR ETFs" @("s2-trading-web\scripts\add_etfs.py", "--market", "KR", "--weeks", "56")
# RunPy "7 classify KR" @("s2-trading-web\scripts\classify_rs96_gemini.py", "--market", "KR", "--weeks", "1")
RunPyGate "0 append KR daily" $venvPy @("$qb\screen\append_kr_daily_cache.py")
$env:BT_DAILY_CACHE_KR = "_bt_daily_cache_kr_live.pkl"   # Rebuild 일봉 입력을 live 로 (기본값=원본)
RunPyGate "1 Rebuild"    $venvPy @("$qb\Rebuild_weekly_cache.py")
Remove-Item Env:BT_DAILY_CACHE_KR -ErrorAction SilentlyContinue   # 국소 적용 — 후속 단계 오염 방지
# ★[2027-01-02 · 인계 #135] 14_RS_KR 의 실패를 관문이 보게 한다 — silent_run.py 가 종료코드를 삼켜
#   2027-01-01 에 시세 0건인데 exit=0 으로 지나갔다. 켜면 실패한 주에는 KR 체인이 멈추고 텔레그램이 나간다
#   (JP 는 그대로 끝까지). ★되돌리기 — 아래 env 줄과 Remove-Item 줄을 지운다(미설정 = 종전 늘 0).
$env:SILENT_RUN_RC = "1"
RunPyGate "2 14_RS_KR"   "C:\Python314\python.exe" @($silent, "$qb\14_RS_KR_pykrx.py")
Remove-Item Env:SILENT_RUN_RC -ErrorAction SilentlyContinue   # 국소 적용 — 이 단계에만
# ★★★[2026-10-20 채택 · CAND-2026-10-20-29] ★RS 주간 3표 적재를 ★스테이징 swap 으로.
#   ★왜 — ★종전은 ★시장별 DELETE x2–3 ★뒤에 ★청크 POST 라 ★그 사이에 죽으면
#     ★그 시장 3표가 ★**「낡은」이 아니라 ★「빈」** 상태로 남는다(웹앱·add_etfs 가 그 공백을 읽는다).
#   ⚠️★모체(`S2_RS_RPC`)는 ★이 인스턴스에서 ★못 쓴다 — ★본문 20.51MB 가
#     ★`canceling statement due to statement timeout`(실측 2026-10-20 · 쓰기 0 프로브 4점).
#   ★★이 설계는 ★데이터를 ★작은 청크로 ★`*_staging` 에 올리고 ★교체만 ★RPC 1회(본문 ★96 bytes)로 한다.
#   ★선결 — ★마이그레이션 `supabase/migrations/2026-10-20_rs_weekly_swap.sql` ★적용 완료(2026-10-20).
#   ★검증 — ★off 재현 요청 열 sha256 ★6/6 · ★컬럼 대조 ★3표 통과 · ★쓰기 0 가드 통과.
#   ★되돌리기 — ★이 줄(과 JP Job 안의 같은 줄)을 ★지우면 ★종전 경로다(기본값 0).
$env:S2_RS_SWAP = "1"
# ★★[2026-10-24 · CAND-2026-09-30-2 처치③ · 해달별님 2026-10-23 승인] ★시총 결측 탈락을 ★로그에 낸다(★적재 무변경).
$env:RS_LOG_MCAP_GAP = "1"
# ★★★[2026-10-24 채택 · CAND-2026-10-24-36 · ★★해달별님 결정] ★KR 야후 접미사 중복 수리 — ★KR 일봉 EMA 폴백이 ★한 번도 성공한 적이 없었다(`000400.KS.KS` 꼴 · ★라이브 6요청 ★현행 0/6 → ★수리 3/3).
#   ⚠️★★여기가 ★메인(KR) 자리다 — ★JP Job 안(:265)과 ★둘 다 있어야 한다(§0-5b: ★JP 는 ★별 Job = ★별 프로세스라 ★상속을 믿으면 ★한쪽만 종전 경로로 돈다).
#   ⚠️★미실시 — 종결조건 ②의 ★원문 방법(`--dry-run` 1런)은 ★안 돌렸다 ⇒ ★★「그 런에서 404 가 0 이 안 되면 ★이 close 는 무효」가 ★재개방 조건이다.
#   ★되돌리기 — ★이 줄과 ★JP Job 안의 같은 줄을 ★함께 지우면 ★기본 "0" = 종전.
$env:RS_YF_SUFFIX_FIX = "1"
RunPyGate "4 export KR"  $rsExportPy @("s2-trading-web\scripts\export_rs_weekly.py", "--market", "KR", "--weeks", "56", "--full-universe")
# export 가 (해당 마켓의) universe 전체 삭제 후 재적재 → KR ETF 재적재 필요 (JP 는 ETF 화이트리스트 없음)
# ★★[2026-11-08 · CAND-2026-10-23-25 · ★해달별님 승인] ★ETF 재적재를 ★(시장, 종목) 범위 swap 으로 — 종목별 DELETE+POST 사이에 죽으면 그 종목이 빈 채로 남던 경로를
#   ★스테이징 적재 + `rs_universe_ticker_swap` RPC 1회(한 트랜잭션)로 바꾼다(이식 · off 재현 = CAND-2026-10-20-8).
#   ★선결 — `supabase/migrations/2026-10-23_rs_universe_ticker_swap.sql` ★해달별님이 2026-11-08 적용. ★함수가 없으면 add_etfs 가 멈추고 본표는 종전 그대로다.
#   ★ETF 는 메인 프로세스에서만 돈다(JP Job 무관). ★되돌리기 — ★이 줄을 지우면 기본 "0" = 종전 경로.
$env:S2_ETF_SWAP = "1"
RunPyGate "6 add KR ETFs" $rsExportPy @("s2-trading-web\scripts\add_etfs.py", "--market", "KR", "--weeks", "56")
$env:GEMINI_MODEL = "gemini-2.5-pro"
RunPyGate "7 classify KR" "C:\Python314\python.exe" @("s2-trading-web\scripts\classify_rs96_gemini.py", "--market", "KR", "--weeks", "1") -NonFatal
# [2026-08-16 랙 수리] 끝

# ── JP 잡 합류 (KR 이 먼저 끝나면 여기서 대기) ─────────────────────────
Log "[wait] JP 체인 대기..."
Wait-Job -Job $jobJP | Out-Null
Log "[JP chain] done (job state=$($jobJP.State))"
Remove-Job -Job $jobJP
$script:jobJP = $null   # ★[2026-09-26] 이미 병합했다 — 아래 FinishJP 가 ★무해하게 지나가도록
# [2026-08-16 랙 수리] JP 체인 침묵 실패 스캔 — 병렬 잡이라 메인 관문(RunPyGate)이 못 본다.
#   JP 로그에서 done(exit≠0) 또는 FAILED 를 찾으면 텔레그램 알림 + exit 1.
#   되돌리기: $jpFail 관련 4줄과 마지막 if 블록을 삭제(구 동작 = 로그 병합만).
$jpFail = $false
if (Test-Path $logJP) {
    "--- $logJP ---" | Out-File -Append -Encoding utf8 $log
    Get-Content $logJP -Encoding utf8 | Out-File -Append -Encoding utf8 $log
    $jpLines = Get-Content $logJP -Encoding utf8
    $jpBad = $jpLines | Select-String -Pattern 'done \(exit=(-?\d+)\)' | Where-Object { $_.Matches[0].Groups[1].Value -ne '0' }
    if ($jpBad -or ($jpLines | Select-String -SimpleMatch 'FAILED:')) { $jpFail = $true }
    Remove-Item $logJP -Force -ErrorAction SilentlyContinue
}
if ($jpFail) {
    Log "[JP chain] 단계 실패 감지 — 텔레그램 알림 + exit 1 (KR 체인은 이미 완주)"
    Notify "[rs_kr_jp] JP 체인 단계 실패 감지 — 로그: rs_kr_jp.log"
    Log "===== rs_kr_jp done (JP FAIL) ====="
    FinishJP        # ★[2026-09-26] KR 중단이어도 JP 는 살린다
    exit 1
}
# [2026-08-16 랙 수리] 끝

Log "===== rs_kr_jp done ====="
