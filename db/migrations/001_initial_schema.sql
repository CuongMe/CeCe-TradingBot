CREATE SCHEMA IF NOT EXISTS reference;
CREATE SCHEMA IF NOT EXISTS market;
CREATE SCHEMA IF NOT EXISTS ingestion;

DO $$
BEGIN
    CREATE TYPE reference.market_type AS ENUM ('crypto_spot', 'tokenized_securities');
EXCEPTION
    WHEN duplicate_object THEN NULL;
END $$;

DO $$
BEGIN
    CREATE TYPE reference.source_name AS ENUM ('binance_spot', 'binance_tokenized_securities');
EXCEPTION
    WHEN duplicate_object THEN NULL;
END $$;

DO $$
BEGIN
    CREATE TYPE market.candle_interval AS ENUM ('1m', '3m', '5m', '15m', '30m', '1h', '2h', '4h', '6h', '8h', '12h', '1d', '3d', '1w', '1M');
EXCEPTION
    WHEN duplicate_object THEN NULL;
END $$;

CREATE OR REPLACE FUNCTION reference.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;

CREATE TABLE IF NOT EXISTS reference.instruments (
    instrument_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source reference.source_name NOT NULL,
    market_type reference.market_type NOT NULL,
    symbol text NOT NULL,
    display_symbol text,
    base_asset text,
    quote_asset text,
    status text NOT NULL DEFAULT 'unknown',
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    discovered_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT instruments_symbol_not_empty CHECK (length(trim(symbol)) > 0),
    CONSTRAINT instruments_unique_source_market_symbol UNIQUE (source, market_type, symbol)
);

DROP TRIGGER IF EXISTS set_instruments_updated_at ON reference.instruments;
CREATE TRIGGER set_instruments_updated_at
BEFORE UPDATE ON reference.instruments
FOR EACH ROW
EXECUTE FUNCTION reference.set_updated_at();

CREATE TABLE IF NOT EXISTS reference.spot_symbol_metadata (
    instrument_id bigint PRIMARY KEY REFERENCES reference.instruments (instrument_id) ON DELETE CASCADE,
    base_asset text NOT NULL,
    quote_asset text NOT NULL,
    base_asset_precision integer,
    quote_asset_precision integer,
    order_types text[] NOT NULL DEFAULT ARRAY[]::text[],
    permissions text[] NOT NULL DEFAULT ARRAY[]::text[],
    filters jsonb NOT NULL DEFAULT '[]'::jsonb,
    raw_exchange_info jsonb NOT NULL DEFAULT '{}'::jsonb,
    updated_at timestamptz NOT NULL DEFAULT now()
);

DROP TRIGGER IF EXISTS set_spot_symbol_metadata_updated_at ON reference.spot_symbol_metadata;
CREATE TRIGGER set_spot_symbol_metadata_updated_at
BEFORE UPDATE ON reference.spot_symbol_metadata
FOR EACH ROW
EXECUTE FUNCTION reference.set_updated_at();

CREATE TABLE IF NOT EXISTS reference.tokenized_security_metadata (
    instrument_id bigint PRIMARY KEY REFERENCES reference.instruments (instrument_id) ON DELETE CASCADE,
    token_symbol text NOT NULL,
    underlying_symbol text,
    issuer text,
    chain_id text NOT NULL,
    contract_address text NOT NULL,
    decimals integer,
    share_multiplier numeric(38,18),
    raw_metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT tokenized_security_contract_unique UNIQUE (chain_id, contract_address),
    CONSTRAINT tokenized_security_chain_id_not_empty CHECK (length(trim(chain_id)) > 0),
    CONSTRAINT tokenized_security_contract_address_not_empty CHECK (length(trim(contract_address)) > 0)
);

DROP TRIGGER IF EXISTS set_tokenized_security_metadata_updated_at ON reference.tokenized_security_metadata;
CREATE TRIGGER set_tokenized_security_metadata_updated_at
BEFORE UPDATE ON reference.tokenized_security_metadata
FOR EACH ROW
EXECUTE FUNCTION reference.set_updated_at();

CREATE TABLE IF NOT EXISTS ingestion.raw_payloads (
    raw_payload_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source reference.source_name NOT NULL,
    market_type reference.market_type,
    endpoint text NOT NULL,
    stream_name text,
    request_params jsonb NOT NULL DEFAULT '{}'::jsonb,
    payload jsonb NOT NULL,
    payload_hash text NOT NULL,
    received_at timestamptz NOT NULL,
    ingested_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT raw_payloads_endpoint_not_empty CHECK (length(trim(endpoint)) > 0),
    CONSTRAINT raw_payloads_hash_not_empty CHECK (length(trim(payload_hash)) > 0),
    CONSTRAINT raw_payloads_unique_source_endpoint_hash UNIQUE (source, endpoint, payload_hash)
);

CREATE INDEX IF NOT EXISTS raw_payloads_received_at_idx ON ingestion.raw_payloads (received_at DESC);
CREATE INDEX IF NOT EXISTS raw_payloads_payload_gin_idx ON ingestion.raw_payloads USING gin (payload);

