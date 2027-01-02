#!/usr/bin/env bash
set -euo pipefail

# 専用コンテナ以外へ接続しないSTEP 3-Fランナー。
CONTAINER="supabase_db_tennis_rival_issue87_dispute"
TEST_SQL="supabase/tests/database/match_dispute_concurrency_test.sql"
ROLLBACK_SQL="supabase/tests/database/match_dispute_rollback_test.sql"

run_rollback_sql() {
  local mode="$1"
  docker exec -i "$CONTAINER" psql -U postgres -d postgres -X -v ON_ERROR_STOP=1 \
    -v ERR_DISPUTE=0 -v ERR_SCORES=0 -v ERR_MATCH=0 -v CI_PREPARE=0 -v CI_CALL=0 -v CI_ASSERT=0 -v "$mode=1" \
    -P pager=off < "$ROLLBACK_SQL"
}

run_concurrent_match_registration() {
  local run_id="$(date +%s)-$$"
  local holder_app="issue87_holder_${run_id}"
  local waiter_app="issue87_waiter_${run_id}"
  local client_id="$(uuidgen | tr '[:upper:]' '[:lower:]')"
  local fifo="$(mktemp -u)"
  local holder_log="$(mktemp)"
  local waiter_log="$(mktemp)"
  mkfifo "$fifo"

  cleanup_match_registration() {
    exec 3>&- 2>/dev/null || true
    rm -f "$fifo" "$holder_log" "$waiter_log"
  }
  trap cleanup_match_registration RETURN

  # FIFOを開いたままにして、HOLDERのトランザクションをEOFで終了させない。
  docker exec -i "$CONTAINER" psql -U postgres -d postgres -X -v ON_ERROR_STOP=1 \
    -P pager=off < "$fifo" >"$holder_log" 2>&1 &
  local holder_process=$!
  exec 3<>"$fifo"
  printf "BEGIN; SET LOCAL ROLE authenticated; SET LOCAL application_name TO '%s'; SELECT set_config('request.jwt.claim.sub','11111111-1111-1111-1111-111111111111',true); SELECT pg_backend_pid(); SELECT public.create_singles_match(now(),1::smallint,'11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','[{\"score1\":6,\"score2\":4}]'::jsonb,'%s'::uuid); SELECT 'HOLDER_READY';\n" "$holder_app" "$client_id" >&3

  local holder_pid=""
  for _ in $(seq 1 100); do
    holder_pid="$(docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT pid FROM pg_stat_activity WHERE application_name='${holder_app}' AND state <> 'idle' LIMIT 1;")"
    if grep -q HOLDER_READY "$holder_log" && [ -n "$holder_pid" ]; then break; fi
    sleep 0.1
  done
  if ! grep -q HOLDER_READY "$holder_log" || [ -z "$holder_pid" ]; then
    cat "$holder_log" >&2
    return 1
  fi

  docker exec -i "$CONTAINER" psql -U postgres -d postgres -X -v ON_ERROR_STOP=1 \
    -P pager=off >"$waiter_log" 2>&1 <<SQL &
