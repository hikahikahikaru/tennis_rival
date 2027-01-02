-- Issue #87 STEP 3-E: 訂正リクエストのRLS・権限結合テスト。
-- 専用DB上で実行し、すべての変更をROLLBACKする。
\set ON_ERROR_STOP on
BEGIN;

CREATE TEMP TABLE rls_test_matches(case_name TEXT PRIMARY KEY, match_id UUID NOT NULL);
CREATE TEMP TABLE rls_test_disputes(case_name TEXT PRIMARY KEY, dispute_id UUID NOT NULL);
GRANT SELECT, INSERT, UPDATE, DELETE ON rls_test_matches, rls_test_disputes TO authenticated;
GRANT SELECT ON rls_test_matches, rls_test_disputes TO anon;

CREATE OR REPLACE FUNCTION pg_temp.assert_failure(p_sql TEXT, p_state TEXT)
RETURNS VOID LANGUAGE plpgsql AS $fn$
DECLARE s TEXT;
BEGIN
  BEGIN EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS s = RETURNED_SQLSTATE;
    IF s <> p_state THEN RAISE EXCEPTION 'unexpected SQLSTATE: %', s; END IF;
    RETURN;
  END;
  RAISE EXCEPTION 'expected failure did not occur';
END;
$fn$;

-- Aが試合1、Bが試合2を登録し、B/Cが訂正依頼者になる状態を作る。
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
INSERT INTO rls_test_matches VALUES
  ('match1', public.create_singles_match(now(), 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222',
    '[{"score1":6,"score2":4}]'::jsonb, gen_random_uuid()));
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
INSERT INTO rls_test_matches VALUES
  ('match2', public.create_singles_match(now(), 1::smallint,
    '22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333',
    '[{"score1":6,"score2":4}]'::jsonb, gen_random_uuid()));

SET LOCAL ROLE postgres;
UPDATE public.matches m SET confirmation_deadline = now() + interval '24 hours'
FROM rls_test_matches t WHERE t.match_id = m.match_id;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
INSERT INTO rls_test_disputes VALUES ('dispute1', public.create_match_dispute(
  (SELECT match_id FROM rls_test_matches WHERE case_name='match1'), 'first', '[{"score1":4,"score2":6}]'));
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
INSERT INTO rls_test_disputes VALUES ('dispute2', public.create_match_dispute(
  (SELECT match_id FROM rls_test_matches WHERE case_name='match2'), 'second', '[{"score1":4,"score2":6}]'));

