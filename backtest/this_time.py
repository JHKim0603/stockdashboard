"""'이번은 다르다' 점검(2026-12-06, 사용자: "추천순서대로 적용해줘" — 고도화 추천 9번, 처음 요청은 "무조건 논리는 '이번은 다르다'
이 판단을 하고 과거의 예상 움직임을 기반으로 투자해 손해를 안보려고하는거야").

묻는 것: 분할 매수 단계에 들어간 날, 경제 상황이 나빴던 때(아래 조건 5개)에는 '떨어질 때 사기'의 1년 뒤 결과가 눈에 띄게 나빴나.
나빴다면 그 조건은 화면에서 "이번은 다르다(과거 평균보다 나쁠 수 있음)" 경고로 쓸 만하다. 이 스크립트는 검증만 하고 화면은 바꾸지 않는다.
결과를 본 사용자가 화면에 넣지 않기로 정했다(2026-12-06, B: 기록만).

사용: python -X utf8 backtest/this_time.py <자료 폴더> [--fetch]
  - 자료 폴더는 index_signals.py 와 같은 폴더(^GSPC, ^NDX, VIX 등). --fetch 면 FRED 월별 자료를 받는다.
  - 결과: backtest/THIS-TIME.md, this-time-stats.json(화면에 쓰지 않음, 기록용)

방법(결과를 보기 전에 정함, 바꾸지 않음):
  - 사건: S&P 500(1950년~)과 나스닥100(1985년~)이 분할 단계(1·2·3단계, 대시보드와 같은 stage_levels)에 새로 들어간 날(stage_entries).
  - 결과: 그날 종가에 사서 1년 뒤 등락(가격 지수, 배당 빠짐). 1년이 안 지난 사건은 뺀다.
  - 조건 5개(그날 알 수 있던 값만 씀. 금리는 전달 월평균, 실업률·물가는 발표가 늦어 두 달 전 값):
      sahm   실업률 경고(삼 법칙): 실업률 3개월 평균이 지난 12개월의 3개월 평균 최저보다 0.5%p 이상 높음 (UNRATE)
      hike   금리 인상 중: 3개월 국채 금리가 6개월 전보다 0.5%p 이상 높음 (TB3MS)
      curve  장단기 금리 역전: 지난 12개월 안에 10년 국채 금리가 3개월 국채 금리보다 낮았던 달이 있음 (GS10 − TB3MS)
      credit 회사채 금리차 확대: 회사채(BAA) − 10년 국채 금리차가 6개월 전보다 0.5%p 이상 큼 (BAA − GS10)
      cpi    물가 5% 이상: 소비자물가 1년 상승률 5% 이상 (CPIAUCSL)
  - 통과(그 조건을 '이번은 다르다' 경고로 쓸 만함) — 아래 셋을 모두 만족:
      1) 두 지수 모두 조건이 켜진 사건이 8번 이상
      2) 두 지수 모두 조건이 켜진 사건의 1년 뒤 오른 비율이 꺼진 사건보다 15%p 이상 낮음
      3) S&P 500 세 시기(1950~1989, 1990~2007, 2008~) 가운데 켜진 사건이 3번 이상인 시기가 2곳 이상이고, 그 가운데 2곳 이상에서 켜진 쪽이 낮음
  - 조건 5개를 한꺼번에 시험하므로 하나쯤은 우연히 통과할 수 있다. 하락장 수가 적어 사건 수보다 서로 다른 시기 수를 같이 본다.
"""
import datetime as dt
import json
import pathlib
import statistics as stt
import sys
import time
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import index_signals as IS  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
FRED = ["UNRATE", "TB3MS", "GS10", "BAA", "CPIAUCSL"]
PASS = {"n": 8, "gap": 0.15, "periodsMinN": 3, "periods": 2}
COND = [("sahm", "실업률 경고(삼 법칙)"), ("hike", "금리 인상 중(3개월 국채 6개월 새 +0.5%p)"), ("curve", "장단기 금리 역전(지난 12개월 안)"),
        ("credit", "회사채 금리차 확대(6개월 새 +0.5%p)"), ("cpi", "물가 상승률 5% 이상")]
PERIODS = [("1950~1989", "1950", "1989"), ("1990~2007", "1990", "2007"), ("2008~", "2008", "2100")]


