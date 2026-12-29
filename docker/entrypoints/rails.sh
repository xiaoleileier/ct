#!/bin/sh

set -x

# Remove a potentially pre-existing server.pid for Rails.
rm -rf /app/tmp/pids/server.pid
rm -rf /app/tmp/cache/*

echo "Waiting for postgres to become ready...."

# Let DATABASE_URL env take presedence over individual connection params.
# This is done to avoid printing the DATABASE_URL in the logs
$(docker/entrypoints/helpers/pg_database_url.rb)
PG_READY="pg_isready -h $POSTGRES_HOST -p $POSTGRES_PORT -U $POSTGRES_USERNAME"

until $PG_READY
do
  sleep 2;
done

echo "Database ready to accept connections."

#install missing gems for local dev as we are using base image compiled for production
bundle install

BUNDLE="bundle check"

until $BUNDLE
do
  sleep 2;
done

# Only the production web server runs upgrades, never consoles or maintenance commands.
if [ "${RAILS_ENV:-}" = production ] && [ "${AUTO_MIGRATE:-true}" = true ]; then
  case "$*" in
    "bundle exec rails s"|"bundle exec rails s "*|"bundle exec rails server"|"bundle exec rails server "*)
      bundle exec rails db:upgrade_if_pending || {
        echo "Database upgrade failed; refusing to start Rails." >&2
        exit 1
      }
      ;;
  esac
fi

# Execute the main process of the container
exec "$@"
