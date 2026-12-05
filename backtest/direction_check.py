"""오를 확률(방향) 예상을 방법·종목·기간·시기별로 자세히 검증한다(2026-12-05).

사용자 결정: 오를 확률을 대시보드에 넣는다("B 로 하자 그리고 더 상세히 검증을 해줘").
여기서 가장 나은 방법을 골라 화면에 쓰고, 그 방법의 검증 성적을 화면에 함께 적는다.

방법(모두 시험일까지 결과가 나온 날만 쓴다, walk-forward)
  M0  평소          : 그 종목의 지난 모든 날 가운데 오른 비율
  M0r 최근 5년 평소 : 지난 1,260거래일만
  M2  같은 국면     : 국면(상승장·횡보장·조정·약세장)이 같았던 날
  M3  비슷한 날     : 52주 고점 대비, 200일선 거리, 20일 등락률, 20일 변동성(+미국 VIX)이 가장 가까운 250일
  M5  추세          : 12개월 등락(최근 1개월 뺌)의 부호가 같았던 날(시계열 모멘텀)
  M6  200일선       : 200일선 위·아래가 같았던 날
  M7  통계 모형     : 위 지표와 12개월 등락으로 만든 로지스틱 회귀(능선 벌점 λ = 표본 수 × 0.01, 21거래일마다 다시 맞춤)
  M8  묶음          : M2·M3·M5·M6·M7 의 평균

평가
  - 예측 기술 점수: 1 − 브라이어 점수 ÷ 평소의 브라이어 점수(+면 평소보다 나음). 연도 묶음 부트스트랩 95% 구간.
  - 가려내는 힘(AUC): 오른 때에 더 높은 확률을 줬는지. 0.5 면 동전 던지기, 1 이면 완벽.
  - 5등분: 종목마다 '평소보다 높게 본 정도'로 시험일을 다섯 묶음으로 나눠 실제 오른 비율과 가운데 등락.
  - 보정: 낸 확률 구간별 실제 오른 비율.
  - 시기별(2005~2012, 2013~2019, 2020~2026), 종목별, '이번은 다르다'(different_check.py 기준)별.
  - 사는 규칙: 묶음 확률이 평소보다 5%p 넘게 높을 때만 산 경우, 5%p 넘게 낮을 때 거른 경우의 손실 비율.

사용: py -X utf8 backtest/direction_check.py backtest/data/long   (forecast_check.py --fetch 로 받은 자료)
결과: backtest/DIRECTION-CHECK.md, 저장소 맨 위 backtest-forecast-stats.json(화면 '과거 기반 예상'의 검증 성적)
오늘 예상은 scripts/forecast.py 가 이 파일의 prep·predict·run(live=True)을 그대로 써서 만든다(검증한 계산과 같게).
"""
import json, sys, math, time, pathlib
import numpy as np
from numpy.lib.stride_tricks import sliding_window_view as swv

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import forecast_check as fc  # noqa: E402
import different_check as dc  # noqa: E402

HS = [5, 21, 63, 252]
HNAME = {5: "1주", 21: "1개월", 63: "3개월", 252: "1년"}
K = 250
MIN_POOL = 1000
STEP = 5
REFIT = 21
LIVE_SPAN = 1400   # 오늘 예상(scripts/forecast.py)에서 시험하는 최근 거래일 수('이번은 다르다' 판단에 직전 250번이 필요)
MS = ["M0r", "M2", "M3", "M5", "M6", "M7", "M8"]
MN = {"M0": "평소", "M0r": "최근 5년 평소", "M2": "같은 국면", "M3": "비슷한 날", "M5": "추세(12개월)", "M6": "200일선",
      "M7": "통계 모형", "M8": "묶음"}
KINDS = ["지수", "개별 종목", "레버리지 ETF", "코인"]


def logit_fit(X, y, lam):
    n, d = X.shape
    Xb = np.column_stack([np.ones(n), X])
    w = np.zeros(d + 1)
    R = lam * np.eye(d + 1); R[0, 0] = 0
    for _ in range(30):
        p = 1 / (1 + np.exp(-np.clip(Xb @ w, -30, 30)))
        g = Xb.T @ (p - y) + R @ w
        Hs = (Xb * (p * (1 - p))[:, None]).T @ Xb + R
        st = np.linalg.solve(Hs, g)
        w -= st
        if np.abs(st).max() < 1e-7:
            break
    return w