def fetch_fred(sid, data):
    url = "https://fred.stlouisfed.org/graph/fredgraph.csv?id=" + sid
    req = urllib.request.Request(url, headers={"User-Agent": "backtest-script/1.0"})
    for t in range(3):
        try:
            txt = urllib.request.urlopen(req, timeout=60).read().decode("utf-8")
            break
        except Exception as e:
            print(sid, "retry", e); time.sleep(3)
    else:
        raise SystemExit(sid + " 받기 실패")
    (data / ("fred_" + sid + ".csv")).write_text(txt, encoding="utf-8")


def read_fred(sid, data):
    out = {}
    for line in (data / ("fred_" + sid + ".csv")).read_text(encoding="utf-8").splitlines()[1:]:
        d, v = line.split(",")[:2]
        try:
            out[d[:7]] = float(v)
        except ValueError:
            pass
    return out


def mshift(ym, k):
    y, m = int(ym[:4]), int(ym[5:7]) - 1 + k
    return f"{y + m // 12:04d}-{m % 12 + 1:02d}"


def conditions(F):
    """달(YYYY-MM)마다 그 달에 알 수 있던 조건 값. 금리는 전달, 실업률·물가는 두 달 전 관측."""
    U, T, G, B, C = (F[k] for k in FRED)
    months = sorted(set(T) | set(U))
    u3 = {m: sum(U[mshift(m, -j)] for j in range(3)) / 3 for m in U if all(mshift(m, -j) in U for j in range(3))}
    out = {}
    for m in months:
        r, s = mshift(m, -1), mshift(m, -2)
        c = {}
        if s in u3 and all(mshift(s, -j) in u3 for j in range(1, 13)):
            c["sahm"] = u3[s] - min(u3[mshift(s, -j)] for j in range(1, 13)) >= 0.5
        if r in T and mshift(r, -6) in T:
            c["hike"] = T[r] - T[mshift(r, -6)] >= 0.5
        if all(mshift(r, -j) in G and mshift(r, -j) in T for j in range(12)):
            c["curve"] = any(G[mshift(r, -j)] < T[mshift(r, -j)] for j in range(12))
        if all(x in B and x in G for x in (r, mshift(r, -6))):
            c["credit"] = (B[r] - G[r]) - (B[mshift(r, -6)] - G[mshift(r, -6)]) >= 0.5
        if s in C and mshift(s, -12) in C:
            c["cpi"] = C[s] / C[mshift(s, -12)] - 1 >= 0.05
        out[m] = c
    return out


def hit(v):
    return sum(x > 0 for x in v) / len(v) if v else None


