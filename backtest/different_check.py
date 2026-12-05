"""'이번은 다르다'를 먼저 판단하고, 다르지 않을 때 과거 기반 예상대로 사면 손해를 줄였는지 검증한다(2026-12-05).

사용자 요청: "내가 원하는 건 과거의 데이터를 기반으로 어떻게 움직일지 예상을 하는 걸 원해. 그리고 무조건 논리는
'이번은 다르다' 이 판단을 하고 과거의 예상 움직임을 기반으로 투자해 손해를 안보려고하는거야".

'이번은 다르다' 판단(시험일까지의 자료만 쓴다. 기준값은 미리 정했고 결과를 보고 고르지 않았다)
  F1 처음 보는 값 : 52주 고점 대비, 200일선 거리, 20일 등락률, 20일 변동성(미국은 VIX) 가운데 하나라도
                   지난 날의 하위·상위 2.5% 밖
  F2 사례가 적음  : 비슷한 날 250일이 서로 다른 시기 3곳 이하에서 옴(60거래일 넘게 떨어지면 다른 시기)
  F3 비슷한 날이 멂: 비슷한 날까지의 평균 거리가 직전 250번 시험의 상위 20% 안
  F4 요즘 안 맞음 : 최근 3개월 남짓(84거래일) 안에 결과가 나온 1개월 범위 예상(변동성만, 10~90%)이
                   40% 넘게 빗나감(맞으면 20%)
  하나라도 해당하면 '다름', 아니면 '비슷함'.

검증
  1) '비슷함'일 때와 '다름'일 때 예상이 얼마나 맞았는지(오를 확률 예측 기술 점수, 범위 적중률, 최대 하락)
  2) 사는 규칙별 결과: 늘 삼 / 비슷함일 때만 / 과거 예상이 좋을 때(오를 확률이 평소보다 10%p 넘게 높음) /
     과거 예상이 좋고 비슷함일 때. 손실 비율과 하위 10% 등락, 최대 하락을 '늘 삼'과 견준다.

사용: py -X utf8 backtest/different_check.py backtest/data/long   (forecast_check.py --fetch 로 받은 자료)
결과: backtest/DIFFERENT-CHECK.md
"""
import json, sys, pathlib, time
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import forecast_check as fc  # noqa: E402

HS = [21, 63]
KINDS = ["지수", "개별 종목", "레버리지 ETF", "코인"]
FLAGS = [("f1", "처음 보는 값"), ("f2", "사례가 적음"), ("f3", "비슷한 날이 멂"), ("f4", "요즘 안 맞음")]


def mark(recs):
    by = {}
    for r in recs:
        by.setdefault((r["sym"], r["H"]), []).append(r)
    for k in by:
        by[k].sort(key=lambda r: r["i"])
    for (sym, H), rr in by.items():
        r21 = by.get((sym, 21), [])
        i21 = np.array([x["i"] for x in r21])
        br21 = np.array([not (x["q"]["M1"][0] <= x["y"] <= x["q"]["M1"][4]) for x in r21], float)
        prev = []
        for r in rr:
            i = r["i"]
            m = (i21 + 21 <= i) & (i21 >= i - 84) if len(i21) else np.array([], bool)
            r["recent_br"] = float(br21[m].mean()) if m.sum() >= 6 else None
            r["f1"] = bool(r["extf"])
            r["f2"] = r["ep"] <= 3
            last = prev[-250:]
            r["f3"] = bool(len(last) >= 50 and r["nnd"] > np.percentile(last, 80))
            r["f4"] = r["recent_br"] is not None and r["recent_br"] > 0.4
            r["diff"] = r["f1"] or r["f2"] or r["f3"] or r["f4"]
            prev.append(r["nnd"])
    return recs


def acc(rr):
    """예상이 얼마나 맞았는지"""
    if len(rr) < 30:
        return None
    y = np.array([r["y"] for r in rr]); up = (y > 0).astype(float)
    my = np.array([r["my"] for r in rr])
    p0 = np.array([r["p"]["M0"] for r in rr]); p2 = np.array([r["p"]["M2"] for r in rr]); p3 = np.array([r["p"]["M3"] for r in rr])
    b0 = ((p0 - up) ** 2).sum()
    q1 = np.array([r["q"]["M1"] for r in rr]); m1 = np.array([r["mq"]["M1"] for r in rr])
    return {"n": len(rr), "sk2": 1 - ((p2 - up) ** 2).sum() / b0, "sk3": 1 - ((p3 - up) ** 2).sum() / b0,
            "cov80": float(((y >= q1[:, 0]) & (y <= q1[:, 4])).mean()), "below10": float((y < q1[:, 0]).mean()),
            "mdd10": float((my < m1[:, 0]).mean()), "loss": float((y < 0).mean()), "med": float(np.median(y)),
            "mdd_med": float(np.median(my))}


