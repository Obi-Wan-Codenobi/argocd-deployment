#!/bin/bash
set -uo pipefail

root=$(cd "$(dirname "$0")/../server" && pwd)
name=trading-argocd-pg
net=$name-net
image=postgres:16.16-alpine3.25
port=${PGTEST_PORT:-$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')}
rnd() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24; }
admin_pw=$(rnd); portfolio_pw=$(rnd); trading_pw=$(rnd); portfolio_pw2=$(rnd)

pass=0; fail=0
cleanup() { docker rm -f "$name" >/dev/null 2>&1; docker network rm "$net" >/dev/null 2>&1; }
trap cleanup EXIT
cleanup
docker network create "$net" >/dev/null || exit 1

docker run -d --name "$name" --network "$net" -p "127.0.0.1:$port:5432" \
  --user 70:70 \
  -e POSTGRES_USER=pgadmin -e POSTGRES_DB=postgres -e POSTGRES_PASSWORD="$admin_pw" \
  -e PGDATA=/var/lib/postgresql/data/pgdata \
  -v "$root/config/pg_hba.conf:/etc/postgres/pg_hba.conf:ro" \
  "$image" -c hba_file=/etc/postgres/pg_hba.conf >/dev/null || exit 1

for _ in $(seq 60); do
  docker exec "$name" pg_isready -q -U pgadmin -d postgres && break
  sleep 1
done
sleep 2

run_setup() {
  docker run --rm --network "$net" --user 70:70 \
    -e PGHOST="$name" -e PGUSER=pgadmin -e PGPASSWORD="$admin_pw" \
    -e PORTFOLIO_APP_PASSWORD="$1" -e TRADING_BACK_TESTING_APP_PASSWORD="$trading_pw" \
    -v "$root/config:/scripts:ro" "$image" /bin/sh /scripts/setup.sh
}

q() {
  local user=$1 pw=$2 db=$3 sql=$4
  docker run --rm --network "$net" -e PGHOST="$name" -e PGUSER="$user" -e PGPASSWORD="$pw" \
    -e PGDATABASE="$db" -e PGCONNECT_TIMEOUT=5 "$image" psql -v ON_ERROR_STOP=1 -tA -c "$sql" 2>&1
}

ok() { if [ "$2" = ok ]; then pass=$((pass+1)); echo "PASS $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
allowed() { local out; out=$(q "$2" "$3" "$4" "$5"); [ $? -eq 0 ] && ok "$1" ok || { ok "$1" no; echo "  $out"; }; }
denied() { local out; out=$(q "$2" "$3" "$4" "$5"); [ $? -ne 0 ] && ok "$1" ok || { ok "$1" no; echo "  unexpected success: $out"; }; }

echo "== setup run 1"; run_setup "$portfolio_pw" || { echo "FAIL setup run 1"; exit 1; }
echo "== setup run 2 (idempotent)"; run_setup "$portfolio_pw" || { echo "FAIL setup run 2"; exit 1; }
echo "== setup run 3 (rotated portfolio password)"; run_setup "$portfolio_pw2" || { echo "FAIL setup run 3"; exit 1; }

denied  "old portfolio password rejected after rotation" portfolio_app "$portfolio_pw" portfolio "select 1"
allowed "new portfolio password works" portfolio_app "$portfolio_pw2" portfolio "select 1"
allowed "trading_back_testing_app connects to trading_back_testing" trading_back_testing_app "$trading_pw" trading_back_testing "create table t_trading(x int); insert into t_trading values (1)"
allowed "portfolio_app creates a table in portfolio" portfolio_app "$portfolio_pw2" portfolio "create table t_portfolio(x int)"
denied  "trading_back_testing_app cannot connect to portfolio" trading_back_testing_app "$trading_pw" portfolio "select 1"
denied  "portfolio_app cannot connect to trading_back_testing" portfolio_app "$portfolio_pw2" trading_back_testing "select 1"
out=$(q trading_back_testing_app "$trading_pw" portfolio "select 1")
case "$out" in *"pg_hba.conf rejects"*) ok "trading_back_testing_app -> portfolio is refused by pg_hba" ok;; *) ok "trading_back_testing_app -> portfolio is refused by pg_hba" no; echo "  $out";; esac
denied  "trading_back_testing_app cannot connect to postgres db" trading_back_testing_app "$trading_pw" postgres "select 1"
denied  "portfolio_app cannot connect to template1" portfolio_app "$portfolio_pw2" template1 "select 1"
denied  "wrong password rejected" trading_back_testing_app wrong trading_back_testing "select 1"
denied  "unknown role rejected" nobody "$trading_pw" trading_back_testing "select 1"
for r in "trading_back_testing_app:$trading_pw:trading_back_testing" "portfolio_app:$portfolio_pw2:portfolio"; do
  IFS=: read -r u p d <<<"$r"
  denied  "$u cannot create roles" "$u" "$p" "$d" "create role evil login"
  denied  "$u cannot create databases" "$u" "$p" "$d" "create database evil"
  denied  "$u cannot read pg_authid" "$u" "$p" "$d" "select rolpassword from pg_authid"
  denied  "$u cannot read pg_shadow" "$u" "$p" "$d" "select passwd from pg_shadow"
  denied  "$u cannot read server files" "$u" "$p" "$d" "select pg_read_file('/etc/passwd')"
  denied  "$u cannot COPY to program" "$u" "$p" "$d" "copy (select 1) to program 'id'"
  allowed "$u is not superuser" "$u" "$p" "$d" "select 1 where not (select rolsuper or rolcreaterole or rolcreatedb or rolreplication from pg_roles where rolname=current_user)"
