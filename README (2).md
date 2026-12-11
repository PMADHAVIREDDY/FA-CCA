# Financial Analytics (BCB701) CCA: Equity Portfolio Analysis in Snowflake

Analysis of a 5-stock Indian equity basket, the NIFTY 50 benchmark and ETH-USD
for 1 Nov 2022 to 31 Oct 2025. Data is stored and queried in Snowflake;
portfolio optimisation and charts are done in Python.

**Basket (roll number R = 37):** DRREDDY, DMART, ZOMATO (Eternal), KOTAKBANK, NTPC
**Crypto:** ETH-USD | **Benchmark:** NIFTY 50 (^NSEI)

## Files
| File | Purpose |
|---|---|
| `snowflake_worksheet.sql` | All SQL: load checks, cleaning, returns, statistics, correlation, VaR, credit loss, outliers |
| `analysis.py` | yfinance download and portfolio optimisation (min-variance, max-Sharpe, betas) |
| `all_prices.csv` | Raw OHLCV data downloaded from Yahoo Finance |

## How to reproduce
1. Run Part 1 of `analysis.py` to create `all_prices.csv`.
2. Load the CSV into `FA_DB.MARKET.ALL_PRICES` in Snowflake (Snowsight: Upload local files).
3. Run `snowflake_worksheet.sql` section by section.
4. Export the wide returns query to `returns_export.csv`, then run Part 2 of `analysis.py`.

## Key parameters
Risk-free rate 6.7% | VaR 95%, 6 days | weight cap 40% | PD 3%, LGD 40%, EAD Rs 6 lakh
