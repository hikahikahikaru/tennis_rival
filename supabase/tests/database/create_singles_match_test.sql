-- Issue #87 STEP 3-C: create_singles_match のローカル結合テスト。
-- 実行後は必ずROLLBACKされるため、専用DBに永続データを残さない。
\set ON_ERROR_STOP on
BEGIN;

-- seedのユーザーをA/B/Cとして使用する。
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.users
    WHERE user_id IN (
      '11111111-1111-1111-1111-111111111111'::uuid,
      '22222222-2222-2222-2222-222222222222'::uuid,
      '33333333-3333-3333-3333-333333333333'::uuid
    )
  ) THEN
    RAISE EXCEPTION 'seed users are missing';
  END IF;
END;
$$;

-- テスト用の試合は管理者権限で準備し、RPC呼び出しはauthenticatedで行う。
INSERT INTO public.matches (
  match_id, dt_match, match_type, total_set_amount, registered_by,
  score1_user_id, confirmation_status, confirmation_deadline
) VALUES
  ('87000000-0000-0000-0000-000000000001', now() - interval '1 day', 1,
   1, '11111111-1111-1111-1111-111111111111',
   '11111111-1111-1111-1111-111111111111', 1, now() + interval '24 hours'),
  ('87000000-0000-0000-0000-000000000002', now() - interval '1 day', 1,
   3, '11111111-1111-1111-1111-111111111111',
   '11111111-1111-1111-1111-111111111111', 1, now() + interval '24 hours'),
  ('87000000-0000-0000-0000-000000000003', now() - interval '1 day', 1,
   3, '11111111-1111-1111-1111-111111111111',
   '11111111-1111-1111-1111-111111111111', 1, now() + interval '24 hours'),
  ('87000000-0000-0000-0000-000000000004', now() - interval '1 day', 1,
   3, '11111111-1111-1111-1111-111111111111',
   '11111111-1111-1111-1111-111111111111', 1, now() + interval '24 hours'),
  ('87000000-0000-0000-0000-000000000005', now() - interval '1 day', 1,
   1, '11111111-1111-1111-1111-111111111111',
   '11111111-1111-1111-1111-111111111111', 1, now() + interval '24 hours'),
  ('87000000-0000-0000-0000-000000000006', now() - interval '1 day', 1,
   3, '11111111-1111-1111-1111-111111111111',
   '11111111-1111-1111-1111-111111111111', 1, now() + interval '24 hours');

INSERT INTO public.match_participants (match_id, participant_id)
SELECT match_id, user_id
FROM (VALUES
  ('87000000-0000-0000-0000-000000000001'::uuid, '11111111-1111-1111-1111-111111111111'::uuid),
  ('87000000-0000-0000-0000-000000000001'::uuid, '22222222-2222-2222-2222-222222222222'::uuid),
  ('87000000-0000-0000-0000-000000000002'::uuid, '11111111-1111-1111-1111-111111111111'::uuid),
  ('87000000-0000-0000-0000-000000000002'::uuid, '22222222-2222-2222-2222-222222222222'::uuid),
  ('87000000-0000-0000-0000-000000000003'::uuid, '11111111-1111-1111-1111-111111111111'::uuid),
  ('87000000-0000-0000-0000-000000000003'::uuid, '22222222-2222-2222-2222-222222222222'::uuid),
  ('87000000-0000-0000-0000-000000000004'::uuid, '11111111-1111-1111-1111-111111111111'::uuid),
  ('87000000-0000-0000-0000-000000000004'::uuid, '22222222-2222-2222-2222-222222222222'::uuid),
  ('87000000-0000-0000-0000-000000000005'::uuid, '11111111-1111-1111-1111-111111111111'::uuid),
  ('87000000-0000-0000-0000-000000000005'::uuid, '22222222-2222-2222-2222-222222222222'::uuid),
  ('87000000-0000-0000-0000-000000000006'::uuid, '11111111-1111-1111-1111-111111111111'::uuid),
  ('87000000-0000-0000-0000-000000000006'::uuid, '22222222-2222-2222-2222-222222222222'::uuid)
) AS v(match_id, user_id);

