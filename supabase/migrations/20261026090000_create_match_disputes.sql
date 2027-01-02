-- 試合の訂正リクエストを保持するための基盤テーブル。
ALTER TABLE public.matches
  ADD COLUMN registered_by UUID REFERENCES public.users(user_id),
  ADD COLUMN confirmation_status SMALLINT NOT NULL DEFAULT 1,
  ADD COLUMN confirmation_deadline TIMESTAMP WITH TIME ZONE,
  ADD COLUMN confirmed_at TIMESTAMP WITH TIME ZONE,
  ADD CONSTRAINT matches_confirmation_status_check
    CHECK (confirmation_status IN (1, 2, 3));

COMMENT ON COLUMN public.matches.registered_by IS
  '試合登録操作を行ったユーザー。score1_user_idとは別の役割を持つ。';
COMMENT ON COLUMN public.matches.confirmation_status IS
  '試合確認状態。1:確認待ち、2:訂正確認中、3:確定。';
COMMENT ON COLUMN public.matches.confirmation_deadline IS
  '初回は登録日時から24時間後、却下時は却下日時から24時間後。訂正確認中および確定後はNULL。';
COMMENT ON COLUMN public.matches.confirmed_at IS
  '試合結果が確定した日時。';

CREATE TABLE public.match_disputes (
  dispute_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  match_id UUID NOT NULL
    REFERENCES public.matches(match_id) ON DELETE CASCADE,
  user_id UUID NOT NULL
    REFERENCES public.users(user_id),
  reason TEXT NOT NULL,
  status SMALLINT NOT NULL DEFAULT 1,
  responded_by UUID REFERENCES public.users(user_id),
  responded_at TIMESTAMP WITH TIME ZONE,
  rejection_reason TEXT,
  dt_created TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT timezone('utc', now()),
  dt_updated TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT timezone('utc', now()),
  CONSTRAINT match_disputes_status_check
    CHECK (status IN (1, 2, 3)),
  CONSTRAINT match_disputes_reason_check
    CHECK (
      reason = regexp_replace(
        reason,
        '^[[:space:] 　]+|[[:space:] 　]+$',
        '',
        'g'
      )
      AND char_length(reason) BETWEEN 1 AND 500
    ),
  CONSTRAINT match_disputes_response_consistency_check
    CHECK (
      (status = 1 AND responded_by IS NULL AND responded_at IS NULL)
      OR (status IN (2, 3) AND responded_by IS NOT NULL AND responded_at IS NOT NULL)
    ),
  CONSTRAINT match_disputes_rejection_reason_check
    CHECK (
      status <> 3
      OR (
        rejection_reason IS NOT NULL
        AND regexp_replace(
          rejection_reason,
          '^[[:space:] 　]+|[[:space:] 　]+$',
          '',
          'g'
        ) <> ''
      )
    )
);

COMMENT ON TABLE public.match_disputes IS
  '試合結果の訂正リクエスト。却下後は新しいレコードで再申請できる。';
COMMENT ON COLUMN public.match_disputes.status IS
  '対応状態。1:対応待ち、2:承認済み、3:却下済み。';
COMMENT ON COLUMN public.match_disputes.reason IS
  '訂正を求める理由。前後空白を除去し、1文字以上500文字以下で保持する。';

CREATE TABLE public.match_dispute_set_scores (
  dispute_id UUID NOT NULL
    REFERENCES public.match_disputes(dispute_id) ON DELETE CASCADE,
  set_no SMALLINT NOT NULL,
  score1 SMALLINT NOT NULL,
  score2 SMALLINT NOT NULL,
  t_score1 SMALLINT,
  t_score2 SMALLINT,
  set_winner UUID REFERENCES public.users(user_id),
  dt_created TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT timezone('utc', now()),
  dt_updated TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT timezone('utc', now()),
  PRIMARY KEY (dispute_id, set_no),
  CONSTRAINT match_dispute_set_scores_values_check
    CHECK (
      set_no >= 1
      AND score1 >= 0
      AND score2 >= 0
      AND (t_score1 IS NULL OR t_score1 >= 0)
      AND (t_score2 IS NULL OR t_score2 >= 0)
    )
);

COMMENT ON TABLE public.match_dispute_set_scores IS
  '訂正リクエストで提示された訂正後の全セットスコア。';

CREATE INDEX match_disputes_match_id_idx
  ON public.match_disputes (match_id);
CREATE INDEX match_disputes_user_id_idx
  ON public.match_disputes (user_id);
CREATE UNIQUE INDEX match_disputes_pending_match_uidx
  ON public.match_disputes (match_id)
  WHERE status = 1;

-- 登録・更新RPCと閲覧用Policyは後続STEPで追加する。一般ロールからの
-- 直接書き込みは先に禁止して、RPC実装前の権限昇格を防ぐ。
ALTER TABLE public.match_disputes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.match_dispute_set_scores ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.match_disputes FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.match_dispute_set_scores FROM PUBLIC, anon, authenticated;
