-- 新規試合登録に認証ユーザー、確認状態、自動確定期限を付与する。
CREATE OR REPLACE FUNCTION public.create_singles_match(
  p_dt_match TIMESTAMP WITH TIME ZONE,
  p_total_set_amount SMALLINT,
  p_score1_user_id UUID,
  p_score2_user_id UUID,
  p_set_scores JSONB,
  p_client_request_id UUID
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  creator_id UUID := auth.uid();
  new_match_id UUID := extensions.gen_random_uuid();
  existing_match_id UUID;
  existing_registered_by UUID;
  created_at_utc TIMESTAMPTZ := now();
  score JSONB;
  set_number SMALLINT := 0;
  score1_won_set_count SMALLINT;
  score2_won_set_count SMALLINT;
  match_winner UUID;
  score1_value SMALLINT;
  score2_value SMALLINT;
  t_score1_value SMALLINT;
  t_score2_value SMALLINT;
  match_decided BOOLEAN := FALSE;
BEGIN
  IF creator_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_score1_user_id IS DISTINCT FROM creator_id THEN
    RAISE EXCEPTION 'score1_user_id must match authenticated user'
      USING ERRCODE = '42501';
  END IF;

  IF p_score1_user_id = p_score2_user_id THEN
    RAISE EXCEPTION 'score1_user_id and score2_user_id must differ';
  END IF;

  IF p_dt_match IS NULL
    OR p_total_set_amount IS NULL
    OR p_score1_user_id IS NULL
    OR p_score2_user_id IS NULL
    OR p_client_request_id IS NULL THEN
    RAISE EXCEPTION 'required match registration value is null'
      USING ERRCODE = '22004';
  END IF;

  IF p_total_set_amount NOT IN (1, 3) THEN
    RAISE EXCEPTION 'unsupported match format';
  END IF;

  IF p_set_scores IS NULL OR jsonb_typeof(p_set_scores) <> 'array' THEN
    RAISE EXCEPTION 'set_scores must be a JSON array';
  END IF;

  IF jsonb_array_length(p_set_scores) = 0
    OR jsonb_array_length(p_set_scores) > p_total_set_amount THEN
    RAISE EXCEPTION 'set_scores must contain between 1 and total_set_amount rows';
  END IF;

  -- 同じリクエストIDの再送は同じ登録者だけが既存試合を再利用できる。
  SELECT match_id, registered_by
  INTO existing_match_id, existing_registered_by
  FROM public.matches
  WHERE client_request_id = p_client_request_id;

  IF existing_match_id IS NOT NULL THEN
    IF existing_registered_by IS DISTINCT FROM creator_id THEN
      RAISE EXCEPTION 'client_request_id belongs to another user'
        USING ERRCODE = '42501';
    END IF;
    RETURN existing_match_id;
  END IF;

  score1_won_set_count := 0;
  score2_won_set_count := 0;

  FOR score IN SELECT value FROM jsonb_array_elements(p_set_scores)
  LOOP
    IF jsonb_typeof(score) <> 'object'
      OR NOT (score ? 'score1')
      OR NOT (score ? 'score2')
      OR jsonb_typeof(score -> 'score1') <> 'number'
      OR jsonb_typeof(score -> 'score2') <> 'number'
      OR (score ->> 'score1') !~ '^-?[0-9]+$'
      OR (score ->> 'score2') !~ '^-?[0-9]+$' THEN
      RAISE EXCEPTION 'score1 and score2 must be integers';
    END IF;

    score1_value := (score ->> 'score1')::SMALLINT;
    score2_value := (score ->> 'score2')::SMALLINT;
    IF score1_value < 0 OR score2_value < 0 THEN
      RAISE EXCEPTION 'scores must not be negative';
    END IF;

    IF score ? 'tScore1' AND jsonb_typeof(score -> 'tScore1') <> 'null' THEN
      IF jsonb_typeof(score -> 'tScore1') <> 'number'
        OR (score ->> 'tScore1') !~ '^-?[0-9]+$' THEN
        RAISE EXCEPTION 'tScore1 must be a non-negative integer';
      END IF;
      t_score1_value := (score ->> 'tScore1')::SMALLINT;
    ELSE
      t_score1_value := NULL;
    END IF;
    IF score ? 'tScore2' AND jsonb_typeof(score -> 'tScore2') <> 'null' THEN
      IF jsonb_typeof(score -> 'tScore2') <> 'number'
        OR (score ->> 'tScore2') !~ '^-?[0-9]+$' THEN
        RAISE EXCEPTION 'tScore2 must be a non-negative integer';
      END IF;
      t_score2_value := (score ->> 'tScore2')::SMALLINT;
    ELSE
      t_score2_value := NULL;
    END IF;
    IF coalesce(t_score1_value, 0) < 0 OR coalesce(t_score2_value, 0) < 0
      OR (score1_value, score2_value) NOT IN ((7, 6), (6, 7))
         AND (t_score1_value IS NOT NULL OR t_score2_value IS NOT NULL)
      OR ((score1_value, score2_value) IN ((7, 6), (6, 7))
         AND (t_score1_value IS NULL OR t_score2_value IS NULL)) THEN
      RAISE EXCEPTION 'invalid tiebreak scores';
    END IF;
    IF match_decided THEN
      RAISE EXCEPTION 'set_scores contains a set after the match decision';
    END IF;
    IF score1_value > score2_value THEN
      score1_won_set_count := score1_won_set_count + 1;
    ELSIF score2_value > score1_value THEN
      score2_won_set_count := score2_won_set_count + 1;
    END IF;
    match_decided := score1_won_set_count >= (p_total_set_amount / 2 + 1)
      OR score2_won_set_count >= (p_total_set_amount / 2 + 1);
  END LOOP;

  IF NOT match_decided THEN
    RAISE EXCEPTION 'match winner is not determined';
  END IF;
  match_winner := CASE
    WHEN score1_won_set_count > score2_won_set_count THEN p_score1_user_id
    ELSE p_score2_user_id
  END;

  INSERT INTO public.matches (
    match_id,
    dt_match,
    match_type,
    total_set_amount,
    winner,
    score1_user_id,
    client_request_id,
    registered_by,
    confirmation_status,
    confirmation_deadline,
    confirmed_at,
    dt_created
  )
  VALUES (
    new_match_id,
    p_dt_match,
    1,
    p_total_set_amount,
    match_winner,
    p_score1_user_id,
    p_client_request_id,
    creator_id,
    1,
    created_at_utc + INTERVAL '24 hours',
    NULL,
    created_at_utc
  )
  ON CONFLICT (client_request_id) DO NOTHING
  RETURNING match_id INTO new_match_id;

  IF NOT FOUND THEN
    SELECT match_id, registered_by
    INTO existing_match_id, existing_registered_by
    FROM public.matches
    WHERE client_request_id = p_client_request_id;
    IF existing_registered_by IS DISTINCT FROM creator_id THEN
      RAISE EXCEPTION 'client_request_id belongs to another user'
        USING ERRCODE = '42501';
    END IF;
    RETURN existing_match_id;
  END IF;

  INSERT INTO public.match_participants (match_id, participant_id)
  VALUES
    (new_match_id, p_score1_user_id),
    (new_match_id, p_score2_user_id);

  FOR score IN SELECT value FROM jsonb_array_elements(p_set_scores)
  LOOP
    set_number := set_number + 1;
    score1_value := (score ->> 'score1')::SMALLINT;
    score2_value := (score ->> 'score2')::SMALLINT;
    t_score1_value := NULLIF(score ->> 'tScore1', '')::SMALLINT;
    t_score2_value := NULLIF(score ->> 'tScore2', '')::SMALLINT;
    INSERT INTO public.set_scores (
      match_id, set_no, score1, score2, t_score1, t_score2, set_winner
    )
    VALUES (
      new_match_id,
      set_number,
      score1_value,
      score2_value,
      t_score1_value,
      t_score2_value,
      CASE
        WHEN (score ->> 'score1')::SMALLINT > (score ->> 'score2')::SMALLINT
          THEN p_score1_user_id
        WHEN (score ->> 'score1')::SMALLINT < (score ->> 'score2')::SMALLINT
          THEN p_score2_user_id
        ELSE NULL
      END
    );
  END LOOP;

  RETURN new_match_id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_singles_match(
  TIMESTAMP WITH TIME ZONE, SMALLINT, UUID, UUID, JSONB, UUID
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_singles_match(
  TIMESTAMP WITH TIME ZONE, SMALLINT, UUID, UUID, JSONB, UUID
) TO authenticated;
