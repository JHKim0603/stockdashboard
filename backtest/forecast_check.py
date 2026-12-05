"""'비슷한 날 찾기' 예상이 실제로 맞는지 과거 시세로 검증한다(2026-12-05).

사용자 질문: "과거자료나 시장상황 등을 감안해서 어떻게 움직일지 예상도 가능한가?" → "검증부터 한번 해봐 실제로 잘 맞는지".

방법(시점을 앞으로 옮겨 가며 검증, walk-forward)
- 시험일마다 그날까지 결과가 이미 나온 날만 써서 예상을 만든다. 시험일 뒤의 자료는 쓰지 않는다.
- 예상하는 것: H거래일 뒤 등락의 범위(10·25·50·75·90% 분위수), 오를 확률, 그 사이 최대 하락의 범위.
- 방법 다섯 가지를 견준다.
  M0 평소        : 그 종목의 지난 모든 날
  M1 변동성만    : 지난 모든 날의 등락을 그때 20일 변동성으로 나눈 값 × 지금 20일 변동성
  M2 같은 국면   : 국면(상승장·횡보장·조정·약세장)이 지금과 같았던 날(대시보드 '과거와 비교'와 같은 방식)
  M3 비슷한 날   : 52주 고점 대비 하락률, 200일선 거리, 20일 등락률, 20일 변동성(+미국 종목은 VIX)이
                   지금과 가장 가까운 250일
  M4 비슷한 날+변동성 : M3 이웃 날들의 등락을 그때 변동성으로 나눈 값 × 지금 변동성
- 채점
  오를 확률: 브라이어 점수(Brier score, (확률 − 실제 0/1)² 의 평균, 낮을수록 좋음)
  범위     : 분위수 손실(pinball loss, 낮을수록 좋음)과 범위 적중률(25~75% 안 목표 50%, 10~90% 안 목표 80%)
  예측 기술 점수 = 1 − (방법의 손실 ÷ 평소(M0)의 손실). 0 이면 평소와 같고, 음수면 평소보다 나쁘다.
  신뢰 구간은 연도를 묶음으로 다시 뽑아(블록 부트스트랩 2,000번) 95% 범위를 적는다.

사용
  py -X utf8 backtest/forecast_check.py backtest/data/long --fetch   # 2001년부터 일봉 받기 + 검증
  py -X utf8 backtest/forecast_check.py backtest/data/long           # 받아 둔 자료로 검증만
  py -X utf8 backtest/forecast_check.py backtest/data/long --k 1000 --no-report   # 비슷한 날 수를 바꿔 요약만(민감도)
결과: backtest/FORECAST-CHECK.md(표), <자료 폴더>/forecast_check.json(시험일별 세부)
"""
import json, sys, time, math, pathlib, urllib.request, urllib.parse
import numpy as np
from numpy.lib.stride_tricks import sliding_window_view as swv

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
QS = np.array([0.10, 0.25, 0.50, 0.75, 0.90])
HS = [21, 63, 252]
HNAME = {21: "1개월(21거래일)", 63: "3개월(63거래일)", 252: "1년(252거래일)"}
K = 250            # 비슷한 날 수
MIN_POOL = 1000    # 결과가 나온 지난 날이 이만큼 쌓인 뒤부터 시험한다(약 4년)
STEP = 5           # 시험일 간격(거래일)
MIN_REGIME = 30    # 같은 국면 날이 이보다 적으면 평소로 대신한다
REG = ["상승장", "횡보장", "조정", "약세장"]
METHODS = ["M0", "M1", "M2", "M3", "M4"]
FEAT = ["52주 고점 대비", "200일선 거리", "20일 등락률", "20일 변동성", "VIX"]
MNAME = {"M0": "평소", "M1": "변동성만", "M2": "같은 국면", "M3": "비슷한 날", "M4": "비슷한 날+변동성"}


def fname(sym):
    return sym.replace("^", "_").replace("=", "_") + ".json"


