"""지수 분할 매수 단계 기준 비교(2026-12-05). 사용자 요청: "지수에서는 어떤 기준을 잡아야하는지 추천해주고 변경해줘".

index_signals.py 검증에서 지금 기준(고점 대비 −10·−20·−30%)의 −10·−20%가 지수에서 아무 날 산 것과 비슷했다. 그래서 지수용 단계 후보를
아래처럼 미리 정하고, 같은 자료(S&P 500 1950~, 나스닥100 1985~)로 견준다. 고르는 조건도 결과를 보기 전에 정했다(PICK).
- 단계 신호: 단계가 올라간 날(backtest.py 와 같음, 같은 단계가 20거래일 안에 다시 켜지면 하나로).
- 단계별·전체 1년 백분위, 1년 뒤 오른 비율, 산 뒤 3개월 안 추가 하락.
- 여윳돈 비교: 매달 적립(지수에 바로)은 모든 안이 같고, 따로 매달 0.5 씩 현금(3개월 국채)으로 모아 1단계에 3분의 1, 2단계에 남은 돈의 절반,
  3단계에 전부를 넣는다. 그 0.5 를 매달 바로 넣은 경우와 10년 뒤 전체 평가액을 견준다(SPY·QQQ 배당 포함 가격).
주의: 후보는 index_signals.py 결과를 본 뒤 정했다. 같은 자료로 고르므로 실제 성적은 이보다 낮을 수 있다.

사용: py -X utf8 backtest/index_rules.py backtest/data/index   (index_signals.py --fetch 로 받은 자료)
결과: backtest/INDEX-RULES.md
"""
import json
import pathlib
import statistics as stt
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import index_signals as S  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
CANDS = [  # (키, 이름, S&P 500 기준, 나스닥100 기준)
    ("R0", "지금 −10·−20·−30%", [10, 20, 30], [10, 20, 30]),
    ("R1", "−20·−30·−40%", [20, 30, 40], [20, 30, 40]),
    ("R2", "−15·−25·−35%", [15, 25, 35], [15, 25, 35]),
    ("R3", "변동성 맞춤(S&P 500 −10·−20·−30%, 나스닥100 −15·−30·−45%)", [10, 20, 30], [15, 30, 45]),
]
# 고르는 조건(미리 정함): 두 지수 모두 단계 신호 전체의 1년 백분위 55 이상인 안 가운데, 여윳돈 비교(SPY·QQQ 10년 뒤 차이 가운데 값의 평균)가
# 가장 나은 안. 55 를 넘는 안이 없으면 1년 백분위 평균이 가장 높은 안.
PICK_PCT = 55


def levels(X, steps, vix_level=None, vix_only=False):
    """단계(0~3). vix_level 이 있으면 VIX 40 이상인 날은 그 단계 이상. vix_only 면 VIX 자료가 있는 날(1990~)만 센다."""
    out = [None] * len(X["c"])
    for i, d in enumerate(X["dd"]):
        v = X["vix"][i]
        if d is None or (vix_only and v is None):
            continue
        out[i] = sum(1 for s in steps if d >= s)
        if vix_level and v is not None and v >= 40:
            out[i] = max(out[i], vix_level)
    return out


def stage_events(lv):
    """단계가 올라간 날. 같은 단계가 20거래일 안에 다시 켜지면 하나로(backtest.py add_event 와 같음)."""
    ev, last = [], {}
    for i in range(1, len(lv)):
        if lv[i] is None or lv[i - 1] is None:
            continue
        if lv[i] > lv[i - 1] and lv[i] >= 1:
            k = lv[i]
            if k in last and i - last[k] <= S.COOL:
                last[k] = i; continue
            last[k] = i; ev.append((i, k))
    return ev


