# 15:45 장마감 후 — 캐시에 당일 EOD 저장 후 전구간 재계산 → Supabase + 텔레그램
$ErrorActionPreference = "Stop"
$root = (Get-Item $PSScriptRoot).Parent.Parent.FullName   # s2_method
Set-Location $root
$log = Join-Path $PSScriptRoot "eod.log"
# ★★★[2026-09-02 신설 · CAND-2026-09-02-1 · CAND-2026-09-01-16 계열] 로그 인코딩 통일.
#   ⚠️★★문제 — 이 파일은 헤더를 `Out-File -Encoding utf8`(UTF-8)로 쓰는데
#     ★파이썬 출력은 `*>> $log` 로 붙인다. ★PS5.1 의 `>>` 는 ★**UTF-16LE** 로 쓴다.
#     ★★즉 ★한 파일에 ★두 인코딩이 섞인다. ★게다가 파이썬 stdout 이 CP949 라
#     ★한글이 ★콘솔 단계에서 ★이미 깨진다 — ★두 겹으로 깨졌다.
#   ★★실측(2026-09-02) — `===== 2026-09-01 15:45:01` 블록 400바이트 중 ★널바이트 **142개**.
#     ★그래서 ★`main.py` 중단의 ★원인 문자열을 ★끝내 못 읽었다(CAND-2026-09-02-1).
#   ★★프로브 검증(scratchpad/enc_test.ps1) — ★적용 전 널바이트 **25** · UTF-8 읽기 ★실패,
#     ★적용 후 널바이트 ★**0** · UTF-8 읽기 ★성공 · 한글 정상.
#   ★세 줄이 각각 다른 곳을 고친다:
#     (1) PYTHONIOENCODING          파이썬이 ★UTF-8 로 뱉게 한다(CP949 손실 제거)
#     (2) [Console]::OutputEncoding PowerShell 이 그것을 ★UTF-8 로 읽게 한다
#     (3) $PSDefaultParameterValues `*>>` 가 ★UTF-8 로 쓰게 한다(PS5.1 의 `>>` 는 Out-File 로 구현된다)
#   ★★기본 on 근거 — ★기록만 바꾸고 ★결정 경로를 안 건들인다(`WL_ORDER_LEDGER` 와 같은 계열).
#   ★★되돌리기 — ★`S2_EOD_LOG_UTF8=0` ★한 줄(종전 비트동일).
#   ⚠️★들여쓰기가 ★의도적이다 — run_size.ps1 래퍼가 줄 시작의 $env: 만 읽어
#     ★재검정 러너에 ★이 설정이 새지 않게 한다(§0-5 계열).
#   ⚠️★이미 쌓인 473KB 는 ★혼합 상태로 남는다 — ★이 수리는 ★앞으로만 고친다.
#   근거: quant_infra/2026-09/HANDOFF_2026-09-02.md
if ($env:S2_EOD_LOG_UTF8 -ne "0") {
    $env:PYTHONIOENCODING = "utf-8"
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $PSDefaultParameterValues['Out-File:Encoding'] = 'utf8'
}

# ★★★[2026-09-02 신설 · CAND-2026-09-02-16] stderr 보존 — ★인코딩 수리의 ★두 번째 층.
#   ⚠️★★문제 — 오늘 인코딩 수리로 ★널바이트는 0 이 됐는데 ★원인 문자열은 ★여전히 안 보였다.
#     ★$ErrorActionPreference = "Stop" 이 ★네이티브 명령의 ★첫 stderr 줄에서
#     ★NativeCommandError 예외를 던져 ★파이프라인을 끊기 때문이다.
#   ★★실측(2026-09-02 15:45) — export_eod.py 가 SystemExit("[supabase] ... 실패 {code}: {body}")
#     로 ★HTTP 코드와 응답 본문까지 담아 던졌는데 ★로그에 ★한 글자도 안 남았다.
#     ★로그는 plan_archive 줄에서 끊겼고 ★[RC] export_eod.py= 줄도 없었다.
#   ★★처치 — stderr 를 ★파일로 직행시킨다(ErrorRecord 미생성 → 예외 전환 없음 → ★내용 보존).
#     ★그리고 ★rc != 0 이면 ★명시적으로 throw 해 ★종전 중단 동작을 ★그대로 재현한다.
#   ★★★해달별님 08-24 결정(Stop 유지)을 ★해치지 않는다 — ★오히려 ★강화한다.
#     ★그 취지는 ★「부분 Supabase 재적재 방지」인데 ★09-02 에 ★그것이 실제로 깨졌다
#     (Stop 은 export_eod.py ★내부 중단을 못 막는다).
#     ★★$LASTEXITCODE 판정이 ★stderr 유무보다 ★정확하다 — ★경고만 찍고 rc=0 인 경우를
#     ★종전에는 ★치명으로 오판했다.
#   ★★되돌리기 — ★S2_EOD_STDERR_FILE=0 ★한 줄(종전 경로로 복귀).
$errlog = Join-Path $PSScriptRoot "eod.err.log"
function Invoke-Py {
    param([Parameter(Mandatory=$true)][string[]]$PyArgs,
          [Parameter(Mandatory=$true)][string]$Tag,
          [switch]$Fatal)
    if ($env:S2_EOD_STDERR_FILE -eq "0") {
        & C:\Python314\python.exe @PyArgs *>> $log
        return $LASTEXITCODE
    }
    if (Test-Path $errlog) { Remove-Item $errlog -Force -ErrorAction SilentlyContinue }
    # ⚠️★★[2026-09-02 프로브가 잡은 설계 오류] ★`2>> $errlog` 만으로는 ★부족하다 —
    #   ★PS5.1 은 ★리다이렉션 여부와 무관하게 ★네이티브 stderr 를 ★ErrorRecord 로 감싸
    #   ★`Stop` 이면 ★NativeCommandError 로 ★그대로 죽는다(실측 확인).
    #   ★★그래서 ★네이티브 호출 동안만 ★Continue 로 낮춘다. ★finally 로 반드시 되돌린다.
    #   ★프로브 결과 — ①rc=0+경고 → ★안 죽는다 ②rc!=0 → ★throw ③원인 문자열 ★로그에 남음.
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try     { & C:\Python314\python.exe @PyArgs 1>> $log 2>> $errlog }
    finally { $ErrorActionPreference = $prevEAP }
    $rc = $LASTEXITCODE
    if ((Test-Path $errlog) -and ((Get-Item $errlog).Length -gt 0)) {
        try {
            ("--- [STDERR] " + $Tag + " ---") | Out-File -Append -Encoding utf8 $log
            Get-Content $errlog -Encoding UTF8 | Out-File -Append -Encoding utf8 $log
        } catch { Write-Host ("[STDERR] append fail: " + $_.Exception.Message) }
    }
    if ($Fatal -and $rc -ne 0) {
        throw ($Tag + " rc=" + $rc + " — ★원인은 로그의 [STDERR] " + $Tag + " 절 참조")
    }
    return $rc
}

# ── ★★★[2026-10-20 신설 · CAND-2026-09-29-3 / 인게 0-Y · ★★해달별님 결정 「넣는다 · 기본 on」] ──
#   ★★**어떤 사고를 막나** — ★실제로 난 일이다(2026-09-28 EOD).
#     ★`export_density` 가 `SSL: UNEXPECTED_EOF_WHILE_READING` 로 ★70초 만에 실패하고
#     ★`run_nav_calendar` 가 rc=1 이 나왔다 ⇒ ★`autotrade/nav_daily.csv` 가
#     ★**2026-09-23 에 멈추었다.** ★그러면 ★`kw_watchloop.py --run` 이
#     ★거래일 캘린더 ★신선도 게이트에 걸려 ★rc=4 로 거부된다(CLAUDE.md §7-4).
#     ⚠️★지금은 W4 잡이 전부 Disabled 라 ★무해하나 ★★여는 순간 ★즈시 막는다.
#   ⚠️★★**판정 기준이 ★단계마다 다르다** — ★이것이 이 수리의 핵심이다:
#     ★`run_nav_calendar` 는 ★**rc** 로 가른다.
#     ★★`export_density` 는 ★**rc 가 ★항상 0 이다**(아래 「★항상 0 계약」 주석)
#       ⇒ ★★**rc 로는 ★원리적으로 못 가른다.** ★그래서 ★사이드카
#       ★`results/.density_export_last.json` 의 ★**`ok`** 와 ★**`ts` 변화**로 판정한다.
#       ★`ts` 를 함지 보는 이유 — ★`ok:true` 가 ★**어제 것**이면 ★이번 런은 실패다.
#   ★★**왜 재시도가 ★안전한가** — ★`export_density.py:195` 의 ★DELETE gte.1900-01-01
#     후 ★전량 재재장이라 ★**멥등**하고 ★적재 후 ★행수 재검증이 ★이미 있다.
#     ★`run_nav_calendar` 는 ★Supabase 읽기 + ★로걸 CSV 쓰기다.
#   ⚠️★**재시도는 ★복구이고 ★원자성이 아니다** — ★DELETE 뒤 크래시하면 ★부분 적재가
#     ★남는다(그것은 ★재검증이 ★잡아 실패로 보고한다). ★RPC 원자화는 ★별 축이다.
#   ★**되돌리기** — ★`$env:S2_EOD_RETRY="0"` ★한 줄(= ★종전 동작 = 1회 시도 · ★로그도 안 나온다).
$retryOn   = ($env:S2_EOD_RETRY -ne "0")
$retryMax  = 1
$retryWait = 20
if ($retryOn) {
    $retryMax = 3
    if ($env:S2_EOD_RETRY_N) { $retryMax = [int]$env:S2_EOD_RETRY_N }
    if ($env:S2_EOD_RETRY_WAIT_SEC) { $retryWait = [int]$env:S2_EOD_RETRY_WAIT_SEC }
}

function Write-RetryLog {
    param([string]$Msg)
    # ★★`$ErrorActionPreference = "Stop"` 환경이라 ★맨몸 Out-File 은 ★새 중단 지점이다
    #   (디스크 가듭 · 파일 잠김 · 경로 소실 · 권한) — ★CAND-2026-08-24-520 과 같은 이유로 개워 쓴다.
    try {
        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RETRY] $Msg" | Out-File -Append -Encoding utf8 $log
    } catch { Write-Host "[RETRY] 로그 기록 실패: $($_.Exception.Message)" }
}

