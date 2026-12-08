# stockdashboard 작업 안내

세 대시보드가 함께 따르는 규칙은 아래 파일에 있습니다. 먼저 읽고 따릅니다.

@DASHBOARD-RULES.md

## 이 저장소

- 이름: **JH 투자 DASHBOARD**(화면 제목, 메일 제목·머리, 보내는 사람). 개인 투자 참고용입니다.
- 사용자는 2026-12-05부터 지수(QQQ·SPY) 투자 위주입니다("이제 지수투자 위주로 진행할거야"). 지수 관련 내용을 앞에 둡니다.
- 페이지: https://jhkim0603.github.io/stockdashboard/ , 기본 가지는 `master` 입니다(다른 두 저장소는 `main`).
- 주요 파일
  - `Update-StockDashboard.ps1`: 시세·뉴스를 받아 `dashboard.html` 과 메일(`email-summary.html`, `email-subject.txt`)을 만듭니다.
  - `template.html`: 화면. 자료는 `const 이름 = …;` 자리에 들어갑니다.
  - `watchlist.json`(관심 종목), `buy-rules.json`(사용자 본인의 매수 기준: 분할 매수 단계, 이평선 도달), `market-calendar.json`(해마다 갱신)
  - `backtest/`: 매수 기준의 과거 10년 검증. 규칙을 바꾸면 다시 돌려 `backtest-stats.json` 을 새로 만듭니다.
    `backtest/forecast_check.py` 는 앞으로의 움직임 예상 검증입니다(2026-12-05, 결과 `backtest/FORECAST-CHECK.md`). 오를지 내릴지는 평소보다 못했고 1개월 변동폭만 조금 나았습니다. `backtest/different_check.py`(결과 `DIFFERENT-CHECK.md`)는 '이번은 다르다'를 먼저 판단하고 과거 예상대로 사는 규칙의 검증으로, 손실 비율이 줄지 않았습니다. `backtest/direction_check.py`(결과 `DIRECTION-CHECK.md`)는 오를 확률 상세 검증이고 화면용 검증 성적 `backtest-forecast-stats.json` 을 만듭니다. 예상 기능 이야기가 나오면 이 결과부터 봅니다.
  - `backtest/index_signals.py`(결과 `INDEX-SIGNALS.md`, 화면 성적 `index-signal-stats.json`): QQQ·SPY 매수 지표 검토(2026-12-05). 후보 13개 중 VIX 40 이상과
    보유 기준 10개월선만 통과했습니다. 기준값과 통과 조건은 미리 정한 것만 쓰고, 바꾸면 다시 돌려 성적 파일을 새로 만듭니다.
  - `scripts/index_signals_live.py`: QQQ·SPY 매수 지표의 지금 값(검증 함수를 그대로 씀) → `index-signals.json`(저장소에 올리지 않음).
    화면 'QQQ·SPY 매수 지표'는 계기판입니다(2026-12-05): 카드마다 분할 단계 사다리(단계는 `stocks` 의 `dip`, 종목 카드와 같은 값), VIX 눈금,
    10개월선 작은 그림(`trend.months`), 그 아래 단계 × 10개월선 표(`index-signal-stats.json` 의 `combo`). 메일은 같은 계기판을 그림으로
    (`mail_charts.py` 의 `stock_idxgauge`, `<!--MAIL_CHART_IDX-->`) 넣고 같은 문장을 글로 둡니다.
    2026-12-06 부터 카드와 메일 그림은 판정 중심입니다(판정 띠 → 과거 같은 자리 vs 아무 날 막대 → 체크리스트 → 가격 사다리). 판정 기준(내 규칙이
    켜졌는지 + 그 종목이 따라가는 지수의 같은 자리 성적이 아무 날보다 3%p 넘게 높은지·낮은지)과 문구는 화면 `verdictOf`·`VD`, 메일 그림
    `stock_idxgauge`, 메일 글 `$ixVdTitle` 세 곳이 같아야 합니다. 표 아래 설명의 `judge` 도 같은 3%p 기준입니다.
    같은 날 종목 카드 그래프에 매수 구간 띠(`.stage-band`, 매수 단계 지도와 같은 청록 농도)를, 이 구역 맨 아래에 접힌 칸 '상장 이후 3단계에 들어간 날'
    (`hist`, `drawHist`)을 더했습니다. 단계 계산은 `backtest/index_signals.py` 의 `stage_levels`·`stage_entries` 하나를 검증(`combo`)과 라이브(`stage3_hist`)가
    같이 씁니다. 단계 규칙을 바꾸면 검증을 다시 돌려 성적 파일과 이 그림이 같은 계산인지 봅니다.
  - 2026-12-06 '오늘의 판정' 줄(머리글 아래 `#today-vd`)과 메일 제목의 판정(`$ixVdSubject`)도 같은 판정입니다. '가까움'(다음 단계 가격 2% 안, 또는 월말 7일 안이고
    10개월선이 바뀌는 가격 2% 안)은 화면 `nearOf`, 메일 `stock-mail.ps1`, 메일 그림 `mail_charts.py` 세 곳이 같은 기준이어야 합니다.
  - '지수 위주 보기'(`#idx-mode`)는 지수·ETF 와 상관없는 구역을 `idx-off` 로 접습니다. 새 구역을 더하면 접을지 남길지 `idxMode` 의 목록에 정합니다.
  - '내 분할 규칙 성적표'(`rulecard`)는 `backtest/index_signals.py` 가 만듭니다. 결과가 나빠도 그대로 보이는 것이 조건이었습니다(방법은 결과 전에 정함).
  - '이번은 다르다' 점검(`backtest/this_time.py`)은 검증 기록만 둡니다. 사용자가 결과를 보고 화면에 넣지 않기로 했습니다(2026-12-06, B).
    성적표 비율 30·30·40%, '가까움' 2%·7일도 사용자가 기본값 그대로 두기로 했습니다. FRED 는 이 PC 에서 인증서 확인이 안 되므로
    받을 때는 GitHub 실행 환경을 씁니다(확인을 끄지 않음).
  - `backtest/index_rules.py`(결과 `INDEX-RULES.md`): 지수 분할 단계 기준 비교(2026-12-05). 하락 기준(−10·−20·−30%)은 그대로 두고 미국 지수(QQQ, SPY,
    나스닥, S&P 500)만 VIX 40 이상이면 3단계입니다(`buy-rules.json` 의 `dip.vixRule`). 대시보드 `Get-DipSignal` 과 `backtest/backtest.py` 가 같은 규칙을
    씁니다(VIX 는 그날이나 그 앞 가장 가까운 날 종가). 결과를 본 뒤 고른 규칙이라 기준값을 성적에 맞춰 더 고치지 않습니다.
  - `watchlist.json` 의 QQQ·SPY 는 분야 '지수 ETF'입니다. 과거 성적과 분할 매수 단계는 지수와 같게 봅니다(`DipMA: []`, `Get-StatGroup`).
  - `scripts/forecast.py`: 과거 기반 예상(2026-12-05). 검증에 쓴 함수를 그대로 불러 `forecast.json`(저장소에 올리지 않음)을 만들고 `forecast-log.json` 에 날마다의 예상을 쌓습니다. 계산을 바꾸면 검증을 다시 돌려 화면 성적과 맞춥니다.
  - `news-filter.ps1`, `mail_charts.py`, `dashboard-common.ps1`: work-dashboard 와 똑같은 파일입니다. 고치면 두 저장소를 같이 고칩니다.
  - `scripts/stock-analysis.ps1`(계산·화면), `scripts/stock-mail.ps1`(메일): 본 파일이 점(.)으로 불러 쓰는 부분입니다(2026-12-04). 경로는 `$root` 를 씁니다.

