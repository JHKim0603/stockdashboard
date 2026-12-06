"""QQQ·SPY 매수 지표 검토(2026-12-05). 사용자 요청: "특히 qqq SPY의 매수신호를 줄 수 있는 지표도 검토해줘 반영해줘 이제 지수투자 위주로 진행할거야"

후보 지표 13개를 S&P 500(1950년~)과 나스닥100(1985년~) 일봉으로 검증한다. 기준값과 통과 조건은 결과를 보기 전에 정했다(아래 SIGNALS, PASS).
- 사건: 지표가 새로 켜진 날. 같은 지표가 20거래일 안에 다시 켜지면 하나로 본다(backtest.py 와 같음).
- 결과: 그날 종가에 샀다면 1개월·3개월·6개월·1년(달력 30·91·182·365일 뒤 첫 거래일 종가) 뒤 등락, 산 뒤 3개월 안 가장 낮은 저가.
- 견줌: 같은 지수의 모든 날(그 지표를 셀 수 있는 기간). 백분위는 신호 날 결과가 모든 날 가운데 몇 번째쯤인지(50 이면 아무 날이나 산 것과 같음).
- 95% 구간: 사건을 연도 묶음으로 다시 뽑아(2,000번) 구한다.
- 적립식 비교: 매달 첫 거래일에 같은 금액을 넣을 때, 바로 다 사는 것과 절반을 현금으로 모아 두었다가 지표가 켜진 날 모두 사는 것을
  SPY·QQQ(배당 포함 가격, 현금은 3개월 국채 금리)로 10년씩 견준다.
- 보유 기준: 200일선(1% 띠)과 10개월선(월말) 아래에서 현금으로 있는 규칙이 계속 보유보다 손실을 줄였는지 본다.

사용: py -X utf8 backtest/index_signals.py backtest/data/index --fetch   # 자료 받기 + 검증(몇 분)
      py -X utf8 backtest/index_signals.py backtest/data/index           # 받은 자료로 검증만
결과: backtest/INDEX-SIGNALS.md, index-signal-stats.json(대시보드가 지표 옆 검증 성적으로 씀)
"""
import bisect
import datetime as dt
import json
import math
import pathlib
import random
import statistics as stt
import sys
import time
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
COOL = 20
HZ = [("1개월", 30), ("3개월", 91), ("6개월", 182), ("1년", 365)]
SERIES = {  # 이름: (야후 기호, 받기 시작, 검증 시작)
    "S&P 500": ("^GSPC", "1949-01-01", "1950-01-01"),
    "나스닥100": ("^NDX", "1985-01-01", "1985-01-01"),
    "SPY": ("SPY", "1993-01-01", "1993-01-01"),
    "QQQ": ("QQQ", "1999-01-01", "1999-01-01"),
    "VIX": ("^VIX", "1990-01-01", "1990-01-01"),
    "VIX3M": ("^VIX3M", "2006-01-01", "2006-01-01"),
    "국채 3개월": ("^IRX", "1960-01-01", "1960-01-01"),
}
MAIN = ["S&P 500", "나스닥100"]
PERIODS = {"S&P 500": [("1950~1989", "1950", "1989"), ("1990~2007", "1990", "2007"), ("2008~2026", "2008", "2026")],
           "나스닥100": [("1985~2007", "1985", "2007"), ("2008~2026", "2008", "2026")]}

# 후보 지표: (키, 이름, 분류). 기준값은 흔히 쓰는 값 하나만 쓴다(결과를 보고 고르지 않음).
SIGNALS = [
    ("dd10", "고점 대비 −10%", "하락 폭"),
    ("dd20", "고점 대비 −20%", "하락 폭"),
    ("dd30", "고점 대비 −30%", "하락 폭"),
    ("ma200x10", "200일선보다 10% 넘게 아래", "하락 폭"),
    ("rsi14", "RSI(14) 30 이하", "과매도"),
    ("rsi2", "200일선 위에서 RSI(2) 10 이하", "과매도"),
    ("bb", "볼린저 밴드 하단 아래(20일, 2배)", "과매도"),
    ("r20", "20거래일 −10% 이상 급락", "과매도"),
    ("vix30", "VIX 30 이상", "공포"),
    ("vix40", "VIX 40 이상", "공포"),
    ("vixinv", "VIX 기간 구조 역전(VIX ≥ VIX3M)", "공포"),
    ("ma200up", "200일선 회복(20거래일 넘게 아래 있다가 위로)", "추세"),
    ("golden", "골든크로스(50일선이 200일선 위로)", "추세"),
]
# 통과 조건(미리 정함): 두 지수 모두 사건 8번 이상, 1년 백분위 평균 55 이상, 3개월 백분위 평균 50 이상,
# 1년 뒤 오른 비율이 평소 이상, S&P 500 세 시기 가운데 두 시기 이상에서 1년 백분위 평균 50 초과.
PASS = {"n": 8, "pct1y": 55, "pct3m": 50, "periods": 2}
# 보유 기준 통과 조건(미리 정함): SPY·QQQ 모두 최대 낙폭이 계속 보유의 3분의 2 이하이고, 연 수익률이 계속 보유보다 1.0%p 넘게 낮지 않음.
TPASS = {"mddRatio": 2 / 3, "cagrGap": -0.01}


def ymd(ts, off=0):
    return (dt.datetime(1970, 1, 1) + dt.timedelta(seconds=ts + off)).strftime("%Y-%m-%d")


def p1_of(day):
    return int((dt.datetime.fromisoformat(day) - dt.datetime(1970, 1, 1)).total_seconds())


def fetch_one(sym, start, tries=3):
    """[[날짜, 종가, 저가, 고가, 배당 포함 종가], ...]"""
    url = ("https://query1.finance.yahoo.com/v8/finance/chart/" + urllib.parse.quote(sym) +
           f"?interval=1d&period1={p1_of(start)}&period2={int(time.time())}")
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    for t in range(tries):
        try:
            r = json.loads(urllib.request.urlopen(req, timeout=60).read())["chart"]["result"][0]
            break
        except Exception as e:
            print(sym, "retry", e); time.sleep(3)
    else:
        return None
    q = r["indicators"]["quote"][0]
    adj = (r["indicators"].get("adjclose") or [{}])[0].get("adjclose") or q["close"]
    off = r["meta"].get("gmtoffset", 0)
    rows = {}
    for ts, c, lo, hi, a in zip(r["timestamp"], q["close"], q["low"], q["high"], adj):
        if c is None or c <= 0:
            continue
        d = ymd(ts, off)
        rows[d] = [d, c, lo if lo and lo > 0 else c, hi if hi and hi > 0 else c, a if a else c]
    return [rows[k] for k in sorted(rows)]


