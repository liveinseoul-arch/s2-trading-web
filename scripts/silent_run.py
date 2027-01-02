#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""quantBacktest 의 input() 사용 스크립트(13_, 14_)를 비대화식으로 실행.

PowerShell 5.1 의 stdin pipe 가 UTF-16 BOM 을 prepend 해 Python input() 이
\\ufeff 를 받아 datetime.strptime 등에서 깨지는 문제를 회피한다.

방식: builtins.input 을 빈 문자열 반환으로 monkey-patch 후, 대상 스크립트를
파일로 import 하고 main() 을 직접 호출. stdin pipe 를 전혀 사용하지 않는다.

사용:
  python silent_run.py C:/quantBacktest/14_RS_KR_pykrx.py
  python silent_run.py C:/quantBacktest/13_RS_US_screen.py

[2027-01-02 · 인계 #135] SILENT_RUN_RC=1 이면 대상이 실패(sys.exit(0 아님) · 예외)했을 때 그 코드로 끝낸다.
  기본(미설정)은 종전 그대로 늘 0 — 그래서 런처 관문(RunPyGate)이 14_RS_KR 의 실패를 못 봤다.
"""
import sys
import os
import builtins
import importlib.util
import traceback


def fake_input(prompt=""):
    if prompt:
        print(f"{prompt}(auto: enter)", flush=True)
    return ""


builtins.input = fake_input


def run(path):
    name = "silent_" + os.path.basename(path).replace(".", "_")
    print(f"\n>>> silent run: {path}", flush=True)
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    try:
        spec.loader.exec_module(mod)
        if hasattr(mod, "main"):
            mod.main()
    except SystemExit as e:
        code = e.code if e.code is not None else 0
        print(f"<<< {path} sys.exit({code})", flush=True)
        return code if isinstance(code, int) else 1
    except Exception:
        traceback.print_exc()
        print(f"<<< {path} FAILED", flush=True)
        return 1
    return 0


def main():
    if len(sys.argv) < 2:
        print("usage: silent_run.py <script1.py> [<script2.py> ...]", file=sys.stderr)
        sys.exit(2)
    rcs = [run(p) for p in sys.argv[1:]]
    print("\nsilent_run.py DONE")
    if os.environ.get("SILENT_RUN_RC") == "1" and any(rcs):
        sys.exit(next(rc for rc in rcs if rc))


if __name__ == "__main__":
    main()