-- 一覧、ID指定、match_id指定、COUNT、親子JOINを各ユーザーで確認する。
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$ BEGIN
  IF (SELECT count(*) FROM public.match_disputes) <> 1
    OR (SELECT count(*) FROM public.match_disputes WHERE match_id=(SELECT match_id FROM rls_test_matches WHERE case_name='match2')) <> 0
    OR (SELECT count(*) FROM public.match_dispute_set_scores) <> 1
    OR (SELECT count(*) FROM public.match_disputes d JOIN public.match_dispute_set_scores s USING(dispute_id)) <> 1
    OR NOT EXISTS (SELECT 1 FROM public.match_disputes WHERE dispute_id=(SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute1'))
    OR EXISTS (SELECT 1 FROM public.match_disputes WHERE dispute_id=(SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute2'))
  THEN RAISE EXCEPTION 'user A visibility failed'; END IF;
END $$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
DO $$ BEGIN
  IF (SELECT count(*) FROM public.match_disputes) <> 2
    OR (SELECT count(*) FROM public.match_dispute_set_scores) <> 2
    OR (SELECT count(*) FROM public.match_disputes d JOIN public.match_dispute_set_scores s USING(dispute_id)) <> 2
  THEN RAISE EXCEPTION 'user B visibility failed'; END IF;
END $$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
DO $$ BEGIN
  IF (SELECT count(*) FROM public.match_disputes) <> 1
    OR NOT EXISTS (SELECT 1 FROM public.match_disputes WHERE dispute_id=(SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute2'))
    OR EXISTS (SELECT 1 FROM public.match_disputes WHERE dispute_id=(SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute1'))
  THEN RAISE EXCEPTION 'user C visibility failed'; END IF;
END $$;

-- status 2/3も依頼者・登録者には見え、第三者には見えない。
SET LOCAL ROLE postgres;
UPDATE public.match_disputes SET status=2, responded_by='11111111-1111-1111-1111-111111111111', responded_at=now()
WHERE dispute_id=(SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute1');
UPDATE public.match_disputes SET status=3, responded_by='22222222-2222-2222-2222-222222222222', responded_at=now(), rejection_reason='rejected'
WHERE dispute_id=(SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute2');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$ BEGIN IF (SELECT count(*) FROM public.match_disputes) <> 1 THEN RAISE EXCEPTION 'status 2 visibility failed'; END IF; END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
DO $$ BEGIN IF (SELECT count(*) FROM public.match_disputes) <> 1 THEN RAISE EXCEPTION 'status 3 visibility failed'; END IF; END $$;

-- anonはSELECT権限自体がなく、authenticatedの直接書き込みも拒否される。
SET LOCAL ROLE anon;
SELECT pg_temp.assert_failure('SELECT count(*) FROM public.match_disputes', '42501');
SELECT pg_temp.assert_failure('INSERT INTO public.match_disputes(match_id,user_id,reason) VALUES (gen_random_uuid(), gen_random_uuid(), ''x'')', '42501');
SELECT pg_temp.assert_failure('UPDATE public.match_disputes SET reason=''x''', '42501');
SELECT pg_temp.assert_failure('DELETE FROM public.match_disputes', '42501');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
SELECT pg_temp.assert_failure('INSERT INTO public.match_disputes(match_id,user_id,reason) VALUES (gen_random_uuid(), auth.uid(), ''x'')', '42501');
SELECT pg_temp.assert_failure('UPDATE public.match_disputes SET reason=''x''', '42501');
SELECT pg_temp.assert_failure('DELETE FROM public.match_disputes', '42501');
SELECT pg_temp.assert_failure('INSERT INTO public.match_dispute_set_scores(dispute_id,set_no,score1,score2) VALUES (gen_random_uuid(),1,1,0)', '42501');
SELECT pg_temp.assert_failure('UPDATE public.match_dispute_set_scores SET score1=1', '42501');
SELECT pg_temp.assert_failure('DELETE FROM public.match_dispute_set_scores', '42501');

DO $$ BEGIN
  IF has_table_privilege('anon','public.match_disputes','TRUNCATE')
    OR has_table_privilege('authenticated','public.match_disputes','TRUNCATE')
    OR has_any_column_privilege('authenticated','public.match_disputes','INSERT')
  THEN RAISE EXCEPTION 'unexpected write privilege'; END IF;
END $$;

-- RPCと補助関数の実行権限および戻り値を確認する。
SET LOCAL ROLE anon;
SELECT pg_temp.assert_failure('SELECT public.create_match_dispute(NULL, ''x'', ''[]''::jsonb)', '42501');
SELECT pg_temp.assert_failure('SELECT private.can_view_match_dispute(NULL)', '42501');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$ BEGIN
  IF NOT private.can_view_match_dispute((SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute1'))
    OR private.can_view_match_dispute((SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute2'))
    OR private.can_view_match_dispute(NULL) THEN RAISE EXCEPTION 'view helper result failed'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub', '', true);
DO $$ BEGIN
  IF private.can_view_match_dispute((SELECT dispute_id FROM rls_test_disputes WHERE case_name='dispute1')) THEN
    RAISE EXCEPTION 'anonymous helper result failed'; END IF;
END $$;

-- STEP 3-D持ち越し: 制約を無効化せず、管理者が不整合行を準備する。
SET LOCAL ROLE postgres;
CREATE TEMP TABLE bad_matches(case_name TEXT PRIMARY KEY, match_id UUID NOT NULL);
INSERT INTO bad_matches VALUES
  ('non_singles', gen_random_uuid()), ('one_participant', gen_random_uuid()),
  ('three_participants', gen_random_uuid()), ('registered_null', gen_random_uuid()),
  ('registered_not_participant', gen_random_uuid()), ('score1_null', gen_random_uuid()),
  ('score1_not_participant', gen_random_uuid());
INSERT INTO public.matches(match_id,dt_match,match_type,total_set_amount,winner,dt_created,dt_updated,registered_by,confirmation_status,confirmation_deadline,confirmed_at,score1_user_id,client_request_id)
SELECT match_id, now(), CASE WHEN case_name='non_singles' THEN 2 ELSE 1 END, 1,
  '11111111-1111-1111-1111-111111111111', now(), now(),
  CASE WHEN case_name IN ('registered_null','score1_null') THEN NULL
       WHEN case_name='registered_not_participant' THEN '33333333-3333-3333-3333-333333333333'::uuid
       ELSE '11111111-1111-1111-1111-111111111111'::uuid END,
  1, now()+interval '24 hours', NULL,
  CASE WHEN case_name='score1_null' THEN NULL
       WHEN case_name='score1_not_participant' THEN '33333333-3333-3333-3333-333333333333'::uuid
       ELSE '11111111-1111-1111-1111-111111111111'::uuid END,
  gen_random_uuid()
FROM bad_matches;
INSERT INTO public.match_participants(match_id,participant_id)
SELECT match_id, '11111111-1111-1111-1111-111111111111'::uuid FROM bad_matches;
INSERT INTO public.match_participants(match_id,participant_id)
SELECT match_id, '22222222-2222-2222-2222-222222222222'::uuid FROM bad_matches
WHERE case_name <> 'one_participant';
INSERT INTO public.match_participants(match_id,participant_id)
SELECT match_id, '33333333-3333-3333-3333-333333333333'::uuid FROM bad_matches
WHERE case_name = 'three_participants';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
SELECT pg_temp.assert_failure('SELECT public.create_match_dispute((SELECT match_id FROM bad_matches WHERE case_name=''non_singles''), ''x'', ''[{"score1":4,"score2":6}]''::jsonb)', '42501');
SELECT pg_temp.assert_failure('SELECT public.create_match_dispute((SELECT match_id FROM bad_matches WHERE case_name=''one_participant''), ''x'', ''[{"score1":4,"score2":6}]''::jsonb)', '42501');
SELECT pg_temp.assert_failure('SELECT public.create_match_dispute((SELECT match_id FROM bad_matches WHERE case_name=''three_participants''), ''x'', ''[{"score1":4,"score2":6}]''::jsonb)', '42501');
SELECT pg_temp.assert_failure('SELECT public.create_match_dispute((SELECT match_id FROM bad_matches WHERE case_name=''registered_null''), ''x'', ''[{"score1":4,"score2":6}]''::jsonb)', '42501');
SELECT pg_temp.assert_failure('SELECT public.create_match_dispute((SELECT match_id FROM bad_matches WHERE case_name=''registered_not_participant''), ''x'', ''[{"score1":4,"score2":6}]''::jsonb)', '42501');
SELECT pg_temp.assert_failure('SELECT public.create_match_dispute((SELECT match_id FROM bad_matches WHERE case_name=''score1_null''), ''x'', ''[{"score1":4,"score2":6}]''::jsonb)', '42501');
SELECT pg_temp.assert_failure('SELECT public.create_match_dispute((SELECT match_id FROM bad_matches WHERE case_name=''score1_not_participant''), ''x'', ''[{"score1":4,"score2":6}]''::jsonb)', '42501');

ROLLBACK;