def load(data):
    out = {}
    for nm, (sym, _, since) in SERIES.items():
        p = data / (sym.replace("^", "_") + ".json")
        rows = [r for r in json.load(open(p, encoding="utf-8")) if r[0] >= since]
        out[nm] = rows
    return out


# ---- 지표 계산 ---------------------------------------------------------------------------------------
def sma(x, w):
    out = [None] * len(x); s = 0.0
    for i, v in enumerate(x):
        s += v
        if i >= w: s -= x[i - w]
        if i >= w - 1: out[i] = s / w
    return out


def rsi(c, w):
    out = [None] * len(c)
    if len(c) <= w: return out
    g = [max(0.0, c[i] - c[i - 1]) for i in range(1, len(c))]
    l = [max(0.0, c[i - 1] - c[i]) for i in range(1, len(c))]
    ag, al = sum(g[:w]) / w, sum(l[:w]) / w
    for i in range(w, len(c)):
        if i > w:
            ag = (ag * (w - 1) + g[i - 1]) / w; al = (al * (w - 1) + l[i - 1]) / w
        out[i] = 100.0 if al == 0 else 100 - 100 / (1 + ag / al)
    return out


def ffill_on(dates, rows):
    """다른 자료(VIX 등)를 이 날짜들에 맞춘다(그날 값이 없으면 직전 값)."""
    ds = [r[0] for r in rows]; vs = [r[1] for r in rows]
    out = []
    for d in dates:
        k = bisect.bisect_right(ds, d) - 1
        out.append(vs[k] if k >= 0 and (dt.date.fromisoformat(d) - dt.date.fromisoformat(ds[k])).days <= 7 else None)
    return out


def indicators(rows, vix, vix3m):
    d = [r[0] for r in rows]; c = [r[1] for r in rows]; lo = [r[2] for r in rows]; hi = [r[3] for r in rows]
    n = len(c)
    dd_ = [None] * n; dq = []
    dates = [dt.date.fromisoformat(x) for x in d]
    for i in range(n):
        while dq and hi[dq[-1]] <= hi[i]: dq.pop()
        dq.append(i)
        while dates[dq[0]] < dates[i] - dt.timedelta(days=365): dq.pop(0)
        dd_[i] = max(0.0, (1 - c[i] / hi[dq[0]]) * 100) if i >= 250 else None
    m20, m50, m200 = sma(c, 20), sma(c, 50), sma(c, 200)
    sd20 = [None] * n
    for i in range(19, n):
        w = c[i - 19:i + 1]; mu = m20[i]
        sd20[i] = math.sqrt(sum((x - mu) ** 2 for x in w) / 20)
    r14, r2 = rsi(c, 14), rsi(c, 2)
    V = ffill_on(d, vix) if vix else [None] * n
    V3 = ffill_on(d, vix3m) if vix3m else [None] * n
    below = [0] * n
    for i in range(1, n):
        below[i] = below[i - 1] + 1 if (m200[i] is not None and c[i] < m200[i]) else 0
    cond = {k: [None] * n for k, _, _ in SIGNALS}
    for i in range(250, n):
        cond["dd10"][i] = dd_[i] >= 10
        cond["dd20"][i] = dd_[i] >= 20
        cond["dd30"][i] = dd_[i] >= 30
        cond["ma200x10"][i] = c[i] < m200[i] * 0.9
        cond["rsi14"][i] = r14[i] <= 30
        cond["rsi2"][i] = r2[i] <= 10 and c[i] > m200[i]
        cond["bb"][i] = c[i] < m20[i] - 2 * sd20[i]
        cond["r20"][i] = c[i] / c[i - 20] - 1 <= -0.10
        if V[i] is not None:
            cond["vix30"][i] = V[i] >= 30
            cond["vix40"][i] = V[i] >= 40
            if V3[i] is not None:
                cond["vixinv"][i] = V[i] >= V3[i]
        cond["ma200up"][i] = c[i] > m200[i] and below[i - 1] > 20
        cond["golden"][i] = m50[i] > m200[i]
    return {"d": d, "c": c, "lo": lo, "dates": dates, "cond": cond, "dd": dd_, "m200": m200, "m50": m50, "m20": m20, "sd20": sd20,
            "r14": r14, "r2": r2, "vix": V, "vix3m": V3, "below": below}


def events_of(cond):
    """새로 켜진 날(어제는 꺼짐). 20거래일 안에 다시 켜지면 하나로 본다."""
    ev, last = [], None
    for i in range(1, len(cond)):
        if cond[i] and cond[i - 1] is False:
            if last is not None and i - last <= COOL:
                last = i; continue
            last = i; ev.append(i)
    return ev


def fwd(dates, i, days):
    j = bisect.bisect_left(dates, dates[i] + dt.timedelta(days=days), i + 1)
    return j if j < len(dates) else None


def outcomes(X):
    d, c, lo = X["dates"], X["c"], X["lo"]
    n = len(c)
    out = []
    for i in range(n):
        o = {}
        for lab, days in HZ:
            k = fwd(d, i, days)
            o[lab] = c[k] / c[i] - 1 if k is not None else None
        k3 = fwd(d, i, 91)
        o["mae3"] = min(lo[i + 1:k3 + 1]) / c[i] - 1 if k3 is not None else None
        out.append(o)
    return out


def midpct(arr, v):
    return (bisect.bisect_left(arr, v) + bisect.bisect_right(arr, v)) / 2 / len(arr) * 100


def boot_ci(ev_by_year, fn, reps=2000, seed=7):
    years = list(ev_by_year)
    if len(years) < 3: return (None, None)
    rnd = random.Random(seed); vals = []
    for _ in range(reps):
        pick = [x for _ in years for x in ev_by_year[rnd.choice(years)]]
        v = fn(pick)
        if v is not None: vals.append(v)
    vals.sort()
    return (vals[int(len(vals) * 0.025)], vals[int(len(vals) * 0.975) - 1]) if vals else (None, None)