def prep(rec, vix):
    """시세에서 예상에 쓰는 값을 만든다. 자료가 짧으면 None."""
    rows = rec["rows"]
    dates = [r[0] for r in rows]
    c = np.array([r[1] for r in rows], float)
    lo = np.array([r[2] for r in rows], float)
    lo = np.where(~np.isfinite(lo) | (lo <= 0), c, np.minimum(lo, c))
    n = len(c)
    if n < 252 + MIN_POOL + 30:
        return None
    dd = c / fc.roll_max(c, 252) - 1
    d200 = c / fc.roll_mean(c, 200) - 1
    r20 = np.full(n, np.nan); r20[20:] = c[20:] / c[:-20] - 1
    mom = np.full(n, np.nan); mom[252:] = c[231:n - 21] / c[:n - 252] - 1      # 12개월 등락에서 최근 21거래일 뺌
    lr = np.diff(np.log(c))
    vol = np.full(n, np.nan); vol[20:] = swv(lr, 20).std(axis=1, ddof=1) * math.sqrt(252)
    vol = np.where(vol > 0, vol, np.nan)
    reg = np.where(dd <= -0.2, 3, np.where(dd <= -0.1, 2, np.where(d200 >= 0, 0, 1)))
    feats = [dd, d200, r20, np.log(vol)]
    if fc.is_us(rec["symbol"]) and vix is not None:
        vd, vv = vix
        idx = np.searchsorted(vd, np.array(dates), side="right") - 1
        feats.append(np.log(np.where(idx >= 0, vv[np.clip(idx, 0, None)], np.nan)))
    X = np.column_stack(feats)                     # 비슷한 날
    XL = np.column_stack(feats + [mom])            # 통계 모형
    valid = np.isfinite(XL).all(axis=1)
    valid[:252] = False
    return {"rec": rec, "dates": dates, "c": c, "lo": lo, "n": n, "d200": d200, "mom": mom, "vol": vol, "reg": reg,
            "X": X, "XL": XL, "elig": np.where(valid)[0]}


def targets(F, H):
    c, lo, n, vol = F["c"], F["lo"], F["n"], F["vol"]
    fwd = np.full(n, np.nan); fwd[:n - H] = c[H:] / c[:n - H] - 1
    mdd = np.full(n, np.nan); mdd[:n - H] = np.minimum(swv(lo[1:], H).min(axis=1) / c[:n - H] - 1, 0)
    return {"fwd": fwd, "mdd": mdd, "z": fwd / vol, "zm": mdd / vol, "upv": (fwd > 0).astype(float)}


def predict(F, G, i, H, pool, st):
    """i 날의 예상. pool 은 i 날까지 H 뒤 결과가 나온 날, st 는 통계 모형을 다시 맞출 때까지 들고 있는 값."""
    X, XL, reg, d200, mom, vol = F["X"], F["XL"], F["reg"], F["d200"], F["mom"], F["vol"]
    upv, z, zm = G["upv"], G["z"], G["zm"]
    u = upv[pool]
    p = {"M0": float(u.mean()), "M0r": float(u[-1260:].mean())}
    same = reg[pool] == reg[i]
    p["M2"] = float(u[same].mean()) if same.sum() >= fc.MIN_REGIME else p["M0"]
    Xp = X[pool]
    sd = Xp.std(axis=0); sd = np.where(sd > 0, sd, 1)
    dist = (((Xp - X[i]) / sd) ** 2).sum(axis=1)
    kk = min(K, len(pool) - 1)
    part = np.argpartition(dist, kk)[:kk]
    nb = pool[part]
    p["M3"] = float(upv[nb].mean())
    sm = (mom[pool] > 0) == (mom[i] > 0)
    p["M5"] = float(u[sm].mean()) if sm.sum() >= fc.MIN_REGIME else p["M0"]
    s6 = (d200[pool] >= 0) == (d200[i] >= 0)
    p["M6"] = float(u[s6].mean()) if s6.sum() >= fc.MIN_REGIME else p["M0"]
    if i - st.get("last", -10 ** 9) >= REFIT:
        XLp = XL[pool]
        mu, sdl = XLp.mean(axis=0), XLp.std(axis=0)
        sdl = np.where(sdl > 0, sdl, 1)
        st.update(w=logit_fit((XLp - mu) / sdl, u, lam=0.01 * len(pool)), mu=mu, sd=sdl, last=i)
    zz = np.concatenate([[1.0], (XL[i] - st["mu"]) / st["sd"]])
    p["M7"] = float(1 / (1 + math.exp(-float(np.clip(zz @ st["w"], -30, 30)))))
    p["M8"] = float(np.mean([p[m] for m in ("M2", "M3", "M5", "M6", "M7")]))
    pctl = (Xp < X[i]).mean(axis=0)
    s_nb = np.sort(nb)
    return {"p": p, "reg": int(reg[i]),
            "extf": [f for f in range(X.shape[1]) if pctl[f] < 0.025 or pctl[f] > 0.975],
            "ep": int(1 + (np.diff(s_nb) > 60).sum()), "nnd": float(np.sqrt(dist[part]).mean()),
            "q": {"M1": [float(v) for v in np.quantile(z[pool], fc.QS) * vol[i]]},
            "mq": {"M1": [float(v) for v in np.quantile(zm[pool], fc.QS) * vol[i]]}}


