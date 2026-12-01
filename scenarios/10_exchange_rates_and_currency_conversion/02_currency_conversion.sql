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