def fetch_rows(sym, tries=3):
    """Yahoo 일봉(2001년부터) [[날짜, 종가, 저가, 고가], ...]. 받지 못하면 None."""
    url = ("https://query1.finance.yahoo.com/v8/finance/chart/" + urllib.parse.quote(sym) +
           "?interval=1d&period1=946684800&period2=" + str(int(time.time())))
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    raw = None
    for t in range(tries):
        try:
            raw = urllib.request.urlopen(req, timeout=30).read()
            break
        except Exception as e:
            print(sym, "retry", e); time.sleep(3)
    if raw is None:
        return None
    r = json.loads(raw)["chart"]["result"][0]
    q = r["indicators"]["quote"][0]
    off = r["meta"].get("gmtoffset", 0)
    dedup = {}
    for ts, c, lo, hi in zip(r["timestamp"], q["close"], q["low"], q["high"]):
        if c is None or c <= 0:
            continue
        d = time.strftime("%Y-%m-%d", time.gmtime(ts + off))
        dedup[d] = [d, c, lo if lo else c, hi if hi else c]
    return [dedup[k] for k in sorted(dedup)]


def fetch(out):
    out.mkdir(parents=True, exist_ok=True)
    wl = json.load(open(ROOT / "watchlist.json", encoding="utf-8"))
    syms = [(w["Symbol"], w.get("DisplayName", w["Symbol"]), w.get("Group", "")) for w in wl] + [("^VIX", "VIX", "참고")]
    for sym, name, grp in syms:
        rows = fetch_rows(sym)
        if rows is None:
            print(sym, "받지 못함"); continue
        json.dump({"symbol": sym, "name": name, "group": grp, "rows": rows}, open(out / fname(sym), "w", encoding="utf-8"))
        print(sym, len(rows), rows[0][0] if rows else "", rows[-1][0] if rows else "")
        time.sleep(0.6)


def kind_of(rec):
    g = rec.get("group", "")
    if g in ("시장 지수", "지수 ETF"):  # QQQ·SPY(2026-12-05)는 지수로 본다
        return "지수"
    if g in ("레버리지 ETF", "코인"):
        return g
    return "개별 종목"


def is_us(sym):
    return not (sym.endswith(".KS") or sym.endswith(".KQ") or sym == "^KS11" or "-" in sym)


def roll_mean(x, w):
    out = np.full(len(x), np.nan)
    if len(x) >= w:
        out[w - 1:] = swv(x, w).mean(axis=1)
    return out


def roll_max(x, w):
    out = np.full(len(x), np.nan)
    if len(x) >= w:
        out[w - 1:] = swv(x, w).max(axis=1)
    return out


def pinball(y, qf):
    """y: (n,), qf: (n, 5) → 평균 분위수 손실 (n,)"""
    e = y[:, None] - qf
    return np.maximum(QS * e, (QS - 1) * e).mean(axis=1)


