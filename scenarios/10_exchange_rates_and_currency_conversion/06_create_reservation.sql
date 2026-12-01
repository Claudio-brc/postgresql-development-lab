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