def rule_stats(rr, mask, base_mask):
    sel = [r for r, m in zip(rr, mask) if m]
    if len(sel) < 20:
        return None
    y = np.array([r["y"] for r in sel]); my = np.array([r["my"] for r in sel])
    out = {"n": len(sel), "share": len(sel) / len(rr), "loss": float((y < 0).mean()), "med": float(np.median(y)),
           "p10": float(np.percentile(y, 10)), "mdd_med": float(np.median(my)), "mdd_p10": float(np.percentile(my, 10))}
    # 늘 삼과의 손실 비율 차이, 연도 묶음 부트스트랩 95% 구간
    years = np.array([r["year"] for r in rr]); loss = np.array([r["y"] < 0 for r in rr], float)
    mask = np.array(mask); uy = np.unique(years)
    la = np.array([loss[years == u].sum() for u in uy]); na = np.array([(years == u).sum() for u in uy])
    ls = np.array([loss[(years == u) & mask].sum() for u in uy]); ns = np.array([((years == u) & mask).sum() for u in uy])
    rng = np.random.default_rng(11)
    pick = rng.integers(0, len(uy), size=(2000, len(uy)))
    nsum = ns[pick].sum(axis=1)
    ok = nsum > 0
    d = ls[pick].sum(axis=1)[ok] / nsum[ok] - la[pick].sum(axis=1)[ok] / na[pick].sum(axis=1)[ok]
    out["dloss"] = out["loss"] - float(loss.mean())
    out["ci"] = [float(np.percentile(d, 2.5)), float(np.percentile(d, 97.5))]
    return out


def pct(v):
    return "–" if v is None else f"{v * 100:.0f}%"