## 실행과 확인

- 로컬 실행(Windows PowerShell 5.1, 브라우저를 열지 않음, 몇 분): `python scripts/forecast.py`(numpy 필요, 약 35초), `python scripts/index_signals_live.py`(약 10초)
  다음 `$env:CI = "1"; .\Update-StockDashboard.ps1`.
  `forecast.json`, `index-signals.json` 이 없거나 30시간 넘게 지났으면 화면과 메일에 안내 문장이 나옵니다.
- 로컬 실행 뒤 되돌릴 파일(봇이 관리): `earnings-cache.json`, `target-cache.json`, `signal-log.json`, `indicator-cache.json`, `news-topic-cache.json`, `funds-cache.json`, `.last-digest`, `forecast-log.json`(새 파일이면 지움)
- 종목 기사는 국내 기사만, 국내 기사가 없을 때만 영문 원문 제목(2026-12-08 사용자 결정). 기계 번역은 다시 넣지 않습니다.
  같은 기준은 '평소(모든 날)', 통계 값은 '점수'·'보통'으로 부릅니다('아무 날', '백분위', '가운데', '자리'는 쓰지 않음).
- 고도화 계획과 진행 상황은 `ROADMAP.md` 입니다(2026-11-29 1~3단계 끝).
- 화면 밖 구역은 볼 때 배치합니다(`content-visibility: auto`, 2026-12-04). 화면 글을 모두 뽑거나 전체를 찍어 점검할 때는 그 설정을 끈 사본으로 봅니다.
- 이 PC 는 C 드라이브가 거의 차 있습니다. 로컬 실행과 크롬 점검 전에 `$env:TEMP`, `$env:TMP` 를 D 드라이브 폴더로 바꾸고, 크롬 프로필도 D 드라이브에 둡니다.
- 메일 그림 확인: `python mail_charts.py stock dashboard.html <메일 파일 복사본>` (원본 `email-summary.html` 은 건드리지 않게 복사본에 넣습니다)
- 화면 스크립트는 즉시 실행 함수 안에 있어 종목 자료가 전역 변수가 아닙니다. 브라우저 점검은 화면(DOM)으로 합니다.
- 시험 실행: `gh workflow run update-dashboard.yml -R JHKim0603/stockdashboard -f send_email=false` (아무것도 주지 않으면 메일이 나갑니다)

## 이 저장소의 색과 표현