-- 異常系のSQLSTATEとメッセージを検証する共通ヘルパー。
CREATE OR REPLACE FUNCTION pg_temp.assert_create_failure(
  p_dt_match TIMESTAMPTZ,
  p_total_set_amount SMALLINT,
  p_score1_user_id UUID,
  p_score2_user_id UUID,
  p_set_scores JSONB,
  p_client_request_id UUID,
  p_expected_state TEXT,
  p_expected_message TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
AS $fn$
DECLARE
  actual_state TEXT;
  actual_message TEXT;
BEGIN
  BEGIN
    PERFORM public.create_singles_match(
      p_dt_match, p_total_set_amount, p_score1_user_id,
      p_score2_user_id, p_set_scores, p_client_request_id
    );
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS
      actual_state = RETURNED_SQLSTATE,
      actual_message = MESSAGE_TEXT;
    IF actual_state <> p_expected_state
      OR (p_expected_message IS NOT NULL
          AND actual_message <> p_expected_message) THEN
      RAISE EXCEPTION 'unexpected SQLSTATE/message: % / %',
        actual_state, actual_message;
    END IF;
    RETURN;
  END;
  RAISE EXCEPTION 'expected create_singles_match to fail';
END;
$fn$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
DO $$ BEGIN
  IF auth.uid() <> '22222222-2222-2222-2222-222222222222'::uuid THEN
    RAISE EXCEPTION 'auth.uid context mismatch';
  END IF;
END $$;

-- 正常系: 1セット、3セット、逆転、タイブレーク、過去日付。
SELECT public.create_singles_match(
  '2026-01-01T10:00:00Z'::timestamptz, 1::smallint,
  '22222222-2222-2222-2222-222222222222',
  '11111111-1111-1111-1111-111111111111',
  '[{"score1":6,"score2":4}]'::jsonb,
  '87000000-0000-0000-0000-000000000101'::uuid
);
SELECT public.create_singles_match(
  '2026-01-02T10:00:00Z'::timestamptz, 3::smallint,
  '22222222-2222-2222-2222-222222222222',
  '11111111-1111-1111-1111-111111111111',
  '[{"score1":6,"score2":4},{"score1":6,"score2":3}]'::jsonb,
  '87000000-0000-0000-0000-000000000102'::uuid
);
SELECT public.create_singles_match(
  '2026-01-03T10:00:00Z'::timestamptz, 3::smallint,
  '22222222-2222-2222-2222-222222222222',
  '11111111-1111-1111-1111-111111111111',
  '[{"score1":6,"score2":4},{"score1":3,"score2":6},{"score1":6,"score2":2}]'::jsonb,
  '87000000-0000-0000-0000-000000000103'::uuid
);
SELECT public.create_singles_match(
  '2026-01-04T10:00:00Z'::timestamptz, 3::smallint,
  '22222222-2222-2222-2222-222222222222',
  '11111111-1111-1111-1111-111111111111',
  '[{"score1":4,"score2":6},{"score1":3,"score2":6}]'::jsonb,
  '87000000-0000-0000-0000-000000000104'::uuid
);
SELECT public.create_singles_match(
  '2026-01-05T10:00:00Z'::timestamptz, 1::smallint,
  '22222222-2222-2222-2222-222222222222',
  '11111111-1111-1111-1111-111111111111',
  '[{"score1":7,"score2":6,"tScore1":7,"tScore2":5}]'::jsonb,
  '87000000-0000-0000-0000-000000000105'::uuid
);

DO $$
DECLARE r RECORD;
BEGIN
  SELECT count(*) AS matches, count(*) FILTER (WHERE registered_by = '22222222-2222-2222-2222-222222222222'::uuid) AS registered
  INTO r FROM public.matches WHERE client_request_id::text LIKE '87000000-0000-0000-0000-00000000010%';
  IF r.matches <> 5 OR r.registered <> 5 THEN RAISE EXCEPTION 'normal match assertions failed'; END IF;
  IF EXISTS (SELECT 1 FROM public.matches m WHERE m.client_request_id::text LIKE '87000000-0000-0000-0000-00000000010%'
    AND (m.score1_user_id <> '22222222-2222-2222-2222-222222222222'::uuid OR m.confirmation_status <> 1
      OR m.confirmed_at IS NOT NULL OR m.confirmation_deadline <> m.dt_created + interval '24 hours'))
  THEN RAISE EXCEPTION 'confirmation fields assertion failed'; END IF;
  IF (SELECT winner FROM public.matches WHERE client_request_id = '87000000-0000-0000-0000-000000000101'::uuid)
      <> '22222222-2222-2222-2222-222222222222'::uuid
    OR (SELECT winner FROM public.matches WHERE client_request_id = '87000000-0000-0000-0000-000000000104'::uuid)
      <> '11111111-1111-1111-1111-111111111111'::uuid
    OR (SELECT set_winner FROM public.set_scores ss JOIN public.matches m USING (match_id)
        WHERE m.client_request_id = '87000000-0000-0000-0000-000000000105'::uuid)
      <> '22222222-2222-2222-2222-222222222222'::uuid
    OR (SELECT t_score1 FROM public.set_scores ss JOIN public.matches m USING (match_id)
        WHERE m.client_request_id = '87000000-0000-0000-0000-000000000105'::uuid) <> 7
    OR (SELECT t_score2 FROM public.set_scores ss JOIN public.matches m USING (match_id)
        WHERE m.client_request_id = '87000000-0000-0000-0000-000000000105'::uuid) <> 5
  THEN RAISE EXCEPTION 'winner or tiebreak assertion failed'; END IF;
  IF (SELECT count(*) FROM public.match_participants mp JOIN public.matches m USING (match_id)
      WHERE m.client_request_id::text LIKE '87000000-0000-0000-0000-00000000010%') <> 10
  THEN RAISE EXCEPTION 'participant count assertion failed'; END IF;
  IF (SELECT count(*) FROM public.set_scores ss JOIN public.matches m USING (match_id)
      WHERE m.client_request_id::text LIKE '87000000-0000-0000-0000-00000000010%') <> 9
  THEN RAISE EXCEPTION 'set score count assertion failed'; END IF;
END $$;

-- 冪等性: 同一ユーザーの再送は同じ試合を返し、日時と関連行を増やさない。
SELECT public.create_singles_match(
  '2026-01-01T10:00:00Z'::timestamptz, 1::smallint,
  '22222222-2222-2222-2222-222222222222',
  '11111111-1111-1111-1111-111111111111',
  '[{"score1":6,"score2":4}]'::jsonb,
  '87000000-0000-0000-0000-000000000101'::uuid
);
DO $$ BEGIN
  IF (SELECT count(*) FROM public.matches WHERE client_request_id = '87000000-0000-0000-0000-000000000101'::uuid) <> 1
    OR (SELECT count(*) FROM public.match_participants mp JOIN public.matches m USING (match_id)
        WHERE m.client_request_id = '87000000-0000-0000-0000-000000000101'::uuid) <> 2
    OR (SELECT count(*) FROM public.set_scores ss JOIN public.matches m USING (match_id)
        WHERE m.client_request_id = '87000000-0000-0000-0000-000000000101'::uuid) <> 1
  THEN RAISE EXCEPTION 'idempotency assertion failed'; END IF;
END $$;

-- p_set_scoresが原因で途中失敗しても、RPC内のINSERTは残らない。
SELECT pg_temp.assert_create_failure(
  '2026-01-01T10:00:00Z'::timestamptz, 1::smallint,
  '22222222-2222-2222-2222-222222222222'::uuid,
  '11111111-1111-1111-1111-111111111111'::uuid,
  '[{"score1":6,"score2":4},{"score1":1,"score2":0}]',
  '87000000-0000-0000-0000-000000000201',
  'P0001', 'set_scores must contain between 1 and total_set_amount rows'
);
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM public.matches WHERE client_request_id = '87000000-0000-0000-0000-000000000201'::uuid)
    OR EXISTS (SELECT 1 FROM public.match_participants mp JOIN public.matches m USING (match_id)
      WHERE m.client_request_id = '87000000-0000-0000-0000-000000000201'::uuid)
    OR EXISTS (SELECT 1 FROM public.set_scores ss JOIN public.matches m USING (match_id)
      WHERE m.client_request_id = '87000000-0000-0000-0000-000000000201'::uuid)
  THEN RAISE EXCEPTION 'partial registration remained after failure'; END IF;