def run(rec, vix, live=False, hs=None):
    """시험일마다 예상과 실제 결과. live=True 면 최근 1,400거래일만, 마지막 날(결과 모름)까지 넣는다."""
    F = prep(rec, vix)
    if F is None:
        return []
    n, elig, dates = F["n"], F["elig"], F["dates"]
    out = []
    for H in (hs or HS):
        G = targets(F, H)
        if live:
            tests = list(elig[elig >= n - LIVE_SPAN][::-1][::STEP][::-1])
        else:
            tests = [i for i in elig if i < n - H and np.searchsorted(elig, i - H, side="right") >= MIN_POOL][::STEP]
        st = {}
        for i in tests:
            pool = elig[:np.searchsorted(elig, i - H, side="right")]
            if len(pool) < MIN_POOL:
                continue
            r = predict(F, G, i, H, pool, st)
            r.update({"sym": rec["symbol"], "name": rec["name"], "kind": fc.kind_of(rec), "H": H, "i": int(i),
                      "date": dates[i], "year": int(dates[i][:4]), "y": float(G["fwd"][i]), "my": float(G["mdd"][i])})
            out.append(r)
    return out


# ---------------- 평가 ----------------
def auc(score, y):
    y = np.asarray(y, bool)
    n1 = y.sum(); n0 = len(y) - n1
    if n1 == 0 or n0 == 0:
        return float("nan")
    order = np.argsort(score, kind="mergesort")
    s = np.asarray(score)[order]
    _, first, counts = np.unique(s, return_index=True, return_counts=True)
    ranks = np.empty(len(s))
    ranks[order] = np.repeat(first + (counts + 1) / 2, counts)
    return float((ranks[y].sum() - n1 * (n1 + 1) / 2) / (n1 * n0))


def brier_skill(rr, m, boot=True):
    up = np.array([r["y"] > 0 for r in rr], float)
    p0 = np.array([r["p"]["M0"] for r in rr]); pm = np.array([r["p"][m] for r in rr])
    b0 = (p0 - up) ** 2; bm = (pm - up) ** 2
    sk = float(1 - bm.sum() / b0.sum())
    if not boot:
        return sk, None
    lo, hi, ypos, ny = fc.boot_skill(rr, bm, b0)
    return sk, (lo, hi, ypos, ny)


def auc_by_inst(rr, m):
    """종목마다 따로 잰 AUC 의 시험 수 가중 평균(종목 사이 평소 확률 차이를 섞지 않으려고)"""
    by = {}
    for r in rr:
        by.setdefault(r["sym"], []).append(r)
    tot, wsum = 0.0, 0
    for s, xs in by.items():
        if len(xs) < 50:
            continue
        a = auc(np.array([x["p"][m] for x in xs]), [x["y"] > 0 for x in xs])
        if a == a:
            tot += a * len(xs); wsum += len(xs)
    return tot / wsum if wsum else float("nan")