def evaluate(X, O, key, lo_year=None, hi_year=None):
    cond = X["cond"][key]
    valid = [i for i in range(len(cond)) if cond[i] is not None and (lo_year is None or lo_year <= X["d"][i][:4] <= hi_year)]
    if not valid: return None
    vset = set(valid)
    base = {lab: sorted(O[i][lab] for i in valid if O[i][lab] is not None) for lab, _ in HZ}
    ev = [i for i in events_of(cond) if i in vset]
    res = {"n": len(ev), "from": X["d"][valid[0]], "dates": [X["d"][i] for i in ev]}
    for lab, _ in HZ:
        b = base[lab]
        e = [i for i in ev if O[i][lab] is not None]
        if not b or not e:
            res[lab] = None; continue
        rets = [O[i][lab] for i in e]
        pcts = [midpct(b, O[i][lab]) for i in e]
        res[lab] = {"n": len(e), "hit": sum(r > 0 for r in rets) / len(e), "baseHit": sum(r > 0 for r in b) / len(b),
                    "med": stt.median(rets), "baseMed": stt.median(b), "pct": stt.mean(pcts)}
        byy = {}
        for i, p, r in zip(e, pcts, rets):
            byy.setdefault(X["d"][i][:4], []).append((p, r))
        res[lab]["pctCI"] = boot_ci(byy, lambda xs: stt.mean(p for p, _ in xs) if xs else None)
        bh = res[lab]["baseHit"]
        res[lab]["hitCI"] = boot_ci(byy, lambda xs: (sum(r > 0 for _, r in xs) / len(xs) - bh) if xs else None)
    m = [O[i]["mae3"] for i in ev if O[i]["mae3"] is not None]
    bm = sorted(O[i]["mae3"] for i in valid if O[i]["mae3"] is not None)
    res["mae3"] = {"med": stt.median(m), "p10": sorted(m)[int(len(m) * 0.1)], "baseMed": stt.median(bm)} if m else None
    res["onShare"] = sum(1 for i in valid if cond[i]) / len(valid)
    return res


# ---- 적립식 비교와 보유 기준 --------------------------------------------------------------------------
def cash_rate(dates, irx):
    """날마다 붙는 현금 이자(3개월 국채 연 금리 → 하루치)."""
    r = ffill_on(dates, irx)
    return [((1 + (x or 0) / 100) ** (1 / 252) - 1) for x in r]


def dca_compare(X, adj, cr, key, years=10):
    """매달 첫 거래일 1씩. A: 바로 모두 삼. B: 0.5 사고 0.5 는 현금으로 모았다가 지표가 켜진 날 모두 삼."""
    d = X["d"]; n = len(d)
    ev = set(events_of(X["cond"][key])) if key else set()
    first = [i for i in range(1, n) if d[i][:7] != d[i - 1][:7] and X["cond"]["dd10"][i] is not None]
    out = []
    for s_k, s in enumerate(first):
        end_k = s_k + years * 12
        if end_k >= len(first): break
        e = first[end_k]
        months = set(first[s_k:end_k])
        ua = ub = cash = 0.0; spent_idle = 0
        for i in range(s, e + 1):
            cash *= 1 + cr[i]
            if i in months:
                ua += 1 / adj[i]; ub += 0.5 / adj[i]; cash += 0.5
            if i in ev and cash > 0:
                ub += cash / adj[i]; cash = 0.0
            if cash > 0: spent_idle += 1
        wa, wb = ua * adj[e], ub * adj[e] + cash
        out.append({"start": d[s], "ratio": wb / wa - 1, "idle": spent_idle / (e - s + 1)})
    if not out: return None
    r = sorted(x["ratio"] for x in out)
    return {"windows": len(out), "med": stt.median(r), "win": sum(x > 0 for x in r) / len(r), "worst": r[0], "best": r[-1],
            "from": out[0]["start"], "to": out[-1]["start"]}


def timing(X, adj, cr, rule):
    """rule: 'ma200'(매일, 200일선 1% 띠, 다음 날 종가에 바꿈) 또는 'm10'(월말 종가가 10개월 평균 위면 다음 달 보유)."""
    d, c = X["d"], X["c"]; n = len(d)
    hold = [True] * n
    if rule == "ma200":
        m = sma(adj, 200); state = True
        for i in range(n):
            if m[i] is not None:
                if state and adj[i] < m[i] * 0.99: state = False
                elif not state and adj[i] > m[i] * 1.01: state = True
            hold[i] = state
    else:
        ends = [i for i in range(n - 1) if d[i][:7] != d[i + 1][:7]]
        state = True; k = 0
        for j, e in enumerate(ends):
            if j >= 9:
                avg = sum(adj[x] for x in ends[j - 9:j + 1]) / 10
                state = adj[e] > avg
            nxt = ends[j + 1] if j + 1 < len(ends) else n - 1
            for i in range(e + 1, nxt + 1):
                hold[i] = state
    start = 250
    v_bh, v_r = [1.0], [1.0]; switches = 0
    for i in range(start + 1, n):
        rr = adj[i] / adj[i - 1] - 1
        v_bh.append(v_bh[-1] * (1 + rr))
        pos = hold[i - 2] if i - 2 >= 0 else True  # 어제 종가 기준 판단 → 오늘 종가에 바꿈 → 내일부터 반영
        v_r.append(v_r[-1] * (1 + (rr if pos else cr[i])))
        if hold[i - 1] != hold[i - 2]: switches += 1
    yrs = (X["dates"][-1] - X["dates"][start]).days / 365.25

    def stats(v):
        peak, mdd = v[0], 0.0
        for x in v:
            peak = max(peak, x); mdd = min(mdd, x / peak - 1)
        yr = {}
        for i, x in zip(range(start, n), v):
            yr[d[i][:4]] = yr.get(d[i][:4], [x, x]); yr[d[i][:4]][1] = x
        yret = [b / a - 1 for a, b in yr.values()]
        return {"cagr": v[-1] ** (1 / yrs) - 1, "mdd": mdd, "lossYears": sum(1 for x in yret[1:] if x < 0), "worstYear": min(yret[1:])}
    return {"from": d[start], "bh": stats(v_bh), "rule": stats(v_r), "inShare": sum(hold[start:]) / (n - start),
            "switchesPerYear": switches / yrs}