END $$;

-- NULL、形式、JSON、勝敗、タイブレークの入力異常。
SELECT pg_temp.assert_create_failure(NULL::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":4}]', gen_random_uuid(), '22004', 'required match registration value is null');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, NULL::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":4}]', gen_random_uuid(), '22004', 'required match registration value is null');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 2::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":4}]', gen_random_uuid(), 'P0001', 'unsupported match format');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 5::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":4}]', gen_random_uuid(), 'P0001', 'unsupported match format');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, NULL::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":4}]', gen_random_uuid(), '42501', 'score1_user_id must match authenticated user');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, NULL::uuid, '[{"score1":6,"score2":4}]', gen_random_uuid(), '22004', 'required match registration value is null');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":4}]', NULL::uuid, '22004', 'required match registration value is null');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '99999999-9999-9999-9999-999999999999'::uuid, '[{"score1":6,"score2":4}]', gen_random_uuid(), '23503');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, NULL::jsonb, gen_random_uuid(), 'P0001', 'set_scores must be a JSON array');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, 'null'::jsonb, gen_random_uuid(), 'P0001', 'set_scores must be a JSON array');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '{"score1":6}'::jsonb, gen_random_uuid(), 'P0001', 'set_scores must be a JSON array');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[]'::jsonb, gen_random_uuid(), 'P0001', 'set_scores must contain between 1 and total_set_amount rows');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[1]'::jsonb, gen_random_uuid(), 'P0001', 'score1 and score2 must be integers');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":null,"score2":4}]'::jsonb, gen_random_uuid(), 'P0001', 'score1 and score2 must be integers');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":-1,"score2":4}]'::jsonb, gen_random_uuid(), 'P0001', 'scores must not be negative');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6.5,"score2":4}]'::jsonb, gen_random_uuid(), 'P0001', 'score1 and score2 must be integers');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":"6","score2":4}]'::jsonb, gen_random_uuid(), 'P0001', 'score1 and score2 must be integers');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":32768,"score2":4}]'::jsonb, gen_random_uuid(), '22003');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 3::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":4},{"score1":4,"score2":6}]'::jsonb, gen_random_uuid(), 'P0001', 'match winner is not determined');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":4},{"score1":6,"score2":0}]'::jsonb, gen_random_uuid(), 'P0001', 'set_scores must contain between 1 and total_set_amount rows');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 3::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":0},{"score1":6,"score2":0},{"score1":6,"score2":0}]'::jsonb, gen_random_uuid(), 'P0001', 'set_scores contains a set after the match decision');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":7,"score2":6,"tScore1":null,"tScore2":5}]'::jsonb, gen_random_uuid(), 'P0001', 'invalid tiebreak scores');
SELECT pg_temp.assert_create_failure('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222'::uuid, '11111111-1111-1111-1111-111111111111'::uuid, '[{"score1":6,"score2":5,"tScore1":1,"tScore2":0}]'::jsonb, gen_random_uuid(), 'P0001', 'invalid tiebreak scores');

