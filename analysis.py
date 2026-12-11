# Financial Analytics CCA (R = 37): data download and portfolio analysis
# Basket: DRREDDY, DMART, ZOMATO (Eternal), KOTAKBANK, NTPC | Crypto: ETH-USD | Benchmark: NIFTY 50

# ---------- PART 1: download OHLCV data with yfinance (run in Google Colab) ----------
# !pip install yfinance -q
import yfinance as yf, pandas as pd

tickers = {"DRREDDY.NS": "DRREDDY", "DMART.NS": "DMART",
           "ETERNAL.NS": "ZOMATO",          # Zomato is listed as Eternal Ltd on Yahoo
           "KOTAKBANK.NS": "KOTAKBANK", "NTPC.NS": "NTPC",
           "^NSEI": "NSEI", "ETH-USD": "ETH_USD"}

frames = []
for tk, name in tickers.items():
    df = yf.download(tk, start="2022-11-01", end="2025-11-01", auto_adjust=True)  # end is exclusive
    if isinstance(df.columns, pd.MultiIndex):
        df.columns = df.columns.get_level_values(0)
    df = df.reset_index()[["Date", "Open", "High", "Low", "Close", "Volume"]]
    df.columns = ["trade_date", "open", "high", "low", "close", "volume"]
    df.insert(0, "ticker", name)
    frames.append(df)
pd.concat(frames, ignore_index=True).to_csv("all_prices.csv", index=False)
# all_prices.csv was then loaded into FA_DB.MARKET.ALL_PRICES (Snowsight: Upload local files).

# ---------- PART 2: portfolio optimisation on returns exported from Snowflake ----------
import numpy as np
from scipy.optimize import minimize

df = pd.read_csv("returns_export.csv", parse_dates=["TRADE_DATE"]).set_index("TRADE_DATE")
S = ["DRREDDY", "DMART", "ZOMATO", "KOTAKBANK", "NTPC"]
RF, CAP, N = 0.067, 0.40, 400_000

mu  = df[S].mean() * 252                  # annualised return (252 trading days)
cov = df[S].cov()  * 252                  # annualised covariance matrix

# Monte Carlo: random long-only portfolios with the 40% single-stock cap
rng = np.random.default_rng(37)
W = rng.dirichlet(np.ones(5), N); W = W[(W <= CAP).all(axis=1)]
pr = W @ mu.values
pv = np.sqrt(np.einsum("ij,jk,ik->i", W, cov.values, W))
sh = (pr - RF) / pv

# Exact optimisation (SLSQP) with weights in [0, 40%] summing to 1
def opt(obj):
    return minimize(obj, np.ones(5)/5, bounds=[(0, CAP)]*5,
                    constraints={"type": "eq", "fun": lambda w: w.sum() - 1},
                    method="SLSQP").x
w_minvar = opt(lambda w: w @ cov.values @ w)
w_maxsh  = opt(lambda w: -((w @ mu.values - RF) / np.sqrt(w @ cov.values @ w)))

for label, w in [("MIN-VARIANCE", w_minvar), ("MAX-SHARPE", w_maxsh)]:
    r = w @ mu.values; v = np.sqrt(w @ cov.values @ w)
    print(label, f"return={r:.2%} risk={v:.2%} sharpe={(r-RF)/v:.3f}")
    print((pd.Series(w, index=S) * 100).round(1).to_string())

# Beta of each asset against NIFTY 50
m = df["NSEI"]
for c in S + ["ETH_USD"]:
    print(c, "beta =", round(np.cov(df[c], m)[0, 1] / m.var(), 3))