# ---- 보고서 -----------------------------------------------------------------------------------------
def pc(v, nd=0):
    return "–" if v is None else (f"{v * 100:.{nd}f}%")


def sp(v, nd=1):
    return "–" if v is None else ("+" if v > 0 else "−" if v < 0 else "") + f"{abs(v) * 100:.{nd}f}%"


def main():
    data = pathlib.Path(sys.argv[1]); data.mkdir(parents=True, exist_ok=True)
    if "--fetch" in sys.argv:
        for nm, (sym, start, _) in SERIES.items():
            rows = fetch_one(sym, start)
            json.dump(rows, open(data / (sym.replace("^", "_") + ".json"), "w", encoding="utf-8"))
            print(nm, sym, len(rows), rows[0][0], rows[-1][0]); time.sleep(0.5)
    S = load(data)
    vix = [[r[0], r[1]] for r in S["VIX"]]; vix3m = [[r[0], r[1]] for r in S["VIX3M"]]
    irx = [[r[0], r[1]] for r in S["국채 3개월"]]
    res, per, X_of, O_of = {}, {}, {}, {}
    for nm in MAIN + ["SPY", "QQQ"]:
        X = indicators(S[nm], vix, vix3m); O = outcomes(X)
        X_of[nm], O_of[nm] = X, O
    for nm in MAIN:
        res[nm] = {k: evaluate(X_of[nm], O_of[nm], k) for k, _, _ in SIGNALS}
        per[nm] = {k: {lab: evaluate(X_of[nm], O_of[nm], k, a, b) for lab, a, b in PERIODS[nm]} for k, _, _ in SIGNALS}
        print(nm, "done")
    verdict = {}
    for k, name, _ in SIGNALS:
        why = []
        for nm in MAIN:
            r = res[nm][k]
            if r is None or r["n"] < PASS["n"]: why.append(f"{nm} {0 if r is None else r['n']}번만 켜짐(기준 {PASS['n']}번)"); continue
            y, q = r["1년"], r["3개월"]
            if y is None or y["pct"] < PASS["pct1y"]: why.append(f"{nm} 1년 백분위 {y['pct']:.0f}(기준 {PASS['pct1y']})" if y else f"{nm} 1년 자료 없음")
            if q is None or q["pct"] < PASS["pct3m"]: why.append(f"{nm} 3개월 백분위 {q['pct']:.0f}(기준 {PASS['pct3m']})" if q else f"{nm} 3개월 자료 없음")
            nd = 1 if y is not None and pc(y["hit"]) == pc(y["baseHit"]) else 0  # 반올림하면 같아 보일 때는 소수 첫째 자리까지
            if y is not None and y["hit"] < y["baseHit"]: why.append(f"{nm} 1년 뒤 오른 비율 {pc(y['hit'], nd)}로 평소 {pc(y['baseHit'], nd)}보다 낮음")
        good = sum(1 for lab, a, b in PERIODS["S&P 500"] if per["S&P 500"][k][lab] and per["S&P 500"][k][lab]["1년"] and per["S&P 500"][k][lab]["1년"]["pct"] > 50)
        nper = sum(1 for lab, a, b in PERIODS["S&P 500"] if per["S&P 500"][k][lab] and per["S&P 500"][k][lab]["n"] > 0)
        if good < min(PASS["periods"], max(1, nper)): why.append(f"S&P 500 시기 {nper}곳 중 {good}곳만 나음")
        verdict[k] = {"pass": not why, "why": why}
    # 적립식 비교와 보유 기준
    cr = {nm: cash_rate(X_of[nm]["d"], irx) for nm in ["SPY", "QQQ"]}
    adj = {nm: [r[4] for r in S[nm]] for nm in ["SPY", "QQQ"]}
    dca = {nm: {k: dca_compare(X_of[nm], adj[nm], cr[nm], k) for k, _, _ in SIGNALS} for nm in ["SPY", "QQQ"]}
    tim = {nm: {rule: timing(X_of[nm], adj[nm], cr[nm], rule) for rule in ("ma200", "m10")} for nm in ["SPY", "QQQ"]}
    gs = X_of["S&P 500"]; gs_cr = cash_rate(gs["d"], irx)
    tim["S&P 500(배당 빠짐)"] = {rule: timing(gs, gs["c"], gs_cr, rule) for rule in ("ma200", "m10")}
    tverdict = {rule: all(abs(tim[nm][rule]["rule"]["mdd"]) <= abs(tim[nm][rule]["bh"]["mdd"]) * TPASS["mddRatio"] and
                          tim[nm][rule]["rule"]["cagr"] - tim[nm][rule]["bh"]["cagr"] >= TPASS["cagrGap"] for nm in ("SPY", "QQQ"))
                for rule in ("ma200", "m10")}
    print("dca/timing done", tverdict)
    cmb = {nm: combo(X_of[nm], O_of[nm]) for nm in MAIN}
    print("combo", {nm: {k: (v["n"], v["hit"]) for k, v in cmb[nm]["cells"].items()} for nm in MAIN})
    rc = {nm: rulecard(X_of[nm], adj[nm], cr[nm]) for nm in ["SPY", "QQQ"]}
    print("rulecard", {nm: {k: v for k, v in r.items() if k != "series"} for nm, r in rc.items() if r})
    write_md(res, per, verdict, dca, tim, tverdict, cmb, rc)
    write_stats(res, verdict, dca, tim, X_of, tverdict, cmb, rc)