function Get-DensitySidecar {
    param([string]$Path)
    # ★★사이드카가 ★없거나 ★못 읽으면 ★`$null` 을 돌려 ★「모른다」와 ★「실패」를 가른다
    #   (★`refresh_balance` 의 「모른다」 원상과 ★같은 결이다).
    if (-not (Test-Path $Path)) { return $null }
    try {
        $j = Get-Content $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        return [pscustomobject]@{ ok = [bool]$j.ok; ts = [string]$j.ts }
    } catch { return $null }
}
"`n===== $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') eod =====" | Out-File -Append -Encoding utf8 $log
# ★★[2026-10-22 · CAND-2026-10-21-14] 매수 후 감시주문 안내를 ★운영 채택값으로 찍는다.
#   ★왜 여기인가 - main.py(아래 줄)는 ★env 묶음(:149-)보다 ★먼저 돈다. ★이 한 줄만 앞에 둔다.
#   ★reporting.py 는 ★값을 ★이 파일에서 ★직접 파싱한다(export_eod.py:68 _canon_s2_env 와 같은 규약).
#   ★되돌리기 - ★이 줄을 지우거나 "0" 으로. ⇒ ★종전 출력 비트동일(해시 검증 완료 2026-10-22).
$env:S2_REPORT_ORDER_SETUP = "1"
$rcMain = Invoke-Py -PyArgs @("main.py","--no-gsheets") -Tag "main.py" -Fatal               # 당일 EOD 캐시 갱신
# ★★[2026-08-24 · CAND-2026-08-23-630] 아래 [RC] 줄들은 ★로그만 더한 것이다.
#   ★★ps1 의 자기 rc 는 안 바뀐다 — 실측(2026-08-24) `powershell -File` 은 `exit` 가 없으면
#     ★네이티브 종료코드를 ★전파하지 않는다(파이썬 rc=3 → ps1 rc=0 · 로그 줄 유무와 무관).
#     ★즉 이 잡의 스케줄러 rc 는 ★종전에도 파이썬 실패를 못 봤다 — 로그가 ★유일한 기록이다.
#   ★되돌리기 — [RC] 로 시작하는 줄만 지운다.
# ★★★[2026-08-24 신설 · CAND-2026-08-24-520] 아래 [RC] 줄을 ★try/catch 로 감싼다.
#   ★문제 — 이 ps1 은 `$ErrorActionPreference = "Stop"` 이라
#     ★맨몸 `Out-File` 이 ★새 ★중단 지점이다(디스크 가득 · 파일 잠김 · 경로 소실 · 권한).
#     ★★그 중단이 ★뒷 단계 ★앞에서 나면 ★그 단계가 통째로 안 돌고,
#     ★맨 끝에서 나면 ★성공한 실행이 ★rc=1 로 보인다 — ★둘 다 ★로그 한 줄 때문이다.
#   ★★해달별님 결정(2026-08-24) — ★`$ErrorActionPreference` 는 ★Stop ★유지하고
#     ★대신 [RC] 줄만 감싼다. ★근거 — export_eod.py 를 --dry-run 없이 돌리면
#     ★Supabase 9테이블을 ★전삭제 후 재적재한다. ★★중간에 죽는 것보다 ★안 시작하는 것이 안전하다.
#     ★즉 ★Stop 은 ★설계이고, ★고칠 것은 ★「로그가 새 중단 지점이 된 것」 하나다.
#   ⚠️★★rc 는 ★먼저 변수에 담는다 — ★try 안에 나중에 네이티브 호출이 끼면 ★값이 밀린다.
#   ★★ps1 의 자기 exit code 는 ★안 바뀐다 — ★로그만이다.
#   ★되돌리기 — 각 사이트에서 `$rc... = $LASTEXITCODE` · `try {` · `} catch { ... }` 세 줄을 지우고
#     [RC] 줄의 `$rc...` 를 `$LASTEXITCODE` 로 되돌린다(★다른 변경 없음).
#   근거: quant_infra/2026-08/OPS_RC_TRYCATCH_2026-08-24.md
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] main.py=$rcMain" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(main.py): $($_.Exception.Message)" }
# ★★[2026-11-20 신설 · CAND-2026-11-20-2 · ★★해달별님 「만들어줘」] 기업행위 등록부 증분 갱신.
#   ★왜 — 정본 corporate_actions.db 는 재현 지문이라 2026-08-06 에서 멈춰 있고(읽기 전용) 그 뒤 사건(분할 · 병합 · 감자)을
#     운영이 모른다(2026-11-20 실측 — 이음매 의심 163 종목-일 전부 미등재). 이 단계가 그날 상장주식수를 받아
#     corporate_actions_incr.db 에 쌓고 사건을 뽑는다. 읽는 쪽은 아래 S2_CA_INCR_DB(backtest.py 게이트)다.
#   ★순서 — main.py(당일 일봉) 뒤 · export_eod.py(사건 사전을 import 시점에 굳힌다) 앞.
#   ★실패해도 EOD 는 계속한다(rc 만 남긴다 · 사이드카 results\.ca_incr_last.json · 뒤처지면 ca_seam_alert.py 가 알린다).
#   ★되돌리기 — 아래 Invoke-Py 한 줄과 S2_CA_INCR_DB 한 줄을 지운다(= 정본만 = 종전과 시뮬 CSV 8/8 해시 동일 · 2026-11-20 실측).
#   근거: quant_infra/2026-11/S2_CA_INCR_OPSCHECK_2026-11-20.md · CA_HANDLING_STATUS_2026-11-20.md
$rcCaIncr = Invoke-Py -PyArgs @("update_ca_incr.py") -Tag "update_ca_incr.py"   # 기업행위 증분(실패해도 계속)
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] update_ca_incr.py=$rcCaIncr" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(update_ca_incr.py): $($_.Exception.Message)" }
# ★★[2026-11-28 · CAND-2026-11-20-3 5a 켜기 · ★★해달별님 「1,2 켜기」 #165] 보유 조정 사전 빌더(R1 · 사건표 v4d3 고정).
#   ★순서 — main.py(운영 DB 마지막 날 · 내용 지문) · update_ca_incr.py(증분 지문) 뒤 · export_eod.py(import 시점에 사전을 굳힌다) 앞.
#   ★사건표는 v4d3 를 --ev 로 고정하고 기대 sha256 을 대조한다(빌더 기본값 v4d2 로 조용히 돌아가지 않게 · 결정 17).
#   ★날짜별 사전(이름 = 운영 DB 끝 · 입력 지문 · 사전 지문) + 사이드카 results\.ca_hold_map_last.json(결정 1 · 전부 보존 · 결정 2).
#   ★실패해도 EOD 는 계속한다(rc 만 남긴다) — 사이드카 ok=false → 아래 S2_CA_HOLD_MAP 이 없는 경로 → backtest.py 가 현행 사전으로 돈다
#     → ca_hold_alert.py(export_eod 뒤)가 「가짜 켬」을 알린다. ★소요 약 25 – 45초.
#   ★되돌리기 — 이 Invoke-Py 줄과 아래 S2_CA_HOLD_* 블록 · ca_hold_alert.py 줄을 지운다(= 꺼짐 = 종전과 시뮬 산출 8/8 해시 동일 · quant_infra/2026-11/S2_5AB_ON_2026-11-28.md).
$rcHoldMap = Invoke-Py -PyArgs @("build_ca_hold_map.py","--variant","R1","--ev",(Join-Path $root "kr_ca_events_v4d3_2026-11-28.db"),"--ev-sha256","4bbe9d2935636d5793640c97aba4d86bffa43ae326820d7cac76c24563a72a1d","--daily-dir",(Join-Path $root "results\ca_hold_map"),"--sidecar",(Join-Path $root "results\.ca_hold_map_last.json")) -Tag "build_ca_hold_map.py"   # 보유 조정 사전(실패해도 계속)
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] build_ca_hold_map.py=$rcHoldMap" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(build_ca_hold_map.py): $($_.Exception.Message)" }
$env:S2_TIME_STOP_DAYS = "15"                                          # 기간 손절 3주
# ★2026-08-09 채택 — MA120 위 진입분만 +3/+6.5/+10. 아래(진입의 약 65%)는 위 3/5/7 그대로.
#   되돌리기: 이 한 줄만 지우면 원복(게이트 미설정 = 전 포지션 3/5/7).
#   ★1차 3.0% 를 안 바꾼 것이 핵심 — p["stop"]=1차목표가 이므로 손절 무장 시점이 불변이고,
#     그 뒤 2·3차만 넓히는 것은 이익 확정 손절이 이미 걸린 상태라 하방 위험이 안 늘어난다.
#   운영 dry-run: 결정창(-2024) Calmar 0.5316→0.5598 · 전구간 0.9315→0.9813 · MDD -13.43→-13.38 (양 창 개선)
#   분봉 실현율(MA120 위) 88.3%→90.7% · 3단계 +10% 는 82.9%→92.0% (목표가상 체류 30분→200분)
#   근거: quant_infra/2026-08/KR_S2_COND_SELL_ADOPT_2026-08-09.md
# ★2026-08-20 채택 — 3차 매도목표 확대 k3=1.30(below 7→9.1% · above 10→13%). 1·2차 무변경.
#   [CAND-2026-08-19-1] 해달별님 결정 A2(관문 후 전이)+B1(k3=1.30).
#   ★밴드 [1.20,1.30] 전 관문 통과(F1-F4·부트 3/3·창5/5·절단4/4) · 체결현실성 게이트 후에도 생존
#   (ΔCalmar +0.0791→+0.0539 낙관/+0.0252 비관) · 결합 희석도 6/7 cap 양수(cap=0.30만 함정점, 회피)
#   근거: quant_infra/2026-08/S2_S3FILL_CF_2026-08-20.md · S2_K3_COMBO_2026-08-20.md · S2_K3_OPS_2026-08-19.md
# ★★★2026-08-21 채택 — 스톱 래칫(4단계 매도) `CAND-2026-08-20-24`. 해달별님 결정("채택.").
#   [무엇을 바꿨나] 기존 3단계(1·2차 33.3%씩·3차 잔량)를 4단계로 확장 — 1·2·3차는
#     물량을 소량만(1%·1%·0.5%, 합 2.5%) 팔아 "손절선을 끌어올리는 용도"로만 쓰고,
#     4차(=기존 3차와 같은 목표가, below 9.1%·above 13%)에서 잔량 97.5%를 판다.
#     "승자를 최대한 태우되 손절선만 계속 올려 하방을 좁힌다"는 설계다.
#   [코드 변경] export_eod.py 의 매도 단계 수가 3으로 하드코딩돼 있어(range(...,4)·stg==3·
#     SELL_STAGE_PCT 단일 float) 이 구조를 담을 수 없었다 — N단계로 일반화하는 코드 수정을
#     함께 했다(env `S2_SELL_STAGE_PCTS` 미설정 시 종전 3단계와 완전히 동일하게 동작 —
#     off 재현 9/9 CSV SHA256 검증 완료).
#   [정량 관문] 대표좌표 4개(결정창 PIN앵커·직접앵커·장기창3200·단기창1200) 전부
#     peak/trough 사건정렬 + 부트스트랩(dCalmar·dCAGR 12/12 유의) 통과.
#     결정창(공식 앵커) ΔCalmar +0.5221 · ΔCAGR +5.9786%p.
#   [운영 재검정 2026-08-21 · export_eod.py --dry-run --end 2024-12-31 · env 14개]
#     off  CAGR  8.53% · MDD −7.81% · 완결 356 · 승률 82.9%
#     ★on  CAGR 11.35% · MDD −7.81%(★완전 동일) · 완결 356(동일) · 승률 82.9%(동일)
#     ★완결거래·손절청산(215건)·승률이 전부 동일 = 진입·청산 (날짜,종목) 집합 불변,
#     순수하게 보유·매도 방식만 바뀐 처치라 MDD 비교가 유효하다. MDD 악화 없음(§4-5 통과).
#   [되돌리기] 이 블록의 S2_SELL_TARGETS·_ABOVE·_STAGE_PCTS 3줄을 지우면
#     2026-08-20 k3 채택 상태(3단계)로 원복된다.
#   근거: quant_infra/2026-08/S2_STOPRATCHET_FINALGATE_2026-08-20.md
# ★★★[2026-08-23 채택 · CAND-2026-08-23-60] 래칫 트리거(1·2·3차) 목표만 x0.75
#   ★★4차(진짜 청산 9.1 / 13)는 ★그대로다 — ★구조가 아니라 ★손절선 래칫 속도만 바꾼다.
#   ★종전  below 3,5,7,9.1          above 3,6.5,10,13
#   ★현행  below 2.25,3.75,5.25,9.1   above 2.25,4.875,7.5,13
#
#   ★★채택 근거 — ⚠️★★「성과가 ★유의하게 올랐다」가 ★아니다(부트 미달).
#     ①★운영 재검정에서 ★두 맵 세계 모두 개선하고 ★MDD 가 같다
#        ★116행 11.35 → 12.74(+1.39%p) · ★166행(현행) 12.60 → 13.82(+1.22%p)
#        ★MDD — 네 셀 ★전부 ★-7.81% ★동일
#     ②★minimax 로버스트니스 — 밴드(0.70-0.90) ★중앙이라 이웃 변동에 안전하다.
#        ⚠️★★종전 후보 0.90 은 ★바로 옆이 벼랑이었다(0.90→0.95 차분 -2.2564).
#     ③★F4 99.0-99.8% 유지 = ★표본 의존이 아니다
#     ④★양 창 5/5 동시 양수 · ★양 창 최고점이 ★동일하게 0.75
#
#   ⚠️★★★부트스트랩 ★미달(후발 문턱 3/3 · 최고 2/3) —
#     ★★「성과가 유의하게 올랐다」로 ★인용 금지.
#     ★옳은 문장 = ★★「MDD 를 그대로 둔 채 CAGR 을 올린다」.
#     ★연구 전문 → quant_infra/2026-08/S2_K123_BAND_2026-08-23.md
#
#   ★되돌리기 — 아래 두 줄을 종전 값으로 바꾸면 끝(★다른 변경 없음):
#     $env:S2_SELL_TARGETS = "3,5,7,9.1"  /  $env:S2_SELL_TARGETS_ABOVE = "3,6.5,10,13"
$env:S2_SELL_TARGETS = "2.25,3.75,5.25,9.1"
$env:S2_SELL_TARGETS_ABOVE = "2.25,4.875,7.5,13"
$env:S2_SELL_STAGE_PCTS = "0.01,0.01,0.005"                            # 1·2·3차 비중(4차=잔량 97.5%)
$env:S2_SELL_STAGE_PCT = "0.333"                                       # ★구 3단계 폴백용(PCTS 설정 시 무시됨) — 되돌리기 대비 유지
$env:S2_ADD_DROP = "0.07"                                              # 추가매수 -7% (Calmar 1.13)
# ★★★2026-09-01 채택 — 120일선 위 사이즈 0.18 → 0.15. 해달별님 결정(CAND-2026-09-01-25).
#   ⚠️★★이 값은 ★S2_MAX_LEV=1.0(무차입)과 ★한 벌이다 — ★따로 떼면 안 된다.
#     레버 1.2 로 되돌릴 때는 ★이 줄도 "0.18" 로 함께 되돌린다(4셀 분해 근거는 아래).
#   [4셀 분해 · 프로덕션창 · Calmar]  0.18xlev1.2 ★1.7254 / 0.15xlev1.0 1.5291
#                                     0.15xlev1.2  1.4775 / 0.18xlev1.0 ★0.7173
#     ★즉 무차입에서는 0.15 가 ★필수다(0.7173 → 1.5291). 레버 1.2 에서는 0.18 이 낫다.
#     ★상호작용 ΔCalmar +1.0597 — 레버와 사이징은 ★대체재라 함께 걸면 중복이다.
#   [되돌리기] 이 줄을 "0.18" 로 + S2_MAX_LEV 를 "1.2" 로. ★반드시 함께.
#   근거: quant_infra/2026-09/S2_SIZING015_GATE_2026-09-01.md · S2_LEVERAGE_STAGING_2026-09-01.md
$env:S2_SIZE_ABOVE = "0.15"                                            # 120일선 위 사이즈 15% NAV
# ★★2026-08-16 채택 — 120일선 아래 사이즈 9% → 6.5%. 해달별님 결정.
#   [되돌리기] 이 줄의 값을 "0.09" 로 되돌리면 끝. 다른 축은 건드리지 않았다.
#   ⚠️★★[2026-09-01 조건부로 정정] 종전 「S2_SIZE_ABOVE(0.18)는 절대 함께 내리지 말 것」은
#     ★**레버 1.2 세계 한정**이었다. 그 실측(ΔCalmar −0.0729 · ΔCAGR −1.1516)은 lev 1.2 ·
#     결정창에서 났고, ★무차입에서는 ★부호가 뒤집힌다(ΔCalmar +0.8118 · 프로덕션창).
#     ★즉 규칙은 「above 를 내리지 마라」가 아니라 ★**「레버와 사이징을 따로 움직이지 마라」**다.
#     canonical 의 "0.15/0.075가 낫다"가 below 덕분이었다는 것은 ★여전히 참이다(lev 1.2 기준).
#   [근거] 운영 dry-run 41셀 + canonical 33런 · 결정창(2016-01-01–2024-12-31) · 파킹 on:
#     below 0.090  CAGR 9.1579 · MDD −11.1821 · Calmar 0.8190   ← 종전
#     below 0.065  CAGR 9.2997 · MDD  −8.3683 · Calmar 1.1113   ← ★채택 (저점일 2024-05-21 동일)
#     ★무차입(lev 1.0)에서도 동일: Calmar 0.8157 → 1.1076
#   ★관문 7종 통과 — F4 사건정렬(같은 사건 안에서 −11.18→−8.36 단조) · ★파킹 off에서도
#     ΔCalmar +0.1581(채권이 원인 아님) · 무차입(규칙7) · F3 역방향(below 확대 시 단조 악화) ·
#     F1(CAGR 봉우리 0.045가 격자 안) · 엔진 불변(canonical 3/3 창 양수) · 13점 중 11점 양수.
#   ★★블록 부트스트랩(쌍 설계·블록 3종·2000회 · 2026-08-16 밤):
#     ★ΔMDD  하한>0 **3/3 유의**  ← 이것이 채택의 통계 근거다
#     ⚠️ΔCalmar 0/3 · ΔCAGR 0/3 = **구별 불가**(CI 폭 1.76배 · ΔCalmar 양수 비율 91~97%)
#     ★★따라서 "Calmar 를 0.819 -> 1.111 로 개선했다"로 인용하지 말 것.
#       옳은 문장 = "MDD 는 유의하게 줄고 CAGR 은 통계적으로 잃지 않는다" = 공짜에 가까운 MDD 보험.
#     ★무차입에서도 동일(ΔMDD 3/3). ★0.075 는 ΔMDD 2/3 인데 0.065 는 3/3 이라 밴드 안 선택도 뒷받침.
#   ★밴드는 [0.055, 0.075] 이고 0.065는 그 안에서 저점일 동일 A등급 최상. 점이 아니라 밴드다.
#   ⚠️약점 3 — ①편익이 2023-11~2024-08 낙폭 단일 사건에 집중(시간절단 3/4 · −2022는 −0.0245)
#     ②다중검정 74셀 ③부트스트랩·창 시작점 격자·2025 검증창 미실시.
#   ⚠️★below=0.0(=MA120 아래 진입 금지)은 별개 처치다 — 완결거래 316→106. 이 채택에 없다.
#   근거: quant_infra/2026-08/S2_BELOW_SIZING_OPS_2026-08-16.md
#   ★★2026-09-01 — above 0.15 에 맞춰 ★비례 축소(0.065 x 0.15/0.18). 위 채택과 한 벌이다.
$env:S2_SIZE_BELOW = "0.054167"                                        # 120일선 아래 사이즈 5.4167% NAV
# ★★★2026-09-01 채택 — 레버 1.2 → 1.0(무차입). ★해달별님 결정.
#   ⚠️★★**성과 근거가 아니다 — ★단계적 도입이다.** 해달별님 지시:
#     「일단 무차입을 운영하고 시스템이 안정적으로 돌아가는 걸 확인한 다음에
#       그 다음에 leverage 1.2 를 적용하고 싶기 때문이다」
#   ⚠️★★**성과로는 1.2 가 낫다** — 프로덕션창 Calmar 1.7254 대 0.7173(무차입 0.18) ·
#     1.5291(무차입 0.15). ★즉 이 결정은 ★CAGR 약 4%p 를 ★운영 안정성과 바꾸는 것이다.
#     ★차입일은 12년에 26일(1.0%)뿐이고 ★이자 6% 비용은 −0.0082%p 로 실질 0 이다.
#   ★★[단계 2 로 올리는 조건] 아래가 ★전부 참이 되면 1.2 를 재검토한다:
#     ①실주문이 무차입으로 ★한 분기 이상 무사고 ②미수·반대매매 없음이 확인
#     ③자동매매 데몬에 ★증거금 확인 게이트가 들어감(현재 없다) ④해달별님 판단
#     ★그때 S2_SIZE_ABOVE 를 "0.18" 로 ★함께 되돌린다(4셀 분해 · 대체재 관계).
#   근거: quant_infra/2026-09/S2_LEVERAGE_STAGING_2026-09-01.md
$env:S2_MAX_LEV = "1.0"                                                # ★무차입(단계 1) — 종전 1.2
# ★★2026-08-09 채택 — 낙주필터(S2_ENTRY_MIN_RET5) 제거. 아래 줄이 있던 자리다.
#     $env:S2_ENTRY_MIN_RET5 = "-0.30"    ← 되돌리려면 이 줄을 여기에 다시 넣는다.
#   [왜 뺐나] 채택 근거(2026-07-19 CAGR +1.2%p · Calmar 0.85→0.89)는 **레버1.2 한정**이었고,
#     같은 실험이 MDD −12.60→−13.44 악화 · **무차입(1.0) Calmar 0.77→0.74 열위**를 함께 적었다.
#     해달별님의 실제 운영 의향은 무차입이므로 그 조건이 주 시나리오가 아니다.
#   [재검정 2026-08-09]
#     · canonical(복구본 full3 · 무차입 · 결정창–2024): Calmar 0.8361→0.7148 · MDD −17.37→−19.80 (양쪽 악화)
#     · 운영 dry-run 전구간은 반대로 보였으나(8/8 켜는 쪽 우위) **그 이득은 2015-07-20 단일 사건**에서 나온다.
#       그 날짜는 stock_cache.db 의 거래대금이 close×volume 로 최대 799배 부풀려진 구간(2019-03-11 이전)이라
#       자격 판정 자체가 틀린 시기다. 필터가 그것을 우연히 막고 있었다.
#     · **2019-03-11 이후로만 자르면 3/4 절단이 뒤집히고 CAGR 은 4/4 전부 끄는 쪽이 높다.**
#     · 블록 부트스트랩 48/48 「구별 불가」 — 근거는 통계적 유의성이 아니라 위 구조다.
#   ⚠️레버 1.2 는 2026-07-19 에 이 필터와 **한 묶음으로** 채택됐다. 필터를 뺐으므로 레버 축 재검토가 남아 있다.
#   근거: quant_infra/2026-08/KR_S2_KNIFE_FILTER_2026-08-09.md
$env:S2_COSTS = "1"                                                    # 매수 0.015% / 매도 0.215% 적용(export_eod.py:993-994 · 2026-11-05 주석 정정 · 종전 「0.265%」는 낡은 표기)
# ★★2026-08-12 채택 — 유휴현금 파킹. 해달별님 결정.
#   [왜] S2 는 결정창 2,210일 중 **1,749일(79.1%)을 전액 현금**으로 논다.
#     평균 주식 투입 3.78% · 중앙 0.00% · ★평균 유휴현금 96.2%.
#     그 현금을 KODEX 단기채권(153130)에 파킹한다.
#   [근거] 운영 dry-run 결정창(-2024) · 현행 설정 · lev1.2:
#     off   CAGR 8.6023 · MDD -12.5269 · Calmar 0.6867 (2016-01-01–)
#     파킹  CAGR 9.9462 · MDD -11.1768 · Calmar 0.8899  ← ★ΔCalmar +0.2032 · ★저점일 동일
#     ★off 재현 9/9 CSV SHA256 · 부트스트랩 3/3 유의(효과/잡음 3.98) · 진입집합 불변(신규0·사라짐0)
#     ★반증 F1·F2·F3·F4(a-d) 전부 통과. 주식(KODEX200) 대조군은 -0.2422 로 악화 = 채권 고유 효과.
#   [★실행 방법] 매일 유휴현금을 153130 에 파킹하고, **매수 신호가 뜨면 필요한 만큼 먼저 매도**한다.
#     감시주문 플랜과 텔레그램에 「현금 파킹 목표」가 주수·금액으로 나온다.
#     ★해달별님 확인(2026-08-12): ETF 매도대금으로 **당일 매수 가능**. (RP 는 예수금 D+2 라 별도)
#   [되돌리기] 아래 두 줄을 지우면 끝 — 게이트 off = 종전과 비트 단위로 동일(9/9 SHA256 검증).
#   ⚠️Supabase CHECK 제약(migrations/2026-08-12_cash_park.sql)이 안 풀렸으면
#     파킹 행만 빠지고 경고가 찍힌다. 나머지 EOD 는 정상이다.
#   근거: quant_infra/2026-08/BOND_OVERLAY_2026-08-12.md
#   ⚠️★순서 — S2_CASH_PARK 를 「먼저」 설정한다. update_park_price.py 가 그 값을 읽는다.
$env:S2_CASH_PARK = "153130"                                           # KODEX 단기채권 — 유휴현금 파킹
#   ★★[2026-08-17 해달별님 지시] ETF 매수 → ★RP(계좌 자동 스윕)로 전환
#     LAG=2  예수금이 D+2 뒤 현금이 되어야 RP 매수 가능(해달별님 2026-08-12 확인)
#     FEE=0  ★증권사 내부 처리라 매매비용 없음(ETF 는 파킹 수익의 23.6%를 수수료로 냈다)
#     ★운영 재검정(2026-08-17 · dry-run · 결정창 –2024-12-30):
#       파킹 off  NAV 197,608,340 · CAGR 6.79% · MDD −10.06%
#       ETF(종전) NAV 227,378,047 · CAGR 8.25% · MDD  −8.37%
#       ★RP(채택) NAV 234,201,796 · CAGR 8.56% · MDD  −8.26%  ← ★CAGR·MDD 둘 다 우위
#     ⚠️★수익률 계열은 여전히 153130 CSV 프록시다 — ★실제 RP 고정금리가 아니라 ★상한이다.
#       실제 수시 RP 는 세전 약 2.2% · 세후 약 1.86%(2026-08 기준) → ★고정금리 모드는 미구현.
#     ⚠️★계좌 설정 선결 — 증권사 ★자동 RP 매수를 신청해야 이 모델이 현실과 맞는다.
#     ★되돌리기: 아래 두 줄을 지우면 종전 ETF 모드(LAG=0 · FEE=0.0005)로 복원된다.
#     근거: quant_infra/2026-08/S2_CASH_PARK_RP_2026-08-17.md
#
#   ★★★[2026-08-19 확인 — ★RP 모드 ★유지가 옳다] 해달별님: *"유휴 현금으로 ★RP 를 매수하고 있음."*
#     ⚠️★어시스턴트가 08-19 오전에 「자동 RP 매수 ★신청을 안 했다」를 ★「RP 를 안 산다」로 오독해
#       두 줄을 주석 처리했다가 ★같은 날 되돌렸다. ★**RP 수익은 실제로 받고 있다.**
#     ★즉 구분해야 한다 — ★「자동 스윕 미신청」(키움 미지원 · 미래에셋 이전 시 CMA 자동매수 가능)과
#       ★「RP 를 안 산다」는 ★다른 말이다. ★해달별님은 ★수동으로 매수하고 계신다.
#     ★따라서 LAG=2 · FEE=0 이 현실과 맞다 — D+2 는 예수금 결제 주기라 수동·자동이 같고,
#       RP 는 증권사 내부 처리라 매매비용이 없다.
#     ⚠️★남는 위험은 「매일 빠짐없이 수동 매수하는가」 하나다 — 자동화되면 그 위험이 사라진다.
#       ★미래에셋 이전은 ★편의 개선이지 ★모델 정합의 선결 조건이 아니다.
$env:S2_CASH_PARK_LAG = "2"                                            # ★RP — 예수금 D+2
$env:S2_CASH_PARK_FEE = "0"                                            # ★RP — 매매비용 0
$rcPark = Invoke-Py -PyArgs @("s2-trading-web\scripts\update_park_price.py") -Tag "update_park_price.py"   # 파킹 가격 CSV 갱신(실패해도 rc=0)
# ★[2026-08-24 · CAND-2026-08-24-520] ★try/catch — ★위 서문 참조(로그만 · rc 불변).
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] update_park_price.py=$rcPark" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(update_park_price.py): $($_.Exception.Message)" }

