"""메일용 그래프 그림(PNG)을 만들고 메일 본문의 자리표시(<!--MAIL_CHARTS-->)에 끼운다.

업무 대시보드와 주식 대시보드가 같은 파일을 쓴다(두 저장소에 같은 내용으로 둔다).
  python3 mail_charts.py work    # 업무 참고지표 메일: 핵심 지표 6개월 흐름, 내륙운송료
  python3 mail_charts.py stock   # 주식 메일: 매수 단계 지도, 공포·탐욕지수 1년, 3개월 수익률 순위, QQQ·SPY 신호 계기판

메일 프로그램은 화면의 그래프(SVG, 자바스크립트)를 보여 주지 않는다. 그래서 대시보드와 같은 자료(생성된
dashboard.html 안의 JSON)로 SVG 를 그리고 크롬으로 2배 해상도 PNG 를 찍는다. 메일 발송 도구
(dawidd6/action-send-mail)는 첨부 파일마다 파일 이름을 cid 로 붙이므로 본문에서 <img src="cid:파일이름"> 으로 부른다.
그림을 하나도 만들지 못하면 자리표시를 그대로 두어(보이지 않는 주석) 메일은 지금처럼 글로만 나간다.
그림에 "marker" 를 적으면 공통 자리(<!--MAIL_CHARTS-->)가 아니라 그 자리표시에 따로 들어간다(주식의 수익률 순위는
'기간별 등락' 상자 안, QQQ·SPY 신호 계기판은 'QQQ·SPY 매수 지표' 상자 안). 따로 들어가는 그림은 FALLBACK 부분을 지우지 않는다.
표준 라이브러리만 쓴다(실행 환경에 따로 설치할 것 없음, 한글 글꼴만 필요).
"""
import datetime as dt
import html
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent
OUT = ROOT / "mail-charts"
MARKER = "<!--MAIL_CHARTS-->"
# 그림이 들어가면 지우는 부분: <!--FALLBACK_START--> … <!--FALLBACK_END-->

INK, INK2, MUTED, GRID = "#0b0b0b", "#52514e", "#6e6c66", "#e1e0d9"
# GitHub 실행 환경(우분투)에는 워크플로가 fonts-nanum 을 설치한다. 내 PC(윈도우)에서는 맑은 고딕.
FONT = "'Malgun Gothic','NanumGothic','Noto Sans KR',sans-serif"


def grab(src, name):
    # 값 뒤에 주석이 붙은 줄(const IDXSIG = {...};  // ...)도 읽도록 JSON 이 끝나는 곳까지만 읽는다(2026-12-05).
    m = re.search(r"^\s*const " + name + r" = ", src, re.M)
    if not m:
        return None
    try:
        return json.JSONDecoder().raw_decode(src, m.end())[0]
    except ValueError:
        return None


def esc(s):
    return html.escape(str(s), quote=True)


def day(s):
    s = str(s)
    return dt.date.fromisoformat(s[:10]) if len(s) >= 10 else dt.date(int(s[:4]), int(s[5:7]), 1)


def fmt(v, dec=0):
    return f"{v:,.{dec}f}"


def pct(v):
    if abs(v) < 0.05:
        return "0.0%"
    return ("+" if v > 0 else "−") + f"{abs(v):.1f}%"


def text(x, y, s, size=13, color=INK2, weight=400, anchor="start"):
    return (f'<text x="{x:.1f}" y="{y:.1f}" font-size="{size}" fill="{color}" font-weight="{weight}" '
            f'text-anchor="{anchor}">{esc(s)}</text>')


