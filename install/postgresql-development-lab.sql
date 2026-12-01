------------------------------------------------------------
-- PostgreSQL Development Lab
--
-- Master installation script
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Schema: 00_custom_types
------------------------------------------------------------

DROP TYPE IF EXISTS property_request CASCADE;

DROP TYPE IF EXISTS reservation_summary CASCADE;

DROP TYPE IF EXISTS service_summary CASCADE;


CREATE TYPE property_request AS (
    property_name VARCHAR(150),
    nightly_rate NUMERIC(16,6),
    is_active BOOLEAN,
    property_type VARCHAR(20),
    property_code VARCHAR(10),
    metadata JSONB
);

CREATE TYPE reservation_summary AS
(
    reservation_id BIGINT,
    guest_name VARCHAR(150),
    property_name VARCHAR(150),
    total_amount NUMERIC(16,6),
    status VARCHAR(20)
);

CREATE TYPE service_summary AS
(
    service_id BIGINT,
    service_name VARCHAR(100),
    quantity INTEGER,
    unit_price NUMERIC(14,6)
);


------------------------------------------------------------
-- Schema: 01_core_schema
------------------------------------------------------------

DROP TABLE IF EXISTS reservation_services CASCADE;
DROP TABLE IF EXISTS services CASCADE;
DROP TABLE IF EXISTS error_log CASCADE;
DROP TABLE IF EXISTS reservation_status_audit CASCADE;
DROP TABLE IF EXISTS payments CASCADE;
DROP TABLE IF EXISTS reservations CASCADE;
DROP TABLE IF EXISTS exchange_rates CASCADE;
DROP TABLE IF EXISTS exchange_rate_markets CASCADE;
DROP TABLE IF EXISTS users CASCADE;
DROP TABLE IF EXISTS properties CASCADE;
DROP TABLE IF EXISTS guests CASCADE;
DROP TABLE IF EXISTS discounts CASCADE;
DROP TABLE IF EXISTS app_settings CASCADE;
DROP SEQUENCE IF EXISTS property_code_number_seq;

CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE SEQUENCE property_code_number_seq;


CREATE TABLE users (
    user_id       BIGSERIAL PRIMARY KEY,
    user_code     VARCHAR(30) NOT NULL,
    email         VARCHAR(255) NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    full_name     VARCHAR(100) NOT NULL,
    role          VARCHAR(20) NOT NULL DEFAULT 'OPERATOR',
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at    TIMESTAMPTZ,

    CONSTRAINT uq_users_user_code
        UNIQUE (user_code),

    CONSTRAINT uq_users_email
        UNIQUE (email),

    CONSTRAINT chk_users_user_code_format
        CHECK (user_code ~ '^[A-Z0-9]+(-[A-Z0-9]+)*$'),

    CONSTRAINT chk_users_role
        CHECK (role IN ('ADMIN', 'OPERATOR'))
);


CREATE TABLE guests (
    guest_id      BIGSERIAL PRIMARY KEY,
    full_name     VARCHAR(100) NOT NULL,
    email         VARCHAR(255) NOT NULL UNIQUE,
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    document_type VARCHAR(30),
    document_number VARCHAR(50),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at    TIMESTAMPTZ,

    CONSTRAINT chk_guests_document_pair
        CHECK (
            (document_type IS NULL AND document_number IS NULL)
            OR
            (document_type IS NOT NULL AND document_number IS NOT NULL)
        ),

    CONSTRAINT uq_guests_document
        UNIQUE (document_type, document_number)

);

CREATE OR REPLACE FUNCTION normalize_guest_document()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.document_type := NULLIF(UPPER(BTRIM(NEW.document_type)), '');
    NEW.document_number := NULLIF(BTRIM(NEW.document_number), '');
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_guests_normalize_document
BEFORE INSERT OR UPDATE OF document_type, document_number ON guests
FOR EACH ROW
EXECUTE FUNCTION normalize_guest_document();

CREATE TABLE properties (
    property_id     BIGSERIAL PRIMARY KEY,
    property_name   VARCHAR(150) NOT NULL,

    property_type   VARCHAR(20)
                    NOT NULL
                    CHECK (
                        property_type IN (
                            'CABIN',
                            'APARTMENT',
                            'ROOM'
                        )
                    ),

    property_code   VARCHAR(10)
                    NOT NULL
                    UNIQUE
                    CHECK (property_code <> '')
                    CHECK (property_code ~ '^[A-Z]{3}-[0-9]{4}$'),

    nightly_rate    NUMERIC(16,6)
                     NOT NULL
                     CHECK (nightly_rate >= 0),

    max_guests      INTEGER
                    NOT NULL
                    DEFAULT 1,

    is_active       BOOLEAN NOT NULL DEFAULT TRUE,

    created_at      TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    updated_at      TIMESTAMPTZ,

    metadata        JSONB,

    CONSTRAINT chk_properties_max_guests
        CHECK (max_guests > 0)
);

CREATE OR REPLACE FUNCTION set_property_code()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_prefix VARCHAR(3);
    v_number BIGINT;
BEGIN
    IF NEW.property_code IS NULL OR BTRIM(NEW.property_code) = '' THEN
        v_prefix := CASE NEW.property_type
            WHEN 'CABIN' THEN 'CAB'
            WHEN 'APARTMENT' THEN 'APT'
            WHEN 'ROOM' THEN 'ROM'
        END;

        IF v_prefix IS NULL THEN
            RAISE EXCEPTION 'Invalid property type: %', NEW.property_type
                USING ERRCODE = '23514';
        END IF;

        LOOP
            v_number := nextval('property_code_number_seq');

            IF v_number > 9999 THEN
                RAISE EXCEPTION 'Property code sequence exhausted at %', v_number;
            END IF;

            NEW.property_code := v_prefix || '-' || LPAD(v_number::TEXT, 4, '0');
            EXIT WHEN NOT EXISTS (
                SELECT 1
                FROM properties
                WHERE property_code = NEW.property_code
            );
        END LOOP;
    ELSE
        NEW.property_code := UPPER(BTRIM(NEW.property_code));
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_properties_set_property_code
BEFORE INSERT OR UPDATE OF property_code, property_type ON properties
FOR EACH ROW
EXECUTE FUNCTION set_property_code();

