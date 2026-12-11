-- ===== SETUP =====
CREATE WAREHOUSE IF NOT EXISTS fa_wh WAREHOUSE_SIZE='XSMALL' AUTO_SUSPEND=60 AUTO_RESUME=TRUE;
CREATE DATABASE IF NOT EXISTS fa_db;
CREATE SCHEMA IF NOT EXISTS fa_db.market;
USE WAREHOUSE fa_wh; USE DATABASE fa_db; USE SCHEMA market;

-- ===== PART A: rows loaded per instrument =====
SELECT ticker, COUNT(*) AS rows_loaded, MIN(trade_date) AS first_day, MAX(trade_date) AS last_day
FROM fa_db.market.all_prices GROUP BY ticker ORDER BY ticker;

-- ===== PART B: cleaning =====
-- B1. Duplicates and missing closes BEFORE cleaning
SELECT ticker, COUNT(*) AS total_rows,
       COUNT(*) - COUNT(DISTINCT trade_date) AS duplicate_rows,
       SUM(IFF(close IS NULL, 1, 0)) AS null_close
FROM fa_db.market.all_prices GROUP BY ticker;

-- B2. Remove duplicates
CREATE OR REPLACE TABLE fa_db.market.prices_dedup AS
SELECT ticker, TO_DATE(trade_date) AS trade_date, open, high, low, close, volume
FROM fa_db.market.all_prices
QUALIFY ROW_NUMBER() OVER (PARTITION BY ticker, TO_DATE(trade_date) ORDER BY trade_date) = 1;

-- B3. Align every instrument to the NSE trading calendar and forward-fill prices
CREATE OR REPLACE TABLE fa_db.market.clean_prices AS
WITH cal  AS (SELECT trade_date FROM fa_db.market.prices_dedup WHERE ticker = 'NSEI'),
     tk   AS (SELECT DISTINCT ticker FROM fa_db.market.prices_dedup),
     grid AS (SELECT t.ticker, c.trade_date FROM tk t CROSS JOIN cal c)