# ------------------------------------------------------------------ 업무: 핵심 지표 6개월 흐름
def work_trends(page):
    prices = {c.get("id"): c for c in (grab(page, "PRICES") or [])}
    BAD, GOOD, LINE = "#b3221f", "#006300", "#2a78d6"
    spec = [("kcci-sea", "부산→동남아 운임", lambda v: f"${fmt(v)}", "/FEU"),
            ("kcci", "부산발 운임 종합(KCCI)", lambda v: fmt(v), "pt"),
            ("pp", "PP 가격(중국 선물)", lambda v: f"¥{fmt(v)}", "/톤"),
            ("pe", "PE 가격(중국 선물)", lambda v: f"¥{fmt(v)}", "/톤"),
            ("usdkrw", "원/달러 환율", lambda v: f"{fmt(v)}원", ""),
            ("brent", "국제유가(브렌트)", lambda v: f"${v:,.2f}", "/배럴")]
    panels = []
    for cid, name, vf, unit in spec:
        c = prices.get(cid)
        pts = [(day(p["label"]), float(p["value"])) for p in (c or {}).get("points") or [] if p.get("value") is not None]
        if len(pts) < 10:
            continue
        panels.append((name, vf, unit, pts))
    if len(panels) < 2:
        return None
    W, PW, PH, GAP = 600, 290, 178, 20
    rows = (len(panels) + 1) // 2
    H = rows * PH + (rows - 1) * 12 + 26
    g = []
    for k, (name, vf, unit, pts) in enumerate(panels):
        end = pts[-1][0]
        six = [p for p in pts if p[0] >= end - dt.timedelta(days=183)]

        def back(days):
            t = end - dt.timedelta(days=days)
            c = [p for p in pts if p[0] <= t]
            return c[-1][1] if c else None
        last = pts[-1][1]
        b1, b3 = back(30), back(91)
        m1 = (last / b1 - 1) * 100 if b1 else None
        m3 = (last / b3 - 1) * 100 if b3 else None
        ox, oy = (k % 2) * (PW + GAP), (k // 2) * (PH + 12)
        g.append(f'<rect x="{ox}" y="{oy}" width="{PW}" height="{PH}" rx="8" fill="#ffffff" stroke="{GRID}"/>')
        g.append(text(ox + 14, oy + 24, name, 14, INK2, 600))
        g.append(f'<text x="{ox + 14}" y="{oy + 52}" font-size="22" font-weight="700" fill="{INK}">{esc(vf(last))}'
                 f'<tspan font-size="13" font-weight="400" fill="{MUTED}" dx="4">{esc(unit)}</tspan></text>')
        for i, (lab, v) in enumerate((("1개월", m1), ("3개월", m3))):
            if v is None:
                continue
            col = BAD if v > 0.05 else GOOD if v < -0.05 else INK2
            g.append(f'<text x="{ox + PW - 14}" y="{oy + 30 + 20 * i}" font-size="13" text-anchor="end" fill="{MUTED}">{lab} '
                     f'<tspan fill="{col}" font-weight="700">{esc(pct(v))}</tspan></text>')
        x0, x1, y0, y1 = ox + 14, ox + PW - 18, oy + 70, oy + PH - 30
        lo, hi = min(v for _, v in six), max(v for _, v in six)
        pad = (hi - lo) * 0.12 or 1
        lo, hi = lo - pad, hi + pad
        t0, t1 = six[0][0], six[-1][0]
        X = lambda d: x0 + (d - t0).days / max(1, (t1 - t0).days) * (x1 - x0)
        Y = lambda v: y1 - (v - lo) / (hi - lo) * (y1 - y0)
        path = " ".join(("M" if i == 0 else "L") + f"{X(d):.1f},{Y(v):.1f}" for i, (d, v) in enumerate(six))
        g.append(f'<line x1="{x0}" x2="{x1}" y1="{y1}" y2="{y1}" stroke="{GRID}"/>')
        t3 = end - dt.timedelta(days=91)
        if t3 > t0:   # 3개월 전 위치: 3개월 변화를 그림에서 확인하는 기준선
            g.append(f'<line x1="{X(t3):.1f}" x2="{X(t3):.1f}" y1="{y0}" y2="{y1}" stroke="{GRID}"/>')
            g.append(text(X(t3), y1 + 17, "3개월 전", 12, MUTED, anchor="middle"))
        g.append(f'<path d="{path} L{X(t1):.1f},{y1} L{X(t0):.1f},{y1} Z" fill="{LINE}" opacity="0.10"/>')
        g.append(f'<path d="{path}" fill="none" stroke="{LINE}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>')
        g.append(f'<circle cx="{X(t1):.1f}" cy="{Y(last):.1f}" r="4.5" fill="{LINE}" stroke="#ffffff" stroke-width="2"/>')
        g.append(text(x0, y1 + 17, f"{t0.month}월", 12, MUTED))
        g.append(text(x1, y1 + 17, f"{t1.month}/{t1.day}", 12, MUTED, anchor="end"))
    g.append(text(0, H - 4, "빨강은 비용이 오르는 쪽, 초록은 내리는 쪽입니다. 파란 선은 최근 6개월, 점은 최근 값입니다.", 12, MUTED))
    return {"file": "work-trends.png", "w": W, "h": H, "svg": "".join(g),
            "title": "핵심 지표 6개월 흐름", "sub": "1개월·3개월 변화",
            "alt": "부산→동남아 운임, KCCI 종합, PP, PE, 원/달러 환율, 브렌트유의 최근 6개월 흐름과 1개월·3개월 변화"}


# ------------------------------------------------------------------ 업무: 내륙운송료
def work_freight(page):
    sf = grab(page, "SAFE_FREIGHT")
    if not sf or not sf.get("evolution") or not sf.get("window"):
        return None
    BAD, GOOD, LINE = "#b3221f", "#006300", "#2a78d6"
    base = float(sf.get("baseFuel") or 0)
    thr = float(sf.get("threshold") or 50)
    if not base:
        return None
    evo = [(day(e["date"]), float(e["avg"])) for e in sf["evolution"] if e.get("avg") is not None]
    if len(evo) < 3:
        return None
    key = str(sf["window"].get("key") or "")
    m = re.match(r"(\d{4})-Q([1-4])", key)
    if not m:
        return None
    yr, q = int(m.group(1)), int(m.group(2))
    win_start = dt.date(yr, 3 * q - 2, 1)
    win_end = (dt.date(yr + 1, 1, 1) if q == 4 else dt.date(yr, 3 * q + 1, 1)) - dt.timedelta(days=1)
    scen = sf.get("scenario") or {}
    s_avg = (scen.get("current") or {}).get("avg")
    W, H = 600, 310
    L, R, T, B = 58, 160, 30, 48
    vals = [v for _, v in evo] + ([float(s_avg)] if s_avg else [])
    lo, hi = min(base - thr - 40, min(vals) - 20), max(base + thr + 30, max(vals) + 20)
    X = lambda d: L + (d - win_start).days / max(1, (win_end - win_start).days) * (W - L - R)
    Y = lambda v: T + (hi - v) / (hi - lo) * (H - T - B)
    g = [f'<rect x="{L}" y="{Y(base + thr):.1f}" width="{W - L - R}" height="{Y(base - thr) - Y(base + thr):.1f}" fill="#f0efec"/>']
    for v in range(int(lo // 50 * 50 + 50), int(hi), 50):
        g.append(text(L - 8, Y(v) + 4, fmt(v), 12, MUTED, anchor="end"))
    g.append(f'<line x1="{L}" x2="{W - R}" y1="{Y(base + thr):.1f}" y2="{Y(base + thr):.1f}" stroke="{BAD}" stroke-width="1.5" stroke-dasharray="5 4"/>')
    g.append(f'<line x1="{L}" x2="{W - R}" y1="{Y(base - thr):.1f}" y2="{Y(base - thr):.1f}" stroke="{GOOD}" stroke-width="1.5" stroke-dasharray="5 4"/>')
    g.append(f'<line x1="{L}" x2="{W - R}" y1="{Y(base):.1f}" y2="{Y(base):.1f}" stroke="{MUTED}" stroke-width="1" stroke-dasharray="2 3"/>')
    g.append(text(W - R + 8, Y(base + thr) + 4, f"인상 기준 {fmt(base + thr)}", 13, BAD, 700))
    g.append(text(W - R + 8, Y(base) + 4, f"기준 {fmt(base)}", 13, INK2))
    g.append(text(W - R + 8, Y(base - thr) + 4, f"인하 기준 {fmt(base - thr)}", 13, GOOD, 700))
    g.append(text(L + 8, Y(base) - 8, "이 안이면 운임 동결", 12, MUTED))
    path = " ".join(("M" if i == 0 else "L") + f"{X(d):.1f},{Y(v):.1f}" for i, (d, v) in enumerate(evo))
    g.append(f'<path d="{path}" fill="none" stroke="{LINE}" stroke-width="2.2" stroke-linejoin="round"/>')
    td, tv = evo[-1]
    g.append(f'<line x1="{X(td):.1f}" x2="{X(td):.1f}" y1="{T}" y2="{H - B}" stroke="{GRID}"/>')
    g.append(text(X(td), T - 6, "오늘", 12, INK2, 700, anchor="middle"))
    g.append(f'<circle cx="{X(td):.1f}" cy="{Y(tv):.1f}" r="5" fill="{LINE}" stroke="#fff" stroke-width="2"/>')
    g.append(text(X(td) - 10, Y(tv) + 24, f"지금 추정 {fmt(round(tv))}원", 13, INK, 700, anchor="end"))
    if s_avg and scen.get("until") and str(scen["until"]) >= td.isoformat():
        sx, sy = X(win_end) - 2, Y(float(s_avg))
        until = day(scen["until"])
        g.append(f'<circle cx="{sx:.1f}" cy="{sy:.1f}" r="5" fill="#ffffff" stroke="{BAD}" stroke-width="2"/>')
        g.append(text(sx - 12, sy + 5, f"유류세 인하가 {until.month}/{until.day}에 끝나면", 12, BAD, anchor="end"))
        gap = base + thr - float(s_avg)
        tail = f"(인상 기준까지 {fmt(round(gap))}원)" if gap > 0 else "(인상 기준 넘음)"
        g.append(text(sx - 12, sy + 22, f"{fmt(round(float(s_avg)))}원{tail}", 13, BAD, 700, anchor="end"))
    ticks = [win_start, dt.date(win_start.year, win_start.month + 1, 1), dt.date(win_start.year, win_start.month + 2, 1), win_end]
    for d in ticks:
        g.append(text(X(d), H - B + 18, f"{d.month}/{d.day}", 12, MUTED, anchor="middle"))
    g.append(text(L, H - 4, "경유 평균(원/L), 남은 날은 지금 가격이 이어진다고 보고 계산", 12, MUTED))
    verdict = str((sf.get("base") or {}).get("verdict") or "")
    apply_label = str(sf["window"].get("applyLabel") or "")
    title = f"{apply_label} 내륙운송료: {verdict} 예상" if verdict and apply_label else "컨테이너 내륙운송료"
    return {"file": "work-freight.png", "w": W, "h": H, "svg": "".join(g),
            "title": title, "sub": f"{sf['window'].get('label', '')} 경유 평균 추정",
            "alt": f"{sf['window'].get('label', '')} 경유 평균 추정 {fmt(round(tv))}원, 인상 기준 {fmt(base + thr)}원, 인하 기준 {fmt(base - thr)}원"}


# ------------------------------------------------------------------ 주식: 매수 단계 지도
def stock_stages(page):
    st = grab(page, "stocks") or []
    ACC = "#0f766e"
    rows = sorted([x for x in st if isinstance(x.get("ddNow"), (int, float))], key=lambda x: -x["ddNow"])
    if not rows:
        return None
    W, RH, TOP = 600, 28, 8
    H = TOP + RH * len(rows) + 64
    L, TR, R = 104, 372, 600
    axis_max = max(70, int((max(x["ddNow"] for x in rows) + 9) // 10 * 10))
    X = lambda v: L + min(v, axis_max) / axis_max * (TR - L)
    g = []
    for i, x in enumerate(rows):
        y = TOP + i * RH
        steps = [float(s) for s in ((x.get("dip") or {}).get("steps") or [10, 20, 30])][:3]
        lv = int((x.get("dip") or {}).get("level") or 0)
        g.append(text(0, y + 18, x.get("name", x.get("symbol", "")), 13, INK, 600))
        g.append(f'<rect x="{L}" y="{y + 5}" width="{TR - L}" height="16" rx="3" fill="#f3f2ee"/>')
        for k, s in enumerate(steps):
            nx = steps[k + 1] if k + 1 < len(steps) else axis_max
            g.append(f'<rect x="{X(s):.1f}" y="{y + 5}" width="{max(0, X(nx) - X(s)):.1f}" height="16" fill="{ACC}" opacity="{[0.07, 0.13, 0.2][k]}"/>')
        col = "#a8a69e" if lv == 0 else ACC
        op = [1, 0.5, 0.75, 1][min(lv, 3)]
        g.append(f'<rect x="{L}" y="{y + 9}" width="{max(2, X(x["ddNow"]) - L):.1f}" height="8" rx="4" fill="{col}" opacity="{op}"/>')
        g.append(text(TR + 12, y + 18, f"−{x['ddNow']:.1f}%", 13, INK, 700))
        g.append(text(TR + 72, y + 18, f"{lv}단계" if lv else "관망", 13, ACC if lv else MUTED, 700 if lv else 400))
        nxt = next((s for s in steps if s > x["ddNow"]), None)
        if lv >= len(steps):   # 마지막 단계: 화면 매수 단계 지도와 같은 말(2026-11-28, '가장 깊은 단계' 대신)
            g.append(text(R - 3, y + 18, "적극 매수 구간", 12, MUTED, anchor="end"))   # 끝 글자가 그림 가장자리에 걸리지 않게 3px 안쪽
        elif nxt is not None and nxt - x["ddNow"] <= 5:   # 곧 다음 단계인 종목만(모두 적으면 휴대폰에서 붐볐다)
            g.append(text(R - 3, y + 18, f"{steps.index(nxt) + 1}단계까지 −{nxt - x['ddNow']:.1f}%", 12, MUTED, anchor="end"))
    yb = TOP + RH * len(rows) + 4
    for v in range(0, axis_max + 1, 20):
        g.append(text(X(v), yb + 14, "0" if v == 0 else f"−{v}%", 12, MUTED, anchor="middle"))
    g.append(text(0, H - 24, "막대는 52주 고점 대비 하락률, 배경은 분할 1·2·3단계 구간입니다(코인은 20·40·60%).", 12, MUTED))
    g.append(text(0, H - 6, "1단계는 1차 매수, 2단계는 추가 매수, 3단계는 적극 매수 구간입니다.", 12, MUTED))
    return {"file": "stock-stages.png", "w": W, "h": H, "svg": "".join(g),
            "title": "매수 단계 지도", "sub": "52주 고점 대비 하락률이 큰 순",
            "alt": "관심 종목의 52주 고점 대비 하락률과 분할 매수 단계"}


# ------------------------------------------------------------------ 주식: 공포·탐욕지수 1년
def stock_fg(page):
    fg = grab(page, "fearGreed")
    if not fg or not fg.get("trend"):
        return None
    tr = [(day(p["d"]), float(p["s"])) for p in fg["trend"] if p and p.get("s") is not None]
    if len(tr) < 20:
        return None
    W, H = 600, 262
    L, R, T, B = 34, 112, 14, 50
    t0, t1 = tr[0][0], tr[-1][0]
    X = lambda d: L + (d - t0).days / max(1, (t1 - t0).days) * (W - L - R)
    Y = lambda v: T + (100 - v) / 100 * (H - T - B)
    zones = [(0, 25, "극단적 공포", "#c0392b", 0.13), (25, 45, "공포", "#e67e22", 0.10), (45, 56, "중립", None, 0),
             (56, 76, "탐욕", None, 0), (76, 101, "극단적 탐욕", None, 0)]
    now = tr[-1][1]
    g = []
    for a, b, name, col, op in zones:
        bb = min(b, 100)
        if col:
            g.append(f'<rect x="{L}" y="{Y(bb):.1f}" width="{W - L - R}" height="{Y(a) - Y(bb):.1f}" fill="{col}" opacity="{op}"/>')
        here = a <= now < b
        g.append(text(W - R + 12, (Y(a) + Y(bb)) / 2 + 4, name + (f" ← 지금 {now:.0f}" if here else ""),
                      13 if here else 12, INK if here else (INK2 if col else MUTED), 700 if here else (600 if col else 400)))
    for v in (0, 25, 50, 75, 100):
        g.append(f'<line x1="{L}" x2="{W - R}" y1="{Y(v):.1f}" y2="{Y(v):.1f}" stroke="{GRID}"/>')
        g.append(text(L - 6, Y(v) + 4, str(v), 12, MUTED, anchor="end"))
    path = " ".join(("M" if i == 0 else "L") + f"{X(d):.1f},{Y(v):.1f}" for i, (d, v) in enumerate(tr))
    g.append(f'<path d="{path}" fill="none" stroke="{INK}" stroke-width="1.6" stroke-linejoin="round"/>')
    g.append(f'<circle cx="{X(t1):.1f}" cy="{Y(now):.1f}" r="5" fill="{INK}" stroke="#fff" stroke-width="2"/>')
    seen = set()
    for d, _ in tr:
        if d.month in (1, 4, 7, 10) and (d.year, d.month) not in seen and d.day <= 7:
            seen.add((d.year, d.month))
            g.append(text(X(d), H - B + 18, f"{str(d.year)[2:]}.{d.month}", 12, MUTED, anchor="middle"))
    low = sum(1 for _, v in tr if v < 25)
    g.append(text(L, H - 4, f"최근 1년 중 24 이하(극단적 공포)였던 날 {low}일", 12, MUTED))
    return {"file": "stock-feargreed.png", "w": W, "h": H, "svg": "".join(g),
            "title": "시장 심리", "sub": "CNN 공포·탐욕지수 최근 1년",
            "alt": f"공포·탐욕지수 최근 1년 흐름, 지금 {now:.0f}"}


# ------------------------------------------------------------------ 주식: 3개월 수익률 순위
def pct_list(v):
    # 화면 순위 막대와 같은 표기: 100% 이상 정수, 그 밖은 소수 첫째 자리, 0.0%는 보합
    if abs(v) < 0.05:
        return "보합"
    return ("+" if v > 0 else "−") + (f"{abs(v):.0f}" if abs(v) >= 100 else f"{abs(v):.1f}") + "%"


def stock_returns(page):
    # 화면 '수익률 비교'의 기본 화면(3개월 순위 막대)과 같은 값이다. 생성 스크립트가 perf.m3(91일 전 그날 또는 그 전
    # 마지막 종가 기준)으로 넣는다. 오르면 빨강, 내리면 파랑, 시장 지수는 회색 막대(2026-11-28).
    st = grab(page, "stocks") or []
    rows = [x for x in st if isinstance((x.get("perf") or {}).get("m3"), (int, float))]
    if len(rows) < 3:
        return None
    rows.sort(key=lambda x: -x["perf"]["m3"])
    UP, DN, IDX = "#c62828", "#1f5fcc", "#a8a69e"
    # '기간별 등락' 상자 안(본문 600 − 여백)에 들어가므로 상자 폭 536px 로 그린다. 600px 로 그리면 줄어들어 12px 글자가
    # 11px 아래로 작아졌다(공통 규칙 6: 메일 그림도 12px 이상).
    W, RH, TOP = 536, 26, 4
    L, TR = 112, 452
    vs = [x["perf"]["m3"] for x in rows]
    lo, hi = min(0.0, min(vs)), max(0.0, max(vs))
    span = (hi - lo) or 1.0
    X = lambda v: L + (v - lo) / span * (TR - L)
    missing = [x.get("name", x.get("symbol", "")) for x in st
               if x.get("kind") != "index" and not isinstance((x.get("perf") or {}).get("m3"), (int, float))]
    H = TOP + RH * len(rows) + (48 if missing else 30)
    zx = X(0)
    g = []
    for i, x in enumerate(rows):
        y = TOP + i * RH
        v = x["perf"]["m3"]
        idx = x.get("kind") == "index"
        g.append(text(0, y + 17, x.get("name", x.get("symbol", "")), 13, INK2 if idx else INK, 400 if idx else 600))
        col = IDX if idx or abs(v) < 0.05 else (UP if v > 0 else DN)
        x0, x1 = sorted((zx, X(v)))
        g.append(f'<rect x="{x0:.1f}" y="{y + 6}" width="{max(1.5, x1 - x0):.1f}" height="12" rx="2" fill="{col}"/>')
        g.append(text(W, y + 17, pct_list(v), 13, MUTED if abs(v) < 0.05 else (UP if v > 0 else DN), 600, anchor="end"))
    g.append(f'<line x1="{zx:.1f}" x2="{zx:.1f}" y1="{TOP}" y2="{TOP + RH * len(rows)}" stroke="{MUTED}" stroke-width="1"/>')
    yf = TOP + RH * len(rows) + 22
    g.append(text(0, yf, "회색 막대는 시장 지수입니다. 91일 전 종가에서 잰 수익률입니다.", 12, MUTED))
    if missing:
        g.append(text(0, yf + 18, f"{', '.join(missing)} 종목은 자료가 3개월에 못 미쳐 뺐습니다.", 12, MUTED))
    return {"file": "stock-returns.png", "w": W, "h": H, "svg": "".join(g), "marker": "<!--MAIL_CHART_RETURNS-->", "width": W,
            "title": "3개월 수익률 순위", "sub": "관심 종목과 시장 지수, 높은 순",
            "alt": "3개월 수익률 순위: " + ", ".join(f"{x.get('name', '')} {pct_list(x['perf']['m3'])}" for x in rows)}


# ------------------------------------------------------------------ 주식: QQQ·SPY 신호 계기판(2026-12-05)
def stock_idxgauge(page):
    # 화면 'QQQ·SPY 매수 지표' 카드와 같은 값이다(사용자: "어떻게 그 매수하라는 신호를 잘 시각화해서 보여줄지 검토해줘" →
    # "1,2번 적용해줘"). 종목마다 ① 분할 단계 사다리(52주 고점 대비, 가격 눈금) ② VIX 눈금(40 이상이면 3단계)
    # ③ 10개월선 작은 그림을 두 종목 나란히 그린다. 단계는 대시보드 stocks 의 dip(종목 카드와 같은 값), 10개월선과 VIX 는 IDXSIG.
    D = (grab(page, "IDXSIG") or {}).get("d") or {}
    items = [it for it in (D.get("items") or []) if it.get("trend")][:2]
    if not items:
        return None
    stk = {x.get("symbol"): x for x in (grab(page, "stocks") or [])}
    vix = (D.get("vix") or {}).get("v")
    ACC, UP, DN = "#0f766e", "#c62828", "#1f5fcc"
    ZN = ["관망", "1차 매수", "추가 매수", "적극 매수"]
    WD = "월화수목금토일"
    W, GAP, H = 532, 20, 352   # 'QQQ·SPY 매수 지표' 상자(왼쪽 굵은 선 4px) 안 폭
    CW = (W - GAP * (len(items) - 1)) / len(items)
    usd = lambda v: f"${v:,.2f}"
    md = lambda s: f"{day(s).month}/{day(s).day}({WD[day(s).weekday()]})"
    g, alts = [], []

    def tri(x, y):   # 지금 위치 삼각형(아래를 가리킴)
        return f'<path d="M{x - 6:.1f},{y:.1f}L{x + 6:.1f},{y:.1f}L{x:.1f},{y + 7:.1f}Z" fill="{INK}"/>'

    def lab(x, y, s, x0, cw):   # 삼각형 위 글자: 가장자리에서는 안쪽으로 붙인다
        a = "start" if x - x0 < 40 else "end" if x0 + cw - x < 40 else "middle"
        return text(max(x0, x - 4) if a == "start" else min(x0 + cw - 4, x + 4) if a == "end" else x, y, s, 12, INK, 700, a)

    def track(x0, y, h, bounds, X, fills, on, names):
        out = []
        for k in range(len(bounds) - 1):
            a, b = X(bounds[k]) + (1 if k else 0), X(bounds[k + 1]) - (1 if k < len(bounds) - 2 else 0)
            col, op = fills[k]
            out.append(f'<rect x="{a:.1f}" y="{y}" width="{max(0, b - a):.1f}" height="{h}" fill="{col}" fill-opacity="{op}"/>')
            if k == on:
                out.append(f'<rect x="{a + 1:.1f}" y="{y + 1}" width="{max(0, b - a - 2):.1f}" height="{h - 2}" fill="none" stroke="{ACC}" stroke-width="2"/>')
            out.append(text((a + b) / 2, y + h / 2 + 4, names[k], 12, INK if k == on else INK2, 800 if k == on else 400, "middle"))
        return out

    for n, it in enumerate(items):
        x0 = n * (CW + GAP)
        s = stk.get(it["sym"]) or {}
        dip = s.get("dip") or {}
        steps = [float(v) for v in (dip.get("steps") or [10, 20, 30])][:3]
        ser = s.get("series") or []
        px = float(ser[-1]) if ser else float(it["close"])
        high = float(s.get("rangeHigh") or float(it["close"]) / (1 - float(it["dd"])))
        dd = float(dip["dd"]) if isinstance(dip.get("dd"), (int, float)) else max(0.0, float(it["dd"]) * 100)
        dlv = sum(1 for v in steps if dd >= v)
        lv = min(3, int(dip.get("level") or 0)) if dip else dlv
        vr = dip.get("vixRule") or {}
        tr = it["trend"]
        hold = bool(tr.get("hold"))
        tcol = UP if hold else DN
        # 머리와 결론
        g.append(f'<text x="{x0:.1f}" y="16" fill="{INK}"><tspan font-size="15" font-weight="800">{esc(it.get("name", it["sym"]))}</tspan>'
                 f'<tspan dx="6" font-size="12" fill="{MUTED}">{esc(it.get("index", ""))}</tspan></text>')
        g.append(text(x0 + CW - 4, 16, f'{md(it["date"])} {usd(float(it["close"]))}', 12, MUTED, anchor="end"))   # 끝 글자가 잘리지 않게 4px 안쪽
        verdict = ZN[lv] + " 구간" if lv else "단계 전(관망)"
        g.append(f'<text x="{x0:.1f}" y="42"><tspan font-size="16" font-weight="800" fill="{ACC if lv else INK2}">{esc(verdict)}</tspan>'
                 f'<tspan dx="8" font-size="13" font-weight="700" fill="{tcol}">10개월선 {"위" if hold else "아래"}</tspan></text>')
        if lv >= 3:
            nx = "적극 매수 구간, 더 아래 단계는 없습니다"
        else:
            p = high * (1 - steps[lv] / 100)
            nx = f"{ZN[lv + 1]} {usd(p)}부터 · {max(0.0, (1 - p / px) * 100):.1f}% 아래"
        g.append(text(x0, 62, nx, 12.5, INK2))
        # ① 분할 단계 사다리
        end = steps[2] + (steps[2] - steps[1])
        X = lambda v, x0=x0, end=end: x0 + max(0.0, min(v, end)) / end * CW
        g.append(text(x0, 86, f"분할 단계 · 52주 고점 {usd(high)} 대비", 12, MUTED))
        mx = X(dd)
        g.append(lab(mx, 104, f"지금 −{dd:.1f}%", x0, CW))
        g.append(tri(mx, 107))
        g += track(x0, 116, 22, [0] + steps + [end], X, [(MUTED, .10), (ACC, .08), (ACC, .15), (ACC, .24)], dlv, ZN)
        g.append(text(x0, 153, "0", 12, MUTED))
        for k, v in enumerate(steps):
            g.append(text(X(v), 153, f"−{v:g}%", 12, MUTED, anchor="middle"))
            g.append(text(X(v), 168, usd(high * (1 - v / 100)), 12, MUTED, anchor="middle"))
        g.append(text(x0 + CW - 4, 153, f"−{end:g}%", 12, MUTED, anchor="end"))
        # ② VIX 눈금
        if isinstance(vix, (int, float)):
            vl = float(vr.get("vix") or 40)
            VX = lambda v, x0=x0, vl=vl: x0 + (max(10.0, min(vl + 10, v)) - 10) / vl * CW
            vk = 3 if vix >= vl else 2 if vix >= 30 else 1 if vix >= 20 else 0
            g.append(text(x0, 194, f"VIX · {vl:g} 이상이면 하락 폭과 관계없이 {int(vr.get('level') or 3)}단계" if vr else "VIX", 12, MUTED))
            vxm = VX(vix)
            g.append(lab(vxm, 212, f"VIX {vix:.1f}" + ("" if vix >= vl else f" · {vl:g}까지 {vl - vix:.1f}"), x0, CW))
            g.append(tri(vxm, 215))
            g += track(x0, 224, 18, [10, 20, 30, vl, vl + 10], VX, [(MUTED, .06), (MUTED, .11), (MUTED, .17), (ACC, .24)], vk,
                       ["안정", "보통", "불안", f"{int(vr.get('level') or 3)}단계" if vr else f"{vl:g} 이상"])
            for k, v in enumerate([10, 20, 30, vl, vl + 10]):
                g.append(text(VX(v) - (4 if k == 4 else 0), 258, f"{v:g}" + ("+" if k == 4 else ""), 12, MUTED,
                              anchor="start" if k == 0 else "end" if k == 4 else "middle"))
        # ③ 10개월선(지난 월말 기준) + 최근 24개 월말 작은 그림
        g.append(f'<text x="{x0:.1f}" y="282" font-size="12"><tspan fill="{MUTED}">10개월선 · </tspan>'
                 f'<tspan font-weight="700" fill="{tcol}">{"위" if hold else "아래"}</tspan>'
                 f'<tspan fill="{MUTED}"> · {day(tr["monthEnd"]).month}월 말 {pct(float(tr["gap"]) * 100)}(지금 {pct(float(tr["nowGap"]) * 100)})</tspan></text>')
        m = [r for r in (tr.get("months") or []) if r[1] is not None and r[2] is not None]
        if len(m) >= 3:
            T0, T1, R = 292, 334, 56
            ys = [v for r in m for v in (r[1], r[2])]
            lo, hi = min(ys) * 0.99, max(ys) * 1.01
            MX = lambda i, x0=x0, k=len(m): x0 + 3 + i / (k - 1) * (CW - R - 3)   # 첫 점이 가장자리에 걸리지 않게
            MY = lambda v, lo=lo, hi=hi: T0 + (1 - (v - lo) / (hi - lo)) * (T1 - T0)
            pth = lambda j: "".join(("M" if i == 0 else "L") + f"{MX(i):.1f},{MY(r[j]):.1f}" for i, r in enumerate(m))
            g.append(f'<path d="{pth(2)}" fill="none" stroke="{MUTED}" stroke-width="2" stroke-dasharray="4 3"/>')
            g.append(f'<path d="{pth(1)}" fill="none" stroke="{INK2}" stroke-width="1.6"/>')
            for i, r in enumerate(m):
                c = UP if r[1] > r[2] else DN
                last = i == len(m) - 1
                g.append(f'<circle cx="{MX(i):.1f}" cy="{MY(r[1]):.1f}" r="{3.5 if last else 2.6}" fill="{"#fff" if last else c}" '
                         f'stroke="{c if last else "#fff"}" stroke-width="{2 if last else 0.8}"/>')
            g.append(text(MX(len(m) - 1) + 8, MY(m[-1][2]) + 4, "10개월", 12, MUTED))
            g.append(text(x0, H - 2, f"{m[0][0][:4]}.{int(m[0][0][5:7])}", 12, MUTED))
            g.append(text(x0 + CW - R, H - 2, "지금", 12, MUTED, anchor="end"))
        alts.append(f'{it.get("name", it["sym"])} {verdict}(고점 대비 −{dd:.1f}%), 10개월선 {"위" if hold else "아래"}')
    if len(items) > 1:
        g.append(f'<line x1="{CW + GAP / 2:.1f}" x2="{CW + GAP / 2:.1f}" y1="4" y2="{H - 4}" stroke="{GRID}"/>')
    return {"file": "stock-idxgauge.png", "w": W, "h": H, "svg": "".join(g), "marker": "<!--MAIL_CHART_IDX-->", "width": W,
            "title": "QQQ·SPY 신호 계기판", "sub": f"{md(items[0]['date'])} 종가 · 분할 단계, VIX, 10개월선",
            "alt": "; ".join(alts) + (f"; VIX {vix:.1f}" if isinstance(vix, (int, float)) else "")}


# ------------------------------------------------------------------ 그림 찍기, 메일에 끼우기
def find_chrome():
    for c in ("google-chrome", "google-chrome-stable", "chromium", "chromium-browser", "chrome"):
        p = shutil.which(c)
        if p:
            return p
    for p in (r"C:\Program Files\Google\Chrome\Application\chrome.exe", r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"):
        if os.path.exists(p):
            return p
    return None


def shoot(chrome, chart, tmp):
    page = (f'<!doctype html><html><head><meta charset="utf-8"><style>html,body{{margin:0;background:#fff;overflow:hidden}}'
            f'svg{{display:block;font-family:{FONT}}}</style></head><body>'
            f'<svg width="{chart["w"]}" height="{chart["h"]}" viewBox="0 0 {chart["w"]} {chart["h"]}" xmlns="http://www.w3.org/2000/svg">'
            f'{chart["svg"]}</svg></body></html>')
    src = pathlib.Path(tmp) / (chart["file"] + ".html")
    src.write_text(page, encoding="utf-8")
    out = OUT / chart["file"]
    if out.exists():
        out.unlink()
    subprocess.run([chrome, "--headless=new", "--disable-gpu", "--no-sandbox", "--hide-scrollbars",
                    "--force-device-scale-factor=2", f"--window-size={chart['w']},{chart['h']}",
                    f"--screenshot={out}", src.as_uri()], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=90)
    return out.exists() and out.stat().st_size > 2000


def block(chart, width):
    # Outlook 은 CSS 폭을 무시하고 width 속성을 따르므로 둘 다 적는다.
    return (f'<div style="margin:0 0 14px;">'
            f'<div style="font-size:13.5px;font-weight:700;color:#0b0b0b;margin:0 0 6px;">{esc(chart["title"])}'
            f' <span style="font-weight:400;font-size:12px;color:#6e6c66;">{esc(chart["sub"])}</span></div>'
            f'<img src="cid:{chart["file"]}" width="{width}" alt="{esc(chart["alt"])}" '
            f'style="display:block;width:100%;max-width:{width}px;height:auto;border:0;"></div>')


def main():
    kind = sys.argv[1] if len(sys.argv) > 1 else ""
    page_path = ROOT / (sys.argv[2] if len(sys.argv) > 2 else "dashboard.html")
    mail_path = ROOT / (sys.argv[3] if len(sys.argv) > 3 else "email-summary.html")
    makers = {"work": ([work_trends, work_freight], 536), "stock": ([stock_stages, stock_fg, stock_returns, stock_idxgauge], 568)}
    if kind not in makers:
        sys.exit("사용법: python3 mail_charts.py work|stock")
    funcs, width = makers[kind]
    page = page_path.read_text(encoding="utf-8")
    mail = mail_path.read_text(encoding="utf-8")
    if MARKER not in mail:
        print("메일 본문에 그림 자리표시가 없어 그림을 넣지 않습니다.")
        return
    chrome = find_chrome()
    if not chrome:
        print("크롬을 찾지 못해 그림 없이 보냅니다.")
        return
    OUT.mkdir(exist_ok=True)
    for f in OUT.glob("*.png"):
        f.unlink()
    done, extra = [], []   # extra: 자기 자리표시("marker")에 따로 들어가는 그림
    with tempfile.TemporaryDirectory() as tmp:
        for fn in funcs:
            try:
                chart = fn(page)
            except Exception as e:   # 그림 하나가 실패해도 나머지와 메일은 나간다
                print(f"그림 만들기 실패({fn.__name__}): {e}")
                continue
            if not chart:
                print(f"자료가 부족해 건너뜀: {fn.__name__}")
                continue
            if shoot(chrome, chart, tmp):
                (extra if chart.get("marker") else done).append(chart)
                print(f"그림 {chart['file']}: {(OUT / chart['file']).stat().st_size // 1024}KB")
            else:
                print(f"그림 찍기 실패: {chart['file']}")
    if done:
        mail = mail.replace(MARKER, "".join(block(c, width) for c in done), 1)
        # 그림이 대신하는 부분(업무: 타일 줄, 주식: 매수 단계 상자·공포탐욕 상자)은 그림이 들어갔을 때만 지운다.
        # 그림을 못 만든 날은 그대로 남아 메일이 글로 같은 내용을 전한다.
        mail = re.sub(r"<!--FALLBACK_START-->.*?<!--FALLBACK_END-->", "", mail, flags=re.S)
    placed = 0
    for c in extra:
        if c["marker"] in mail:
            mail = mail.replace(c["marker"], block(c, c.get("width", width)), 1)
            placed += 1
        else:
            print(f"메일 본문에 {c['marker']} 자리가 없어 넣지 않음: {c['file']}")
            (OUT / c["file"]).unlink()   # 넣지 않은 그림이 첨부 파일로만 붙지 않게
    if done or placed:
        mail_path.write_text(mail, encoding="utf-8")
    print(f"메일 그림 {len(done) + placed}장 넣음")


if __name__ == "__main__":
    main()
