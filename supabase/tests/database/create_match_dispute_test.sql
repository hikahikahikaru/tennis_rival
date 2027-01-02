-- Issue #87 STEP 3-D: create_match_dispute のローカル結合テスト。
-- 全テストはトランザクション内で実行し、最後にROLLBACKする。
\set ON_ERROR_STOP on
BEGIN;

CREATE TEMP TABLE dispute_test_matches (
  case_name TEXT PRIMARY KEY,
  match_id UUID NOT NULL,
  original_winner UUID,
  original_created_at TIMESTAMPTZ,
  original_deadline TIMESTAMPTZ
);
CREATE TEMP TABLE dispute_test_results (
  case_name TEXT PRIMARY KEY,
  dispute_id UUID NOT NULL
);
GRANT SELECT, INSERT, UPDATE, DELETE ON dispute_test_matches, dispute_test_results TO authenticated;
GRANT SELECT ON dispute_test_matches, dispute_test_results TO anon;

-- 失敗系を同じ形式で検証する補助関数は、ロール変更前に作成する。
CREATE OR REPLACE FUNCTION pg_temp.assert_dispute_failure(
  p_match_id UUID, p_reason TEXT, p_scores JSONB,
  p_expected_state TEXT, p_expected_message TEXT DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql AS $fn$
DECLARE s TEXT; m TEXT;
BEGIN
  BEGIN
    PERFORM public.create_match_dispute(p_match_id, p_reason, p_scores);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS s = RETURNED_SQLSTATE, m = MESSAGE_TEXT;
    IF s <> p_expected_state OR (p_expected_message IS NOT NULL AND m <> p_expected_message) THEN
      RAISE EXCEPTION 'unexpected dispute error: % / %', s, m;
    END IF;
    RETURN;
  END;
  RAISE EXCEPTION 'expected dispute failure';
END;
$fn$;

-- まず登録者Aの認証コンテキストで、対象試合をRPC経由で作成する。
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$ BEGIN
  IF auth.uid() <> '11111111-1111-1111-1111-111111111111'::uuid THEN
    RAISE EXCEPTION 'user A auth context mismatch';
  END IF;
END $$;

INSERT INTO dispute_test_matches(case_name, match_id)
VALUES
  ('one', public.create_singles_match('2026-01-01T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222',
    '[{"score1":6,"score2":4}]'::jsonb, gen_random_uuid())),
  ('three', public.create_singles_match('2026-01-02T10:00:00Z'::timestamptz, 3::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222',
    '[{"score1":6,"score2":4},{"score1":6,"score2":3}]'::jsonb, gen_random_uuid())),
  ('reduce', public.create_singles_match('2026-01-03T10:00:00Z'::timestamptz, 3::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222',
    '[{"score1":6,"score2":4},{"score1":3,"score2":6},{"score1":6,"score2":2}]'::jsonb, gen_random_uuid())),
  ('tiebreak', public.create_singles_match('2026-01-04T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222',
    '[{"score1":6,"score2":4}]'::jsonb, gen_random_uuid())),
  ('tiebreak_reverse', public.create_singles_match('2026-01-05T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222',
    '[{"score1":6,"score2":4}]'::jsonb, gen_random_uuid())),
  ('reapply', public.create_singles_match('2026-01-06T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222',
    '[{"score1":6,"score2":4}]'::jsonb, gen_random_uuid())),
  ('reason_one', public.create_singles_match('2026-01-07T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222', '[{"score1":6,"score2":4}]', gen_random_uuid())),
  ('reason_500', public.create_singles_match('2026-01-08T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222', '[{"score1":6,"score2":4}]', gen_random_uuid())),
  ('reason_ws', public.create_singles_match('2026-01-09T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222', '[{"score1":6,"score2":4}]', gen_random_uuid())),
  ('reason_fullwidth', public.create_singles_match('2026-01-10T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222', '[{"score1":6,"score2":4}]', gen_random_uuid())),
  ('reason_mixed', public.create_singles_match('2026-01-11T10:00:00Z'::timestamptz, 1::smallint,
    '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222', '[{"score1":6,"score2":4}]', gen_random_uuid()));

SET LOCAL ROLE postgres;
UPDATE public.matches m
SET confirmation_deadline = now() + interval '24 hours'
FROM dispute_test_matches t WHERE t.match_id = m.match_id;
INSERT INTO dispute_test_matches(case_name, match_id, original_winner, original_created_at, original_deadline)
SELECT t.case_name, t.match_id, m.winner, m.dt_created, m.confirmation_deadline
FROM dispute_test_matches t JOIN public.matches m USING (match_id)
ON CONFLICT (case_name) DO UPDATE SET original_winner = EXCLUDED.original_winner,
  original_created_at = EXCLUDED.original_created_at,
  original_deadline = EXCLUDED.original_deadline;

-- Bを申請者にして正常系を検証する。
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
INSERT INTO dispute_test_results(case_name, dispute_id)
VALUES
  ('one', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='one'), '  score correction  ', '[{"score1":4,"score2":6}]'::jsonb)),
  ('three', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='three'), 'x', '[{"score1":6,"score2":4},{"score1":3,"score2":6},{"score1":4,"score2":6}]'::jsonb)),
  ('reduce', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='reduce'), '理由', '[{"score1":6,"score2":4},{"score1":6,"score2":3}]'::jsonb)),
  ('tiebreak', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='tiebreak'), 'a', '[{"score1":7,"score2":6,"tScore1":7,"tScore2":5}]'::jsonb)),
  ('tiebreak_reverse', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='tiebreak_reverse'), 'b', '[{"score1":6,"score2":7,"tScore1":5,"tScore2":7}]'::jsonb));

