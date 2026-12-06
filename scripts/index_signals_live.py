"""QQQ·SPY 매수 지표의 지금 값(2026-12-05, 사용자 요청 "특히 qqq SPY의 매수신호를 줄 수 있는 지표도 검토해줘 반영해줘").

- 지표 계산은 검증에 쓴 backtest/index_signals.py 의 indicators·events_of 를 그대로 쓴다. 화면의 지표와 검증한 지표가 같은 계산이다.
- 검증 성적은 index-signal-stats.json(index_signals.py 가 만듦)을 붙인다.
- 보유 기준(10개월선): 지난 월말 종가(배당 포함)가 10개월 평균보다 위면 보유, 아래면 현금. 검증과 같은 규칙.
- 결과: index-signals.json(저장소에 올리지 않음). Update-StockDashboard.ps1 이 읽어 화면과 메일에 쓴다.

사용: python scripts/index_signals_live.py
"""
import datetime as dt
import json
import pathlib
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "backtest"))
import index_signals as S  # noqa: E402

ETFS = [("QQQ", "QQQ", "나스닥100"), ("SPY", "SPY", "S&P 500")]
OUT = ROOT / "index-signals.json"
STATS = ROOT / "index-signal-stats.json"


def r4(v):
    return None if v is None else round(float(v), 4)


def pct_txt(v):
    """비율(0.142) → '−14.2%'. 10% 이상이면 정수."""
    a = abs(v) * 100
    s = f"{a:.0f}" if a >= 9.95 else f"{a:.1f}"
    return ("−" if v < 0 else "+" if v > 0 else "") + s + "%"


def value_of(k, X, i):
    """지표마다 지금 값을 한 줄로."""
    c, m200 = X["c"][i], X["m200"][i]
    if k in ("dd10", "dd20", "dd30"):
        return f"고점 대비 {pct_txt(-X['dd'][i] / 100)}"
    if k == "ma200x10":
        return f"200일선 대비 {pct_txt(c / m200 - 1)}"
    if k == "rsi14":
        return f"RSI(14) {X['r14'][i]:.0f}"
    if k == "rsi2":
        return f"RSI(2) {X['r2'][i]:.0f}, 200일선 {'위' if c > m200 else '아래'}"
    if k == "bb":
        lo = X["m20"][i] - 2 * X["sd20"][i]
        return f"하단보다 {pct_txt(c / lo - 1)}"
    if k == "r20":
        return f"20거래일 {pct_txt(c / X['c'][i - 20] - 1)}"
    if k in ("vix30", "vix40"):
        v = X["vix"][i]
        return "VIX 없음" if v is None else f"VIX {v:.1f}"
    if k == "vixinv":
        v, v3 = X["vix"][i], X["vix3m"][i]
        return "VIX3M 없음" if not v or not v3 else f"VIX {v:.1f}, VIX3M {v3:.1f}"
    if k == "ma200up":
        b = X["below"][i]
        return f"200일선 아래 {b}거래일째" if b else f"200일선 위({pct_txt(c / m200 - 1)})"
    if k == "golden":
        return f"50일선이 200일선보다 {pct_txt(X['m50'][i] / m200 - 1)}"
    return ""