CREATE TABLE exchange_rate_markets (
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

CREATE TABLE exchange_rates (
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
    CONSTRAINT chk_exchange_rates_value
        CHECK (exchange_rate > 0),
    CONSTRAINT chk_exchange_rates_source_type
        CHECK (source_type IN ('EXTERNAL', 'MANUAL')),
    CONSTRAINT chk_exchange_rates_provider_name
        CHECK (BTRIM(provider_name) <> ''),
    CONSTRAINT uq_exchange_rates_observation
        UNIQUE (
            source_currency_code,
            target_currency_code,
            market,
            source_type,
            provider_name,
            provider_published_at,
            exchange_rate
        )
);

CREATE INDEX idx_exchange_rates_latest
    ON exchange_rates (
        source_currency_code,
        target_currency_code,
        market,
        provider_published_at DESC,
        recorded_at DESC,
        exchange_rate_id DESC
    );

CREATE TABLE reservations (
    reservation_id      BIGSERIAL PRIMARY KEY,

    guest_id            BIGINT NOT NULL,

    property_id         BIGINT NOT NULL,

    guests_count        INTEGER
                        NOT NULL
                        DEFAULT 1,

    created_by_user_id  BIGINT NOT NULL,

    check_in_date       DATE NOT NULL,

    check_out_date      DATE NOT NULL,

    status              VARCHAR(20)
                        NOT NULL
                        DEFAULT 'PENDING'
                        CHECK (
                            status IN (
                                'PENDING',
                                'CONFIRMED',
                                'CANCELLED'
                            )
                        ),

    total_amount        NUMERIC(16,6)
                        NOT NULL
                        DEFAULT 0
                        CHECK (total_amount >= 0),

    currency_code       VARCHAR(3)
                        NOT NULL
                        CHECK (currency_code ~ '^[A-Z]{3}$'),

    exchange_rate       NUMERIC(20,10)
                        NOT NULL
                        CHECK (exchange_rate > 0),

    exchange_rate_id    BIGINT,

    created_at          TIMESTAMPTZ
                        NOT NULL
                        DEFAULT CURRENT_TIMESTAMP,

    updated_at          TIMESTAMPTZ,

    CONSTRAINT fk_reservations_guests
        FOREIGN KEY (guest_id)
        REFERENCES guests(guest_id),

    CONSTRAINT fk_reservations_properties
        FOREIGN KEY (property_id)
        REFERENCES properties(property_id),

    CONSTRAINT fk_reservations_created_by_user
        FOREIGN KEY (created_by_user_id)
        REFERENCES users(user_id),

    CONSTRAINT fk_reservations_exchange_rate
        FOREIGN KEY (exchange_rate_id)
        REFERENCES exchange_rates(exchange_rate_id),

    CONSTRAINT chk_reservation_dates
        CHECK (check_out_date > check_in_date),

    CONSTRAINT chk_reservations_guests_count
        CHECK (guests_count > 0)
);

CREATE OR REPLACE FUNCTION enforce_reservation_capacity()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_max_guests INTEGER;
BEGIN
    SELECT p.max_guests
    INTO v_max_guests
    FROM properties AS p
    WHERE p.property_id = NEW.property_id
    FOR SHARE;

    -- Let the foreign key report a missing property through its established
    -- constraint path.
    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    IF NEW.guests_count > v_max_guests THEN
        RAISE EXCEPTION
            'Guest count % exceeds maximum capacity % for property %.',
            NEW.guests_count,
            v_max_guests,
            NEW.property_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_reservations_enforce_capacity
BEFORE INSERT OR UPDATE OF property_id, guests_count ON reservations
FOR EACH ROW
EXECUTE FUNCTION enforce_reservation_capacity();

ALTER TABLE reservations
ADD CONSTRAINT exclude_overlapping_active_reservations
EXCLUDE USING gist (
    property_id WITH =,
    daterange(check_in_date, check_out_date, '[)') WITH &&
)
WHERE (status IN ('PENDING', 'CONFIRMED'));

CREATE INDEX idx_reservations_created_by_user_id
    ON reservations(created_by_user_id);

CREATE TABLE payments (
    payment_id          BIGSERIAL PRIMARY KEY,

    reservation_id      BIGINT NOT NULL,

    payment_amount      NUMERIC(16,6)
                        NOT NULL
                        CHECK (payment_amount > 0),

    exchange_rate       NUMERIC(20,10)
                        NOT NULL
                        CHECK (exchange_rate > 0),

    exchange_rate_id    BIGINT,

    payment_method      VARCHAR(30) NOT NULL,

    status              VARCHAR(20)
                        NOT NULL
                        DEFAULT 'PENDING'
                        CHECK (
                            status IN (
                                'PENDING',
                                'PAID',
                                'REFUNDED'
                            )
                        ),                    
    payment_date        TIMESTAMPTZ
                        NOT NULL
                        DEFAULT CURRENT_TIMESTAMP,

    created_at          TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    updated_at          TIMESTAMPTZ,                         

    CONSTRAINT fk_payments_reservations
        FOREIGN KEY (reservation_id)
        REFERENCES reservations(reservation_id),

    CONSTRAINT fk_payments_exchange_rate
        FOREIGN KEY (exchange_rate_id)
        REFERENCES exchange_rates(exchange_rate_id)
);

CREATE TABLE app_settings (

    setting_key     VARCHAR(100) PRIMARY KEY,

    setting_value   VARCHAR(255) NOT NULL,

    description     VARCHAR(255),

    CONSTRAINT chk_app_settings_base_currency_code
        CHECK (
            setting_key <> 'base_currency_code'
            OR setting_value ~ '^[A-Z]{3}$'
        ),

    CONSTRAINT chk_app_settings_usd_exchange_rate_market
        CHECK (
            setting_key <> 'usd_exchange_rate_market'
            OR setting_value ~ '^[A-Z0-9][A-Z0-9_-]{0,29}$'
        )

);

CREATE OR REPLACE FUNCTION validate_currency_exchange_rate(
    p_currency_code VARCHAR,
    p_exchange_rate NUMERIC
)
RETURNS VARCHAR
LANGUAGE plpgsql
AS $$
DECLARE
    v_currency_code VARCHAR(3);
    v_base_currency_code VARCHAR(3);
BEGIN
    v_currency_code := UPPER(BTRIM(p_currency_code));

    IF v_currency_code IS NULL OR v_currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Currency code must be a three-letter ISO 4217 code.';
    END IF;

    IF p_exchange_rate IS NULL OR p_exchange_rate <= 0 THEN
        RAISE EXCEPTION 'Exchange rate must be greater than zero.';
    END IF;

    SELECT setting_value
    INTO v_base_currency_code
    FROM app_settings
    WHERE setting_key = 'base_currency_code';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Setting "base_currency_code" not found.';
    END IF;

    IF v_currency_code = v_base_currency_code AND p_exchange_rate <> 1 THEN
        RAISE EXCEPTION 'Exchange rate must be 1 when the currency is the base currency (%).',
            v_base_currency_code;
    END IF;

    RETURN v_currency_code;
END;
$$;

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
       AND v_currency_code = (
           SELECT setting_value FROM app_settings
           WHERE setting_key = 'base_currency_code'
       ) THEN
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

CREATE TRIGGER trg_payments_validate_exchange_rate
BEFORE INSERT OR UPDATE OF reservation_id, exchange_rate, exchange_rate_id ON payments
FOR EACH ROW
EXECUTE FUNCTION validate_payment_exchange_rate();

CREATE TABLE discounts (

    discount_id         BIGSERIAL PRIMARY KEY,

    discount_name       VARCHAR(100) NOT NULL,

    discount_type       VARCHAR(20) NOT NULL
                        CHECK (
                            discount_type IN (
                                'STAY_LENGTH',
                                'DATE_RANGE'
                            )
                        ),

    discount_percent    NUMERIC(5,2) NOT NULL
                        CHECK (
                            discount_percent > 0
                            AND discount_percent <= 100
                        ),

    minimum_nights      INTEGER
                        CHECK (minimum_nights > 0),

    valid_from          DATE,

    valid_to            DATE,

    is_active           BOOLEAN NOT NULL DEFAULT TRUE,

    created_at          TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    updated_at          TIMESTAMPTZ,

    CONSTRAINT chk_discount_dates
    CHECK (
        valid_from IS NULL
        OR valid_to IS NULL
        OR valid_from <= valid_to
    )

);

CREATE TABLE reservation_status_audit (
    audit_id BIGSERIAL PRIMARY KEY,
    reservation_id BIGINT NOT NULL,
    old_status VARCHAR(20),
    new_status VARCHAR(20),
    changed_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT fk_reservation_audit_reservation 
   FOREIGN KEY (reservation_id) REFERENCES reservations(reservation_id)
);


CREATE TABLE error_log (
    error_id BIGSERIAL PRIMARY KEY,
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    sql_state VARCHAR(10),
    error_message TEXT,
    function_name VARCHAR(100)
);

CREATE TABLE services
(
    service_id BIGSERIAL PRIMARY KEY,
    service_name VARCHAR(100) NOT NULL,
    description TEXT,
    price NUMERIC(14,6) NOT NULL,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ,

    CHECK (price >= 0)
);

CREATE TABLE reservation_services
(
    reservation_id BIGINT NOT NULL,
    service_id BIGINT NOT NULL,

    quantity INTEGER NOT NULL DEFAULT 1,
    unit_price NUMERIC(14,6) NOT NULL,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT pk_reservation_services
        PRIMARY KEY (reservation_id, service_id),

    CONSTRAINT fk_reservation_services_reservation
        FOREIGN KEY (reservation_id)
        REFERENCES reservations(reservation_id),

    CONSTRAINT fk_reservation_services_service
        FOREIGN KEY (service_id)
        REFERENCES services(service_id)
);


CREATE OR REPLACE FUNCTION get_setting(
    p_setting_key VARCHAR
)
RETURNS VARCHAR AS $$
DECLARE
    v_setting_value VARCHAR;
BEGIN

    SELECT setting_value
      INTO v_setting_value
      FROM app_settings
     WHERE setting_key = p_setting_key;

    IF v_setting_value IS NULL THEN
        RAISE EXCEPTION
            'Setting "%" not found.',
            p_setting_key;
    END IF;

    RETURN v_setting_value;

END;
$$ LANGUAGE plpgsql;



------------------------------------------------------------
-- Schema: 02_seed_data
------------------------------------------------------------

-- Development-only placeholder. Booking API/Auth will generate and manage
-- real password hashes; PostgreSQL only stores the already-processed value.
INSERT INTO users (
    user_code,
    email,
    password_hash,
    full_name,
    is_active
)
VALUES (
    'CALVAREZ',
    'calvarez.brc@gmail.com',
    '$development-only$not-a-real-password-hash',
    'Claudio Alvarez',
    TRUE
);

INSERT INTO guests (full_name, email)
SELECT
    'Guest ' || n,
    'guest' || n || '@example.com'
FROM generate_series(1,20) AS n;

INSERT INTO properties (property_name, nightly_rate, property_type)
VALUES
('Lake View Cabin', 120.00, 'CABIN'),
('Mountain Retreat', 150.00, 'CABIN'),
('Downtown Apartment', 90.00, 'APARTMENT'),
('Patagonia Loft', 110.00, 'APARTMENT'),
('Forest House', 180.00, 'CABIN'),
('Riverside Cottage', 140.00, 'CABIN'),
('City Studio', 75.00, 'APARTMENT'),
('Lakeside Bungalow', 200.00, 'CABIN'),
('Family Cabin', 160.00, 'CABIN'),
('Luxury Suite', 300.00, 'ROOM');

INSERT INTO app_settings
(setting_key, setting_value, description)
VALUES
('base_currency_code', 'ARS', 'Currency used for consolidated financial reporting'),
('usd_exchange_rate_market', 'BLUE', 'Default USD exchange-rate market'),
('weekly_discount_percent', '10', 'Discount applied to weekly stays'),
('weekly_discount_nights', '7', 'Minimum nights to apply weekly discount'),
('max_pending_reservations', '3', 'Maximum pending reservations per guest'),
('max_stay_nights', '30', 'Maximum allowed stay');

INSERT INTO exchange_rate_markets (
    source_currency_code,
    target_currency_code,
    market,
    description
)
VALUES
    ('USD', 'ARS', 'BLUE', 'Argentine informal USD selling market'),
    ('USD', 'ARS', 'MEP', 'Argentine securities-based USD selling market');

INSERT INTO reservations (
    guest_id,
    property_id,
    check_in_date,
    check_out_date,
    status,
    total_amount,
    currency_code,
    exchange_rate,
    created_by_user_id
)
SELECT
    seed_reservation.guest_id,
    seed_reservation.property_id,
    seed_reservation.check_in_date,
    seed_reservation.check_out_date,
    seed_reservation.status,
    seed_reservation.total_amount,
    'ARS',
    1,
    users.user_id
FROM (
    VALUES
        (1,1,DATE '2026-07-01',DATE '2026-07-05','CONFIRMED',480.00),
        (2,2,DATE '2026-07-10',DATE '2026-07-15','CONFIRMED',750.00),
        (3,3,DATE '2026-08-01',DATE '2026-08-04','PENDING',270.00),
        (4,4,DATE '2026-08-10',DATE '2026-08-15','CONFIRMED',550.00),
        (5,5,DATE '2026-09-01',DATE '2026-09-03','CANCELLED',360.00),
        (6,1,DATE '2026-09-10',DATE '2026-09-15','CONFIRMED',600.00),
        (7,6,DATE '2026-10-01',DATE '2026-10-04','PENDING',420.00),
        (8,7,DATE '2026-10-10',DATE '2026-10-12','CONFIRMED',150.00),
        (9,8,DATE '2026-11-01',DATE '2026-11-05','CONFIRMED',800.00),
        (10,9,DATE '2026-11-15',DATE '2026-11-18','PENDING',480.00)
) AS seed_reservation (
    guest_id,
    property_id,
    check_in_date,
    check_out_date,
    status,
    total_amount
)
JOIN users
    ON users.user_code = 'CALVAREZ';


INSERT INTO payments (
    reservation_id,
    payment_amount,
    exchange_rate,
    payment_method,
    status
)
VALUES
(1,480.00,1,'CREDIT_CARD','PAID'),
(2,750.00,1,'BANK_TRANSFER','PAID'),
(4,550.00,1,'DEBIT_CARD','PAID'),
(6,600.00,1,'BANK_TRANSFER','PAID'),
(8,150.00,1,'CREDIT_CARD','PAID'),
(9,800.00,1,'BANK_TRANSFER','PAID');

INSERT INTO discounts
(
    discount_name,
    discount_type,
    discount_percent,
    minimum_nights
)
VALUES
(
    'Weekly Discount',
    'STAY_LENGTH',
    10,
    7
);

INSERT INTO discounts
(
    discount_name,
    discount_type,
    discount_percent,
    minimum_nights
)
VALUES
(
    'Monthly Discount',
    'STAY_LENGTH',
    20,
    30
);

INSERT INTO discounts
(
    discount_name,
    discount_type,
    discount_percent,
    valid_from,
    valid_to
)
VALUES
(
    'Low Season',
    'DATE_RANGE',
    15,
    '2026-05-01',
    '2026-06-30'
);

INSERT INTO services
(
    service_name,
    description,
    price
)
VALUES
(
    'Breakfast',
    'Continental breakfast served every morning.',
    15.00
),
(
    'Airport Transfer',
    'Private transfer between the airport and the property.',
    40.00
),
(
    'Late Check-out',
    'Extended check-out after the standard departure time.',
    25.00
),
(
    'Pet Fee',
    'Additional charge for guests traveling with pets.',
    20.00
),
(
    'Extra Cleaning',
    'Additional cleaning service during the stay.',
    30.00
);


------------------------------------------------------------
-- Scenario: 01_plpgsql_fundamentals
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 01_plpgsql_fundamentals
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_calculate_stay_cost.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION calculate_stay_cost(
    p_property_id    BIGINT,
    p_check_in_date  DATE,
    p_check_out_date DATE
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_total_cost       NUMERIC := 0;
    v_nights_quantity  NUMERIC := 0;
BEGIN
    --exception error de fechas
    v_nights_quantity := p_check_out_date - p_check_in_date;

    IF v_nights_quantity <= 0 THEN
        RAISE EXCEPTION 'dates are incorrect.';
    END IF;

    SELECT p.nightly_rate
    INTO v_total_cost
    FROM properties AS p
    WHERE p.property_id = p_property_id;

    IF v_total_cost IS NULL THEN
        RAISE EXCEPTION 'Property % not found.', p_property_id;
    END IF;

    RETURN (v_nights_quantity * v_total_cost)::NUMERIC(16,6);
END;
$$;



------------------------------------------------------------
-- Source: 02_is_property_available.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION is_property_available(
    p_property_id    BIGINT,
    p_check_in_date  DATE,
    p_check_out_date DATE
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_conflict_exists BOOLEAN := FALSE;
    v_nights_quantity NUMERIC := 0;
    v_property_is_active BOOLEAN := NULL;
BEGIN
    v_nights_quantity := p_check_out_date - p_check_in_date;

    IF v_nights_quantity <= 0 THEN
        RAISE EXCEPTION 'dates are incorrect.';
    END IF;

    SELECT p.is_active
    INTO v_property_is_active
    FROM properties AS p
    WHERE p.property_id = p_property_id;

    IF v_property_is_active IS NULL THEN
        RAISE EXCEPTION 'Property % not found.', p_property_id;
    END IF;

    IF NOT v_property_is_active THEN
        RETURN FALSE;
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM reservations AS r
        WHERE r.check_in_date < p_check_out_date
          AND r.check_out_date > p_check_in_date
          AND r.property_id = p_property_id
          AND r.status IN ('PENDING', 'CONFIRMED')
    )
    INTO v_conflict_exists;

    RETURN NOT v_conflict_exists;
END;
$$;



------------------------------------------------------------
-- Source: 03_show_guest_reservations.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION show_guest_reservations(
    p_guest_id BIGINT
)
RETURNS TABLE (
    reservation_id BIGINT,
    property_name  VARCHAR(150),
    check_in       DATE,
    check_out      DATE,
    status         TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_guest_exists BIGINT;
    rec            RECORD;
BEGIN
    SELECT g.guest_id
    INTO v_guest_exists
    FROM guests AS g
    WHERE g.guest_id = p_guest_id;

    IF v_guest_exists IS NULL THEN
        RAISE EXCEPTION 'Guest % not found.', p_guest_id;
    END IF;

    FOR rec IN
        SELECT
            r.reservation_id,
            p.property_name,
            r.check_in_date,
            r.check_out_date,
            r.status
        FROM reservations AS r
        INNER JOIN properties AS p
            ON p.property_id = r.property_id
        WHERE r.guest_id = p_guest_id
    LOOP
        reservation_id := rec.reservation_id;
        property_name  := rec.property_name;
        check_in       := rec.check_in_date;
        check_out      := rec.check_out_date;
        status         := rec.status;

        RETURN NEXT;
    END LOOP;
END;
$$;


------------------------------------------------------------
-- Source: 04_show_guest_reservations_return_query.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION show_guest_reservations_return_query(
    p_guest_id BIGINT
)
RETURNS TABLE (
    reservation_id BIGINT,
    property_name  VARCHAR(150),
    check_in       DATE,
    check_out      DATE,
    status         VARCHAR(20)
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_guest_exists BIGINT;
BEGIN
    SELECT g.guest_id
    INTO v_guest_exists
    FROM guests AS g
    WHERE g.guest_id = p_guest_id;

    IF v_guest_exists IS NULL THEN
        RAISE EXCEPTION 'Guest % not found.', p_guest_id;
    END IF;

    RETURN QUERY
        SELECT
            r.reservation_id,
            p.property_name,
            r.check_in_date,
            r.check_out_date,
            r.status
        FROM reservations AS r
        INNER JOIN properties AS p
            ON p.property_id = r.property_id
        WHERE r.guest_id = p_guest_id;
END;
$$;





------------------------------------------------------------
-- Scenario: 02_functions_business_rules
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 02_functions_business_rules
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_calculate_booking_discount.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION calculate_booking_discount(
    p_total_amount NUMERIC,
    p_nights       INTEGER,
    p_check_in     DATE
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_discount_percent NUMERIC;
BEGIN
    IF p_check_in IS NULL THEN
        RAISE EXCEPTION 'Check-in date cannot be NULL.';
    END IF;

    IF COALESCE(p_total_amount, 0) <= 0 THEN
        RAISE EXCEPTION 'Amount incorrect.';
    END IF;

    IF COALESCE(p_nights, 0) <= 0 THEN
        RAISE EXCEPTION 'Nights quantity incorrect.';
    END IF;

    SELECT discount_percent
    INTO v_discount_percent
    FROM discounts
    WHERE is_active = TRUE
      AND (
            (
                discount_type = 'STAY_LENGTH'
                AND minimum_nights <= p_nights
            )
            OR
            (
                discount_type = 'DATE_RANGE'
                AND p_check_in BETWEEN valid_from AND valid_to
            )
          )
    ORDER BY discount_percent DESC
    LIMIT 1;

    IF v_discount_percent IS NULL THEN
        RETURN p_total_amount::NUMERIC(16,6);
    END IF;

    RETURN (
        p_total_amount * (1 - v_discount_percent / 100)
    )::NUMERIC(16,6);
END;
$$;



------------------------------------------------------------
-- Source: 02_validate_booking_dates.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION validate_booking_dates(
    p_check_in_date  DATE,
    p_check_out_date DATE
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_max_stay INTEGER;
BEGIN
    IF p_check_in_date IS NULL THEN
        RAISE EXCEPTION 'Check in date can´t be NULL.';
    END IF;

    IF p_check_out_date IS NULL THEN
        RAISE EXCEPTION 'Check out date can´t be NULL.';
    END IF;

    IF p_check_out_date < p_check_in_date THEN
        RAISE EXCEPTION 'Check in date can´t be after check out date.';
    END IF;

    IF (p_check_out_date - p_check_in_date) < 1 THEN
        RAISE EXCEPTION 'The stay can´t be less than a night.';
    END IF;

    v_max_stay := get_setting('max_stay_nights')::INTEGER;

    IF v_max_stay < (p_check_out_date - p_check_in_date) THEN
        RAISE EXCEPTION 'The maximum stay is % nights.', v_max_stay;
    END IF;

    RETURN TRUE;
END;
$$;



------------------------------------------------------------
-- Source: 03_can_guest_book.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION can_guest_book(
    p_guest_id BIGINT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_guest_exists       BIGINT;
    v_reservation_count  INT;
    v_max_pending        INTEGER;
BEGIN
    SELECT g.guest_id
    INTO v_guest_exists
    FROM guests AS g
    WHERE g.guest_id = p_guest_id;

    IF v_guest_exists IS NULL THEN
        RAISE EXCEPTION 'Guest not found.';
    END IF;

    SELECT COUNT(*)
    INTO v_reservation_count
    FROM reservations AS r
    WHERE r.guest_id = p_guest_id
      AND r.status = 'PENDING';

    v_max_pending := get_setting('max_pending_reservations')::INTEGER;

    IF v_max_pending <= v_reservation_count THEN
        RAISE EXCEPTION 'Guest has reached the maximum number of pending reservations.';
    END IF;

    RETURN TRUE;
END;
$$;


------------------------------------------------------------
-- Source: 04_calculate_booking_total.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION calculate_booking_total(
    p_property_id BIGINT,
    p_check_in    DATE,
    p_check_out   DATE
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_total_base NUMERIC;
BEGIN
    PERFORM validate_booking_dates(p_check_in, p_check_out);

    v_total_base := calculate_stay_cost(
        p_property_id,
        p_check_in,
        p_check_out
    );

    RETURN calculate_booking_discount(
        v_total_base,
        p_check_out - p_check_in,
        p_check_in
    )::NUMERIC(16,6);
END;
$$;



------------------------------------------------------------
-- Source: 05_create_reservation.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id    BIGINT,
    p_property_id BIGINT,
    p_check_in    DATE,
    p_check_out   DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_total_amount   NUMERIC;
    v_reservation_id BIGINT;
    v_is_available   BOOLEAN;
BEGIN
    PERFORM validate_booking_dates(
        p_check_in,
        p_check_out
    );

    v_is_available := is_property_available(
        p_property_id,
        p_check_in,
        p_check_out
    );

    IF NOT v_is_available THEN
        RAISE EXCEPTION 'Property is not available for the selected dates.';
    END IF;

    PERFORM can_guest_book(
        p_guest_id
    );

    v_total_amount := calculate_booking_total(
        p_property_id,
        p_check_in,
        p_check_out
    );

    INSERT INTO reservations (
        guest_id,
        property_id,
        check_in_date,
        check_out_date,
        total_amount,
        status,
        created_by_user_id
    )
    VALUES (
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        v_total_amount,
        'PENDING',
        p_created_by_user_id
    )
    RETURNING reservation_id
    INTO v_reservation_id;

    RETURN v_reservation_id;
END;
$$;



------------------------------------------------------------
-- Source: 06_process_booking.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION process_booking(
    p_guest_id       BIGINT,
    p_property_id    BIGINT,
    p_check_in       DATE,
    p_check_out      DATE,
    p_payment_amount NUMERIC,
    p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_reservation_id BIGINT;
    v_total_amount   NUMERIC;
BEGIN
    IF COALESCE(p_payment_amount, 0) <= 0 THEN
        RAISE EXCEPTION
            'Payment amount must be greater than zero.';
    END IF;

    IF p_payment_method IS NULL THEN
        RAISE EXCEPTION
            'Payment method cannot be NULL.';
    END IF;

    v_reservation_id := create_reservation(
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        p_created_by_user_id
    );

    SELECT total_amount
    INTO v_total_amount
    FROM reservations
    WHERE reservation_id = v_reservation_id;

    IF ABS(v_total_amount - p_payment_amount) >= 0.01 THEN
        RAISE EXCEPTION
            'Payment amount does not match the reservation total.';
    END IF;

    INSERT INTO payments (
        reservation_id,
        payment_amount,
        payment_method,
        status,
        payment_date
    )
    VALUES (
        v_reservation_id,
        p_payment_amount,
        p_payment_method,
        'PAID',
        CURRENT_TIMESTAMP
    );

    PERFORM confirm_reservation(v_reservation_id);

    RETURN v_reservation_id;
END;
$$;



------------------------------------------------------------
-- Source: 07_confirm_reservation.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION confirm_reservation(
    p_reservation_id BIGINT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_status VARCHAR(20);
BEGIN
    SELECT status
    INTO v_status
    FROM reservations AS r
    WHERE reservation_id = p_reservation_id;

    IF v_status IS NULL THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    IF v_status <> 'PENDING' THEN
        RAISE EXCEPTION 'Reservation must be PENDING.';
    END IF;

    UPDATE reservations
    SET status = 'CONFIRMED'
    WHERE reservation_id = p_reservation_id;
END;
$$;


------------------------------------------------------------
-- Source: 08_cancel_reservation.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION cancel_reservation(
    p_reservation_id BIGINT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_status VARCHAR(20);
BEGIN
    SELECT status
    INTO v_status
    FROM reservations
    WHERE reservation_id = p_reservation_id;

    IF v_status IS NULL THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    IF v_status = 'CANCELLED' THEN
        RAISE EXCEPTION 'Reservation is already cancelled.';
    END IF;

    UPDATE reservations
    SET status = 'CANCELLED'
    WHERE reservation_id = p_reservation_id;
END;
$$;





------------------------------------------------------------
-- Scenario: 03_triggers_and_auditing
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 03_triggers_and_auditing
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_update_updated_at_trigger.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION update_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at := CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_discounts_update_updated_at
BEFORE UPDATE ON discounts
FOR EACH ROW
EXECUTE FUNCTION update_updated_at();

CREATE OR REPLACE TRIGGER trg_guests_update_updated_at
BEFORE UPDATE ON guests
FOR EACH ROW
EXECUTE FUNCTION update_updated_at();

CREATE OR REPLACE TRIGGER trg_users_update_updated_at
BEFORE UPDATE ON users
FOR EACH ROW
EXECUTE FUNCTION update_updated_at();

CREATE OR REPLACE TRIGGER trg_properties_update_updated_at
BEFORE UPDATE ON properties
FOR EACH ROW
EXECUTE FUNCTION update_updated_at();

CREATE OR REPLACE TRIGGER trg_reservations_update_updated_at
BEFORE UPDATE ON reservations
FOR EACH ROW
EXECUTE FUNCTION update_updated_at();

CREATE OR REPLACE TRIGGER trg_payments_update_updated_at
BEFORE UPDATE ON payments
FOR EACH ROW
EXECUTE FUNCTION update_updated_at();



------------------------------------------------------------
-- Source: 02_validate_reservation_status.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION validate_reservation_status()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF (OLD.status = 'CONFIRMED' AND NEW.status = 'PENDING') THEN
        RAISE EXCEPTION
            'Invalid reservation status transition from % to %.',
            OLD.status,
            NEW.status;
    END IF;

    IF (OLD.status = 'CANCELLED' AND NEW.status = 'PENDING') THEN
        RAISE EXCEPTION
            'Invalid reservation status transition from % to %.',
            OLD.status,
            NEW.status;
    END IF;

    IF (OLD.status = 'CANCELLED' AND NEW.status = 'CONFIRMED') THEN
        RAISE EXCEPTION
            'Invalid reservation status transition from % to %.',
            OLD.status,
            NEW.status;
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_reservations_validate_status
BEFORE UPDATE ON reservations
FOR EACH ROW
EXECUTE FUNCTION validate_reservation_status();


------------------------------------------------------------
-- Source: 03_log_reservation_audit.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION log_reservation_status_change()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF OLD.status IS DISTINCT FROM NEW.status THEN
        INSERT INTO reservation_status_audit (
            reservation_id,
            old_status,
            new_status
        )
        VALUES (
            NEW.reservation_id,
            OLD.status,
            NEW.status
        );
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER trg_reservation_audit
AFTER UPDATE OF status ON reservations
FOR EACH ROW
EXECUTE FUNCTION log_reservation_status_change();





------------------------------------------------------------
-- Scenario: 04_error_handling_and_logging
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 04_error_handling_and_logging
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_try_create_reservation.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION try_create_reservation(
    p_guest_id    BIGINT,
    p_property_id BIGINT,
    p_check_in    DATE,
    p_check_out   DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        p_created_by_user_id
    );

EXCEPTION
    WHEN foreign_key_violation THEN
        RAISE EXCEPTION
            'Invalid guest, property, or user identifier.';

    WHEN check_violation THEN
        RAISE EXCEPTION
            'Reservation data violates database constraints.';
END;
$$;



------------------------------------------------------------
-- Source: 02_try_create_reservation_with_logging.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION try_create_reservation_with_logging(
    p_guest_id    BIGINT,
    p_property_id BIGINT,
    p_check_in    DATE,
    p_check_out   DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_sqlstate      VARCHAR(10);
    v_error_message TEXT;
BEGIN
    RETURN create_reservation(
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        p_created_by_user_id
    );

EXCEPTION
    WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS
            v_sqlstate := RETURNED_SQLSTATE,
            v_error_message := MESSAGE_TEXT;

        INSERT INTO error_log (
            sql_state,
            error_message,
            function_name
        )
        VALUES (
            v_sqlstate,
            v_error_message,
            'try_create_reservation_with_logging'
        );

        -- This function returns NULL when reservation creation fails.
        -- The caller decides whether the failure should be raised again.
        RETURN NULL;
END;
$$;






------------------------------------------------------------
-- Scenario: 05_advanced_types
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 05_advanced_types
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_create_property.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION create_property(
    p_property property_request
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_property_id BIGINT;
BEGIN
    INSERT INTO properties (
        property_name,
        nightly_rate,
        is_active,
        property_type,
        property_code,
        metadata
    )
    VALUES (
        p_property.property_name,
        p_property.nightly_rate,
        COALESCE(p_property.is_active, TRUE),
        p_property.property_type,
        p_property.property_code,
        p_property.metadata
    )
    RETURNING property_id
    INTO v_property_id;

    RETURN v_property_id;
END;
$$;



------------------------------------------------------------
-- Source: 02_get_reservation_summary.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION get_reservation_summary(
    p_reservation_id BIGINT
)
RETURNS reservation_summary
LANGUAGE plpgsql
AS $$
DECLARE
    v_reservation reservation_summary;
BEGIN
    v_reservation := (
        SELECT ROW(
            r.reservation_id,
            g.full_name,
            p.property_name,
            r.total_amount,
            r.status
        )::reservation_summary
        FROM reservations AS r
        JOIN guests AS g
            ON r.guest_id = g.guest_id
        JOIN properties AS p
            ON r.property_id = p.property_id
        WHERE r.reservation_id = p_reservation_id
    );

    IF v_reservation IS NULL THEN
      RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    RETURN v_reservation;
END;
$$;


------------------------------------------------------------
-- Source: 03_add_services_to_reservation.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION add_services_to_reservation(
    p_reservation_id BIGINT,
    p_service_ids    BIGINT[]
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_unit_price NUMERIC;
    v_service_id BIGINT;
    v_quantity   INTEGER;
BEGIN

    IF NOT EXISTS (
        SELECT 1
        FROM reservations
        WHERE reservation_id = p_reservation_id
    ) THEN
        RAISE EXCEPTION
            'Reservation % not found.',
            p_reservation_id;
    END IF;

    DELETE FROM reservation_services
    WHERE reservation_id = p_reservation_id;

    IF p_service_ids IS NULL
       OR cardinality(p_service_ids) = 0 THEN
        RETURN;
    END IF;

    FOR v_service_id, v_quantity IN
        SELECT
            service_id,
            COUNT(*)::INTEGER
        FROM unnest(p_service_ids) AS item(service_id)
        GROUP BY service_id
    LOOP
        SELECT price
        INTO v_unit_price
        FROM services
        WHERE service_id = v_service_id;

        IF v_unit_price IS NULL THEN
            RAISE EXCEPTION 'Service % not found.', v_service_id;
        END IF;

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
END;
$$;






------------------------------------------------------------
-- Scenario: 06_jsonb
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 06_jsonb
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_update_property_metadata.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION update_property_metadata(
    p_property_id BIGINT,
    p_metadata    JSONB
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM properties
        WHERE property_id = p_property_id
    ) THEN
        RAISE EXCEPTION
            'Property % not found.',
            p_property_id;
    END IF;

    UPDATE properties
    SET metadata = p_metadata
    WHERE property_id = p_property_id;
END;
$$;


------------------------------------------------------------
-- Source: 02_jsonb_queries.sql
------------------------------------------------------------

/*
==========================================
Retrieve the complete metadata document
==========================================
*/

SELECT
    property_name,
    metadata
FROM properties
where metadata is not null;

/*
==========================================
Access a top-level object
==========================================
*/

SELECT
    property_name,
    metadata -> 'amenities' AS amenities
FROM properties
where metadata is not null;

/*
==========================================
Access a top-level array
==========================================
*/

SELECT
    property_name,
    metadata -> 'languages' AS languages
FROM properties
where metadata is not null;

/*
==========================================
Access nested values
==========================================
*/

SELECT
    property_name,
    metadata -> 'arrival_departure' ->> 'check_in_from'    AS check_in_from,
    metadata -> 'arrival_departure' ->> 'check_in_to'      AS check_in_to,
    metadata -> 'arrival_departure' ->> 'check_out_until'  AS check_out_until
FROM properties
where metadata is not null;

/*
==========================================
Filter: Properties that do not allow pets
==========================================
*/

SELECT
    property_name
FROM properties
WHERE metadata -> 'house_rules' ->> 'pets_allowed' = 'false';



------------------------------------------------------------
-- Source: 03_update_jsonb_fields.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION update_property_parking(
    p_property_id BIGINT,
    p_has_parking BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM properties
        WHERE property_id = p_property_id
    ) THEN
        RAISE EXCEPTION
            'Property % not found.',
            p_property_id;
    END IF;

    -- Replace the complete "amenities" object so a missing intermediate key can
    -- be created while preserving any existing amenity values.
    UPDATE properties
    SET metadata = jsonb_set(
        COALESCE(metadata, '{}'::jsonb),
        '{amenities}',
        COALESCE(metadata -> 'amenities', '{}'::jsonb)
            || jsonb_build_object('parking', p_has_parking)
    )
    WHERE property_id = p_property_id;
END;
$$;



------------------------------------------------------------
-- Source: 04_how_jsonb_set_works.sql
------------------------------------------------------------

SELECT jsonb_set(
    '{"amenities":{"wifi":true,"parking":false}}'::jsonb,
    '{amenities,parking}',
    'true'::jsonb
);


/*

result:

{
  "amenities": {
    "wifi": true,
    "parking": true
  }
}


*/


------------------------------------------------------------
-- Source: 05_add_services_to_reservation_jsonb.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION add_services_to_reservation(
    p_reservation_id BIGINT,
    p_services       JSONB
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_service_id BIGINT;
    v_service    JSONB;
    v_unit_price NUMERIC;
    v_quantity   INTEGER;
BEGIN

    IF NOT EXISTS (
        SELECT 1
        FROM reservations
        WHERE reservation_id = p_reservation_id
    ) THEN
        RAISE EXCEPTION
            'Reservation % not found.',
            p_reservation_id;
    END IF;

    IF p_services IS NULL THEN
        RETURN;
    END IF;

    IF jsonb_typeof(p_services) <> 'array' THEN
        RAISE EXCEPTION
            'Expected a JSON array.';
    END IF;

    IF jsonb_array_length(p_services) = 0 THEN
        RETURN;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM jsonb_array_elements(p_services) AS item(service_data)
        GROUP BY (service_data ->> 'service_id')::BIGINT
        HAVING COUNT(*) > 1
    ) THEN
        RAISE EXCEPTION
            'The service list contains repeated services.';
    END IF;

    DELETE FROM reservation_services
    WHERE reservation_id = p_reservation_id;

    FOR v_service IN
        SELECT *
        FROM jsonb_array_elements(p_services)
    LOOP
        v_service_id := (v_service ->> 'service_id')::BIGINT;
        v_quantity := (v_service ->> 'quantity')::INTEGER;

        IF v_quantity IS NULL OR v_quantity <= 0 THEN
            RAISE EXCEPTION
                'Service quantity must be greater than zero.';
        END IF;

        SELECT price
        INTO v_unit_price
        FROM services
        WHERE service_id = v_service_id;

        IF v_unit_price IS NULL THEN
            RAISE EXCEPTION 'Service % not found.', v_service_id;
        END IF;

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
END;
$$;






------------------------------------------------------------
-- Scenario: 07_reservation_economic_lifecycle
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 07_reservation_economic_lifecycle
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_calculate_reservation_total.sql
------------------------------------------------------------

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
    v_accommodation     NUMERIC(16,6);
    v_services_subtotal NUMERIC(16,6);
BEGIN
    SELECT
        r.property_id,
        r.check_in_date,
        r.check_out_date
    INTO
        v_property_id,
        v_check_in_date,
        v_check_out_date
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    v_accommodation := calculate_booking_total(
        v_property_id,
        v_check_in_date,
        v_check_out_date
    )::NUMERIC(16,6);

    SELECT COALESCE(SUM(rs.quantity * rs.unit_price), 0)::NUMERIC(16,6)
    INTO v_services_subtotal
    FROM reservation_services AS rs
    WHERE rs.reservation_id = p_reservation_id;

    RETURN (v_accommodation + v_services_subtotal)::NUMERIC(16,6);
END;
$$;



------------------------------------------------------------
-- Source: 02_calculate_reservation_amount_paid.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION calculate_reservation_amount_paid(
    p_reservation_id BIGINT
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_amount_paid NUMERIC(16,6);
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM reservations AS r
        WHERE r.reservation_id = p_reservation_id
    ) THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    SELECT COALESCE(SUM(p.payment_amount), 0)::NUMERIC(16,6)
    INTO v_amount_paid
    FROM payments AS p
    WHERE p.reservation_id = p_reservation_id
      AND p.status = 'PAID';

    RETURN v_amount_paid::NUMERIC(16,6);
END;
$$;



------------------------------------------------------------
-- Source: 03_calculate_reservation_balance.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION calculate_reservation_balance(
    p_reservation_id BIGINT
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_reservation_total NUMERIC(16,6);
    v_amount_paid       NUMERIC(16,6);
BEGIN
    SELECT r.total_amount
    INTO v_reservation_total
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    v_amount_paid := calculate_reservation_amount_paid(
        p_reservation_id
    )::NUMERIC(16,6);

    RETURN (v_reservation_total - v_amount_paid)::NUMERIC(16,6);
END;
$$;



------------------------------------------------------------
-- Source: 04_replace_reservation_services.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION replace_reservation_services(
    p_reservation_id BIGINT,
    p_services       JSONB
)
RETURNS TABLE (
    reservation_id  BIGINT,
    reservation_total NUMERIC,
    amount_paid     NUMERIC,
    balance_due     NUMERIC
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status            VARCHAR(20);
    v_check_out_date    DATE;
    v_service           JSONB;
    v_service_id_value  NUMERIC;
    v_service_id        BIGINT;
    v_quantity_value    NUMERIC;
    v_quantity          INTEGER;
    v_unit_price        NUMERIC(14,6);
    v_is_active         BOOLEAN;
    v_seen_service_ids  BIGINT[] := ARRAY[]::BIGINT[];
    v_reservation_total NUMERIC(16,6);
    v_amount_paid       NUMERIC(16,6);
    v_balance_due       NUMERIC(16,6);
BEGIN
    SELECT r.status, r.check_out_date
    INTO v_status, v_check_out_date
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
            INTO v_unit_price, v_is_active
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
            INTO STRICT v_unit_price
            FROM services AS s
            WHERE s.service_id = v_service_id;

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



------------------------------------------------------------
-- Source: 05_remove_obsolete_service_wrappers.sql
------------------------------------------------------------

-- Scenarios 05 and 06 retain these names to show the evolution from ARRAY to
-- JSONB input. In the final API, service replacement has one canonical entry
-- point with explicit collection semantics and an economic-state result.
DROP FUNCTION IF EXISTS add_services_to_reservation(BIGINT, BIGINT[]);
DROP FUNCTION IF EXISTS add_services_to_reservation(BIGINT, JSONB);



------------------------------------------------------------
-- Source: 06_initialize_reservation.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id          BIGINT,
    p_property_id       BIGINT,
    p_check_in          DATE,
    p_check_out         DATE,
    p_created_by_user_id BIGINT,
    p_services          JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_total_amount   NUMERIC(16,6);
    v_reservation_id BIGINT;
    v_is_available   BOOLEAN;
BEGIN
    PERFORM validate_booking_dates(p_check_in, p_check_out);

    v_is_available := is_property_available(
        p_property_id,
        p_check_in,
        p_check_out
    );

    IF NOT v_is_available THEN
        RAISE EXCEPTION 'Property is not available for the selected dates.';
    END IF;

    PERFORM can_guest_book(p_guest_id);

    v_total_amount := calculate_booking_total(
        p_property_id,
        p_check_in,
        p_check_out
    )::NUMERIC(16,6);

    INSERT INTO reservations (
        guest_id,
        property_id,
        check_in_date,
        check_out_date,
        total_amount,
        status,
        created_by_user_id
    )
    VALUES (
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        v_total_amount,
        'PENDING',
        p_created_by_user_id
    )
    RETURNING reservation_id INTO v_reservation_id;

    IF p_services IS NOT NULL THEN
        PERFORM replace_reservation_services(v_reservation_id, p_services);
    END IF;

    RETURN v_reservation_id;
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id          BIGINT,
    p_property_id       BIGINT,
    p_check_in          DATE,
    p_check_out         DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        p_created_by_user_id,
        NULL::JSONB
    );
END;
$$;



------------------------------------------------------------
-- Source: 07_process_reservation_payment.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION process_reservation_payment(
    p_reservation_id BIGINT,
    p_payment_amount NUMERIC,
    p_payment_method VARCHAR(30)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_status         VARCHAR(20);
    v_balance_due    NUMERIC(16,6);
    v_payment_amount NUMERIC(16,6);
    v_payment_id     BIGINT;
BEGIN
    SELECT r.status
    INTO v_status
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    IF v_status = 'CANCELLED' THEN
        RAISE EXCEPTION 'Cancelled reservation % cannot receive payments.', p_reservation_id;
    END IF;

    IF COALESCE(p_payment_amount, 0) <= 0 THEN
        RAISE EXCEPTION 'Payment amount must be greater than zero.';
    END IF;

    IF NULLIF(BTRIM(p_payment_method), '') IS NULL THEN
        RAISE EXCEPTION 'Payment method cannot be blank.';
    END IF;

    v_payment_amount := p_payment_amount::NUMERIC(16,6);
    v_balance_due := calculate_reservation_balance(
        p_reservation_id
    )::NUMERIC(16,6);

    IF v_balance_due <= 0 THEN
        RAISE EXCEPTION 'Reservation % has no positive balance due.', p_reservation_id;
    END IF;

    -- The tolerance decides settlement only. Both operands retain six-decimal
    -- precision and are never rounded to cents before this comparison.
    IF ABS(v_balance_due - v_payment_amount) >= 0.01 THEN
        RAISE EXCEPTION 'Payment amount does not match the outstanding balance.';
    END IF;

    INSERT INTO payments (
        reservation_id,
        payment_amount,
        payment_method,
        status,
        payment_date
    )
    VALUES (
        p_reservation_id,
        v_payment_amount,
        BTRIM(p_payment_method),
        'PAID',
        CURRENT_TIMESTAMP
    )
    RETURNING payment_id INTO v_payment_id;

    IF v_status = 'PENDING' THEN
        PERFORM confirm_reservation(p_reservation_id);
    END IF;

    RETURN v_payment_id;
END;
$$;



------------------------------------------------------------
-- Source: 08_create_reservation.sql
------------------------------------------------------------

-- The eight-argument form is the canonical implementation. Payment is absent
-- only when both payment fields are NULL; incomplete payment input is rejected.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id          BIGINT,
    p_property_id       BIGINT,
    p_check_in          DATE,
    p_check_out         DATE,
    p_payment_amount    NUMERIC,
    p_payment_method    VARCHAR(30),
    p_created_by_user_id BIGINT,
    p_services          JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_reservation_id BIGINT;
BEGIN
    v_reservation_id := initialize_reservation(
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        p_created_by_user_id,
        p_services
    );

    IF p_payment_amount IS NULL AND p_payment_method IS NULL THEN
        RETURN v_reservation_id;
    END IF;

    IF p_payment_amount IS NULL OR p_payment_method IS NULL THEN
        RAISE EXCEPTION 'Payment amount and payment method must be supplied together.';
    END IF;

    PERFORM process_reservation_payment(
        v_reservation_id,
        p_payment_amount,
        p_payment_method
    );

    RETURN v_reservation_id;
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id          BIGINT,
    p_property_id       BIGINT,
    p_check_in          DATE,
    p_check_out         DATE,
    p_payment_amount    NUMERIC,
    p_payment_method    VARCHAR(30),
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        p_payment_amount,
        p_payment_method,
        p_created_by_user_id,
        NULL::JSONB
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id          BIGINT,
    p_property_id       BIGINT,
    p_check_in          DATE,
    p_check_out         DATE,
    p_created_by_user_id BIGINT,
    p_services          JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        NULL::NUMERIC,
        NULL::VARCHAR(30),
        p_created_by_user_id,
        p_services
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id          BIGINT,
    p_property_id       BIGINT,
    p_check_in          DATE,
    p_check_out         DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        p_created_by_user_id,
        NULL::JSONB
    );
END;
$$;

-- The former name described workflow rather than domain intent. Scenario 02
-- remains unchanged as history; only the final installed API removes it.
DROP FUNCTION IF EXISTS process_booking(
    BIGINT, BIGINT, DATE, DATE, NUMERIC, VARCHAR, BIGINT, JSONB
);
DROP FUNCTION IF EXISTS process_booking(
    BIGINT, BIGINT, DATE, DATE, NUMERIC, VARCHAR, BIGINT
);



------------------------------------------------------------
-- Source: 09_confirm_reservation.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION confirm_reservation(
    p_reservation_id BIGINT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_status    VARCHAR(20);
    v_balance   NUMERIC(16,6);
    c_tolerance CONSTANT NUMERIC := 0.01;
BEGIN
    SELECT r.status
    INTO v_status
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    IF v_status <> 'PENDING' THEN
        RAISE EXCEPTION 'Reservation must be PENDING.';
    END IF;

    v_balance := calculate_reservation_balance(
        p_reservation_id
    )::NUMERIC(16,6);

    IF ABS(v_balance) >= c_tolerance THEN
        RAISE EXCEPTION
            'Reservation % cannot be confirmed because its outstanding balance is not settled.',
            p_reservation_id;
    END IF;

    UPDATE reservations AS r
    SET status = 'CONFIRMED'
    WHERE r.reservation_id = p_reservation_id;
END;
$$;



------------------------------------------------------------
-- Source: 10_cancel_reservation.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION cancel_reservation(
    p_reservation_id BIGINT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_status         VARCHAR(20);
    v_check_out_date DATE;
BEGIN
    SELECT r.status, r.check_out_date
    INTO v_status, v_check_out_date
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    IF v_status = 'CANCELLED' THEN
        RAISE EXCEPTION 'Reservation is already cancelled.';
    END IF;

    IF v_status NOT IN ('PENDING', 'CONFIRMED') THEN
        RAISE EXCEPTION 'Reservation must be PENDING or CONFIRMED to be cancelled.';
    END IF;

    IF v_status = 'CONFIRMED' AND v_check_out_date < CURRENT_DATE THEN
        RAISE EXCEPTION
            'Confirmed reservation % cannot be cancelled because its check-out date % is in the past.',
            p_reservation_id,
            v_check_out_date;
    END IF;

    UPDATE reservations AS r
    SET status = 'CANCELLED'
    WHERE r.reservation_id = p_reservation_id;
END;
$$;






------------------------------------------------------------
-- Scenario: 08_currencies_and_partial_payments
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 08_currencies_and_partial_payments
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_base_currency_reporting.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION calculate_reservation_potential_value_in_base_currency(
    p_reservation_id BIGINT
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_value NUMERIC(16,6);
BEGIN
    SELECT (r.total_amount * r.exchange_rate)::NUMERIC(16,6)
    INTO v_value
    FROM reservations AS r
    WHERE r.reservation_id = p_reservation_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    RETURN v_value;
END;
$$;

CREATE OR REPLACE FUNCTION calculate_reservation_collected_value_in_base_currency(
    p_reservation_id BIGINT
)
RETURNS NUMERIC
LANGUAGE plpgsql
AS $$
DECLARE
    v_value NUMERIC(16,6);
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM reservations AS r
        WHERE r.reservation_id = p_reservation_id
    ) THEN
        RAISE EXCEPTION 'Reservation % not found.', p_reservation_id;
    END IF;

    SELECT COALESCE(SUM(p.payment_amount * p.exchange_rate), 0)::NUMERIC(16,6)
    INTO v_value
    FROM payments AS p
    WHERE p.reservation_id = p_reservation_id
      AND p.status = 'PAID';

    RETURN v_value;
END;
$$;



------------------------------------------------------------
-- Source: 02_initialize_reservation.sql
------------------------------------------------------------

-- The eight-argument form owns reservation creation. Compatibility overloads
-- delegate using the configured base currency at rate 1.
CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_created_by_user_id BIGINT,
    p_services           JSONB,
    p_currency_code      VARCHAR(3),
    p_exchange_rate      NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_total_amount   NUMERIC(16,6);
    v_reservation_id BIGINT;
    v_is_available   BOOLEAN;
    v_currency_code  VARCHAR(3);
BEGIN
    v_currency_code := validate_currency_exchange_rate(
        p_currency_code,
        p_exchange_rate
    );

    PERFORM validate_booking_dates(p_check_in, p_check_out);

    v_is_available := is_property_available(
        p_property_id,
        p_check_in,
        p_check_out
    );

    IF NOT v_is_available THEN
        RAISE EXCEPTION 'Property is not available for the selected dates.';
    END IF;

    PERFORM can_guest_book(p_guest_id);

    v_total_amount := calculate_booking_total(
        p_property_id,
        p_check_in,
        p_check_out
    )::NUMERIC(16,6);

    INSERT INTO reservations (
        guest_id,
        property_id,
        check_in_date,
        check_out_date,
        total_amount,
        status,
        created_by_user_id,
        currency_code,
        exchange_rate
    )
    VALUES (
        p_guest_id,
        p_property_id,
        p_check_in,
        p_check_out,
        v_total_amount,
        'PENDING',
        p_created_by_user_id,
        v_currency_code,
        p_exchange_rate::NUMERIC(20,10)
    )
    RETURNING reservation_id INTO v_reservation_id;

    IF p_services IS NOT NULL THEN
        PERFORM replace_reservation_services(v_reservation_id, p_services);
    END IF;

    RETURN v_reservation_id;
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_created_by_user_id BIGINT,
    p_currency_code      VARCHAR(3),
    p_exchange_rate      NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_created_by_user_id, NULL::JSONB, p_currency_code, p_exchange_rate
    );
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_created_by_user_id BIGINT,
    p_services           JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_created_by_user_id, p_services,
        get_setting('base_currency_code')::VARCHAR(3), 1::NUMERIC
    );
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_created_by_user_id, NULL::JSONB
    );
END;
$$;



------------------------------------------------------------
-- Source: 03_process_reservation_payment.sql
------------------------------------------------------------

CREATE OR REPLACE FUNCTION process_reservation_payment(
    p_reservation_id BIGINT,
    p_payment_amount NUMERIC,
    p_payment_method VARCHAR(30),
    p_exchange_rate  NUMERIC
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

    -- A difference smaller than the existing tolerance is accepted as final
    -- settlement. Partial payments below the balance are always valid.
    IF v_payment_amount - v_balance_due >= c_tolerance THEN
        RAISE EXCEPTION 'Payment amount exceeds the outstanding balance.';
    END IF;

    INSERT INTO payments (
        reservation_id,
        payment_amount,
        exchange_rate,
        payment_method,
        status,
        payment_date
    )
    VALUES (
        p_reservation_id,
        v_payment_amount,
        p_exchange_rate::NUMERIC(20,10),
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

-- Compatibility is unambiguous only for base-currency reservations, whose
-- rate is necessarily 1. Foreign-currency payments must supply a fresh rate.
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
        RAISE EXCEPTION 'An exchange rate is required for a foreign-currency payment.';
    END IF;

    RETURN process_reservation_payment(
        p_reservation_id, p_payment_amount, p_payment_method, 1::NUMERIC
    );
END;
$$;



------------------------------------------------------------
-- Source: 04_create_reservation.sql
------------------------------------------------------------

-- Canonical creation accepts independent reservation-time and payment-time
-- rate snapshots. All overloads delegate here or to another delegating form.
-- Remove the short-lived seven-argument explicit-currency overload. Its
-- BIGINT/VARCHAR/NUMERIC suffix conflicts with the legacy paid overload's
-- NUMERIC/VARCHAR/BIGINT suffix when callers use integer literals.
DROP FUNCTION IF EXISTS create_reservation(
    BIGINT, BIGINT, DATE, DATE, BIGINT, VARCHAR, NUMERIC
);

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id                  BIGINT,
    p_property_id               BIGINT,
    p_check_in                  DATE,
    p_check_out                 DATE,
    p_payment_amount            NUMERIC,
    p_payment_method            VARCHAR(30),
    p_created_by_user_id        BIGINT,
    p_services                  JSONB,
    p_currency_code             VARCHAR(3),
    p_reservation_exchange_rate NUMERIC,
    p_payment_exchange_rate     NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_reservation_id BIGINT;
BEGIN
    v_reservation_id := initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_created_by_user_id, p_services, p_currency_code,
        p_reservation_exchange_rate
    );

    IF p_payment_amount IS NULL
       AND p_payment_method IS NULL
       AND p_payment_exchange_rate IS NULL THEN
        RETURN v_reservation_id;
    END IF;

    IF p_payment_amount IS NULL
       OR p_payment_method IS NULL
       OR p_payment_exchange_rate IS NULL THEN
        RAISE EXCEPTION 'Payment amount, payment method, and payment exchange rate must be supplied together.';
    END IF;

    PERFORM process_reservation_payment(
        v_reservation_id,
        p_payment_amount,
        p_payment_method,
        p_payment_exchange_rate
    );

    RETURN v_reservation_id;
END;
$$;

-- Explicit-currency paid creation without services.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id                  BIGINT,
    p_property_id               BIGINT,
    p_check_in                  DATE,
    p_check_out                 DATE,
    p_payment_amount            NUMERIC,
    p_payment_method            VARCHAR(30),
    p_created_by_user_id        BIGINT,
    p_currency_code             VARCHAR(3),
    p_reservation_exchange_rate NUMERIC,
    p_payment_exchange_rate     NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_payment_amount, p_payment_method, p_created_by_user_id,
        NULL::JSONB, p_currency_code, p_reservation_exchange_rate,
        p_payment_exchange_rate
    );
END;
$$;

-- Explicit-currency unpaid creation. Pass NULL::JSONB to omit services while
-- retaining an unambiguous eight-argument call.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id                  BIGINT,
    p_property_id               BIGINT,
    p_check_in                  DATE,
    p_check_out                 DATE,
    p_created_by_user_id        BIGINT,
    p_services                  JSONB,
    p_currency_code             VARCHAR(3),
    p_reservation_exchange_rate NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        NULL::NUMERIC, NULL::VARCHAR(30), p_created_by_user_id,
        p_services, p_currency_code, p_reservation_exchange_rate, NULL::NUMERIC
    );
END;
$$;

-- Existing call shapes remain base-currency convenience overloads.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_payment_amount     NUMERIC,
    p_payment_method     VARCHAR(30),
    p_created_by_user_id BIGINT,
    p_services           JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_payment_amount, p_payment_method, p_created_by_user_id, p_services,
        get_setting('base_currency_code')::VARCHAR(3), 1::NUMERIC,
        CASE WHEN p_payment_amount IS NULL AND p_payment_method IS NULL
             THEN NULL::NUMERIC ELSE 1::NUMERIC END
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_payment_amount     NUMERIC,
    p_payment_method     VARCHAR(30),
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_payment_amount, p_payment_method, p_created_by_user_id, NULL::JSONB
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_created_by_user_id BIGINT,
    p_services           JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_created_by_user_id, p_services,
        get_setting('base_currency_code')::VARCHAR(3), 1::NUMERIC
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id           BIGINT,
    p_property_id        BIGINT,
    p_check_in           DATE,
    p_check_out          DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_created_by_user_id, NULL::JSONB
    );
END;
$$;






------------------------------------------------------------
-- Scenario: 09_property_capacity
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 09_property_capacity
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 01_is_property_available.sql
------------------------------------------------------------

-- The four-argument form is the canonical implementation. The historical
-- three-argument form delegates with the compatibility occupancy of one.
CREATE OR REPLACE FUNCTION is_property_available(
    p_property_id    BIGINT,
    p_check_in_date  DATE,
    p_check_out_date DATE,
    p_guests_count   INTEGER
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_conflict_exists   BOOLEAN := FALSE;
    v_nights_quantity  INTEGER;
    v_property_is_active BOOLEAN;
    v_max_guests       INTEGER;
BEGIN
    IF p_guests_count IS NULL OR p_guests_count <= 0 THEN
        RAISE EXCEPTION 'Guest count must be greater than zero.';
    END IF;

    v_nights_quantity := p_check_out_date - p_check_in_date;

    IF v_nights_quantity <= 0 THEN
        RAISE EXCEPTION 'dates are incorrect.';
    END IF;

    SELECT p.is_active, p.max_guests
    INTO v_property_is_active, v_max_guests
    FROM properties AS p
    WHERE p.property_id = p_property_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Property % not found.', p_property_id;
    END IF;

    IF NOT v_property_is_active OR p_guests_count > v_max_guests THEN
        RETURN FALSE;
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM reservations AS r
        WHERE r.check_in_date < p_check_out_date
          AND r.check_out_date > p_check_in_date
          AND r.property_id = p_property_id
          AND r.status IN ('PENDING', 'CONFIRMED')
    )
    INTO v_conflict_exists;

    RETURN NOT v_conflict_exists;
END;
$$;

CREATE OR REPLACE FUNCTION is_property_available(
    p_property_id    BIGINT,
    p_check_in_date  DATE,
    p_check_out_date DATE
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN is_property_available(
        p_property_id,
        p_check_in_date,
        p_check_out_date,
        1
    );
END;
$$;



------------------------------------------------------------
-- Source: 02_enforce_reservation_capacity.sql
------------------------------------------------------------

-- Table checks reject non-positive values. This trigger also protects direct
-- reservation writes from exceeding the property's current capacity.
CREATE OR REPLACE FUNCTION enforce_reservation_capacity()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_max_guests INTEGER;
BEGIN
    SELECT p.max_guests
    INTO v_max_guests
    FROM properties AS p
    WHERE p.property_id = NEW.property_id
    FOR SHARE;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    IF NEW.guests_count > v_max_guests THEN
        RAISE EXCEPTION
            'Guest count % exceeds maximum capacity % for property %.',
            NEW.guests_count,
            v_max_guests,
            NEW.property_id;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_reservations_enforce_capacity ON reservations;

CREATE TRIGGER trg_reservations_enforce_capacity
BEFORE INSERT OR UPDATE OF property_id, guests_count ON reservations
FOR EACH ROW
EXECUTE FUNCTION enforce_reservation_capacity();



------------------------------------------------------------
-- Source: 03_create_property.sql
------------------------------------------------------------

-- The two-argument form accepts capacity explicitly. The original composite
-- overload remains operational and creates a one-guest property.
CREATE OR REPLACE FUNCTION create_property(
    p_property property_request,
    p_max_guests INTEGER
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_property_id BIGINT;
BEGIN
    IF p_max_guests IS NULL OR p_max_guests <= 0 THEN
        RAISE EXCEPTION 'Maximum guest capacity must be greater than zero.';
    END IF;

    INSERT INTO properties (
        property_name,
        nightly_rate,
        max_guests,
        is_active,
        property_type,
        property_code,
        metadata
    )
    VALUES (
        p_property.property_name,
        p_property.nightly_rate,
        p_max_guests,
        COALESCE(p_property.is_active, TRUE),
        p_property.property_type,
        p_property.property_code,
        p_property.metadata
    )
    RETURNING property_id
    INTO v_property_id;

    RETURN v_property_id;
END;
$$;

CREATE OR REPLACE FUNCTION create_property(
    p_property property_request
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN create_property(p_property, 1);
END;
$$;



------------------------------------------------------------
-- Source: 04_initialize_reservation.sql
------------------------------------------------------------

-- The nine-argument form owns reservation initialization. Every compatibility
-- overload delegates here, using one guest when occupancy is omitted.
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
DECLARE
    v_total_amount   NUMERIC(16,6);
    v_reservation_id BIGINT;
    v_is_available   BOOLEAN;
    v_currency_code  VARCHAR(3);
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

    v_total_amount := calculate_booking_total(
        p_property_id,
        p_check_in,
        p_check_out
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
        exchange_rate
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
        p_exchange_rate::NUMERIC(20,10)
    )
    RETURNING reservation_id INTO v_reservation_id;

    IF p_services IS NOT NULL THEN
        PERFORM replace_reservation_services(v_reservation_id, p_services);
    END IF;

    RETURN v_reservation_id;
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER, p_created_by_user_id BIGINT,
    p_currency_code VARCHAR(3), p_exchange_rate NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, NULL::JSONB,
        p_currency_code, p_exchange_rate
    );
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER, p_created_by_user_id BIGINT, p_services JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, p_services,
        get_setting('base_currency_code')::VARCHAR(3), 1::NUMERIC
    );
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER, p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, NULL::JSONB
    );
END;
$$;

-- Legacy currency/service forms.
CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_created_by_user_id BIGINT, p_services JSONB,
    p_currency_code VARCHAR(3), p_exchange_rate NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        1, p_created_by_user_id, p_services, p_currency_code, p_exchange_rate
    );
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_created_by_user_id BIGINT,
    p_currency_code VARCHAR(3), p_exchange_rate NUMERIC
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        1, p_created_by_user_id, NULL::JSONB, p_currency_code, p_exchange_rate
    );
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_created_by_user_id BIGINT, p_services JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        1, p_created_by_user_id, p_services
    );
END;
$$;

CREATE OR REPLACE FUNCTION initialize_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN initialize_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        1, p_created_by_user_id
    );
END;
$$;



------------------------------------------------------------
-- Source: 05_create_reservation.sql
------------------------------------------------------------

-- The twelve-argument form owns public creation. It keeps the existing
-- reservation/payment snapshots independent and adds only occupancy.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER,
    p_payment_amount NUMERIC, p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT, p_services JSONB,
    p_currency_code VARCHAR(3),
    p_reservation_exchange_rate NUMERIC,
    p_payment_exchange_rate NUMERIC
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
        p_currency_code, p_reservation_exchange_rate
    );

    IF p_payment_amount IS NULL
       AND p_payment_method IS NULL
       AND p_payment_exchange_rate IS NULL THEN
        RETURN v_reservation_id;
    END IF;

    IF p_payment_amount IS NULL
       OR p_payment_method IS NULL
       OR p_payment_exchange_rate IS NULL THEN
        RAISE EXCEPTION 'Payment amount, payment method, and payment exchange rate must be supplied together.';
    END IF;

    PERFORM process_reservation_payment(
        v_reservation_id,
        p_payment_amount,
        p_payment_method,
        p_payment_exchange_rate
    );

    RETURN v_reservation_id;
END;
$$;

-- Guest-aware explicit-currency paid creation without services.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER,
    p_payment_amount NUMERIC, p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT, p_currency_code VARCHAR(3),
    p_reservation_exchange_rate NUMERIC, p_payment_exchange_rate NUMERIC
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, p_guests_count,
        p_payment_amount, p_payment_method, p_created_by_user_id, NULL::JSONB,
        p_currency_code, p_reservation_exchange_rate, p_payment_exchange_rate
    );
END;
$$;

-- Guest-aware explicit-currency unpaid creation.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER, p_created_by_user_id BIGINT, p_services JSONB,
    p_currency_code VARCHAR(3), p_reservation_exchange_rate NUMERIC
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, p_guests_count,
        NULL::NUMERIC, NULL::VARCHAR(30), p_created_by_user_id, p_services,
        p_currency_code, p_reservation_exchange_rate, NULL::NUMERIC
    );
END;
$$;

-- Guest-aware base-currency convenience forms.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER,
    p_payment_amount NUMERIC, p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT, p_services JSONB
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, p_guests_count,
        p_payment_amount, p_payment_method, p_created_by_user_id, p_services,
        get_setting('base_currency_code')::VARCHAR(3), 1::NUMERIC,
        CASE WHEN p_payment_amount IS NULL AND p_payment_method IS NULL
             THEN NULL::NUMERIC ELSE 1::NUMERIC END
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER,
    p_payment_amount NUMERIC, p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, p_guests_count,
        p_payment_amount, p_payment_method, p_created_by_user_id, NULL::JSONB
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER, p_created_by_user_id BIGINT, p_services JSONB
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, p_guests_count,
        p_created_by_user_id, p_services,
        get_setting('base_currency_code')::VARCHAR(3), 1::NUMERIC
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_guests_count INTEGER, p_created_by_user_id BIGINT
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        p_guests_count, p_created_by_user_id, NULL::JSONB
    );
END;
$$;

-- All pre-capacity call shapes remain available and delegate with one guest.
CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_payment_amount NUMERIC, p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT, p_services JSONB,
    p_currency_code VARCHAR(3), p_reservation_exchange_rate NUMERIC,
    p_payment_exchange_rate NUMERIC
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, 1,
        p_payment_amount, p_payment_method, p_created_by_user_id, p_services,
        p_currency_code, p_reservation_exchange_rate, p_payment_exchange_rate
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_payment_amount NUMERIC, p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT, p_currency_code VARCHAR(3),
    p_reservation_exchange_rate NUMERIC, p_payment_exchange_rate NUMERIC
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, 1,
        p_payment_amount, p_payment_method, p_created_by_user_id, NULL::JSONB,
        p_currency_code, p_reservation_exchange_rate, p_payment_exchange_rate
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_created_by_user_id BIGINT, p_services JSONB,
    p_currency_code VARCHAR(3), p_reservation_exchange_rate NUMERIC
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, 1,
        p_created_by_user_id, p_services,
        p_currency_code, p_reservation_exchange_rate
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_payment_amount NUMERIC, p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT, p_services JSONB
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, 1,
        p_payment_amount, p_payment_method, p_created_by_user_id, p_services
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_payment_amount NUMERIC, p_payment_method VARCHAR(30),
    p_created_by_user_id BIGINT
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out, 1,
        p_payment_amount, p_payment_method, p_created_by_user_id, NULL::JSONB
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_created_by_user_id BIGINT, p_services JSONB
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        1, p_created_by_user_id, p_services
    );
END;
$$;

CREATE OR REPLACE FUNCTION create_reservation(
    p_guest_id BIGINT, p_property_id BIGINT, p_check_in DATE, p_check_out DATE,
    p_created_by_user_id BIGINT
)
RETURNS BIGINT LANGUAGE plpgsql AS $$
BEGIN
    RETURN create_reservation(
        p_guest_id, p_property_id, p_check_in, p_check_out,
        1, p_created_by_user_id
    );
END;
$$;






------------------------------------------------------------
-- Scenario: 10_exchange_rates_and_currency_conversion
------------------------------------------------------------

------------------------------------------------------------
-- PostgreSQL Development Lab
-- Scenario: 10_exchange_rates_and_currency_conversion
--
-- AUTO-GENERATED FILE
-- DO NOT EDIT MANUALLY
------------------------------------------------------------

------------------------------------------------------------
-- Source: 00_snapshot_validation.sql
------------------------------------------------------------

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




------------------------------------------------------------
-- Source: 01_exchange_rate_operations.sql
------------------------------------------------------------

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




------------------------------------------------------------
-- Source: 02_currency_conversion.sql
------------------------------------------------------------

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




------------------------------------------------------------
-- Source: 03_reservation_totals_and_services.sql
------------------------------------------------------------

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




------------------------------------------------------------
-- Source: 04_initialize_reservation.sql
------------------------------------------------------------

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




------------------------------------------------------------
-- Source: 05_process_reservation_payment.sql
------------------------------------------------------------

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




------------------------------------------------------------
-- Source: 06_create_reservation.sql
------------------------------------------------------------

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