# ★★★[2026-08-18 채택] 과밀일 엔벨로프 완화 — 「후보 밀도가 높은 날(=시장 급락)만 문턱을 낮춘다」
#   15거래일 후보 밀도가 ★확장창 상위 2% 인 날(약 116일 = 전체의 2.7%)만
#   진입 문턱을 20일선 −20% → ★−15% 로 완화한다. 나머지 날은 종전 그대로.
#   ★운영 재검정(export_eod.py --dry-run --end 2024-12-31 · 결정창 · env 12개):
#     off  CAGR 8.56 / MDD −8.26 / NAV 234,201,796 / 승률 81.4% / 체결 1184
#     ★on  CAGR ★9.82 / MDD ★−7.81 / NAV 264,143,550 / 승률 ★82.9% / 체결 1297
#     ★off 재현은 ★10개 CSV SHA256 전부 동일(비트 동일 — 관문 #2 통과)
#   ★canonical: CAGR 10.3546 → 13.6136(+3.26%p) · 창 5/5 양수 · 부트스트랩 ΔCAGR·ΔCalmar 15/15 유의
#   ⚠️★「MDD 를 줄인다」로 인용하지 말 것 — peak 이 달라 낙폭 사건이 다르다.
#     ★옳은 문장은 ★「낙폭 지속이 131일 → 11일로 짧아진다」(창 5/5 동일).
#   ⚠️★전역 완화(상시 −15%)는 ★MDD −26.34% 로 시스템을 파괴한다 — ★조건부가 핵심이다.
#   ⚠️★맵은 반드시 ★canonical DB 로 만든다(운영 DB 는 2019-03 이전 거래대금 799배 오염 · §3).
#   ★되돌리기: 아래 env 한 줄을 지운다(맵 갱신은 남겨도 무해).
#   근거: quant_infra/2026-08/S2_CROWDED_ENV_2026-08-18.md

# ★★★[2026-08-22 채택] 과밀 분위 TOPQ 0.02 → 0.0425 — ★근거는 성과가 아니라 ★로버스트니스
#   [무엇] 「어느 날을 과밀일로 볼까」의 문턱. 0.0425 = 후보 밀도 상위 4.25% 인 날.
#     완화일 116 → 163일(결정창 기준 53 → 약 74일).
#   ★★[왜] minimax — 이웃 ±0.005 x 시간절단 4끝점 중 ★최악 ΔCAGR 이
#     0.0200 은 +0.7878 인데 ★0.0425 는 +2.0294 = ★★2.6배 안전하다.
#     ⚠️★현행 0.0200 은 ★벼랑 위였다 — 왼쪽 한 칸(0.0175)에서 ΔCAGR 이 반토막(+3.37 → +1.59).
#     ★0.0375–0.0425 는 4끝점 전부 ★소수점까지 동일한 고원이다.
#     평균 대가는 canonical −0.0920%p(국소잡음 0.4815 의 0.19배 = ★구별 불가).
#   [운영 재검정 2026-08-22 · export_eod.py --dry-run --no-notify --end 2024-12-31 · env 15개]
#     ★현행 q0.0200  CAGR 11.35% / MDD −7.81% / NAV 304,666,411 / 완결 356 / 승률 82.9%
#     ★★q0.0425      CAGR 12.60% / MDD −7.81% / NAV 342,289,334 / 완결 370 / 승률 83.2%
#     ★★→ MDD 가 ★소수점까지 동일 = 같은 낙폭 사건 = ★MDD 비교 유효.
#        「MDD 를 그대로 둔 채 CAGR 을 +1.25%p 올린다」
#   ⚠️★단서 — 운영은 CA 무보정 세계라 그 수치에 2019 이후 가짜 손익이 섞여 있다(§7-1).
#     ★채택 근거는 ★로버스트니스이지 이 +1.25%p 가 아니다.
#   ★되돌리기: 아래 env 한 줄을 지운다(미설정 = 0.02 · ★맵 116행 비트 동일 확인됨).
#   근거: quant_infra/2026-08/S2_CROWDED_TOPQ_2026-08-22.md · prereg c7ae8d9
$env:S2_ENV_TOPQ = "0.0425"                                            # ★과밀 분위(미설정=0.02)
# ★★★[2026-08-23 채택 · CAND-2026-08-22-90] 꼬리 보충 — ★맵이 ★매일 돌아도 ★굳던 것을 고친다
#   ★결함 — update_env_density.py 가 canonical ★고정 스냅샷(stock_cache_full3_2026-08-07.db · max_date 2026-08-06)을 읽어
#     ★그 이후 날짜가 ★영영 안 채워진다. ★스크립트는 정상 종료하고 mtime 도 갱신돼 ★모든 지표가 정상으로 보였다.
#   ★실측 피해 — 문턱 33.0 을 넘은 2026-08-07(42) · 08-10(38) · 08-11(33) 세 날이 맵에 없어 ★완화 미적용.
#     ⚠️★공백이 ★매일 하루씩 늘었다.
#   ★수리 — canonical 이후 구간만 ★운영 DB 에서 이어 붙인다. ★근거 = 두 DB 의 15일 롤링 밀도가
#     ★겹치는 47거래일에서 ★★47/47 비트 일치(최대 절대차 0).
#   ★관문(§4-5) — ①기준선 MD5 0259eaab… 보존 ②★off 재현 비트 동일 ③on 166행 · ★기존 163행 ⊂ 새 맵 · ★민 날 0
#     ④가드 발동 2/2 ⑤★★결정창 dry-run ★소수점까지 동일(NAV 342,289,334 · CAGR 12.60 · MDD -7.81 · 완결 370)
#     ★즉 ★꼬리가 ★과거를 한 줄도 안 건드렸다.
#   ⚠️★부수 효과 — ★맵이 ★매일 바뀜다. 끝점이 2026-08-07 이후인 백테스트는
#     ★돌릴 때마다 결과가 달라진다 — ★재현이 필요하면 S2_ENV_MAP_TAIL_ASOF 로 절단한다.
#     ⚠️결정창(-2024-12-31)은 꼬리가 안 들어와 ★영향이 없다.
#   ★되돌리기 = 아래 한 줄 삭제(미설정 = off = ★비트 동일 검증됨).
#   근거: quant_infra/2026-08/S2_ENVMAP_REPAIR_SPEC_2026-08-23.md
$env:S2_ENV_MAP_TAIL = "1"                                             # ★꼬리 보충(미설정=off)
$rcEnvDens = Invoke-Py -PyArgs @("update_env_density.py") -Tag "update_env_density.py"   # 과밀일 맵 갱신(실패해도 rc=0)
# ★[2026-08-24 · CAND-2026-08-24-520] ★try/catch — ★위 서문 참조(로그만 · rc 불변).
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] update_env_density.py=$rcEnvDens" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(update_env_density.py): $($_.Exception.Message)" }