SELECT g.ticker, g.trade_date,
       LAST_VALUE(p.close) IGNORE NULLS OVER (PARTITION BY g.ticker ORDER BY g.trade_date
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS close,
       IFF(p.close IS NULL, 1, 0) AS was_filled
FROM grid g LEFT JOIN fa_db.market.prices_dedup p
  ON p.ticker = g.ticker AND p.trade_date = g.trade_date;

DELETE FROM fa_db.market.clean_prices WHERE close IS NULL;

-- B4. After cleaning
SELECT ticker, COUNT(*) AS rows_after, SUM(was_filled) AS gaps_filled
FROM fa_db.market.clean_prices GROUP BY ticker ORDER BY ticker;

-- B5. Daily log returns
CREATE OR REPLACE VIEW fa_db.market.returns AS
SELECT ticker, trade_date, close,
       LN(close / LAG(close) OVER (PARTITION BY ticker ORDER BY trade_date)) AS log_ret
FROM fa_db.market.clean_prices;

-- ===== PART C: descriptive statistics (KURTOSIS = excess kurtosis in Snowflake) =====
SELECT ticker,
       ROUND(AVG(log_ret), 5)      AS mean_ret,
       ROUND(MEDIAN(log_ret), 5)   AS median_ret,
       ROUND(STDDEV(log_ret), 5)   AS volatility,
       ROUND(SKEW(log_ret), 3)     AS skewness,
       ROUND(KURTOSIS(log_ret), 3) AS excess_kurtosis
FROM fa_db.market.returns
WHERE log_ret IS NOT NULL AND ticker NOT IN ('NSEI','ETH_USD')
GROUP BY ticker ORDER BY excess_kurtosis DESC;

-- ===== PART D: correlation matrix (5 x 5) =====
WITH c AS (
  SELECT a.ticker AS stock_1, b.ticker AS stock_2,
         ROUND(CORR(a.log_ret, b.log_ret), 3) AS correlation
  FROM fa_db.market.returns a
  JOIN fa_db.market.returns b ON a.trade_date = b.trade_date
  WHERE a.ticker IN ('DRREDDY','DMART','ZOMATO','KOTAKBANK','NTPC')
    AND b.ticker IN ('DRREDDY','DMART','ZOMATO','KOTAKBANK','NTPC')
  GROUP BY a.ticker, b.ticker)
SELECT stock_1,
       MAX(IFF(stock_2='DRREDDY',  correlation, NULL)) AS DRREDDY,
       MAX(IFF(stock_2='DMART',    correlation, NULL)) AS DMART,
       MAX(IFF(stock_2='ZOMATO',   correlation, NULL)) AS ZOMATO,
       MAX(IFF(stock_2='KOTAKBANK',correlation, NULL)) AS KOTAKBANK,
       MAX(IFF(stock_2='NTPC',     correlation, NULL)) AS NTPC
FROM c GROUP BY stock_1 ORDER BY stock_1;

-- ===== PART E: credit scenario: EL = PD x LGD x EAD =====
SELECT 0.03 * 0.40 * 600000                       AS expected_loss_base_inr,
       0.09 * 0.40 * 600000                       AS expected_loss_stressed_inr,
       (0.09 * 0.40 * 600000) / (0.03 * 0.40 * 600000) AS growth_multiple;

-- ===== PART E: VaR (95%, 6 days, Rs 10,00,000), highest-weight stocks (tie) =====
SELECT ticker,
  ROUND(-PERCENTILE_CONT(0.05) WITHIN GROUP (ORDER BY log_ret) * 1000000, 0)           AS hist_var_1d_inr,
  ROUND(-PERCENTILE_CONT(0.05) WITHIN GROUP (ORDER BY log_ret) * 1000000 * SQRT(6), 0) AS hist_var_6d_inr,
  ROUND((1.6449 * STDDEV(log_ret) - AVG(log_ret)) * 1000000, 0)                        AS param_var_1d_inr,
  ROUND((1.6449 * STDDEV(log_ret) - AVG(log_ret)) * 1000000 * SQRT(6), 0)              AS param_var_6d_inr
FROM fa_db.market.returns
WHERE ticker IN ('ZOMATO','NTPC') AND log_ret IS NOT NULL
GROUP BY ticker;

-- ===== PART F: returns exported (wide) for the Python optimiser =====
SELECT trade_date,
       MAX(IFF(ticker='DRREDDY',  log_ret, NULL)) AS DRREDDY,
       MAX(IFF(ticker='DMART',    log_ret, NULL)) AS DMART,
       MAX(IFF(ticker='ZOMATO',   log_ret, NULL)) AS ZOMATO,
       MAX(IFF(ticker='KOTAKBANK',log_ret, NULL)) AS KOTAKBANK,
       MAX(IFF(ticker='NTPC',     log_ret, NULL)) AS NTPC,
       MAX(IFF(ticker='NSEI',     log_ret, NULL)) AS NSEI,
       MAX(IFF(ticker='ETH_USD',  log_ret, NULL)) AS ETH_USD
FROM fa_db.market.returns WHERE log_ret IS NOT NULL
GROUP BY trade_date ORDER BY trade_date;

-- Beta vs NIFTY 50 (SQL equivalent of the Python beta)
SELECT s.ticker, REGR_SLOPE(s.log_ret, m.log_ret) AS beta
FROM fa_db.market.returns s JOIN fa_db.market.returns m
  ON s.trade_date = m.trade_date AND m.ticker = 'NSEI'
WHERE s.ticker <> 'NSEI' AND s.log_ret IS NOT NULL GROUP BY s.ticker;

-- 30-day rolling volatility
SELECT trade_date,
       STDDEV(log_ret) OVER (ORDER BY trade_date ROWS BETWEEN 29 PRECEDING AND CURRENT ROW) AS roll_vol_30
FROM fa_db.market.returns WHERE ticker = 'ZOMATO' AND log_ret IS NOT NULL ORDER BY trade_date;

-- ===== PART G: 3-sigma anomaly detection =====
WITH st AS (SELECT ticker, AVG(log_ret) m, STDDEV(log_ret) s
            FROM fa_db.market.returns WHERE log_ret IS NOT NULL GROUP BY ticker)
SELECT r.ticker, COUNT(*) AS outlier_days
FROM fa_db.market.returns r JOIN st x ON r.ticker = x.ticker
WHERE ABS(r.log_ret - x.m) > 3 * x.s
GROUP BY r.ticker ORDER BY outlier_days DESC;

WITH st AS (SELECT ticker, AVG(log_ret) m, STDDEV(log_ret) s
            FROM fa_db.market.returns WHERE log_ret IS NOT NULL GROUP BY ticker)
SELECT r.ticker, r.trade_date, ROUND(r.log_ret * 100, 2) AS return_pct
FROM fa_db.market.returns r JOIN st x ON r.ticker = x.ticker
WHERE ABS(r.log_ret - x.m) > 3 * x.s AND r.ticker NOT IN ('ETH_USD')
ORDER BY ABS(r.log_ret) DESC LIMIT 15;

-- Ethereum on its own 365-day calendar
WITH eth AS (
  SELECT trade_date, LN(close / LAG(close) OVER (ORDER BY trade_date)) AS log_ret
  FROM fa_db.market.prices_dedup WHERE ticker = 'ETH_USD')
SELECT COUNT(log_ret) AS days,
       ROUND(STDDEV(log_ret), 5)             AS daily_vol,
       ROUND(STDDEV(log_ret) * SQRT(365), 4) AS annual_vol,
       ROUND(SKEW(log_ret), 3)               AS skewness,
       ROUND(KURTOSIS(log_ret), 3)           AS excess_kurtosis
FROM eth WHERE log_ret IS NOT NULL;