INSERT INTO dispute_test_results(case_name, dispute_id)
VALUES
  ('reason_one', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='reason_one'), 'x', '[{"score1":4,"score2":6}]')),
  ('reason_500', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='reason_500'), repeat('あ', 500), '[{"score1":4,"score2":6}]')),
  ('reason_ws', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='reason_ws'), E'\t\n x \n\t', '[{"score1":4,"score2":6}]')),
  ('reason_fullwidth', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='reason_fullwidth'), '　x　', '[{"score1":4,"score2":6}]')),
  ('reason_mixed', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='reason_mixed'), E' \u00a0\t x \n　', '[{"score1":4,"score2":6}]'));

DO $$
BEGIN
  IF (SELECT count(*) FROM dispute_test_results) <> 10 THEN RAISE EXCEPTION 'normal dispute count failed'; END IF;
  IF EXISTS (
    SELECT 1 FROM dispute_test_results r
    JOIN public.match_disputes d USING (dispute_id)
    WHERE d.user_id <> '22222222-2222-2222-2222-222222222222'::uuid
      OR d.status <> 1 OR d.reason IN ('  score correction  ', '')
      OR d.dt_created IS NULL OR d.dt_updated IS NULL
      OR d.responded_by IS NOT NULL OR d.responded_at IS NOT NULL
      OR d.rejection_reason IS NOT NULL
  ) THEN RAISE EXCEPTION 'dispute row assertion failed'; END IF;
  IF EXISTS (
    SELECT 1 FROM dispute_test_results r
    JOIN public.match_disputes d USING (dispute_id)
    JOIN public.matches m USING (match_id)
    WHERE m.confirmation_status <> 2 OR m.confirmation_deadline IS NOT NULL
      OR m.confirmed_at IS NOT NULL
  ) THEN RAISE EXCEPTION 'match state assertion failed'; END IF;
  IF (SELECT reason FROM public.match_disputes d JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='one') <> 'score correction' THEN
    RAISE EXCEPTION 'reason normalization failed';
  END IF;
  IF (SELECT reason FROM public.match_disputes d JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='reason_one') <> 'x'
    OR char_length((SELECT reason FROM public.match_disputes d JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='reason_500')) <> 500
    OR (SELECT reason FROM public.match_disputes d JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='reason_ws') <> 'x'
    OR (SELECT reason FROM public.match_disputes d JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='reason_fullwidth') <> 'x'
    OR (SELECT reason FROM public.match_disputes d JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='reason_mixed') <> 'x' THEN
    RAISE EXCEPTION 'reason boundary normalization failed';
  END IF;
  IF (SELECT count(*) FROM public.match_dispute_set_scores s JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='three') <> 3 THEN RAISE EXCEPTION 'three-set correction failed'; END IF;
  IF (SELECT set_winner FROM public.match_dispute_set_scores s JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='tiebreak_reverse') <> '22222222-2222-2222-2222-222222222222'::uuid THEN
    RAISE EXCEPTION 'score2 winner orientation failed';
  END IF;
  IF (SELECT t_score1 FROM public.match_dispute_set_scores s JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='tiebreak_reverse') <> 5
    OR (SELECT t_score2 FROM public.match_dispute_set_scores s JOIN dispute_test_results r USING(dispute_id)
      WHERE r.case_name='tiebreak_reverse') <> 7 THEN
    RAISE EXCEPTION 'tiebreak values failed';
  END IF;
