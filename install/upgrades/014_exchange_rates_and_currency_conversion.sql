-- AUTO-GENERATED FILE - DO NOT EDIT MANUALLY
-- pgAdmin-compatible expansion of schema/upgrades/014_exchange_rates_and_currency_conversion.sql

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


-- Expanded source: ../../scenarios/10_exchange_rates_and_currency_conversion/00_snapshot_validation.sql
CREATE OR REPLACE FUNCTION prevent_exchange_rate_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION
        'Exchange-rate observations are immutable; register a new observation instead.';
END;
$$;

DROP TRIGGER IF EXISTS trg_exchange_rates_immutable ON exchange_rates;
CREATE TRIGGER trg_exchange_rates_immutable
BEFORE UPDATE OR DELETE ON exchange_rates
FOR EACH ROW
EXECUTE FUNCTION prevent_exchange_rate_mutation();

CREATE OR REPLACE FUNCTION validate_reservation_currency_snapshot()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.currency_code IS NULL AND NEW.exchange_rate IS NULL THEN
        SELECT setting_value, 1::NUMERIC(20,10)
        INTO NEW.currency_code, NEW.exchange_rate
        FROM app_settings
        WHERE setting_key = 'base_currency_code';
    END IF;

    NEW.currency_code := validate_currency_exchange_rate(
        NEW.currency_code,
        NEW.exchange_rate
    );

    IF NEW.exchange_rate_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM exchange_rates AS er
        WHERE er.exchange_rate_id = NEW.exchange_rate_id
          AND er.source_currency_code = NEW.currency_code
          AND er.target_currency_code = get_setting('base_currency_code')
          AND er.exchange_rate = NEW.exchange_rate
    ) THEN
        RAISE EXCEPTION
            'Exchange-rate record % does not match reservation currency % and rate %.',
            NEW.exchange_rate_id, NEW.currency_code, NEW.exchange_rate;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_reservations_validate_currency_snapshot ON reservations;
CREATE TRIGGER trg_reservations_validate_currency_snapshot
BEFORE INSERT OR UPDATE OF currency_code, exchange_rate, exchange_rate_id ON reservations
FOR EACH ROW
EXECUTE FUNCTION validate_reservation_currency_snapshot();

CREATE OR REPLACE FUNCTION validate_payment_exchange_rate()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_currency_code VARCHAR(3);
BEGIN
    SELECT r.currency_code
    INTO v_currency_code
    FROM reservations AS r
    WHERE r.reservation_id = NEW.reservation_id;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    IF NEW.exchange_rate IS NULL
       AND v_currency_code = get_setting('base_currency_code') THEN
        NEW.exchange_rate := 1::NUMERIC(20,10);
    END IF;

    PERFORM validate_currency_exchange_rate(v_currency_code, NEW.exchange_rate);

    IF NEW.exchange_rate_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM exchange_rates AS er
        WHERE er.exchange_rate_id = NEW.exchange_rate_id
          AND er.source_currency_code = v_currency_code
          AND er.target_currency_code = get_setting('base_currency_code')
          AND er.exchange_rate = NEW.exchange_rate
    ) THEN
        RAISE EXCEPTION
            'Exchange-rate record % does not match payment currency % and rate %.',
            NEW.exchange_rate_id, v_currency_code, NEW.exchange_rate;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_payments_validate_exchange_rate ON payments;
CREATE TRIGGER trg_payments_validate_exchange_rate
BEFORE INSERT OR UPDATE OF reservation_id, exchange_rate, exchange_rate_id ON payments
FOR EACH ROW
EXECUTE FUNCTION validate_payment_exchange_rate();