CREATE TABLE IF NOT EXISTS market.ohlcv_candles (
    candle_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source reference.source_name NOT NULL,
    market_type reference.market_type NOT NULL,
    instrument_id bigint NOT NULL REFERENCES reference.instruments (instrument_id) ON DELETE CASCADE,
    interval market.candle_interval NOT NULL,
    open_time timestamptz NOT NULL,
    close_time timestamptz NOT NULL,
    open_price numeric(38,18) NOT NULL,
    high_price numeric(38,18) NOT NULL,
    low_price numeric(38,18) NOT NULL,
    close_price numeric(38,18) NOT NULL,
    base_volume numeric(38,18),
    quote_volume numeric(38,18),
    trade_count integer,
    taker_buy_base_volume numeric(38,18),
    taker_buy_quote_volume numeric(38,18),
    is_closed boolean NOT NULL DEFAULT true,
    raw_payload_id bigint REFERENCES ingestion.raw_payloads (raw_payload_id) ON DELETE SET NULL,
    ingested_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT ohlcv_candles_time_order CHECK (close_time > open_time),
    CONSTRAINT ohlcv_candles_price_order CHECK (high_price >= low_price),
    CONSTRAINT ohlcv_candles_nonnegative_volume CHECK (
        (base_volume IS NULL OR base_volume >= 0)
        AND (quote_volume IS NULL OR quote_volume >= 0)
        AND (taker_buy_base_volume IS NULL OR taker_buy_base_volume >= 0)
        AND (taker_buy_quote_volume IS NULL OR taker_buy_quote_volume >= 0)
    ),
    CONSTRAINT ohlcv_candles_nonnegative_trade_count CHECK (trade_count IS NULL OR trade_count >= 0),
    CONSTRAINT ohlcv_candles_unique_source_market_instrument_interval_open UNIQUE (source, market_type, instrument_id, interval, open_time)
);

CREATE INDEX IF NOT EXISTS ohlcv_candles_instrument_interval_time_idx
    ON market.ohlcv_candles (instrument_id, interval, open_time DESC);

CREATE INDEX IF NOT EXISTS ohlcv_candles_open_time_brin_idx
    ON market.ohlcv_candles USING brin (open_time);

CREATE TABLE IF NOT EXISTS market.tokenized_security_status (
    status_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source reference.source_name NOT NULL DEFAULT 'binance_tokenized_securities',
    instrument_id bigint NOT NULL REFERENCES reference.instruments (instrument_id) ON DELETE CASCADE,
    status text NOT NULL,
    last_price numeric(38,18),
    reference_price numeric(38,18),
    observed_at timestamptz NOT NULL,
    raw_payload_id bigint REFERENCES ingestion.raw_payloads (raw_payload_id) ON DELETE SET NULL,
    ingested_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT tokenized_security_status_unique UNIQUE (source, instrument_id, observed_at),
    CONSTRAINT tokenized_security_status_not_empty CHECK (length(trim(status)) > 0)
);

CREATE INDEX IF NOT EXISTS tokenized_security_status_latest_idx
    ON market.tokenized_security_status (instrument_id, observed_at DESC);

CREATE TABLE IF NOT EXISTS ingestion.watermarks (
    watermark_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source reference.source_name NOT NULL,
    market_type reference.market_type NOT NULL,
    instrument_id bigint REFERENCES reference.instruments (instrument_id) ON DELETE CASCADE,
    data_kind text NOT NULL,
    interval market.candle_interval,
    cursor_text text,
    last_open_time timestamptz,
    last_event_time timestamptz,
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT watermarks_data_kind_not_empty CHECK (length(trim(data_kind)) > 0),
    CONSTRAINT watermarks_unique_scope UNIQUE NULLS NOT DISTINCT (source, market_type, instrument_id, data_kind, interval)
);

DROP TRIGGER IF EXISTS set_watermarks_updated_at ON ingestion.watermarks;
CREATE TRIGGER set_watermarks_updated_at
BEFORE UPDATE ON ingestion.watermarks
FOR EACH ROW
EXECUTE FUNCTION reference.set_updated_at();

CREATE TABLE IF NOT EXISTS ingestion.api_request_logs (
    request_log_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source reference.source_name NOT NULL,
    market_type reference.market_type,
    endpoint text NOT NULL,
    http_method text NOT NULL DEFAULT 'GET',
    status_code integer,
    request_params jsonb NOT NULL DEFAULT '{}'::jsonb,
    response_headers jsonb NOT NULL DEFAULT '{}'::jsonb,
    started_at timestamptz NOT NULL,
    finished_at timestamptz,
    error_message text,
    CONSTRAINT api_request_logs_endpoint_not_empty CHECK (length(trim(endpoint)) > 0),
    CONSTRAINT api_request_logs_time_order CHECK (finished_at IS NULL OR finished_at >= started_at)
);

CREATE INDEX IF NOT EXISTS api_request_logs_source_started_at_idx
    ON ingestion.api_request_logs (source, started_at DESC);