def stats_of(X, O, ev, base):
    if not ev:
        return None
    y = [O[i]["1년"] for i, _ in ev if O[i]["1년"] is not None]
    pc = [S.midpct(base, O[i]["1년"]) for i, _ in ev if O[i]["1년"] is not None]
    m = [O[i]["mae3"] for i, _ in ev if O[i]["mae3"] is not None]
    byy = {}
    for (i, _), p in zip([e for e in ev if O[e[0]]["1년"] is not None], pc):
        byy.setdefault(X["d"][i][:4], []).append(p)
    lo, hi = S.boot_ci(byy, lambda xs: stt.mean(xs) if xs else None)
    return {"n": len(ev), "ep": S.episodes([X["d"][i] for i, _ in ev]) if hasattr(S, "episodes") else None,
            "pct": stt.mean(pc) if pc else None, "ci": (lo, hi), "hit": sum(v > 0 for v in y) / len(y) if y else None,
            "mae": stt.median(m) if m else None, "maeP10": sorted(m)[int(len(m) * 0.1)] if m else None,
            "onShare": None}


def reserve_sim(X, adj, cr, steps, years=10, vix_level=None):
    lv = levels(X, steps, vix_level)
    ev = dict(stage_events(lv))
    d = X["d"]; n = len(d)
    first = [i for i in range(1, n) if d[i][:7] != d[i - 1][:7] and lv[i] is not None]
    res = []
    for s_k, s in enumerate(first):
        e_k = s_k + years * 12
        if e_k >= len(first): break
        e = first[e_k]; months = set(first[s_k:e_k])
        u_dca = u_rule = cash = 0.0
        for i in range(s, e + 1):
            cash *= 1 + cr[i]
            if i in months:
                u_dca += 1.5 / adj[i]; u_rule += 1.0 / adj[i]; cash += 0.5
            k = ev.get(i)
            if k and cash > 0:
                put = cash / 3 if k == 1 else cash / 2 if k == 2 else cash
                u_rule += put / adj[i]; cash -= put
        w_dca, w_rule = u_dca * adj[e], u_rule * adj[e] + cash
        res.append(w_rule / w_dca - 1)
    res.sort()
    return {"med": stt.median(res), "win": sum(x > 0 for x in res) / len(res), "worst": res[0], "n": len(res)} if res else None


