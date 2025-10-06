#!/bin/bash
set -e

# This script runs as the postgres user during initialization
# It has access to all environment variables passed to the container

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-EOSQL
    -- Create Grafana user with the password from environment
    CREATE USER grafana WITH PASSWORD '$GF_DATABASE_PASSWORD';
    
    -- Create Grafana database
    CREATE DATABASE grafana WITH OWNER grafana;
EOSQL

echo "Grafana database and user created successfully"
