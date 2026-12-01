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