def write_md(res, per, verdict, dca, tim, tverdict, cmb, rc):
    L = ["# QQQ·SPY 매수 지표 검토 (2026-12-05)", "",
         "사용자 요청: \"특히 qqq SPY의 매수신호를 줄 수 있는 지표도 검토해줘 반영해줘 이제 지수투자 위주로 진행할거야\". 스크립트는 `backtest/index_signals.py` 입니다.", "",
         "## 방법", "",
         "- 자료: S&P 500 지수(1950년~, SPY 의 기준 지수)와 나스닥100 지수(1985년~, QQQ 의 기준 지수) 일봉. VIX 는 1990년~, VIX3M 은 2006년~.",
         "- 사건은 지표가 새로 켜진 날입니다. 같은 지표가 20거래일 안에 다시 켜지면 하나로 셉니다. 그날 종가에 샀다고 봅니다.",
         "- 백분위: 신호 날 산 결과가 같은 지수의 모든 날 가운데 몇 번째쯤인지입니다. 50 이면 아무 날이나 산 것과 같고 60 이면 상위 40% 수준입니다.",
         "  모든 날은 그 지표를 셀 수 있는 기간만 씁니다(VIX 지표는 1990년부터).",
         "- 95% 구간은 사건을 연도 묶음으로 다시 뽑아(2,000번) 구했습니다. 하락장 한 번에 사건이 몰리므로 사건 수보다 서로 다른 시기 수가 중요합니다.",
         "  서로 다른 시기는 앞 사건과 180일 넘게 떨어진 사건부터 새로 셉니다.",
         "- 후보 13개를 한꺼번에 시험해서, 하나쯤은 우연히 통과할 수 있습니다. 통과한 지표도 서로 다른 시기 수를 함께 봅니다.",
         f"- 통과 조건(결과를 보기 전에 정함): 두 지수 모두 사건 {PASS['n']}번 이상, 1년 백분위 평균 {PASS['pct1y']} 이상, 3개월 백분위 평균 {PASS['pct3m']} 이상,",
         f"  1년 뒤 오른 비율이 평소 이상, S&P 500 세 시기(1950~1989, 1990~2007, 2008~2026) 가운데 {PASS['periods']}곳 이상에서 1년 백분위 평균 50 초과.",
         "- 가격 지수라 배당은 빠져 있습니다. 신호 날과 모든 날을 같은 방식으로 재므로 견주기에는 영향이 작습니다.", ""]
    L += ["## 1. 지표별 결과", "",
          "| 지표 | 지수 | 사건 (서로 다른 시기) | 켜져 있던 날 | 3개월 백분위 | 1년 백분위 (95% 구간) | 1년 뒤 오른 비율 (평소) | 1년 가운데 등락 (평소) | 산 뒤 3개월 안 추가 하락 가운데 (나쁜 10%) | 판정 |",
          "|---|---|---:|---:|---:|---|---|---|---|---|"]
    for k, name, _ in SIGNALS:
        for j, nm in enumerate(MAIN):
            r = res[nm][k]
            first = name if j == 0 else ""
            judge = ("**통과**" if verdict[k]["pass"] else "넣지 않음") if j == 0 else ""
            if r is None or r["n"] == 0:
                L.append(f"| {first} | {nm} | 0 | – | – | – | – | – | – | {judge} |"); continue
            y, q, m = r["1년"], r["3개월"], r["mae3"]
            c_q = f"{q['pct']:.0f}" if q else "–"
            if y:
                lo, hi = y["pctCI"]
                c_y = f"{y['pct']:.0f}" + (f" ({lo:.0f}~{hi:.0f})" if lo is not None else "")
                c_hit = f"{pc(y['hit'])} ({pc(y['baseHit'])})"
                c_med = f"{sp(y['med'])} ({sp(y['baseMed'])})"
            else:
                c_y = c_hit = c_med = "–"
            c_m = f"{sp(m['med'])} ({sp(m['p10'])})" if m else "–"
            L.append(f"| {first} | {nm} | {r['n']} ({episodes(r['dates'])}) | {pc(r['onShare'])} | {c_q} | {c_y} | {c_hit} | {c_med} | {c_m} | {judge} |")
    L += ["", "넣지 않은 이유:", ""]
    for k, name, _ in SIGNALS:
        if not verdict[k]["pass"]:
            L.append(f"- {name}: " + ", ".join(verdict[k]["why"]))
    L += ["", "## 2. 시기별 1년 백분위 평균 (사건 수)", "", "| 지표 | " + " | ".join(f"S&P 500 {lab}" for lab, _, _ in PERIODS["S&P 500"]) + " | " +
          " | ".join(f"나스닥100 {lab}" for lab, _, _ in PERIODS["나스닥100"]) + " |", "|---|" + "---:|" * (len(PERIODS["S&P 500"]) + len(PERIODS["나스닥100"]))]
    for k, name, _ in SIGNALS:
        cells = []
        for nm in MAIN:
            for lab, _, _ in PERIODS[nm]:
                r = per[nm][k][lab]
                cells.append(f"{r['1년']['pct']:.0f} ({r['n']})" if r and r["1년"] else (f"– ({r['n']})" if r else "–"))
        L.append(f"| {name} | " + " | ".join(cells) + " |")
    L += ["", "## 3. 기간별 백분위 (S&P 500 / 나스닥100)", "", "| 지표 | 1개월 | 3개월 | 6개월 | 1년 |", "|---|---|---|---|---|"]
    for k, name, _ in SIGNALS:
        cells = []
        for lab, _ in HZ:
            a, b = res["S&P 500"][k], res["나스닥100"][k]
            f = lambda r: f"{r[lab]['pct']:.0f}" if r and r.get(lab) else "–"
            cells.append(f"{f(a)} / {f(b)}")
        L.append(f"| {name} | " + " | ".join(cells) + " |")
    L += ["", "## 4. 적립식에서 써 보면", "",
          "매달 첫 거래일에 같은 금액을 넣는다고 보고, 바로 모두 사는 것과 절반은 사고 절반은 현금(3개월 국채 금리)으로 모아 두었다가 지표가 켜진 날 모두 사는 것을",
          "10년씩 견줬습니다(매달 시작을 바꿔 가며). SPY·QQQ 배당 포함 가격입니다. '나음'은 모아 두는 쪽 10년 뒤 평가액이 더 큰 비율입니다.", "",
          "| 지표 | SPY 10년 뒤 차이 가운데 | SPY 나음 | SPY 가장 나쁨 | QQQ 10년 뒤 차이 가운데 | QQQ 나음 | QQQ 가장 나쁨 |", "|---|---:|---:|---:|---:|---:|---:|"]
    for k, name, _ in SIGNALS:
        a, b = dca["SPY"][k], dca["QQQ"][k]
        f = lambda x: f"{sp(x['med'])} | {pc(x['win'])} | {sp(x['worst'])}" if x else "– | – | –"
        L.append(f"| {name} | {f(a)} | {f(b)} |")
    a, b = dca["SPY"]["dd10"], dca["QQQ"]["dd10"]
    L += ["", f"10년 구간은 SPY {a['windows']}개({a['from'][:7]}~{a['to'][:7]} 시작), QQQ {b['windows']}개({b['from'][:7]}~{b['to'][:7]} 시작)입니다. 구간이 겹쳐 서로 독립은 아닙니다.", ""]
    L += ["## 5. 보유 기준(손실 회피)", "",
          "추세가 꺾이면 현금(3개월 국채 금리)으로 있다가 돌아오는 규칙입니다. 200일선은 매일 종가가 200일선보다 1% 넘게 아래면 다음 날 팔고 1% 넘게 위면 다음 날 삽니다.",
          "10개월선은 월말 종가가 10개월 평균 위면 다음 달 보유, 아래면 현금입니다.",
          "통과 조건(결과를 보기 전에 정함): SPY·QQQ 모두 최대 낙폭이 계속 보유의 3분의 2 이하이고, 연 수익률이 계속 보유보다 1.0%p 넘게 낮지 않을 것.", "",
          "| 규칙 | 판정 |", "|---|---|",
          f"| 200일선(1% 띠) | {'**통과**' if tverdict['ma200'] else '넣지 않음'} |",
          f"| 10개월선(월말) | {'**통과**' if tverdict['m10'] else '넣지 않음'} |", "",
          "| 자료 | 규칙 | 시작 | 연 수익률 (계속 보유) | 최대 낙폭 (계속 보유) | 손실 난 해 (계속 보유) | 가장 나쁜 해 (계속 보유) | 보유한 날 | 해마다 바꾼 횟수 |",
          "|---|---|---|---|---|---|---|---:|---:|"]
    for nm, rr in tim.items():
        for rule, t in rr.items():
            b, r = t["bh"], t["rule"]
            L.append(f"| {nm} | {'200일선' if rule == 'ma200' else '10개월선'} | {t['from'][:4]} | {sp(r['cagr'])} ({sp(b['cagr'])}) | {sp(r['mdd'], 0)} ({sp(b['mdd'], 0)}) | "
                     f"{r['lossYears']} ({b['lossYears']}) | {sp(r['worstYear'], 0)} ({sp(b['worstYear'], 0)}) | {pc(t['inShare'])} | {t['switchesPerYear']:.1f} |")
    L += ["", "S&P 500(배당 빠짐)은 1950년부터의 가격 지수라 계속 보유 쪽 배당(연 2~4%)이 빠져 규칙 쪽에 유리합니다. SPY·QQQ 결과를 기준으로 봅니다.", ""]
    L += ["## 분할 매수 단계와 10개월선을 함께 보면 (2026-12-05)", "",
          "분할 매수 단계(고점 대비 −10·−20·−30%, VIX 40 이상이면 3단계)에 들어간 날을 그 전 월말의 10개월선 위·아래로 나눠 1년 뒤 결과를 셌습니다.",
          "결과를 본 뒤 나눈 것이라 실제 차이는 이보다 작을 수 있습니다. 화면 'QQQ·SPY 매수 지표'의 표와 같은 숫자입니다.", "",
          "| 지수 | 들어간 때 | 횟수 | 1년 뒤 오른 비율 | 1년 가운데 등락 |", "|---|---|---:|---:|---:|"]
    for nm in MAIN:
        cb = cmb[nm]
        for key, lab in (("1-2|위", "1·2단계, 10개월선 위"), ("1-2|아래", "1·2단계, 10개월선 아래"), ("3|위", "3단계, 10개월선 위"), ("3|아래", "3단계, 10개월선 아래")):
            v = cb["cells"].get(key)
            if v: L.append(f"| {nm}({cb['from']}~) | {lab} | {v['n']} | {pc(v['hit'])} | {sp(v['med'], 0)} |")
        L.append(f"| {nm}({cb['from']}~) | 아무 날 | {cb['base']['n']} | {pc(cb['base']['hit'])} | {sp(cb['base']['med'], 0)} |")
    L += ["## 내 분할 규칙 성적표 (2026-12-06)", "",
          "목돈 1을 '떨어질 때 사려고' 들고 있을 때 세 가지 넣는 방법의 10년 뒤 금액입니다. 매달 첫 거래일을 시작일로 굴려 가며 셌습니다(창이 겹쳐 서로 독립이 아님).",
          "한 번에: 시작일에 모두. 12개월 나눠: 매달 첫 거래일에 나눠서. 내 분할 규칙: 단계가 처음 켜진 다음 날 누적 30%(1단계)·60%(2단계)·100%(3단계), 남은 돈은 현금(3개월 국채 이자).",
          "배당 포함 ETF 가격, 세금·수수료·환율은 뺐습니다. 방법과 적을 숫자는 결과를 보기 전에 정했습니다.", "",
          "| ETF | 시작 | 창 | 10년 뒤 가운데: 한 번에 / 12개월 / 규칙 | 규칙이 한 번에보다 많았던 창 | 규칙이 12개월보다 많았던 창 | 끝까지 다 못 넣음 | 한 번도 못 넣음 | 최대 낙폭 가운데: 한 번에 / 규칙 |",
          "|---|---|---:|---|---:|---:|---:|---:|---|"]
    for nm, r in rc.items():
        if not r: continue
        m = r["med"]
        L.append(f"| {nm} | {r['from']}~{r['to']} | {r['windows']} | {m['a']:.2f} / {m['b']:.2f} / {m['c']:.2f} | {pc(r['winA'])} (같음 {pc(r['tieA'])}) | "
                 f"{pc(r['winB'])} (가운데 {sp(r['vsB']['med'], 0)}) | {pc(r['notFull'])} | {pc(r['none'])} | {sp(r['mdd']['a'], 0)} / {sp(r['mdd']['c'], 0)} |")
    L += [""]
    L += ["## 읽을 때 주의할 점", "",
          "- 미국 지수는 지난 70년 동안 크게 올랐습니다. '떨어질 때 사기'는 그 덕을 본 것이고, 오래 오르지 못한 시장(코스피 2011~2016, 일본 1990~2012)에서는 다를 수 있습니다.",
          "- 하락장 수는 S&P 500 약세장(−20%) 기준 1950년 이후 열 번 남짓입니다. 사건 수가 많아 보여도 서로 다른 하락장 수는 적습니다.",
          "- 수수료, 세금, 환율은 반영하지 않았습니다. 과거 결과가 앞으로의 결과를 보장하지 않습니다.", ""]
    (ROOT / "backtest" / "INDEX-SIGNALS.md").write_text("\n".join(L), encoding="utf-8", newline="\r\n")
    print("INDEX-SIGNALS.md")