def sg(v, d=1):
    return ("+" if v >= 0 else "−") + f"{abs(v) * 100:.{d}f}%"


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
            rr = [r for r in fc.run(json.load(open(p, encoding="utf-8")), vix) if r["H"] in HS]
            print(f"{w['Symbol']:10s} 시험 {len(rr):,} ({time.time() - t0:.0f}초)")
            recs += rr
    mark(recs)

    L = []
    w = L.append
    w("# '이번은 다르다' 판단 + 과거 기반 예상 검증 (2026-12-05)\n")
    w("먼저 '이번은 과거와 다른가'를 판단하고, 다르지 않을 때 과거의 비슷한 때 움직임을 기준으로 사면 손해를 줄였는지 검증한 결과입니다. "
      "스크립트는 `backtest/different_check.py`, 예상 방법은 `backtest/forecast_check.py`(결과 `FORECAST-CHECK.md`)와 같습니다.\n")
    w("## '이번은 다르다' 판단 기준\n")
    w("시험일까지의 자료만 씁니다. 기준값은 미리 정했고 결과를 보고 고르지 않았습니다. 하나라도 해당하면 '다름'입니다.\n")
    w("- **처음 보는 값**: 52주 고점 대비, 200일선 거리, 20일 등락률, 20일 변동성(미국 종목은 VIX도) 가운데 하나라도 지난 날의 하위·상위 2.5% 밖")
    w("- **사례가 적음**: 비슷한 날 250일이 서로 다른 시기 3곳 이하에서 옴")
    w("- **비슷한 날이 멂**: 비슷한 날까지의 평균 거리가 직전 250번 시험 가운데 상위 20% 안")
    w("- **요즘 안 맞음**: 최근 84거래일 안에 결과가 나온 1개월 범위 예상(10~90%)이 40% 넘게 빗나감(제대로면 20%)\n")

    w("## 1. '비슷함'과 '다름'일 때 예상이 맞은 정도\n")
    w("오를 확률의 예측 기술 점수는 평소(지난 모든 날) 확률보다 몇 % 나았는지입니다(0 이하면 평소보다 나을 게 없음). "
      "범위 적중은 변동성 기준 10~90% 범위 안에 든 비율로 80%가 맞고, '아래로 빗나감'은 10% 선보다 더 내려간 비율로 10%가 맞습니다.\n")
    w("| 분야 | 기간 | 구분 | 시험 수 | 같은 국면 예측 기술 점수 | 비슷한 날 예측 기술 점수 | 범위 적중 (80%) | 아래로 빗나감 (10%) | 최대 하락 10% 선 아래 (10%) | 손실 비율 |")
    w("|---|---|---|---:|---:|---:|---:|---:|---:|---:|")
    for kd in KINDS:
        for H in HS:
            rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
            for tag, sub in (("비슷함", [r for r in rr if not r["diff"]]), ("다름", [r for r in rr if r["diff"]])):
                a = acc(sub)
                if a:
                    w(f"| {kd} | {fc.HNAME[H]} | {tag} | {a['n']:,} ({pct(a['n'] / len(rr))}) | {sg(a['sk2'])} | {sg(a['sk3'])} | "
                      f"{pct(a['cov80'])} | {pct(a['below10'])} | {pct(a['mdd10'])} | {pct(a['loss'])} |")
    w("")
    w("기준별로 '다름'이 된 비율과 그때 1개월 범위가 아래로 빗나간 비율입니다(지수와 개별 종목, 1개월).\n")
    w("| 기준 | 분야 | 해당 비율 | 아래로 빗나감 (10%) | 해당 안 될 때 |")
    w("|---|---|---:|---:|---:|")
    for f, nm in FLAGS:
        for kd in ("지수", "개별 종목"):
            rr = [r for r in recs if r["kind"] == kd and r["H"] == 21]
            on = [r for r in rr if r[f]]; off = [r for r in rr if not r[f]]
            if len(on) >= 30:
                b_on = np.mean([r["y"] < r["q"]["M1"][0] for r in on]); b_off = np.mean([r["y"] < r["q"]["M1"][0] for r in off])
                w(f"| {nm} | {kd} | {pct(len(on) / len(rr))} | {pct(b_on)} | {pct(b_off)} |")
    w("")

    w("## 2. 사는 규칙별 결과\n")
    w("시험일(5거래일마다)마다 규칙에 맞으면 그날 종가에 사서 기간 끝까지 들고 있었다고 보고 셌습니다. "
      "'과거 예상이 좋음'은 비슷한 날의 오를 확률이 평소보다 10%p 넘게 높았던 때입니다. "
      "'손실 비율 차이'는 늘 샀을 때보다 손실 난 비율이 얼마나 줄었는지(−면 줄어듦)와 95% 구간입니다.\n")
    w("| 분야 | 기간 | 규칙 | 산 횟수 (비율) | 손실 비율 | 손실 비율 차이 (95% 구간) | 가운데 등락 | 하위 10% 등락 | 최대 하락 가운데 값 | 최대 하락 하위 10% |")
    w("|---|---|---|---:|---:|---|---:|---:|---:|---:|")
    summary = {}
    for kd in KINDS:
        for H in HS:
            rr = [r for r in recs if r["kind"] == kd and r["H"] == H]
            if len(rr) < 100:
                continue
            good = [r["p"]["M3"] - r["p"]["M0"] >= 0.10 for r in rr]
            good2 = [r["p"]["M2"] - r["p"]["M0"] >= 0.10 for r in rr]
            same = [not r["diff"] for r in rr]
            rules = [("늘 삼", [True] * len(rr)), ("비슷함일 때만", same),
                     ("과거 예상이 좋음(비슷한 날)", good), ("과거 예상이 좋고 비슷함", [a and b for a, b in zip(good, same)]),
                     ("과거 예상이 좋음(같은 국면)", good2), ("같은 국면 예상이 좋고 비슷함", [a and b for a, b in zip(good2, same)])]
            for nm, mask in rules:
                s = rule_stats(rr, mask, None)
                if not s:
                    continue
                summary[(kd, H, nm)] = s
                d = "–" if nm == "늘 삼" else f"{pp(s['dloss'])} ({pp(s['ci'][0])} ~ {pp(s['ci'][1])})"
                w(f"| {kd} | {fc.HNAME[H]} | {nm} | {s['n']:,} ({pct(s['share'])}) | {pct(s['loss'])} | {d} | {sg(s['med'])} | {sg(s['p10'])} | "
                  f"{sg(s['mdd_med'])} | {sg(s['mdd_p10'])} |")
    w("")
    w("## 읽을 때 주의할 점\n")
    w("- 관심 종목은 지난 20년 사이 살아남아 크게 오른 종목입니다. '늘 삼'의 손실 비율이 낮게 나온 데에는 이 영향이 있습니다.")
    w("- 시험일이 5거래일마다라 기간이 겹칩니다. 구간은 연도를 묶어 다시 뽑아 겹침을 어느 정도 반영했습니다.")
    w("- 수수료, 세금, 환율은 반영하지 않았습니다.")
    (HERE / "DIFFERENT-CHECK.md").write_text("\n".join(L), encoding="utf-8")
    for k, s in summary.items():
        if k[2] != "늘 삼":
            print(k, f"n={s['n']} loss={s['loss']:.3f} d={s['dloss']:+.3f} ci=[{s['ci'][0]:+.3f},{s['ci'][1]:+.3f}] med={s['med']:+.3f} p10={s['p10']:+.3f}")
        else:
            print(k, f"n={s['n']} loss={s['loss']:.3f} med={s['med']:+.3f} p10={s['p10']:+.3f}")


if __name__ == "__main__":
    main()