def run(rec, vix):
    rows = rec["rows"]
    dates = [r[0] for r in rows]
    c = np.array([r[1] for r in rows], float)
    lo = np.array([r[2] for r in rows], float)
    lo = np.where(~np.isfinite(lo) | (lo <= 0), c, np.minimum(lo, c))
    n = len(c)
    if n < 252 + MIN_POOL + 30:
        return []
    hi52 = roll_max(c, 252)
    dd = c / hi52 - 1
    d200 = c / roll_mean(c, 200) - 1
    r20 = np.full(n, np.nan); r20[20:] = c[20:] / c[:-20] - 1
    lr = np.diff(np.log(c))
    vol = np.full(n, np.nan); vol[20:] = swv(lr, 20).std(axis=1, ddof=1) * math.sqrt(252)
    vol = np.where(vol > 0, vol, np.nan)
    reg = np.where(dd <= -0.2, 3, np.where(dd <= -0.1, 2, np.where(d200 >= 0, 0, 1)))
    feats = [dd, d200, r20, np.log(vol)]
    us = is_us(rec["symbol"]) and vix is not None
    if us:
        vd, vv = vix
        idx = np.searchsorted(vd, np.array(dates), side="right") - 1
        vx = np.where(idx >= 0, vv[np.clip(idx, 0, None)], np.nan)
        feats.append(np.log(vx))
    X = np.column_stack(feats)
    valid = np.isfinite(X).all(axis=1)
    valid[:252] = False
    elig = np.where(valid)[0]
    out = []
    for H in HS:
        fwd = np.full(n, np.nan); fwd[:n - H] = c[H:] / c[:n - H] - 1
        mdd = np.full(n, np.nan); mdd[:n - H] = np.minimum(swv(lo[1:], H).min(axis=1) / c[:n - H] - 1, 0)
        z = fwd / vol
        zm = mdd / vol
        tests = [i for i in elig if i < n - H and np.searchsorted(elig, i - H, side="right") >= MIN_POOL][::STEP]
        for i in tests:
            pool = elig[:np.searchsorted(elig, i - H, side="right")]
            f0 = fwd[pool]
            # M2 같은 국면
            same = pool[reg[pool] == reg[i]]
            m2_fb = len(same) < MIN_REGIME
            f2 = f0 if m2_fb else fwd[same]
            # M3·M4 비슷한 날(지난 날의 평균·표준편차로 맞춘 거리)
            Xp = X[pool]
            mu, sd = Xp.mean(axis=0), Xp.std(axis=0)
            sd = np.where(sd > 0, sd, 1)
            dist = (((Xp - X[i]) / sd) ** 2).sum(axis=1)
            kk = min(K, len(pool) - 1)
            part = np.argpartition(dist, kk)[:kk]
            nb = pool[part]
            # '이번은 다르다' 판단용(different_check.py): 지금 값이 지난 날 가운데 몇 번째쯤인지, 비슷한 날까지의 평균 거리
            pctl = (Xp < X[i]).mean(axis=0)
            extf = [FEAT[f] for f in range(X.shape[1]) if pctl[f] < 0.025 or pctl[f] > 0.975]
            nnd = float(np.sqrt(dist[part]).mean())
            q = {
                "M0": np.quantile(f0, QS),
                "M1": np.quantile(z[pool], QS) * vol[i],
                "M2": np.quantile(f2, QS),
                "M3": np.quantile(fwd[nb], QS),
                "M4": np.quantile(z[nb], QS) * vol[i],
            }
            mq = {
                "M0": np.quantile(mdd[pool], QS),
                "M1": np.quantile(zm[pool], QS) * vol[i],
                "M2": np.quantile(mdd[same] if not m2_fb else mdd[pool], QS),
                "M3": np.quantile(mdd[nb], QS),
                "M4": np.quantile(zm[nb], QS) * vol[i],
            }
            p = {"M0": float((f0 > 0).mean()), "M2": float((f2 > 0).mean()), "M3": float((fwd[nb] > 0).mean())}
            # 이웃 날이 몇 개의 서로 다른 시기에서 왔는지(60거래일 넘게 떨어지면 다른 시기로 센다)
            s = np.sort(nb)
            episodes = int(1 + (np.diff(s) > 60).sum())
            out.append({
                "sym": rec["symbol"], "name": rec["name"], "kind": kind_of(rec), "H": H, "date": dates[i], "i": int(i),
                "extf": extf, "nnd": nnd, "pctl": [float(v) for v in pctl],
                "year": int(dates[i][:4]), "y": float(fwd[i]), "my": float(mdd[i]), "reg": int(reg[i]),
                "m2fb": bool(m2_fb), "ep": episodes,
                "p": p, "q": {k: [float(v) for v in a] for k, a in q.items()},
                "mq": {k: [float(v) for v in a] for k, a in mq.items()},
            })
    return out


# ---------------- 집계 ----------------
def arr(recs, key, m=None):
    if m is None:
        return np.array([r[key] for r in recs], float)
    return np.array([r[key][m] for r in recs], float)