def quintiles(rr, m):
    by = {}
    for r in rr:
        by.setdefault(r["sym"], []).append(r)
    bins = [[] for _ in range(5)]
    for s, xs in by.items():
        if len(xs) < 50:
            continue
        t = np.array([x["p"][m] - x["p"]["M0"] for x in xs])
        cuts = np.quantile(t, [0.2, 0.4, 0.6, 0.8])
        b = np.searchsorted(cuts, t, side="right")
        for x, k in zip(xs, b):
            bins[k].append(x)
    out = []
    for xs in bins:
        y = np.array([x["y"] for x in xs])
        out.append({"n": len(xs), "tilt": float(np.mean([x["p"][m] - x["p"]["M0"] for x in xs])),
                    "up": float((y > 0).mean()), "base": float(np.mean([x["p"]["M0"] for x in xs])),
                    "med": float(np.median(y)), "p10": float(np.percentile(y, 10))})
    return out


def calib(rr, m):
    edges = [0, 0.4, 0.5, 0.6, 0.7, 0.8, 1.01]
    out = []
    for a, b in zip(edges[:-1], edges[1:]):
        xs = [r for r in rr if a <= r["p"][m] < b]
        if len(xs) >= 30:
            out.append({"rng": f"{int(a * 100)}~{min(int(b * 100), 100)}%", "n": len(xs),
                        "p": float(np.mean([x["p"][m] for x in xs])), "act": float(np.mean([x["y"] > 0 for x in xs]))})
    return out


def write_stats(recs, path):
    """화면 '과거 기반 예상'이 함께 적는 검증 성적(scripts/forecast.py 가 읽음). 분야·기간마다 묶음 확률과 1개월 범위의 성적."""
    out = {"made": time.strftime("%Y-%m-%d"), "method": "M8", "items": {}}
    for kd in KINDS:
        for H in (21, 63):
            rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
            if len(rr) < 100:
                continue
            sk, ci = brier_skill(rr, "M8")
            qq = quintiles(rr, "M8")
            y = np.array([r["y"] for r in rr]); my = np.array([r["my"] for r in rr])
            q = np.array([r["q"]["M1"] for r in rr]); mq = np.array([r["mq"]["M1"] for r in rr])
            out["items"][f"{kd}|{H}"] = {
                "n": len(rr), "from": min(r["date"] for r in rr)[:7], "to": max(r["date"] for r in rr)[:7],
                "skill": round(sk, 4), "ciLo": round(ci[0], 4), "ciHi": round(ci[1], 4), "yearsBetter": ci[2], "years": ci[3],
                "auc": round(auc_by_inst(rr, "M8"), 3), "upAll": round(float((y > 0).mean()), 3),
                "upHigh": round(qq[4]["up"], 3), "upLow": round(qq[0]["up"], 3),
                "cov80": round(float(((y >= q[:, 0]) & (y <= q[:, 4])).mean()), 3),
                "below10": round(float((y < q[:, 0]).mean()), 3), "mdd10": round(float((my < mq[:, 0]).mean()), 3)}
    pathlib.Path(path).write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")


def pct(v, d=0):
    return "–" if v is None or v != v else f"{v * 100:.{d}f}%"


def sg(v, d=1):
    return "–" if v is None or v != v else ("+" if v >= 0 else "−") + f"{abs(v) * 100:.{d}f}%"


def pp(v):
    return ("+" if v >= 0 else "−") + f"{abs(v) * 100:.1f}%p"