def stage_rule():
    """분할 매수 단계 규칙(buy-rules.json 의 dip): 하락 기준(%), VIX 기준, VIX 기준을 넘을 때의 단계."""
    rules = json.load(open(ROOT / "buy-rules.json", encoding="utf-8")).get("dip", {})
    vr = rules.get("vixRule") or {}
    return [float(x) for x in rules.get("drawdownSteps", [10, 20, 30])], float(vr.get("vix", 1e9)), int(vr.get("level", 3))


def stage_levels(X):
    """날마다 분할 단계(0~3, 52주 고점 자료가 모자라면 None). 대시보드와 같은 규칙: 52주 고점 대비 하락 단계,
    미국 지수는 VIX 가 dip.vixRule.vix 이상이면 그 단계. combo 와 scripts/index_signals_live.py(상장 이후 3단계 그림)가 같이 쓴다."""
    steps, vlim, vlv = stage_rule()
    dd, V = X["dd"], X["vix"]
    lv = [None] * len(dd)
    for i in range(len(dd)):
        if dd[i] is None: continue
        k = sum(1 for s_ in steps if dd[i] >= s_)
        if V[i] is not None and V[i] >= vlim: k = max(k, vlv)
        lv[i] = min(3, k)
    return lv


def stage_entries(lv):
    """단계가 오른 날(위치). 같은 단계가 20거래일 안에 다시 켜지면 하나로 본다(backtest.py 와 같음)."""
    out, last = [], {}
    for i in range(1, len(lv)):
        if lv[i] is None or lv[i - 1] is None or lv[i] <= lv[i - 1] or lv[i] < 1: continue
        k = lv[i]
        if k in last and i - last[k] <= COOL:
            last[k] = i; continue
        last[k] = i
        out.append(i)
    return out