def boot_skill(recs, loss_m, loss_0, B=2000, seed=7):
    years = np.array([r["year"] for r in recs])
    uy = np.unique(years)
    sm = np.array([loss_m[years == y].sum() for y in uy])
    s0 = np.array([loss_0[years == y].sum() for y in uy])
    rng = np.random.default_rng(seed)
    pick = rng.integers(0, len(uy), size=(B, len(uy)))
    sk = 1 - sm[pick].sum(axis=1) / s0[pick].sum(axis=1)
    per_year = 1 - sm / s0
    return float(np.percentile(sk, 2.5)), float(np.percentile(sk, 97.5)), int((per_year > 0).sum()), len(uy)


def summarize(recs):
    y = arr(recs, "y"); my = arr(recs, "my")
    up = (y > 0).astype(float)
    res = {"n": len(recs), "from": min(r["date"] for r in recs), "to": max(r["date"] for r in recs),
           "up_rate": float(up.mean()), "ep_med": float(np.median([r["ep"] for r in recs]))}
    # 오를 확률
    br = {}
    b0 = (arr(recs, "p", "M0") - up) ** 2
    for m in ("M0", "M2", "M3"):
        bm = (arr(recs, "p", m) - up) ** 2
        lo, hi, ypos, ny = boot_skill(recs, bm, b0)
        br[m] = {"brier": float(bm.mean()), "skill": float(1 - bm.sum() / b0.sum()), "ci": [lo, hi], "ypos": ypos, "ny": ny}
    res["brier"] = br
    # 평소보다 10%p 넘게 높게/낮게 본 때
    p0, p3 = arr(recs, "p", "M0"), arr(recs, "p", "M3")
    for tag, mask in (("high", p3 - p0 >= 0.10), ("low", p3 - p0 <= -0.10)):
        res["tilt_" + tag] = {"n": int(mask.sum()), "p3": float(p3[mask].mean()) if mask.any() else None,
                              "p0": float(p0[mask].mean()) if mask.any() else None,
                              "act": float(up[mask].mean()) if mask.any() else None}
    # 범위
    qd = {m: np.array([r["q"][m] for r in recs]) for m in METHODS}
    L0 = pinball(y, qd["M0"])
    rg = {}
    for m in METHODS:
        Lm = pinball(y, qd[m])
        lo, hi, ypos, ny = boot_skill(recs, Lm, L0)
        rg[m] = {"loss": float(Lm.mean()), "skill": float(1 - Lm.sum() / L0.sum()), "ci": [lo, hi], "ypos": ypos, "ny": ny,
                 "cov50": float(((y >= qd[m][:, 1]) & (y <= qd[m][:, 3])).mean()),
                 "cov80": float(((y >= qd[m][:, 0]) & (y <= qd[m][:, 4])).mean()),
                 "width80": float(np.median(qd[m][:, 4] - qd[m][:, 0]))}
    res["range"] = rg
    # 최대 하락
    md = {m: np.array([r["mq"][m] for r in recs]) for m in METHODS}
    M0 = pinball(my, md["M0"])
    mr = {}
    for m in METHODS:
        Lm = pinball(my, md[m])
        lo, hi, ypos, ny = boot_skill(recs, Lm, M0)
        mr[m] = {"skill": float(1 - Lm.sum() / M0.sum()), "ci": [lo, hi], "ypos": ypos, "ny": ny,
                 "breach10": float((my < md[m][:, 0]).mean()), "q10_med": float(np.median(md[m][:, 0]))}
    res["mdd"] = mr
    return res


def regime_table(recs):
    """지수: 국면별로 '같은 국면' 방법이 낸 오를 확률 평균과 실제 오른 비율"""
    rows = []
    for g in range(4):
        rr = [r for r in recs if r["reg"] == g]
        if len(rr) < 5:
            continue
        up = np.array([r["y"] > 0 for r in rr], float)
        rows.append({"reg": REG[g], "n": len(rr), "p2": float(np.mean([r["p"]["M2"] for r in rr])),
                     "p0": float(np.mean([r["p"]["M0"] for r in rr])), "act": float(up.mean()),
                     "med": float(np.median([r["y"] for r in rr])),
                     "years": sorted({r["year"] for r in rr})})
    return rows


def pct(v, d=0):
    return "–" if v is None else f"{v * 100:.{d}f}%"