BEGIN;
SET LOCAL ROLE authenticated;
SET LOCAL application_name TO '${waiter_app}';
SELECT set_config('request.jwt.claim.sub','11111111-1111-1111-1111-111111111111',true);
SELECT pg_backend_pid();
SELECT public.create_singles_match(now(),1::smallint,'11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','[{"score1":6,"score2":4}]'::jsonb,'${client_id}'::uuid);
COMMIT;
SQL
  local waiter_process=$!

  local waiter_pid=""
  local observed=""
  for _ in $(seq 1 100); do
    waiter_pid="$(docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT pid FROM pg_stat_activity WHERE application_name='${waiter_app}' LIMIT 1;")"
    if [ -n "$waiter_pid" ]; then
      observed="$(docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT CASE WHEN wait_event_type='Lock' AND ${holder_pid} = ANY(pg_blocking_pids(pid)) THEN wait_event_type || ':' || coalesce(wait_event,'') ELSE '' END FROM pg_stat_activity WHERE pid=${waiter_pid};")"
      if [ -n "$observed" ]; then break; fi
    fi
    sleep 0.1
  done
  if [ -z "$observed" ]; then
    docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT pid,application_name,state,wait_event_type,wait_event,pg_blocking_pids(pid) FROM pg_stat_activity WHERE application_name IN ('${holder_app}','${waiter_app}');" >&2
    return 1
  fi
  docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT l.pid,l.locktype,l.mode,l.granted,l.transactionid FROM pg_locks l WHERE l.pid IN (${holder_pid},${waiter_pid});" >&2
  printf "COMMIT;\n" >&3
  exec 3>&-
  wait "$holder_process"
  wait "$waiter_process"

  local holder_match waiter_match
  holder_match="$(grep -Eo '[0-9a-f-]{36}' "$holder_log" | tail -1)"
  waiter_match="$(grep -Eo '[0-9a-f-]{36}' "$waiter_log" | tail -1)"
  [ -n "$holder_match" ] && [ "$holder_match" = "$waiter_match" ] || { cat "$holder_log" "$waiter_log" >&2; return 1; }
  docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT CASE WHEN count(*)=1 AND (SELECT registered_by FROM public.matches WHERE client_request_id='${client_id}')='11111111-1111-1111-1111-111111111111'::uuid AND (SELECT confirmation_status FROM public.matches WHERE client_request_id='${client_id}')=1 THEN 'OK' ELSE 'FAIL' END FROM public.matches WHERE client_request_id='${client_id}';" | grep -Fx OK
  docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "DELETE FROM public.matches WHERE client_request_id='${client_id}'::uuid;" >/dev/null
}

run_sql() {
  local mode="$1"
  case "$mode" in
    prepare) mode=PREPARE ;;
    holder_commit) mode=HOLDER_COMMIT ;;
    holder_rollback) mode=HOLDER_ROLLBACK ;;
    assert) mode=ASSERT ;;
    cleanup) mode=CLEANUP ;;
    *) echo "unknown mode: $mode" >&2; return 2 ;;
  esac
  docker exec -i "$CONTAINER" psql -U postgres -d postgres -X -v ON_ERROR_STOP=1 \
    -v PREPARE=0 -v HOLDER_COMMIT=0 -v HOLDER_ROLLBACK=0 -v ASSERT=0 -v CLEANUP=0 \
    -v RB_PREPARE=0 -v RB_HOLDER=0 -v RB_WAITER=0 -v RB_ASSERT=0 \
    -v DL_PREPARE=0 -v DL_HOLDER=0 -v DL_WAITER=0 -v DL_ASSERT=0 \
    -v FC_PREPARE=0 -v FC_HOLDER=0 -v FC_WAITER=0 -v FC_ASSERT=0 \
    -v DF_PREPARE=0 -v DF_HOLDER=0 -v DF_WAITER=0 -v DF_ASSERT=0 \
    -v AC_PREPARE=0 -v AC_HOLDER=0 -v AC_WAITER=0 -v AC_ASSERT=0 -v AC_ASSERT_OLD=0 \
    -v AD_PREPARE=0 -v AD_HOLDER=0 -v AD_WAITER=0 -v AD_ASSERT=0 \
    -v "$mode=1" -P pager=off < "$TEST_SQL"
}

run_sql cleanup || true
run_sql prepare >/dev/null
run_rollback_sql ERR_DISPUTE >/dev/null
run_rollback_sql ERR_SCORES >/dev/null
run_rollback_sql ERR_MATCH >/dev/null

wait_for_holder() {
  local sleep_sql="$1"
  for _ in $(seq 1 50); do
    if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc \
      "SELECT count(*) > 0 FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND query LIKE '%${sleep_sql}%';" | grep -q t; then
      return 0
    fi
    sleep 0.1
  done
  echo "holder did not reach lock-holding wait state" >&2
  return 1
}

holder_log="$(mktemp)"
waiter_log="$(mktemp)"
cleanup() {
  run_sql cleanup >/dev/null 2>&1 || true
  rm -f "$holder_log" "$waiter_log"
}
trap cleanup EXIT INT TERM

run_concurrent_match_registration

# セッション1が行ロックを保持したまま待機し、セッション2を独立接続で開始する。
(run_sql holder_commit >"$holder_log" 2>&1) & holder_pid=$!
wait_for_holder 'pg_sleep(3)'
docker exec -i "$CONTAINER" psql -U postgres -d postgres -X -v ON_ERROR_STOP=1 \
  -v PREPARE=0 -v HOLDER_COMMIT=0 -v HOLDER_ROLLBACK=1 -v ASSERT=0 -v CLEANUP=0 \
  -P pager=off < "$TEST_SQL" >"$waiter_log" 2>&1 & waiter_pid=$!