def combo(X, O):
    """분할 매수 단계에 들어간 날을 그 전 월말의 10개월선 위·아래로 나눈 1년 뒤 결과(2026-12-05, 화면 '단계와 10개월선을 함께 보면').
    단계는 대시보드와 같은 규칙(stage_levels)이고, 단계가 오른 날을 세며 같은 단계가 20거래일 안에 다시 켜지면 하나로 본다(stage_entries).
    10개월선은 월말 종가 기준. 결과를 본 뒤 나눈 것이라 화면과 문서에 그 점을 적는다."""
    d, c = X["d"], X["c"]
    n = len(c)
    lv = stage_levels(X)
    ends = [i for i in range(n - 1) if d[i][:7] != d[i + 1][:7]]
    at_end = {ends[j]: c[ends[j]] > sum(c[x] for x in ends[j - 9:j + 1]) / 10 for j in range(9, len(ends))}
    hold_at, state = [None] * n, None
    for i in range(n):
        hold_at[i] = state
        if i in at_end: state = at_end[i]
    cells = {}
    for i in stage_entries(lv):
        k = lv[i]
        y = O[i]["1년"]
        if hold_at[i] is None or y is None: continue
        cells.setdefault(("3" if k >= 3 else "1-2") + "|" + ("위" if hold_at[i] else "아래"), []).append(y)
    base = [O[i]["1년"] for i in range(n) if lv[i] is not None and O[i]["1년"] is not None]
    # 비율은 소수 넷째 자리까지(셋째에서 줄이면 47/57=82.46% 가 0.825 → 화면 83% 로 두 번 반올림됐다)
    st = lambda v: {"n": len(v), "hit": round(sum(x > 0 for x in v) / len(v), 4), "med": round(stt.median(v), 4)} if v else None
    return {"from": next(d[i] for i in range(n) if lv[i] is not None)[:4], "base": st(base), "cells": {k: st(v) for k, v in sorted(cells.items())}}


# ---- 내 분할 규칙 성적표(2026-12-06, 사용자: "추천순서대로 적용해줘" — 고도화 추천 8번) ------------------------------------
# 묻는 것: 목돈 1을 '떨어질 때 사려고' 들고 있을 때, 내 분할 규칙대로 넣으면 한 번에 넣거나 12개월에 나눠 넣는 것보다 나았나.
# 결과를 보기 전에 정한 방법(바꾸지 않음):
#  - 자료: SPY·QQQ ETF(배당 포함 가격), 매달 첫 거래일을 시작일로 굴려 가며 10년 뒤 첫 거래일까지. 시작이 겹치므로 창끼리 독립이 아니다.
#  - 한 번에: 시작일 종가에 모두. 12개월 나눠: 시작일부터 12번의 매달 첫 거래일에 남은 현금 ÷ 남은 횟수.
#  - 내 분할 규칙: 화면과 같은 단계(stage_levels, 고점 대비 −10·−20·−30%, 미국 지수는 VIX 40 이상이면 3단계). 시작 뒤 처음 1단계가 켜진
#    다음 날 종가에 누적 30%, 2단계 60%, 3단계 100%(화면 '내 보유'의 기본 비율 30·30·40). 시작일 전날 이미 단계가 켜져 있으면 시작일에 그만큼.
#    산 것은 팔지 않고, 3단계가 안 오면 남은 돈은 현금으로 10년을 보낸다.
#  - 현금은 3개월 국채 금리로 날마다 이자. 세금·수수료·환율은 뺐다.
#  - 무엇이 나와도 그대로 적는다: 10년 뒤 금액 가운데, 규칙이 한 번에·12개월 나눠보다 많았던 창 비율, 끝까지 다 못 넣은 창 비율, 최대 낙폭.
RC_ALLOC = (0.30, 0.30, 0.40)
RC_YEARS = 10


