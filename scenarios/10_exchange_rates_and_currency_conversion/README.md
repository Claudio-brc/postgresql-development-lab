# Exchange rates and currency conversion

This scenario adds immutable exchange-rate observations, market configuration,
base-to-reservation-currency conversion, and database-resolved reservation and
payment rate snapshots. Catalog prices remain in the configured base currency.

`BLUE` and `MEP` are markets for the `USD`/`ARS` pair, not currencies. New
markets are enabled by inserting an active row in `exchange_rate_markets`.
`usd_exchange_rate_market` selects the default USD market.

Foreign-currency service snapshots use the reservation's stored rate. A service
added later therefore uses the reservation-creation rate, even if a newer
market observation exists. Payment snapshots are resolved independently.

In market-aware paid creation, the payment market is optional when amount and
method are supplied. NULL selects the configured default independently of the
reservation market; base-currency payments resolve rate 1. A market without a
payment, or an incomplete amount/method pair, is rejected.