# pg_stat_activityで実際のブロック待機を確認する。
blocked=0
for _ in $(seq 1 30); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc \
    "SELECT count(*) > 0 FROM pg_stat_activity WHERE wait_event_type = 'Lock' AND query LIKE '%create_match_dispute%';" | grep -q t; then
    blocked=1
    break
  fi
  sleep 0.1
done
if [ "$blocked" -ne 1 ]; then
  echo "row-lock wait was not observed" >&2
  kill "$holder_pid" "$waiter_pid" 2>/dev/null || true
  exit 1
fi

wait "$holder_pid"
waiter_rc=0
wait "$waiter_pid" || waiter_rc=$?
if [ "$waiter_rc" -eq 0 ]; then
  echo "second concurrent request unexpectedly succeeded" >&2
  exit 1
fi
run_sql assert

# ロールバックしたセッションの理由が残らず、コミット側だけが残ることを確認する。
docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc \
  "SELECT d.reason FROM public.match_disputes d JOIN public.matches m USING(match_id) WHERE m.client_request_id = 'f7f7f7f7-f7f7-f7f7-f7f7-f7f7f7f7f7f7'::uuid;" |
  grep -Fx 'holder commit'

run_sql cleanup >/dev/null

run_special() {
  local mode="$1"
  docker exec -i "$CONTAINER" psql -U postgres -d postgres -X -v ON_ERROR_STOP=1 \
    -v PREPARE=0 -v HOLDER_COMMIT=0 -v HOLDER_ROLLBACK=0 -v ASSERT=0 -v CLEANUP=0 \
    -v RB_PREPARE=0 -v RB_HOLDER=0 -v RB_WAITER=0 -v RB_ASSERT=0 \
    -v DL_PREPARE=0 -v DL_HOLDER=0 -v DL_WAITER=0 -v DL_ASSERT=0 \
    -v FC_PREPARE=0 -v FC_HOLDER=0 -v FC_WAITER=0 -v FC_ASSERT=0 \
    -v DF_PREPARE=0 -v DF_HOLDER=0 -v DF_WAITER=0 -v DF_ASSERT=0 \
    -v AC_PREPARE=0 -v AC_HOLDER=0 -v AC_WAITER=0 -v AC_ASSERT=0 -v AC_ASSERT_OLD=0 \
    -v AD_PREPARE=0 -v AD_HOLDER=0 -v AD_WAITER=0 -v AD_ASSERT=0 \
    -v "$mode=1" -P pager=off < "$TEST_SQL"
}

run_special RB_PREPARE >/dev/null
(run_special RB_HOLDER >"$holder_log" 2>&1) & rb_holder=$!
wait_for_holder 'pg_sleep(3)'
(run_special RB_WAITER >"$waiter_log" 2>&1) & rb_waiter=$!
blocked=0
for _ in $(seq 1 50); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT count(*) > 0 FROM pg_stat_activity w WHERE wait_event_type='Lock' AND query LIKE '%create_match_dispute%' AND cardinality(pg_blocking_pids(w.pid)) > 0;" | grep -q t; then blocked=1; break; fi
  sleep 0.1
done
if [ "$blocked" -ne 1 ]; then echo "rollback pattern lock wait not observed" >&2; exit 1; fi
docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND query LIKE '%first request%';" >/dev/null
wait "$rb_holder" || true
wait "$rb_waiter"
run_special RB_ASSERT >/dev/null

run_special DL_PREPARE >/dev/null
(run_special DL_HOLDER >"$holder_log" 2>&1) & dl_holder=$!
wait_for_holder 'pg_sleep(3)'
(run_special DL_WAITER >"$waiter_log" 2>&1) & dl_waiter=$!
blocked=0
for _ in $(seq 1 50); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT count(*) > 0 FROM pg_stat_activity w WHERE wait_event_type='Lock' AND query LIKE '%create_match_dispute%' AND cardinality(pg_blocking_pids(w.pid)) > 0;" | grep -q t; then blocked=1; break; fi
  sleep 0.1