def rulecard(X, adj, cr, years=RC_YEARS, alloc=RC_ALLOC):
    d = X["d"]; n = len(d)
    lv = stage_levels(X)
    cum = [sum(alloc[:k]) for k in range(4)]
    first = [i for i in range(1, n) if d[i][:7] != d[i - 1][:7] and lv[i - 1] is not None]
    rows = []
    for s_k, s in enumerate(first):
        if s_k + years * 12 >= len(first): break
        e = first[s_k + years * 12]
        mb = first[s_k:s_k + 12]
        ua, ub, cb, uc, cc, dep, seen = 1 / adj[s], 0.0, 1.0, 0.0, 1.0, 0.0, 0
        peak, mdd, full, b_left = [1.0] * 3, [0.0] * 3, None, 12
        mb_set = set(mb)
        for i in range(s, e + 1):
            if i > s:
                cb *= 1 + cr[i]; cc *= 1 + cr[i]
            if i in mb_set and b_left:
                ub += cb / b_left / adj[i]; cb -= cb / b_left; b_left -= 1
            seen = max(seen, lv[i - 1] or 0)
            f = cum[min(3, seen)]
            if f > dep + 1e-12 and cc > 0:
                amt = cc if f >= 1 - 1e-12 else cc * (f - dep) / (1 - dep)
                uc += amt / adj[i]; cc -= amt; dep = f
                if dep >= 1 - 1e-12 and full is None: full = i
            for k, v in enumerate((ua * adj[i], ub * adj[i] + cb, uc * adj[i] + cc)):
                peak[k] = max(peak[k], v); mdd[k] = min(mdd[k], v / peak[k] - 1)
        rows.append({"s": d[s][:7], "a": ua * adj[e], "b": ub * adj[e] + cb, "c": uc * adj[e] + cc, "dep": dep,
                     "full": None if full is None else (dt.date.fromisoformat(d[full]) - dt.date.fromisoformat(d[s])).days / 365.25, "mdd": mdd})
    if not rows: return None
    med = lambda v: stt.median(v)
    r4 = lambda v: round(v, 4)
    ca = [x["c"] / x["a"] - 1 for x in rows]; cbr = [x["c"] / x["b"] - 1 for x in rows]
    fulls = [x["full"] for x in rows if x["full"] is not None]
    return {"years": years, "alloc": list(alloc), "windows": len(rows), "from": rows[0]["s"], "to": rows[-1]["s"],
            "med": {k: r4(med([x[k] for x in rows])) for k in "abc"},
            "worst": {k: r4(min(x[k] for x in rows)) for k in "abc"},
            "mdd": {k: r4(med([x["mdd"][j] for x in rows])) for j, k in enumerate("abc")},
            "winA": r4(sum(v > 0.0005 for v in ca) / len(ca)), "winB": r4(sum(v > 0.0005 for v in cbr) / len(cbr)),
            # 시작일 전날 이미 3단계였던 창은 규칙도 시작일에 모두 사서 한 번에와 같다(같음 비율로 따로 적는다)
            "tieA": r4(sum(abs(v) <= 0.0005 for v in ca) / len(ca)),
            "vsA": {"med": r4(med(ca)), "worst": r4(min(ca)), "best": r4(max(ca))},
            "vsB": {"med": r4(med(cbr)), "worst": r4(min(cbr)), "best": r4(max(cbr))},
            "notFull": r4(sum(1 for x in rows if x["dep"] < 1 - 1e-9) / len(rows)),
            "none": r4(sum(1 for x in rows if x["dep"] == 0) / len(rows)),
            "fullMedYears": round(med(fulls), 1) if fulls else None,
            "series": {"s": [x["s"] for x in rows], "a": [round(x["a"], 3) for x in rows], "b": [round(x["b"], 3) for x in rows],
                       "c": [round(x["c"], 3) for x in rows], "dep": [round(x["dep"], 2) for x in rows]}}


def episodes(dates, gap=180):
    """서로 다른 시기 수: 앞 사건과 180일 넘게 떨어지면 새 시기로 센다."""
    n, prev = 0, None
    for d in dates:
        t = dt.date.fromisoformat(d)
        if prev is None or (t - prev).days > gap: n += 1
        prev = t
    return n


def write_stats(res, verdict, dca, tim, X_of, tverdict, cmb, rc):
    items = {}
    for k, name, cat in SIGNALS:
        ent = {"name": name, "cat": cat, "pass": verdict[k]["pass"], "why": verdict[k]["why"], "by": {}}
        for nm, etf in (("S&P 500", "SPY"), ("나스닥100", "QQQ")):
            r = res[nm][k]
            if not r or not r["n"]: continue
            y, q, m = r["1년"], r["3개월"], r["mae3"]
            ent["by"][etf] = {"index": nm, "n": r["n"], "from": r["from"][:4], "episodes": episodes(r["dates"]),
                              "pct1y": round(y["pct"]) if y else None, "pct3m": round(q["pct"]) if q else None,
                              "hit1y": round(y["hit"], 3) if y else None, "baseHit1y": round(y["baseHit"], 3) if y else None,
                              "med1y": round(y["med"], 4) if y else None, "baseMed1y": round(y["baseMed"], 4) if y else None,
                              "mae3": round(m["med"], 4) if m else None, "mae3p10": round(m["p10"], 4) if m else None,
                              "last": r["dates"][-1] if r["dates"] else None}
            dc = dca[etf][k]
            if dc: ent["by"][etf]["dca"] = {"med": round(dc["med"], 4), "win": round(dc["win"], 3), "windows": dc["windows"]}
        items[k] = ent
    tm = {}
    for nm in ("SPY", "QQQ"):
        tm[nm] = {rule: {"from": t["from"][:4], "cagr": round(t["rule"]["cagr"], 4), "cagrBH": round(t["bh"]["cagr"], 4),
                         "mdd": round(t["rule"]["mdd"], 4), "mddBH": round(t["bh"]["mdd"], 4), "inShare": round(t["inShare"], 3),
                         "lossYears": t["rule"]["lossYears"], "lossYearsBH": t["bh"]["lossYears"],
                         "switches": round(t["switchesPerYear"], 1), "pass": tverdict[rule]} for rule, t in tim[nm].items()}
    out = {"//": "backtest/index_signals.py 가 만든 QQQ·SPY 매수 지표 검증 성적입니다. 대시보드 '지수 매수 지표'가 씁니다. 지표나 기준을 바꾸면 다시 만듭니다.",
           "made": X_of["S&P 500"]["d"][-1], "pass": PASS, "items": items, "timing": tm, "combo": cmb, "rulecard": rc}
    (ROOT / "index-signal-stats.json").write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
    print("index-signal-stats.json")


if __name__ == "__main__":
    main()