END $$;

-- 元の試合情報とセットスコアは訂正登録前後で変更されない。
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.matches m JOIN dispute_test_matches t USING(match_id)
    WHERE m.dt_created <> t.original_created_at OR m.winner <> t.original_winner
      OR m.registered_by <> '11111111-1111-1111-1111-111111111111'::uuid
      OR m.score1_user_id <> '11111111-1111-1111-1111-111111111111'::uuid
      OR m.total_set_amount IS NULL OR m.dt_match IS NULL
  ) THEN RAISE EXCEPTION 'original match data changed'; END IF;
  IF (SELECT count(*) FROM public.match_participants mp JOIN dispute_test_matches t USING(match_id)) <> 22
    OR (SELECT count(*) FROM public.set_scores ss JOIN dispute_test_matches t USING(match_id)) <> 14
  THEN RAISE EXCEPTION 'original related data changed'; END IF;
END $$;

-- 二重申請は拒否され、既存リクエストを変更しない。
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='one'), 'again', '[{"score1":4,"score2":6}]', '42501', 'match is not available');
DO $$ BEGIN
  IF (SELECT count(*) FROM match_disputes WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='one') AND status=1) <> 1 THEN
    RAISE EXCEPTION 'duplicate dispute was accepted'; END IF;
END $$;

-- 期限切れ、期限NULL、訂正確認中、確定済みを拒否する。
SET LOCAL ROLE postgres;
UPDATE public.matches SET confirmation_status=1, confirmation_deadline=now()-interval '1 second'
WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply');
SET LOCAL ROLE authenticated;
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'expired', '[{"score1":4,"score2":6}]', '42501', 'match is not available');
SET LOCAL ROLE postgres;
UPDATE public.matches SET confirmation_deadline=NULL WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply');
SET LOCAL ROLE authenticated;
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'null deadline', '[{"score1":4,"score2":6}]', '42501', 'match is not available');

-- 却下済みレコードを管理者操作で準備し、再申請する。
SET LOCAL ROLE postgres;
INSERT INTO public.match_disputes(match_id,user_id,reason,status,responded_by,responded_at,rejection_reason)
VALUES ((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'),
  '22222222-2222-2222-2222-222222222222', 'old', 3,
  '11111111-1111-1111-1111-111111111111', now(), 'not enough evidence');
UPDATE public.matches SET confirmation_status=1, confirmation_deadline=now()+interval '24 hours'
WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply');
UPDATE public.match_disputes
SET status = 3, responded_by = '11111111-1111-1111-1111-111111111111'::uuid,
    responded_at = now(), rejection_reason = 'test reset'
WHERE match_id = (SELECT match_id FROM dispute_test_matches WHERE case_name='three')
  AND status = 1;
UPDATE public.matches SET confirmation_status=1, confirmation_deadline=now()+interval '24 hours'
WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='three');
SET LOCAL ROLE authenticated;
INSERT INTO dispute_test_results(case_name, dispute_id)
VALUES ('reapply', public.create_match_dispute((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'new', '[{"score1":4,"score2":6}]'));
DO $$ BEGIN
  IF (SELECT count(*) FROM match_disputes WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply')) <> 2
    OR (SELECT count(*) FROM match_disputes WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply') AND status=1) <> 1 THEN
    RAISE EXCEPTION 'reapply history failed'; END IF;
END $$;

-- 未認証、登録者、第三者は拒否される。
SET LOCAL ROLE anon;
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'anon', '[{"score1":4,"score2":6}]', '42501');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'owner', '[{"score1":4,"score2":6}]', '42501', 'match is not available');
SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'third party', '[{"score1":4,"score2":6}]', '42501', 'match is not available');

-- 理由・スコアの代表的な異常系。
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
SET LOCAL ROLE postgres;
UPDATE public.match_disputes
SET status = 3, responded_by = '11111111-1111-1111-1111-111111111111'::uuid,
    responded_at = now(), rejection_reason = 'test reset'
