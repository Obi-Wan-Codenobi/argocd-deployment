#!/bin/sh
set -eu

: "${PGHOST:?}" "${PGUSER:?}" "${PGPASSWORD:?}"
: "${PORTFOLIO_APP_PASSWORD:?}" "${TRADING_BACK_TESTING_APP_PASSWORD:?}"
export PGHOST PGUSER PGPASSWORD
export PGDATABASE=postgres
here=$(dirname "$0")

until pg_isready -q; do
  echo "waiting for postgres"
  sleep 3
done

psql -v ON_ERROR_STOP=1 -q <<'SQL'
SELECT 'REVOKE ALL ON DATABASE ' || quote_ident(datname) || ' FROM PUBLIC'
FROM pg_database WHERE datname IN ('postgres', 'template1') \gexec
SQL

psql -v ON_ERROR_STOP=1 -q -v role=portfolio_app -v db=portfolio \
  -v pwenv=PORTFOLIO_APP_PASSWORD -f "$here/app.sql"
psql -v ON_ERROR_STOP=1 -q -v role=trading_back_testing_app -v db=trading_back_testing \
  -v pwenv=TRADING_BACK_TESTING_APP_PASSWORD -f "$here/app.sql"

echo "database setup complete"
