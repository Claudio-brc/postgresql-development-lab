-- Diagnostic only. This query never changes financial records.
-- Rows without an exchange_rates link may predate REQ-007 or may have been
-- created through a backward-compatible explicit-rate overload.

SELECT
    r.reservation_id,
    r.currency_code,
    r.exchange_rate,
    r.total_amount AS stored_total,
    calculate_booking_total(
        r.property_id, r.check_in_date, r.check_out_date
    )::NUMERIC(16,6) AS accommodation_total_in_base_currency,
    convert_base_amount(
        calculate_booking_total(
            r.property_id, r.check_in_date, r.check_out_date
        ),
        r.currency_code,
        r.exchange_rate
    )::NUMERIC(16,6) AS expected_accommodation_in_reservation_currency,
    COALESCE(SUM(rs.quantity * rs.unit_price), 0)::NUMERIC(16,6)
        AS stored_service_snapshot_total,
    calculate_reservation_total(r.reservation_id)::NUMERIC(16,6)
        AS recalculated_total_assuming_req007_service_snapshots,
    r.created_at
FROM reservations AS r
LEFT JOIN reservation_services AS rs
    ON rs.reservation_id = r.reservation_id
WHERE r.currency_code <> get_setting('base_currency_code')
  AND r.exchange_rate_id IS NULL
GROUP BY r.reservation_id
ORDER BY r.created_at, r.reservation_id;