WHERE match_id = (SELECT match_id FROM dispute_test_matches WHERE case_name='reapply')
  AND status = 1;
UPDATE public.matches SET confirmation_status=1, confirmation_deadline=now()+interval '24 hours'
WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply');
UPDATE public.matches SET confirmation_status=2, confirmation_deadline=NULL
WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'status 2', '[{"score1":4,"score2":6}]', '42501', 'match is not available');
SET LOCAL ROLE postgres;
UPDATE public.matches SET confirmation_status=3, confirmation_deadline=NULL
WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply');
SET LOCAL ROLE authenticated;
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'status 3', '[{"score1":4,"score2":6}]', '42501', 'match is not available');
SET LOCAL ROLE postgres;
UPDATE public.matches SET confirmation_status=1, confirmation_deadline=now()+interval '24 hours'
WHERE match_id=(SELECT match_id FROM dispute_test_matches WHERE case_name='reapply');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'auth null', '[{"score1":4,"score2":6}]', '42501', 'authentication required');
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
SELECT pg_temp.assert_dispute_failure(gen_random_uuid(), 'missing match', '[{"score1":4,"score2":6}]', '42501', 'match is not available');
SELECT pg_temp.assert_dispute_failure(NULL::uuid, 'null match', '[{"score1":4,"score2":6}]', '42501', 'match is not available');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', NULL::jsonb, '22023', 'set_scores must be a non-empty JSON array');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), NULL, '[{"score1":4,"score2":6}]', '22023', 'invalid dispute reason');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), '   ', '[{"score1":4,"score2":6}]', '22023', 'invalid dispute reason');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), '　　', '[{"score1":4,"score2":6}]', '22023', 'invalid dispute reason');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), E'\t\t', '[{"score1":4,"score2":6}]', '22023', 'invalid dispute reason');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), E'\n\n', '[{"score1":4,"score2":6}]', '22023', 'invalid dispute reason');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), E'\u00a0\u00a0', '[{"score1":4,"score2":6}]', '22023', 'invalid dispute reason');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), E' \t\n\u00a0　 ', '[{"score1":4,"score2":6}]', '22023', 'invalid dispute reason');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), repeat('あ', 501), '[{"score1":4,"score2":6}]', '22023', 'invalid dispute reason');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', NULL::jsonb, '22023', 'set_scores must be a non-empty JSON array');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[]', '22023', 'set_scores must be a non-empty JSON array');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '{"score1":4}', '22023', 'set_scores must be a non-empty JSON array');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[1]', '22023', 'score1 and score2 must be integers');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score2":6}]', '22023', 'score1 and score2 must be integers');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":6}]', '22023', 'score1 and score2 must be integers');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":null,"score2":6}]', '22023', 'score1 and score2 must be integers');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":-1,"score2":6}]', '22023', 'scores are outside SMALLINT range');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":6.5,"score2":6}]', '22023', 'score1 and score2 must be integers');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":"6","score2":6}]', '22023', 'score1 and score2 must be integers');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":32768,"score2":6}]', '22023', 'scores are outside SMALLINT range');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":6,"score2":4},{"score1":6,"score2":4}]', '22023', 'too many set scores');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='three'), 'x', '[{"score1":6,"score2":5}]', '22023', 'match winner is not determined');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='three'), 'x', '[{"score1":6,"score2":0},{"score1":6,"score2":0},{"score1":6,"score2":0}]', '22023', 'set_scores contains a set after the match decision');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":7,"score2":6,"tScore1":-1,"tScore2":5}]', '22023', 'tScore1 is outside SMALLINT range');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":7,"score2":6,"tScore1":32768,"tScore2":5}]', '22023', 'tScore1 is outside SMALLINT range');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":7,"score2":6,"tScore1":7.5,"tScore2":5}]', '22023', 'tScore1 must be a non-negative integer');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":7,"score2":6,"tScore1":7}]', '22023', 'invalid tiebreak scores');
SELECT pg_temp.assert_dispute_failure((SELECT match_id FROM dispute_test_matches WHERE case_name='reapply'), 'x', '[{"score1":5,"score2":5,"tScore1":7,"tScore2":5}]', '22023', 'invalid tiebreak scores');

ROLLBACK;