- 상승은 빨강(`--rise`), 하락은 파랑(`--fall`)입니다(국내 증권 앱과 같음). 분할 매수 단계는 청록(강조색)으로만 표시합니다.
- 공포·탐욕지수는 참고 값입니다. 2026-12-06 부터 '적극 매수·매수 고려…' 같은 행동 문구와 행동 색을 붙이지 않습니다(검증한 매수 지표가 아니라
  QQQ·SPY 판정과 엇갈렸음). 매수 판단을 말하는 곳은 QQQ·SPY 판정 하나입니다(화면 '오늘의 판정' 줄·계기판, 메일 제목·계기판).
- 여러 종목을 겹쳐 비교하는 선에는 빨강과 파랑을 쓰지 않습니다.
- 매수 신호는 사용자 본인 규칙을 그대로 적용한 표시이고 매매 권유가 아니라는 문장을 화면과 메일에 둡니다.
- 분할 단계의 행동 이름(2026-11-28, 사용자 요청): 1단계는 1차 매수, 2단계는 추가 매수, 3단계는 적극 매수 구간, 단계 전은 관망입니다.
  표시는 '분할 N단계' 그대로 두고(신호 기록·과거 검증·화면이 함께 쓰는 이름) 문장에서 이 이름을 씁니다. '가장 깊은 단계'처럼
  만든 말은 쓰지 않습니다. '추천'은 위 문장(매매 권유가 아님)과 어긋나 쓰지 않습니다. 순서 1~3위는 '우선 매수 후보'입니다.
- 메일 순서: 오늘의 브리핑(결론 포함) → 시장 국면 → QQQ·SPY 매수 지표(맨 위 계기판 그림) → 그림(매수 단계 지도, 공포·탐욕 1년) → 지금 주목할 점 → 기간별 등락(맨 위에 3개월 수익률 결론 줄과
  순위 그림, 화면 수익률 비교의 기본 화면과 같은 계산) → 관련 지표 → 과거 기반 예상(1개월) → 다가오는 일정 → 종목별 상세.
- 관련 지표(2026-11-23)는 인증키 없이 받는 공개 자료만 씁니다: 메모리 현물가(DRAMeXchange), 국내 증시 자금(금융투자협회), 외국인 매매(네이버 증권), VIX, 코인 공포·탐욕지수(Alternative.me). 외국인 순매수는 빨강, 순매도는 파랑입니다.
- 결론은 오늘 새로 생긴 신호만, 브리핑은 개수와 상태만, 카드 위 해설은 다음 매수 기준선만 말합니다(2026-11-17 정리).
- 시장 국면·과거와 비교·요즘 이슈(2026-11-29): 계산과 문장은 `Update-StockDashboard.ps1` 의 '고도화 1~3단계' 구역 한 곳에서 만들고 화면과 메일이 같이 씁니다.
  - 국면은 52주 고점 대비 하락률(20% 약세장, 10% 조정)과 200일선(고점 10% 안에서 위면 상승장, 아래면 횡보장)입니다. 과거 국면도 같은 규칙(`Get-RegimeKey`)으로
    매기고, 지금 국면과 과거 자료 마지막 날 국면이 다르면 실행 기록에 경고를 남깁니다. 기준값을 바꾸면 README 와 ROADMAP 을 함께 고칩니다.
  - 지표의 기준값(VIX 20·30, 공포·탐욕 45·55, 금리 ±25bp, 달러·원/달러 ±2%)은 미리 정한 하나만 씁니다. 과거 성적이 좋게 나오는 값을 고르지 않습니다.
  - 문장은 지금 값과 지난 기록만 적습니다. '오를 것'처럼 앞날을 단정하지 않고, 과거와 비교 구역 머리에 '과거 흐름이며 앞으로도 같다는 뜻은 아닙니다'를 둡니다.
  - 예외는 '과거 기반 예상'(2026-12-05, 사용자 결정 B)으로, 오를 확률을 적습니다. 대신 평소 비율, 검증 성적(오를 확률은 평소보다 잘 맞지 않았음),
    실제 기록, '앞으로도 같다는 뜻은 아닙니다', '매매를 권하는 것이 아닙니다'를 늘 같이 두고 '오를 것'처럼 단정하지 않습니다.
    방법이나 기준값을 바꾸면 `backtest/direction_check.py` 를 다시 돌려 `backtest-forecast-stats.json` 을 새로 만듭니다. 성적이 좋게 나오는 값을 고르지 않습니다.
  - 나란히 놓는 수익률(과거와 비교의 보통 수익률, 실적 반응 목록)은 10% 이상이 섞여도 소수 첫째 자리로 맞춥니다.
  - 새 FOMC 날짜는 `market-calendar.json` 의 events 에 넣으면 지난 뒤 자동으로 과거 반응에 들어갑니다. `fomcHistory` 는 고치지 않아도 됩니다.
- 개인 값(보유 수량·평단·종목 예산·투자 가능 현금·달러 자산 매수 환율)은 브라우저의 `stock-holdings-v1` 에만 둡니다. 맨 위 '내 계좌' 줄도
  그 값으로만 그리고, 보유가 없으면 숨습니다. 저장소, 메일, 공개 화면의 자료에는 넣지 않습니다(2026-11-28).
