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

