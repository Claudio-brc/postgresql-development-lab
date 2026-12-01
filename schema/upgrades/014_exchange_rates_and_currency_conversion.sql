-- Apply after 013_property_capacity.sql with psql. The migration is
-- non-destructive: legacy monetary values are not reinterpreted or rewritten.

BEGIN;

CREATE TABLE IF NOT EXISTS exchange_rate_markets (
    source_currency_code VARCHAR(3) NOT NULL,
    target_currency_code VARCHAR(3) NOT NULL,
    market               VARCHAR(30) NOT NULL,
    is_active            BOOLEAN NOT NULL DEFAULT TRUE,
    description          VARCHAR(255),
    CONSTRAINT pk_exchange_rate_markets
        PRIMARY KEY (source_currency_code, target_currency_code, market),
    CONSTRAINT chk_exchange_rate_markets_source_currency
        CHECK (source_currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT chk_exchange_rate_markets_target_currency
        CHECK (target_currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT chk_exchange_rate_markets_distinct_currencies
        CHECK (source_currency_code <> target_currency_code),
    CONSTRAINT chk_exchange_rate_markets_market
        CHECK (market ~ '^[A-Z0-9][A-Z0-9_-]{0,29}$')
);

CREATE TABLE IF NOT EXISTS exchange_rates (
    exchange_rate_id      BIGSERIAL PRIMARY KEY,
    source_currency_code  VARCHAR(3) NOT NULL,
    target_currency_code  VARCHAR(3) NOT NULL,
    market                VARCHAR(30) NOT NULL,
    exchange_rate         NUMERIC(20,10) NOT NULL,
    source_type           VARCHAR(20) NOT NULL,
    provider_name         VARCHAR(100) NOT NULL,
    provider_published_at TIMESTAMPTZ NOT NULL,
    recorded_at           TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT fk_exchange_rates_market
        FOREIGN KEY (source_currency_code, target_currency_code, market)
        REFERENCES exchange_rate_markets (
            source_currency_code, target_currency_code, market
        ),
    CONSTRAINT chk_exchange_rates_source_currency
        CHECK (source_currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT chk_exchange_rates_target_currency
        CHECK (target_currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT chk_exchange_rates_value CHECK (exchange_rate > 0),
    CONSTRAINT chk_exchange_rates_source_type
        CHECK (source_type IN ('EXTERNAL', 'MANUAL')),
    CONSTRAINT chk_exchange_rates_provider_name
        CHECK (BTRIM(provider_name) <> ''),
    CONSTRAINT uq_exchange_rates_observation
        UNIQUE (
            source_currency_code, target_currency_code, market,
            source_type, provider_name, provider_published_at, exchange_rate
        )
);

CREATE INDEX IF NOT EXISTS idx_exchange_rates_latest
    ON exchange_rates (
        source_currency_code,
        target_currency_code,
        market,
        provider_published_at DESC,
        recorded_at DESC,
        exchange_rate_id DESC
    );

ALTER TABLE reservations
    ADD COLUMN IF NOT EXISTS exchange_rate_id BIGINT;

ALTER TABLE payments
    ADD COLUMN IF NOT EXISTS exchange_rate_id BIGINT;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'reservations'::REGCLASS
          AND conname = 'fk_reservations_exchange_rate'
    ) THEN
        ALTER TABLE reservations
            ADD CONSTRAINT fk_reservations_exchange_rate
            FOREIGN KEY (exchange_rate_id)
            REFERENCES exchange_rates(exchange_rate_id);
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'payments'::REGCLASS
          AND conname = 'fk_payments_exchange_rate'
    ) THEN
        ALTER TABLE payments
            ADD CONSTRAINT fk_payments_exchange_rate
            FOREIGN KEY (exchange_rate_id)
            REFERENCES exchange_rates(exchange_rate_id);
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'app_settings'::REGCLASS
          AND conname = 'chk_app_settings_usd_exchange_rate_market'
    ) THEN
        ALTER TABLE app_settings
            ADD CONSTRAINT chk_app_settings_usd_exchange_rate_market
            CHECK (
                setting_key <> 'usd_exchange_rate_market'
                OR setting_value ~ '^[A-Z0-9][A-Z0-9_-]{0,29}$'
            );
    END IF;
END;
$$;

INSERT INTO app_settings (setting_key, setting_value, description)
VALUES ('usd_exchange_rate_market', 'BLUE', 'Default USD exchange-rate market')
ON CONFLICT (setting_key) DO NOTHING;

INSERT INTO exchange_rate_markets (
    source_currency_code, target_currency_code, market, description
)
VALUES
    ('USD', 'ARS', 'BLUE', 'Argentine informal USD selling market'),
    ('USD', 'ARS', 'MEP', 'Argentine securities-based USD selling market')
ON CONFLICT (source_currency_code, target_currency_code, market) DO NOTHING;

\ir ../../scenarios/10_exchange_rates_and_currency_conversion/00_snapshot_validation.sql
\ir ../../scenarios/10_exchange_rates_and_currency_conversion/01_exchange_rate_operations.sql
\ir ../../scenarios/10_exchange_rates_and_currency_conversion/02_currency_conversion.sql
\ir ../../scenarios/10_exchange_rates_and_currency_conversion/03_reservation_totals_and_services.sql
\ir ../../scenarios/10_exchange_rates_and_currency_conversion/04_initialize_reservation.sql
\ir ../../scenarios/10_exchange_rates_and_currency_conversion/05_process_reservation_payment.sql
\ir ../../scenarios/10_exchange_rates_and_currency_conversion/06_create_reservation.sql

COMMIT;