def main():
    data = pathlib.Path(sys.argv[1])
    vix = None
    vp = data / fc.fname("^VIX")
    if vp.exists():
        vr = json.load(open(vp, encoding="utf-8"))["rows"]
        vix = (np.array([r[0] for r in vr]), np.array([r[1] for r in vr], float))
    wl = json.load(open(fc.ROOT / "watchlist.json", encoding="utf-8"))
    recs = []
    for w in wl:
        p = data / fc.fname(w["Symbol"])
        if p.exists():
            t0 = time.time()
            rr = run(json.load(open(p, encoding="utf-8")), vix)
            print(f"{w['Symbol']:10s} 시험 {len(rr):,} ({time.time() - t0:.0f}초)")
            recs += rr
    dc.mark(recs)
    json.dump(recs, open(data / "direction_check.json", "w", encoding="utf-8"), ensure_ascii=False, default=lambda o: o.item())

    L = []
    w = L.append
    w("# 오를 확률 예상 상세 검증 (2026-12-05)\n")
    w("사용자가 오를 확률을 대시보드에 넣기로 정하고(\"B 로 하자 그리고 더 상세히 검증을 해줘\") 요청한 상세 검증입니다. "
      "스크립트는 `backtest/direction_check.py` 입니다. 모든 방법은 시험일까지 결과가 나온 자료만 씁니다.\n")
    w("## 방법\n")
    w("| 이름 | 내용 |")
    w("|---|---|")
    w("| 평소 | 그 종목의 지난 모든 날 가운데 오른 비율. 다른 방법을 재는 기준입니다. |")
    w("| 최근 5년 평소 | 지난 1,260거래일만 본 오른 비율 |")
    w("| 같은 국면 | 국면(상승장·횡보장·조정·약세장)이 같았던 날의 오른 비율. 대시보드 '과거와 비교'와 같은 방식 |")
    w("| 비슷한 날 | 52주 고점 대비, 200일선 거리, 20일 등락률, 20일 변동성(미국은 VIX도)이 가장 가까운 250일의 오른 비율 |")
    w("| 추세(12개월) | 12개월 등락(최근 1개월 뺌)이 오름이었는지 내림이었는지가 같았던 날의 오른 비율(시계열 모멘텀) |")
    w("| 200일선 | 200일선 위·아래가 같았던 날의 오른 비율 |")
    w("| 통계 모형 | 위 지표와 12개월 등락으로 만든 로지스틱 회귀. 21거래일마다 다시 맞춥니다(능선 벌점 λ = 표본 수 × 0.01). |")
    w("| 묶음 | 같은 국면·비슷한 날·추세·200일선·통계 모형 다섯 확률의 평균 |")
    w("")
    w("- **예측 기술 점수** = 1 − (방법의 브라이어 점수 ÷ 평소의 브라이어 점수). +면 평소보다 잘 맞힌 것이고, 0 이하면 평소보다 나을 게 없습니다.")
    w("- **가려내는 힘(AUC)**: 실제로 오른 때에 내린 때보다 높은 확률을 줬는지입니다. 0.5 면 동전 던지기와 같고, 0.55 를 넘으면 약하게나마 가려낸 것입니다. 종목마다 따로 재서 평균했습니다.")
    w("- 95% 구간은 연도를 묶음으로 다시 뽑아(블록 부트스트랩 2,000번) 구했습니다. 구간이 0 을 걸치면 우연과 구분되지 않습니다.\n")

    w("## 1. 분야·기간별 예측 기술 점수\n")
    w("| 분야 | 기간 | 시험 수 | 실제 오른 비율 | " + " | ".join(MN[m] for m in MS) + " |")
    w("|---|---|---:|---:|" + "---:|" * len(MS))
    best = {}
    for kd in KINDS:
        for H in HS:
            rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
            if len(rr) < 100:
                continue
            sks = {m: brier_skill(rr, m, boot=False)[0] for m in MS}
            best[(kd, H)] = max(sks, key=sks.get)
            w(f"| {kd} | {HNAME[H]} | {len(rr):,} | {pct(np.mean([r['y'] > 0 for r in rr]))} | " +
              " | ".join(("**" + sg(sks[m]) + "**") if m == best[(kd, H)] else sg(sks[m]) for m in MS) + " |")
    w("\n굵은 글씨는 그 줄에서 가장 나은 방법입니다.\n")
    w("가장 나은 방법과 묶음의 95% 구간입니다.\n")
    w("| 분야 | 기간 | 가장 나은 방법 | 점수 (95% 구간) | 나은 해 | 묶음 점수 (95% 구간) | 나은 해 |")
    w("|---|---|---|---|---|---|---|")
    for (kd, H), m in best.items():
        rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
        s1, c1 = brier_skill(rr, m); s8, c8 = brier_skill(rr, "M8")
        w(f"| {kd} | {HNAME[H]} | {MN[m]} | {sg(s1)} ({sg(c1[0])} ~ {sg(c1[1])}) | {c1[2]}/{c1[3]} | {sg(s8)} ({sg(c8[0])} ~ {sg(c8[1])}) | {c8[2]}/{c8[3]} |")
    w("")

    w("## 2. 가려내는 힘(AUC)\n")
    w("| 분야 | 기간 | " + " | ".join(MN[m] for m in MS) + " |")
    w("|---|---|" + "---:|" * len(MS))
    for kd in KINDS:
        for H in HS:
            rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
            if len(rr) < 100:
                continue
            w(f"| {kd} | {HNAME[H]} | " + " | ".join(f"{auc_by_inst(rr, m):.3f}" for m in MS) + " |")
    w("")

    w("## 3. 높게 본 때 실제로 더 올랐나(5등분)\n")
    w("종목마다 '평소보다 높게 본 정도'로 시험일을 다섯 묶음으로 나눴습니다. 1 이 가장 낮게 본 때, 5 가 가장 높게 본 때입니다. "
      "칸은 '실제 오른 비율 / 가운데 등락'입니다. 5 로 갈수록 오른 비율이 높아져야 쓸모가 있습니다.\n")
    for m in ("M8", "M7", "M3", "M5"):
        w(f"**{MN[m]}**\n")
        w("| 분야 | 기간 | 1 (낮게 봄) | 2 | 3 | 4 | 5 (높게 봄) | 5와 1의 차이 |")
        w("|---|---|---|---|---|---|---|---:|")
        for kd in KINDS:
            for H in HS:
                rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
                if len(rr) < 100:
                    continue
                qq = quintiles(rr, m)
                w(f"| {kd} | {HNAME[H]} | " + " | ".join(f"{pct(q['up'])} / {sg(q['med'])}" for q in qq) +
                  f" | {pp(qq[4]['up'] - qq[0]['up'])} |")
        w("")

    w("## 4. 낸 확률이 맞았나(보정)\n")
    w("묶음 방법이 낸 확률 구간별로, 평균 확률과 실제 오른 비율입니다. 둘이 비슷할수록 확률을 믿을 만합니다.\n")
    w("| 분야 | 기간 | 구간: 낸 확률 → 실제 (시험 수) |")
    w("|---|---|---|")
    for kd in KINDS:
        for H in HS:
            rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
            if len(rr) < 100:
                continue
            w(f"| {kd} | {HNAME[H]} | " + ", ".join(f"{c['rng']}: {pct(c['p'])} → {pct(c['act'])} ({c['n']:,})" for c in calib(rr, "M8")) + " |")
    w("")

    w("## 5. 시기별 예측 기술 점수\n")
    periods = [(2005, 2012), (2013, 2019), (2020, 2026)]
    w("| 분야 | 기간 | 방법 | " + " | ".join(f"{a}~{b}" for a, b in periods) + " |")
    w("|---|---|---|" + "---:|" * len(periods))
    for kd in ("지수", "개별 종목"):
        for H in (21, 63, 252):
            for m in ("M2", "M5", "M7", "M8"):
                cells = []
                for a, b in periods:
                    rr = [r for r in recs if r["kind"] == kd and r["H"] == H and a <= r["year"] <= b]
                    cells.append(sg(brier_skill(rr, m, boot=False)[0]) if len(rr) >= 100 else "–")
                w(f"| {kd} | {HNAME[H]} | {MN[m]} | " + " | ".join(cells) + " |")
    w("")

    w("## 6. 종목별\n")
    w("1개월과 3개월의 예측 기술 점수(묶음, 통계 모형)와 가려내는 힘(묶음)입니다.\n")
    w("| 종목 | 분야 | 시험 수 | 1개월 묶음 | 1개월 통계 모형 | 1개월 AUC | 3개월 묶음 | 3개월 통계 모형 | 3개월 AUC |")
    w("|---|---|---:|---:|---:|---:|---:|---:|---:|")
    syms = []
    for r in recs:
        if r["sym"] not in syms:
            syms.append(r["sym"])
    for s in syms:
        r1 = [r for r in recs if r["sym"] == s and r["H"] == 21]
        r3 = [r for r in recs if r["sym"] == s and r["H"] == 63]
        if len(r1) < 50:
            continue
        a1 = auc(np.array([x["p"]["M8"] for x in r1]), [x["y"] > 0 for x in r1])
        a3 = auc(np.array([x["p"]["M8"] for x in r3]), [x["y"] > 0 for x in r3]) if len(r3) >= 50 else float("nan")
        w(f"| {r1[0]['name']} | {r1[0]['kind']} | {len(r1):,} | {sg(brier_skill(r1, 'M8', False)[0])} | {sg(brier_skill(r1, 'M7', False)[0])} | {a1:.3f} | "
          f"{sg(brier_skill(r3, 'M8', False)[0]) if len(r3) >= 50 else '–'} | {sg(brier_skill(r3, 'M7', False)[0]) if len(r3) >= 50 else '–'} | {a3:.3f} |")
    w("")

    w("## 7. '이번은 다르다' 판단별\n")
    w("`different_check.py` 와 같은 기준으로 '비슷함'과 '다름'을 나눠 묶음 방법의 예측 기술 점수와 가려내는 힘을 봤습니다.\n")
    w("| 분야 | 기간 | 비슷함: 점수 / AUC (시험 수) | 다름: 점수 / AUC (시험 수) |")
    w("|---|---|---|---|")
    for kd in KINDS:
        for H in (21, 63):
            rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
            cells = []
            for sub in ([r for r in rr if not r["diff"]], [r for r in rr if r["diff"]]):
                if len(sub) >= 50:
                    cells.append(f"{sg(brier_skill(sub, 'M8', False)[0])} / {auc_by_inst(sub, 'M8'):.3f} ({len(sub):,})")
                else:
                    cells.append("–")
            w(f"| {kd} | {HNAME[H]} | {cells[0]} | {cells[1]} |")
    w("")

    w("## 8. 묶음 확률대로 샀다면\n")
    w("5거래일마다 규칙에 맞으면 그날 종가에 사서 기간 끝까지 들고 있었다고 보고 셌습니다. "
      "'손실 비율 차이'는 늘 샀을 때보다 손실 난 비율이 얼마나 줄었는지(−면 줄어듦)와 95% 구간입니다.\n")
    w("| 분야 | 기간 | 규칙 | 산 횟수 (비율) | 손실 비율 | 손실 비율 차이 (95% 구간) | 가운데 등락 | 하위 10% 등락 |")
    w("|---|---|---|---:|---:|---|---:|---:|")
    for kd in KINDS:
        for H in (21, 63, 252):
            rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
            if len(rr) < 100:
                continue
            tilt = [r["p"]["M8"] - r["p"]["M0"] for r in rr]
            for nm, mask in (("늘 삼", [True] * len(rr)), ("평소보다 5%p 넘게 높을 때만", [t > 0.05 for t in tilt]),
                             ("평소보다 5%p 넘게 낮을 때 거름", [t >= -0.05 for t in tilt])):
                s = dc.rule_stats(rr, mask, None)
                if not s:
                    continue
                d = "–" if nm == "늘 삼" else f"{pp(s['dloss'])} ({pp(s['ci'][0])} ~ {pp(s['ci'][1])})"
                w(f"| {kd} | {HNAME[H]} | {nm} | {s['n']:,} ({pct(s['share'])}) | {pct(s['loss'])} | {d} | {sg(s['med'])} | {sg(s['p10'])} |")
    w("")
    w("## 읽을 때 주의할 점\n")
    w("- 관심 종목은 지난 20년 사이 살아남아 크게 오른 종목이라 개별 종목의 '평소' 오른 비율이 실제보다 높게 나옵니다.")
    w("- 시험일이 5거래일마다라 기간이 겹칩니다(특히 3개월·1년). 구간은 연도를 묶어 다시 뽑아 겹침을 어느 정도 반영했습니다.")
    w("- 수수료, 세금, 환율은 반영하지 않았습니다.")
    (HERE / "DIRECTION-CHECK.md").write_text("\n".join(L), encoding="utf-8")
    write_stats(recs, fc.ROOT / "backtest-forecast-stats.json")
    for (kd, H), m in best.items():
        rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
        print(kd, H, "best", MN[m], f"{brier_skill(rr, m, False)[0]:+.3f}", "M8", f"{brier_skill(rr, 'M8', False)[0]:+.3f}",
              "AUC8", f"{auc_by_inst(rr, 'M8'):.3f}", "AUC7", f"{auc_by_inst(rr, 'M7'):.3f}")


if __name__ == "__main__":
    main()
