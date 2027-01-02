-- 訂正リクエストの登録RPCと、訂正データの閲覧制御を追加する。
CREATE OR REPLACE FUNCTION public.create_match_dispute(
  p_match_id UUID,
  p_reason TEXT,
  p_set_scores JSONB
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  requester_id UUID := auth.uid();
  match_row RECORD;
  dispute_id UUID := extensions.gen_random_uuid();
  normalized_reason TEXT;
  score JSONB;
  score1_value SMALLINT;
  score2_value SMALLINT;
  t_score1_value SMALLINT;
  t_score2_value SMALLINT;
  set_number SMALLINT := 0;
  score1_won_set_count SMALLINT := 0;
  score2_won_set_count SMALLINT := 0;
  match_decided BOOLEAN := FALSE;
  opponent_id UUID;
  now_utc TIMESTAMPTZ;
BEGIN
  IF requester_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  normalized_reason := regexp_replace(
    coalesce(p_reason, ''),
    '^[[:space:] 　]+|[[:space:] 　]+$',
    '',
    'g'
  );
  IF char_length(normalized_reason) < 1
    OR char_length(normalized_reason) > 500 THEN
    RAISE EXCEPTION 'invalid dispute reason' USING ERRCODE = '22023';
  END IF;

  IF p_set_scores IS NULL OR jsonb_typeof(p_set_scores) <> 'array'
    OR jsonb_array_length(p_set_scores) = 0 THEN
    RAISE EXCEPTION 'set_scores must be a non-empty JSON array'
      USING ERRCODE = '22023';
  END IF;

  -- 行ロック後に状態と期限を確認し、同時申請・確定処理との競合を防ぐ。
  SELECT m.*
  INTO match_row
  FROM public.matches AS m
  WHERE m.match_id = p_match_id
  FOR UPDATE;

  IF NOT FOUND OR match_row.match_type <> 1 THEN
    RAISE EXCEPTION 'match is not available' USING ERRCODE = '42501';
  END IF;
  -- ロック待機後の時刻を登録・更新日時の共通基準にする。
  now_utc := clock_timestamp();
  IF match_row.total_set_amount IS NULL
    OR match_row.total_set_amount NOT IN (1, 3) THEN
    RAISE EXCEPTION 'match is not available' USING ERRCODE = '42501';
  END IF;
  IF match_row.confirmation_status <> 1
    OR match_row.confirmation_deadline IS NULL
    OR now_utc >= match_row.confirmation_deadline THEN
    RAISE EXCEPTION 'match is not available' USING ERRCODE = '42501';
  END IF;
  IF match_row.registered_by IS NULL
    OR match_row.registered_by = requester_id
    OR match_row.score1_user_id IS NULL THEN
    RAISE EXCEPTION 'match is not available' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.match_participants AS mp
    WHERE mp.match_id = p_match_id
      AND mp.participant_id = requester_id
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.match_participants AS mp
    WHERE mp.match_id = p_match_id
      AND mp.participant_id = match_row.registered_by
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.match_participants AS mp
    WHERE mp.match_id = p_match_id
      AND mp.participant_id = match_row.score1_user_id
  ) THEN
    RAISE EXCEPTION 'match is not available' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.match_participants AS mp
    WHERE mp.match_id = p_match_id
    GROUP BY mp.match_id
    HAVING count(DISTINCT mp.participant_id) <> 2
  ) THEN
    RAISE EXCEPTION 'match is not available' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.match_disputes AS d
    WHERE d.match_id = p_match_id AND d.status = 1
  ) THEN
    RAISE EXCEPTION 'match already has a pending dispute'
      USING ERRCODE = '23505';
  END IF;

  IF jsonb_array_length(p_set_scores) > match_row.total_set_amount THEN
    RAISE EXCEPTION 'too many set scores' USING ERRCODE = '22023';
  END IF;

  FOR score IN SELECT value FROM jsonb_array_elements(p_set_scores)
  LOOP
    IF jsonb_typeof(score) <> 'object'
      OR NOT (score ? 'score1') OR NOT (score ? 'score2')
      OR jsonb_typeof(score -> 'score1') <> 'number'
      OR jsonb_typeof(score -> 'score2') <> 'number'
      OR (score ->> 'score1') !~ '^-?[0-9]+$'
      OR (score ->> 'score2') !~ '^-?[0-9]+$' THEN
      RAISE EXCEPTION 'score1 and score2 must be integers'
        USING ERRCODE = '22023';
    END IF;
    IF (score ->> 'score1')::NUMERIC NOT BETWEEN 0 AND 32767
      OR (score ->> 'score2')::NUMERIC NOT BETWEEN 0 AND 32767 THEN
      RAISE EXCEPTION 'scores are outside SMALLINT range'
        USING ERRCODE = '22023';
    END IF;
    score1_value := (score ->> 'score1')::SMALLINT;
    score2_value := (score ->> 'score2')::SMALLINT;

    IF score ? 'tScore1' AND jsonb_typeof(score -> 'tScore1') <> 'null' THEN
      IF jsonb_typeof(score -> 'tScore1') <> 'number'
        OR (score ->> 'tScore1') !~ '^-?[0-9]+$' THEN
        RAISE EXCEPTION 'tScore1 must be a non-negative integer'
          USING ERRCODE = '22023';
      END IF;
      IF (score ->> 'tScore1')::NUMERIC NOT BETWEEN 0 AND 32767 THEN
        RAISE EXCEPTION 'tScore1 is outside SMALLINT range'
          USING ERRCODE = '22023';
      END IF;
      t_score1_value := (score ->> 'tScore1')::SMALLINT;
    ELSE
      t_score1_value := NULL;
    END IF;
    IF score ? 'tScore2' AND jsonb_typeof(score -> 'tScore2') <> 'null' THEN
      IF jsonb_typeof(score -> 'tScore2') <> 'number'
        OR (score ->> 'tScore2') !~ '^-?[0-9]+$' THEN
        RAISE EXCEPTION 'tScore2 must be a non-negative integer'
          USING ERRCODE = '22023';
      END IF;
      IF (score ->> 'tScore2')::NUMERIC NOT BETWEEN 0 AND 32767 THEN
        RAISE EXCEPTION 'tScore2 is outside SMALLINT range'
          USING ERRCODE = '22023';
      END IF;
      t_score2_value := (score ->> 'tScore2')::SMALLINT;
    ELSE
      t_score2_value := NULL;
    END IF;
    IF (score1_value, score2_value) NOT IN ((7, 6), (6, 7))
        AND (t_score1_value IS NOT NULL OR t_score2_value IS NOT NULL)
      OR (score1_value, score2_value) IN ((7, 6), (6, 7))
        AND (t_score1_value IS NULL OR t_score2_value IS NULL) THEN
      RAISE EXCEPTION 'invalid tiebreak scores' USING ERRCODE = '22023';
    END IF;
    IF match_decided THEN
      RAISE EXCEPTION 'set_scores contains a set after the match decision'
        USING ERRCODE = '22023';
    END IF;
    IF score1_value > score2_value THEN
      score1_won_set_count := score1_won_set_count + 1;
    ELSIF score2_value > score1_value THEN
      score2_won_set_count := score2_won_set_count + 1;
    END IF;
    match_decided := score1_won_set_count >= (match_row.total_set_amount / 2 + 1)
      OR score2_won_set_count >= (match_row.total_set_amount / 2 + 1);
  END LOOP;
  IF NOT match_decided THEN
    RAISE EXCEPTION 'match winner is not determined' USING ERRCODE = '22023';
  END IF;
  SELECT mp.participant_id
  INTO opponent_id
  FROM public.match_participants AS mp
  WHERE mp.match_id = p_match_id
    AND mp.participant_id <> match_row.score1_user_id
  LIMIT 1;

  INSERT INTO public.match_disputes (
    dispute_id, match_id, user_id, reason, status, dt_created, dt_updated
  ) VALUES (
    dispute_id, p_match_id, requester_id, normalized_reason, 1,
    now_utc, now_utc
  );

  FOR score IN SELECT value FROM jsonb_array_elements(p_set_scores)
  LOOP
    set_number := set_number + 1;
    INSERT INTO public.match_dispute_set_scores (
      dispute_id, set_no, score1, score2, t_score1, t_score2, set_winner,
      dt_created, dt_updated
    ) VALUES (
      dispute_id, set_number,
      (score ->> 'score1')::SMALLINT,
      (score ->> 'score2')::SMALLINT,
      NULLIF(score ->> 'tScore1', '')::SMALLINT,
      NULLIF(score ->> 'tScore2', '')::SMALLINT,
      CASE
        WHEN (score ->> 'score1')::SMALLINT > (score ->> 'score2')::SMALLINT
          THEN match_row.score1_user_id
        WHEN (score ->> 'score1')::SMALLINT < (score ->> 'score2')::SMALLINT
          THEN opponent_id
        ELSE NULL
      END,
      now_utc, now_utc
    );
  END LOOP;

  UPDATE public.matches
  SET confirmation_status = 2,
      confirmation_deadline = NULL,
      confirmed_at = NULL,
      dt_updated = now_utc
  WHERE match_id = p_match_id;

  RETURN dispute_id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_match_dispute(UUID, TEXT, JSONB)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_match_dispute(UUID, TEXT, JSONB)
  TO authenticated;

-- RLSから同じ判定を再利用し、子テーブルのPolicyによる自己参照を避ける。
CREATE OR REPLACE FUNCTION private.can_view_match_dispute(
  p_dispute_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.match_disputes AS d
    JOIN public.matches AS m ON m.match_id = d.match_id
    WHERE d.dispute_id = p_dispute_id
      AND auth.uid() IS NOT NULL
      AND (d.user_id = auth.uid() OR m.registered_by = auth.uid())
  )
$$;

REVOKE ALL ON FUNCTION private.can_view_match_dispute(UUID)
  FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_view_match_dispute(UUID) TO authenticated;

CREATE POLICY match_disputes_select_for_participants
  ON public.match_disputes
  FOR SELECT TO authenticated
  USING (private.can_view_match_dispute(dispute_id));

CREATE POLICY match_dispute_set_scores_select_for_participants
  ON public.match_dispute_set_scores
  FOR SELECT TO authenticated
  USING (private.can_view_match_dispute(dispute_id));

GRANT SELECT ON public.match_disputes TO authenticated;
GRANT SELECT ON public.match_dispute_set_scores TO authenticated;
