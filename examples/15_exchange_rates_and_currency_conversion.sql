-- Run after installing the consolidated schema. All generated rows roll back.

BEGIN;

DO $$
DECLARE
    v_user_id                 BIGINT;
    v_guest_id                BIGINT;
    v_payment_guest_id        BIGINT;
    v_property_id             BIGINT;
    v_service_id              BIGINT;
    v_blue_old_id             BIGINT;
    v_blue_id                 BIGINT;
    v_duplicate_id            BIGINT;
    v_mep_id                  BIGINT;
    v_base_reservation_id     BIGINT;
    v_foreign_reservation_id  BIGINT;
    v_default_reservation_id  BIGINT;
    v_unpaid_12_id             BIGINT;
    v_default_payment_id       BIGINT;
    v_explicit_payment_id      BIGINT;
    v_base_payment_id          BIGINT;
    v_first_payment_id        BIGINT;
    v_second_payment_id       BIGINT;
    v_rejected                BOOLEAN;
    v_rate_count              BIGINT;
    v_reservation_count       BIGINT;
    v_value                   NUMERIC;
BEGIN
    INSERT INTO users (user_code, email, password_hash, full_name)
    VALUES (
        'REQ007-TEST', 'req007-user@example.test',
        '$test-only$not-a-real-password-hash', 'REQ-007 Test User'
    ) RETURNING user_id INTO v_user_id;

    INSERT INTO guests (full_name, email)
    VALUES ('REQ-007 Test Guest', 'req007-guest@example.test')
    RETURNING guest_id INTO v_guest_id;

    INSERT INTO guests (full_name, email)
    VALUES ('REQ-007 Payment Test Guest', 'req007-payment-guest@example.test')
    RETURNING guest_id INTO v_payment_guest_id;

    INSERT INTO properties (
        property_name, property_type, nightly_rate, max_guests
    ) VALUES (
        'REQ-007 Test Property', 'ROOM', 450000.000000, 2
    ) RETURNING property_id INTO v_property_id;

    INSERT INTO services (service_name, price)
    VALUES ('REQ-007 Test Service', 15000.000000)
    RETURNING service_id INTO v_service_id;

    v_blue_old_id := register_exchange_rate(
        'USD', 'ARS', 'BLUE', 1400, 'EXTERNAL', 'TEST_PROVIDER',
        TIMESTAMPTZ '2026-11-30 10:00:00-03',
        TIMESTAMPTZ '2026-11-30 10:01:00-03'
    );
    v_blue_id := register_exchange_rate(
        'usd', 'ars', 'blue', 1500, 'EXTERNAL', 'TEST_PROVIDER',
        TIMESTAMPTZ '2026-12-01 10:00:00-03',
        TIMESTAMPTZ '2026-12-01 10:01:00-03'
    );
    v_mep_id := register_exchange_rate(
        'USD', 'ARS', 'MEP', 1200, 'MANUAL', 'TEST_OPERATOR',
        TIMESTAMPTZ '2026-12-01 09:00:00-03',
        TIMESTAMPTZ '2026-12-01 09:02:00-03'
    );

    IF v_blue_old_id = v_blue_id OR v_blue_id = v_mep_id THEN
        RAISE EXCEPTION 'Historical or market-separated rates were not preserved';
    END IF;

    SELECT COUNT(*) INTO v_rate_count FROM exchange_rates;
    v_duplicate_id := register_exchange_rate(
        'USD', 'ARS', 'BLUE', 1500, 'EXTERNAL', 'TEST_PROVIDER',
        TIMESTAMPTZ '2026-12-01 10:00:00-03',
        TIMESTAMPTZ '2026-12-01 11:00:00-03'
    );
    IF v_duplicate_id <> v_blue_id
       OR (SELECT COUNT(*) FROM exchange_rates) <> v_rate_count THEN
        RAISE EXCEPTION 'A duplicate external observation was stored again';
    END IF;

    v_rejected := FALSE;
    BEGIN
        UPDATE exchange_rates
        SET exchange_rate = 1501
        WHERE exchange_rate_id = v_blue_id;
    EXCEPTION WHEN raise_exception THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Historical exchange-rate observation was mutable';
    END IF;

    IF (SELECT exchange_rate FROM get_latest_exchange_rate(
            'USD', 'ARS', 'BLUE'
        )) <> 1500
       OR (SELECT exchange_rate FROM get_latest_exchange_rate(
            'USD', 'ARS', 'MEP'
        )) <> 1200
       OR (SELECT COUNT(*) FROM get_exchange_rate_history(
            'USD', 'ARS', 'BLUE'
        )) <> 2 THEN
        RAISE EXCEPTION 'Latest/history lookup or market separation is incorrect';
    END IF;

    IF (SELECT exchange_rate FROM resolve_exchange_rate('ARS')) <> 1
       OR (SELECT market FROM resolve_exchange_rate('ARS')) <> 'BASE' THEN
        RAISE EXCEPTION 'Base-currency resolution did not return rate 1';
    END IF;

    SELECT converted_amount INTO v_value
    FROM convert_base_amount_using_latest_rate(450000, 'USD', 'BLUE');
    IF v_value <> 300.000000
       OR convert_base_amount(450000, 'USD', 1200) <> 375.000000
       OR convert_base_amount(10, 'USD', 3) <> 3.333333
       OR convert_base_amount(123.456789, 'ARS', 1) <> 123.456789 THEN
        RAISE EXCEPTION 'Currency conversion or six-decimal rounding is incorrect';
    END IF;

    v_rejected := FALSE;
    BEGIN
        PERFORM register_exchange_rate(
            'US', 'ARS', 'BLUE', 1, 'MANUAL', 'TEST', CURRENT_TIMESTAMP
        );
    EXCEPTION WHEN raise_exception THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Invalid currency code was accepted';
    END IF;

    v_rejected := FALSE;
    BEGIN
        PERFORM register_exchange_rate(
            'USD', 'ARS', 'BLUE', 0, 'MANUAL', 'TEST', CURRENT_TIMESTAMP
        );
    EXCEPTION WHEN raise_exception THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Non-positive exchange rate was accepted';
    END IF;

    INSERT INTO exchange_rate_markets (
        source_currency_code, target_currency_code, market
    ) VALUES ('USD', 'ARS', 'EMPTY');
    v_rejected := FALSE;
    BEGIN
        PERFORM * FROM get_latest_exchange_rate('USD', 'ARS', 'EMPTY');
    EXCEPTION WHEN raise_exception THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Missing exchange rate did not raise an exception';
    END IF;

    v_base_reservation_id := create_reservation(
        v_guest_id, v_property_id,
        CURRENT_DATE + 100, CURRENT_DATE + 101,
        2, v_user_id
    );
    IF NOT EXISTS (
        SELECT 1 FROM reservations
        WHERE reservation_id = v_base_reservation_id
          AND total_amount = 450000.000000
          AND currency_code = 'ARS'
          AND exchange_rate = 1
          AND exchange_rate_id IS NULL
          AND guests_count = 2
    ) THEN
        RAISE EXCEPTION 'Base-currency reservation changed unexpectedly';
    END IF;

    v_foreign_reservation_id := create_reservation(
        v_guest_id, v_property_id,
        CURRENT_DATE + 200, CURRENT_DATE + 201,
        2, v_user_id,
        jsonb_build_array(jsonb_build_object(
            'service_id', v_service_id, 'quantity', 1
        )),
        'USD', 'BLUE'
    );

    IF NOT EXISTS (
        SELECT 1
        FROM reservations AS r
        JOIN reservation_services AS rs USING (reservation_id)
        WHERE r.reservation_id = v_foreign_reservation_id
          AND r.total_amount = 310.000000
          AND r.currency_code = 'USD'
          AND r.exchange_rate = 1500
          AND r.exchange_rate_id = v_blue_id
          AND rs.unit_price = 10.000000
          AND rs.quantity = 1
    ) THEN
        RAISE EXCEPTION 'Foreign reservation or service conversion is incorrect';
    END IF;

    PERFORM replace_reservation_services(
        v_foreign_reservation_id,
        jsonb_build_array(jsonb_build_object(
            'service_id', v_service_id, 'quantity', 2
        ))
    );
    IF (SELECT total_amount FROM reservations
        WHERE reservation_id = v_foreign_reservation_id) <> 320.000000
       OR calculate_reservation_total(v_foreign_reservation_id) <> 320.000000 THEN
        RAISE EXCEPTION 'Foreign service replacement mixed currencies';
    END IF;

    UPDATE app_settings
    SET setting_value = 'BLUE'
    WHERE setting_key = 'usd_exchange_rate_market';
    v_default_reservation_id := create_reservation(
        v_guest_id, v_property_id,
        CURRENT_DATE + 300, CURRENT_DATE + 301,
        1, v_user_id, 'USD'
    );
    IF (SELECT exchange_rate_id FROM reservations
        WHERE reservation_id = v_default_reservation_id) <> v_blue_id THEN
        RAISE EXCEPTION 'Configured default USD market was not used';
    END IF;

    -- The canonical 12-argument form accepts an entirely omitted payment.
    v_unpaid_12_id := create_reservation(
        v_payment_guest_id, v_property_id,
        CURRENT_DATE + 310, CURRENT_DATE + 311,
        1, NULL::NUMERIC, NULL::VARCHAR(30), v_user_id, NULL::JSONB,
        'USD'::VARCHAR(3), 'MEP'::VARCHAR(30), NULL::VARCHAR(30)
    );
    IF (SELECT status FROM reservations
        WHERE reservation_id = v_unpaid_12_id) <> 'PENDING'
       OR (SELECT exchange_rate_id FROM reservations
           WHERE reservation_id = v_unpaid_12_id) <> v_mep_id
       OR EXISTS (
            SELECT 1 FROM payments WHERE reservation_id = v_unpaid_12_id
       ) THEN
        RAISE EXCEPTION 'Canonical creation without an initial payment is incorrect';
    END IF;

    -- NULL payment market uses the configured BLUE default independently of
    -- the reservation's explicit MEP market.
    v_default_payment_id := create_reservation(
        v_payment_guest_id, v_property_id,
        CURRENT_DATE + 320, CURRENT_DATE + 321,
        1, 375.000000, 'DEFAULT_PAYMENT_MARKET', v_user_id, NULL::JSONB,
        'USD'::VARCHAR(3), 'MEP'::VARCHAR(30), NULL::VARCHAR(30)
    );
    IF NOT EXISTS (
        SELECT 1
        FROM reservations AS r
        JOIN payments AS p USING (reservation_id)
        WHERE r.reservation_id = v_default_payment_id
          AND r.exchange_rate_id = v_mep_id
          AND r.total_amount = 375.000000
          AND r.status = 'CONFIRMED'
          AND p.exchange_rate_id = v_blue_id
          AND p.exchange_rate = 1500
    ) THEN
        RAISE EXCEPTION 'NULL payment market did not use the configured default independently';
    END IF;

    -- An explicit payment market overrides the configured BLUE default.
    v_explicit_payment_id := create_reservation(
        v_payment_guest_id, v_property_id,
        CURRENT_DATE + 330, CURRENT_DATE + 331,
        1, 300.000000, 'EXPLICIT_PAYMENT_MARKET', v_user_id, NULL::JSONB,
        'USD'::VARCHAR(3), 'BLUE'::VARCHAR(30), 'MEP'::VARCHAR(30)
    );
    IF NOT EXISTS (
        SELECT 1
        FROM reservations AS r
        JOIN payments AS p USING (reservation_id)
        WHERE r.reservation_id = v_explicit_payment_id
          AND r.exchange_rate_id = v_blue_id
          AND r.status = 'CONFIRMED'
          AND p.exchange_rate_id = v_mep_id
          AND p.exchange_rate = 1200
    ) THEN
        RAISE EXCEPTION 'Explicit payment market did not override the configured default';
    END IF;

    -- Base-currency initial payments need no market and retain rate 1.
    v_base_payment_id := create_reservation(
        v_payment_guest_id, v_property_id,
        CURRENT_DATE + 340, CURRENT_DATE + 341,
        1, 450000.000000, 'BASE_PAYMENT', v_user_id, NULL::JSONB,
        'ARS'::VARCHAR(3), NULL::VARCHAR(30), NULL::VARCHAR(30)
    );
    IF NOT EXISTS (
        SELECT 1
        FROM reservations AS r
        JOIN payments AS p USING (reservation_id)
        WHERE r.reservation_id = v_base_payment_id
          AND r.currency_code = 'ARS'
          AND r.exchange_rate = 1
          AND r.exchange_rate_id IS NULL
          AND r.status = 'CONFIRMED'
          AND p.exchange_rate = 1
          AND p.exchange_rate_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Base-currency initial payment with NULL market is incorrect';
    END IF;

    SELECT COUNT(*) INTO v_reservation_count FROM reservations;

    v_rejected := FALSE;
    BEGIN
        PERFORM create_reservation(
            v_payment_guest_id, v_property_id,
            CURRENT_DATE + 350, CURRENT_DATE + 351,
            1, 1::NUMERIC, NULL::VARCHAR(30), v_user_id, NULL::JSONB,
            'USD'::VARCHAR(3), 'BLUE'::VARCHAR(30), NULL::VARCHAR(30)
        );
    EXCEPTION WHEN raise_exception THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Payment amount without method was accepted';
    END IF;

    v_rejected := FALSE;
    BEGIN
        PERFORM create_reservation(
            v_payment_guest_id, v_property_id,
            CURRENT_DATE + 360, CURRENT_DATE + 361,
            1, NULL::NUMERIC, 'METHOD_ONLY', v_user_id, NULL::JSONB,
            'USD'::VARCHAR(3), 'BLUE'::VARCHAR(30), NULL::VARCHAR(30)
        );
    EXCEPTION WHEN raise_exception THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Payment method without amount was accepted';
    END IF;

    v_rejected := FALSE;
    BEGIN
        PERFORM create_reservation(
            v_payment_guest_id, v_property_id,
            CURRENT_DATE + 370, CURRENT_DATE + 371,
            1, NULL::NUMERIC, NULL::VARCHAR(30), v_user_id, NULL::JSONB,
            'USD'::VARCHAR(3), 'BLUE'::VARCHAR(30), 'MEP'::VARCHAR(30)
        );
    EXCEPTION WHEN raise_exception THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected
       OR (SELECT COUNT(*) FROM reservations) <> v_reservation_count THEN
        RAISE EXCEPTION 'Invalid initial-payment input was not rejected atomically';
    END IF;

    v_first_payment_id := process_reservation_payment(
        v_foreign_reservation_id, 100, 'TEST_PARTIAL', 'MEP'
    );
    v_second_payment_id := process_reservation_payment(
        v_foreign_reservation_id, 220, 'TEST_SETTLEMENT', 'BLUE'
    );

    IF NOT EXISTS (
        SELECT 1 FROM payments
        WHERE payment_id = v_first_payment_id
          AND payment_amount = 100.000000
          AND exchange_rate = 1200
          AND exchange_rate_id = v_mep_id
    ) OR NOT EXISTS (
        SELECT 1 FROM payments
        WHERE payment_id = v_second_payment_id
          AND payment_amount = 220.000000
          AND exchange_rate = 1500
          AND exchange_rate_id = v_blue_id
    ) THEN
        RAISE EXCEPTION 'Independent payment exchange-rate snapshots are incorrect';
    END IF;

    IF calculate_reservation_balance(v_foreign_reservation_id) <> 0.000000
       OR (SELECT status FROM reservations
           WHERE reservation_id = v_foreign_reservation_id) <> 'CONFIRMED'
       OR calculate_reservation_potential_value_in_base_currency(
            v_foreign_reservation_id
          ) <> 480000.000000
       OR calculate_reservation_collected_value_in_base_currency(
            v_foreign_reservation_id
          ) <> 450000.000000 THEN
        RAISE EXCEPTION 'Settlement or base-currency reporting is inconsistent';
    END IF;

    IF is_property_available(
        v_property_id, CURRENT_DATE + 200, CURRENT_DATE + 201, 2
    ) IS DISTINCT FROM FALSE
       OR is_property_available(
        v_property_id, CURRENT_DATE + 400, CURRENT_DATE + 401, 2
    ) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Capacity or date availability changed';
    END IF;
END;
$$;

ROLLBACK;

