-- Issue #87 STEP 3-F: 複数セッションの行ロック・ROLLBACK検証。
\set ON_ERROR_STOP on
\if :PREPARE
BEGIN; SET LOCAL ROLE postgres;
INSERT INTO public.matches(match_id,dt_match,match_type,total_set_amount,winner,dt_created,dt_updated,registered_by,confirmation_status,confirmation_deadline,score1_user_id,client_request_id)
VALUES ('d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7','2027-01-02 10:00Z',1,1,'11111111-1111-1111-1111-111111111111',now(),now(),'11111111-1111-1111-1111-111111111111',1,now()+interval '24 hours','11111111-1111-1111-1111-111111111111','f7f7f7f7-f7f7-f7f7-f7f7-f7f7f7f7f7f7');
INSERT INTO public.match_participants(match_id,participant_id) VALUES ('d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7','11111111-1111-1111-1111-111111111111'),('d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7','22222222-2222-2222-2222-222222222222');
INSERT INTO public.set_scores(match_id,set_no,score1,score2,set_winner) VALUES ('d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7',1,6,4,'11111111-1111-1111-1111-111111111111');
COMMIT;
\elif :HOLDER_COMMIT
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true);
SELECT public.create_match_dispute('d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7','holder commit','[{"score1":4,"score2":6}]'::jsonb); SELECT pg_sleep(3); COMMIT;
\elif :HOLDER_ROLLBACK
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true);
SELECT public.create_match_dispute('d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7','holder rollback','[{"score1":3,"score2":6}]'::jsonb); SELECT pg_sleep(3); ROLLBACK;
\elif :RB_PREPARE
BEGIN; SET LOCAL ROLE postgres;
INSERT INTO public.matches(match_id,dt_match,match_type,total_set_amount,winner,dt_created,dt_updated,registered_by,confirmation_status,confirmation_deadline,score1_user_id,client_request_id)
VALUES ('e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7',now(),1,1,'11111111-1111-1111-1111-111111111111',now(),now(),'11111111-1111-1111-1111-111111111111',1,now()+interval '24 hours','11111111-1111-1111-1111-111111111111','e8e8e8e8-e8e8-e8e8-e8e8-e8e8e8e8e8e8');
INSERT INTO public.match_participants(match_id,participant_id) VALUES ('e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7','11111111-1111-1111-1111-111111111111'),('e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7','22222222-2222-2222-2222-222222222222');
INSERT INTO public.set_scores(match_id,set_no,score1,score2,set_winner) VALUES ('e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7',1,6,4,'11111111-1111-1111-1111-111111111111'); COMMIT;
\elif :RB_HOLDER
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true); SELECT public.create_match_dispute('e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7','first request','[{"score1":4,"score2":6}]'::jsonb); SELECT pg_sleep(3); ROLLBACK;
\elif :RB_WAITER
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true); SELECT public.create_match_dispute('e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7','second request','[{"score1":3,"score2":6}]'::jsonb); COMMIT;
\elif :RB_ASSERT
BEGIN; SET LOCAL ROLE postgres;
DO $$ BEGIN IF (SELECT count(*) FROM public.match_disputes WHERE match_id='e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7' AND status=1)<>1 OR (SELECT reason FROM public.match_disputes WHERE match_id='e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7')<>'second request' THEN RAISE EXCEPTION 'rollback handoff failed'; END IF; END $$; ROLLBACK;
\elif :DL_PREPARE
BEGIN; SET LOCAL ROLE postgres;
INSERT INTO public.matches(match_id,dt_match,match_type,total_set_amount,winner,dt_created,dt_updated,registered_by,confirmation_status,confirmation_deadline,score1_user_id,client_request_id)
VALUES ('a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7',now(),1,1,'11111111-1111-1111-1111-111111111111',now(),now(),'11111111-1111-1111-1111-111111111111',1,clock_timestamp()+interval '1 second','11111111-1111-1111-1111-111111111111','a8a8a8a8-a8a8-a8a8-a8a8-a8a8a8a8a8a8');
INSERT INTO public.match_participants(match_id,participant_id) VALUES ('a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7','11111111-1111-1111-1111-111111111111'),('a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7','22222222-2222-2222-2222-222222222222'); COMMIT;
\elif :DL_HOLDER
BEGIN; SET LOCAL ROLE postgres; SELECT confirmation_deadline FROM public.matches WHERE match_id='a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7' FOR UPDATE; SELECT pg_sleep(3); COMMIT;
\elif :DL_WAITER
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true); SELECT public.create_match_dispute('a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7','expired','[{"score1":4,"score2":6}]'::jsonb); COMMIT;
\elif :DL_ASSERT
BEGIN; SET LOCAL ROLE postgres;
DO $$ BEGIN IF (SELECT count(*) FROM public.match_disputes WHERE match_id='a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7')<>0 OR (SELECT confirmation_status FROM public.matches WHERE match_id='a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7')<>1 OR (SELECT confirmation_deadline FROM public.matches WHERE match_id='a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7') IS NULL THEN RAISE EXCEPTION 'deadline rollback failed'; END IF; END $$; ROLLBACK;
\elif :FC_PREPARE
BEGIN; SET LOCAL ROLE postgres;
INSERT INTO public.matches(match_id,dt_match,match_type,total_set_amount,winner,dt_created,dt_updated,registered_by,confirmation_status,confirmation_deadline,score1_user_id,client_request_id)
VALUES ('b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7',now(),1,1,'11111111-1111-1111-1111-111111111111',now(),now(),'11111111-1111-1111-1111-111111111111',1,now()+interval '24 hours','11111111-1111-1111-1111-111111111111','b8b8b8b8-b8b8-b8b8-b8b8-b8b8b8b8b8b8');
INSERT INTO public.match_participants(match_id,participant_id) VALUES ('b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7','11111111-1111-1111-1111-111111111111'),('b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7','22222222-2222-2222-2222-222222222222');
INSERT INTO public.set_scores(match_id,set_no,score1,score2,set_winner) VALUES ('b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7',1,6,4,'11111111-1111-1111-1111-111111111111'); COMMIT;
\elif :FC_HOLDER
BEGIN; SET LOCAL ROLE postgres;
UPDATE public.matches SET confirmation_status=3,confirmed_at=clock_timestamp(),confirmation_deadline=NULL,dt_updated=clock_timestamp() WHERE match_id='b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7' AND confirmation_status=1 AND confirmation_deadline IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.match_disputes WHERE match_id='b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7' AND status=1); SELECT pg_sleep(3); COMMIT;
\elif :FC_WAITER
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true); SELECT public.create_match_dispute('b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7','manual after confirmation','[{"score1":4,"score2":6}]'::jsonb); COMMIT;
\elif :FC_ASSERT
BEGIN; SET LOCAL ROLE postgres;
DO $$ BEGIN IF (SELECT confirmation_status FROM public.matches WHERE match_id='b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7')<>3 OR (SELECT confirmed_at FROM public.matches WHERE match_id='b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7') IS NULL OR (SELECT confirmation_deadline FROM public.matches WHERE match_id='b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7') IS NOT NULL OR (SELECT count(*) FROM public.match_disputes WHERE match_id='b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7')<>0 THEN RAISE EXCEPTION 'manual confirmation precedence failed'; END IF; END $$; ROLLBACK;
\elif :DF_PREPARE
BEGIN; SET LOCAL ROLE postgres;
INSERT INTO public.matches(match_id,dt_match,match_type,total_set_amount,winner,dt_created,dt_updated,registered_by,confirmation_status,confirmation_deadline,score1_user_id,client_request_id)
VALUES ('c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7',now(),1,1,'11111111-1111-1111-1111-111111111111',now(),now(),'11111111-1111-1111-1111-111111111111',1,now()+interval '24 hours','11111111-1111-1111-1111-111111111111','c8c8c8c8-c8c8-c8c8-c8c8-c8c8c8c8c8c8');
INSERT INTO public.match_participants(match_id,participant_id) VALUES ('c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7','11111111-1111-1111-1111-111111111111'),('c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7','22222222-2222-2222-2222-222222222222');
INSERT INTO public.set_scores(match_id,set_no,score1,score2,set_winner) VALUES ('c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7',1,6,4,'11111111-1111-1111-1111-111111111111'); COMMIT;
\elif :DF_HOLDER
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true); SELECT public.create_match_dispute('c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7','dispute first','[{"score1":4,"score2":6}]'::jsonb); SELECT pg_sleep(3); COMMIT;
\elif :DF_WAITER
BEGIN; SET LOCAL ROLE postgres; UPDATE public.matches SET confirmation_status=3,confirmed_at=clock_timestamp(),confirmation_deadline=NULL,dt_updated=clock_timestamp() WHERE match_id='c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7' AND confirmation_status=1 AND confirmation_deadline IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.match_disputes WHERE match_id='c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7' AND status=1); COMMIT;
\elif :DF_ASSERT
BEGIN; SET LOCAL ROLE postgres;
DO $$ BEGIN IF (SELECT confirmation_status FROM public.matches WHERE match_id='c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7')<>2 OR (SELECT confirmed_at FROM public.matches WHERE match_id='c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7') IS NOT NULL OR (SELECT confirmation_deadline FROM public.matches WHERE match_id='c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7') IS NOT NULL OR (SELECT count(*) FROM public.match_disputes WHERE match_id='c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7' AND status=1)<>1 THEN RAISE EXCEPTION 'dispute precedence failed'; END IF; END $$; ROLLBACK;
\elif :AC_PREPARE
BEGIN; SET LOCAL ROLE postgres;
INSERT INTO public.matches(match_id,dt_match,match_type,total_set_amount,winner,dt_created,dt_updated,registered_by,confirmation_status,confirmation_deadline,score1_user_id,client_request_id)
VALUES ('77777777-7777-7777-7777-777777777777',now(),1,1,'11111111-1111-1111-1111-111111111111',now(),now(),'11111111-1111-1111-1111-111111111111',1,clock_timestamp()-interval '1 second','11111111-1111-1111-1111-111111111111','88888888-8888-8888-8888-888888888888');
INSERT INTO public.match_participants(match_id,participant_id) VALUES ('77777777-7777-7777-7777-777777777777','11111111-1111-1111-1111-111111111111'),('77777777-7777-7777-7777-777777777777','22222222-2222-2222-2222-222222222222'); COMMIT;
\elif :AC_HOLDER
BEGIN; SET LOCAL ROLE postgres; SELECT match_id FROM public.matches WHERE match_id='77777777-7777-7777-7777-777777777777' FOR UPDATE; UPDATE public.matches SET confirmation_status=3,confirmed_at=clock_timestamp(),confirmation_deadline=NULL,dt_updated=clock_timestamp() WHERE match_id='77777777-7777-7777-7777-777777777777' AND confirmation_status=1 AND confirmation_deadline IS NOT NULL AND clock_timestamp() >= confirmation_deadline AND NOT EXISTS (SELECT 1 FROM public.match_disputes WHERE match_id='77777777-7777-7777-7777-777777777777' AND status=1); SELECT pg_sleep(3); COMMIT;
\elif :AC_WAITER
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true); SELECT public.create_match_dispute('77777777-7777-7777-7777-777777777777','dispute before auto','[{"score1":4,"score2":6}]'::jsonb); COMMIT;
\elif :AC_ASSERT
BEGIN; SET LOCAL ROLE postgres;
DO $$ BEGIN IF (SELECT confirmation_status FROM public.matches WHERE match_id='77777777-7777-7777-7777-777777777777')<>3 OR (SELECT confirmed_at FROM public.matches WHERE match_id='77777777-7777-7777-7777-777777777777') IS NULL OR (SELECT confirmation_deadline FROM public.matches WHERE match_id='77777777-7777-7777-7777-777777777777') IS NOT NULL OR (SELECT count(*) FROM public.match_disputes WHERE match_id='77777777-7777-7777-7777-777777777777')<>0 THEN RAISE EXCEPTION 'automatic confirmation precedence failed'; END IF; END $$; ROLLBACK;
\elif :AC_ASSERT_OLD
BEGIN; SET LOCAL ROLE postgres;
DO $$ BEGIN IF (SELECT confirmation_status FROM public.matches WHERE match_id='f7f7f7f7-f7f7-f7f7-f7f7-f7f7f7f7f7f7')<>3 OR (SELECT confirmed_at FROM public.matches WHERE match_id='f7f7f7f7-f7f7-f7f7-f7f7-f7f7f7f7f7f7') IS NULL OR (SELECT confirmation_deadline FROM public.matches WHERE match_id='f7f7f7f7-f7f7-f7f7-f7f7-f7f7f7f7f7f7') IS NOT NULL OR (SELECT count(*) FROM public.match_disputes WHERE match_id='f7f7f7f7-f7f7-f7f7-f7f7-f7f7-f7f7f7f7f7f7')<>0 THEN RAISE EXCEPTION 'automatic confirmation precedence failed'; END IF; END $$; ROLLBACK;
\elif :AD_PREPARE
BEGIN; SET LOCAL ROLE postgres;
INSERT INTO public.matches(match_id,dt_match,match_type,total_set_amount,winner,dt_created,dt_updated,registered_by,confirmation_status,confirmation_deadline,score1_user_id,client_request_id)
VALUES ('90909090-9090-9090-9090-909090909090',now(),1,1,'11111111-1111-1111-1111-111111111111',now(),now(),'11111111-1111-1111-1111-111111111111',1,clock_timestamp()+interval '1 second','11111111-1111-1111-1111-111111111111','91919191-9191-9191-9191-919191919191');
INSERT INTO public.match_participants(match_id,participant_id) VALUES ('90909090-9090-9090-9090-909090909090','11111111-1111-1111-1111-111111111111'),('90909090-9090-9090-9090-909090909090','22222222-2222-2222-2222-222222222222'); INSERT INTO public.set_scores(match_id,set_no,score1,score2,set_winner) VALUES ('90909090-9090-9090-9090-909090909090',1,6,4,'11111111-1111-1111-1111-111111111111'); COMMIT;
\elif :AD_HOLDER
BEGIN; SET LOCAL ROLE authenticated; SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',true); SELECT public.create_match_dispute('90909090-9090-9090-9090-909090909090','dispute before auto deadline','[{"score1":4,"score2":6}]'::jsonb); SELECT pg_sleep(3); COMMIT;
\elif :AD_WAITER
BEGIN; SET LOCAL ROLE postgres; SELECT match_id FROM public.matches WHERE match_id='90909090-9090-9090-9090-909090909090' FOR UPDATE; UPDATE public.matches SET confirmation_status=3,confirmed_at=clock_timestamp(),confirmation_deadline=NULL,dt_updated=clock_timestamp() WHERE match_id='90909090-9090-9090-9090-909090909090' AND confirmation_status=1 AND confirmation_deadline IS NOT NULL AND clock_timestamp() >= confirmation_deadline AND NOT EXISTS (SELECT 1 FROM public.match_disputes WHERE match_id='90909090-9090-9090-9090-909090909090' AND status=1); COMMIT;
\elif :AD_ASSERT
BEGIN; SET LOCAL ROLE postgres;
DO $$ BEGIN IF (SELECT confirmation_status FROM public.matches WHERE match_id='90909090-9090-9090-9090-909090909090')<>2 OR (SELECT confirmed_at FROM public.matches WHERE match_id='90909090-9090-9090-9090-909090909090') IS NOT NULL OR (SELECT confirmation_deadline FROM public.matches WHERE match_id='90909090-9090-9090-9090-909090909090') IS NOT NULL OR (SELECT count(*) FROM public.match_disputes WHERE match_id='90909090-9090-9090-9090-909090909090' AND status=1)<>1 THEN RAISE EXCEPTION 'automatic dispute precedence failed'; END IF; END $$; ROLLBACK;
\elif :ASSERT
BEGIN; SET LOCAL ROLE postgres;
DO $$ BEGIN
 IF (SELECT count(*) FROM public.match_disputes WHERE match_id='d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7' AND status=1) <> 1
 OR (SELECT count(*) FROM public.match_dispute_set_scores s JOIN public.match_disputes d USING(dispute_id) WHERE d.match_id='d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7') <> 1
 OR (SELECT confirmation_status FROM public.matches WHERE match_id='d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7') <> 2
 THEN RAISE EXCEPTION 'concurrency final-state assertion failed'; END IF;
END $$; ROLLBACK;
\elif :CLEANUP
BEGIN; SET LOCAL ROLE postgres; DELETE FROM public.matches WHERE match_id IN ('d7d7d7d7-d7d7-d7d7-d7d7-d7d7d7d7d7d7','e7e7e7e7-e7e7-e7e7-e7e7-e7e7e7e7e7e7','a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7','b7b7b7b7-b7b7-b7b7-b7b7-b7b7b7b7b7b7','c7c7c7c7-c7c7-c7c7-c7c7-c7c7c7c7c7c7','77777777-7777-7777-7777-777777777777','90909090-9090-9090-9090-909090909090'); COMMIT;
\endif
