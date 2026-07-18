# Database

This directory contains the first PostgreSQL database foundation for CeCe TradingBot.

## Scope

The initial schema stores market data only:

- Binance Spot instruments and OHLCV candles
- Binance tokenized securities metadata, status, and OHLCV candles
- Raw source payloads, ingestion watermarks, and API request logs

Trading orders, wallets, AI models, and strategy decisions are intentionally excluded for now.

## Start PostgreSQL

Copy `.env.example` to `.env`, then start PostgreSQL:

```powershell
Copy-Item .env.example .env
docker compose up -d postgres
```

The initial migration is mounted into `/docker-entrypoint-initdb.d/` and runs automatically when the database volume is created for the first time.

Default connection settings:

```text
host=localhost
port=5433
database=cece_tradingbot
user=cece
password=cece_dev_password
```

## Recreate The Local Database

This deletes the local PostgreSQL volume and reruns the initial migration:

```powershell
docker compose down -v
docker compose up -d postgres
```

## Manual Migration

If PostgreSQL is already running somewhere else, apply the schema directly:

```powershell
psql "postgresql://cece:cece_dev_password@localhost:5433/cece_tradingbot" -f db/migrations/001_initial_schema.sql
```