# ★★[2026-08-23 신설 · 해달별님 요청] 과밀田 페이지 데이터 적재
#   ★왜 — 「과밀일 페이지가 ★일별로 갱신되도록 스케줄러에 포함되었으면 한다」.
#     ★B안(Supabase 적재 + 동적 페이지). ★A안(정적 JSON + 매일 자동 커밋·push)은
#     ★매일 무인 push 가 되돌리기 어려운 외부 행위를 반복하고 ★조용한 실패가 되어 버렸다.
#   ★★순서 계약 — ★반드시 update_env_density.py ★뒤다. 같은 맵·같은 S2_ENV_TOPQ 를 쓴다.
#     ⚠️앞에 두면 ★어제 TOPQ 로 센 값이 화면에 간다.
#   ★정의는 update_env_density 에서 ★상수째 import 하므로 ★과밀일 맵과 어긋날 수 없다.
#   ★rc 는 ★항상 0 이다(체인을 안 끊는다) — 실패는 사이드카
#     results/.density_export_last.json 과 로그의 「⚠️★★[DENSITY] 실패」 마커로 남는다.
#   ★되돌리기 — 아래 두 줄 삭제(페이지는 빈 격자가 되고 EOD 는 그대로 돈다).
# ★★[2026-10-20 · 0-Y] ★사이드카 `ok`+`ts` 판정 재시도 — ★rc 는 항상 0 이라 못 쓴다.
$densSidecar = Join-Path $PSScriptRoot "..\..\results\.density_export_last.json"
$rcDensity = 0
for ($densTry = 1; $densTry -le $retryMax; $densTry++) {
    $densBefore = Get-DensitySidecar -Path $densSidecar
    $rcDensity = Invoke-Py -PyArgs @("s2-trading-web\scripts\export_density.py") -Tag "export_density.py"
    $densAfter = Get-DensitySidecar -Path $densSidecar
    # ★성공 = ★사이드카가 ★이번 런으로 갱신됐고(ts 변화) ★`ok` 가 true 다.
    # ★백핑 줄 연속을 안 쓴다 — ★백핑 뒤에 공백이 하나 들어가면 ★파서가 깨진다.
    $densFresh = ($null -eq $densBefore) -or ($densBefore.ts -ne $densAfter.ts)
    $densOk = ($null -ne $densAfter) -and $densAfter.ok -and $densFresh
    if ($densOk) {
        if ($retryOn -and $densTry -gt 1) {
            Write-RetryLog "export_density.py ★시도 $densTry/$retryMax 에서 성공"
        }
        break
    }
    if ($retryOn -and $densTry -lt $retryMax) {
        Write-RetryLog "export_density.py ★사이드카 ok 아님($($densAfter.ok)) — $retryWait 초 뒤 재시도 ($densTry/$retryMax)"
        Start-Sleep -Seconds $retryWait
    } elseif ($retryOn) {
        Write-RetryLog "export_density.py ★$retryMax 회 전부 실패 — ★사이드카와 [DENSITY] 마커를 볼 일"
    }
}
Write-Host "[density] rc=$LASTEXITCODE (★항상 0 계약)"
# ⚠️★Write-Host 는 ★무인 실행에서 사라진다 — ★같은 값을 로그에도 남긴다.
# ★[2026-08-24 · CAND-2026-08-24-520] ★try/catch — ★위 서문 참조(로그만 · rc 불변).
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] export_density.py=$rcDensity" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(export_density.py): $($_.Exception.Message)" }

$env:S2_ENV_DENS_MAP = (Join-Path $PSScriptRoot "..\..\s2_env_density_map.csv" | Resolve-Path).Path

# ★★[2026-11-03 채택 · CAND-2026-11-03-6 · ★해달별님 결정 N=21] 과밀 연속 상한 21거래일 — ★꼬리 대비(성과 개선 아님)
#   [무엇] 맵 날짜가 거래일 달력에서 연속된 구간의 22번째 날부터 그 날을 맵에서 뺀다(평소 진입선 0.20).
#   [결정창] 2014-08 – 2024-12 최장 연속 과밀이 정확히 21일 ⇒ 결정창 결과 바이트 동일(CSV 9/9 · 비용 0).
#   [세 경로 대조] 2026 의 48일 과밀에서 off 를 세 경로 모두 이긴 것은 N=21 뿐(1분봉 2026 새 출발 +2,052만 ·
#     1분봉 2014 연속 CAGR 15.96 → 17.28 · 5분봉 D15 2021 연속 17.06 → 19.07 · 부트 전부 0/3 · 이미 연 창).
#   ★같은 날 N=15 를 검토했다가(1분봉 결정창이 짧아 긴 데이터로 정하고 싶다 · 해달별님) 5분봉 연속 경로에서
#     N=15 가 off 아래(15.53)로 나와 N=21 로 정했다 · 재검증 트리거 [날짜:2027-07-24] 등재.
#   ⚠️15:10 알람(s2_candidates.py)은 맵을 안 쓴다.
#   ★되돌리기 = 이 줄 삭제(게이트 기본 off) → quant_infra/2026-11/S2_ENVDENS_STREAK_2026-11-03.md
$env:S2_ENV_DENS_STREAK_MAX = "21"

# ★★★[2026-08-18 채택] 분할매도 후 잔량 손절선에 −1.0% 버퍼 — ★체결 현실성 축(성과 개선 아님)
#   [무엇을 고쳤나] 종전에는 손절선 = 그 매도단계 목표가 **그대로**(마진 0)였다.
#     목표가에 지정가를 걸어 두고 100% 그 가격에 체결된다고 가정하는 셈인데,
#     실계좌 감시주문은 **트리거 이후 시장가/추격**으로 나가므로 그 가격에 못 판다.
#     ★즉 종전 백테스트는 손절 187건(완결의 52.5%)의 체결가를 낙관하고 있었다.
#   [왜 1.0% 인가] 2026-08-18 분봉 실측 — 모델 B(감시주문) 중앙 **−0.5277%** ·
#     모델 B-prime(자기정합) **−1.2241%** · 1분봉 부분표본 **−0.3268%**.
#     ★진값 구간 [−1.22%, −0.33%] 안에 1.0% 가 들어온다(보수적 절반).
#     ★canonical 엔진 kr_s2_engine.py:77 의 DAYBUF = 0.01 과도 같은 값이다.
#   ★[해달별님 결정] 백테스트와 ★실계좌 스톱 양쪽에 동일하게 적용한다.
#     → export_eod.py 는 `p["stop"]` **대입 지점**을 고쳤으므로 시뮬 체결가와
#       daily_order_plan 의 trigger_price(=실제로 세팅할 감시주문가)가 ★동시에 −1% 내려간다.
#     ⚠️★따라서 실계좌 감시주문도 오늘부터 목표가가 아니라 **목표가 −1%(호가단위 내림)**에 건다.
#   [가격표 — ★성과는 내려간다. 이것이 정상이다]
#     운영 dry-run · 결정창(–2024-12-30) · env 13개 · lev 1.2 · 파킹 RP on:
#       off      CAGR 9.8238 · MDD −7.8106 · Calmar 1.2577 · NAV 264,143,550
#       ★0.010  CAGR 8.3622 · MDD −7.8098 · Calmar 1.0707 · NAV 229,893,109  ← ★채택
#       (참고 0.005 CAGR 9.0421 / 0.0122 CAGR 8.0646)
#     ★지불액 = CAGR **−1.4616%p** · NAV **−34,250,441원(−12.97%)** · Calmar −0.1870
#   ★★[비교가 유효한 이유] 처치가 **사건을 하나도 바꾸지 않는다** —
#     손절 트리거 (날짜,종목) 집합 **189/189 동일** · 완결거래 356 · 체결 1297 · 승률 82.87% 전부 불변.
#     ★MDD 낙폭 사건도 peak 2018-10-01 · trough 2018-10-02 로 **네 셀 전부 동일**(§4-3 규칙4 ①).
#     ★MDD 는 −7.8106 → −7.8098 로 **사실상 불변**이다(순수 체결가 삭감이라 낙폭 구조를 안 건드린다).
#   ⚠️★「MDD·Calmar 가 좋아졌다/나빠졌다」를 채택 근거로 쓰지 말 것 —
#     이 축의 성공 기준은 ★**「백테스트 수치가 실제로 달성 가능해지는 것」**이다(§4-1b ③ 면제).
#   ★되돌리기: 아래 env 한 줄을 지운다(= 게이트 off = 종전과 비트 동일 · 9/9 CSV SHA256 검증).
#   근거: quant_infra/2026-08/S2_STOP_DAYBUF_2026-08-18.md
$env:S2_DAY_BUF = "0.01"                                               # ★손절선 = 매도단계 목표가 −1.0%

# ★★★[2026-08-24 채택 · CAND-2026-08-22-19 · 해달별님 승인] 기업행위(CA) 보유 리스케일 — ★채널①
#   [무엇을] CA 사건일(액면분할·병합·감자 등)에 ★보유 수량·평단·손절선을 새 스케일로 조정한다.
#     `backtest.py` 의 CA_MAP 로더와 리스케일 로직을 그대로 재사용한다(export_eod.py:32-62, :894-).
#   ⚠️★★[실측 — 이 창에서 효과는 ★정확히 0 이다. 그것을 알고 켠다]
#     결정창 운영 dry-run on/off 2런 — ★산출 CSV **9/9 비트 동일** · 성과 8지표 전부 동일 ·
#     ★발동 카운터 **0건**(리스케일 0 · 단주소멸 0) / 탐색 모집단 **712 보유x거래일**.
#     ★분모 712 는 trades.csv 의 holding_days 합 712 와 ★정확히 일치 = 카운터가 옳게 센다는
#     교차검증이다. ★즉 「코드가 안 돌아 0」이 아니라 ★「표적이 정말 0」이다.
#   ★★[왜 0 인가] S2 보유일이 ★중앙 1일 · 평균 1.9일 · 최대 15일(S2_TIME_STOP_DAYS=15)이라
#     ★CA 사건일을 ★보유 중에 만날 일이 사실상 없다. CA 사건 사전은 1,608건이나 있는데도.
#   ★★[그런데 왜 켜나] ①위험이 0 이다(비트 동일) ②보유 규칙이 바뀌거나(시간손절 완화 등)
#     장기 보유가 생기면 ★그때 조용히 작동한다 — 그때 가서 켜는 것을 기억할 방법이 없다.
#     ★성과 근거가 아니라 ★무결성 근거로 켠다(§4-1b 예외 2 계열).
#   ⚠️★★[인용 금지] 「가짜 손익을 고쳤다」 ❌ — ★이 창에서 고친 것은 ★0건이다.
#     ★옳은 문장 = 「관통 보유가 생기면 고친다 · 지금 창에서는 표적이 없다」.
#   ⚠️★S2_CA_FROM 하한 — opsDB 는 2019-03-08 이전이 ★이미 수정주가라 그 이전까지 적용하면
#     ★이중 보정된다(CLAUDE.md §2 금지 조합). export_eod.py:46 이 _CA_FLOOR 로 강제하고
#     더 이른 값을 주면 SystemExit 로 죽는다 — 여기 값과 그 가드는 ★짝이다.
#   ⚠️★채널②(ca_block 진입차단)는 ★켜지 않았다 — 별건(CAND-2026-08-23-54 · 2026-08-24 ★기각).
#   ★되돌리기: 아래 두 줄을 지운다(= 게이트 off = 종전과 CSV 9/9 비트 동일 · 실측 완료).
#   근거: quant_infra/2026-08/S2_CA_OPS_CHANNEL_2026-08-24.md
$env:S2_CA_ADJUST = "1"                                                # ★CA 보유 리스케일 on(채널①만)
$env:S2_CA_FROM = "2019-03-11"                                         # ★이중 보정 방지 하한(§2 금지 조합)