def main():
    data = pathlib.Path(sys.argv[1])
    D = S.load(data)
    vix = [[r[0], r[1]] for r in D["VIX"]]; v3 = [[r[0], r[1]] for r in D["VIX3M"]]
    irx = [[r[0], r[1]] for r in D["국채 3개월"]]
    XI = {nm: S.indicators(D[nm], vix, v3) for nm in ["S&P 500", "나스닥100", "SPY", "QQQ"]}
    OI = {nm: S.outcomes(XI[nm]) for nm in ["S&P 500", "나스닥100"]}
    base = {nm: sorted(OI[nm][i]["1년"] for i in range(len(XI[nm]["c"])) if XI[nm]["dd"][i] is not None and OI[nm][i]["1년"] is not None)
            for nm in OI}
    baseHit = {nm: sum(v > 0 for v in base[nm]) / len(base[nm]) for nm in base}
    adj = {nm: [r[4] for r in D[nm]] for nm in ["SPY", "QQQ"]}
    cr = {nm: S.cash_rate(XI[nm]["d"], irx) for nm in ["SPY", "QQQ"]}
    rows = {}
    for key, name, sp_steps, nq_steps in CANDS:
        ent = {"name": name}
        for nm, steps, etf in (("S&P 500", sp_steps, "SPY"), ("나스닥100", nq_steps, "QQQ")):
            X, O = XI[nm], OI[nm]
            lv = levels(X, steps)
            ev = stage_events(lv)
            valid = [x for x in lv if x is not None]
            ent[nm] = {"all": stats_of(X, O, ev, base[nm]),
                       "st": {k: stats_of(X, O, [e for e in ev if e[1] == k], base[nm]) for k in (1, 2, 3)},
                       "on": sum(1 for x in valid if x >= 1) / len(valid), "steps": steps}
            ent[etf] = reserve_sim(XI[etf], adj[etf], cr[etf], steps)
        rows[key] = ent
        print(key, name, {nm: round(ent[nm]["all"]["pct"], 1) for nm in ("S&P 500", "나스닥100")},
              {etf: round(ent[etf]["med"] * 100, 2) for etf in ("SPY", "QQQ")})
    # 결과를 본 뒤 추가한 안(R4: 지금 기준 + VIX 40 이상이면 3단계, R5: + 2단계). VIX 가 있는 1990년 이후로 R0 과 같은 기간에서 견준다.
    post = {}
    for key, name, vl in (("R0", "지금 −10·−20·−30%", None), ("R4", "지금 기준 + VIX 40 이상이면 3단계", 3), ("R5", "지금 기준 + VIX 40 이상이면 2단계", 2)):
        ent = {"name": name}
        for nm, etf in (("S&P 500", "SPY"), ("나스닥100", "QQQ")):
            X, O = XI[nm], OI[nm]
            lv = levels(X, [10, 20, 30], vl, vix_only=True)
            ev = stage_events(lv)
            b90 = sorted(O[i]["1년"] for i in range(len(lv)) if lv[i] is not None and O[i]["1년"] is not None)
            ent[nm] = {"all": stats_of(X, O, ev, b90), "st": {k: stats_of(X, O, [e for e in ev if e[1] == k], b90) for k in (1, 2, 3)},
                       "baseHit": sum(v > 0 for v in b90) / len(b90)}
            ent[etf] = reserve_sim(XI[etf], adj[etf], cr[etf], [10, 20, 30], vix_level=vl)
        post[key] = ent
        print("post", key, {nm: round(ent[nm]["all"]["pct"], 1) for nm in ("S&P 500", "나스닥100")}, {etf: round(ent[etf]["med"] * 100, 2) for etf in ("SPY", "QQQ")})
    ok = [k for k in rows if all(rows[k][nm]["all"]["pct"] >= PICK_PCT for nm in ("S&P 500", "나스닥100"))]
    if ok:
        pick = max(ok, key=lambda k: (rows[k]["SPY"]["med"] + rows[k]["QQQ"]["med"]) / 2)
    else:
        pick = max(rows, key=lambda k: (rows[k]["S&P 500"]["all"]["pct"] + rows[k]["나스닥100"]["all"]["pct"]) / 2)
    print("pick", pick, "ok", ok)
    write_md(rows, pick, ok, baseHit, post)


