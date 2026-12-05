"""과거 기반 예상(2026-12-05, 사용자 결정 B): 종목마다 1개월·3개월 뒤 오를 확률, 1개월 범위, 최대 하락, '이번은 다르다' 판단.

사용자 요청: "내가 원하는 건 과거의 데이터를 기반으로 어떻게 움직일지 예상을 하는 걸 원해. 그리고 무조건 논리는
'이번은 다르다' 이 판단을 하고 과거의 예상 움직임을 기반으로 투자해 손해를 안보려고하는거야" → 검증 결과를 본 뒤 "B 로 하자".

- 계산은 검증에 쓴 backtest/direction_check.py 의 prep·predict·run(live=True)과 different_check.mark 를 그대로 쓴다.
  화면에 보이는 확률과 검증한 확률이 같은 계산이다.
- 검증 성적(backtest-forecast-stats.json)과 실제 기록(forecast-log.json, 봇이 커밋)을 함께 적는다.
  실제 기록은 날마다 예상을 남기고 기간이 지나면 실제 결과와 맞춰 채점한다.
- 결과: forecast.json(저장소에 올리지 않음). Update-StockDashboard.ps1 이 읽어 화면과 메일에 쓴다.

사용: python scripts/forecast.py   (numpy 필요. GitHub 실행은 대시보드 만들기 전에 돌린다)
"""
import datetime as dt
import json
import math
import pathlib
import sys
import time

import numpy as np

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "backtest"))
import forecast_check as fc  # noqa: E402
import different_check as dc  # noqa: E402
import direction_check as dr  # noqa: E402

HS = [21, 63]
PARTS = [("M2", "같은 국면"), ("M3", "비슷한 날"), ("M5", "추세(12개월)"), ("M6", "200일선"), ("M7", "통계 모형")]
LOG = ROOT / "forecast-log.json"
OUT = ROOT / "forecast.json"
STATS = ROOT / "backtest-forecast-stats.json"


def r4(v):
    return None if v is None or (isinstance(v, float) and not math.isfinite(v)) else round(float(v), 4)


def why_of(r):
    out = []
    if r["f1"]:
        out.append("지난 기록에 드문 값(" + ", ".join(fc.FEAT[f] for f in r["extf"]) + ")")
    if r["f2"]:
        out.append(f"비슷한 시기가 {r['ep']}번뿐")
    if r["f3"]:
        out.append("비슷한 날도 지금과 차이가 큼")
    if r["f4"]:
        out.append(f"최근 1개월 범위 예상이 {round(r['recent_br'] * 100)}% 빗나감")
    return out