def main():
    data = pathlib.Path(sys.argv[1])
    if "--fetch" in sys.argv:
        for sid in FRED:
            fetch_fred(sid, data); print("FRED", sid); time.sleep(0.5)
    F = {k: read_fred(k, data) for k in FRED}
    CM = conditions(F)
    S = IS.load(data)
    vix = [[r[0], r[1]] for r in S["VIX"]]; vix3m = [[r[0], r[1]] for r in S["VIX3M"]]
    res, ev_of = {}, {}
    for nm in IS.MAIN:
        X = IS.indicators(S[nm], vix, vix3m); O = IS.outcomes(X)
        lv = IS.stage_levels(X)
        ev = []
        for i in IS.stage_entries(lv):
            y = O[i]["1년"]
            if y is None: continue
            ev.append({"d": X["d"][i], "lv": lv[i], "r1y": y, "c": CM.get(X["d"][i][:7], {})})
        ev_of[nm] = ev
        res[nm] = {}
        for k, _ in COND:
            on = [e for e in ev if e["c"].get(k) is True]; off = [e for e in ev if e["c"].get(k) is False]
            per = {}
            if nm == "S&P 500":
                for lab, a, b in PERIODS:
                    po = [e["r1y"] for e in on if a <= e["d"][:4] <= b]; pf = [e["r1y"] for e in off if a <= e["d"][:4] <= b]
                    per[lab] = {"on": len(po), "onHit": hit(po), "off": len(pf), "offHit": hit(pf)}
            res[nm][k] = {"on": len(on), "off": len(off), "onHit": hit([e["r1y"] for e in on]), "offHit": hit([e["r1y"] for e in off]),
                          "onMed": stt.median([e["r1y"] for e in on]) if on else None, "offMed": stt.median([e["r1y"] for e in off]) if off else None,
                          "onEpisodes": IS.episodes([e["d"] for e in on]), "per": per, "onDates": [e["d"] for e in on]}
    verdict = {}
    for k, _ in COND:
        why = []
        for nm in IS.MAIN:
            r = res[nm][k]
            if r["on"] < PASS["n"]: why.append(f"{nm} 켜진 사건 {r['on']}번(기준 {PASS['n']}번)")
            elif r["onHit"] is not None and r["offHit"] is not None and r["offHit"] - r["onHit"] < PASS["gap"]:
                g = r['offHit'] - r['onHit']
                why.append(f"{nm} 켜졌을 때 1년 뒤 오른 비율이 {abs(g) * 100:.1f}%p {'낮음' if g > 0 else '높음'}(15%p 이상 낮아야 함)")
        P = res["S&P 500"][k]["per"]
        q = [lab for lab, v in P.items() if v["on"] >= PASS["periodsMinN"] and v["offHit"] is not None]
        low = [lab for lab in q if P[lab]["onHit"] < P[lab]["offHit"]]
        if len(q) < PASS["periods"] or len(low) < PASS["periods"]:
            why.append(f"S&P 500 시기: 켜진 사건 3번 이상인 시기 {len(q)}곳, 그 가운데 낮은 곳 {len(low)}곳(기준 2곳)")
        verdict[k] = {"pass": not why, "why": why}
    last = max(CM)
    now = {k: CM[last].get(k) for k, _ in COND}
    s2, Cp = mshift(last, -2), F["CPIAUCSL"]
    cpi_now = Cp[s2] / Cp[mshift(s2, -12)] - 1 if s2 in Cp and mshift(s2, -12) in Cp else None
    out = {"//": "backtest/this_time.py 의 '이번은 다르다' 점검 결과. 화면에 쓰지 않는 기록용.", "made": dt.date.today().isoformat(),
           "pass": PASS, "nowMonth": last, "now": now, "cpiNow": cpi_now, "verdict": verdict, "res": res}
    (ROOT / "backtest" / "this-time-stats.json").write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
    write_md(res, verdict, now, last, cpi_now, s2)
    for k, name in COND:
        print(k, "통과" if verdict[k]["pass"] else "안 됨", verdict[k]["why"],
              {nm: (res[nm][k]["on"], round(res[nm][k]["onHit"] or 0, 3), res[nm][k]["off"], round(res[nm][k]["offHit"] or 0, 3)) for nm in IS.MAIN}, "지금", now[k])


