-- =====================================================================
-- rs_weekly_swap 함수 수준 statement_timeout 60s
--   2026-12-22 · 해달별님 결재 · 인계 quant_infra/2026-12/HANDOFF_2026-12-21.md #69
--   운영 DB(s2-trading)에 2026-12-22 적용 완료(Supabase migration 이름 rs_weekly_swap_statement_timeout_60s)
-- =====================================================================
--
-- [왜]
--   2026-10-20_rs_weekly_swap.sql 의 함수 본문 첫 줄 `set local statement_timeout = '300s'` 는
--   이미 돌고 있는 호출의 타이머를 바꾸지 못한다. service_role 에는 역할 한도가 없어
--   접속 역할 authenticator 의 statement_timeout=8s 가 실효 한도였다.
--   실측(2026-12-22 edge_logs): JP swap 6.3초 성공 · US swap 9.2초에 57014(statement timeout) 실패.
--   US 는 12-19 · 12-22 연속 실패(rs_universe_weekly US 62,313행 · 인덱스 5개).
--
-- [무엇을]
--   함수 수준 설정 — PostgREST RPC 호출에 적용된다(Supabase 문서 Timeouts「Function level」·
--   클라이언트 API 최대 60s). 이 함수 하나만 바뀐다. 본표 · 스테이징 · 다른 역할은 그대로.
--
-- [되돌리기]
--   alter function public.rs_weekly_swap(text[], boolean, text) reset statement_timeout;
--   notify pgrst, 'reload schema';
-- =====================================================================

alter function public.rs_weekly_swap(text[], boolean, text) set statement_timeout = '60s';
notify pgrst, 'reload schema';
notify pgrst, 'reload config';