-- Expanded source: ../../scenarios/10_exchange_rates_and_currency_conversion/01_exchange_rate_operations.sql
CREATE OR REPLACE FUNCTION register_exchange_rate(
    p_source_currency_code  VARCHAR,
    p_target_currency_code  VARCHAR,
    p_market               VARCHAR,
    p_exchange_rate        NUMERIC,
    p_source_type          VARCHAR,
    p_provider_name        VARCHAR,
    p_provider_published_at TIMESTAMPTZ,
    p_recorded_at          TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_source_currency_code VARCHAR(3) := UPPER(BTRIM(p_source_currency_code));
    v_target_currency_code VARCHAR(3) := UPPER(BTRIM(p_target_currency_code));
    v_market               VARCHAR(30) := UPPER(BTRIM(p_market));
    v_source_type          VARCHAR(20) := UPPER(BTRIM(p_source_type));
    v_provider_name        VARCHAR(100) := BTRIM(p_provider_name);
    v_exchange_rate_id     BIGINT;
BEGIN
    IF v_source_currency_code IS NULL
       OR v_source_currency_code !~ '^[A-Z]{3}$'
       OR v_target_currency_code IS NULL
       OR v_target_currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Currency codes must be three-letter ISO 4217 codes.';
    END IF;

    IF v_market IS NULL OR v_market !~ '^[A-Z0-9][A-Z0-9_-]{0,29}$' THEN
        RAISE EXCEPTION 'Exchange-rate market is invalid.';
    END IF;

    IF p_exchange_rate IS NULL OR p_exchange_rate <= 0 THEN
        RAISE EXCEPTION 'Exchange rate must be greater than zero.';
    END IF;

    IF v_source_type IS NULL OR v_source_type NOT IN ('EXTERNAL', 'MANUAL') THEN
        RAISE EXCEPTION 'Exchange-rate source type must be EXTERNAL or MANUAL.';
    END IF;

    IF NULLIF(v_provider_name, '') IS NULL THEN
        RAISE EXCEPTION 'Exchange-rate provider name cannot be blank.';
    END IF;

    IF p_provider_published_at IS NULL THEN
        RAISE EXCEPTION 'Provider publication timestamp is required.';
    END IF;

    IF p_recorded_at IS NULL THEN
        RAISE EXCEPTION 'Exchange-rate recorded timestamp is required.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM exchange_rate_markets AS erm
        WHERE erm.source_currency_code = v_source_currency_code
          AND erm.target_currency_code = v_target_currency_code
          AND erm.market = v_market
          AND erm.is_active
    ) THEN
        RAISE EXCEPTION 'Unsupported or inactive exchange-rate market % for %/%.',
            v_market, v_source_currency_code, v_target_currency_code;
    END IF;

    INSERT INTO exchange_rates (
        source_currency_code,
        target_currency_code,
        market,
        exchange_rate,
        source_type,
        provider_name,
        provider_published_at,
        recorded_at
    )
    VALUES (
        v_source_currency_code,
        v_target_currency_code,
        v_market,
        p_exchange_rate::NUMERIC(20,10),
        v_source_type,
        v_provider_name,
        p_provider_published_at,
        p_recorded_at
    )
    ON CONFLICT ON CONSTRAINT uq_exchange_rates_observation DO NOTHING
    RETURNING exchange_rate_id INTO v_exchange_rate_id;

    IF v_exchange_rate_id IS NULL THEN
        SELECT er.exchange_rate_id
        INTO STRICT v_exchange_rate_id
        FROM exchange_rates AS er
        WHERE er.source_currency_code = v_source_currency_code
          AND er.target_currency_code = v_target_currency_code
          AND er.market = v_market
          AND er.exchange_rate = p_exchange_rate::NUMERIC(20,10)
          AND er.source_type = v_source_type
          AND er.provider_name = v_provider_name
          AND er.provider_published_at = p_provider_published_at;
    END IF;

    RETURN v_exchange_rate_id;
END;
$$;