def write_md(rows, pick, ok, baseHit, post):
    pc = lambda v: "–" if v is None else f"{v * 100:.0f}%"
    sp = lambda v: "–" if v is None else ("+" if v > 0 else "−" if v < 0 else "") + f"{abs(v) * 100:.1f}%"
    L = ["# 지수 분할 매수 단계 기준 비교 (2026-12-05)", "",
         "사용자 요청: \"지수에서는 어떤 기준을 잡아야하는지 추천해주고 변경해줘\". 스크립트는 `backtest/index_rules.py` 입니다.", "",
         "## 방법", "",
         "- 자료와 셈은 `INDEX-SIGNALS.md` 와 같습니다(S&P 500 1950년~, 나스닥100 1985년~, 단계가 올라간 날 종가에 삼, 백분위 50 이면 아무 날과 같음).",
         "- 여윳돈 비교: 매달 적립하는 돈은 모든 안이 같고, 따로 매달 그 절반만큼 현금(3개월 국채 금리)으로 모아 1단계에 3분의 1, 2단계에 남은 돈의 절반,",
         "  3단계에 전부를 넣습니다. 그 돈을 매달 바로 넣은 경우와 10년 뒤 전체 평가액(적립분 포함)을 견줬습니다(SPY·QQQ 배당 포함 가격).",
         f"- 고르는 조건(결과를 보기 전에 정함): 두 지수 모두 단계 신호 전체의 1년 백분위 {PICK_PCT} 이상인 안 가운데 여윳돈 비교가 가장 나은 안.",
         f"  {PICK_PCT}를 넘는 안이 없으면 1년 백분위 평균이 가장 높은 안.",
         "- 후보는 `INDEX-SIGNALS.md` 결과를 본 뒤 정했습니다. 같은 자료로 고르므로 실제 성적은 이보다 낮을 수 있습니다.", "",
         "## 1. 안별 결과", "",
         "| 안 | 지수 | 기준 | 1단계 이상인 날 | 단계 신호 (서로 다른 시기) | 1년 백분위 (95% 구간) | 1년 뒤 오른 비율 (평소) | 산 뒤 3개월 안 추가 하락 가운데 (나쁜 10%) |",
         "|---|---|---|---:|---:|---|---|---|"]
    for key, e in rows.items():
        for j, nm in enumerate(("S&P 500", "나스닥100")):
            a = e[nm]["all"]
            ci = a["ci"]
            L.append(f"| {(key + ' ' + e['name'] + (' (미리 정한 규칙상 선택)' if key == pick else '')) if j == 0 else ''} | {nm} | "
                     f"{'·'.join('−' + str(s) + '%' for s in e[nm]['steps'])} | {pc(e[nm]['on'])} | {a['n']} ({a['ep']}) | "
                     f"{a['pct']:.0f}" + (f" ({ci[0]:.0f}~{ci[1]:.0f})" if ci[0] is not None else "") +
                     f" | {pc(a['hit'])} ({pc(baseHit[nm])}) | {sp(a['mae'])} ({sp(a['maeP10'])}) |")
    L += ["", "## 2. 단계별 1년 백분위 (단계 신호 수)", "", "| 안 | 지수 | 1단계 | 2단계 | 3단계 |", "|---|---|---:|---:|---:|"]
    for key, e in rows.items():
        for j, nm in enumerate(("S&P 500", "나스닥100")):
            cells = []
            for k in (1, 2, 3):
                s = e[nm]["st"][k]
                cells.append(f"{s['pct']:.0f} ({s['n']})" if s and s["pct"] is not None else "–")
            L.append(f"| {key if j == 0 else ''} | {nm} | " + " | ".join(cells) + " |")
    L += ["", "## 3. 여윳돈 비교 (10년 뒤 전체 평가액 차이, 바로 넣은 경우 대비)", "",
          "| 안 | SPY 가운데 | SPY 나은 구간 | SPY 가장 나쁨 | QQQ 가운데 | QQQ 나은 구간 | QQQ 가장 나쁨 |", "|---|---:|---:|---:|---:|---:|---:|"]
    for key, e in rows.items():
        a, b = e["SPY"], e["QQQ"]
        L.append(f"| {key} | {sp(a['med'])} | {pc(a['win'])} | {sp(a['worst'])} | {sp(b['med'])} | {pc(b['win'])} | {sp(b['worst'])} |")
    L += ["", "## 4. 결과를 본 뒤 추가한 안: VIX 40 이상을 단계에 넣기 (1990년 이후 같은 기간)", "",
          "검증을 통과한 유일한 매수 지표(VIX 40 이상, `INDEX-SIGNALS.md`)를 지금 단계에 넣은 안입니다. 같은 자료에서 고른 지표라 실제보다 좋게 나올 수 있습니다.",
          "VIX 자료가 있는 1990년부터만 세어 지금 기준(R0)과 같은 기간에서 견줍니다.", "",
          "| 안 | 지수 | 단계 신호 | 1년 백분위 | 1년 뒤 오른 비율 (평소) | 3단계 신호 | 3단계 1년 백분위 | 3단계 1년 뒤 오른 비율 | 여윳돈 10년 뒤 차이 가운데 (나은 구간) |",
          "|---|---|---:|---:|---|---:|---:|---:|---|"]
    for key, e in post.items():
        for j, (nm, etf) in enumerate((("S&P 500", "SPY"), ("나스닥100", "QQQ"))):
            a, s3, r = e[nm]["all"], e[nm]["st"][3], e[etf]
            L.append(f"| {(key + ' ' + e['name']) if j == 0 else ''} | {nm} | {a['n']} | {a['pct']:.0f} | {pc(a['hit'])} ({pc(e[nm]['baseHit'])}) | "
                     f"{s3['n'] if s3 else 0} | {s3['pct']:.0f} | {pc(s3['hit'])} | {sp(r['med'])} ({pc(r['win'])}) |" if s3 else
                     f"| {(key + ' ' + e['name']) if j == 0 else ''} | {nm} | {a['n']} | {a['pct']:.0f} | {pc(a['hit'])} ({pc(e[nm]['baseHit'])}) | 0 | – | – | {sp(r['med'])} ({pc(r['win'])}) |")
    L += ["", "## 정리", "",
          f"- 미리 정한 조건을 넘은 안: {', '.join(ok) if ok else '없음'}. 남은 규칙(1년 백분위 평균이 가장 높은 안)으로는 {pick} {rows[pick]['name']}이지만, 지금 기준과의 차이는 95% 구간 안입니다.",
          "- 어느 안이든 여윳돈을 모아 두었다가 단계마다 넣는 것은 바로 넣는 것보다 대체로 적었습니다. 단계는 '언제 더 넣을지'의 참고이고, 적립은 신호와 상관없이 이어 갑니다.",
          "", "## 결정 (2026-12-05)", "",
          "- 하락 기준은 지금(−10·−20·−30%)대로 둡니다. R2는 남은 규칙으로 뽑혔지만 지금 기준과의 차이가 95% 구간 안이고, 나스닥100은 오히려 낮았으며"
          f"({rows['R2']['나스닥100']['all']['pct']:.0f} 대 {rows['R0']['나스닥100']['all']['pct']:.0f}), 여윳돈 비교도 더 나빴습니다"
          f"(SPY {sp(rows['R2']['SPY']['med'])}, QQQ {sp(rows['R2']['QQQ']['med'])}).",
          "- 미국 지수(QQQ, SPY, 나스닥, S&P 500)에는 R4(VIX 40 이상이면 3단계)를 더합니다. 3단계 신호 뒤 1년 오른 비율이"
          f" S&P 500 {pc(post['R0']['S&P 500']['st'][3]['hit'])} → {pc(post['R4']['S&P 500']['st'][3]['hit'])},"
          f" 나스닥100 {pc(post['R0']['나스닥100']['st'][3]['hit'])} → {pc(post['R4']['나스닥100']['st'][3]['hit'])}로 올랐고,"
          f" 여윳돈 비교의 손해도 줄었습니다(SPY {sp(post['R0']['SPY']['med'])} → {sp(post['R4']['SPY']['med'])},"
          f" QQQ {sp(post['R0']['QQQ']['med'])} → {sp(post['R4']['QQQ']['med'])}).",
          f"- R4는 결과를 본 뒤 고른 안이고 3단계 신호도 {post['R4']['S&P 500']['st'][3]['n']}번, {post['R4']['나스닥100']['st'][3]['n']}번으로 적어, 실제 성적은 이보다 낮을 수 있습니다.",
          "- 설정은 `buy-rules.json` 의 `dip.vixRule` 입니다. 코스피와 개별 종목은 VIX 기준을 쓰지 않습니다.",
          "- 수수료, 세금, 환율은 반영하지 않았습니다. 과거 결과가 앞으로의 결과를 보장하지 않습니다.", ""]
    (ROOT / "backtest" / "INDEX-RULES.md").write_text("\n".join(L), encoding="utf-8", newline="\r\n")
    print("INDEX-RULES.md")


if __name__ == "__main__":
    main()
