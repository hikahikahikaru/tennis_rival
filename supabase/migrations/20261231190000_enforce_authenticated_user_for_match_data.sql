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
AS $$
DECLARE
  authenticated_user_id UUID := auth.uid();
  new_match_id UUID := gen_random_uuid();
  score JSONB;
  set_number SMALLINT := 0;
  score1_won_set_count SMALLINT;
  score2_won_set_count SMALLINT;
  match_winner UUID;
BEGIN
  IF authenticated_user_id IS NULL THEN
    RAISE EXCEPTION 'authentication is required';
  END IF;

  IF p_score1_user_id IS DISTINCT FROM authenticated_user_id THEN
    RAISE EXCEPTION 'score1_user_id must match the authenticated user';
  END IF;

  IF p_score1_user_id = p_score2_user_id THEN
    RAISE EXCEPTION 'score1_user_id and score2_user_id must differ';
  END IF;

  IF jsonb_array_length(p_set_scores) = 0
    OR jsonb_array_length(p_set_scores) > p_total_set_amount THEN
    RAISE EXCEPTION 'set_scores must contain between 1 and total_set_amount rows';
  END IF;

  SELECT
    COUNT(*) FILTER (WHERE (value ->> 'score1')::SMALLINT > (value ->> 'score2')::SMALLINT),
    COUNT(*) FILTER (WHERE (value ->> 'score1')::SMALLINT < (value ->> 'score2')::SMALLINT)
  INTO score1_won_set_count, score2_won_set_count
  FROM jsonb_array_elements(p_set_scores);

  match_winner := CASE
    WHEN score1_won_set_count > score2_won_set_count THEN p_score1_user_id
    WHEN score1_won_set_count < score2_won_set_count THEN p_score2_user_id
    ELSE NULL
  END;

  INSERT INTO public.matches (
    match_id,
    dt_match,
    match_type,
    total_set_amount,
    winner,
    score1_user_id,
    client_request_id
  )
  VALUES (
    new_match_id,
    p_dt_match,
    1,
    p_total_set_amount,
    match_winner,
    p_score1_user_id,
    p_client_request_id
  )
  ON CONFLICT (client_request_id) DO NOTHING
  RETURNING match_id INTO new_match_id;

  IF NOT FOUND THEN
    SELECT match_id INTO new_match_id
    FROM public.matches
    WHERE client_request_id = p_client_request_id
      AND score1_user_id = authenticated_user_id;

    IF new_match_id IS NULL THEN
      RAISE EXCEPTION 'client_request_id is already in use by another user';
    END IF;

    RETURN new_match_id;
  END IF;

  INSERT INTO public.match_participants (match_id, participant_id)
  VALUES
    (new_match_id, p_score1_user_id),
    (new_match_id, p_score2_user_id);

  FOR score IN SELECT value FROM jsonb_array_elements(p_set_scores)
  LOOP
    set_number := set_number + 1;

    INSERT INTO public.set_scores (
      match_id,
      set_no,
      score1,
      score2,
      t_score1,
      t_score2,
      set_winner
    )
    VALUES (
      new_match_id,
      set_number,
      (score ->> 'score1')::SMALLINT,
      (score ->> 'score2')::SMALLINT,
      (score ->> 'tScore1')::SMALLINT,
      (score ->> 'tScore2')::SMALLINT,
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
  TIMESTAMP WITH TIME ZONE,
  SMALLINT,
  UUID,
  UUID,
  JSONB,
  UUID
) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_singles_match(
  TIMESTAMP WITH TIME ZONE,
  SMALLINT,
  UUID,
  UUID,
  JSONB,
  UUID
) FROM anon;
GRANT EXECUTE ON FUNCTION public.create_singles_match(
  TIMESTAMP WITH TIME ZONE,
  SMALLINT,
  UUID,
  UUID,
  JSONB,
  UUID
) TO authenticated;

ALTER TABLE public.match_memos ENABLE ROW LEVEL SECURITY;

CREATE POLICY match_memos_select_own
  ON public.match_memos
  FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

CREATE POLICY match_memos_insert_own
  ON public.match_memos
  FOR INSERT
  TO authenticated
  WITH CHECK (user_id = auth.uid());

CREATE POLICY match_memos_update_own
  ON public.match_memos
  FOR UPDATE
  TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

CREATE POLICY match_memos_delete_own
  ON public.match_memos
  FOR DELETE
  TO authenticated
  USING (user_id = auth.uid());

REVOKE ALL ON public.match_memos FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.match_memos TO authenticated;