done
if [ "$blocked" -ne 1 ]; then echo "deadline pattern lock wait not observed" >&2; exit 1; fi
expired=0
for _ in $(seq 1 100); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT clock_timestamp() >= confirmation_deadline FROM public.matches WHERE match_id='a7a7a7a7-a7a7-a7a7-a7a7-a7a7a7a7a7a7';" | grep -q t; then expired=1; break; fi
  sleep 0.1
done
if [ "$expired" -ne 1 ]; then echo "deadline was not reached" >&2; exit 1; fi
docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND query LIKE '%confirmation_deadline FROM public.matches%';" >/dev/null
wait "$dl_holder" || true
wait "$dl_waiter" || true
run_special DL_ASSERT >/dev/null

run_special FC_PREPARE >/dev/null
(run_special FC_HOLDER >"$holder_log" 2>&1) & fc_holder=$!
wait_for_holder 'pg_sleep(3)'
(run_special FC_WAITER >"$waiter_log" 2>&1) & fc_waiter=$!
blocked=0
for _ in $(seq 1 50); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT count(*) > 0 FROM pg_stat_activity w WHERE wait_event_type='Lock' AND query LIKE '%create_match_dispute%' AND cardinality(pg_blocking_pids(w.pid)) > 0;" | grep -q t; then blocked=1; break; fi
  sleep 0.1
done
if [ "$blocked" -ne 1 ]; then echo "manual-confirmation pattern lock wait not observed" >&2; exit 1; fi
docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND query LIKE '%manual after confirmation%';" >/dev/null
wait "$fc_holder" || true
wait "$fc_waiter" || true
run_special FC_ASSERT >/dev/null

run_special DF_PREPARE >/dev/null
(run_special DF_HOLDER >"$holder_log" 2>&1) & df_holder=$!
wait_for_holder 'pg_sleep(3)'
(run_special DF_WAITER >"$waiter_log" 2>&1) & df_waiter=$!
blocked=0
for _ in $(seq 1 50); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT count(*) > 0 FROM pg_stat_activity w WHERE wait_event_type='Lock' AND query LIKE '%UPDATE public.matches SET confirmation_status=3%' AND cardinality(pg_blocking_pids(w.pid)) > 0;" | grep -q t; then blocked=1; break; fi
  sleep 0.1
done
if [ "$blocked" -ne 1 ]; then echo "dispute-before-manual pattern lock wait not observed" >&2; exit 1; fi
wait "$df_holder"
wait "$df_waiter"
run_special DF_ASSERT >/dev/null

run_special AC_PREPARE >/dev/null
(run_special AC_HOLDER >"$holder_log" 2>&1) & ac_holder=$!
wait_for_holder 'pg_sleep(3)'
(run_special AC_WAITER >"$waiter_log" 2>&1) & ac_waiter=$!
blocked=0
for _ in $(seq 1 50); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT count(*) > 0 FROM pg_stat_activity w WHERE wait_event_type='Lock' AND query LIKE '%create_match_dispute%' AND cardinality(pg_blocking_pids(w.pid)) > 0;" | grep -q t; then blocked=1; break; fi
  sleep 0.1
done
if [ "$blocked" -ne 1 ]; then echo "automatic-confirmation pattern lock wait not observed" >&2; exit 1; fi
docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND query LIKE '%dispute before auto%';" >/dev/null
wait "$ac_holder" || true
wait "$ac_waiter" || true
run_special AC_ASSERT >/dev/null

run_special AD_PREPARE >/dev/null
(run_special AD_HOLDER >"$holder_log" 2>&1) & ad_holder=$!
wait_for_holder 'pg_sleep(3)'
(run_special AD_WAITER >"$waiter_log" 2>&1) & ad_waiter=$!
blocked=0
for _ in $(seq 1 50); do
  if docker exec "$CONTAINER" psql -U postgres -d postgres -Atqc "SELECT count(*) > 0 FROM pg_stat_activity w WHERE wait_event_type='Lock' AND query LIKE '%FOR UPDATE%' AND cardinality(pg_blocking_pids(w.pid)) > 0;" | grep -q t; then blocked=1; break; fi
  sleep 0.1
done
if [ "$blocked" -ne 1 ]; then echo "dispute-before-auto pattern lock wait not observed" >&2; exit 1; fi
wait "$ad_holder"
wait "$ad_waiter"
run_special AD_ASSERT >/dev/null