def main():
    kst = dt.datetime.now(dt.timezone.utc) + dt.timedelta(hours=9)
    wl = json.load(open(ROOT / "watchlist.json", encoding="utf-8"))
    out = {"asOf": kst.strftime("%Y-%m-%d %H:%M"), "items": [], "fail": [], "short": [], "stats": None, "track": {}}
    try:
        out["stats"] = json.load(open(STATS, encoding="utf-8"))
    except Exception as e:
        print("검증 성적 파일을 읽지 못함:", e)
    vrows = fc.fetch_rows("^VIX")
    vix = (np.array([r[0] for r in vrows]), np.array([r[1] for r in vrows], float)) if vrows else None
    if vix is None:
        out["vixFail"] = True
    series, kinds = {}, {}
    for w in wl:
        sym = w["Symbol"]
        name = w.get("DisplayName", sym)
        rec = {"symbol": sym, "name": name, "group": w.get("Group", "")}
        kinds[sym] = fc.kind_of(rec)
        t0 = time.time()
        rows = fc.fetch_rows(sym)
        time.sleep(0.4)
        if not rows:
            out["fail"].append(name)
            print(f"{sym:10s} 시세를 받지 못함")
            continue
        rec["rows"] = rows
        series[sym] = ([r[0] for r in rows], np.array([r[1] for r in rows], float))
        recs = dr.run(rec, vix, live=True, hs=HS)
        n = len(rows)
        last = [r for r in recs if r["i"] == n - 1]
        if len(last) < len(HS):
            out["short"].append(name)
            print(f"{sym:10s} 자료가 짧아 예상하지 않음({n}일)")
            continue
        dc.mark(recs)
        item = {"sym": sym, "name": name, "kind": kinds[sym], "date": rows[-1][0], "h": {}}
        for r in last:
            p = r["p"]
            item["h"][str(r["H"])] = {
                "p": r4(p["M8"]), "p0": r4(p["M0"]), "parts": [{"n": nm, "p": r4(p[m])} for m, nm in PARTS],
                "lo": r4(r["q"]["M1"][0]), "hi": r4(r["q"]["M1"][4]), "dd": r4(r["mq"]["M1"][0]),
                "diff": bool(r["diff"]), "why": why_of(r)}
        out["items"].append(item)
        h1 = item["h"]["21"]
        print(f"{sym:10s} 1개월 오를 확률 {h1['p'] * 100:.0f}% (평소 {h1['p0'] * 100:.0f}%), 범위 {h1['lo'] * 100:+.1f}~{h1['hi'] * 100:+.1f}%, "
              f"{'다름' if h1['diff'] else '비슷함'} ({time.time() - t0:.0f}초)")

    # 실제 기록: 같은 날짜(시세 마지막 날)의 예상은 마지막 실행 값으로 바꿔 둔다.
    try:
        log = json.load(open(LOG, encoding="utf-8"))
    except Exception:
        log = {"v": 1, "cols": ["date", "sym", "H", "p", "p0", "lo", "hi", "dd"], "rows": []}
    idx = {(r[0], r[1], r[2]): k for k, r in enumerate(log["rows"])}
    for it in out["items"]:
        for H in HS:
            h = it["h"][str(H)]
            row = [it["date"], it["sym"], H, h["p"], h["p0"], h["lo"], h["hi"], h["dd"]]
            key = (it["date"], it["sym"], H)
            if key in idx:
                log["rows"][idx[key]] = row
            else:
                idx[key] = len(log["rows"]); log["rows"].append(row)
    log["rows"].sort(key=lambda r: (r[0], r[1], r[2]))
    LOG.write_text(json.dumps(log, ensure_ascii=False, separators=(",", ":")).replace("],[", "],\n["), encoding="utf-8")

    # 채점: 예상한 날 종가에서 H 거래일 뒤 종가까지
    first = min((r[0] for r in log["rows"]), default=None)
    for kd in dr.KINDS + ["전체"]:
        for H in HS:
            sc = []
            for d, sym, h, p, p0, lo, hi, ddv in log["rows"]:
                if h != H or (kd != "전체" and kinds.get(sym) != kd) or sym not in series:
                    continue
                dates, closes = series[sym]
                try:
                    k = dates.index(d)
                except ValueError:
                    continue
                if k + H < len(closes):
                    y = closes[k + H] / closes[k] - 1
                    sc.append((p, p0, lo, hi, y))
            ent = {"n": len(sc)}
            if sc:
                a = np.array(sc, float)
                up = (a[:, 4] > 0).astype(float)
                b0 = ((a[:, 1] - up) ** 2).sum()
                ent.update(skill=r4(1 - ((a[:, 0] - up) ** 2).sum() / b0) if b0 > 0 else None,
                           up=r4(up.mean()), pAvg=r4(a[:, 0].mean()), cov80=r4(((a[:, 4] >= a[:, 2]) & (a[:, 4] <= a[:, 3])).mean()))
            out["track"][f"{kd}|{H}"] = ent
    out["track"]["first"] = first
    OUT.write_text(json.dumps(out, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"과거 기반 예상 {len(out['items'])}종목, 시세 실패 {len(out['fail'])}, 자료 짧음 {len(out['short'])}, 기록 {len(log['rows'])}줄(첫날 {first})")


if __name__ == "__main__":
    main()
