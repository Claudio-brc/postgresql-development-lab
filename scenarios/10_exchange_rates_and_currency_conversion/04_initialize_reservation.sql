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