def trend10(rows):
    """10개월선 보유 기준. 지난 월말까지로 판단하고, 지금 값으로 미리 본 결과도 함께."""
    d = [r[0] for r in rows]; adj = [r[4] for r in rows]
    ends = [i for i in range(len(d) - 1) if d[i][:7] != d[i + 1][:7]]
    if len(ends) < 11:
        return None

    def state_at(j):
        avg = sum(adj[x] for x in ends[j - 9:j + 1]) / 10
        return adj[ends[j]] > avg, adj[ends[j]] / avg - 1
    j = len(ends) - 1
    hold, gap = state_at(j)
    prev, _ = state_at(j - 1)
    since = j
    while since - 1 >= 9 and state_at(since - 1)[0] == hold:
        since -= 1
    now_avg = (sum(adj[x] for x in ends[j - 8:j + 1]) + adj[-1]) / 10
    # 계기판의 작은 그림(2026-12-05): 최근 24개 월말 [월, 종가(배당 포함), 10개월 평균] + 이번 달(지금 값으로 미리 본 평균).
    months = [[d[ends[k]][:7], r4(adj[ends[k]]), r4(sum(adj[x] for x in ends[k - 9:k + 1]) / 10)] for k in range(max(9, j - 23), j + 1)]
    if len(d) - 1 > ends[j]:
        months.append([d[-1][:7], r4(adj[-1]), r4(now_avg)])
    return {"monthEnd": d[ends[j]], "hold": hold, "gap": r4(gap), "changed": hold != prev,
            "since": d[ends[since]], "daysAfter": len(d) - 1 - ends[j], "nowGap": r4(adj[-1] / now_avg - 1), "months": months,
            # 이번 달 말 종가가 이 값보다 높으면 10개월 평균 위(평균 = 지난 9개 월말 + 이번 달 말, 2026-12-06 계기판 체크리스트)
            "flipPx": r4(sum(adj[x] for x in ends[j - 8:j + 1]) / 9), "flipMonth": d[-1][:7]}


def main():
    kst = dt.datetime.now(dt.timezone.utc) + dt.timedelta(hours=9)
    out = {"asOf": kst.strftime("%Y-%m-%d %H:%M"), "items": [], "fail": [], "stats": None,
           "signals": [{"k": k, "name": nm, "cat": cat} for k, nm, cat in S.SIGNALS]}
    try:
        out["stats"] = json.load(open(STATS, encoding="utf-8"))
    except Exception as e:
        print("검증 성적 파일을 읽지 못함:", e)
    vrows = S.fetch_one("^VIX", "1998-01-01"); time.sleep(0.4)
    v3rows = S.fetch_one("^VIX3M", "2006-01-01"); time.sleep(0.4)
    vix = [[r[0], r[1]] for r in vrows] if vrows else None
    vix3m = [[r[0], r[1]] for r in v3rows] if v3rows else None
    if not vix:
        out["vixFail"] = True
    if vix:
        out["vix"] = {"date": vrows[-1][0], "v": r4(vrows[-1][1]), "v3m": r4(v3rows[-1][1]) if v3rows else None,
                      "last40": max((r[0] for r in vrows if r[1] >= 40), default=None)}  # 마지막으로 VIX 종가 40 이상인 날(계기판)
    for sym, name, index in ETFS:
        rows = S.fetch_one(sym, "1998-01-01"); time.sleep(0.4)
        if not rows or len(rows) < 300:
            out["fail"].append(name); print(sym, "시세를 받지 못함"); continue
        X = S.indicators(rows, vix, vix3m)
        i = len(rows) - 1
        sig = []
        for k, nm, cat in S.SIGNALS:
            cond = X["cond"][k]
            ev = S.events_of(cond)
            sig.append({"k": k, "on": bool(cond[i]) if cond[i] is not None else None, "new": bool(ev and ev[-1] == i),
                        "last": X["d"][ev[-1]] if ev else None, "val": value_of(k, X, i)})
        item = {"sym": sym, "name": name, "index": index, "date": rows[-1][0], "close": r4(rows[-1][1]),
                "dd": r4(X["dd"][i] / 100), "ma200": r4(X["c"][i] / X["m200"][i] - 1), "sig": sig, "trend": trend10(rows)}
        out["items"].append(item)
        on = [s["k"] for s in sig if s["on"]]
        t = item["trend"]
        print(f"{sym} {rows[-1][0]} 고점 대비 {pct_txt(-item['dd'])}, 켜진 지표 {on or '없음'}, "
              f"10개월선 {('보유' if t['hold'] else '현금') if t else '–'}({t['monthEnd'] if t else ''})")
    OUT.write_text(json.dumps(out, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"지수 매수 지표 {len(out['items'])}종목, 실패 {len(out['fail'])}")


if __name__ == "__main__":
    main()