-- 異常系: SQLSTATEを確認し、例外後に後続テストを継続する。
DO $$
DECLARE failed BOOLEAN;
BEGIN
  failed := false;
  BEGIN
    PERFORM public.create_singles_match(NULL::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222', '11111111-1111-1111-1111-111111111111', '[{"score1":6,"score2":4}]', gen_random_uuid());
  EXCEPTION WHEN SQLSTATE '22004' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'NULL match date was accepted'; END IF;
END $$;
DO $$
DECLARE failed BOOLEAN;
BEGIN
  failed := false;
  BEGIN
    PERFORM public.create_singles_match('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '11111111-1111-1111-1111-111111111111', '11111111-1111-1111-1111-111111111111', '[{"score1":6,"score2":4}]', gen_random_uuid());
  EXCEPTION WHEN SQLSTATE '42501' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'same user was accepted'; END IF;
END $$;
DO $$
DECLARE failed BOOLEAN;
BEGIN
  failed := false;
  BEGIN
    PERFORM public.create_singles_match('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222', '11111111-1111-1111-1111-111111111111', '[{"score1":6,"score2":4},{"score1":1,"score2":0}]', gen_random_uuid());
  EXCEPTION WHEN SQLSTATE 'P0001' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'extra set was accepted'; END IF;
END $$;
DO $$
DECLARE failed BOOLEAN;
BEGIN
  failed := false;
  BEGIN
    PERFORM public.create_singles_match('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222', '11111111-1111-1111-1111-111111111111', '[{"score1":7,"score2":6,"tScore1":-1,"tScore2":5}]', gen_random_uuid());
  EXCEPTION WHEN SQLSTATE 'P0001' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'negative tiebreak was accepted'; END IF;
END $$;

-- 同一client_request_idを別ユーザーが使う場合は拒否する。
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
DO $$
DECLARE failed BOOLEAN;
BEGIN
  failed := false;
  BEGIN
    PERFORM public.create_singles_match('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '33333333-3333-3333-3333-333333333333', '11111111-1111-1111-1111-111111111111', '[{"score1":6,"score2":4}]', '87000000-0000-0000-0000-000000000101');
  EXCEPTION WHEN SQLSTATE '42501' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'cross-user idempotency was accepted'; END IF;
END $$;

-- anonとauth.uid() NULLは拒否される。
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub', '', true);
DO $$
DECLARE failed BOOLEAN;
BEGIN
  failed := false;
  BEGIN
    PERFORM public.create_singles_match('2026-01-01T10:00:00Z'::timestamptz, 1::smallint, '22222222-2222-2222-2222-222222222222', '11111111-1111-1111-1111-111111111111', '[{"score1":6,"score2":4}]', gen_random_uuid());
  EXCEPTION WHEN OTHERS THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'anon execution was accepted'; END IF;
END $$;

ROLLBACK;
