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