CREATE OR REPLACE FUNCTION get_latest_exchange_rate(
    p_source_currency_code VARCHAR,
    p_target_currency_code VARCHAR,
    p_market               VARCHAR,
    p_provider_name        VARCHAR DEFAULT NULL
)
RETURNS TABLE (
    exchange_rate_id      BIGINT,
    source_currency_code  VARCHAR(3),
    target_currency_code  VARCHAR(3),
    market                VARCHAR(30),
    exchange_rate         NUMERIC(20,10),
    source_type           VARCHAR(20),
    provider_name         VARCHAR(100),
    provider_published_at TIMESTAMPTZ,
    recorded_at           TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_source_currency_code VARCHAR(3) := UPPER(BTRIM(p_source_currency_code));
    v_target_currency_code VARCHAR(3) := UPPER(BTRIM(p_target_currency_code));
    v_market               VARCHAR(30) := UPPER(BTRIM(p_market));
    v_provider_name        VARCHAR(100) := NULLIF(BTRIM(p_provider_name), '');
BEGIN
    IF v_source_currency_code IS NULL
       OR v_source_currency_code !~ '^[A-Z]{3}$'
       OR v_target_currency_code IS NULL
       OR v_target_currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Currency codes must be three-letter ISO 4217 codes.';
    END IF;

    IF v_source_currency_code = v_target_currency_code THEN
        IF v_market IS NOT NULL AND v_market <> 'BASE' THEN
            RAISE EXCEPTION 'Market % is not applicable to base-currency conversion.', v_market;
        END IF;

        RETURN QUERY SELECT
            NULL::BIGINT,
            v_source_currency_code,
            v_target_currency_code,
            'BASE'::VARCHAR(30),
            1::NUMERIC(20,10),
            'SYSTEM'::VARCHAR(20),
            'PDL'::VARCHAR(100),
            NULL::TIMESTAMPTZ,
            NULL::TIMESTAMPTZ;
        RETURN;
    END IF;

    IF v_market IS NULL OR NOT EXISTS (
        SELECT 1
        FROM exchange_rate_markets AS erm
        WHERE erm.source_currency_code = v_source_currency_code
          AND erm.target_currency_code = v_target_currency_code
          AND erm.market = v_market
          AND erm.is_active
    ) THEN
        RAISE EXCEPTION 'Unsupported or inactive exchange-rate market % for %/%.',
            COALESCE(v_market, '<null>'), v_source_currency_code, v_target_currency_code;
    END IF;

    RETURN QUERY
    SELECT
        er.exchange_rate_id,
        er.source_currency_code,
        er.target_currency_code,
        er.market,
        er.exchange_rate,
        er.source_type,
        er.provider_name,
        er.provider_published_at,
        er.recorded_at
    FROM exchange_rates AS er
    WHERE er.source_currency_code = v_source_currency_code
      AND er.target_currency_code = v_target_currency_code
      AND er.market = v_market
      AND (v_provider_name IS NULL OR er.provider_name = v_provider_name)
    ORDER BY
        er.provider_published_at DESC,
        er.recorded_at DESC,
        er.exchange_rate_id DESC
    LIMIT 1;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No exchange rate is available for %/% market % provider %.',
            v_source_currency_code, v_target_currency_code, v_market,
            COALESCE(v_provider_name, '<any>');
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION get_exchange_rate_history(
    p_source_currency_code VARCHAR,
    p_target_currency_code VARCHAR,
    p_market               VARCHAR,
    p_provider_name        VARCHAR DEFAULT NULL
)
RETURNS SETOF exchange_rates
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_source_currency_code VARCHAR(3) := UPPER(BTRIM(p_source_currency_code));
    v_target_currency_code VARCHAR(3) := UPPER(BTRIM(p_target_currency_code));
    v_market               VARCHAR(30) := UPPER(BTRIM(p_market));
    v_provider_name        VARCHAR(100) := NULLIF(BTRIM(p_provider_name), '');
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM exchange_rate_markets AS erm
        WHERE erm.source_currency_code = v_source_currency_code
          AND erm.target_currency_code = v_target_currency_code
          AND erm.market = v_market
    ) THEN
        RAISE EXCEPTION 'Unsupported exchange-rate market % for %/%.',
            COALESCE(v_market, '<null>'), v_source_currency_code, v_target_currency_code;
    END IF;

    RETURN QUERY
    SELECT er.*
    FROM exchange_rates AS er
    WHERE er.source_currency_code = v_source_currency_code
      AND er.target_currency_code = v_target_currency_code
      AND er.market = v_market
      AND (v_provider_name IS NULL OR er.provider_name = v_provider_name)
    ORDER BY er.provider_published_at DESC, er.recorded_at DESC,
             er.exchange_rate_id DESC;
END;
$$;