done
out=$(q trading_back_testing_app "$trading_pw" trading_back_testing "select count(*) from pg_roles where rolname=current_user and (rolsuper or rolcreaterole or rolcreatedb or rolreplication or rolbypassrls)")
[ "$out" = 0 ] && ok "trading_back_testing_app has no privileged attributes" ok || { ok "trading_back_testing_app has no privileged attributes" no; echo "  $out"; }
denied  "portfolio_app cannot assume trading_back_testing_app" portfolio_app "$portfolio_pw2" portfolio "set role trading_back_testing_app"

out=$(q pgadmin "$admin_pw" postgres "select string_agg(datname, ',' order by datname) from pg_database where datname in ('portfolio','trading_back_testing')")
[ "$out" = "portfolio,trading_back_testing" ] && ok "admin sees both databases" ok || { ok "admin sees both databases" no; echo "  $out"; }
out=$(q pgadmin "$admin_pw" postgres "select string_agg(datname||'='||pg_get_userbyid(datdba), ',' order by datname) from pg_database where datname in ('portfolio','trading_back_testing')")
[ "$out" = "portfolio=portfolio_app,trading_back_testing=trading_back_testing_app" ] && ok "databases owned by their app roles" ok || { ok "databases owned by their app roles" no; echo "  $out"; }
allowed "admin reads pg_authid" pgadmin "$admin_pw" postgres "select count(*) from pg_authid"
allowed "admin reads trading-back-testing table" pgadmin "$admin_pw" trading_back_testing "select count(*) from t_trading"
allowed "admin reads portfolio table" pgadmin "$admin_pw" portfolio "select count(*) from t_portfolio"
allowed "admin creates and drops a role" pgadmin "$admin_pw" postgres "create role tmp_role; drop role tmp_role"
denied  "admin wrong password rejected" pgadmin wrong postgres "select 1"

out=$(docker exec -e PGPASSWORD="$admin_pw" "$name" psql -U pgadmin -d postgres -tA -c "select 1" 2>&1)
[ "$out" = 1 ] && ok "local socket admin with password works" ok || { ok "local socket admin with password works" no; echo "  $out"; }
out=$(docker exec "$name" psql -U trading_back_testing_app -d trading_back_testing -tA -c "select 1" 2>&1)
[ $? -ne 0 ] && ok "local socket trading_back_testing_app rejected" ok || { ok "local socket trading_back_testing_app rejected" no; }

echo "== backup script"
vol=$name-backups
docker volume rm "$vol" >/dev/null 2>&1; docker volume create "$vol" >/dev/null
docker run --rm --user 0:0 -v "$vol:/backups" "$image" chown 70:70 /backups
for i in 1 2 3; do
  docker run --rm --network "$net" --user 70:70 -e PGHOST="$name" -e PGUSER=pgadmin -e PGPASSWORD="$admin_pw" -e KEEP=2 \
    -v "$root/config:/scripts:ro" -v "$vol:/backups" "$image" /bin/sh /scripts/backup.sh >/dev/null 2>&1 || echo "backup run $i failed"
  sleep 1
done
n=$(docker run --rm -v "$vol:/backups:ro" "$image" sh -c 'ls /backups/portfolio-*.dump | wc -l' | tr -d ' ')
[ "$n" = 2 ] && ok "backup keeps only KEEP dumps per database" ok || { ok "backup keeps only KEEP dumps per database" no; echo "  $n"; }
out=$(docker run --rm -v "$vol:/backups:ro" "$image" sh -c 'pg_restore -l "$(ls -1t /backups/trading_back_testing-*.dump | head -1)" | grep -c t_trading')
[ "${out:-0}" -ge 1 ] && ok "dump is a restorable custom-format archive containing t_trading" ok || { ok "dump is restorable" no; echo "  $out"; }
docker volume rm "$vol" >/dev/null 2>&1

echo; echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
