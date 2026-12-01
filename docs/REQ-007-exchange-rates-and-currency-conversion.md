# REQ-007 — Exchange rates and currency conversion

Status: implemented and validated on PostgreSQL 17.

## Monetary convention

`app_settings.base_currency_code` remains the installation base currency. The
development seed uses `ARS`. Property nightly rates and `services.price` are
always denominated in that base currency.

Rates retain the REQ-004 selling-rate convention:

```text
1 source currency unit = exchange_rate target/base currency units
```

For example, `1 USD = 1500 ARS`. Conversion from the base currency is therefore
`base_amount / exchange_rate`. Monetary results are cast once at their storage
boundary to `NUMERIC(16,6)`; rates use `NUMERIC(20,10)`.

## Storage and configuration

`exchange_rate_markets` defines supported currency-pair/market combinations.
The clean development installation enables `USD/ARS BLUE` and `USD/ARS MEP`.
Markets are data, so future pairs and market names require no schema change.

`exchange_rates` is an append-only observation history containing the currency
pair, market, selling rate, source/provider, provider publication timestamp,
and independent retrieval timestamp. Its unique key includes the pair, market,
source, provider, publication timestamp, and value. Fetching the same
observation returns the existing identifier; a corrected value is preserved as
a new observation.

`app_settings.usd_exchange_rate_market` selects the default USD market and is
seeded as `BLUE`. No freshness limit is embedded in PostgreSQL. Booking API can
compare returned timestamps with its own policy.

Reservations and payments have nullable `exchange_rate_id` foreign keys in
addition to their copied rate. Database-resolved operations populate both,
retaining market/provider/publication metadata while preserving REQ-004
reporting. Base-currency snapshots use rate `1` and no rate-row identifier.

## Function contracts

```text
register_exchange_rate(source, target, market, rate, source_type,
                       provider, published_at [, recorded_at]) -> BIGINT

get_latest_exchange_rate(source, target, market [, provider]) -> rate row
get_exchange_rate_history(source, target, market [, provider]) -> SETOF exchange_rates
resolve_exchange_rate(currency [, market]) -> rate row

convert_base_amount(base_amount, target_currency, rate) -> NUMERIC
convert_base_amount_using_latest_rate(base_amount, target_currency [, market])
    -> converted amount plus rate metadata
```

Latest selection orders by provider publication time, recording time, and rate
identifier. A specified provider is never replaced by another provider. A
missing or unsupported pair/market raises an exception. Resolving the base
currency returns market `BASE`, provider `PDL`, and rate `1`.

PDL makes no HTTP requests. Booking API calls `register_exchange_rate` after
retrieving a provider observation.

## Reservation, service, and payment policy

The canonical initializer converts the accommodation total before insert. Its
market-aware overload resolves the latest database observation and stores both
the rate and identifier. Default-market overloads use
`usd_exchange_rate_market`. Existing numeric-rate overloads remain compatible,
now convert correctly, and leave `exchange_rate_id` null because their
provenance is unknown.

`calculate_reservation_total` converts base-currency accommodation with the
reservation snapshot and adds service snapshots already in the reservation
currency. `replace_reservation_services` converts current catalog prices with
the reservation's stored rate. A service added later therefore uses the
reservation-creation rate rather than a newer observation; all components of a
reservation remain in one currency.

Payments remain denominated in the reservation currency. The market-aware
payment overload resolves a fresh rate for every operation. Partial payment,
balance, settlement tolerance, confirmation, and reporting behavior is
unchanged. Potential base value uses the reservation snapshot; collected base
value uses each payment's independent snapshot.

For the 12-argument market-aware `create_reservation` contract, payment amount
and method form the required pair. When both are present, `p_payment_market`
may be NULL: payment processing resolves the configured default independently
of the reservation market. An explicit payment market overrides that default.
Base-currency payments resolve rate `1` without a market. Supplying only the
amount, only the method, or a market without a payment is rejected. When all
three payment inputs are NULL, creation remains unpaid.

## Upgrade procedure

Back up the database and apply upgrades through `013_property_capacity.sql`.
Upgrade 014 adds tables, nullable references, settings, functions, and triggers
without updating any existing reservation or payment amount.

With `psql`, from the repository root:

```powershell
psql -X -v ON_ERROR_STOP=1 -d postgresql_development_lab `
  -f schema/upgrades/014_exchange_rates_and_currency_conversion.sql
```

For pgAdmin Query Tool, execute:

```text
install/upgrades/014_exchange_rates_and_currency_conversion.sql
```

That prepared file contains ordinary SQL with all `\ir` includes expanded.
Regenerate it and the clean installers with `tools/build-all.ps1`; never edit a
generated installer directly.

After migration, run the read-only diagnostic:

```text
utils/review_legacy_foreign_currency_reservations.sql
```

It lists foreign rows without an authoritative rate link and shows stored,
base, converted, and recalculated values. It does not prove a row is wrong:
explicit-rate compatibility calls also lack a link. Any historical correction
must be a separate approved financial operation.

## Compatibility and remaining concerns

- No legacy monetary amount, payment, identifier, date, or status is rewritten.
- A legacy foreign reservation may contain a base amount labeled as foreign;
  REQ-007 cannot infer intent safely.
- Legacy service snapshots may also be in the base currency. Recalculation
  assumes service snapshots already follow REQ-007.
- Explicit-rate overloads remain trusted compatibility surfaces. Booking API
  should use market-aware overloads so clients cannot choose arbitrary rates.
- A trigger rejects updates and deletes of rate observations; corrections are
  registered as new rows. Foreign keys additionally retain linked snapshots.
- Changing the configured base currency after transactions exist is unsupported.

## Validation

`examples/15_exchange_rates_and_currency_conversion.sql` covers validation,
history, duplicates, BLUE/MEP separation, missing rates, rate `1`, precision,
reservations, services, replacement, partial settlement, independent payment
snapshots, reporting, capacity, and availability.

`tests/upgrades/014_exchange_rates_and_currency_conversion.sql` creates a
pre-014 fixture, applies the real migration twice, verifies legacy preservation,
and checks final contracts. Clean installation, the prepared pgAdmin upgrade,
and examples 10–15 were validated on PostgreSQL 17.