CREATE OR REPLACE FUNCTION resolve_exchange_rate(
    p_currency_code VARCHAR,
    p_market        VARCHAR DEFAULT NULL
)
RETURNS TABLE (
    exchange_rate_id      BIGINT,
    source_currency_code  VARCHAR(3),
    target_currency_code  VARCHAR(3),
    market                VARCHAR(30),
    exchange_rate         NUMERIC(20,10),
    source_type           VARCHAR(20),
    provider_name         VARCHAR(100),
    provider_published_at TIMESTAMPTZ,
    recorded_at           TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_currency_code      VARCHAR(3) := UPPER(BTRIM(p_currency_code));
    v_base_currency_code VARCHAR(3) := get_setting('base_currency_code');
    v_market             VARCHAR(30) := UPPER(BTRIM(p_market));
BEGIN
    IF v_currency_code = v_base_currency_code THEN
        RETURN QUERY
        SELECT * FROM get_latest_exchange_rate(
            v_base_currency_code, v_base_currency_code, v_market
        );
        RETURN;
    END IF;

    IF v_market IS NULL THEN
        IF v_currency_code = 'USD' THEN
            v_market := UPPER(BTRIM(get_setting('usd_exchange_rate_market')));
        ELSE
            RAISE EXCEPTION 'An exchange-rate market is required for currency %.',
                v_currency_code;
        END IF;
    END IF;

    RETURN QUERY
    SELECT * FROM get_latest_exchange_rate(
        v_currency_code, v_base_currency_code, v_market
    );
END;
$$;


-- Expanded source: ../../scenarios/10_exchange_rates_and_currency_conversion/02_currency_conversion.sql
CREATE OR REPLACE FUNCTION convert_base_amount(
    p_base_amount          NUMERIC,
    p_target_currency_code VARCHAR,
    p_exchange_rate        NUMERIC
)
RETURNS NUMERIC
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_target_currency_code VARCHAR(3);
BEGIN
    IF p_base_amount IS NULL THEN
        RAISE EXCEPTION 'Base-currency amount is required.';
    END IF;

    v_target_currency_code := validate_currency_exchange_rate(
        p_target_currency_code, p_exchange_rate
    );

    RETURN (p_base_amount / p_exchange_rate)::NUMERIC(16,6);
END;
$$;

CREATE OR REPLACE FUNCTION convert_base_amount_using_latest_rate(
    p_base_amount          NUMERIC,
    p_target_currency_code VARCHAR,
    p_market               VARCHAR DEFAULT NULL
)
RETURNS TABLE (
    converted_amount       NUMERIC(16,6),
    target_currency_code   VARCHAR(3),
    exchange_rate_id       BIGINT,
    exchange_rate          NUMERIC(20,10),
    market                 VARCHAR(30),
    provider_name          VARCHAR(100),
    provider_published_at  TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_rate RECORD;
BEGIN
    SELECT * INTO v_rate
    FROM resolve_exchange_rate(p_target_currency_code, p_market);

    RETURN QUERY SELECT
        convert_base_amount(
            p_base_amount, v_rate.source_currency_code, v_rate.exchange_rate
        )::NUMERIC(16,6),
        v_rate.source_currency_code::VARCHAR(3),
        v_rate.exchange_rate_id::BIGINT,
        v_rate.exchange_rate::NUMERIC(20,10),
        v_rate.market::VARCHAR(30),
        v_rate.provider_name::VARCHAR(100),
        v_rate.provider_published_at::TIMESTAMPTZ;
END;
$$;


-- Expanded source: ../../scenarios/10_exchange_rates_and_currency_conversion/03_reservation_totals_and_services.sql
CREATE OR REPLACE FUNCTION calculate_reservation_total(
    p_reservation_id BIGINT
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_property_id       BIGINT;
    v_check_in_date     DATE;
    v_check_out_date    DATE;
    v_currency_code     VARCHAR(3);
    v_exchange_rate     NUMERIC(20,10);
    v_accommodation     NUMERIC(16,6);
    v_services_subtotal NUMERIC(16,6);
BEGIN
    SELECT
        r.property_id,
        r.check_in_date,
        r.check_out_date,
        r.currency_code,
        r.exchange_rate
    INTO
        v_property_id,
        v_check_in_date,
        v_check_out_date,
        v_currency_code,
        v_exchange_rate
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    v_accommodation := convert_base_amount(
        calculate_booking_total(
            v_property_id,
            v_check_in_date,
            v_check_out_date
        ),
        v_currency_code,
        v_exchange_rate
    )::NUMERIC(16,6);

    SELECT COALESCE(SUM(rs.quantity * rs.unit_price), 0)::NUMERIC(16,6)
    INTO v_services_subtotal
    FROM reservation_services AS rs
    WHERE rs.reservation_id = p_reservation_id;

    RETURN (v_accommodation + v_services_subtotal)::NUMERIC(16,6);
END;
$$;

CREATE OR REPLACE FUNCTION replace_reservation_services(
    p_reservation_id BIGINT,
    p_services       JSONB
)
RETURNS TABLE (
    reservation_id    BIGINT,
    reservation_total NUMERIC,
    amount_paid        NUMERIC,
    balance_due        NUMERIC
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status            VARCHAR(20);
    v_check_out_date    DATE;
    v_currency_code     VARCHAR(3);
    v_exchange_rate     NUMERIC(20,10);
    v_service           JSONB;
    v_service_id_value  NUMERIC;
    v_service_id        BIGINT;
    v_quantity_value    NUMERIC;
    v_quantity          INTEGER;
    v_base_unit_price   NUMERIC(14,6);
    v_unit_price        NUMERIC(14,6);
    v_is_active         BOOLEAN;
    v_seen_service_ids  BIGINT[] := ARRAY[]::BIGINT[];
    v_reservation_total NUMERIC(16,6);
    v_amount_paid       NUMERIC(16,6);
    v_balance_due       NUMERIC(16,6);
BEGIN
    SELECT
        r.status,
        r.check_out_date,
        r.currency_code,
        r.exchange_rate
    INTO
        v_status,
        v_check_out_date,
        v_currency_code,
        v_exchange_rate
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    IF v_status = 'CANCELLED' THEN
        RAISE EXCEPTION 'Cancelled reservation % cannot be changed.', p_reservation_id;
    END IF;

    IF v_check_out_date < CURRENT_DATE THEN
        RAISE EXCEPTION 'Services cannot be changed after checkout.';
    END IF;

    IF p_services IS NOT NULL THEN
        IF jsonb_typeof(p_services) <> 'array' THEN
            RAISE EXCEPTION 'Expected a JSON array.';
        END IF;

        FOR v_service IN
            SELECT item.service_data
            FROM jsonb_array_elements(p_services) AS item(service_data)
        LOOP
            IF jsonb_typeof(v_service) <> 'object'
               OR NOT (v_service ? 'service_id')
               OR NOT (v_service ? 'quantity')
               OR jsonb_typeof(v_service -> 'service_id') <> 'number'
               OR jsonb_typeof(v_service -> 'quantity') <> 'number' THEN
                RAISE EXCEPTION
                    'Each service must be an object with numeric service_id and quantity.';
            END IF;

            v_service_id_value := (v_service ->> 'service_id')::NUMERIC;
            v_quantity_value := (v_service ->> 'quantity')::NUMERIC;

            IF v_service_id_value <= 0
               OR v_service_id_value <> TRUNC(v_service_id_value)
               OR v_service_id_value > 9223372036854775807 THEN
                RAISE EXCEPTION 'Service identifier must be a positive integer.';
            END IF;

            IF v_quantity_value <= 0
               OR v_quantity_value <> TRUNC(v_quantity_value)
               OR v_quantity_value > 2147483647 THEN
                RAISE EXCEPTION 'Service quantity must be a positive integer.';
            END IF;

            v_service_id := v_service_id_value::BIGINT;
            v_quantity := v_quantity_value::INTEGER;

            IF v_service_id = ANY(v_seen_service_ids) THEN
                RAISE EXCEPTION 'The service list contains repeated services.';
            END IF;
            v_seen_service_ids := array_append(v_seen_service_ids, v_service_id);

            SELECT s.price, s.is_active
            INTO v_base_unit_price, v_is_active
            FROM services AS s
            WHERE s.service_id = v_service_id
            FOR SHARE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Service % not found.', v_service_id;
            END IF;

            IF NOT v_is_active THEN
                RAISE EXCEPTION 'Service % is inactive.', v_service_id;
            END IF;
        END LOOP;

        DELETE FROM reservation_services AS rs
        WHERE rs.reservation_id = p_reservation_id;

        FOR v_service IN
            SELECT item.service_data
            FROM jsonb_array_elements(p_services) AS item(service_data)
        LOOP
            v_service_id := (v_service ->> 'service_id')::BIGINT;
            v_quantity := (v_service ->> 'quantity')::INTEGER;

            SELECT s.price::NUMERIC(14,6)
            INTO STRICT v_base_unit_price
            FROM services AS s
            WHERE s.service_id = v_service_id;

            v_unit_price := convert_base_amount(
                v_base_unit_price,
                v_currency_code,
                v_exchange_rate
            )::NUMERIC(14,6);

            INSERT INTO reservation_services (
                reservation_id,
                service_id,
                quantity,
                unit_price
            )
            VALUES (
                p_reservation_id,
                v_service_id,
                v_quantity,
                v_unit_price
            );
        END LOOP;

        v_reservation_total := calculate_reservation_total(
            p_reservation_id
        )::NUMERIC(16,6);

        UPDATE reservations AS r
        SET total_amount = v_reservation_total
        WHERE r.reservation_id = p_reservation_id;
    ELSE
        SELECT r.total_amount::NUMERIC(16,6)
        INTO v_reservation_total
        FROM reservations AS r
        WHERE r.reservation_id = p_reservation_id;
    END IF;

    v_amount_paid := calculate_reservation_amount_paid(
        p_reservation_id
    )::NUMERIC(16,6);
    v_balance_due := (v_reservation_total - v_amount_paid)::NUMERIC(16,6);

    RETURN QUERY
    SELECT
        p_reservation_id,
        v_reservation_total::NUMERIC(16,6),
        v_amount_paid::NUMERIC(16,6),
        v_balance_due::NUMERIC(16,6);
END;
$$;


-- Expanded source: ../../scenarios/10_exchange_rates_and_currency_conversion/04_initialize_reservation.sql
CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_guests_count       INTEGER,
    p_created_by_user_id BIGINT,
    p_services           JSONB,
    p_currency_code      VARCHAR(3),
    p_exchange_rate      NUMERIC,
    p_exchange_rate_id   BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_base_total      NUMERIC(16,6);
    v_total_amount    NUMERIC(16,6);
    v_reservation_id  BIGINT;
    v_is_available    BOOLEAN;
    v_currency_code   VARCHAR(3);
BEGIN
    v_currency_code := validate_currency_exchange_rate(
        p_currency_code,
        p_exchange_rate
    );

    PERFORM validate_booking_dates(p_check_in, p_check_out);

    v_is_available := is_property_available(
        p_property_id,
        p_check_in,
        p_check_out,
        p_guests_count
    );

    IF NOT v_is_available THEN
        RAISE EXCEPTION 'Property is not available for the selected dates or guest count.';
    END IF;

    PERFORM can_guest_book(p_guest_id);

    v_base_total := calculate_booking_total(
        p_property_id,
        p_check_in,
        p_check_out
    )::NUMERIC(16,6);

    v_total_amount := convert_base_amount(
        v_base_total,
        v_currency_code,
        p_exchange_rate
    )::NUMERIC(16,6);

    INSERT INTO reservations (
        guest_id,
        property_id,
        guests_count,
        check_in_date,
        check_out_date,
        total_amount,
        status,
        created_by_user_id,
        currency_code,
        exchange_rate,
        exchange_rate_id
    )
    VALUES (
        p_guest_id,
        p_property_id,
        p_guests_count,
        p_check_in,
        p_check_out,
        v_total_amount,
        'PENDING',
        p_created_by_user_id,
        v_currency_code,
        p_exchange_rate::NUMERIC(20,10),
        p_exchange_rate_id
    )
    RETURNING reservation_id INTO v_reservation_id;

    IF p_services IS NOT NULL THEN
        PERFORM replace_reservation_services(v_reservation_id, p_services);
    END IF;

    RETURN v_reservation_id;
END;
$$;

-- Backward-compatible explicit-rate path. The caller owns rate provenance, so
-- no exchange_rates row is linked, but the amount is now converted correctly.
CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_guests_count       INTEGER,
    p_created_by_user_id BIGINT,
    p_services           JSONB,
    p_currency_code      VARCHAR(3),
    p_exchange_rate      NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, p_services,
        p_currency_code, p_exchange_rate, NULL::BIGINT
    );
END;
$$;

-- Authoritative database-resolved path with an explicit market.
CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_guests_count       INTEGER,
    p_created_by_user_id BIGINT,
    p_services           JSONB,
    p_currency_code      VARCHAR(3),
    p_market             VARCHAR(30)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_rate RECORD;
BEGIN
    SELECT * INTO v_rate
    FROM resolve_exchange_rate(p_currency_code, p_market);

    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, p_services,
        v_rate.source_currency_code, v_rate.exchange_rate,
        v_rate.exchange_rate_id
    );
END;
$$;

-- Uses usd_exchange_rate_market for USD and rate 1 for the base currency.
CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_guests_count       INTEGER,
    p_created_by_user_id BIGINT,
    p_services           JSONB,
    p_currency_code      VARCHAR(3)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, p_services,
        p_currency_code, NULL::VARCHAR(30)
    );
END;
$$;


-- Expanded source: ../../scenarios/10_exchange_rates_and_currency_conversion/05_process_reservation_payment.sql
CREATE OR REPLACE FUNCTION process_reservation_payment(
    p_reservation_id  BIGINT,
    p_payment_amount  NUMERIC,
    p_payment_method  VARCHAR(30),
    p_exchange_rate   NUMERIC,
    p_exchange_rate_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_status          VARCHAR(20);
    v_currency_code   VARCHAR(3);
    v_balance_due     NUMERIC(16,6);
    v_new_balance     NUMERIC(16,6);
    v_payment_amount  NUMERIC(16,6);
    v_payment_id      BIGINT;
    c_tolerance       CONSTANT NUMERIC := 0.01;
BEGIN
    SELECT r.status, r.currency_code
    INTO v_status, v_currency_code
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    IF v_status = 'CANCELLED' THEN
        RAISE EXCEPTION 'Cancelled reservation % cannot receive payments.', p_reservation_id;
    END IF;

    IF p_payment_amount IS NULL OR p_payment_amount <= 0 THEN
        RAISE EXCEPTION 'Payment amount must be greater than zero.';
    END IF;

    IF NULLIF(BTRIM(p_payment_method), '') IS NULL THEN
        RAISE EXCEPTION 'Payment method cannot be blank.';
    END IF;

    PERFORM validate_currency_exchange_rate(v_currency_code, p_exchange_rate);

    v_payment_amount := p_payment_amount::NUMERIC(16,6);
    v_balance_due := calculate_reservation_balance(
        p_reservation_id
    )::NUMERIC(16,6);

    IF v_balance_due <= 0 THEN
        RAISE EXCEPTION 'Reservation % has no positive balance due.', p_reservation_id;
    END IF;

    IF v_payment_amount - v_balance_due >= c_tolerance THEN
        RAISE EXCEPTION 'Payment amount exceeds the outstanding balance.';
    END IF;

    INSERT INTO payments (
        reservation_id,
        payment_amount,
        exchange_rate,
        exchange_rate_id,
        payment_method,
        status,
        payment_date
    )
    VALUES (
        p_reservation_id,
        v_payment_amount,
        p_exchange_rate::NUMERIC(20,10),
        p_exchange_rate_id,
        BTRIM(p_payment_method),
        'PAID',
        CURRENT_TIMESTAMP
    )
    RETURNING payment_id INTO v_payment_id;

    v_new_balance := (v_balance_due - v_payment_amount)::NUMERIC(16,6);

    IF ABS(v_new_balance) < c_tolerance AND v_status = 'PENDING' THEN
        PERFORM confirm_reservation(p_reservation_id);
    END IF;

    RETURN v_payment_id;
END;
$$;

-- Backward-compatible explicit-rate path.
CREATE OR REPLACE FUNCTION process_reservation_payment(
    p_reservation_id BIGINT,
    p_payment_amount NUMERIC,
    p_payment_method VARCHAR(30),
    p_exchange_rate  NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN process_reservation_payment(
        p_reservation_id, p_payment_amount, p_payment_method,
        p_exchange_rate, NULL::BIGINT
    );
END;
$$;

-- Authoritative path: resolve a fresh payment-time snapshot by market.
CREATE OR REPLACE FUNCTION process_reservation_payment(
    p_reservation_id BIGINT,
    p_payment_amount NUMERIC,
    p_payment_method VARCHAR(30),
    p_market         VARCHAR(30)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_currency_code VARCHAR(3);
    v_rate          RECORD;
BEGIN
    SELECT r.currency_code
    INTO v_currency_code
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    SELECT * INTO v_rate
    FROM resolve_exchange_rate(v_currency_code, p_market);

    RETURN process_reservation_payment(
        p_reservation_id, p_payment_amount, p_payment_method,
        v_rate.exchange_rate, v_rate.exchange_rate_id
    );
END;
$$;

CREATE OR REPLACE FUNCTION process_reservation_payment(
    p_reservation_id BIGINT,
    p_payment_amount NUMERIC,
    p_payment_method VARCHAR(30)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_currency_code VARCHAR(3);
BEGIN
    SELECT currency_code INTO v_currency_code
    FROM reservations
    WHERE reservation_id = p_reservation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    IF v_currency_code <> get_setting('base_currency_code') THEN
        RAISE EXCEPTION 'An exchange-rate market is required for a foreign-currency payment.';
    END IF;

    RETURN process_reservation_payment(
        p_reservation_id, p_payment_amount, p_payment_method,
        1::NUMERIC, NULL::BIGINT
    );
END;
$$;


-- Expanded source: ../../scenarios/10_exchange_rates_and_currency_conversion/06_create_reservation.sql
-- Database-resolved paid creation. Reservation and payment observations are
-- resolved independently even when both select the same latest record.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id            BIGINT,
    p_property_id         BIGINT,
    p_check_in            DATE,
    p_check_out           DATE,
    p_guests_count        INTEGER,
    p_payment_amount      NUMERIC,
    p_payment_method      VARCHAR(30),
    p_created_by_user_id  BIGINT,
    p_services            JSONB,
    p_currency_code       VARCHAR(3),
    p_reservation_market  VARCHAR(30),
    p_payment_market      VARCHAR(30)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_reservation_id BIGINT;
BEGIN
    v_reservation_id := initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, p_services,
        p_currency_code, p_reservation_market
    );

    IF p_payment_amount IS NULL AND p_payment_method IS NULL THEN
        IF p_payment_market IS NOT NULL THEN
            RAISE EXCEPTION
                'Payment market cannot be supplied without a payment amount and method.';
        END IF;

        RETURN v_reservation_id;
    END IF;

    IF p_payment_amount IS NULL OR p_payment_method IS NULL THEN
        RAISE EXCEPTION
            'Payment amount and payment method must be supplied together.';
    END IF;

    PERFORM process_reservation_payment(
        v_reservation_id,
        p_payment_amount,
        p_payment_method,
        p_payment_market
    );

    RETURN v_reservation_id;
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id            BIGINT,
    p_property_id         BIGINT,
    p_check_in            DATE,
    p_check_out           DATE,
    p_guests_count        INTEGER,
    p_payment_amount      NUMERIC,
    p_payment_method      VARCHAR(30),
    p_created_by_user_id  BIGINT,
    p_currency_code       VARCHAR(3),
    p_reservation_market  VARCHAR(30),
    p_payment_market      VARCHAR(30)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_payment_amount, p_payment_method,
        p_created_by_user_id, NULL::JSONB, p_currency_code,
        p_reservation_market, p_payment_market
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_guests_count       INTEGER,
    p_created_by_user_id BIGINT,
    p_services           JSONB,
    p_currency_code      VARCHAR(3),
    p_market             VARCHAR(30)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, p_services,
        p_currency_code, p_market
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_guests_count       INTEGER,
    p_created_by_user_id BIGINT,
    p_currency_code      VARCHAR(3),
    p_market             VARCHAR(30)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, NULL::JSONB,
        p_currency_code, p_market
    );
END;
$$;

-- Default-market convenience forms. For USD they use
-- app_settings.usd_exchange_rate_market.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_guests_count       INTEGER,
    p_created_by_user_id BIGINT,
    p_services           JSONB,
    p_currency_code      VARCHAR(3)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, p_services,
        p_currency_code, NULL::VARCHAR(30)
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_guests_count       INTEGER,
    p_created_by_user_id BIGINT,
    p_currency_code      VARCHAR(3)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, NULL::JSONB,
        p_currency_code
    );
END;
$$;


COMMIT;