def write_md(res, verdict, now, last, cpi_now, s2):
    pc = lambda v: "–" if v is None else f"{v * 100:.0f}%"
    sp = lambda v: "–" if v is None else ("+" if v > 0 else "−" if v < 0 else "") + f"{abs(v) * 100:.0f}%"
    L = ["# '이번은 다르다' 점검 (2026-12-06)", "",
         "사용자 요청: \"추천순서대로 적용해줘\"(고도화 추천 9번). 처음 요청은 \"무조건 논리는 '이번은 다르다' 이 판단을 하고 과거의 예상 움직임을 기반으로 투자해 손해를 안보려고하는거야\".",
         "스크립트는 `backtest/this_time.py` 입니다. 검증만 했고 화면은 바꾸지 않았습니다. 결과를 본 사용자가 화면에 넣지 않고 기록만 두기로 정했습니다(2026-12-06).", "",
         "## 방법 (결과를 보기 전에 정함)", "",
         "- 사건: S&P 500(1950년~)과 나스닥100(1985년~)이 분할 단계(고점 대비 −10·−20·−30%, VIX 40 이상이면 3단계)에 새로 들어간 날. 1년이 지난 것만.",
         "- 그날 경제 상황을 아래 다섯 조건으로 나눠, 조건이 켜진 날과 꺼진 날의 1년 뒤 오른 비율을 견줬습니다. 그날 알 수 있던 값만 썼습니다",
         "  (금리는 전달 월평균, 실업률·물가는 발표가 늦어 두 달 전 값). 자료는 미국 연준 FRED 월별 자료입니다.",
         "- 통과 조건: 두 지수 모두 켜진 사건 8번 이상, 두 지수 모두 켜진 쪽의 1년 뒤 오른 비율이 꺼진 쪽보다 15%p 이상 낮음,",
         "  S&P 500 세 시기(1950~1989, 1990~2007, 2008~) 가운데 켜진 사건 3번 이상인 시기가 2곳 이상이고 그 가운데 2곳 이상에서 켜진 쪽이 낮음.",
         "- 다섯 조건을 한꺼번에 시험해 하나쯤은 우연히 통과할 수 있습니다. 가격 지수라 배당은 빠져 있습니다.", "",
         "## 결과", "",
         "| 조건 | 지수 | 켜진 사건 (서로 다른 시기) | 1년 뒤 오른 비율: 켜짐 / 꺼짐 | 꺼짐 − 켜짐 (클수록 켜졌을 때 나쁨) | 1년 가운데: 켜짐 / 꺼짐 | 판정 |", "|---|---|---:|---|---:|---|---|"]
    for k, name in COND:
        for j, nm in enumerate(IS.MAIN):
            r = res[nm][k]
            gap = "–" if r["onHit"] is None or r["offHit"] is None else f"{(r['offHit'] - r['onHit']) * 100:+.1f}%p"
            L.append(f"| {name if j == 0 else ''} | {nm} | {r['on']} ({r['onEpisodes']}) | {pc(r['onHit'])} / {pc(r['offHit'])} | {gap} | {sp(r['onMed'])} / {sp(r['offMed'])} | "
                     + (("**통과**" if verdict[k]["pass"] else "안 됨") if j == 0 else "") + " |")
    L += ["", "### 통과한 조건 자세히", ""]
    for k, name in COND:
        if not verdict[k]["pass"]: continue
        L.append(f"- {name}: 켜졌을 때 1년 뒤 오른 비율이 낮은 정도(기준 15%p) " + ", ".join(f"{nm} {(res[nm][k]['offHit'] - res[nm][k]['onHit']) * 100:.1f}%p" for nm in IS.MAIN)
                 + "; 서로 다른 시기 " + ", ".join(f"{nm} {res[nm][k]['onEpisodes']}번" for nm in IS.MAIN)
                 + "; 켜졌을 때 1년 가운데 등락 " + ", ".join(f"{nm} {sp(res[nm][k]['onMed'])}" for nm in IS.MAIN) + ".")
        for nm in IS.MAIN:
            yrs = sorted({d[:4] for d in res[nm][k]["onDates"]})
            L.append(f"  - {nm} 켜진 해: {', '.join(yrs)}")
    if not any(v["pass"] for v in verdict.values()): L.append("- 없음")
    L += ["", "### 안 된 이유", ""]
    for k, name in COND:
        if not verdict[k]["pass"]: L.append(f"- {name}: " + "; ".join(verdict[k]["why"]))
    L += ["", "### S&P 500 시기별 (켜짐 횟수, 1년 뒤 오른 비율 켜짐 / 꺼짐)", "", "| 조건 | " + " | ".join(lab for lab, _, _ in PERIODS) + " |", "|---|" + "---|" * len(PERIODS)]
    for k, name in COND:
        P = res["S&P 500"][k]["per"]
        L.append(f"| {name} | " + " | ".join(f"{P[lab]['on']}번, {pc(P[lab]['onHit'])} / {pc(P[lab]['offHit'])}" for lab, _, _ in PERIODS) + " |")
    L += ["", f"## 지금({last} 기준) 켜진 조건", ""]
    L += [f"- {name}: {'켜짐' if now[k] else '꺼짐' if now[k] is False else '계산 못 함(필요한 달의 값이 FRED 에 비어 있음. 실업률은 2025년 10월 값이 발표되지 않았음)'}"
          + (f" (소비자물가 1년 상승률 {cpi_now * 100:.1f}%, {s2} 기준)" if k == "cpi" and cpi_now is not None else "") for k, name in COND]
    L += ["", "## 읽을 때 주의할 점", "",
          "- 미국 지수는 1950년 이후 크게 올랐고 하락장 수는 열 번 남짓입니다. 켜진 사건이 많아 보여도 서로 다른 시기 수는 적습니다.",
          "- 조건이 켜진 때 결과가 나빴더라도, 그 조건이 앞으로도 같은 뜻이라는 보장은 없습니다.", ""]
    (ROOT / "backtest" / "THIS-TIME.md").write_text("\n".join(L), encoding="utf-8", newline="\r\n")
    print("THIS-TIME.md")


if __name__ == "__main__":
    main()