# ★★[2026-08-25 신설 · SPEC_DUAL_WORLD_2026-08-24 §5-3] ★병설 세계 차단 — ★생산자 측(운영 셸).
#   ★연구 셸에서 S2_CA_DB 가 상속·잔류돼도 ★운영 실행에서는 ★항상 지운다. export_eod.py 의
#   ★소비자 측 가드(§5-2)와 ★짝이다 — ★둘 다 넣는다.
$env:S2_CA_DB = $null
# ★★[2026-11-20 신설 · CAND-2026-11-20-2 · ★★해달별님 「만들어줘」] 증분 사건 사전 — 정본 끝(2026-08-06) 뒤의 조정 사건만 덧붙인다.
#   ★미설정 = 정본만(종전 · 꺼짐 재현 시뮬 CSV 8/8 해시 동일). ★파일이 없으면 backtest.py 가 경고만 찍고 정본만 쓴다.
#   ★조정 대상은 계수가 일간 가격제한 밖(k < 0.70 또는 k > 1.30)인 사건만이다(update_ca_incr.py 머리말).
#   ★위 S2_CA_DB(병설 연구 세계)와 다르다 — 이것은 운영 전용 덧붙임이고 S2_CA_DB 가 설정되면 붙지 않는다.
#   ★되돌리기 — 이 한 줄을 지운다.
$env:S2_CA_INCR_DB = (Join-Path $root "corporate_actions_incr.db")
# ★★[2026-11-28 · CAND-2026-11-20-3 5a 켜기 · ★★해달별님 「1,2 켜기」 #165] 보유 조정 사전 — 빌더 사이드카가 가리키는 날짜별 CSV(계산식).
#   ★사이드카를 못 읽거나 ok=false 면 실패 사유별로 다른 없는 경로를 준다(결정 3) → backtest.py 가 경고를 찍고
#     현행 사전(등록부 정본 + 증분)으로(fail-open · 결정 4 · EOD 중단 없음 · Stop 환경이라 try 필수).
#   ★게이트 보완(결정 6) — 메타의 사건표 3b sha · 운영 DB 내용 지문(ops_fp)을 backtest.py 가 대조한다(같은 날 가격 정정도 거부).
#   ★S2_CA_HOLD_USED — backtest.py 가 실제로 쓴 사전 지문을 남기는 사이드카(결정 5 · ca_hold_alert.py 가 읽는다).
#   ★S2_CA_HOLD_ALERT — "1" 이면 「가짜 켬」 · 켠 첫날 한 줄을 텔레그램으로 · "0" = 로그만(★텔레그램은 외부 전송 — 해달별님 결재 전 "0").
#   ★되돌리기 — 아래 try 블록과 $env:S2_CA_HOLD_* 세 줄을 지운다(빌더 줄 · ca_hold_alert.py 줄과 함께).
$holdMapCsv = Join-Path $root "results\ca_hold_map\_NOUSE_sidecar_unreadable.csv"
try {
    $hm = Get-Content (Join-Path $root "results\.ca_hold_map_last.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($hm.ok -and $hm.csv) { $holdMapCsv = [string]$hm.csv }
    elseif ($hm.reason) { $holdMapCsv = Join-Path $root ("results\ca_hold_map\_NOUSE_" + [string]$hm.reason + ".csv") }
    else { $holdMapCsv = Join-Path $root "results\ca_hold_map\_NOUSE_sidecar_not_ok.csv" }
} catch { Write-Host "[hold-map] 사이드카 못 읽음: $($_.Exception.Message)" }
$env:S2_CA_HOLD_MAP = $holdMapCsv
$env:S2_CA_HOLD_USED = (Join-Path $root "results\.ca_hold_used_last.json")
$env:S2_CA_HOLD_ALERT = "1"                                            # ★가짜 켬 경보 텔레그램(0 = 로그만 · 1 = 전송 — 해달별님 결재 2026-11-28 「텔레그램 켜기」)
# ★★[2026-11-28 · CAND-2026-11-20-3 5b 켜기 · ★★해달별님 「1,2 켜기」 #166] 이동평균 그날 기준 환산(운영 구성 C4).
#   ★MA20(지지선) · MA120(크기 · 매도 사다리 분기) · 정지봉 판정의 유효봉 MA 를 3단계 환산 DB 의 계수(adj_factor · 판 2026-11-20)로 그날 기준 환산.
#   ★EVDAY=keep — 사건일 당일은 종전 판정(운영은 그날 사건을 모른다). 과밀 맵은 현행 유지(해달별님 2026-11-21 · V2 게이트는 별개 · 꺼짐).
#   ★ASOF 는 고정 판(2026-11-20) — 그 뒤 새 사건은 환산에 안 들어온다(매일 판 전환은 별도 결재 · 남은 일).
#   ⚠️DB 가 없으면 export_eod 가 멈춘다(fail-closed · 코드 그대로) — 5a(fail-open)와 정책이 엇갈린다(결정 4 · 해달별님 결정 대기).
#   ⚠️preclose(12:30 · 13:30 · 15:10 알람)는 이 줄을 안 읽는다 — 알람 후보의 MA20 은 종전 값(EOD 와 어긋날 수 있다 · 단서).
#   ★되돌리기 — 아래 네 줄을 지운다(= 꺼짐 = 종전과 시뮬 산출 8/8 해시 동일 · S2_5AB_OPS_PORT_2026-11-21.md).
$env:S2_MA_DAYREF_DB = "kr_price3kind_v3_2026-11-21.db"                # ★5b 환산 DB(3단계 v3 · s2_method 루트 상대)
$env:S2_MA_DAYREF_FROM = "2019-03-11"                                  # ★이 날짜 앞 행은 종전 값
$env:S2_MA_DAYREF_EVDAY = "keep"                                       # ★사건일 당일 종전 판정(C4)
$env:S2_MA_DAYREF_ASOF = "2026-11-20"                                  # ★환산 계수 판 날짜(고정 판)

# ★★[2026-08-25 채택 · CAND-2026-08-24-203 · 해달별님 결정] daily_order_plan 일별 아카이브
#   ★왜 — 지금은 daily_order_plan.csv 가 매일 덮어써져 마지막 하루치만 남는다. 실주문 다리를
#   ★사후 감사할 방법이 없었다(§4-6 운영리스크). 코드(export_eod.py:archive_order_plan)는
#   ★off/on 재현 검증 완료(off 파일 0개·on 파일 1개·행수 일치·off 상태 재현 9/9 비트동일).
#   ★날짜별 새 파일이다 — 기존 파일을 덮어쓰지 않는다(CLAUDE.md §0-4). 매일 한 파일씩 쌓인다.
#   ★되돌리기: 아래 한 줄을 지운다(빈 문자열 = 종전 동작 = 새 파일을 하나도 안 만듦).
$env:S2_PLAN_ARCHIVE_DIR = (Join-Path $root "results\daily_order_plan_archive")
# ★[2026-11-01 · CAND-2026-10-31-27 · 해달별님 결재 「권고대로 전부」] dry-run 의 plan archive 격리
#   ★왜 — 15:10 알람 「⛔보유중」 라벨과 사이드카 ①-a 대조가 위 폴더의 마지막 날 파일을 그날 EOD 보유로
#   ★읽는데, 이 런처를 파싱해 env 를 얻는 연구 dry-run 이 같은 폴더에 쓴다(OBS-2026-10-31-13).
#   ★"1" = --dry-run 이면 dry-run 출력 폴더의 plan_archive/ 로 돌린다. ★이 운영 EOD(비 dry-run)는 바이트 불변.
#   ★검증 — 결정창 off 재현 9/9 SHA256 동일 · on 에서 운영 폴더(대역) 0파일 · on 9 CSV 9/9 동일.
#   ★되돌리기: 아래 한 줄을 지운다(종전 = dry-run 도 위 폴더에 쓴다).
$env:S2_PLAN_ARCHIVE_DRYRUN_ISOLATE = "1"
# ★[2026-11-02 · CAND-2026-10-22-29 · 해달별님 「1순위로 올려 착수」] 거래 기록 체결 시각(hhmm)을 분봉 DB 로 채운다
#   ★왜 — hhmm_cache.pkl 이 2026-07-19 이후 미갱신이라 그 뒤 손절 · 분할매도 시각이 비었다(웹 거래 카드).
#   ★"fill" = 캐시 우선 · 없으면 루트 hhmm_minute.py 로 복원(종가 체결 다리 = 그날 정규장 마지막 봉 · 그 밖 = 체결가 첫 터치 분).
#   ★검증(전 구간 dry-run) — off 재현 9/9 SHA256 동일 · on 은 legs.csv 의 hhmm 칸만 바뀐다(다른 칸 차이 0 · 캐시값 덮어씀 0) ·
#     시각 610 → 2,650(3,540 중) · ★성과 기여 0(표시 전용).
#   ★되돌리기: 아래 한 줄을 "0" 으로(또는 삭제 = 종전 바이트 동일).
$env:S2_HHMM_MINUTE = "fill"
# ★[2026-11-06 · B2 · CAND-2026-10-22-29 · 해달별님 「권고대로」] ★래칫 손절(stage 있음)의 분봉 시각 = ★같은 날 sell_k 체결 ★이후 첫 접촉(종전 = 그날 첫 접촉).
#   ★`S2_HHMM_MINUTE=fill` 일 때만 뜻이 있다 · off 재현 9/9 SHA256 동일 · on 은 legs.csv 의 hhmm 칸(래칫 손절 137건)만 바뀐다 · 성과 기여 0(표시 전용).
#   ★되돌리기: 아래 한 줄을 "0" 으로(= 종전 바이트 동일).
$env:S2_HHMM_STOP_SINCE_ARM = "1"
# ★[2026-11-06 · B5 · CAND-2026-10-26-28 · 해달별님 「권고대로」] ★유니버스 스냅샷을 ★end_date 로 핀(종전 = 운영 DB 의 MAX(date) = 「오늘」).
#   ★운영 EOD(--end 미지정)는 as-of = MAX 라 ★산출 불변(off 재현 9/9 SHA256 동일) · `--end <과거>` 재검정에서만 유니버스가 그 날짜 판(스냅샷 2026-05-22 부터 · 이전은 MAX 폴백)으로 바뀐다.
#   ★되돌리기: 아래 한 줄을 "0" 으로(= 종전).
$env:S2_UNIVERSE_ASOF = "1"
# ★★[2026-11-02 채택 · CAND-2026-11-02-2 · 해달별님 「운영에 반영」] 같은 날 신저가 발동 대 1차 목표 도달 — 실계좌 순서
#   ★"stop1" — 고가 >= 1차 목표 · 종가 < 1차 손절선이면 1차 매도 + 잔량 손절선 청산(그 밖은 종전 종가 신저가 청산).
#   ★근거 — 체결 현실성(해달별님 정의: 분할매도 → 손절선 갱신 → 그 아래면 잔량 청산 · 대우건설 047040 11-02).
#   ★가격표(결정창 · 무차입) — CAGR 14.61 → 15.33% · 저점 동일 · MDD 불변 · fire 4 · 시간절단 4/4 · off 재현 9/9.
#   ★되돌리기: 아래 한 줄을 "0" 으로(또는 삭제 = 종전 바이트 동일).
$env:S2_NL_TGT_SAMEBAR = "stop1"
# ★★[2026-11-03 운영 반영 · CAND-2026-11-03-2 · 해달별님 「권고대로 진행」] 웹 시뮬을 1분봉 순서로 다시 돌린다(분봉 재생)
#   ★왜 — 일봉 엔진은 같은 날 「저가 → 고가」 순서를 낙관해 2026 10개월을 +51% 로 보인다 · 1분봉 순서(규약 B)로는 +3%(체결 현실성).
#   ★규약 B("open") — 새 손절선이 유효해지는 순간 이미 선 아래면 그 시가에 체결(실제로 낼 수 있는 방식 · 규약 A 는 해달별님 결정으로 배제).
#   ★지연 12분 — 매도 단계 체결 뒤 새 손절선은 12분 뒤 유효(규약 B 1분봉 결정창 격자 · 밴드 {15, 20, 30} 과 구별 불가로 12 유지).
#   ★단위 1분 — 1분봉이 있는 2024-07-24 이후만 재생하고 그 전 · 분봉 없는 날은 일봉 그대로. ⚠️그날 분봉은 S2_minute(21:00)가 EOD 뒤에 받으므로 EOD 당일은 일봉 대체.
#   ★가격표(전 구간 dry-run) — CAGR 18.38 → 15.96% · NAV 784.3M → 609.7M · off 재현 9/9 SHA256 동일(MINUTE 0 대 env 없음).
#   ★되돌리기: 아래 S2_INTRADAY_MINUTE 한 줄을 "0" 으로(나머지 넷은 MINUTE=0 이면 읽히지 않는다 · 삭제 = 종전 바이트 동일).
#   → quant_infra/2026-11/S2_INTRADAY_DELAYGRID_B_2026-11-03.md · S2_INTRADAY_1MIN_HOLDOUT_2026-11-03.md
$env:S2_INTRADAY_MINUTE = "1"
$env:S2_INTRADAY_UNIT = "1"
$env:S2_INTRADAY_STOP_FILL = "open"
$env:S2_INTRADAY_STOP_DELAY_MIN = "12"
$env:S2_INTRADAY_SAMEBAR = "stop"

# ★★★[2026-10-31 · CAND-2026-10-31-11 · ★해달별님 결정 「①-a 점화」] EOD 재진입 장부 사이드카 — ★쓰기만.
#   ★무엇 — EOD 가 끝날 때 재진입 장부(last_exit · s2_reentry_ct · 손실률 · 보유)를
#     results\reentry_state\reentry_state_<기준일>_<생성시각>.json + latest.json 포인터로 남긴다(원자적 · fail-open).
#   ★왜 — s2_reentry_ct 는 어디에도 저장되지 않아(OBS-2026-10-31-14) 15:10 알람이 EOD 재진입 규칙을 못 본다.
#   ★영향 — 9 CSV · Supabase 적재 · 텔레그램 바이트 동일(검증 V-1) · 디스크 하루 약 27KB · 알람 읽기는 별도 게이트(0 = 종전).
#   ★되돌리기 — 이 줄을 "0" 으로(또는 지운다). → quant_infra/2026-10/S2_REENTRY_SIDECAR_VERIFY_2026-10-31.md
$env:S2_REENTRY_SIDECAR = "1"

# ★★★[2026-08-24 채택 · CAND-2026-08-24-240 · 해달별님 결정] 유동성 참여율 상한 — ★비례 축소
#   ★해달별님 설계: *"참여율이 걸리면 ★투입금액을 ★비례하여 줄이는 형태로 가면 더 좋을 것 같은데."*
#   [무엇을] 하루에 한 종목에 넣는 금액을 ★`0.03 x med20` 로 ★깎는다(★차단이 아니다).
#     `med20` = 그 종목 ★20거래일 거래대금 ★중앙값. ⚠️★**정지봉(거래대금 0)은 뺀다** —
#     안 빼면 ★거래정지가 길었던 종목의 ★재개 첫날 중앙값이 0 이 되어 ★상한도 0 = 사실상 차단이다.
#     ★실측 반례 `017670` SK텔레콤 — 정지봉 24개(2021-10-26 – 11-26) 뒤 ★2021-11-29
#     ★재상장 첫날 ★거래대금 **6,195억**. ★그날은 거래가 폭발한 날이다. ★해달별님이 차트로 잡았다.
#   [★왜 차단이 아니라 축소인가] 차단은 그 거래의 손익을 ★통째로 없애는데 축소는 ★크기만 줄인다.
#     ★그리고 문턱 벼랑(49억과 51억이 전혀 다른 처치가 되는 불연속)이 ★사라진다.
#   [실측 — ★무차입 · ★고정NAV 14.10억 · 결정창 · 운영 dry-run]
#     기준선 CAGR **13.68%** → ★**14.22%(+0.54%p)** · ★MDD **−7.81% 완전 동일** ·
#     ★저점일·peak ★세 arm 동일(2018-10-02 / 2018-10-01) · 완결거래 **368 동일** ·
#     ★off 재현 ★**CSV 9/9 sha256 비트 동일** · 발동 카운터 ★평가 484 → ★축소 30건.
#     (참고 lev 1.2 병기 — 13.91 → 14.62%. ⚠️완결이 372 → 374 로 ★달라져 판정 근거로 안 쓴다)
#   ⚠️★★[인용 금지] 「성과를 개선한다」 ❌ — ★이것은 ★**버그 수정**이다.
#     ★옳은 문장 = ★**「백테스트가 계상하던 ★실현 불가능한 손실을 제거한다 — 그 결과 CAGR 이 오른다」**.
#     ★실측 — `232830` 은 `med20` 이 ★**200만원**인데 ★**8.19억**을 사서(참여율 ★약 **40,000%**)
#     ★−1.3억을 잃은 것으로 기록돼 있었다. ★그것이 −4.6만원이 된다.
#     ⚠️★효과의 ★**38.6%가 그 한 종목**이다 — ★F4 반사실 ★미실시(인용 시 병기할 것).
#   ⚠️★★[재배분은 ★켜지 않는다] `S2_LIQ_REALLOC` 을 ★일부러 안 넣었다(기본 0 = 재배분 없음).
#     ★해달별님 검증 요청에서 드러났다 — `1.5` 로 켜면 ★최대 1종목 투입이 ★**+15.4%**
#     (898M → 1,037M)이고 ★총매수액이 ★**기준선보다 +0.12%**가 된다(재배분 off 는 ★−1.1%).
#     ★즉 그 몫(+0.17%p)은 ★「체결 현실성」이 아니라 ★**집중 확대의 대가**다 → `CAND-2026-08-24-611` 별건.
#   ⚠️★규모의 함수다 — ★백테스트 기본 자본 1억으로 재면 ★축소가 **1건**뿐이다(14.10억에서 30건).
#   ★되돌리기 — 아래 두 줄을 지운다(= off = CSV 9/9 비트 동일 · 실측 완료).
#   근거: quant_infra/2026-08/S2_LIQ_PART_CAP_OPSRECHECK_2026-08-24.md
#         사전등록 quant_infra/prereg/2026-08-24_s2-liq-med20-opsrecheck.md (런 전 봉인 56d11c0)
$env:S2_LIQ_PART_MAX = "0.01"                                          # ★하루 한 종목 <= 1% x tv5min (★2026-10-25 · 종전 0.03)
$env:S2_LIQ_LEGS = "all"                                               # ★신규 + 추가매수(1차만 막으면 샌다)

# ★★★[2026-10-25 · CAND-2026-10-24-33 · ★★해달별님 결정] ★참여율 상한의 ★분모를 ★교체한다.
#   [무엇] ★상한식 `PART_MAX x <분모>` 의 ★분모를 ★`med20`(20일 중앙 거래대금) →
#     ★★`tv5min`(그날 거래대금과 med20 의 ★작은 쪽)으로. ★`PART_MAX` 는 ★0.03 → ★0.01.
#   [왜 — ★성과가 아니다] ★★`med20` 은 ★상한을 ★**집행하지 못한다** — ★0.03 이든 0.01 이든
#     ★당일 참여율 ★**4.085% 를 통과**시킨다(★med20 이 ★그날 실제 거래대금보다 클 수 있어서다).
#     ★`tv5min` 은 ★상한을 ★**정확히 집행**한다(★0.03 → 최대 3.000% · ★0.01 → 최대 ★1.000%).
#   [실측 · 결정창 · 무차입 · 운영 `export_eod.py --dry-run`, 같은 날 같은 지문 · 4셀 분해]
#     ★A `med20`·0.03(대조) CAGR **16.02** · NAV 466,395,646 · ★>1% **3건** · 최대 **4.085%**
#     ★B `tv5min`·0.03         CAGR  16.05  · NAV 467,692,425 · ★>1%  3건  · 최대  3.000%
#     ★C `med20`·0.01          CAGR  16.02  · NAV 466,381,800 · ★>1%  3건  · 최대  4.085%
#     ★D `tv5min`·0.01(채택)   CAGR  16.03  · NAV 466,966,015 · ★>1% ★**0건** · 최대 ★**1.000%**
#     ★대조 대비 ★**+570,369원** · ★peak 일 ★전 셀 **2023-11-08 동일**.
#   ⚠️★★[인용 금지 1] 「성과를 개선한다」·「최적」·「유의」 ❌ — ★네 셀이 ★NAV **0.21% 안**이고
#     ★쌍 블록 부트를 ★안 돌렸고 ★분모 축은 ★**범주형**이다. ★★채택 근거는 ★**달성 가능성**이다(§4-1b 예외 2).
#     ★★옳은 문장 = ★**「당일 참여율을 ★1% 이하로 ★완전히 묶으면서 ★대가가 없는 ★유일한 좌표」**.
#   ⚠️★★[인용 금지 2] 「`PART_MAX` 를 조여서 좋아졌다」 ❌ — ★★**단독은 ★무효다**(C 셀이 대조와
#     ★소수점까지 동일 · NAV ★**−13,846원**으로 ★부호가 ★손해). ★효과는 ★**전부 분모 몫**이고
#     ★상호작용은 ★**−712,564**(조이는 비용이 분모 이득의 ★55%를 먹는다).
#   ⚠️★★[인용 금지 3] 「3% 초과가 22건이다」 ❌ — ★그것은 ★**어제 세계**의 값이다.
#     ★어제 채택한 `S2_NEWLIST_TV_SKIP` 이 ★이미 제거해 ★오늘은 ★**1건**이다(§4-2d 관문 4).
#   ⚠️★[한계] ★원 4셀은 ★**사전등록 없이** 돌았다(prereg-guard 경고 4회) ⇒ ★원 md 판정은
#     ★`채택` 이 아니라 ★`규명` 이고 ★그만큼 약하다. ★F1 분모 4점 전수 · ★**F3 통과**
#     (넓히는 `tv20p25` 가 대조를 못 이기고 ★더 좁은 `tv20min` 은 노출 −3.51억에 NAV −582만).
#   ★되돌리기 — ★아래 한 줄을 지우고(= `med20`) ★위 `S2_LIQ_PART_MAX` 를 ★`0.03` 으로 되돌린다.
#   근거: quant_infra/2026-10/S2_LIQ_DEN_MAINEFFECT_2026-10-25.md (주효과 4셀 · F3)
#         quant_infra/2026-10/S2_LIQ_DEN_TV5MIN_2026-10-24.md     (선행 채택 md)
$env:S2_LIQ_DEN = "tv5min"                                             # ★분모 = 최근 5거래일(당일 포함) 거래대금 최소 = rolling(5).min · 2026-11-19 주석 정정(종전 주석 min(그날 거래대금, med20) 은 코드와 달랐다)

# ★★★[2026-10-24 · CAND-2026-10-20-1 · ★★해달별님 결정 「1번 권고대로」] ★신규진입 유효봉 가드.
#   [무엇] ★신규진입도 ★시장에 있던 봉에서만 체결한다 — ★보유 루프의 `bar_ok` 와 ★같은 규칙.
#     ⚠️★종전엔 ★진입 경로에 그 가드가 ★없어 ★거래정지일(OHLC=0)에 ★지정가가 걸렸다
#     (`VB_SKIP` 에 "new" 키조차 없어 ★세지도 않았다).
#   [표적] ★결정창·전 구간 ★둘 다 ★차단 시도 **19** · ★체결 감소 **2건** · ★`097230` **단독**
#     (★0런 census 상한은 정지봉 1,045종목·116,963행인데 ★자격 5,000억이 정지 중에 안 걸린다).
#   ⚠️★★[가격표 — ★순수 비용이다] ★결정창 CAGR **16.34 → 16.02(−0.32%p)** ·
#     ★peak·trough ★날짜 동일(2023-11-08 / 11-23) ⇒ ΔMDD 비교 ★유효 ·
#     ★MDD −6.5011 → −6.5022 이나 ★peak NAV 가 2.87% 낮아진 산물이고
#     ★★**절대 손실은 27,631,109 → 26,843,023원(−788,086원)으로 ★줄었다**.
#   ⚠️★★[전 구간은 ★정반대다] ΔCAGR **−1.50%p**(19.04 → 17.54) · ★trough ★날짜가 다르다
#     (2026-07-08 → 07-14) ⇒ ΔMDD ★비율 ★무효 · ★고정일 낙폭 **−15.84 → −18.72(−2.88%p)** ·
#     ★절대손실 **+1,760만원**. ★★원인은 ★처치 효과가 아니라 ★**경로 의존**이다 —
#     차단은 ★전부 2019 `097230` 인데 ★원장 차집합은 ★42 대 34 이고 ★대부분 2026-06/07 다.
#   ★★[채택 근거는 ★성과가 아니다] §4-1b ★예외 2(체결 현실성) — ★성공 기준은
#     ★★「백테스트 수치가 ★실제로 달성 가능해진다」다. ★막는 2건 중 하나는 ★**+84.45%**
#     (pnl +4,263,598)인데 ★그것이 ★거래정지일 봉에서 체결됐다 ⇒ ★★「가짜 수익의 제거」다.
#   ⚠️★★[인용 금지] 「성과 개선」 ❌(순수 비용) · 「MDD 를 지킨다」 ❌(전 구간 고정일 −2.88%p) ·
#     ★「양 창 통과」 ❌(★정반대다 — 기계가 `kr_s2_engine.py` 에 ★없어 ★원리적 불가) ⇒
#     ★★**조건부가 최대** · 「유의하다」 ❌(쌍 블록 부트 **0**) ·
#     「단일 종목 산물이 아니다」 ❌(★F4 가 `097230` 단독을 ★확정) ·
#     「2건을 막아 손실을 피한다」 ❌(★정반대 — 순이익 +4,249,305원).
#   ★[배타] ★`S2_LIQ_DEN_MISSING=block` 은 ★같은 2건을 막아 ★결과가 소수점까지 동일하다 ⇒
#     ★★**하나만 켠다.** ★이쪽이 축이 맞다 — `_liq_prepare` 주석이 이미
#     ★「정지봉에 사는 것은 ★유효봉 가드의 몫이다 — 축이 다르다」고 적어 두었다.
#   ★[되돌리기] ★이 줄을 지우면 ★기본 "0" = ★종전(off 재현 CSV 9/9 sha256 동일 확인).
#   근거: quant_infra/2026-10/OPS_DRAFTS_R3_EXEC_2026-10-24.md §6
#         사전등록 quant_infra/prereg/2026-10-24_S2_LIQCAP_FAILOPEN_ENTRY_VALIDBAR.md (30cefc6)
$env:S2_ENTRY_VALID_BAR = "1"                                          # ★거래정지일 신규진입 차단

# ★★★[2026-10-28 채택 · `CAND-2026-10-28-9` · ★★해달별님 결정] MA20 정지봉 오염 진입차단.
#   ★무엇 — 거래정지일(open=high=low=0)의 ★반복 종가가 ★ma20 20일 창에 들어가
#     ★support = ma20 x (1−ep) 를 ★틀린 자리에 세우고 ★가짜 진입 신호를 만든다.
#   ★정밀 설계 — ★ma_period 통째가 아니라 ★sig_raw & ~sig_ex 인 날만 막는다
#     (★광범위 대비 차단 112,592 → 318 종목-일 · 정밀도 34.5% → 83.3%).
#   ★운영 재검정(--dry-run --end 2024-12-31 · 3런) — ★off 재현 8/8 SHA256 비트 동일 ·
#     ★발동 253 종목-일 · ★peak·trough 날짜 동일 · ★MDD −6.48% 불변 ·
#     ★절대손실 26,345,364 → 23,954,994원(−2,390,370) · ⚠️★ΔCAGR −1.05%p(15.66 → 14.61).
#   ⚠️★★「성과 개선」으로 쓰지 말 것 — ★순수 비용이고 ★근거는 ★무결성(가짜 진입 제거)이다.
#     ★선례 S2_EXRIGHTS_BLOCK(③ 0.0242 미달 · 순 −739만 · 무결성 채택)보다 ★5.5배 비싸다.
#   ⚠️★비용의 2/3 는 ★차단이 아니라 ★경로 의존이다(차단 +1,261만 대 신규 −1,349만 + 재배분 −1,287만).
#   ★되돌리기 — ★이 줄을 "0" 으로 바꾸거나 삭제(기본 off).
#   근거: quant_infra/2026-10/S2_RESISTANCE_SYMMETRY_CENSUS_2026-10-28.md §7·§8
#         quant_infra/prereg/2026-10-28_S2_MA20_SKIP_HALT_운영이식.md
$env:S2_MA20_SKIP_HALT = "1"                                   # ★정지봉 오염이 만든 가짜 진입만 차단(정밀)

# ★[2026-08-26 · CAND-2026-08-26-2/-12 · 해달별님 채택결정] 재진입 2회제한(39개월리셋)
#   + 손실비례 쿨다운 병행 게이트 — env게이트 6줄.
#   [무엇을] 청산 종목의 재진입 자격게이트를 완화하되(reentry_relax) mc=2 넘으면 영구
#     차단, reset_days 지나면 카운터 리셋(고갈 방지 · 성과근거 아님 — 원 채택근거는
#     §4-6다). 여기에 손실비례쿨다운(직전청산 1차매수금액대비 손실 -20%이상이면
#     60일간 재진입 자체를 막음)을 병행 — mc=2 단독으로는 못 막던 즉시재진입 참사
#     (내츄럴엔도텍 3연속손절 사례)를 억제.
#   ★§4-5 4셀 실측(순수기준 대비 A+B) — CAGR 14.16→17.39%(+3.23%p) ·
#     MDD −7.81→−10.47%(−2.66%p 악화) · |ΔCAGR/ΔMDD|=1.21>1(★해달별님 채택기준).
#   ⚠️인용 한정 — 「MDD 개선」이 아니라 「재진입허용의 부작용(−7.85%p)을 66% 상쇄」.
#     「반복손실형」(내츄럴엔도텍류)만 방지 — 「돌발악재형」(메지온 FDA임상실패류)은
#     원리적으로 못 막음(§4-2d 관문4 세계지문 확인 완료).
#   ★되돌리기 — 아래 6줄을 지운다(= off = CSV 9/9 비트 동일 · 실측 완료).
#   근거: quant_infra/2026-08/S2_REENTRY_COOLDOWN_2026-08-26.md
#         quant_infra/2026-08/S2_REENTRY_OPSPORT_2026-08-26.md
#         사전등록 quant_infra/prereg/2026-08-26_s2_reentry_cooldown_gate.md
$env:S2_REENTRY_RELAX = "1"                                            # ★재진입 자격게이트 완화
$env:S2_REENTRY_MAX_COUNT = "2"                                        # ★재진입 2회 초과시 영구차단
$env:S2_REENTRY_SIZE_FRAC = "0.75"                                     # ★재진입 매수액 0.75배 축소
# ★★★[2026-10-19 채택 · CAND-2026-10-19-22 · ★★해달별님 발안·결정] 재진입 ★차수별 사이징.
#   ★위 일괄 0.75 를 ★대체한다(곱하지 않는다) — ★2회차 0.70 · ★3회차 0.90.
#   ★근거는 ★성과가 아니라 ★구조다 — 차수별 ★자본가중이 ★V 자(신규 2.876% · 2회차 1.583% = 55% · 3회차 2.650% = 92%).
#   ⚠️★「성과를 개선한다」로 인용 금지(ΔCAGR +0.1779%p 는 ★부트 0/3 구별 불가)
#   ⚠️★「MDD 를 줄인다」로 인용 금지(★F4 보조에서 ★부호 반전 — 024060 단일종목 산물)
#   ★비용 = ★절대손실 +47만원(1.09억 기준 +0.4%) · ★off 재현 ★CSV 9개 비트동일 확인
#   ★되돌리기 — ★이 한 줄을 비우면 ★위 일괄 0.75 로 복귀한다
#   근거: quant_infra/2026-10/S2_REENTRY_SIZE_BY_CT_2026-10-19.md
$env:S2_REENTRY_SIZE_BY_CT = "ct2:0.80,ct3:1.00"                       # ★★[2026-10-19 재채택] 2회차 0.80 / 3회차 1.00 (★일괄 SIZE_FRAC 를 대체 · ★종전 0.70/0.90 → ★운영 재검정 비율 1.071 통과)
$env:S2_REENTRY_RESET_DAYS = "1186"                                    # ★39개월 지나면 카운터 리셋
$env:S2_REENTRY_WINDOW_DAYS = "548"                                  # ★★[2026-09-03 채택] 재진입 판정 기간 창 — 직전 청산일로부터 548 달력일 미만만 재진입

# ★★[2026-09-04 채택 · 해달별님 결정 · CAND-2026-09-02-31] ★낙주필터 영구 폐기 확정.
#   ★배경 — 낙주필터(`S2_ENTRY_MIN_RET5`)는 2026-08-09 에 기각돼 위 210행에서 주석 처리됐다.
#   ★그러나 `knife` 항은 백테스트 코드에 남아 있었고 ★실주문 데몬에는 없었다 = ★두 경로가 달랐다.
#   ★★가격표 = ★**0.0000** — 양 창(결정창 · 프로덕션창) 산출 7파일이 ★sha256까지 일치했다.
#   ★이유 — ENTRY_MIN_RET5 가 None 이라 `knife` 가 ★애초에 붙지 않는다(죽은 코드).
#   ⚠★되돌리려면 ★이 줄을 "1" 로 바꾸거나 지우면 된다(코드 기본값이 "1").
$env:S2_KNIFE = "0"                                                    # ★낙주필터 knife 항 무효화(데몬과 일치)
$env:S2_REENTRY_COOLDOWN_DAYS = "60"                                   # ★손실 임계 초과시 60일 재진입 금지
$env:S2_REENTRY_COOLDOWN_THRESHOLD = "-20.0"                           # ★1차매수금액대비 손실률 임계(%)

# ★★[2026-10-20 채택 · 해달별님 발안·결정 · CAND-2026-10-20-31] ★재진입 카운터 ★신호 갱신 리셋
#   ★무엇을 — 직전 청산 뒤에 ★새 일봉 거래대금 신호(5,000억)가 뜨면 ★`s2_reentry_ct` 를 ★한 칸 되돌린다.
#     ★`export_eod.py:1891` 의 canonical 원형(「새 신호가 떠야 재진입」)을 ★하드 게이트가 아니라
#     ★**리셋**으로 복원한 것이다. ★2026-08-26 `S2_REENTRY_RELAX=1` 이 그 줄을 죽인 뒤
#     ★리셋 경로가 ★`_RESET_DAYS=1186`(39개월) ★하나뿐이어서 ★거래대금이 터져도 안 풀렸다.
#   ★근거 — 결정창 ΔCAGR ★**+1.6852%p**(15.7103 → 17.3955) · ★쌍 블록 부트 ★**3/3 유의**
#     (CI 하한 +0.7761 – +0.8730) · ★F4 잔존율 ★**87.47%**(246종목 분산 · 상위1 12.1%) ·
#     ★peak·trough 7셀 ★전부 동일(2023-11-08/11-23) · ★위기 6구간 낙폭 ★동일 또는 개선
#     (2020 코로나 −3.51% 불변) · ★거래대금 799배 오염 ★반증(효과의 94 – 100%가 청정 구간).
#     → quant_infra/2026-10/S2_REENTRY_SIGNAL_RESET_2026-10-20.md · prereg 커밋 `d05581d`
#   ⚠️★인용 금지 — 「돈을 더 넣지 않고 벌었다」(노출 3.5584 → 3.8898 = +9.3%) ·
#     「MDD 가 그대로다」 단독(peak NAV +14.5% ⇒ ★절대손실 2,537만 → 2,905만 병기) ·
#     「양 창 통과」(★원리적 불가 — 리셋 기계가 `kr_s2_engine.py` 에 없다) ⇒ ★**조건부가 최대**.
#   ⚠️★`_MODE=B`(3,000억+시총10조 · 해달별님 추가 지시)는 ★독립 효과 없음(+0.0514%p · 부트 0/3)
#     이라 ★채택하지 않았다. ★`AB` 도 ★`A` 보다 낮다(17.3784 < 17.3955).
#   ★되돌리기 — ★`S2_REENTRY_SIGNAL_RESET = "0"` ★한 줄(또는 이 3줄 삭제) = ★종전 비트동일.
$env:S2_REENTRY_SIGNAL_RESET = "1"                                     # ★신호 갱신 리셋 on(기본 off)
$env:S2_REENTRY_SIGNAL_MODE = "A"                                      # ★트리거 A — rs > last_exit(5,000억 · 60봉 창)
$env:S2_REENTRY_SIGNAL_STEP = "one"                                    # ★리셋폭 — ct 를 한 칸만(ct=0 완전리셋보다 우위)

# ★★[2026-08-26 채택 · CAND-2026-08-19-9 · 해달별님 결정] 구목표 도달 시 매도 우선 + 추가매수 취소
#   ★무엇을 — add-buy 조건에 「오늘 hi 가 t[0](구목표=1차 매도목표) 을 안 찍었을 것」을 추가한다.
#     찍었으면 add-buy 를 스킵(avg_buy 불변)해 기존 `if not bought:` hi매도 블록이 그대로
#     체결하게 한다 — 매도 로직을 새로 만들지 않고 add-buy 조건 하나만 추가하는 구조.
#   ★왜 — 현행 운영 가드는 4셀 중 1셀만 정확(16/38=42.1%)했다. 회수 대상은 구 지정가로
#     체결됐을 9건(23.7%)이고 방향은 성과 상승(되돌릴 위험 낮음) — 근거는 추정이 아니라
#     주문 규칙(build_order_plan:1082 매도목표가 avg_buy 종속).
#   ★off재현 — 파일해시 완전 일치(결정창 dry-run · CSV 9종 SHA256 전부 동일).
#   ★활성화 실측(현재 채택셋 위) — add-buy 후보 953회 중 397건 발동(사문 아님) ·
#     CAGR 17.39→17.72%(+0.33%p). ⚠️MDD 는 저점사건 교체(2022-03-18→2023-11-08)로
#     §4-2d 관문1 무효 — ΔCAGR 만 유효로 인용한다. F4·부트스트랩·2023-11 사건원인
#     규명은 미실시(2순위 유지 상태에서 채택 — 방향은 확정, 크기 검증은 후속).
#   ⚠️실계좌 감시주문(build_order_plan)에는 미이식 — 시뮬 경로만.
#   ★되돌리기: 이 줄 삭제(기본 0 = 구 동작 비트 동일).
#   근거: quant_infra/2026-08/S2_SAMEBAR_TRUTH_2026-08-19.md §2·§5·§6 D안③
$env:S2_OLDTGT_PRIORITY = "1"                                          # ★구목표 도달시 매도우선+추가매수취소

# ★★[2026-08-26 채택 · CAND-2026-08-22-120 · 해달별님 결정] 무상증자 권리락 진입차단
#   ★무엇을 — backtest.py:294-334(canonical) 로직을 entry-scan 루프에 이식. 종목별
#     하락률이 그날 가격제한폭(2015-06-15 이후 ±30%/이전 ±15%) 밖이면 무상증자 권리락
#     으로 간주해 ma_period(20)거래일 신규진입만 차단(보유 매도는 정상 진행). 룩어헤드 0.
#   ★off재현 — EXRIGHTS_BLOCK=0 dry-run이 -19-9 활성상태 기준선과 정확일치
#     (CAGR 17.72%·MDD −8.65%·완결583).
#   ★활성화 실측 — 원시탐지 601건 · 완결거래 583→574(≈8건 억제) · MDD 동일(−8.65%,
#     같은 낙폭사건=§4-2d 관문1 통과) · CAGR 소폭하락(설계문서 예측한 손해 방향 그대로).
#     ③=0.0242(문턱미달)이나 무결성(가짜신호 차단) 근거로 채택.
#   ⚠️★★[2026-08-27 발견·긴급수정] 이 줄이 커밋 `4165ac2`(2026-08-26)에서 빠져 있었다
#     — 그 커밋 메시지는 "run_eod.ps1 에 반영"이라 적었으나 실제 diff 는
#     S2_OLDTGT_PRIORITY 만 추가했다. export_eod.py 쪽 로직(위 401행)은 이미 있었지만
#     ★이 env 가 없어 기본값 "0"(off)으로 ★하루 동안 운영에서 실제로는 꺼져 있었다.
#     트랜치확대 격자(CAND-2026-08-26-30) 재검정 중 다른 세션이 발견해 즉시 정정.
#   ★되돌리기: 이 줄 삭제(기본 0 = 구 동작 비트 동일).
#   근거: quant_infra/2026-08/S2_EXRIGHTS_BLOCK_2026-08-26.md · CLAUDE.md §8-3
$env:S2_EXRIGHTS_BLOCK = "1"                                           # ★무상증자 권리락 진입차단

# ★★★[2026-09-01 채택 · CAND-2026-09-01-11 · 문턱은 CAND-2026-09-01-14 · ★해달별님 결정]
#   ★갭하락일 물타기 차단 — 그날 시가가 전일 유효봉 종가 대비 -6% 이하로 갭하락했고
#   ★이미 2번 이상 산 종목이면 ★그날 추가매수(3차)를 건너뛴다. 기존 포지션은 손대지 않는다.
#   ★★근거는 ★성과가 아니라 ★구조다:
#     ①★부수 피해 0 — 표적에 걸린 ★이익건이 0건이다(양 창)
#     ②★조율할 파라미터가 없다 — -4 ~ -7% 가 `legs.csv` 해시까지 동일한 밴드다
#     ③⚠️★[2026-09-01 저녁 정정] 종전 「손실을 확정하지 않는다」는 거짓이었다.
#        ★신저가 손절 조건의 `and not bought`(export_eod.py:1366) 때문에 그날 추가매수를
#        하면 손절이 유예되는데, 차단하면 그 유예가 끊겨 ★그날 즉시 손절이 난다.
#        ★실측 — 차단된 4건이 전부 그날 청산(보유 1일). 삼천당제약 04-22 -69,620,780
#        → ★04-08 -30,104,540(14일 조기 · 손실 57% 축소).
#        ★옳은 문구 = 「손실을 키우지 않고 일찍 끊는다」
#        → quant_infra/2026-09/S2_ADDBLOCK_VARIANTS_2026-09-01.md §1
#     ④★★신호 무관 전역 대조를 압도 — 3차를 무조건 없애면(S2_MAX_BUY=2) 결정창
#        ΔCAGR -2.3337%p 인데 갭 조건으로 고르면 +0.3921%p 다(§5단 항목 13 성립)
#   ★실측 — 결정창 ΔCAGR +0.3921%p(저점일 ★동일 · 노출 4.0116 -> 4.0053%) ·
#          프로덕션창 +1.6239%p(⚠️저점일 교체라 그 창 ΔMDD 는 무효) · F4 잔존 100.3%
#   ⚠️★★인용 금지 3 — ①「CAGR 을 +0.39%p 개선한다」(NAV 비율이 2015-05-04 에 고정되고
#     10년 평행하다 = 일회성 점프를 연율화한 값) ②「MDD 를 개선한다」(프로덕션창 저점일 교체)
#     ③「막는 손실 3,048만원」(★68.7%가 규약 A 계상 산물 · 실계좌 몫은 -9,545,020)
#   ⚠️★문턱 -6% 의 근거는 ★프로덕션창뿐이다 — 결정창은 -3 ~ -12 가 NAV 원 단위까지 동일해
#     ★결정창에서 정할 수 없는 축이고, 그 창을 열었으므로 ★홀드아웃 예산은 소진됐다(§4-4).
#   ⚠️★실주문 데몬(kw_watchloop.py)에는 ★이 가드가 없다 — 갭은 이튿날 09:00 에 정해져
#     전날 저녁 계획 시점에 판정할 정보가 원리적으로 없다. 데몬 이식은 별개 축이다.
#   ★되돌리기: 아래 두 줄 삭제(기본 GAP=0 = off = 구 동작 비트 동일 · 파일 해시 4/4 확인함).
#   근거: quant_infra/2026-09/S2_ADDBLOCK_GAP_2026-09-01.md · prereg/2026-09-01_*
$env:S2_ADDBLOCK_GAP = "-6"                                            # ★갭 -6% 이하가 표적
# ★★★[2026-09-01 저녁 ★개정 · CAND-2026-09-01-20 · ★해달별님 결정]
#   ★종전 MIN_BC=2 · MODE=skip(3차만 차단) → ★MIN_BC=1 · MODE=mix 로 바꾼다.
#   ★★혼합안 — ★2차는 종가 매수(종가 <= 지정가일 때만) · ★3차 이상은 차단.
#   ★★왜 — ①(3차 차단)과 ④(2차부터 종가)가 ★서로 다른 사건을 얻는다.
#     결정창 dd<-5% 연도 분포: ①(2015:0 · 2023:33 · 2024:31) · ④(2015:66 · 30 · 9)
#                            ★⑥(2015:0 · 30 · 9) ← 둘 다 얻는다
#   ★사전등록 합격선 ★5/5 충족(prereg 48462b8 · 관문 13런):
#     F4 잔존 97.4/95.2% · 시간절단 4/4 양수 · 창시작점 5/5 양수
#     ★저점일 11/11 동일(양 창 2 + 시간절단 4 + 창시작점 5) ← MDD 근거의 생명선
#     ⑥이 ①과 ④를 양 창 모두 이긴다(결정창 Calmar 2.4119 · 프로덕션창 1.7254)
#   ★실측 — 결정창 MDD -8.6501 -> ★-7.1871% · dd<-5% 66 -> ★39
#           프로덕션창 MDD -12.2308 -> ★-11.6603% · dd<-5% 79 -> ★48
#           ★프로덕션창 CAGR 19.7148 -> ★20.1188%(종전 채택 초과)
#   ⚠️★★인용 금지 — 「CAGR 을 개선한다」. CAGR 은 일관되게 음수다
#     (결정창 -0.2382%p · 시간절단 4/4 음수 · 창시작점 5/5 음수 · 부트 6/6 0 포함).
#     ★옳은 문구 = 「CAGR 을 조금 잃고 MDD 를 크게 얻는다」(결정창 ★1 대 6.1)
#   ⚠️★★미실시 — ★무차입(운영 경로라 lev 1.2 강제) · 프로덕션창 F4·시간절단·창시작점
#   ⚠️★부수 규명 — ★3차 차단의 이득은 ★2015 한 사건뿐이다
#     (창시작 2016 이후 ⑥과 ④의 Calmar 이 소수점까지 같다)
#   ★되돌리기: MIN_BC 를 "2" 로 · MODE 줄 삭제 · SEED_REF 줄 삭제(= 종전 채택안)
#   근거: quant_infra/2026-09/S2_MIX_GATE_2026-09-01.md
$env:S2_ADDBLOCK_MIN_BC = "1"                                          # ★2차부터 표적(1번 이상 산 종목)
$env:S2_ADDBLOCK_MODE = "mix"                                          # ★2차는 종가매수 · 3차 이상은 차단
$env:S2_ADDBLOCK_SEED_REF = "1"                                        # ★ref_close 시드(MIN_BC=1 선결조건)

# ★★★[2026-09-28 신설 · CAND-2026-09-08-4 ★2단계 C] ★9표 적재를 ★단일 트랜잭션 RPC 로.
#   ★★왜 — ★전삭제-재적재 사고가 ★한 달에 ★3번 났다. ★그리고 ★부류가 ★둘이다:
#     2026-08-21 ★`sell_4` CHECK 위반(23514) = ★4xx — ⚠️★재시도 래퍼가 ★원리적으로 못 막는다
#     2026-09-02 ★SystemExit
#     2026-09-25 ★네트워크 단절(35초 초과) — ★`nav_daily` ★500행(1청크)만 남고 ★나머지 0
#                 → ★웹앱 대시보드가 ★3일간 2017 – 2026 공백(해달별님이 화면에서 발견)
#   ★★트랜잭션은 ★둘 다 덮는다 — ★실패하면 ★ROLLBACK 이라 ★종전 데이터가 ★그대로 남는다.
#   ★요청 수 — ★`DELETE x9 + POST x수십(청크 500) + PATCH x1` → ★1
#   ★공백 창 — ★중앙 5.5분 · 최악 20분 → ★0(DELETE + MVCC 라 독자가 항상 완본을 본다)
#
#   ★★실증(2026-09-28 02:04) — ★실적재 성공 · ★행수 검산 통과 ·
#     ★종전 경로(2026-09-27 20:45)와 ★행수가 ★완전히 일치.
#     ★페이로드 ★3.77 MB 가 ★프록시를 통과했다 → ★`S2_EOD_RPC_GZIP` 은 ★불필요(기본 0 유지).
#   ★★그리고 ★첫 시도(09-27 21:30)의 ★실패가 ★설계를 증명했다 —
#     ★`21000 DELETE requires a WHERE clause`(★4xx)가 났는데 ★표는 ★한 행도 안 비었다.
#     ⚠️★종전 경로였다면 ★08-21 사고가 ★그대로 재현됐을 상황이다.
#
#   ⚠️★★선결 — ★`supabase/migrations/2026-09-27_eod_replace.sql` 이 ★적용돼 있어야 한다
#     (★2026-09-27 해달별님이 SQL 편집기에서 적용 · 02:04 실적재로 확인).
#     ★함수가 없으면 ★`PGRST202` 4xx 인데 ★그때도 ★표는 안전하다(전삭제 ★이전에 난다).
#   ⚠️★★성격이 바뀐 것 2 — ★degrade 가 사라진다(전부 아니면 전무):
#     ①`cash_park` CHECK 위반 시 ★그 행만 빼고 살리던 경로
#     ②`trade_legs.hhmm` 컬럼 부재 degrade
#     ★★대신 ★「빈 표」가 ★원리적으로 불가능해진다 — ★부분 성공을 포기하고 ★부분 실패를 없앤다.
#   ★관문 §4-5 ② 통과 — ★off 재현을 ★파일 해시로: ★CSV 9개 ★바이트 동일(불일치 0) ·
#     ★stdout 차이는 ★디렉터리명 2줄뿐(정규화 후 sha16 754b2e2de251ec25 일치).
#   ★탐지 — `check_docs` ★검사 30(빈 표 · ★불변식 nav_daily = daily_counts · 신선도).
#   ★★되돌리기 — ★이 줄을 ★"0" 으로 ★한 줄. ★종전 경로가 ★그대로 남아 있다.
#   근거: quant_infra/2026-09/AUTOTRADE_EOD_ATOMIC_DESIGN_2026-09-11.md §2-4 ·
#         quant_infra/2026-09/S2_DASHBOARD_PARTIAL_LOAD_2026-09-27.md
$env:S2_EOD_RPC = "1"                                                  # ★9표 적재 = 단일 트랜잭션 RPC

# ★★★[2026-10-22 채택 · CAND-2026-10-22-21 · ★★해달별님 발안·결정] 신규상장 첫날 자격 건 — ★진입 한 칸 지연.
#   ★범위 = ★★「상장 후 1회만」(해달별님 지시 — 재진입은 정상 지지선에서 받는다).
#   ★결정창 격자 13점 — ★0.05 가 ★내부 최대(0.04 17.3686 < ★17.5464 > 0.06 17.4408) · 기준선 17.3955 대비 ★+0.1509%p.
#   ★관문 — ★F1 충족 · ★peak·trough 13셀 동일(2023-11-08/11-23) · ★peak NAV 가 ★0.73% 작고 절대손실 ★−212,658원 ·
#     ★MDD −6.5022 대 −6.5022(4자리 동일) · ★노출이 ★줄었다(3.8898 → 3.7975%) · ★효과/rMADd ★1.415 · ★밴드 {0.05, 0.06}.
#   ★이식 검증 — ★off 재현 ★CSV 9개 ★SHA256 동일 · ★on 결과가 ★동결 사본과 ★비트 동일(NAV 534,262,007).
#   ⚠️★인용 금지 — ★「양 창」(★원리적 불가 · 기계가 kr_s2_engine.py 에 없다) · ★「유의하다」(부트 0) · ★「최적」(밴드가 두 점).
#   ★되돌리기 — ★이 한 줄 삭제(기본 0 = off = 종전 비트동일).
#   → quant_infra/2026-10/S2_NEWLIST_STAGE_ENTRY_GRID_2026-10-22.md §10
# ★★★[2026-10-24 ★해달별님 지적 「하나만 작용시켜야 되는 거 아닐까」] ★A 를 끔다.
#   ★★아래 `S2_NEWLIST_TV_SKIP` 과 ★배타다 — ★B 가 첫날 거래대금을 ★0 으로 만들면
#     ★A 의 판정(「자격봉이 상장 첫날인가」)이 ★영구히 거짓이 된다.
#     ★실측 2026-10-24 — B on 에서 `[NEWLIST21] 자격 0 · 진입 지연 0 · 1회적용 0`
#     (B off 일 때는 자격 4,332 · 지연 3,204 · 41종목) · 2026-10-23 2x2 ★⑤셀 = ★④셀 동일.
#   ★★되돌리기 — ⚠️★아래 `S2_NEWLIST_TV_SKIP` 을 끄면 ★이 줄을 ★"0.05" 로 함께 되돌린다.
#     ★그래야 2026-10-22 채택 상태(A 단독)로 돌아간다. ★줄을 지우지 않는 이유가 ★이것이다.
#   → quant_infra/2026-10/S2_NEWLIST_STAGE_ENTRY_GRID_2026-10-22.md §10(원 채택 근거)
$env:S2_NEWLIST_ENTRY_DROP = "0"                                       # ★B 와 배타 — 끔다(종전 0.05)

# ★★★[2026-10-24 채택 · ★해달별님 결정 · CAND-2026-10-22-18] ★신규상장 ★초기 2거래일 거래대금을 ★진입 자격에서 제외.
#   ★★왜 — ★상장 첫날 거래대금은 ★대부분 공모주 유통 물량이고 ★그날 하루뿐이라
#     ★「5,000억 = 이 종목은 충분히 유동적」이라는 ★전제가 ★그 봉에서는 ★거짓이다.
#     ★실측(2026-10-24 · 네오사피엔스 0161M0) — ★상장일 13,259.9억이 ★유일한 5,000억 봉이고
#     ★그 뒤로는 ★최대 953.7억 ⇒ ★그 한 봉이 ★진입 신호를 ★통째로 만들었다.
#   ★성과 아니라 ★무결성 축이다 — ⚠️★가격표는 ★지불한다: ★결정창 CAGR ★17.55 → ★16.34(★−★★1.21%p)
#     · ★MDD ★−6.5022 → ★−6.5011(★사실상 불변) · ★제외 5,000억 초과봉 ★212건 · ★체결 4,518 → 3,978.
#   ⚠️★★`S2_NEWLIST_ENTRY_DROP`(위) 과 ★배타다 — ★이걸 켜면 ★그쪽 자격 판정이 ★영구히 거짓이 돼
#     ★발동이 ★0 이 된다(★실측 `[NEWLIST21] 자격 0 · 진입 지연 0`). ★남겨두어도 ★무해하고
#     ★아래 두 줄을 지우면 ★그쪽이 ★다시 산다(2026-10-23 2x2 ★⑤셀 = ★④셀 로 확인됨).
#   ★되돌리기 — ★아래 `S2_NEWLIST_TV_SKIP` 한 줄을 "0" 으로(기본 off = 종전 비트동일).
#   → quant_infra/2026-10/S2_NEWLIST_2X2_2026-10-23.md §④ · prereg/2026-10-22_S2_신규상장_첫날_거래대금_제외.md
$env:S2_NEWLIST_TV_SKIP      = "1"                                     # ★신규상장 초기 거래대금을 자격에서 제외(기본 off)
$env:S2_NEWLIST_TV_SKIP_DAYS = "7"                                     # ★「초기 7거래일」 — ★★해달별님 지시 2026-10-28(종전 2 · 되돌리기 "2")

$rcExport = Invoke-Py -PyArgs @("s2-trading-web\scripts\export_eod.py") -Tag "export_eod.py" -Fatal  # executions/보유/거래/카운트/후보 적재
# ★[2026-08-24 · CAND-2026-08-24-520] ★try/catch — ★위 서문 참조(로그만 · rc 불변).
$rcEod = $LASTEXITCODE
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] export_eod.py=$rcEod" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(export_eod.py): $($_.Exception.Message)" }
# ★★[2026-11-28 · 5a 켜기 #165 · 결정 5 · 10] 「가짜 켬」 경보 — S2_CA_HOLD_MAP 이 설정됐는데 익스포터가 사전을 안 썼으면 알린다(+ 켠 첫날 한 줄).
#   ★읽기 전용 · 항상 rc 0 · 텔레그램은 S2_CA_HOLD_ALERT="1" 일 때만. ★되돌리기 — 아래 Invoke-Py 한 줄을 지운다.
$rcHoldAlert = Invoke-Py -PyArgs @("ca_hold_alert.py") -Tag "ca_hold_alert.py"   # 5a 사전 사용 점검(읽기 전용)
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] ca_hold_alert.py=$rcHoldAlert" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(ca_hold_alert.py): $($_.Exception.Message)" }
# ★★[2026-11-20 신설 · CAND-2026-11-20-2 · ★★해달별님 「만들어줘」] 미등재 가격 이음매 알림.
#   ★왜 — 등록부(정본 + 증분)는 주식 수가 그날 바뀐 사건만 안다. 무상 · 유상증자 권리락은 원리적으로 못 잡는다.
#     최근 3거래일에 가격제한 밖(종가비 0.70 미만 · 1.30 초과)으로 움직였는데 조정 사건으로 등록되지 않은 종목 중
#     S2 에 닿을 수 있는 것(20일 최대 거래대금 1,000억 이상 또는 그날 주문계획)을 텔레그램으로 알린다(같은 건은 한 번만).
#   ★읽기 전용 · 실패해도 rc 0 · EOD rc 에 영향 없다. ★되돌리기 — 아래 Invoke-Py 한 줄을 지운다.
$rcSeam = Invoke-Py -PyArgs @("ca_seam_alert.py") -Tag "ca_seam_alert.py"   # 미등재 이음매 알림(읽기 전용)
try {
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] ca_seam_alert.py=$rcSeam" | Out-File -Append -Encoding utf8 $log
} catch { Write-Host "[RC] 로그 기록 실패(ca_seam_alert.py): $($_.Exception.Message)" }
# ★CAND-2026-09-08-6 E안(2026-09-11 · 해달별님 「권고대로」) — nav 캘린더(autotrade 의 nav_daily.csv)를 ★16:00 고정 시각이 아니라
#   ★export_eod 완료 직후 ★순차로 갱신한다. ★16:00 이 export_eod 의 전삭제-재적재 창(중앙 5.5분 · 최대 20분)과 겹쳐
#   0행·부분 달력을 읽던 것을 ★정의상 없앤다. 스케줄러 S2_nav_calendar 는 Disabled(되돌리기 = Enable-ScheduledTask).
#   ★되돌리기 — $env:S2_EOD_NAVCAL="0" 한 줄. ★실패해도 EOD rc 에는 영향 없다(아침 08:50 데몬이 다시 갱신한다).
if ($env:S2_EOD_NAVCAL -ne "0") {
    # ★★[2026-10-20 · 0-Y] ★rc 판정 재시도 — ★이것은 rc 가 실제로 온다(실상 rc=1 전례).
    for ($navTry = 1; $navTry -le $retryMax; $navTry++) {
        $navRc = 1
        try {
            & powershell -NoProfile -ExecutionPolicy Bypass -File "C:\aifounders\autotrade\run_nav_calendar.ps1"
            $navRc = $LASTEXITCODE
            "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] run_nav_calendar.ps1=$navRc" | Out-File -Append -Encoding utf8 $log
        } catch {
            "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] run_nav_calendar.ps1 실패: $($_.Exception.Message)" | Out-File -Append -Encoding utf8 $log
        }
        if ($navRc -eq 0) {
            if ($retryOn -and $navTry -gt 1) {
                Write-RetryLog "run_nav_calendar.ps1 ★시도 $navTry/$retryMax 에서 성공"
            }
            break
        }
        if ($retryOn -and $navTry -lt $retryMax) {
            Write-RetryLog "run_nav_calendar.ps1 rc=$navRc — $retryWait 초 뒤 재시도 ($navTry/$retryMax)"
            Start-Sleep -Seconds $retryWait
        } elseif ($retryOn) {
            Write-RetryLog "run_nav_calendar.ps1 ★$retryMax 회 전부 실패 (에 rc=$navRc) — ⚠️★nav_daily.csv 가 낡았다"
        }
    }
}
# ★★★[2026-11-06 · B3 · CAND-2026-09-28-6 · ★★해달별님 결재 「권고대로」(DECISION_BATCH_2026-11-06 B3)]
#   ★스톱 발동가 대조 감사(`autotrade\kw_stop_audit.py`)를 ★매 EOD 끝에 ★1회 돈다 — ★★읽기 전용(ka10075 조회 · 주문 0).
#   ★무엇 — ★오늘 플랜(`results\daily_order_plan_archive\<오늘>.csv` · 위 export_eod 가 방금 썼다)의
#     ★`stop` + `newlow_stop` 행 `trigger_price` 를 ★계좌 미체결의 `stop_pric` 과 맞대고
#     ★사이드카 `autotrade\results\stop_audit_<오늘>.json` 을 남긴다(종결 = 10개 · experiment_triggers.tsv).
#   ★★순서가 계약이다 — ★export_eod(플랜 아카이브) ★뒤에 와야 ★당일 플랜과 비교된다.
#   ⚠️★rc 는 ★EOD rc 에 ★섞지 않는다(-Fatal 없음 · try/catch · 로그만) — ★감사가 실패해도 EOD 는 종전대로 끝난다.
#   ★★되돌리기 — ★아래 `$env:S2_STOP_AUDIT` 줄 삭제(기본 미설정 = 안 돈다 = 종전 흐름 바이트 동일).
$env:S2_STOP_AUDIT = "1"                                               # ★스톱 발동가 대조 감사(읽기 전용) · 매 EOD 1회
if ($env:S2_STOP_AUDIT -eq "1") {
    try {
        $auditRc = Invoke-Py -PyArgs @("C:\aifounders\autotrade\kw_stop_audit.py") -Tag "kw_stop_audit.py"
        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] kw_stop_audit.py=$auditRc (EOD rc 와 무관)" | Out-File -Append -Encoding utf8 $log
    } catch {
        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] kw_stop_audit.py 실패: $($_.Exception.Message)" | Out-File -Append -Encoding utf8 $log
    }
}
# ★[2026-12-01 · CAND-2026-11-21-11 · 해달별님 「권고대로」] 정규장(09:00 – 15:30) 거래량 · 거래대금 그날분 수집 — 키움 ka10030 조회만(약 80초 · 주문 0).
#   ★kr_daily_reg.db 에만 쓴다(멱등 · 있는 행은 안 바꾼다) · stock_cache.db 와 읽는 쪽은 바꾸지 않는다(값 사용은 별도 결재).
#   ⚠️2026-12-01 실측 — 15:42 조회와 20:38 조회를 맞대면 거래대금은 4,144종목 전부 같고 거래량은 11종목이 더 크다(+0.18 – +26% · 원인 미확인).
#     이 시각(EOD)에 받는 거래량은 15:30 직후 값과 몇 종목에서 다를 수 있다. rc 는 EOD rc 에 섞지 않는다. 결과 = s2_method\results\.reg_daily_last.json
#   ★rc!=0 이면 위 재시도 설정(S2_EOD_RETRY)대로 다시 돈다(2026-12-01 키움 접속 오류 -995 가 한 번 나고 재시도에 성공).
#   ★되돌리기 — 이 블록 위에 $env:S2_REG_DAILY_COLLECT = "0" 한 줄(또는 블록 삭제).
if ($env:S2_REG_DAILY_COLLECT -ne "0") {
    for ($regTry = 1; $regTry -le $retryMax; $regTry++) {
        $regRc = 1
        try {
            $regRc = Invoke-Py -PyArgs @("reg_daily_collect.py") -Tag "reg_daily_collect.py"
            "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] reg_daily_collect.py=$regRc (EOD rc 와 무관)" | Out-File -Append -Encoding utf8 $log
        } catch {
            "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  [RC] reg_daily_collect.py 실패: $($_.Exception.Message)" | Out-File -Append -Encoding utf8 $log
        }
        if ($regRc -eq 0) {
            if ($retryOn -and $regTry -gt 1) { Write-RetryLog "reg_daily_collect.py ★시도 $regTry/$retryMax 에서 성공" }
            break
        }
        if ($retryOn -and $regTry -lt $retryMax) {
            Write-RetryLog "reg_daily_collect.py rc=$regRc — $retryWait 초 뒤 재시도 ($regTry/$retryMax)"
            Start-Sleep -Seconds $retryWait
        } elseif ($retryOn) {
            Write-RetryLog "reg_daily_collect.py ★$retryMax 회 전부 실패 (rc=$regRc) — 그날 정규장 거래량이 비었다"
        }
    }
}
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  ===== eod done =====" | Out-File -Append -Encoding utf8 $log
