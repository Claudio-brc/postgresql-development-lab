-- Run only in a disposable database. This builds a minimal pre-014 namespace,
-- applies the real upgrade twice, and verifies non-destructive behavior.

CREATE SCHEMA exchange_rates_upgrade_test;
SET search_path = exchange_rates_upgrade_test, public;

CREATE TABLE app_settings (
    setting_key VARCHAR(100) PRIMARY KEY,
    setting_value VARCHAR(255) NOT NULL,
    description VARCHAR(255)
);

INSERT INTO app_settings (setting_key, setting_value)
VALUES ('base_currency_code', 'ARS');

CREATE TABLE reservations (
    reservation_id BIGSERIAL PRIMARY KEY,
    guest_id BIGINT NOT NULL,
    property_id BIGINT NOT NULL,
    guests_count INTEGER NOT NULL DEFAULT 1,
    created_by_user_id BIGINT NOT NULL,
    check_in_date DATE NOT NULL,
    check_out_date DATE NOT NULL,
    status VARCHAR(20) NOT NULL,
    total_amount NUMERIC(16,6) NOT NULL,
    currency_code VARCHAR(3) NOT NULL,
    exchange_rate NUMERIC(20,10) NOT NULL
);

CREATE TABLE payments (
    payment_id BIGSERIAL PRIMARY KEY,
    reservation_id BIGINT NOT NULL REFERENCES reservations(reservation_id),
    payment_amount NUMERIC(16,6) NOT NULL,
    exchange_rate NUMERIC(20,10) NOT NULL,
    payment_method VARCHAR(30) NOT NULL,
    status VARCHAR(20) NOT NULL,
    payment_date TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE services (
    service_id BIGSERIAL PRIMARY KEY,
    price NUMERIC(14,6) NOT NULL,
    is_active BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE reservation_services (
    reservation_id BIGINT NOT NULL,
    service_id BIGINT NOT NULL,
    quantity INTEGER NOT NULL,
    unit_price NUMERIC(14,6) NOT NULL,
    PRIMARY KEY (reservation_id, service_id)
);

CREATE FUNCTION get_setting(VARCHAR)
RETURNS VARCHAR
LANGUAGE SQL
STABLE
AS $$
    SELECT setting_value
    FROM app_settings
    WHERE setting_key = $1
$$;

CREATE FUNCTION validate_currency_exchange_rate(VARCHAR, NUMERIC)
RETURNS VARCHAR
LANGUAGE plpgsql
AS $$
BEGIN
    IF $1 = 'ARS' AND $2 <> 1 THEN
        RAISE EXCEPTION 'invalid base rate';
    END IF;
    IF $2 IS NULL OR $2 <= 0 THEN
        RAISE EXCEPTION 'invalid rate';
    END IF;
    RETURN UPPER($1);
END;
$$;

INSERT INTO reservations (
    reservation_id, guest_id, property_id, guests_count, created_by_user_id,
    check_in_date, check_out_date, status, total_amount,
    currency_code, exchange_rate
) VALUES
    (101, 1, 1, 1, 1, DATE '2027-01-01', DATE '2027-01-02',
     'PENDING', 450000.000000, 'USD', 1500.0000000000),
    (102, 2, 2, 2, 1, DATE '2027-02-01', DATE '2027-02-02',
     'CONFIRMED', 100000.000000, 'ARS', 1.0000000000);

INSERT INTO payments (
    payment_id, reservation_id, payment_amount, exchange_rate,
    payment_method, status
) VALUES
    (201, 101, 100.000000, 1400.0000000000, 'LEGACY', 'PAID'),
    (202, 102, 100000.000000, 1.0000000000, 'LEGACY', 'PAID');

\ir ../../schema/upgrades/014_exchange_rates_and_currency_conversion.sql
\ir ../../schema/upgrades/014_exchange_rates_and_currency_conversion.sql

DO $$
DECLARE
    v_rate_id BIGINT;
BEGIN
    IF (SELECT COUNT(*) FROM reservations) <> 2
       OR (SELECT COUNT(*) FROM payments) <> 2
       OR NOT EXISTS (
            SELECT 1 FROM reservations
            WHERE reservation_id = 101
              AND total_amount = 450000.000000
              AND currency_code = 'USD'
              AND exchange_rate = 1500.0000000000
              AND exchange_rate_id IS NULL
       )
       OR NOT EXISTS (
            SELECT 1 FROM payments
            WHERE payment_id = 201
              AND payment_amount = 100.000000
              AND exchange_rate = 1400.0000000000
              AND exchange_rate_id IS NULL
       ) THEN
        RAISE EXCEPTION 'Upgrade reinterpreted or lost legacy monetary data';
    END IF;

    IF (SELECT setting_value FROM app_settings
        WHERE setting_key = 'usd_exchange_rate_market') <> 'BLUE'
       OR (SELECT COUNT(*) FROM exchange_rate_markets
           WHERE source_currency_code = 'USD'
             AND target_currency_code = 'ARS'
             AND market IN ('BLUE', 'MEP')) <> 2 THEN
        RAISE EXCEPTION 'Upgrade did not install default market configuration';
    END IF;

    v_rate_id := register_exchange_rate(
        'USD', 'ARS', 'BLUE', 1500, 'MANUAL', 'UPGRADE_TEST',
        TIMESTAMPTZ '2026-12-01 12:00:00-03'
    );

    IF v_rate_id IS NULL
       OR (SELECT exchange_rate FROM get_latest_exchange_rate(
            'USD', 'ARS', 'BLUE'
          )) <> 1500
       OR to_regprocedure(
            'exchange_rates_upgrade_test.convert_base_amount(numeric,character varying,numeric)'
          ) IS NULL
       OR to_regprocedure(
            'exchange_rates_upgrade_test.create_reservation(bigint,bigint,date,date,integer,bigint,jsonb,character varying,character varying)'
          ) IS NULL THEN
        RAISE EXCEPTION 'Upgrade did not expose final REQ-007 contracts';
    END IF;
END;
$$;

RESET search_path;
DROP SCHEMA exchange_rates_upgrade_test CASCADE;