def sk(v):
    s = f"{v * 100:+.1f}%"
    return s.replace("+", "+").replace("-", "−")


def ci(c):
    return f"{sk(c[0])} ~ {sk(c[1])}"


def report(all_recs, path):
    kinds = ["지수", "개별 종목", "레버리지 ETF", "코인"]
    S = {}
    for kd in kinds:
        for H in HS:
            rr = [r for r in all_recs if r["kind"] == kd and r["H"] == H]
            if len(rr) >= 50:
                S[(kd, H)] = summarize(rr)
    L = []
    w = L.append
    w("# '비슷한 날 찾기' 예상 검증 (2026-12-05)\n")
    w("과거 시세와 시장 상황으로 앞으로의 움직임을 예상할 수 있는지, 대시보드에 넣기 전에 검증한 결과입니다. "
      "만든 스크립트는 `backtest/forecast_check.py` 입니다.\n")
    w("## 방법\n")
    w("- **시점을 앞으로 옮겨 가며 검증**했습니다. 시험일마다 그날까지 결과가 이미 나온 날만 써서 예상을 만들고, 실제 결과와 맞춰 봤습니다. 시험일 뒤의 자료는 쓰지 않았습니다.")
    w(f"- 자료는 Yahoo Finance 일봉(2001년부터, 관심 종목과 VIX)입니다. 결과가 나온 지난 날이 {MIN_POOL:,}일(약 4년) 쌓인 뒤부터 {STEP}거래일마다 시험했습니다.")
    w("- 견준 방법")
    w("  - **평소**: 그 종목의 지난 모든 날. 다른 방법이 이것보다 나아야 의미가 있습니다.")
    w("  - **변동성만**: 지난 모든 날의 등락을 그때의 20일 변동성으로 나눈 뒤 지금 변동성을 곱한 것.")
    w("  - **같은 국면**: 국면(상승장·횡보장·조정·약세장)이 지금과 같았던 날. 대시보드 '과거와 비교'와 같은 방식입니다.")
    w(f"  - **비슷한 날**: 52주 고점 대비 하락률, 200일선과의 거리, 20일 등락률, 20일 변동성(미국 종목은 VIX도)이 지금과 가장 가까운 {K}일.")
    w("  - **비슷한 날+변동성**: '비슷한 날'의 등락을 그때 변동성으로 나눈 뒤 지금 변동성을 곱한 것.")
    w("- 채점")
    w("  - 오를 확률은 **브라이어 점수**(Brier score), 범위는 **분위수 손실**(pinball loss)로 매겼습니다. 둘 다 낮을수록 잘 맞은 것입니다.")
    w("  - **예측 기술 점수** = 1 − (방법의 손실 ÷ 평소의 손실). +10%면 평소보다 손실이 10% 적었다는 뜻이고, 0 이하면 평소보다 나을 게 없다는 뜻입니다.")
    w("  - 신뢰 구간은 연도를 묶음으로 다시 뽑아(블록 부트스트랩 2,000번) 구한 95% 범위입니다. 구간이 0을 걸치면 우연과 구분되지 않습니다.")
    w("  - '연도'는 예측 기술 점수가 0보다 컸던 해의 수입니다.\n")

    w("## 1. 오를지 내릴지(오를 확률)\n")
    w("| 분야 | 기간 | 시험 수 | 실제 오른 비율 | 같은 국면 예측 기술 점수 | 비슷한 날 예측 기술 점수 | 비슷한 날 95% 구간 | 연도 |")
    w("|---|---|---:|---:|---:|---:|---|---|")
    for (kd, H), s in S.items():
        b2, b3 = s["brier"]["M2"], s["brier"]["M3"]
        w(f"| {kd} | {HNAME[H]} | {s['n']:,} | {pct(s['up_rate'])} | {sk(b2['skill'])} | {sk(b3['skill'])} | {ci(b3['ci'])} | {b3['ypos']}/{b3['ny']} |")
    w("")
    w("'비슷한 날'이 평소보다 오를 확률을 10%p 넘게 높게(또는 낮게) 본 때, 실제로는 어땠는지입니다.\n")
    w("| 분야 | 기간 | 높게 본 때(수) | 예상 → 실제 (평소 확률) | 낮게 본 때(수) | 예상 → 실제 (평소 확률) |")
    w("|---|---|---:|---|---:|---|")
    for (kd, H), s in S.items():
        th, tl = s["tilt_high"], s["tilt_low"]
        a = f"{pct(th['p3'])} → {pct(th['act'])} ({pct(th['p0'])})" if th["n"] else "–"
        b = f"{pct(tl['p3'])} → {pct(tl['act'])} ({pct(tl['p0'])})" if tl["n"] else "–"
        w(f"| {kd} | {HNAME[H]} | {th['n']:,} | {a} | {tl['n']:,} | {b} |")
    w("")

    w("## 2. 얼마나 움직일지(등락 범위)\n")
    w("| 분야 | 기간 | 변동성만 | 같은 국면 | 비슷한 날 | 비슷한 날+변동성 | 변동성만 95% 구간 | 연도 |")
    w("|---|---|---:|---:|---:|---:|---|---|")
    for (kd, H), s in S.items():
        g = s["range"]
        w(f"| {kd} | {HNAME[H]} | {sk(g['M1']['skill'])} | {sk(g['M2']['skill'])} | {sk(g['M3']['skill'])} | {sk(g['M4']['skill'])} | {ci(g['M1']['ci'])} | {g['M1']['ypos']}/{g['M1']['ny']} |")
    w("")
    w("범위 적중률입니다. 25~75% 범위 안에 실제 결과가 든 비율은 50%, 10~90% 범위는 80%가 맞습니다.\n")
    w("| 분야 | 기간 | 평소 50% / 80% | 변동성만 50% / 80% | 비슷한 날+변동성 50% / 80% | 10~90% 범위 폭(가운데 값) 평소 → 변동성만 |")
    w("|---|---|---|---|---|---|")
    for (kd, H), s in S.items():
        g = s["range"]
        w(f"| {kd} | {HNAME[H]} | {pct(g['M0']['cov50'])} / {pct(g['M0']['cov80'])} | {pct(g['M1']['cov50'])} / {pct(g['M1']['cov80'])} | "
          f"{pct(g['M4']['cov50'])} / {pct(g['M4']['cov80'])} | {pct(g['M0']['width80'])} → {pct(g['M1']['width80'])} |")
    w("")

    w("## 3. 그 사이 최대 하락\n")
    w("산 날 종가에서 기간 안 가장 낮은 저가까지 내려간 폭입니다. '10% 선 아래'는 실제 하락이 예상한 10% 분위수보다 깊었던 비율로, 10%가 맞습니다.\n")
    w("| 분야 | 기간 | 변동성만 예측 기술 점수 | 비슷한 날+변동성 예측 기술 점수 | 변동성만 95% 구간 | 10% 선 아래: 평소 / 변동성만 / 비슷한 날+변동성 |")
    w("|---|---|---:|---:|---|---|")
    for (kd, H), s in S.items():
        g = s["mdd"]
        w(f"| {kd} | {HNAME[H]} | {sk(g['M1']['skill'])} | {sk(g['M4']['skill'])} | {ci(g['M1']['ci'])} | "
          f"{pct(g['M0']['breach10'])} / {pct(g['M1']['breach10'])} / {pct(g['M4']['breach10'])} |")
    w("")

    w("## 4. 지수 국면별: '같은 국면' 확률과 실제\n")
    w("시험일 당시까지의 자료로 낸 '같은 국면 뒤 오를 확률'과 그 뒤 실제 결과입니다. 시험 수는 5거래일마다 센 것이라 서로 겹칩니다.\n")
    for H in (63, 252):
        w(f"**{HNAME[H]}**\n")
        w("| 지수 | 국면 | 시험 수 | 같은 국면 확률 | 평소 확률 | 실제 오른 비율 | 실제 가운데 값 | 해당 연도 |")
        w("|---|---|---:|---:|---:|---:|---:|---|")
        for sym in ("^IXIC", "^GSPC", "^KS11"):
            rr = [r for r in all_recs if r["sym"] == sym and r["H"] == H]
            if not rr:
                continue
            for t in regime_table(rr):
                yrs = t["years"]
                ys = ", ".join(str(y) for y in yrs) if len(yrs) <= 8 else f"{yrs[0]}~{yrs[-1]} 중 {len(yrs)}개 해"
                w(f"| {rr[0]['name']} | {t['reg']} | {t['n']:,} | {pct(t['p2'])} | {pct(t['p0'])} | {pct(t['act'])} | {sk(t['med'])} | {ys} |")
        w("")
    w("## 자료\n")
    syms = {}
    for r in all_recs:
        s = syms.setdefault(r["sym"], {"name": r["name"], "kind": r["kind"], "from": r["date"], "to": r["date"], "n": 0})
        s["from"] = min(s["from"], r["date"]); s["to"] = max(s["to"], r["date"])
        if r["H"] == 21:
            s["n"] += 1
    w("| 종목 | 분야 | 시험 기간(1개월 기준) | 시험 수 |")
    w("|---|---|---|---:|")
    for sym, s in syms.items():
        w(f"| {s['name']} | {s['kind']} | {s['from']} ~ {s['to']} | {s['n']:,} |")
    w("")
    eps = [r["ep"] for r in all_recs if r["H"] == 63]
    w(f"'비슷한 날' {K}일은 서로 다른 시기 가운데 값 {int(np.median(eps))}곳에서 왔습니다(60거래일 넘게 떨어지면 다른 시기로 셈). "
      f"날 수는 많아도 실제로 독립된 사례는 그보다 훨씬 적습니다.\n")
    pathlib.Path(path).write_text("\n".join(L), encoding="utf-8")
    return S


def main():
    global K
    data = pathlib.Path(sys.argv[1])
    if "--k" in sys.argv:
        K = int(sys.argv[sys.argv.index("--k") + 1])
    if "--fetch" in sys.argv:
        fetch(data)
    vix = None
    vp = data / fname("^VIX")
    if vp.exists():
        vr = json.load(open(vp, encoding="utf-8"))["rows"]
        vix = (np.array([r[0] for r in vr]), np.array([r[1] for r in vr], float))
    wl = json.load(open(ROOT / "watchlist.json", encoding="utf-8"))
    all_recs = []
    for w in wl:
        p = data / fname(w["Symbol"])
        if not p.exists():
            print(w["Symbol"], "자료 없음"); continue
        rec = json.load(open(p, encoding="utf-8"))
        t0 = time.time()
        rr = run(rec, vix)
        print(f"{rec['symbol']:10s} {rec['name']:8s} 일봉 {len(rec['rows']):,} 시험 {len(rr):,} ({time.time() - t0:.0f}초)")
        all_recs += rr
    if "--no-report" in sys.argv:
        S = {}
        for kd in ("지수", "개별 종목", "레버리지 ETF", "코인"):
            for H in HS:
                rr = [r for r in all_recs if r["kind"] == kd and r["H"] == H]
                if len(rr) >= 50:
                    S[(kd, H)] = summarize(rr)
    else:
        json.dump(all_recs, open(data / "forecast_check.json", "w", encoding="utf-8"), ensure_ascii=False)
        S = report(all_recs, HERE / "FORECAST-CHECK.md")
    print(f"비슷한 날 수 K = {K}")
    for (kd, H), s in S.items():
        print(f"{kd:8s} H={H:3d} n={s['n']:5d} 오를확률 기술 M2 {s['brier']['M2']['skill']:+.3f} M3 {s['brier']['M3']['skill']:+.3f} | "
              f"범위 M1 {s['range']['M1']['skill']:+.3f} M2 {s['range']['M2']['skill']:+.3f} M3 {s['range']['M3']['skill']:+.3f} M4 {s['range']['M4']['skill']:+.3f} | "
              f"하락 M1 {s['mdd']['M1']['skill']:+.3f} M4 {s['mdd']['M4']['skill']:+.3f}")


if __name__ == "__main__":
    main()
