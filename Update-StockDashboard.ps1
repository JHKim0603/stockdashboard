<#
  Update-StockDashboard.ps1
  Fetches live quotes (Yahoo Finance) + recent headlines (Google News RSS) for the tickers below
  and regenerates dashboard.html.
  Run manually by double-clicking run.bat, or right-click > Run with PowerShell.
#>

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
# 제한 시간을 따로 적지 않은 요청의 기본값. 없으면 무기한이라, 응답 없는 서버 하나가 실행 전체를
# 몇 분씩 붙잡는다(work-dashboard 에서 SSE 한 건이 296초). -TimeoutSec 을 직접 적은 호출은 그 값이 우선한다.
$PSDefaultParameterValues['Invoke-RestMethod:TimeoutSec'] = 30
$PSDefaultParameterValues['Invoke-WebRequest:TimeoutSec'] = 30

# Tickers live in watchlist.json, not here — only "Symbol" is required, e.g. { "Symbol": "AAPL" }.
# Everything else (DisplayName, MarketLabel, NewsQuery, NewsLang, FinanceMode/Code) is optional and
# auto-derived from the symbol below; set any of them explicitly in watchlist.json to override.
#   Symbol suffix convention: ".KS" = KOSPI, ".KQ" = KOSDAQ, "^" prefix = index, "XXX-USD"/"XXX-KRW" = 코인
#   (-KRW 는 Yahoo 가 날짜별 환율로 환산한 원화 시세),
#   anything else = NASDAQ
#   (NYSE tickers need an explicit "FinanceCode": "SYMBOL.N" override — the auto-default assumes NASDAQ)
#   ETF 는 "FinanceMode": "none" 과 "MarketLabel", "PageUrl" 을 직접 적는다. 예: QLD(NYSE Arca).
function Resolve-TickerConfig {
    param($raw)

    $symbol = $raw.Symbol
    if (-not $symbol) { throw "watchlist.json 항목에 Symbol이 없습니다: $($raw | ConvertTo-Json -Compress)" }

    $isIndex = if ($null -ne $raw.IsIndex) { [bool]$raw.IsIndex } else { $symbol.StartsWith("^") }
    $isDomestic = $symbol.EndsWith(".KS") -or $symbol.EndsWith(".KQ")
    # 코인은 실적·목표주가가 없다. 판정하지 않으면 해외주식으로 떨어져 네이버에 "BTC-USD.O" 를
    # 묻고, 메일 링크도 존재하지 않는 BTC-USD:NASDAQ 페이지로 간다.
    $isCrypto = if ($null -ne $raw.IsCrypto) { [bool]$raw.IsCrypto } else { $symbol -match '^[A-Z0-9]+-(USD|KRW)$' }

    $marketLabel =
        if ($raw.MarketLabel) { $raw.MarketLabel }
        elseif ($isIndex) { "지수" }
        elseif ($isCrypto) { "코인" }
        elseif ($symbol.EndsWith(".KS")) { "KOSPI" }
        elseif ($symbol.EndsWith(".KQ")) { "KOSDAQ" }
        else { "NASDAQ" }

    $newsLang = if ($raw.NewsLang) { $raw.NewsLang } elseif ($isDomestic) { "ko" } else { "en" }
    # 기사 검색어(2026-12-08). NewsQueryKo 는 국내 기사 검색어(기본 언어가 한국어인 종목은 NewsQuery 그대로, 미국 종목은 한글 이름),
    # NewsQueryEn 은 국내 기사가 없을 때 쓸 영문 검색어(기본 언어가 영어인 종목은 NewsQuery 그대로).
    $newsQueryKo = if ($raw.NewsQueryKo) { $raw.NewsQueryKo } elseif ($newsLang -eq "ko") { if ($raw.NewsQuery) { $raw.NewsQuery } else { $raw.DisplayName } } elseif ([string]$raw.DisplayName -match '[가-힣]') { $raw.DisplayName } else { $null }
    $newsQueryEn = if ($raw.NewsQueryEn) { $raw.NewsQueryEn } elseif ($newsLang -eq "en") { $raw.NewsQuery } else { $null }

    # ETF 는 실적·목표주가가 없어 "FinanceMode": "none" 으로 끈다(지수와 코인처럼 네이버와 Nasdaq 실적 조회를 하지 않는다).
    $financeMode =
        if ($raw.FinanceMode -eq "none") { $null }
        elseif ($raw.FinanceMode) { $raw.FinanceMode }
        elseif ($isIndex -or $isCrypto) { $null }
        elseif ($isDomestic) { "domestic" }
        else { "overseas" }

    $financeCode =
        if ($raw.FinanceCode) { $raw.FinanceCode }
        elseif ($financeMode -eq "domestic") { $symbol -replace '\.KS$|\.KQ$', '' }
        elseif ($financeMode -eq "overseas") { "$symbol.O" }
        else { $null }

    # Optional price alerts, in the ticker's own currency: { "Symbol": "005930.KS", "AlertBelow": 280000 }.
    # This file is public, like the rest of the repo - only put levels here you are fine publishing.
    # 분야. 한눈 요약의 분야별 줄과 카드 구역을 나눈다. watchlist.json 에 "Group" 이 없으면 시장으로 정한다.
    $group =
        if ($raw.Group) { [string]$raw.Group }
        elseif ($isIndex) { "시장 지수" }
        elseif ($isCrypto) { "코인" }
        elseif ($isDomestic) { "국내 주식" }
        else { "미국 주식" }

    # 종목별로 다른 이평선을 보려면 watchlist.json 에 "BuyMA": [60, 120] 처럼 적는다.
    $buyMa = if ($raw.BuyMA) { @($raw.BuyMA | ForEach-Object { [int]$_ }) } else { $null }
    # 분할 매수 단계의 고점 대비 하락 기준(%)을 종목별로 바꾸려면 "DipSteps": [20, 40, 60] 처럼 적는다.
    $dipSteps = if ($raw.DipSteps) { @($raw.DipSteps | ForEach-Object { [double]$_ }) } else { $null }
    # 분할 매수 단계의 이평선(기본 120·200일선, 지수는 없음)을 종목별로 바꾸려면 "DipMA": [] 처럼 적는다. 빈 목록이면 이평선 단계 없음.
    # 빈 목록과 '안 적음'을 구분해야 해서 적었는지를 따로 남긴다.
    $hasDipMa = $null -ne $raw.PSObject.Properties["DipMA"]
    $dipMa = @()
    if ($hasDipMa) { $dipMa = @($raw.DipMA | ForEach-Object { [int]$_ }) }

    $alertBelow = if ($null -ne $raw.AlertBelow) { [double]$raw.AlertBelow } else { $null }
    $alertAbove = if ($null -ne $raw.AlertAbove) { [double]$raw.AlertAbove } else { $null }

    [PSCustomObject]@{
        Symbol      = $symbol
        DisplayName = $raw.DisplayName
        MarketLabel = $marketLabel
        NewsQuery   = $raw.NewsQuery
        NewsLang    = $newsLang
        NewsQueryKo = $newsQueryKo
        NewsQueryEn = $newsQueryEn
        CardAs      = $raw.CardAs
        IsIndex     = $isIndex
        IsCrypto    = $isCrypto
        FinanceMode = $financeMode
        FinanceCode = $financeCode
        AlertBelow  = $alertBelow
        AlertAbove  = $alertAbove
        Group       = $group
        IsDomestic  = $isDomestic
        BuyMA       = $buyMa
        DipSteps    = $dipSteps
        HasDipMA    = $hasDipMa
        DipMA       = $dipMa
        # 메일 가격 링크를 직접 정할 때(NYSE Arca 상장 ETF 처럼 아래 자동 규칙이 맞히지 못하는 경우).
        PageUrl     = $raw.PageUrl
    }
}

$watchlistRaw = Get-Content -Path (Join-Path $root "watchlist.json") -Raw -Encoding UTF8 | ConvertFrom-Json
# 이평선 도달 매수 기준. 사용자가 이평선에 닿았을 때 사는 방식이라, 종목·지수마다 이평선과의 거리를 매일 재서
# 닿으면 '매수 기준 도달', 가까우면 '매수 대기'로 알린다. 기준값은 buy-rules.json 에서 바꾼다.
# maMinDrawdownPct: 이평선에 닿아도 52주 고점보다 이만큼(%) 넘게 내려온 상태일 때만 '매수 기준'으로 표시한다(그 밖은 '참고').
# 2026-10-30 과거 10년 검증(backtest/README.md)에서 고점 근처에서 닿은 경우는 아무 날이나 산 것과 결과가 같았다.
$buyRules = [PSCustomObject]@{ maWindows = @(20, 60, 180); touchPct = 1.0; nearPct = 3.0; fromAboveOnly = $true; maMinDrawdownPct = 20.0
    # 분할 매수 단계(Get-DipSignal). 52주 고점 대비 하락률과 장기 이평선(120·200일선) 도달로 1~3단계를 정한다. 지수는 이평선 단계를
    # 쓰지 않는다(indexMaSteps, 같은 검증에서 지수는 120·200일선 단계를 빼야 신호가 덜 켜지고 결과도 나았다).
    # vixRule(2026-12-05): 미국 지수(QQQ, SPY, 나스닥, S&P 500)는 그날 VIX 종가가 40 이상이면 하락 폭과 관계없이 3단계다.
    # 지수 기준 비교(backtest/INDEX-RULES.md)에서 하락 기준을 바꾼 안은 나아지지 않았고, 이 기준을 더한 안만 3단계 성적이 나아졌다.
    dip = [PSCustomObject]@{ drawdownSteps = @(10.0, 20.0, 30.0); maSteps = @(120, 200); indexMaSteps = @(); vixRule = $null } }
$buyRulesPath = Join-Path $root "buy-rules.json"
if (Test-Path $buyRulesPath) {
    try {
        $br = Get-Content -Path $buyRulesPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($br.maWindows) { $buyRules.maWindows = @($br.maWindows | ForEach-Object { [int]$_ }) }
        if ($null -ne $br.touchPct) { $buyRules.touchPct = [double]$br.touchPct }
        if ($null -ne $br.nearPct) { $buyRules.nearPct = [double]$br.nearPct }
        if ($null -ne $br.fromAboveOnly) { $buyRules.fromAboveOnly = [bool]$br.fromAboveOnly }
        if ($null -ne $br.maMinDrawdownPct) { $buyRules.maMinDrawdownPct = [double]$br.maMinDrawdownPct }
        if ($br.dip) {
            if ($br.dip.drawdownSteps) { $buyRules.dip.drawdownSteps = @($br.dip.drawdownSteps | ForEach-Object { [double]$_ }) }
            if ($br.dip.maSteps) { $buyRules.dip.maSteps = @($br.dip.maSteps | ForEach-Object { [int]$_ }) }
            if ($null -ne $br.dip.PSObject.Properties["indexMaSteps"]) { $buyRules.dip.indexMaSteps = @($br.dip.indexMaSteps | ForEach-Object { [int]$_ }) }
            $vrj = $br.dip.vixRule
            if ($vrj -and $null -ne $vrj.vix -and @($vrj.symbols).Count) {
                $buyRules.dip.vixRule = [PSCustomObject]@{ vix = [double]$vrj.vix; level = [int]$(if ($vrj.level) { [math]::Min(3, [int]$vrj.level) } else { 3 })
                    symbols = @($vrj.symbols | ForEach-Object { [string]$_ }) }
            }
        }
    } catch { Write-Warning "buy-rules.json 을 읽지 못해 기본값(20·60·180일선, 1%, 3%)을 씁니다: $($_.Exception.Message)" }
}

$tickers = @($watchlistRaw | ForEach-Object { Resolve-TickerConfig $_ })

$currencySymbols = @{ KRW = "₩"; USD = "$"; }
$newsLocales = @{
    ko = @{ hl = "ko";    gl = "KR"; ceid = "KR:ko" }
    en = @{ hl = "en-US"; gl = "US"; ceid = "US:en" }
}
$headers = @{ "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36" }

# 영문 기사 제목 기계 번역은 2026-12-08 에 뺐다. 사용자 결정: 종목 기사는 국내 기사만 싣고, 국내 기사가 없는 종목만
# 영문 기사를 원문 제목으로 싣는다. 번역 제목이 'SanDisk가 증기를 잃었습니다', '…OpenAI 드래그를 실행함에 따라'처럼 뜻이 통하지 않았다.

# 호재/악재 판별 키워드. 기사 제목만 보고 판단하는 단순 규칙 기반 분류라 100% 정확하지 않음 —
# 대시보드/이메일에도 "참고용" 이라고 표기하고, 애매하면 굳이 한쪽으로 몰지 않고 중립으로 둔다.
# 영문 기사는 이미 한국어로 번역된 제목을 넘겨받으므로 한글 키워드만으로 대부분 커버되지만,
# 번역이 실패했을 때를 대비해 영문 키워드도 같이 둔다.
$sentimentKeywords = @{
    good = @(
        "급등", "상승", "강세", "훈풍", "호조", "호실적", "최고가", "신고가", "사상 최대", "사상 최고",
        "수주", "계약 체결", "공급 계약", "흑자", "개선", "성장", "확대", "돌파", "반등", "회복",
        "기대감", "목표가 상향", "상향 조정", "매수", "투자 확대", "수혜", "선정", "인수",
        "surge", "soar", "jump", "rally", "beat", "record high", "upgrade", "outperform", "gain"
    )
    bad = @(
        "급락", "하락", "약세", "폭락", "부진", "적자", "감소", "축소", "우려", "리스크", "악재",
        "하향 조정", "목표가 하향", "매도", "손실", "리콜", "결함", "제재", "과징금", "소송", "고발",
        "파업", "중단", "지연", "철수", "구조조정", "위기", "경고", "논란", "조사", "압수수색",
        "plunge", "slump", "tumble", "drop", "fall", "miss", "downgrade", "underperform", "loss", "probe"
    )
}

# 영문 키워드는 단어 단위로만 센다. 부분일치로 두면 again·against 가 gain(호재)으로,
# mission·commission 이 miss(악재)로, heartbeat 가 beat 로 잡힌다 — 번역이 붙어도 원문 제목을
# 같이 판별하므로 영문 기사 전부가 이 오탐을 탄다. 활용형(gains, dropped, losses, fallen)은
# 원래 부분일치가 잡던 것이라 접미사로 살려 둔다. 한글은 조사가 붙으므로 부분일치 그대로다.
function Test-SentimentKeyword {
    param($title, $keyword)
    if ($keyword -match '^[\x00-\x7F]+$') {
        return $title -match ('\b' + [regex]::Escape($keyword) + '(?:s|es|d|ed|en|ing|ped|ping)?\b')
    }
    $title -like "*$keyword*"
}

function Get-NewsSentiment {
    # 제목에 등장한 호재/악재 키워드 수를 세어 더 많은 쪽으로 분류. 동점이거나 하나도 없으면 중립.
    param($title)
    if (-not $title) { return "neutral" }
    $goodHits = @($sentimentKeywords.good | Where-Object { Test-SentimentKeyword $title $_ }).Count
    $badHits  = @($sentimentKeywords.bad  | Where-Object { Test-SentimentKeyword $title $_ }).Count
    if ($goodHits -gt $badHits) { return "good" }
    if ($badHits -gt $goodHits) { return "bad" }
    return "neutral"
}

# --- 동시 선조회 ------------------------------------------------------------------------
# 종목마다 차트·뉴스를 하나씩 받고 400ms 씩 쉬던 것을, 주소를 미리 알 수 있는 것(차트, 뉴스)은
# 몇 건씩 동시에 받아 두는 것으로 바꿨다. 아래 함수들은 받아 둔 것이 있으면 그것을 쓰고, 동시
# 조회에서 실패한 주소(429/503 포함)는 받아 두지 않으므로 원래의 순차 경로가 재시도와 함께
# 처리한다 - 이 층이 망가져도 느려질 뿐 결과가 비지는 않는다. work-dashboard 와 같은 구현이다.
Add-Type -AssemblyName System.Net.Http
$script:prefetched = @{}



function Get-NewsUri {
    # $withinDays 는 두 호출부(Invoke-Prefetch 용 URI 목록, Get-NewsHeadlines)가 같은 기본값을
    # 써야 한다 - URI 가 곧 선수집 캐시의 키라, 한쪽만 바꾸면 캐시가 매번 빗나가 전부 다시 받는다.
    param($query, $lang, $withinDays = 21)
    $loc = $newsLocales[$lang]
    $scoped = if ($withinDays -gt 0) { "$query when:${withinDays}d" } else { $query }
    "https://news.google.com/rss/search?q=" + [uri]::EscapeDataString($scoped) + "&hl=$($loc.hl)&gl=$($loc.gl)&ceid=$($loc.ceid)"
}

function Get-ChartUri {
    # 2y, not 1y: the chart's longest view is one year, but a 180-day average needs 180 sessions
    # before its first point. With exactly a year fetched, the 1년 chart drew the 180일선 over
    # only its last three months. The page slices the display back to a year.
    param($symbol)
    "https://query1.finance.yahoo.com/v8/finance/chart/$($symbol)?interval=1d&range=2y"
}

# 도박 스팸 기사 거르기. work-dashboard 의 newsBlocklist 와 같은 방식(단어와 출처 두 가지)이다. 2026-10-29 에 QLD 를
# 'QLD 레버리지 ETF' 로 찾자 'Calgary Roughnecks' 라는 출처의 카지노 광고 글이 최근 이슈에 섞였다.
# work-dashboard 목록에서 '베팅', '배팅', '도박'은 뺐다. 주식 기사에서는 '3배 레버리지 베팅', '거세질 역외 베팅'처럼
# 정상 기사에 흔히 나온다. 목록은 정규식이다(대소문자 무시). 다른 낱말 안에 우연히 들어가는 단어는 앞뒤 글자를 보고 맞춘다:
# '포커'는 '[마켓포커스]'와 '포커스온경제', '토토'는 '포토토크', '야동'은 '분야동향', '머니상'은 '머니상승'에 걸린다.
# 단어를 아예 빼면 안 된다. 2026-10-29 실제 스팸 제목은 '토토 hydra 보너스 기능', '토트넘 뉴캐슬 토토 진행 구조'처럼
# '토토' 하나만 들어 있었다.
$spamKeywords = @("카지노", "casino", "바카라", "baccarat", "슬롯머신", "(?<!포)토토", "벳365", "bet365", "먹튀", "홀덤",
    "포커(?!스)", "사설놀이터", "머니상(?!승)", "성인용품", "(?<!분)야동", "비아그라")
# toss.im 은 토스 쇼핑 상품 글('샌디스크 울트라 마이크로SD … 1개')이 한국어 검색에 섞여 왔다(2026-12-08).
$spamSources = @("Calgary Roughnecks", "icaremn\.com", "Spazio Aperto Salento", "Platea Magazine", "plateamagazine", "casinotoki", "^toss\.im$")
$script:spamBlocked = 0
# Test-SpamHeadline 은 work-dashboard·stockdashboard 가 함께 쓰는 news-filter.ps1 에 있다(위 목록을 그대로 쓴다).
. (Join-Path $PSScriptRoot "news-filter.ps1")
# 두 저장소가 함께 쓰는 함수(선조회, 제목 단어 찾기, 메일 구역 제목, 조사 '로/으로')는 dashboard-common.ps1 에 있다(2026-12-04).
. (Join-Path $PSScriptRoot "dashboard-common.ps1")
# 영문 투자 기사 중 낚시성 제목(예측·'지금 사야 하나'·유명인 말·몇 가지 이유 목록)과 그런 글이 대부분인 곳은 뺀다.
# 번역하면 '예측: 2027년까지 Nvidia와 Palantir의 주가가 될 것입니다(힌트: 단 1개만 매수)'처럼 읽혔다(2026-11-06 점검).
function Test-ClickbaitTitle {
    param([string]$title, [string]$source)
    if ($source -match '(?i)motley fool|24/7 wall|investorplace|insidermonkey|insider monkey|zacks investment research') { return $true }
    $pats = @('(?i)^\s*(prediction|forecast)s?\s*:', '(?i)\bshould you (buy|sell)\b', '(?i)\bis it (time|too late) to (buy|sell)\b',
              '(?i)\bbuy (now|before|and hold)\b', '(?i)\bbefore it''s too late\b', '(?i)\bmillionaire', '(?i)\bjim cramer\b',
              '(?i)\b\d+\s+(reasons|stocks|things)\b', '(?i)\bno-brainer\b', '(?i)\bhand over fist\b', '(?i)\bforever\b',
              '(?i)\bgenerational\b', '(?i)\bsmartest\b', '(?i)\bhint:',
              # 기사가 아니라 시세 안내 페이지('NVIDIA Corporation (NVDA.TO) Stock Price, News, Quote & History', 'Microsoft Corp (MSFT.O) | Stock Price & Latest News')
              '(?i)stock price.*(news|quote)', '(?i)quote.*history',
              # 시세 그림 페이지('ProShares Ultra QQQ (shares out (^QLD-SO) Seasonal Returns Chart', 2026-12-08)
              '(?i)returns chart', '\(\^[A-Z]',
              # 옵션 거래 자동 알림('Options Whale Alert: $196K Bullish Long Call Opened on $QLD')
              '(?i)whale alert', '(?i)unusual options')
    foreach ($pt in $pats) { if ($title -match $pt) { return $true } }
    $false
}

# 요즘 이슈(고도화 3단계, 2026-11-29): 종목마다 받은 최근 7일 기사 제목을 모두 모은다(화면에는 종목마다 4건만 남김).
$script:newsPool = New-Object System.Collections.ArrayList
# 구글 뉴스가 연달아 막히면 남은 검색을 건너뛴다(2026-12-23, work-dashboard 와 같은 방식). 12/18 아침 07:30 실행에서 모든 검색이 503 이라
# 검색마다 세 번씩 기다리느라 뉴스에만 23분이 걸려 08:00 메일 준비가 07:56 에야 끝났다. 간밤 미국 증시 마감 기사 검색은 따로 묻는다(아래).
$script:newsConsecThrottle = 0
$script:newsBreaker = $false
function Get-NewsHeadlines {
    # Google News RSS 는 관련도순이고 기간을 묻지 않으면 기간을 따지지 않는다. 그래서 앞에서
    # N건을 자르면 "역대 가장 잘 맞는 기사"가 나온다 - work-dashboard 에서 322일, 1,569일 전
    # 기사가 "최근 이슈"로 올라온 원인이 이것이었다. 이 저장소는 인기 종목뿐이라 아직 드러나지
    # 않았을 뿐 같은 구조였다. 기간을 걸어 묻고, 받은 뒤 날짜로 거르고 최신순으로 자른다.
    param($query, $lang, $max = 4, $withinDays = 21, $sym = "", $pool = $true)

    $uri = Get-NewsUri -query $query -lang $lang -withinDays $withinDays
    # Google sheds load on the runner's shared IP with 503/429 in bursts. work-dashboard lost
    # every query to it twice on 2026-09-10 and got a retry; this copy of the fetch never did, so
    # one bounce emptied a ticker's news for the day. Retry only throttling - other errors will
    # not improve by asking again.
    $content = Get-Prefetched $uri
    # 연달아 세 검색이 막혔으면 남은 검색은 기다리지 않고 건너뛴다(미리 받아 둔 것은 그대로 쓴다).
    if (-not $content -and $script:newsBreaker) { return @() }
    for ($try = 1; $try -le 3 -and -not $content; $try++) {
        try {
            $content = (Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing -TimeoutSec 25).Content
        } catch {
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if (($status -ne 503 -and $status -ne 429) -or $try -eq 3) {
                if ($status -eq 503 -or $status -eq 429) {
                    $script:newsConsecThrottle++
                    if ($script:newsConsecThrottle -ge 3 -and -not $script:newsBreaker) {
                        $script:newsBreaker = $true
                        Write-Warning "구글 뉴스가 연달아 응답하지 않아(HTTP $status) 남은 종목 뉴스 검색을 건너뜁니다."
                    }
                }
                Write-Warning "News fetch failed for '$query' (HTTP $status): $($_.Exception.Message)"
                return @()
            }
            Start-Sleep -Seconds ($try * 4)
        }
    }
    if ($content) { $script:newsConsecThrottle = 0 }
    try {
        [xml]$rss = $content
        $items = @($rss.rss.channel.item)
        $cutoff = (Get-Date).ToUniversalTime().AddDays(-$withinDays)

        # 제목 끝에 붙은 언론사 이름을 먼저 떼어 출처로 옮긴다.
        $parsed = @(foreach ($it in $items) {
            $title = $it.title
            $source = $null
            # Google News sometimes appends the outlet name twice (native + romanized), e.g. "... - 조선비즈 - Chosunbiz"
            for ($k = 0; $k -lt 2; $k++) {
                if ($title -match '^(.*) - ([^-]{1,40})$') {
                    $title = $matches[1].Trim(); $source = $matches[2].Trim()
                } else { break }
            }
            # RFC-822 with English day/month names; parsed under the machine's culture it can fail
            # on a Korean Windows, and a throw here loses the whole feed rather than one item.
            # Same fix work-dashboard carries. Skip the one item instead.
            $pubDate = $null
            try {
                $pubDate = [System.DateTimeOffset]::Parse($it.pubDate, [System.Globalization.CultureInfo]::InvariantCulture)
            } catch {
                Write-Warning "  (pubDate 파싱 실패, 기사 생략: '$($it.pubDate)')"
                continue
            }
            # 날짜를 확인할 수 없거나 기간 밖이면 버린다 - 이 목록의 존재 이유가 최신성이다.
            if ($pubDate.UtcDateTime -lt $cutoff) { continue }
            # 자르기 전에 거른다. 자른 뒤에 거르면 스팸이 빠진 만큼 기사 수가 줄어든다.
            if (Test-SpamHeadline -title $title -source $source) { continue }
            # 한국어 검색에도 영어 제목 기사가 섞여 온다(샌디스크 카드의 TIKR.com). 제목에 한글이 없으면 영문 기사로 본다(2026-12-08).
            if (($lang -eq "en" -or $title -notmatch '[가-힣]') -and (Test-ClickbaitTitle -title $title -source $source)) { continue }
            [PSCustomObject]@{
                title   = $title
                source  = $source
                pubDate = $pubDate
                link    = $it.link
            }
        })
        # 같은 기사를 여러 매체가 그대로 실으면(스페이스X 카드에 TradingView·Benzinga 의 같은 제목) 한 카드에 같은 제목이 두 줄 나온다.
        # 최신순으로 세운 뒤 제목이 같으면 가장 최근 것 하나만 둔다. 자르기 전에 걸러야 기사 수가 줄지 않는다(2026-11-28, work-dashboard 는 이미 거름).
        $seenTitle = @{}
        $sortedAll = @($parsed | Sort-Object { $_.pubDate.UtcDateTime } -Descending | Where-Object {
            $tk = ($_.title -replace '\s+', ' ').Trim().ToLowerInvariant()
            if ($seenTitle.ContainsKey($tk)) { $false } else { $seenTitle[$tk] = 1; $true }
        })
        $poolCut = (Get-Date).ToUniversalTime().AddDays(-7)
        foreach ($p in $sortedAll) {
            if ($pool -and $p.pubDate.UtcDateTime -ge $poolCut) { [void]$script:newsPool.Add([PSCustomObject]@{ sym = $sym; title = [string]$p.title; date = $p.pubDate.ToString("yyyy-MM-dd"); lang = $lang }) }
        }
        $parsed = @($sortedAll | Select-Object -First $max)
        if ($parsed.Count -eq 0) { Write-Host "    (최근 ${withinDays}일 내 '$query' 기사 없음)" }

        @(foreach ($p in $parsed) {
            [PSCustomObject]@{
                title         = $p.title
                en            = ($lang -eq "en" -or [string]$p.title -notmatch '[가-힣]')
                source        = $p.source
                date          = $p.pubDate.ToString("yyyy-MM-dd")
                link          = $p.link
                # 영문 기사는 호재·악재를 표시하지 않는다(단어로 가르면 'downgrade'가 든 호평 기사가 악재로 갈렸다).
                sentiment     = $(if ($lang -eq "en" -or [string]$p.title -notmatch '[가-힣]') { "neutral" } else { Get-NewsSentiment $p.title })
            }
        })
    } catch {
        Write-Warning "News fetch failed for '$query': $($_.Exception.Message)"
        @()
    }
}

function Get-FinanceSnapshot {
    param($mode, $code)

    if (-not $mode -or -not $code) { return $null }

    try {
        # Quarterly, not annual: annual periods are ~1 year apart and stale for most of the
        # year; quarterly gives 5-6 recent reporting periods, which is what's actually useful here.
        if ($mode -eq "domestic") {
            $uri = "https://m.stock.naver.com/api/stock/$code/finance/quarter"
            $resp = Invoke-RestMethod -Uri $uri -Headers $headers
            $fi = $resp.financeInfo
            if (-not $fi -or -not $fi.trTitleList -or $fi.trTitleList.Count -eq 0) { return $null }
            $periods = $fi.trTitleList
            $rows = $fi.rowList
            $summaryParts = @($resp.corporationSummary.comment1, $resp.corporationSummary.comment2) | Where-Object { $_ }
            $summary = if ($summaryParts) { $summaryParts -join " " } else { $null }
            $unit = "억원"
        } else {
            $uri = "https://api.stock.naver.com/stock/$code/finance/quarter"
            $resp = Invoke-RestMethod -Uri $uri -Headers $headers
            if (-not $resp.trTitleList -or $resp.trTitleList.Count -eq 0) { return $null }
            $periods = $resp.trTitleList
            $rows = $resp.rowList
            $summary = $null
            $unit = $resp.unit
        }

        $wantedTitles = @("매출액", "영업이익", "EBIT", "당기순이익", "EPS")
        $orderedPeriods = @($periods | Sort-Object key)
        $today = Get-Date

        $rowsOut = foreach ($rowTitle in $wantedTitles) {
            $row = $rows | Where-Object { $_.title -eq $rowTitle } | Select-Object -First 1
            if (-not $row) { continue }
            [PSCustomObject]@{
                title  = if ($rowTitle -eq "EBIT") { "영업이익(EBIT)" } else { $rowTitle }
                values = @(foreach ($p in $orderedPeriods) {
                    $col = $row.columns.($p.key)
                    if ($col -and $col.value) { $col.value } else { "-" }
                })
            }
        }
        if (-not $rowsOut) { return $null }

        $periodsOut = foreach ($p in $orderedPeriods) {
            $isEstimate = $false
            if ($mode -eq "domestic") {
                # Domestic quarters flag consensus (not-yet-reported) periods explicitly and reliably.
                $isEstimate = ($p.isConsensus -eq "Y")
            } else {
                # Overseas quarters don't set isConsensus reliably; a period whose end date hasn't
                # happened yet is necessarily a forecast, so fall back to a date comparison.
                [DateTime]$parsedEnd = Get-Date
                if ([DateTime]::TryParse($p.key, [ref]$parsedEnd)) { $isEstimate = $parsedEnd -gt $today }
            }
            [PSCustomObject]@{ label = $p.title; isEstimate = $isEstimate }
        }

        $nextEstimateLabel = ($periodsOut | Where-Object { $_.isEstimate } | Select-Object -Last 1).label

        # Valuation band (PER/PBR trend + min/avg/max over the same quarters already fetched
        # above — no extra request). Naver's overseas quarterly data only has PBR, not PER.
        $valuation = foreach ($metric in @("PER", "PBR")) {
            $row = $rows | Where-Object { $_.title -eq $metric } | Select-Object -First 1
            if (-not $row) { continue }
            $points = for ($i = 0; $i -lt $orderedPeriods.Count; $i++) {
                $p = $orderedPeriods[$i]
                $col = $row.columns.($p.key)
                $val = if ($col -and $col.value -and $col.value -ne "-") { [double]($col.value -replace ',', '') } else { $null }
                [PSCustomObject]@{ label = $p.title; isEstimate = $periodsOut[$i].isEstimate; value = $val }
            }
            $actualValues = @($points | Where-Object { -not $_.isEstimate -and $null -ne $_.value } | ForEach-Object { $_.value })
            if ($actualValues.Count -lt 2) { continue }  # not enough history for a meaningful band
            [PSCustomObject]@{
                metric = $metric
                points = @($points)
                min    = ($actualValues | Measure-Object -Minimum).Minimum
                max    = ($actualValues | Measure-Object -Maximum).Maximum
                avg    = [math]::Round((($actualValues | Measure-Object -Average).Average), 2)
            }
        }

        $valuation = @($valuation)
        if ($mode -eq "overseas" -and -not ($valuation | Where-Object { $_.metric -eq "PER" })) {
            $annualPer = Get-AnnualPerFallback -code $code
            if ($annualPer) { $valuation = @($annualPer) + $valuation }
        }

        [PSCustomObject]@{
            unit              = $unit
            periods           = @($periodsOut)
            rows              = @($rowsOut)
            summary           = $summary
            nextEstimateLabel = $nextEstimateLabel
            valuation         = $valuation
        }
    } catch {
        Write-Warning "Finance fetch failed for '$code' ($mode): $($_.Exception.Message)"
        $null
    }
}

function Get-AnnualPerFallback {
    # Naver's overseas *quarterly* finance data never includes a PER row (only PBR) — but PER is
    # sometimes present in the *annual* data for the same ticker (e.g. Micron), just with fewer,
    # sparser points (some fiscal years are missing entirely when earnings were negative/undefined
    # that year, which is also why some tickers like SanDisk have no usable PER anywhere at all).
    param($code)

    try {
        $uri = "https://api.stock.naver.com/stock/$code/finance/annual"
        $resp = Invoke-RestMethod -Uri $uri -Headers $headers
        if (-not $resp.trTitleList -or $resp.trTitleList.Count -eq 0) { return $null }
        $row = $resp.rowList | Where-Object { $_.title -eq "PER" } | Select-Object -First 1
        if (-not $row) { return $null }

        $orderedPeriods = @($resp.trTitleList | Sort-Object key)
        $today = Get-Date
        $points = foreach ($p in $orderedPeriods) {
            $col = $row.columns.($p.key)
            $val = if ($col -and $col.value -and $col.value -ne "-") { [double]($col.value -replace ',', '') } else { $null }
            [DateTime]$parsedEnd = Get-Date
            $isEstimate = if ([DateTime]::TryParse($p.key, [ref]$parsedEnd)) { $parsedEnd -gt $today } else { $false }
            [PSCustomObject]@{ label = $p.title; isEstimate = $isEstimate; value = $val }
        }
        $actualValues = @($points | Where-Object { -not $_.isEstimate -and $null -ne $_.value } | ForEach-Object { $_.value })
        if ($actualValues.Count -lt 2) { return $null }

        [PSCustomObject]@{
            metric   = "PER"
            points   = @($points)
            min      = ($actualValues | Measure-Object -Minimum).Minimum
            max      = ($actualValues | Measure-Object -Maximum).Maximum
            avg      = [math]::Round((($actualValues | Measure-Object -Average).Average), 2)
            isAnnual = $true
        }
    } catch {
        Write-Warning "Annual PER fallback failed for '$code': $($_.Exception.Message)"
        $null
    }
}

function Get-ConsensusSnapshot {
    param($mode, $code)

    if (-not $mode -or -not $code) { return $null }

    try {
        $uri = if ($mode -eq "domestic") { "https://m.stock.naver.com/api/stock/$code/integration" } else { "https://api.stock.naver.com/stock/$code/integration" }
        $resp = Invoke-RestMethod -Uri $uri -Headers $headers
        $ci = $resp.consensusInfo
        if (-not $ci -or -not $ci.priceTargetMean) { return $null }

        # No free source publishes each brokerage's individual target price (that's paywalled
        # FnGuide/WiseFn data) — the best available breakdown is the underlying report list
        # (broker name + title + date) behind the consensus average. Domestic-only: Korean
        # brokerages don't publish research on foreign-listed names like MU/SNDK.
        $reports = $null
        if ($mode -eq "domestic") {
            try {
                $researchUri = "https://m.stock.naver.com/api/research/stock/$code"
                $researchResp = Invoke-RestMethod -Uri $researchUri -Headers $headers
                $reports = @($researchResp | Select-Object -First 6 | ForEach-Object {
                    [PSCustomObject]@{
                        broker = $_.brokerName
                        title  = $_.title
                        date   = $_.writeDate
                        link   = "https://finance.naver.com/research/company_read.naver?nid=$($_.researchId)"
                    }
                })
            } catch {
                Write-Warning "Research list fetch failed for '$code': $($_.Exception.Message)"
            }
        }

        # 외국인/기관/개인 순매수 동향 — a KRX-only concept (no equivalent field in the overseas
        # integration response), and it's already sitting in the same response as consensusInfo,
        # so this is free once we're already calling this endpoint for the target price.
        $flowTrend = $null
        if ($mode -eq "domestic" -and $resp.dealTrendInfos) {
            $flowTrend = @($resp.dealTrendInfos | ForEach-Object {
                [PSCustomObject]@{
                    date        = $_.bizdate -replace '^(\d{4})(\d{2})(\d{2})$', '$1-$2-$3'
                    foreigner   = [long]($_.foreignerPureBuyQuant -replace '[+,]', '')
                    institution = [long]($_.organPureBuyQuant -replace '[+,]', '')
                    individual  = [long]($_.individualPureBuyQuant -replace '[+,]', '')
                }
            } | Sort-Object date)
            $latestHoldRatio = $resp.dealTrendInfos[0].foreignerHoldRatio
        }

        [PSCustomObject]@{
            targetPrice      = [double]($ci.priceTargetMean -replace ',', '')
            targetHigh       = if ($ci.priceTargetHigh) { [double]($ci.priceTargetHigh -replace ',', '') } else { $null }
            targetLow        = if ($ci.priceTargetLow)  { [double]($ci.priceTargetLow  -replace ',', '') } else { $null }
            recommScore      = if ($ci.recommMean) { [double]$ci.recommMean } else { $null }
            asOf             = $ci.createDate
            reports          = $reports
            flowTrend        = $flowTrend
            foreignHoldRatio = $latestHoldRatio
        }
    } catch {
        Write-Warning "Consensus fetch failed for '$code' ($mode): $($_.Exception.Message)"
        $null
    }
}

# 미국 종목의 다음 실적 발표일과 지난 발표일(2026-12-24 Nasdaq 에서 Yahoo 로 바꿈).
# 전에는 Nasdaq 공개 엔드포인트(Zacks 자료)를 썼는데, 12/17 부터 연결만 되고 답을 주지 않아(GitHub 실행과 이 PC 모두)
# 실행마다 종목 7개 x 두 번 x 15초를 기다렸고 발표일이 12/17 값에 멈췄다(마이크론 12/17 발표가 기록에서 빠짐).
# Yahoo 의 quoteSummary 는 세션 쿠키와 crumb 가 있어야 답한다(없으면 401). fc.yahoo.com 에서 쿠키를 받고(404 가 정상)
# /v1/test/getcrumb 로 crumb 를 받아 한 번만 쓴다. calendarEvents 에 다음 발표일(추정 여부 isEarningsDateEstimate),
# earnings.earningsChart.quarterly 에 지난 4번의 발표일(reportedDate)이 있다. 회사가 날짜를 발표한(확정) 경우만
# 시각이 의미 있어(JPM 08:30, 페덱스 16:00 동부시간으로 확인) 그때만 '장 시작 전'·'장 마감 후'를 붙인다.
#
# Korean listings have no free equivalent: 잠정실적 dates are not published ahead of the filing,
# so those cards keep showing the next quarter only.
$script:yhSession = $null; $script:yhCrumb = $null; $script:yhDown = $false
$script:yhNy = $null
foreach ($tzId in @("America/New_York", "Eastern Standard Time")) { try { $script:yhNy = [TimeZoneInfo]::FindSystemTimeZoneById($tzId); break } catch {} }
function Get-YahooCrumb {
    if ($script:yhCrumb) { return $script:yhCrumb }
    if ($script:yhDown) { throw "이번 실행은 Yahoo 인증 값(crumb)을 받지 못했습니다" }
    try {
        $script:yhSession = New-Object Microsoft.PowerShell.Commands.WebRequestSession
        # 쿠키만 받는다. 이 주소는 404 를 돌려주는 것이 정상이라 오류는 넘긴다.
        try { $null = Invoke-WebRequest -Uri "https://fc.yahoo.com" -WebSession $script:yhSession -Headers $headers -UseBasicParsing -TimeoutSec 15 } catch { }
        $c = [string](Invoke-WebRequest -Uri "https://query2.finance.yahoo.com/v1/test/getcrumb" -WebSession $script:yhSession -Headers $headers -UseBasicParsing -TimeoutSec 15).Content
        if (-not $c -or $c.Length -gt 40 -or $c -match '[\s<{]') { throw "crumb 응답이 이상합니다" }
        $script:yhCrumb = $c.Trim()
    } catch { $script:yhDown = $true; throw }
    $script:yhCrumb
}
function Get-EarningsYahoo {
    # 실패하면 던진다 - 아래 캐시가 '발표일 없음'과 '조회 실패'를 구분해야 해서다. next 는 없을 수 있다($null).
    param($symbol)
    $crumb = Get-YahooCrumb
    $resp = Invoke-RestMethod -Uri "https://query2.finance.yahoo.com/v10/finance/quoteSummary/$([uri]::EscapeDataString($symbol))?modules=calendarEvents,earnings&crumb=$([uri]::EscapeDataString($crumb))" -WebSession $script:yhSession -Headers $headers -TimeoutSec 15
    $res = @($resp.quoteSummary.result)[0]
    if (-not $res) { throw "quoteSummary 결과가 비어 있습니다" }
    $ce = $res.calendarEvents.earnings
    $next = $null
    $ed = @($ce.earningsDate)[0]
    if ($ed -and $ed.raw) {
        $et = [DateTimeOffset]::FromUnixTimeSeconds([long]$ed.raw)
        if ($script:yhNy) { $et = [TimeZoneInfo]::ConvertTime($et, $script:yhNy) }
        $confirmed = -not [bool]$ce.isEarningsDateEstimate
        $timing = $null
        if ($confirmed -and $script:yhNy) {
            if ($et.TimeOfDay -lt [TimeSpan]::FromMinutes(570)) { $timing = "장 시작 전" } elseif ($et.TimeOfDay -ge [TimeSpan]::FromHours(16)) { $timing = "장 마감 후" }
        }
        $nd = $et.ToString("yyyy-MM-dd")
        # 지난 날짜가 남아 있으면(발표 직후 Yahoo 가 아직 다음 날짜로 바꾸지 않음) 다음 발표일로 쓰지 않는다.
        if ($nd -ge ($(if ($script:yhNy) { [TimeZoneInfo]::ConvertTime([DateTimeOffset]::UtcNow, $script:yhNy) } else { [DateTimeOffset]::UtcNow })).ToString("yyyy-MM-dd")) {
            $next = [PSCustomObject]@{ date = $nd; confirmed = $confirmed; timing = $timing }
        }
    }
    $past = @(foreach ($q in @($res.earnings.earningsChart.quarterly)) {
        $f = [string]$q.reportedDate.fmt
        if ($f -match '^\d{4}-\d{2}-\d{2}$') { $f }
    })
    [PSCustomObject]@{ next = $next; past = $past }
}

# 실적 발표일은 하루 한 번만 묻는다. 종목당 1~3초인 발표일 조회(그때는 Nasdaq)가 실행 시간의 4분의 1 이었는데,
# 발표일은 며칠에 한 번 바뀔 뿐이고 실행은 아침마다 네 번이다. 그날(KST) 첫 실행이 받아
# earnings-cache.json 에 두고(워크플로가 커밋) 나머지 실행은 그것을 쓴다. 조회가 실패한 날에는
# 아직 지나지 않은 예전 발표일을 그대로 보여 준다 - 빈칸보다 하루 묵은 날짜가 낫다.
$earningsCachePath = Join-Path $root "earnings-cache.json"
$todayKstStr = (Get-Date).ToUniversalTime().AddHours(9).ToString("yyyy-MM-dd")
$script:earningsCache = @{}
if (Test-Path $earningsCachePath) {
    try {
        $rawEc = Get-Content -Path $earningsCachePath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $rawEc.PSObject.Properties) { $script:earningsCache[$p.Name] = $p.Value }
    } catch {
        Write-Warning "earnings-cache.json 을 읽지 못해 발표일을 새로 받습니다: $($_.Exception.Message)"
    }
}
$script:earningsCacheOriginal = if (Test-Path $earningsCachePath) { [System.IO.File]::ReadAllText($earningsCachePath) } else { "" }

function Get-EarningsDateCached {
    # 다음 발표일과 함께 지난 발표일(past, 최근 12번까지)을 쌓는다. '실적 발표 전후 이틀' 반응(과거와 비교, 일정의 볼 점)에 쓴다(2026-11-29).
    # 받지 못한 날은 저장값을 그대로 두고, 아직 지나지 않은 예전 다음 발표일을 보여 준다.
    param($symbol)
    $hit = $script:earningsCache[$symbol]
    if ($hit -and $hit.fetched -eq $todayKstStr -and $hit.PSObject.Properties['past']) { return $hit.data }
    $past = @(if ($hit -and $hit.PSObject.Properties['past']) { @($hit.past) })
    try {
        $y = Get-EarningsYahoo -symbol $symbol
        $past = @(@($past) + @($y.past) | Where-Object { $_ } | Sort-Object -Unique | Select-Object -Last 12)
        $script:earningsCache[$symbol] = [PSCustomObject]@{ fetched = $todayKstStr; data = $y.next; past = $past }
        return $y.next
    } catch {
        # Yahoo 인증부터 막힌 실행은 종목마다 같은 경고를 남기지 않는다.
        if (-not $script:yhWarned) { Write-Warning "실적 발표일 '$symbol' 을 받지 못했습니다(저장값을 씀): $($_.Exception.Message)" }
        if ($script:yhDown) { $script:yhWarned = $true }
        if ($hit -and $hit.data -and [string]$hit.data.date -ge $todayKstStr) { return $hit.data }
        return $null
    }
}

function Save-EarningsCache {
    # 관심종목에서 빠진 종목은 버리고, 내용이 같으면 쓰지 않는다(같은 날 뒤 실행이 커밋을 만들지 않게).
    param($symbols)
    $ordered = [ordered]@{}
    foreach ($s in ($symbols | Sort-Object -Unique)) {
        if ($script:earningsCache.ContainsKey($s)) { $ordered[$s] = $script:earningsCache[$s] }
    }
    $json = ConvertTo-Json -InputObject $ordered -Depth 4
    if ($json -ne $script:earningsCacheOriginal) {
        [System.IO.File]::WriteAllText($earningsCachePath, $json, (New-Object System.Text.UTF8Encoding $false))
    }
}

function Get-MarketOf {
    param([string]$sym, [string]$kind)
    if ($sym -match '\.K[SQ]$|^\^K[SQ]11$') { "kr" } elseif ($kind -eq "crypto" -or $sym -match '-(KRW|USD)$|=X$') { "" } else { "us" }
}

# 앞 거래일 봉이 빠진 날 채우기(2026-12-24). 그날 07:30 실행에서 Yahoo 일봉에 12/22(화)가 모든 미국 종목에서 빠져 있어
# 12/23 을 12/21 과 비교했다. 메일의 간밤 미국 증시에 나스닥 '보합'(실제 +1.1%), 엔비디아 −0.5%(실제 +4.4%)가 나갔다.
# 아래 Get-MissedDay 는 다른 종목에 그날 봉이 있을 때만 빠진 날을 찾아서, 모든 종목이 함께 빠지면 알아채지 못한다.
# 그래서 종목마다 마지막 봉의 앞 거래일(주말과 market-calendar.json 의 휴장일을 뺀 날)이 있는지 직접 본다.
# 없으면 range=1d 응답의 chartPreviousClose(앞 거래일 종가, 일봉 배열과 따로 온다)로 그날 봉을 채운다.
# 그 값이 남은 앞 봉 종가와 같으면 달력에 없는 휴장으로 보고 그대로 둔다. 받지 못하면 그 종목의 빠진 날($script:gapUnfilled)로 남겨
# 하루 등락 대신 '이틀 치'로 적거나(카드, 시장 띠) 그날 등락을 쓰지 않는다(간밤 미국 증시).
$script:mktClosed = @{ us = @{}; kr = @{} }
try {
    $calG = Get-Content -Raw -Encoding UTF8 (Join-Path $root "market-calendar.json") | ConvertFrom-Json
    foreach ($e in @($calG.events | Where-Object { [string]$_.kind -eq "휴장" -and [string]$_.title -notmatch '조기' })) {
        if ([string]$e.market -match '미국') { $script:mktClosed.us[[string]$e.date] = $true }
        if ([string]$e.market -match '한국') { $script:mktClosed.kr[[string]$e.date] = $true }
    }
} catch { Write-Warning "market-calendar.json 을 읽지 못해 휴장일 없이 앞 거래일을 셉니다: $($_.Exception.Message)" }
$script:gapUnfilled = @{}
$script:gapClosed = @{}
$script:gapFilled = 0
function Get-PrevSessionDate {
    param([string]$d, [string]$mk)
    $dt = [datetime]::ParseExact($d, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)
    for ($k = 1; $k -le 10; $k++) {
        $p = $dt.AddDays(-$k)
        if ($p.DayOfWeek -eq [DayOfWeek]::Saturday -or $p.DayOfWeek -eq [DayOfWeek]::Sunday) { continue }
        $ps = $p.ToString("yyyy-MM-dd")
        if ($script:mktClosed[$mk] -and $script:mktClosed[$mk].ContainsKey($ps)) { continue }
        return $ps
    }
    $null
}
function Repair-PrevSession {
    # $pairs: Date·Close(카드는 Low·Vol 도) 목록. 고친 목록을 내보낸다(부르는 쪽에서 @() 로 받는다).
    param($pairs, [string]$sym, [string]$mk)
    $script:gapUnfilled.Remove($sym)
    $ps = @($pairs)
    if (-not $mk -or $ps.Count -lt 2) { return $ps }
    $exp = Get-PrevSessionDate ([string]$ps[-1].Date) $mk
    if (-not $exp -or $exp -le [string]$ps[-2].Date) { return $ps }
    # 같은 날을 두 종목이 휴장으로 확인했으면 나머지는 묻지 않는다(달력에 없는 휴장일에 종목마다 한 번씩 묻지 않게).
    if ([int]$script:gapClosed["$mk|$exp"] -ge 2) { return $ps }
    try {
        $m = (Invoke-RestMethod -Uri "https://query1.finance.yahoo.com/v8/finance/chart/$([uri]::EscapeDataString($sym))?interval=1d&range=1d" -Headers $headers -TimeoutSec 15).chart.result[0].meta
    } catch {
        Write-Warning "${sym}: $exp 봉이 빠졌는데 앞 거래일 종가를 받지 못했습니다: $($_.Exception.Message)"
        $script:gapUnfilled[$sym] = $exp
        return $ps
    }
    $md = if ($m.regularMarketTime) { [DateTimeOffset]::FromUnixTimeSeconds([long]$m.regularMarketTime).ToOffset([TimeSpan]::FromSeconds([int]$m.gmtoffset)).ToString("yyyy-MM-dd") } else { "" }
    $pc = [double]$m.chartPreviousClose
    if ($md -ne [string]$ps[-1].Date -or $pc -le 0) {
        Write-Warning "${sym}: $exp 봉이 빠졌는데 앞 거래일 종가가 마지막 봉($([string]$ps[-1].Date))과 맞지 않아 채우지 않습니다"
        $script:gapUnfilled[$sym] = $exp
        return $ps
    }
    $pc = [math]::Round($pc, 2)
    if ([math]::Abs($pc - [double]$ps[-2].Close) -le [math]::Max(0.005, [math]::Abs($pc) * 0.00002)) {
        $script:gapClosed["$mk|$exp"] = 1 + [int]$script:gapClosed["$mk|$exp"]
        return $ps
    }
    $add = if ($ps[-1].PSObject.Properties['Low']) { [PSCustomObject]@{ Date = $exp; Close = $pc; Low = $pc; Vol = 0 } } else { [PSCustomObject]@{ Date = $exp; Close = $pc } }
    Write-Host "  (${sym}: $exp 봉이 일봉에 빠져 있어 앞 거래일 종가로 채움: $pc)"
    $script:gapFilled++
    @($ps[0..($ps.Count - 2)]) + $add + $ps[-1]
}

function Get-StockSnapshot {
    param($cfg)

    $uri = Get-ChartUri $cfg.Symbol
    $prefetchedChart = Get-Prefetched $uri
    # 호출한 루프가 Yahoo 사이 쉬는 시간을 건너뛸 수 있게, 네트워크를 탔는지 남겨 둔다.
    $script:chartFromPrefetch = [bool]$prefetchedChart
    $resp = if ($prefetchedChart) { $prefetchedChart | ConvertFrom-Json } else { Invoke-RestMethod -Uri $uri -Headers $headers }
    $result = $resp.chart.result[0]
    $meta = $result.meta
    $closes = $result.indicators.quote[0].close
    $timestamps = $result.timestamp

    # 봉 날짜는 거래소 현지시각으로 정한다. 예전에는 .ToLocalTime() 이었는데, 그건 이 스크립트가
    # 어느 기계에서 도느냐에 따라 답이 달라진다 — 러너는 UTC, 내 PC 는 KST 다. 장중 봉(미국 13:30
    # UTC)은 어느 쪽에서도 같은 날짜로 떨어져서 여태 티가 안 났지만, 종가 시각(20:00 UTC)은 KST
    # 에서 자정을 넘어가 하루가 밀린다. 아래 meta 보정이 바로 그 시각을 쓰므로 여기서 바로잡는다.
    $exOffset = [TimeSpan]::FromSeconds([int]$meta.gmtoffset)
    function ConvertTo-ExchangeDate($unix) {
        [DateTimeOffset]::FromUnixTimeSeconds($unix).ToOffset($exOffset).ToString("yyyy-MM-dd")
    }

    $lowsArr = $result.indicators.quote[0].low
    $volArr  = $result.indicators.quote[0].volume
    $pairs = @(for ($i = 0; $i -lt $closes.Count; $i++) {
        if ($null -ne $closes[$i]) {
            [PSCustomObject]@{
                Date  = ConvertTo-ExchangeDate $timestamps[$i]
                Close = [math]::Round([double]$closes[$i], 2)
                Low   = if ($lowsArr -and $null -ne $lowsArr[$i]) { [math]::Round([double]$lowsArr[$i], 2) } else { [math]::Round([double]$closes[$i], 2) }
                Vol   = if ($volArr -and $null -ne $volArr[$i]) { [double]$volArr[$i] } else { 0 }
            }
        }
    })

    # Yahoo 는 개별종목의 일봉을 지수보다 늦게 확정한다. 미국장 마감 5시간 뒤인 09-10 01:14 UTC
    # 실행에서 지수는 09-09 봉을 받았는데 MU·NVDA 등은 09-08 이 마지막이었고, 그 상태로 메일이
    # 나가 전날 주가가 실린 대시보드가 배달됐다. 같은 코드가 그날 12:56 UTC 에는 09-09 를 정상
    # 수신했으니 코드가 아니라 시점 문제였다.
    #
    # 그런데 meta.regularMarketPrice 에는 그 시점에도 09-09 종가가 들어 있었다. 일봉 배열이
    # 아직 못 따라온 구간에서는 meta 가 유일하게 최신값을 갖고 있으므로, 마지막 봉보다 새로우면
    # 그 값을 한 점 덧붙인다. 실행 시각을 뒤로 미루는 것보다 낫다 — 아침에 받는 메일은 그대로 두고
    # 값만 최신이 된다.
    if ($meta.regularMarketPrice -and $meta.regularMarketTime) {
        $metaDate = ConvertTo-ExchangeDate $meta.regularMarketTime
        if ($pairs.Count -eq 0 -or $metaDate -gt $pairs[-1].Date) {
            $metaLow = if ($meta.regularMarketDayLow -and [double]$meta.regularMarketDayLow -gt 0) { [math]::Round([double]$meta.regularMarketDayLow, 2) } else { [math]::Round([double]$meta.regularMarketPrice, 2) }
            $pairs += [PSCustomObject]@{ Date = $metaDate; Close = [math]::Round([double]$meta.regularMarketPrice, 2); Low = $metaLow
                Vol = $(if ($meta.regularMarketVolume) { [double]$meta.regularMarketVolume } else { 0 }) }
        }
    }
    # 앞 거래일 봉이 빠졌으면 채운다(2026-12-24, 위 Repair-PrevSession 설명). 채운 날의 거래량은 0 으로 둔다.
    $pairs = @(Repair-PrevSession $pairs $cfg.Symbol (Get-MarketOf $cfg.Symbol $(if ($cfg.IsCrypto) { "crypto" } else { "" })))

    $fullSeries = @($pairs.Close)
    $fullLows   = @($pairs.Low)
    $fullDates  = @($pairs.Date)
    # 카드 차트 아래 거래량 막대(최근 1년 260거래일). 시세 배열의 끝에 맞춰 둔다(앞쪽은 차트 기간 밖).
    $fullVols   = @($pairs | Select-Object -Last 260 | ForEach-Object { [int64][math]::Round([double]$_.Vol) })

    # Today's volume against the stock's own 20-session average, from the volume array this same
    # response already carries. The average excludes the latest session by date, since the
    # latest may be the meta point appended above rather than a bar in the array.
    $volumeRatio = $null
    $volumes = $result.indicators.quote[0].volume
    if ($meta.regularMarketVolume -and $volumes) {
        $latestDate = $fullDates[-1]
        $priorVols = @(for ($i = 0; $i -lt $timestamps.Count; $i++) {
            $v = $volumes[$i]
            if ($null -eq $v -or $v -le 0) { continue }
            if ((ConvertTo-ExchangeDate $timestamps[$i]) -lt $latestDate) { [double]$v }
        }) | Select-Object -Last 20
        if (@($priorVols).Count -ge 10) {
            $avgVol = ($priorVols | Measure-Object -Average).Average
            if ($avgVol -gt 0) { $volumeRatio = [math]::Round([double]$meta.regularMarketVolume / $avgVol, 2) }
        }
    }

    # Yahoo's meta.fiftyTwoWeekHigh/Low occasionally comes back as 0 for some tickers;
    # fall back to the min/max of the last year so we never divide by zero. The series itself
    # is two years long now, so it has to be cut to 52 weeks first.
    $yearAgo = ([datetime]$fullDates[-1]).AddYears(-1).ToString("yyyy-MM-dd")
    $lastYear = @($pairs | Where-Object { $_.Date -gt $yearAgo } | ForEach-Object { $_.Close })
    $rangeHigh = if ($meta.fiftyTwoWeekHigh -and $meta.fiftyTwoWeekHigh -gt 0) { $meta.fiftyTwoWeekHigh } else { ($lastYear | Measure-Object -Maximum).Maximum }
    $rangeLow  = if ($meta.fiftyTwoWeekLow  -and $meta.fiftyTwoWeekLow  -gt 0) { $meta.fiftyTwoWeekLow }  else { ($lastYear | Measure-Object -Minimum).Minimum }

    # 상장일. 받은 2년치 일봉이 상장 첫날부터 시작하는 종목(샌디스크, 스페이스X처럼 늦게 상장한 종목)만 남긴다.
    # '최근 2년 중'처럼 자료 기간으로 말하는 문장을 '상장 뒤'로 바꾼다. 상장한 지 1년이 안 된 종목은 '52주 고점'이 곧 상장 뒤 고점이라
    # 종목 코드 줄에 상장일을 적는다(2026-11-28 스페이스X, 2026-06-12 상장).
    $listed = $null
    if ($meta.firstTradeDate) {
        $ftd = ConvertTo-ExchangeDate ([long]$meta.firstTradeDate)
        if ($ftd -ge $fullDates[0]) { $listed = $ftd }
    }
    $tickerTxt = "$($cfg.Symbol) · $($cfg.MarketLabel)"
    if ($listed -and $listed -gt $yearAgo) {
        $ld = [datetime]::ParseExact($listed, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)
        $tickerTxt += " · $($ld.Year)년 $($ld.Month)월 상장"
    }

    # trailing-20-session stats for the auto-summary sentence (independent of the chart's own zoom range)
    $recent = $pairs | Select-Object -Last 20
    $rSeries = @($recent.Close)
    $first = $rSeries[0]
    $lastVal = $rSeries[-1]
    $periodPct = (($lastVal - $first) / $first) * 100

    $upDays = 0; $downDays = 0
    for ($i = 1; $i -lt $rSeries.Count; $i++) {
        if ($rSeries[$i] -gt $rSeries[$i - 1]) { $upDays++ }
        elseif ($rSeries[$i] -lt $rSeries[$i - 1]) { $downDays++ }
    }

    $pctFromHigh = (($lastVal - $rangeHigh) / $rangeHigh) * 100
    $pctFromLow  = (($lastVal - $rangeLow)  / $rangeLow)  * 100

    # 한 문장에 한 내용. 예전 문구는 가운뎃점과 쉼표로 네 가지를 한 줄에 이어 붙여 읽기 어려웠다.
    $periodWord = if ($periodPct -ge 0) { "높습니다" } else { "낮습니다" }
    $highPart = if ([math]::Abs($pctFromHigh) -lt 0.05) { "52주 고점과 같고" } else { "52주 고점보다 {0:N1}% 낮고" -f [math]::Abs($pctFromHigh) }
    # 오른 날, 내린 날 개수는 뺐다. 카드마다 '최근 20거래일 중 …'으로 시작하는 같은 꼴의 문장이 반복됐고(2026-11-13 점검)
    # 흐름은 그림이 더 잘 보여 준다.
    $summary = "{0}거래일 전보다 {1:N1}% {2}. {3}, 52주 저점보다 {4:N1}% 높습니다." -f `
        $rSeries.Count, [math]::Abs($periodPct), $periodWord, $highPart, $pctFromLow

    $name = if ($cfg.DisplayName) { $cfg.DisplayName } else { $meta.longName }
    if ($cfg.IsIndex) {
        $currency = ""
        $market = $cfg.MarketLabel
    } else {
        $currency = $currencySymbols[$meta.currency]
        if (-not $currency) { $currency = "$($meta.currency) " }
        $market = $meta.currency
    }

    # 52주 고점 대비 하락률(%). 이평선 도달을 '매수 기준'으로 볼지 '참고'로 볼지 가른다.
    $ddNow = [math]::Max(0.0, -$pctFromHigh)
    # 분할 매수 단계의 이평선. 종목에 DipMA 를 적었으면 그것(빈 목록이면 없음), 지수는 indexMaSteps, 나머지는 maSteps.
    $dipMaSteps = if ($cfg.HasDipMA) { $cfg.DipMA } elseif ($cfg.IsIndex) { $buyRules.dip.indexMaSteps } else { $buyRules.dip.maSteps }

    # 국내 기사와 영문 기사를 따로 받는다(2026-12-08). 요즘 이슈의 주제 집계(기사 풀)에는 종목의 기본 언어(NewsLang) 기사만 넣어 전과 같게 센다.
    $news = @()
    $qKo = if ($cfg.NewsQueryKo) { $cfg.NewsQueryKo } elseif ($cfg.NewsLang -eq "ko") { $name } else { $null }
    $qEn = if ($cfg.NewsQueryEn) { $cfg.NewsQueryEn } elseif ($cfg.NewsLang -eq "en") { $name } else { $null }
    if ($qKo) { $news += @(Get-NewsHeadlines -query $qKo -lang "ko" -sym $cfg.Symbol -pool ($cfg.NewsLang -eq "ko")) }
    if ($qEn -and $cfg.NewsLang -eq "en") { $news += @(Get-NewsHeadlines -query $qEn -lang "en" -sym $cfg.Symbol -pool $true) }
    $finance = Get-FinanceSnapshot -mode $cfg.FinanceMode -code $cfg.FinanceCode
    $consensus = Get-ConsensusSnapshot -mode $cfg.FinanceMode -code $cfg.FinanceCode
    $pageUrl = Get-StockPageUrl -cfg $cfg
    $earnings = if ($cfg.FinanceMode -eq "overseas") { Get-EarningsDateCached -symbol $cfg.Symbol } else { $null }

    [PSCustomObject]@{
        name      = $name
        symbol    = $cfg.Symbol
        # 화면·메일에서 카드를 숨기고 이 종목으로 보낸다(나스닥 → QQQ, S&P 500 → SPY, 2026-12-11). 계산에는 그대로 쓴다.
        cardAs    = $(if ($cfg.CardAs) { [string]$cfg.CardAs } else { $null })
        ticker    = $tickerTxt
        listed    = $listed
        market    = $market
        currency  = $currency
        pageUrl   = $pageUrl
        series    = $fullSeries
        dates     = $fullDates
        volume    = $meta.regularMarketVolume
        volumes   = $fullVols
        volumeRatio = $volumeRatio
        # 거래소 자체 이름. 시세 지연 점검에서 같은 장끼리만 비교하려면 이게 필요하다 —
        # MarketLabel 로는 KOSPI 지수와 나스닥 지수가 똑같이 "지수" 라 한 그룹이 돼버린다.
        exchangeTz = $meta.exchangeTimezoneName
        rangeLow  = $rangeLow
        rangeHigh = $rangeHigh
        # 추세 판정은 여기서 한 번만 하고 페이지는 이 결과를 그대로 쓴다. 전에는 같은 판정이
        # 이 스크립트(메일)와 template.html(페이지)에 한 줄씩 복제돼 있어서, 한쪽만 고치면
        # 메일과 페이지가 같은 종목을 두고 다른 말을 하게 되는 구조였다.
        cross     = Get-CrossSignal -series $fullSeries
        maTrend   = Get-MaTrendComment -series $fullSeries
        maLevels  = Get-MaLevels -series $fullSeries -lows $fullLows -windows $(if ($cfg.BuyMA) { $cfg.BuyMA } else { $buyRules.maWindows }) -ddNow $ddNow
        ddNow     = [math]::Round($ddNow, 1)
        maMinDd   = [double]$buyRules.maMinDrawdownPct
        dip       = Get-DipSignal -series $fullSeries -lows $fullLows -high $rangeHigh -steps $(if ($cfg.DipSteps) { $cfg.DipSteps } else { $buyRules.dip.drawdownSteps }) -maSteps $dipMaSteps `
            -dates $fullDates -useVix ([bool]($buyRules.dip.vixRule -and @($buyRules.dip.vixRule.symbols) -contains $cfg.Symbol))
        summary   = $summary
        news      = $news
        finance   = $finance
        consensus = $consensus
        earnings  = $earnings
        alertBelow = $cfg.AlertBelow
        alertAbove = $cfg.AlertAbove
        group      = $cfg.Group
        kind       = $(if ($cfg.IsIndex) { "index" } elseif ($cfg.IsCrypto) { "crypto" } elseif ($cfg.IsDomestic) { "kr" } else { "us" })
    }
}

# Korea has no DST, so UTC+9 is always correct — avoids TimeZoneInfo id mismatches between
# Windows PowerShell 5.1 locally ("Korea Standard Time") and pwsh on the Linux Actions runner
# ("Asia/Seoul"), which previously left $fetchedAt on raw runner-local time (UTC in CI).
$nowKst = (Get-Date).ToUniversalTime().AddHours(9)

function Get-MovingAverage {
    param($series, $window)
    $out = New-Object 'object[]' $series.Count
    $sum = 0.0
    for ($i = 0; $i -lt $series.Count; $i++) {
        $sum += $series[$i]
        if ($i -ge $window) { $sum -= $series[$i - $window] }
        $out[$i] = if ($i -ge $window - 1) { $sum / $window } else { $null }
    }
    $out
}

function Get-CrossSignal {
    # The only implementation of this check - the page reads the result (cross) from the stock's
    # JSON instead of re-deriving it. 5-day lookback for an actual sign-flip event, not just "which MA is on top now".
    param($series, $lookback = 5)
    $ma20 = Get-MovingAverage -series $series -window 20
    $ma60 = Get-MovingAverage -series $series -window 60
    $diffs = [System.Collections.ArrayList]@()
    for ($i = $series.Count - 1; $i -ge 0 -and $diffs.Count -lt ($lookback + 1); $i--) {
        if ($null -eq $ma20[$i] -or $null -eq $ma60[$i]) { break }
        [void]$diffs.Insert(0, ($ma20[$i] - $ma60[$i]))
    }
    for ($i = 1; $i -lt $diffs.Count; $i++) {
        if ($diffs[$i - 1] -le 0 -and $diffs[$i] -gt 0) { return "golden" }
        if ($diffs[$i - 1] -ge 0 -and $diffs[$i] -lt 0) { return "dead" }
    }
    return $null
}

function Get-MaTrendComment {
    # The only implementation - page and mail both show this result (maTrend). Priority order
    # (recent cross first, then 20/60/180 stacking), same terse "-임" phrasing. Unlike the
    # cross badge alone, this always returns *something* once there's 20/60 days of history,
    # so every row gets a read, not just the rare days an actual cross happens.
    param($series)
    $ma20 = Get-MovingAverage -series $series -window 20
    $ma60 = Get-MovingAverage -series $series -window 60
    $ma180 = Get-MovingAverage -series $series -window 180
    $i = $series.Count - 1
    $last = $series[$i]
    $a = $ma20[$i]; $b = $ma60[$i]; $c = $ma180[$i]

    $cross = Get-CrossSignal -series $series
    if ($cross -eq "golden") { return @{ text = "상승 전환(골든크로스)"; tone = "up" } }
    if ($cross -eq "dead")   { return @{ text = "하락 전환(데드크로스)"; tone = "down" } }

    if ($null -eq $a -or $null -eq $b) { return $null }  # not enough history yet for even the 20/60 pair

    if ($null -ne $c) {
        if ($last -gt $a -and $a -gt $b -and $b -gt $c) { return @{ text = "상승 추세(정배열)"; tone = "up" } }
        if ($last -lt $a -and $a -lt $b -and $b -lt $c) { return @{ text = "하락 추세(역배열)"; tone = "down" } }
    }

    if ($a -gt $b) { return @{ text = "단기 상승"; tone = "up" } }
    if ($a -lt $b) { return @{ text = "단기 하락"; tone = "down" } }
    return @{ text = "뚜렷한 추세 없음"; tone = $null }
}

function Get-MaLevels {
    # 이평선마다 지금 주가의 위치. 닿음(touch): 그날 저가가 이평선 위 touchPct% 안까지 내려왔고 종가가 이평선 아래
    # touchPct% 보다 높게 끝남. 근접(near): 종가가 이평선 위 nearPct% 안. 아래(below): 종가가 이평선 아래 touchPct% 밖.
    # fromAbove: 5거래일 전 종가가 이평선 위에 있었음(위에서 내려와 닿은 눌림목). 위에서 내려와 닿았을 때 52주 고점보다
    # maMinDrawdownPct% 넘게 내려온 상태면 buySignal(매수 기준), 아니면 refSignal(참고).
    param($series, $lows, $windows, $ddNow = 0)
    $n = @($series).Count
    $i = $n - 1
    $t = [double]$buyRules.touchPct / 100
    @(foreach ($w in @($windows)) {
        if ($n -lt $w + 6) { continue }
        $ma = Get-MovingAverage -series $series -window $w
        if ($null -eq $ma[$i] -or $null -eq $ma[$i - 1]) { continue }
        $m = [double]$ma[$i]
        $close = [double]$series[$i]
        $gap = ($close / $m - 1) * 100
        $touchAt = {
            param([int]$k)
            if ($null -eq $ma[$k]) { return $false }
            ([double]$lows[$k] -le [double]$ma[$k] * (1 + $t)) -and ([double]$series[$k] -ge [double]$ma[$k] * (1 - $t))
        }
        $touch = & $touchAt $i
        $touchPrev = & $touchAt ($i - 1)
        $k5 = $i - 5
        $fromAbove = ($null -ne $ma[$k5]) -and ([double]$series[$k5] -gt [double]$ma[$k5] * (1 + $t))
        $slopeUp = ($null -ne $ma[$k5]) -and ($m -gt [double]$ma[$k5])
        $state = if ($touch) { "touch" } elseif ($close -lt $m * (1 - $t)) { "below" } elseif ($gap -le [double]$buyRules.nearPct) { "near" } else { "above" }
        $touchSignal = $touch -and ($fromAbove -or -not $buyRules.fromAboveOnly)
        $signal = $touchSignal -and ([double]$ddNow -ge [double]$buyRules.maMinDrawdownPct)
        [PSCustomObject]@{
            window     = [int]$w
            value      = [math]::Round($m, 2)
            gapPct     = [math]::Round($gap, 2)
            state      = $state
            fromAbove  = [bool]$fromAbove
            slopeUp    = [bool]$slopeUp
            buySignal  = [bool]$signal
            refSignal  = [bool]($touchSignal -and -not $signal)
            firstTouch = [bool]($signal -and -not $touchPrev)
            # 장중 저가로만 닿고 종가는 이평선 위로 멀리(touchPct 밖) 끝난 경우
            intraday   = [bool]($touch -and $gap -gt [double]$buyRules.touchPct)
        }
    })
}

function Get-DipSignal {
    # 분할 매수 단계. "120일선에 닿으면 사고 200일선에 닿으면 더 산다. 고점 대비 -10%, -20%, -30%마다 더 줍는다"는
    # QLD 적립식 매수법을 종목마다 그대로 적용한다. 두 기준 중 높은 쪽이 그날의 단계다.
    #   분할 1단계: 52주 고점보다 steps[0]% 이상 낮거나 maSteps[0]일선에 닿음
    #   분할 2단계: steps[1]% 이상 낮거나 maSteps[1]일선에 닿음
    #   분할 3단계: steps[2]% 이상 낮음
    # 이름은 2026-10-30 에 '매수 추천·추가 매수 추천·매수 적극추천'에서 바꿨다. 과거 10년 검증에서 1·2단계는 아무 날이나 산 것과
    # 결과가 비슷했고 3단계만 지수와 대형주에서 나아서, 근거보다 강하게 들리는 '추천'을 뺐다. 성적은 신호 옆에 따로 적는다.
    # '닿음'은 이평선 도달 매수 기준과 같은 touchPct 를 쓴다. 그날 저가가 선 위 touchPct% 안까지 내려왔거나 선 아래에 있으면
    # 닿은 것으로 본다. 고점은 페이지의 '52주 고점보다 N% 낮고' 문장과 같은 값(야후 52주 고가)이다.
    #
    # 드문 알림이 아니라 '오늘 얼마나 살 구간인가'를 말하는 표시라, 그 구간에 머무는 동안 계속 켜져 있다. 메일 제목에는 단계가
    # 오른 날만 싣는다. 2026-10-29 에 5년치로 돌려 보니 3단계가 켜진 날이 S&P 500 은 0%, 나스닥은 3% 였지만 샌디스크는 31%,
    # 이더리움은 54% 였다. 기준 숫자가 2배 레버리지 QLD 에서 나온 것이라 변동성이 큰 종목일수록 자주 켜진다. 그런 종목은
    # watchlist.json 에 "DipSteps": [20, 40, 60] 처럼 단계를 넓게 적는다.
    #
    # useVix(2026-12-05): buy-rules.json 의 dip.vixRule.symbols 에 든 미국 지수는 그날 VIX 종가가 vixRule.vix(40) 이상이면
    # 하락 폭과 관계없이 vixRule.level(3) 단계다. VIX 는 그 봉 날짜나 그 앞 가장 가까운 날의 종가를 쓴다(검증과 같은 방식).
    param($series, $lows, $high, $steps, $maSteps, $dates, [bool]$useVix = $false)
    $s = [double[]]@($series)
    $lw = [double[]]@($lows)
    $n = $s.Length
    if ($n -lt 2 -or $lw.Length -ne $n -or -not $high -or [double]$high -le 0) { return $null }
    $st = @(@($steps | ForEach-Object { [double]$_ }) | Sort-Object)
    $maW = @($maSteps | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
    $t = [double]$buyRules.touchPct / 100
    $hi = [double]$high
    $mas = @{}
    foreach ($w in $maW) { $mas[$w] = Get-MovingAverage -series $s -window $w }
    $vxRule = if ($useVix) { $buyRules.dip.vixRule } else { $null }
    $vxPts = if ($vxRule) { @($script:dipVix) } else { @() }
    $dt = @($dates)
    $inv = [Globalization.CultureInfo]::InvariantCulture

    $vixAt = {
        # 봉 날짜 당일이나 그 앞 가장 가까운 날의 VIX. 5일 넘게 앞선 값밖에 없으면 쓰지 않는다(VIX 를 받다 만 경우).
        param([int]$k)
        if (-not $vxPts.Count -or $dt.Count -ne $n) { return $null }
        $day = [string]$dt[$k]
        for ($j = $vxPts.Count - 1; $j -ge 0; $j--) {
            if ([string]$vxPts[$j].d -le $day) {
                $gapDays = ([datetime]::ParseExact($day, "yyyy-MM-dd", $inv) - [datetime]::ParseExact([string]$vxPts[$j].d, "yyyy-MM-dd", $inv)).TotalDays
                if ($gapDays -gt 5) { return $null }
                return [double]$vxPts[$j].v
            }
        }
        $null
    }
    $evalAt = {
        param([int]$k)
        $dd = [math]::Max(0.0, (1 - $s[$k] / $hi) * 100)
        $ddTier = @($st | Where-Object { $dd -ge $_ }).Count
        $maTier = 0
        for ($m = 0; $m -lt $maW.Count; $m++) {
            $ma = $mas[$maW[$m]][$k]
            if ($null -ne $ma -and $lw[$k] -le [double]$ma * (1 + $t)) { $maTier = $m + 1 }
        }
        $vx = if ($vxRule) { & $vixAt $k } else { $null }
        $vixTier = if ($null -ne $vx -and $vx -ge [double]$vxRule.vix) { [int]$vxRule.level } else { 0 }
        [PSCustomObject]@{ dd = $dd; ddTier = [int]$ddTier; maTier = [int]$maTier; vix = $vx; vixTier = [int]$vixTier
            level = [int][math]::Min(3, [math]::Max([math]::Max($ddTier, $maTier), $vixTier)) }
    }
    $today = & $evalAt ($n - 1)
    $prev = & $evalAt ($n - 2)
    $level = $today.level
    $i = $n - 1

    $maLines = @(for ($m = 0; $m -lt $maW.Count; $m++) {
        $ma = $mas[$maW[$m]][$i]
        if ($null -eq $ma) { continue }
        [PSCustomObject]@{ window = $maW[$m]; gapPct = [math]::Round(($s[$i] / [double]$ma - 1) * 100, 1); reached = [bool]($lw[$i] -le [double]$ma * (1 + $t)) }
    })
    $ddVal = [math]::Round([double]$today.dd, 1)
    $ddTxt = if ($ddVal -lt 0.05) { "52주 고점" } else { "52주 고점 대비 −$($ddVal.ToString('0.0'))%" }
    if ($today.ddTier -ge 1) { $ddTxt += "($($today.ddTier)단계 기준 −$($st[$today.ddTier - 1].ToString('0.#'))%)" }
    $detail = (@($ddTxt) + @($maLines | ForEach-Object {
        # 종가는 선 위 touchPct 밖에서 끝나고 장중 저가만 닿았으면, 이평선 도달 매수 기준처럼 '장중 도달'로 구분한다.
        $mark = if (-not $_.reached) { "" } elseif ([double]$_.gapPct -gt [double]$buyRules.touchPct) { "(장중 도달)" } else { "(도달)" }
        "$($_.window)일선 $(if ($_.gapPct -gt 0) { '+' } elseif ($_.gapPct -lt 0) { '−' })$(([math]::Abs([double]$_.gapPct)).ToString('0.0'))%$mark"
    })) -join ", "
    # VIX 기준을 쓰는 미국 지수는 오늘 VIX 도 적는다. 40 이상이면 '(40 이상)'을 붙인다.
    $vixLim = if ($vxRule) { ([double]$vxRule.vix).ToString('0.#') } else { "" }
    $vixTxt = if (-not $vxRule) { "" } elseif ($null -eq $today.vix) { "VIX 없음" }
        else { "VIX $(([double]$today.vix).ToString('0.0'))$(if ($today.vixTier) { "(${vixLim} 이상)" })" }
    if ($vixTxt) { $detail += ", $vixTxt" }

    # 오늘 단계를 만든 기준. 고점 대비 하락과 이평선(또는 VIX)이 같은 단계를 함께 만들면 둘 다 적는다.
    $byDrawdown = [bool]($level -ge 1 -and $today.ddTier -ge $level)
    $byMa = if ($level -ge 1 -and $level -le $maW.Count -and $today.maTier -ge $level) { $maW[$level - 1] } else { 0 }
    $byVix = [bool]($level -ge 1 -and $today.vixTier -ge $level)
    $why = @()
    if ($byDrawdown) { $why += "고점 대비 −$($ddVal.ToString('0.0'))%" }
    if ($byMa) { $why += "${byMa}일선 도달" }
    # 메일 '오늘의 매수 단계'는 이유를 괄호에 넣으므로 여기서는 괄호 없이 값만 적는다(기준은 설명 줄에 있다).
    if ($byVix) { $why += "VIX $(([double]$today.vix).ToString('0.0'))" }

    [PSCustomObject]@{
        level      = $level
        label      = $(switch ($level) { 3 { "분할 3단계" } 2 { "분할 2단계" } 1 { "분할 1단계" } default { $null } })
        # 단계가 오늘 오른 날. 지금 주목할 점에 한 줄씩 올리고, 2단계 이상이면 메일 제목에도 싣는다.
        firstDay   = [bool]($level -ge 1 -and $prev.level -lt $level)
        dd         = $ddVal
        byDrawdown = $byDrawdown
        byMa       = [int]$byMa
        byVix      = $byVix
        vix        = $(if ($null -ne $today.vix) { [math]::Round([double]$today.vix, 2) } else { $null })
        # VIX 기준을 쓰는 종목만 값이 있다. 페이지와 메일 범례가 'VIX 40 이상이면 3단계'를 적을 때 쓴다.
        vixRule    = $(if ($vxRule) { [PSCustomObject]@{ vix = [double]$vxRule.vix; level = [int]$vxRule.level } } else { $null })
        why        = ($why -join ", ")
        detail     = $detail
        steps      = $st
        # 페이지 범례가 기본 기준을 적을 때 쓴다(buy-rules.json 을 바꾸면 범례도 따라 바뀌게).
        defSteps   = @($buyRules.dip.drawdownSteps | ForEach-Object { [double]$_ })
        # 범례의 기본 이평선 단계. 관심 종목 맨 앞이 이평선 단계가 없는 QQQ 라 종목 값(maSteps)으로는 범례가 '120일선'을 빠뜨렸다(2026-12-05).
        defMaSteps = @($buyRules.dip.maSteps | ForEach-Object { [int]$_ })
        maSteps    = $maW
    }
}

function Get-StockPageUrl {
    # Where the email's price link should go — a real per-ticker page to read more, the same
    # way news links already go to their source article.
    param($cfg)
    if ($cfg.PageUrl) { return [string]$cfg.PageUrl }
    if ($cfg.IsIndex) {
        switch ($cfg.Symbol) {
            "^IXIC" { return "https://www.google.com/finance/quote/.IXIC:INDEXNASDAQ" }
            "^GSPC" { return "https://www.google.com/finance/quote/.INX:INDEXSP" }
            "^KS11" { return "https://finance.naver.com/sise/sise_index.naver?code=KOSPI" }
            default { return $null }
        }
    }
    if ($cfg.IsCrypto) {
        return "https://www.google.com/finance/quote/$($cfg.Symbol)"
    }
    if ($cfg.FinanceMode -eq "domestic" -and $cfg.FinanceCode) {
        return "https://finance.naver.com/item/main.naver?code=$($cfg.FinanceCode)"
    }
    if ($cfg.FinanceMode -eq "overseas" -and $cfg.FinanceCode) {
        $exchange = if ($cfg.FinanceCode.EndsWith(".N")) { "NYSE" } else { "NASDAQ" }
        $sym = $cfg.FinanceCode -replace '\.[ON]$', ''
        return "https://www.google.com/finance/quote/${sym}:${exchange}"
    }
    return $null
}

Write-Host "Fetching USD/KRW exchange rate..."
$usdKrw = $null
$usdKrwSeries = $null
try {
    # 1y range doubles as history for the FX trend chart, not just the topbar's latest value.
    # 2026-11-08: 2y 로 늘렸다. 페이지의 [원화 기준](미국 종목을 원화로 바꾼 수익률)이 수익률 비교의 2년·직접 기간까지 덮게 하려고.
    $fxResp = Invoke-RestMethod -Uri "https://query1.finance.yahoo.com/v8/finance/chart/KRW=X?interval=1d&range=2y" -Headers $headers
    $fxResult = $fxResp.chart.result[0]
    $usdKrw = [math]::Round([double]$fxResult.meta.regularMarketPrice, 2)

    $fxCloses = $fxResult.indicators.quote[0].close
    $fxTimestamps = $fxResult.timestamp
    # Exchange-local date, same as the stock bars in Get-StockSnapshot. .ToLocalTime() made the
    # date depend on the machine: FX bars stamp around midnight London, which is the previous
    # day in UTC (the runner) and the same day in KST (a local run).
    $fxOffset = [TimeSpan]::FromSeconds([int]$fxResult.meta.gmtoffset)
    $fxPairs = for ($i = 0; $i -lt $fxCloses.Count; $i++) {
        if ($null -ne $fxCloses[$i]) {
            [PSCustomObject]@{
                Date  = [DateTimeOffset]::FromUnixTimeSeconds($fxTimestamps[$i]).ToOffset($fxOffset).ToString("yyyy-MM-dd")
                Close = [math]::Round([double]$fxCloses[$i], 2)
            }
        }
    }
    $usdKrwSeries = [PSCustomObject]@{
        series = @($fxPairs.Close)
        dates  = @($fxPairs.Date)
    }
} catch {
    Write-Warning "Exchange rate fetch failed: $($_.Exception.Message)"
}

function Get-FearGreedBand {
    # CNN's own published band boundaries for the 0-100 score.
    param([double]$score)
    if ($score -lt 25) { return @{ en = "extreme fear";  ko = "극단적 공포" } }
    if ($score -lt 45) { return @{ en = "fear";          ko = "공포" } }
    if ($score -lt 56) { return @{ en = "neutral";       ko = "중립" } }
    if ($score -lt 76) { return @{ en = "greed";         ko = "탐욕" } }
    return @{ en = "extreme greed"; ko = "극단적 탐욕" }
}

Write-Host "Fetching CNN Fear & Greed Index..."
$fearGreed = $null
try {
    # Unofficial endpoint behind CNN's own fear-and-greed page, fronted by Akamai bot detection —
    # needs a full browser-like header set (bare User-Agent + Referer isn't always enough), and
    # even then occasionally 418s, so retry once after a short pause before giving up.
    $fgHeaders = @{
        "User-Agent"      = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
        "Referer"         = "https://edition.cnn.com/markets/fear-and-greed"
        "Accept"          = "application/json, text/plain, */*"
        "Accept-Language" = "en-US,en;q=0.9"
    }
    $fgResp = $null
    for ($attempt = 1; $attempt -le 2 -and -not $fgResp; $attempt++) {
        try {
            $fgResp = Invoke-RestMethod -Uri "https://production.dataviz.cnn.io/index/fearandgreed/graphdata" -Headers $fgHeaders
        } catch {
            if ($attempt -eq 2) { throw }
            Start-Sleep -Seconds 2
        }
    }
    $fg = $fgResp.fear_and_greed
    $ratingKo = switch ($fg.rating) {
        "extreme fear"  { "극단적 공포" }
        "fear"          { "공포" }
        "neutral"       { "중립" }
        "greed"         { "탐욕" }
        "extreme greed" { "극단적 탐욕" }
        default         { $fg.rating }
    }

    function New-FgPoint($label, $score) {
        $band = Get-FearGreedBand -score $score
        [PSCustomObject]@{
            label  = $label
            score  = [math]::Round([double]$score, 0)
            rating = $band.en
            ratingKo = $band.ko
        }
    }

    $fearGreed = [PSCustomObject]@{
        score    = [math]::Round([double]$fg.score, 0)
        rating   = $fg.rating
        ratingKo = $ratingKo
        history  = @(
            New-FgPoint "전일"    $fg.previous_close
            New-FgPoint "1주 전"  $fg.previous_1_week
            New-FgPoint "1개월 전" $fg.previous_1_month
            New-FgPoint "1년 전"  $fg.previous_1_year
        )
        # 최근 1년 일별 값(같은 응답에 들어 있다). 날짜와 점수만 남긴다.
        trend    = @(@($fgResp.fear_and_greed_historical.data) | Where-Object { $_ -and $null -ne $_.y } | ForEach-Object {
            [PSCustomObject]@{ d = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$_.x).ToString("yyyy-MM-dd"); s = [math]::Round([double]$_.y, 0) }
        })
    }
} catch {
    Write-Warning "Fear & Greed index fetch failed: $($_.Exception.Message)"
}

Write-Host "Fetching live quotes and headlines..."
# 차트와 뉴스는 주소를 미리 알 수 있으니 먼저 동시에 받아 둔다. 뉴스 검색어를 Yahoo 응답의 회사명
# 으로 정하는 종목(NewsQuery 도 DisplayName 도 없는 경우)만 루프 안에서 따로 받는다.
Invoke-Prefetch -urls @(
    foreach ($t in $tickers) { Get-ChartUri $t.Symbol }
    if ($buyRules.dip.vixRule) { Get-ChartUri "^VIX" }
    foreach ($t in $tickers) {
        if ($t.NewsQueryKo) { Get-NewsUri -query $t.NewsQueryKo -lang "ko" }
        if ($t.NewsLang -eq "en" -and $t.NewsQueryEn) { Get-NewsUri -query $t.NewsQueryEn -lang "en" }
    }
)
# 미국 지수 분할 단계의 VIX 기준(buy-rules.json 의 dip.vixRule). 종목마다 단계를 정하기 전에 VIX 일봉을 받아 둔다.
# 날짜는 VIX 가 거래되는 시카고 현지 날짜라 미국 지수·ETF 의 봉 날짜와 같은 날끼리 맞는다. 못 받으면 VIX 기준만 빼고 계산한다.
$script:dipVix = @()
if ($buyRules.dip.vixRule) {
    try {
        $vUri = Get-ChartUri "^VIX"
        $vPre = Get-Prefetched $vUri
        $vRes = $(if ($vPre) { $vPre | ConvertFrom-Json } else { Invoke-RestMethod -Uri $vUri -Headers $headers }).chart.result[0]
        $vOff = [TimeSpan]::FromSeconds([int]$vRes.meta.gmtoffset)
        $vCl = $vRes.indicators.quote[0].close
        $vTs = $vRes.timestamp
        $script:dipVix = @(for ($i = 0; $i -lt $vTs.Count; $i++) {
            if ($null -ne $vCl[$i]) { [PSCustomObject]@{ d = [DateTimeOffset]::FromUnixTimeSeconds([long]$vTs[$i]).ToOffset($vOff).ToString("yyyy-MM-dd"); v = [double]$vCl[$i] } }
        })
        # 종목 시세처럼 오늘 봉이 아직 배열에 없으면 meta 의 현재값을 붙인다.
        if ($vRes.meta.regularMarketPrice -and $vRes.meta.regularMarketTime) {
            $vmd = [DateTimeOffset]::FromUnixTimeSeconds([long]$vRes.meta.regularMarketTime).ToOffset($vOff).ToString("yyyy-MM-dd")
            if (-not $script:dipVix.Count -or $vmd -gt $script:dipVix[-1].d) { $script:dipVix += [PSCustomObject]@{ d = $vmd; v = [double]$vRes.meta.regularMarketPrice } }
        }
        if ($script:dipVix.Count) { Write-Host "  VIX $($script:dipVix[-1].d) $($script:dipVix[-1].v.ToString('0.00')) (미국 지수 분할 단계 기준 $($buyRules.dip.vixRule.vix))" }
    } catch {
        $script:dipVix = @()
        Write-Warning "VIX 일봉을 받지 못해 미국 지수 분할 단계의 VIX 기준을 빼고 계산합니다: $($_.Exception.Message)"
    }
}
$stocks = foreach ($t in $tickers) {
    Write-Host "  - $($t.Symbol)"
    $script:chartFromPrefetch = $false
    try {
        Get-StockSnapshot $t
    } catch {
        # One flaky ticker (Yahoo's unofficial endpoint is occasionally unreliable) must not take
        # down the whole run — skip it and keep going, so the rest of the dashboard/email still ships.
        Write-Warning "Skipping $($t.Symbol) - snapshot fetch failed: $($_.Exception.Message)"
    }
    # be gentle with Yahoo's unofficial endpoint across the tickers. 차트를 미리 받아 둔 종목은
    # 이 루프에서 Yahoo 를 타지 않으므로, 남은 네이버·Nasdaq 요청 사이만 짧게 띄운다.
    if ($script:chartFromPrefetch) { Start-Sleep -Milliseconds 150 } else { Start-Sleep -Milliseconds 400 }
}

Save-EarningsCache -symbols @($tickers | Where-Object { $_.FinanceMode -eq "overseas" } | ForEach-Object { $_.Symbol })

# Skipping a flaky ticker is fine; ending up with *nothing* is not. Without this the run would
# cheerfully publish an empty dashboard and mail out an empty table, all with a green checkmark.
$stocks = @($stocks)

# 기사 제목에서 찾을 종목 이름들: 화면 이름, 티커, 뉴스 검색어의 영문 이름(SanDisk, Nvidia 같은), 지수 별칭.
# 카드 '최근 이슈', 주목할 점의 관련 기사, 메일 종목별 상세가 모두 이 목록을 쓴다.
function Get-NewsTerms {
    param($st)
    $t = @([string]$st.name, ([string]$st.symbol -replace '^\^|\..*$|-.*$', ''))
    $raw = @($watchlistRaw | Where-Object { $_.Symbol -eq $st.symbol })[0]
    if ($raw) {
        foreach ($q in @($raw.NewsQuery, $raw.NewsQueryEn)) {
            if (-not $q) { continue }
            foreach ($w in ([string]$q -split '\s+')) {
                # 운용사·상품군 이름(ProShares, Ultra 등)은 다른 상품 기사에도 나와 빼다(2026-12-14: QLD 카드에 'ProShares Ultra Anthropic' 기사가 붙었음).
                if ($w -match '^[A-Za-z]{4,}$' -and $w -notmatch '^(stock|index|Composite|Technology|price|ProShares|Ultra|UltraPro|Invesco|SPDR|iShares|Vanguard|Direxion|Trust|Fund|Shares)$') { $t += $w }
            }
        }
        # 국내 기사 검색어의 한글 이름(알파벳 카드의 '구글' 같은)도 찾는다.
        if ($raw.NewsQueryKo) {
            foreach ($w in ([string]$raw.NewsQueryKo -split '\s+')) { if ($w -match '^[가-힣A-Za-z0-9&]{2,}$' -and $w -notmatch '^(OR|주가|지수|ETF)$') { $t += $w } }
        }
    }
    switch ([string]$st.symbol) { "^KS11" { $t += @("코스피", "KOSPI") } "^IXIC" { $t += @("나스닥", "Nasdaq") } "^GSPC" { $t += @("S&P 500", "S&P500") } }
    @($t | Where-Object { $_ -and $_.Length -ge 2 } | Select-Object -Unique)
}
# 카드 '최근 이슈'에는 제목에 종목 이름이 있는 기사만 남긴다(지수 카드에 'IJH 보유자는…' 같은 기사가 붙었다, 2026-11-13 점검).
# 국내 기사만 싣고, 국내 기사가 없을 때만 영문 기사를 원문 제목으로 싣는다(2026-12-08 사용자 결정: "국내기사만 싣고 없는 종목은 영문기사 제목으로").
# 기본 언어가 한국어인 종목(국내 종목, QQQ·SPY·QLD, 코인)은 영문 기사를 미리 받지 않으므로, 국내 기사가 없을 때 여기서 받는다.
foreach ($st in $stocks) {
    $terms = Get-NewsTerms $st
    $keep = @(@($st.news) | Where-Object { $_ -and $_.title -and (Test-TitleHasAny ([string]$_.title) $terms) })
    $ko = @($keep | Where-Object { -not $_.en })
    if ($ko.Count) { $st.news = @($ko | Select-Object -First 4); continue }
    $en = @($keep | Where-Object { $_.en })
    if (-not $en.Count) {
        $cfgN = @($tickers | Where-Object { $_.Symbol -eq $st.symbol })[0]
        if ($cfgN -and $cfgN.NewsLang -ne "en" -and $cfgN.NewsQueryEn) {
            $en = @(Get-NewsHeadlines -query $cfgN.NewsQueryEn -lang "en" -sym $st.symbol -pool $false | Where-Object { $_ -and $_.title -and (Test-TitleHasAny ([string]$_.title) $terms) })
        }
    }
    $st.news = @($en | Select-Object -First 4)
}

# 시세가 뒤처진 채로 조용히 메일이 나가지 않게 한다. 오늘 아침이 정확히 그랬다 — 지수는 09-09,
# 개별종목은 09-08 인데 아무 신호 없이 발송됐고, 받는 쪽에서 전날 주가라는 걸 알 방법이 없었다.
#
# 실행을 실패시키지는 않는다. 시세가 하루 뒤처진 대시보드도 뉴스와 나머지 종목은 쓸모가 있고,
# 여기서 던지면 그날은 아무것도 못 받는다. 대신 러너 로그에 경고를 남겨 눈에 띄게 한다.
# 한국장과 미국장은 마지막 거래일이 원래 다르므로, 같은 거래소끼리만 비교해야 의미가 있다.
foreach ($grp in ($stocks | Where-Object { $_.exchangeTz } | Group-Object exchangeTz)) {
    $ds = @($grp.Group | ForEach-Object { @($_.dates)[-1] } | Where-Object { $_ })
    if ($ds.Count -lt 2) { continue }
    $newest = ($ds | Sort-Object -Descending)[0]
    $lagging = @($grp.Group | Where-Object { @($_.dates)[-1] -and @($_.dates)[-1] -lt $newest })
    if ($lagging.Count -gt 0) {
        $names = ($lagging | ForEach-Object { "$($_.name)($(@($_.dates)[-1]))" }) -join ", "
        $msg = "$($grp.Name) 최신 거래일은 $newest 인데 뒤처진 종목: $names"
        Write-Warning $msg
        if ($env:CI) { Write-Host "::warning::$msg" }
    }
}

if ($stocks.Count -eq 0) {
    if ($env:CI) { Write-Host "::error::All $($tickers.Count) tickers failed to fetch - refusing to publish an empty dashboard." }
    throw "All $($tickers.Count) tickers failed to fetch (Yahoo rate limit or outage?) - aborting so the previous good dashboard/email stays in place."
}
if ($stocks.Count -lt $tickers.Count) {
    $missing = $tickers.Count - $stocks.Count
    if ($env:CI) { Write-Host "::warning::$missing of $($tickers.Count) tickers failed to fetch - dashboard published without them." }
}

# --- 맨 위 시장 띠 ---------------------------------------------------------------------------
# 토스증권·구글 금융처럼 지수·환율·코인을 페이지 맨 위에 한 줄로 먼저 보여 준다. 관심 종목에 이미 있는 것은 그 값을
# 쓰고, 없는 것(코스닥, 필라델피아 반도체, VIX)만 3개월치를 따로 받는다. 따로 받은 것은 카드를 만들지 않는다.
# dp 는 소수 자릿수, prefix·suffix 는 값 앞뒤에 붙는 단위다.
$stripDefs = @(
    @{ sym = "^KS11";   name = "KOSPI";             dp = 2 }
    @{ sym = "^KQ11";   name = "KOSDAQ";            dp = 2 }
    @{ sym = "^IXIC";   name = "나스닥";            dp = 2 }
    @{ sym = "^GSPC";   name = "S&P 500";           dp = 2 }
    @{ sym = "^SOX";    name = "필라델피아 반도체"; dp = 2 }
    @{ sym = "^VIX";    name = "VIX(변동성)";       dp = 2 }
    @{ sym = "KRW=X";   name = "원/달러 환율";      dp = 1; suffix = "원" }   # 국내 기사 표기(1,321.2원), 2026-12-14
    @{ sym = "BTC-KRW"; name = "비트코인";          dp = 0; prefix = "₩" }
    # 2026-11-08 추가: 반도체·빅테크 값에 영향이 큰 금리와 달러. 금리는 % 변화 대신 bp(0.01%p)로 적는다(rate).
    @{ sym = "^TNX";     name = "미국 10년물 금리"; dp = 2; suffix = "%"; rate = $true }
    @{ sym = "DX-Y.NYB"; name = "달러인덱스";       dp = 2 }
)
function Get-StripSeries {
    # range 는 Yahoo 기간 값이다. 관련 지표의 VIX 3년 그래프는 5y 로 받아 자른다.
    param($sym, [string]$range = "3mo")
    try {
        $r = (Invoke-RestMethod -Uri "https://query1.finance.yahoo.com/v8/finance/chart/$([uri]::EscapeDataString($sym))?interval=1d&range=$range" -Headers $headers).chart.result[0]
        $off = [TimeSpan]::FromSeconds([int]$r.meta.gmtoffset)
        $cl = $r.indicators.quote[0].close
        $ts = $r.timestamp
        $pairs = @(for ($i = 0; $i -lt $cl.Count; $i++) {
            if ($null -ne $cl[$i]) {
                [PSCustomObject]@{ Date = [DateTimeOffset]::FromUnixTimeSeconds($ts[$i]).ToOffset($off).ToString("yyyy-MM-dd"); Close = [math]::Round([double]$cl[$i], 2) }
            }
        })
        # 일봉이 아직 오늘 봉을 못 받았으면 meta 값을 한 점 덧붙인다(Get-StockSnapshot 과 같은 이유).
        if ($r.meta.regularMarketPrice -and $r.meta.regularMarketTime) {
            $md = [DateTimeOffset]::FromUnixTimeSeconds($r.meta.regularMarketTime).ToOffset($off).ToString("yyyy-MM-dd")
            if ($pairs.Count -eq 0 -or $md -gt $pairs[-1].Date) { $pairs += [PSCustomObject]@{ Date = $md; Close = [math]::Round([double]$r.meta.regularMarketPrice, 2) } }
        }
        $pairs = @(Repair-PrevSession $pairs $sym (Get-MarketOf $sym ""))
        # gap: 채우지 못한 앞 거래일(간밤 미국 증시가 그날 등락을 쓰지 않는 기준).
        [PSCustomObject]@{ dates = @($pairs.Date); series = @($pairs.Close); gap = [string]$script:gapUnfilled[$sym] }
    } catch {
        Write-Warning "시장 띠 '$sym' 을 받지 못했습니다: $($_.Exception.Message)"
        $null
    }
}
# 시세가 빠진 날: Yahoo 가 어떤 날 봉의 종가를 비워 보내면(2026-11-10 코스피) 그날을 건너뛰어, 이틀 치 변화를 '하루 4.6%'로 적었다.
# 같은 시장 종목들의 최근 날짜를 모아, 마지막 두 봉 사이에 다른 종목은 거래한 날이 있으면 그날을 남긴다(d1Gap).
# 앞 거래일 봉을 받는 단계(Repair-PrevSession)에서 채우지 못한 날도 같이 남긴다(Get-MarketOf 는 그 함수 앞에 있다).
$sessionDays = @{ kr = @{}; us = @{} }
foreach ($s0 in $stocks) {
    $mk0 = Get-MarketOf $s0.symbol $s0.kind
    if ($mk0) { foreach ($d0 in @($s0.dates | Select-Object -Last 10)) { $sessionDays[$mk0][[string]$d0] = $true } }
}
function Get-MissedDay {
    param($dates, [string]$mk)
    $ds0 = @($dates)
    if (-not $mk -or $ds0.Count -lt 2) { return $null }
    $a0 = [string]$ds0[-2]; $b0 = [string]$ds0[-1]
    @($sessionDays[$mk].Keys | Where-Object { $_ -gt $a0 -and $_ -lt $b0 } | Sort-Object) | Select-Object -Last 1
}
foreach ($s0 in $stocks) {
    $miss = Get-MissedDay $s0.dates (Get-MarketOf $s0.symbol $s0.kind)
    if (-not $miss -and $script:gapUnfilled[$s0.symbol]) { $miss = [string]$script:gapUnfilled[$s0.symbol] }
    $s0 | Add-Member -NotePropertyName d1Gap -NotePropertyValue ([string]$miss) -Force
    if ($miss) { Write-Warning "$($s0.name): $miss 시세가 빠져 하루 등락이 이틀 치입니다." }
}
# 장중 실행: GitHub 예약 실행이 늦어 국내 장중(09:00~15:30)에 돌면 국내 종목 값은 종가가 아니라 그 시각 가격이다.
$krTodayStr = $nowKst.ToString("yyyy-MM-dd")
$krIntraday = ($nowKst.DayOfWeek -ne [DayOfWeek]::Saturday) -and ($nowKst.DayOfWeek -ne [DayOfWeek]::Sunday) -and
    ($nowKst.TimeOfDay -ge [TimeSpan]::FromHours(9)) -and ($nowKst.TimeOfDay -lt [TimeSpan]::FromMinutes(930)) -and
    (@($stocks | Where-Object { (Get-MarketOf $_.symbol $_.kind) -eq "kr" -and [string]@($_.dates)[-1] -eq $krTodayStr }).Count -gt 0)
$krTimeTxt = $nowKst.ToString("H:mm")
# 장중 거래량은 그날 일부만 쌓인 값이라 20거래일 평균과 견주면 배수가 작게 나온다(2026-11-13 점검).
# 장중에는 배수를 빼고 화면에 '장중'이라고만 적는다. 거래량 급증 알림도 이 배수를 쓰므로 함께 빠진다.
if ($krIntraday) {
    foreach ($st in @($stocks | Where-Object { (Get-MarketOf $_.symbol $_.kind) -eq "kr" -and [string]@($_.dates)[-1] -eq $krTodayStr })) {
        $st.volumeRatio = $null
        $st | Add-Member -NotePropertyName volIntraday -NotePropertyValue $true -Force
    }
}
$fmtGap ={ param([string]$d) if ($d -and $d.Length -ge 10) { "$([int]$d.Substring(5, 2))/$([int]$d.Substring(8, 2))" } else { "" } }

# --- 관련 지표(2026-11-23 사용자 요청: 관심 종목과 연관된 지표 중 인증키 없이 받을 수 있는 것) -------------------------
# 메모리 현물가(DRAMeXchange), 국내 증시 자금(금융투자협회 FreeSIS), 외국인 매매(네이버 증권), VIX 3년(Yahoo),
# 코인 공포·탐욕지수(Alternative.me). 하나가 실패해도 나머지와 페이지는 그대로 만들고, 실패한 것은 화면과 메일에 적는다.
# 값·변화·기준일 글은 여기서 한 번 만들어 화면과 메일이 같이 쓴다(같은 계산, 같은 문장).
$indInv = [Globalization.CultureInfo]::InvariantCulture
$indDow = @("일", "월", "화", "수", "목", "금", "토")
$indUa = @{ "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" }
$indFailed = New-Object System.Collections.ArrayList
function Format-IndDate {
    param([string]$d)
    if ($d -notmatch '^\d{4}-\d{2}-\d{2}$') { return "" }
    $dt = [datetime]::ParseExact($d, "yyyy-MM-dd", $indInv)
    "$($dt.Month)/$($dt.Day)($($indDow[[int]$dt.DayOfWeek]))"
}
function Format-IndPct {
    # 10% 이상은 정수, 미만은 소수 첫째 자리(공통 규칙 4).
    param([double]$p)
    $a = [math]::Abs($p)
    if ($a -ge 10) { $a.ToString("0", $indInv) } else { $a.ToString("0.0", $indInv) }
}
# 변화율 표기(공통 규칙 4): 10% 이상 정수, 미만 소수 첫째 자리, 0.0%는 보합. 부호는 +/−(2026-11-28).
function Format-RulePct {
    param([double]$v)
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $a = [math]::Abs($v)
    if ($a -lt 0.05) { return "보합" }
    "$(if ($v -gt 0) { '+' } else { '−' })$(if ($a -ge 9.95) { $a.ToString('0', $inv) } else { $a.ToString('0.0', $inv) })%"
}
function Format-Eok {
    # 억원 단위 값을 '26.08조원', '9,701억원'처럼 적는다. 음수는 '−'.
    param([double]$v)
    $sign = if ($v -lt 0) { "−" } else { "" }
    $a = [math]::Abs($v)
    if ($a -ge 10000) { "$sign$(($a / 10000).ToString('N2', $indInv))조 원" } else { "$sign$([math]::Round($a).ToString('N0', $indInv))억 원" }
}
function Format-Usd {
    param([double]$v)
    if ($v -ge 100) { '$' + $v.ToString("N0", $indInv) } else { '$' + $v.ToString("N2", $indInv) }
}
function New-IndChange {
    # pct 는 % 변화, amountText 는 단위를 붙인 변화량. 소수 첫째 자리로 0.0% 이면 보합으로 적고 색을 붙이지 않는다.
    param($pct, [string]$amountText = "")
    if ($null -eq $pct) { return [PSCustomObject]@{ text = $amountText; dir = "flat" } }
    $p = [double]$pct
    if ([math]::Abs($p) -lt 0.05) {
        return [PSCustomObject]@{ text = $(if ($amountText) { "보합($amountText)" } else { "보합" }); dir = "flat" }
    }
    $s = if ($p -gt 0) { "+" } else { "−" }
    $pt = "$s$(Format-IndPct $p)%"
    [PSCustomObject]@{ text = $(if ($amountText) { "$amountText($pt)" } else { $pt }); dir = $(if ($p -gt 0) { "up" } else { "down" }) }
}
function Invoke-IndRequest {
    # 외부 서버가 한 번 응답하지 않는 일은 흔하다. 한 번 더 묻고, 그래도 안 되면 호출한 쪽이 실패로 적는다.
    param([scriptblock]$call)
    for ($a = 1; $a -le 2; $a++) {
        try { return (& $call) } catch { if ($a -eq 2) { throw }; Start-Sleep -Seconds 3 }
    }
}

# 1) 메모리 현물가. DRAMeXchange 첫 화면 표의 그날 평균(Session Average)과 직전 조사 대비 변화(%)를 쓴다.
# 과거 시세는 회원 전용이라 indicator-cache.json 에 조사일(표의 Last Update)별로 쌓는다(봇이 커밋). 같은 조사일은 고쳐 쓴다.
# 공개 페이지에 싣는 것이라 품목은 넷으로 줄이고, 화면에 출처와 원본 링크를 둔다.
$memDefs = @(
    @{ key = "ddr5chip"; pat = '^DDR5 16Gb \(2Gx8\) 4800'; title = "DDR5 현물가"; tag = "16Gb 칩 1개";     say = "DDR5 현물가";           cadence = "day" }
    @{ key = "ddr4chip"; pat = '^DDR4 16Gb \(2Gx8\) 3200'; title = "DDR4 현물가"; tag = "16Gb 칩 1개";     say = "DDR4 현물가";           cadence = "day" }
    @{ key = "rdimm32";  pat = '^DDR5 RDIMM 32GB';         title = "서버 메모리 모듈"; tag = "DDR5 RDIMM 32GB"; say = "서버 메모리 모듈 가격"; cadence = "week" }
    @{ key = "tlc512";   pat = '^512Gb TLC';               title = "NAND 웨이퍼"; tag = "512Gb TLC";       say = "NAND 웨이퍼 가격";      cadence = "week" }
)
$indCachePath = Join-Path $root "indicator-cache.json"
$indCacheOriginal = if (Test-Path $indCachePath) { [System.IO.File]::ReadAllText($indCachePath) } else { "" }
$memCache = @{}
if ($indCacheOriginal) {
    try {
        ($indCacheOriginal | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $memCache[$_.Name] = @($_.Value) }
    } catch { Write-Warning "indicator-cache.json 을 읽지 못해 새로 기록합니다: $($_.Exception.Message)" }
}
$memOk = $false
try {
    $dxHtml = Invoke-IndRequest { (Invoke-WebRequest -Uri "https://www.dramexchange.com/" -Headers $indUa -UseBasicParsing).Content }
    $monNames = @("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
    $luList = @(foreach ($m in [regex]::Matches($dxHtml, 'Last ?Update\s*:\s*([A-Z][a-z]{2})[a-z]*\.?\s*(\d{1,2}),?\s+(\d{4})')) {
        $mo = [array]::IndexOf($monNames, $m.Groups[1].Value) + 1
        if ($mo -ge 1) { [PSCustomObject]@{ pos = $m.Index; date = "{0}-{1:00}-{2:00}" -f [int]$m.Groups[3].Value, $mo, [int]$m.Groups[2].Value } }
    })
    $memFound = @{}
    foreach ($m in [regex]::Matches($dxHtml, '(?s)<tr[^>]*>(.*?)</tr>')) {
        $tds = @(foreach ($td in [regex]::Matches($m.Groups[1].Value, '(?s)<td[^>]*>(.*?)</td>')) {
            (([regex]::Replace($td.Groups[1].Value, '<[^>]+>', ' ') -replace '&nbsp;', ' ') -replace '\s+', ' ').Trim()
        })
        if ($tds.Count -lt 7) { continue }
        $def = @($memDefs | Where-Object { $tds[0] -match $_.pat })[0]
        if (-not $def -or $memFound.ContainsKey($def.key)) { continue }
        $avg = 0.0
        if (-not [double]::TryParse(($tds[5] -replace ',', ''), [Globalization.NumberStyles]::Float, $indInv, [ref]$avg) -or $avg -le 0) { continue }
        $pctM = if ($tds[6] -match '(-?\d+(\.\d+)?)\s*%') { [double]::Parse($Matches[1], $indInv) } else { $null }
        $lu = @($luList | Where-Object { $_.pos -lt $m.Index }) | Select-Object -Last 1
        if (-not $lu) { continue }
        $memFound[$def.key] = $true
        $hist = @(@($memCache[$def.key]) | Where-Object { $_ -and $_.d -and [string]$_.d -ne $lu.date })
        $hist += [PSCustomObject]@{ d = $lu.date; v = [math]::Round($avg, 3); c = $pctM }
        $memCache[$def.key] = @($hist | Sort-Object { [string]$_.d } | Select-Object -Last 1500)
    }
    if ($memFound.Count -eq 0) { throw "표에서 품목을 찾지 못했습니다(화면 구성이 바뀌었을 수 있습니다)" }
    $memOk = $true
    Write-Host "메모리 현물가 $($memFound.Count)/$($memDefs.Count)개"
} catch {
    Write-Warning "메모리 현물가를 받지 못했습니다: $($_.Exception.Message)"
}
$icLines = @(foreach ($k in ($memCache.Keys | Sort-Object)) {
    if (@($memDefs | ForEach-Object { $_.key }) -notcontains $k) { continue }
    $arr = @($memCache[$k] | ForEach-Object { [PSCustomObject]@{ d = [string]$_.d; v = [double]$_.v; c = $(if ($null -ne $_.c) { [double]$_.c } else { $null }) } })
    "  $(ConvertTo-Json -InputObject ([string]$k) -Compress): $(ConvertTo-Json -InputObject $arr -Compress)"
})
$icJson = "{`n" + ($icLines -join ",`n") + "`n}`n"
if ($icLines.Count -and $icJson -ne $indCacheOriginal) {
    [System.IO.File]::WriteAllText($indCachePath, $icJson, (New-Object System.Text.UTF8Encoding $false))
}
$memItems = @(foreach ($def in $memDefs) {
    $hist = @(@($memCache[$def.key]) | Where-Object { $_ -and $_.d } | Sort-Object { [string]$_.d })
    $lastM = if ($hist.Count) { $hist[-1] } else { $null }
    $chgM = if ($lastM) { New-IndChange $lastM.c } else { [PSCustomObject]@{ text = ""; dir = "flat" } }
    [PSCustomObject]@{
        key       = $def.key
        title     = $def.title
        tag       = $def.tag
        say       = $def.say
        cadence   = $def.cadence
        fmt       = "usd"
        d         = @($hist | ForEach-Object { [string]$_.d })
        v         = @($hist | ForEach-Object { [double]$_.v })
        value     = $(if ($lastM) { [double]$lastM.v } else { $null })
        valueText = $(if ($lastM) { Format-Usd ([double]$lastM.v) } else { "" })
        unit      = ""
        chg       = $(if ($lastM -and $null -ne $lastM.c) { [double]$lastM.c } else { $null })
        chgText   = $chgM.text
        dir       = $chgM.dir
        basis     = $(if ($def.cadence -eq "day") { "전일 대비" } else { "전주 대비" })
        date      = $(if ($lastM) { [string]$lastM.d } else { "" })
        dateText  = $(if ($lastM) { "$(Format-IndDate ([string]$lastM.d)) 조사" } else { "" })
    }
})
# 기록을 쌓기 시작한 날. 주간 품목은 첫 기록이 그 전 조사일(예: 11/9)이라, 날마다 바뀌는 칩 가격의 첫 날로 잡는다.
$memStart = [string](@($memItems | Where-Object { $_.cadence -eq "day" } | ForEach-Object { @($_.d)[0] } | Where-Object { $_ } | Sort-Object) | Select-Object -First 1)
if (-not $memOk) { [void]$indFailed.Add("메모리 가격") }

# 2) 국내 증시 자금(금융투자협회 FreeSIS '증시자금 추이'와 '신용공여 잔고 추이'). 단위는 백만원이라 억원으로 바꾼다.
# 발표가 이틀쯤 늦어 기준일이 시세보다 앞선다. 3년치를 한 번에 받는다.
$fundDefs = @(
    @{ key = "credit";  title = "빚투";         tag = "신용융자 잔고";     say = "빚투(신용융자 잔고)" }
    @{ key = "deposit"; title = "투자자예탁금"; tag = "주식 매수 대기 자금"; say = "투자자예탁금" }
    @{ key = "unpaid";  title = "미수금";       tag = "위탁매매 미수금";   say = "미수금" }
    @{ key = "futures"; title = "선물예수금";   tag = "파생상품 거래예수금"; say = "선물예수금" }
)
$fundsD = @()
$fundItems = @()
# 금융투자협회 FreeSIS 는 2026-11-27 부터 GitHub 실행 서버(해외)의 요청에 응답하지 않는다(11/26 까지는 받았고 국내 PC 에서는 정상).
# 받은 3년치는 funds-cache.json 에 남기고(봇이 커밋), 받지 못한 실행은 그 값을 기준일과 함께 보여 준다. failSince 는 처음 받지 못한 날이고
# 다시 받으면 지운다. 응답 없는 서버에 오래 막히지 않게 제한 시간을 40초에서 15초로 줄였다(2026-12-04, 전에는 실행마다 80초 넘게 기다림).
$fundsCachePath = Join-Path $root "funds-cache.json"
$fundsCache = $null
if (Test-Path $fundsCachePath) {
    try { $fundsCache = Get-Content -Path $fundsCachePath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Write-Warning "funds-cache.json 을 읽지 못했습니다: $($_.Exception.Message)" }
}
$fundVals = $null; $fundFrom = ""; $fundsNote = ""
try {
    $kFrom = $nowKst.Date.AddYears(-3).AddDays(-7).ToString("yyyyMMdd")
    $kTo = $nowKst.ToString("yyyyMMdd")
    $kHeaders = $indUa.Clone()
    $kHeaders["Referer"] = "https://freesis.kofia.or.kr/"
    $getKofia = {
        param([string]$obj)
        $body = '{"dmSearch":{"tmpV40":"1000000","tmpV41":"1","tmpV1":"D","tmpV45":"' + $kFrom + '","tmpV46":"' + $kTo + '","OBJ_NM":"' + $obj + '"}}'
        @((Invoke-RestMethod -Uri "https://freesis.kofia.or.kr/meta/getMetaDataList.do" -Method Post -Body $body -ContentType "application/json; charset=UTF-8" -Headers $kHeaders -TimeoutSec 15).ds1)
    }
    $r60 = @(& $getKofia "STATSCU0100000060BO" | Where-Object { $_ -and $_.TMPV1 } | Sort-Object { [string]$_.TMPV1 })
    if ($r60.Count -lt 20) { throw "증시자금 추이가 $($r60.Count)일치만 왔습니다" }
    $r70 = @(& $getKofia "STATSCU0100000070BO" | Where-Object { $_ -and $_.TMPV1 })
    $creditBy = @{}
    foreach ($x in $r70) { $creditBy[[string]$x.TMPV1] = $x.TMPV2 }
    $fundsD = @($r60 | ForEach-Object { $s0 = [string]$_.TMPV1; "$($s0.Substring(0, 4))-$($s0.Substring(4, 2))-$($s0.Substring(6, 2))" })
    $fundCols = @{ credit = $null; deposit = "TMPV2"; unpaid = "TMPV5"; futures = "TMPV3" }
    $fundVals = @{}
    foreach ($fd in $fundDefs) {
        $fundVals[$fd.key] = @(foreach ($row in $r60) {
            $raw = if ($fd.key -eq "credit") { $creditBy[[string]$row.TMPV1] } else { $row.($fundCols[$fd.key]) }
            if ($null -eq $raw -or "$raw" -eq "") { $null } else { [double][math]::Round([double]$raw / 100) }
        })
    }
    $fundFrom = "fetch"
    $fcObj = [ordered]@{ fetched = $nowKst.ToString("yyyy-MM-dd"); failSince = ""; dates = $fundsD }
    foreach ($fd in $fundDefs) { $fcObj[$fd.key] = $fundVals[$fd.key] }
    $fcJson = ConvertTo-Json -InputObject $fcObj -Depth 4 -Compress
    $fcOld = if (Test-Path $fundsCachePath) { [System.IO.File]::ReadAllText($fundsCachePath) } else { "" }
    if ($fcJson -ne $fcOld) { [System.IO.File]::WriteAllText($fundsCachePath, $fcJson, (New-Object System.Text.UTF8Encoding $false)) }
} catch {
    Write-Warning "증시 자금(금융투자협회)을 받지 못했습니다: $($_.Exception.Message)"
    if ($fundsCache -and @($fundsCache.dates).Count -ge 20) {
        $fundsD = @($fundsCache.dates | ForEach-Object { [string]$_ })
        $fundVals = @{}
        foreach ($fd in $fundDefs) { $fundVals[$fd.key] = @($fundsCache.($fd.key)) }
        $fundFrom = "cache"
        $since = if ($fundsCache.failSince) { [string]$fundsCache.failSince } else { $nowKst.ToString("yyyy-MM-dd") }
        if (-not $fundsCache.failSince) {
            try {
                $fundsCache | Add-Member -NotePropertyName failSince -NotePropertyValue $since -Force
                [System.IO.File]::WriteAllText($fundsCachePath, (ConvertTo-Json -InputObject $fundsCache -Depth 4 -Compress), (New-Object System.Text.UTF8Encoding $false))
            } catch { Write-Warning "funds-cache.json 에 실패 시작일을 적지 못했습니다: $($_.Exception.Message)" }
        }
        # 금융투자협회 값의 마지막 날: 네이버로 잇지 않는 항목(미수금, 선물예수금)에 값이 있는 마지막 날짜. 저장값 뒤에는 전에 이어 붙인
        # 네이버 날짜(그 항목은 빈칸)가 있을 수 있어 맨 끝 날짜를 쓰면 안 된다(2026-12-12: 두 번째 실행에서 '마지막으로 받은 12/9 값'이라고
        # 잘못 적었음, 실제 빚투 등은 12/3). 빚투도 네이버로 잇게 되어(2026-12-24) 빚투는 이 기준에서 뺐다.
        $kofiaLast = @(for ($i = $fundsD.Count - 1; $i -ge 0; $i--) { if (@($fundDefs | Where-Object { ($_.key -eq "unpaid" -or $_.key -eq "futures") -and $null -ne @($fundVals[$_.key])[$i] }).Count) { $fundsD[$i]; break } }) | Select-Object -First 1
        if (-not $kofiaLast) { $kofiaLast = $fundsD[-1] }
        # 투자자예탁금은 네이버 증권에서 최근 40거래일을 받아 저장값 뒤에 잇는다(2026-12-11). 네이버 값은 금융투자협회 자료를 옮긴 것이라
        # 겹치는 날(11/27~12/3)의 값이 원 단위까지 같았다. 미수금·선물예수금은 네이버에 없다.
        # 빚투(신용융자)는 처음에 잇지 않았다. 같은 응답의 creditLoan 이 금융투자협회 값보다 1.6~1.7% 적게 집계돼(약 4천억 원) 그대로 이으면
        # 그날 갑자기 줄어든 것처럼 보여서다. 그러다 12/3 값에 3주 넘게 멈춰, 그사이 5% 넘게 늘어난 것을 보여 주지 못했다.
        # 2026-12-24 사용자 승인으로, 두 값이 함께 있는 마지막 날(12/3)의 비율(금융투자협회 ÷ 네이버, creditRatio)을 네이버 값에 곱해 잇고
        # 화면에 그렇게 적는다. 비율은 funds-cache.json 에 남겨, 네이버의 40거래일 창이 그날을 지나간 뒤에도 같은 비율을 쓴다.
        # 이어 붙인 날은 다른 항목을 빈칸(null)으로 두고 funds-cache.json 에도 남겨, 40거래일보다 오래 막혀도 기록이 끊기지 않게 한다.
        # 금융투자협회가 다시 응답하면 그쪽 3년치가 저장값을 통째로 덮는다.
        $depTo = ""
        try {
            $nvUrl = "https://stock.naver.com/api/domestic/market/trendDeposit/chart?startDate=$($nowKst.AddDays(-70).ToString('yyyyMMdd'))&endDate=$($nowKst.ToString('yyyyMMdd'))"
            $nvRows = @(Invoke-RestMethod -Uri $nvUrl -Headers $indUa -TimeoutSec 15 | ForEach-Object { $_ } | Where-Object { $_ -and $_.bizdate -and $_.customerDeposit } | Sort-Object { [string]$_.bizdate })
            if ($nvRows.Count -lt 1) { throw "네이버 투자자예탁금이 비어 있습니다" }
            $lists = @{}
            foreach ($fd in $fundDefs) { $lists[$fd.key] = New-Object System.Collections.Generic.List[object]; foreach ($y in @($fundVals[$fd.key])) { $lists[$fd.key].Add($y) } }
            $dList = New-Object System.Collections.Generic.List[string]; foreach ($y in $fundsD) { $dList.Add([string]$y) }
            $crRatio = if ($fundsCache.creditRatio) { [double]$fundsCache.creditRatio } else { $null }
            $crRatioDate = [string]$fundsCache.creditRatioDate
            if (-not $crRatio) {
                $iK = $dList.IndexOf([string]$kofiaLast)
                $nvK = @($nvRows | Where-Object { [string]$_.bizdate -eq ([string]$kofiaLast -replace '-', '') })[0]
                $kV = if ($iK -ge 0) { $lists["credit"][$iK] } else { $null }
                if ($nvK -and [double]$nvK.creditLoan -gt 0 -and $null -ne $kV) { $crRatio = [math]::Round([double]$kV / [double]$nvK.creditLoan, 5); $crRatioDate = [string]$kofiaLast }
            }
            $crTo = ""
            foreach ($x in $nvRows) {
                $s0 = [string]$x.bizdate
                if ($s0 -notmatch '^\d{8}$') { continue }
                $dd = "$($s0.Substring(0, 4))-$($s0.Substring(4, 2))-$($s0.Substring(6, 2))"
                $crV = if ($crRatio -and [double]$x.creditLoan -gt 0) { [double][math]::Round([double]$x.creditLoan * $crRatio) } else { $null }
                if ($dd -le $dList[$dList.Count - 1]) {
                    # 전에 예탁금만 이어 붙인 날의 빚투 빈칸을 채운다(금융투자협회 값이 있는 날은 건드리지 않는다).
                    if ($null -ne $crV -and $dd -gt [string]$kofiaLast) { $j = $dList.IndexOf($dd); if ($j -ge 0 -and $null -eq $lists["credit"][$j]) { $lists["credit"][$j] = $crV; $crTo = $dd } }
                    continue
                }
                $dList.Add($dd)
                foreach ($fd in $fundDefs) { $lists[$fd.key].Add($(if ($fd.key -eq "deposit") { [double]$x.customerDeposit } elseif ($fd.key -eq "credit") { $crV } else { $null })) }
                $depTo = $dd
                if ($null -ne $crV) { $crTo = $dd }
            }
            if ($depTo -or $crTo) {
                $fundsD = $dList.ToArray()
                foreach ($fd in $fundDefs) { $fundVals[$fd.key] = $lists[$fd.key].ToArray() }
                $fcObj = [ordered]@{ fetched = [string]$fundsCache.fetched; failSince = $since; depositVia = "naver"; creditRatio = $crRatio; creditRatioDate = $crRatioDate; dates = $fundsD }
                foreach ($fd in $fundDefs) { $fcObj[$fd.key] = $fundVals[$fd.key] }
                [System.IO.File]::WriteAllText($fundsCachePath, (ConvertTo-Json -InputObject $fcObj -Depth 4 -Compress), (New-Object System.Text.UTF8Encoding $false))
            }
            Write-Host "투자자예탁금 네이버 $($nvRows.Count)일치 받음, $(if ($depTo) { "$depTo 까지 이어 붙임" } else { '새 날짜 없음' }), 빚투 비율 $(if ($crRatio) { "$crRatio($crRatioDate)" } else { '없음' })$(if ($crTo) { ", 빚투 $crTo 까지 채움" })"
        } catch { Write-Warning "투자자예탁금(네이버 증권)도 받지 못했습니다: $($_.Exception.Message)" }
        $depLast = @(for ($i = $fundsD.Count - 1; $i -ge 0; $i--) { if ($null -ne @($fundVals["deposit"])[$i]) { $fundsD[$i]; break } }) | Select-Object -First 1
        $crLast = @(for ($i = $fundsD.Count - 1; $i -ge 0; $i--) { if ($null -ne @($fundVals["credit"])[$i]) { $fundsD[$i]; break } }) | Select-Object -First 1
        $crRatioUse = if ($crRatio) { $crRatio } elseif ($fundsCache.creditRatio) { [double]$fundsCache.creditRatio } else { $null }
        $crRatioDay = if ($crRatioDate) { $crRatioDate } else { [string]$fundsCache.creditRatioDate }
        $fundsNote = if ($depLast -and $depLast -gt $kofiaLast -and $crLast -and $crLast -gt $kofiaLast -and $crRatioUse) {
            "국내 증시 자금은 금융투자협회 서버가 $(Format-IndDate $since)부터 이 대시보드의 자동 실행에 응답하지 않아, 투자자예탁금과 빚투는 네이버 증권에서 받은 $(Format-IndDate $depLast) 값을, 미수금·선물예수금은 마지막으로 받은 $(Format-IndDate $kofiaLast) 값을 보여 줍니다. " +
            "빚투는 네이버 값이 금융투자협회 값보다 $((([double]$crRatioUse - 1) * 100).ToString('0.0', [Globalization.CultureInfo]::InvariantCulture))%쯤 적게 집계돼, 두 값이 함께 있는 마지막 날인 $(Format-IndDate $crRatioDay)의 비율을 곱해 이었습니다."
        } elseif ($depLast -and $depLast -gt $kofiaLast) {
            "국내 증시 자금은 금융투자협회 서버가 $(Format-IndDate $since)부터 이 대시보드의 자동 실행에 응답하지 않아, 투자자예탁금은 네이버 증권에서 받은 $(Format-IndDate $depLast) 값을, 빚투·미수금·선물예수금은 마지막으로 받은 $(Format-IndDate $kofiaLast) 값을 보여 줍니다."
        } else {
            "국내 증시 자금은 금융투자협회 서버가 $(Format-IndDate $since)부터 이 대시보드의 자동 실행에 응답하지 않아, 마지막으로 받은 $(Format-IndDate $kofiaLast) 값을 보여 줍니다."
        }
    }
}
if ($fundVals) {
    $fundItems = @(foreach ($fd in $fundDefs) {
        $vals = New-Object System.Collections.Generic.List[object]
        foreach ($x in @($fundVals[$fd.key])) { $vals.Add($x) }
        $idx = @(for ($i = 0; $i -lt $vals.Count; $i++) { if ($null -ne $vals[$i]) { $i } })
        if ($idx.Count -lt 2) { continue }
        $iL = $idx[-1]; $iP = $idx[-2]
        $lastF = [double]$vals[$iL]; $prevF = [double]$vals[$iP]
        $deltaF = $lastF - $prevF
        $amtF = "$(if ($deltaF -gt 0) { '+' })$(Format-Eok $deltaF)"
        $chgF = New-IndChange $(if ($prevF -ne 0) { ($lastF / $prevF - 1) * 100 } else { $null }) $amtF
        $nonNull = @($idx | ForEach-Object { [double]$vals[$_] })
        [PSCustomObject]@{
            key       = $fd.key
            title     = $fd.title
            tag       = $fd.tag
            say       = $fd.say
            fmt       = "eok"
            v         = $vals.ToArray()
            value     = $lastF
            valueText = Format-Eok $lastF
            unit      = ""
            chgText   = $chgF.text
            dir       = $chgF.dir
            basis     = "전일 대비"
            date      = $fundsD[$iL]
            dateText  = "$(Format-IndDate $fundsD[$iL]) 기준"
            high3y    = [bool]($lastF -ge ($nonNull | Measure-Object -Maximum).Maximum)
            low3y     = [bool]($lastF -le ($nonNull | Measure-Object -Minimum).Minimum)
        }
    })
    Write-Host "증시 자금 $($fundItems.Count)/$($fundDefs.Count)개, $($fundsD.Count)일치$(if ($fundFrom -eq 'cache') { '(저장해 둔 값)' })"
}
# 저장해 둔 값을 쓴 날은 '받지 못한 자료' 목록 대신 사유와 기준일을 적는다(아래 $fundsNote).
if ($fundItems.Count -lt $fundDefs.Count -and $fundFrom -ne "cache") { [void]$indFailed.Add("국내 증시 자금") }

# 3) 외국인 매매(네이버 증권 투자자별 매매, 최근 60거래일). 관심 종목 중 국내 개별 종목만. 수량에 그날 종가를 곱해 금액을 어림한다.
# 국내 장중에 돌면 오늘 줄은 아직 집계 중이라 뺀다.
$foreignItems = @(foreach ($t in @($tickers | Where-Object { $_.Symbol -match '^\d{6}\.K[SQ]$' })) {
    $code = $t.Symbol.Substring(0, 6)
    $stF = @($stocks | Where-Object { $_.symbol -eq $t.Symbol })[0]
    $nmF = if ($stF) { [string]$stF.name } elseif ($t.DisplayName) { [string]$t.DisplayName } else { $code }
    try {
        $resp = Invoke-IndRequest { Invoke-RestMethod -Uri "https://m.stock.naver.com/api/stock/$code/trend?pageSize=60" -Headers $indUa }
        $rowsF = @(@($resp) | Where-Object { $_ -and $_.bizdate } | Sort-Object { [string]$_.bizdate })
        if ($krIntraday) { $rowsF = @($rowsF | Where-Object { [string]$_.bizdate -ne $nowKst.ToString("yyyyMMdd") }) }
        if ($rowsF.Count -lt 6) { throw "$($rowsF.Count)일치만 왔습니다" }
        $num = { param($s) [double](([string]$s) -replace '[,+%\s]', '') }
        $dF = @(); $fAmt = @(); $oAmt = @(); $hold = @(); $fQty = @()
        foreach ($r in $rowsF) {
            $s0 = [string]$r.bizdate
            $close = & $num $r.closePrice
            $qf = & $num $r.foreignerPureBuyQuant
            $qo = & $num $r.organPureBuyQuant
            $dF += "$($s0.Substring(0, 4))-$($s0.Substring(4, 2))-$($s0.Substring(6, 2))"
            $fQty += $qf
            $fAmt += [double][math]::Round($qf * $close / 1e8)
            $oAmt += [double][math]::Round($qo * $close / 1e8)
            $hold += [double](& $num $r.foreignerHoldRatio)
        }
        # 같은 방향 연속 일수(수량 기준, 0 이면 끊김)
        $dirF = [math]::Sign($fQty[-1]); $streak = 0
        for ($i = $fQty.Count - 1; $i -ge 0 -and $dirF -ne 0 -and [math]::Sign($fQty[$i]) -eq $dirF; $i--) { $streak++ }
        $n5 = [math]::Min(5, $fAmt.Count)
        $f5 = [double](($fAmt | Select-Object -Last $n5 | Measure-Object -Sum).Sum)
        $o5 = [double](($oAmt | Select-Object -Last $n5 | Measure-Object -Sum).Sum)
        $word = { param($v) if ($v -gt 0) { "순매수" } elseif ($v -lt 0) { "순매도" } else { "" } }
        # 값은 금액만 적고 방향은 옆의 '순매수/순매도'로 말한다(부호와 말이 겹치지 않게).
        $f5Text = Format-Eok ([math]::Abs($f5))
        $chgTextF = if ($streak -ge 2) { "${streak}거래일 연속 $(& $word $dirF)" } elseif ($fAmt[-1] -ne 0) { "전일 $(& $word $fAmt[-1]) $(Format-Eok ([math]::Abs($fAmt[-1])))" } else { "" }
        $lines = @()
        if ($o5 -ne 0) { $lines += "기관은 같은 기간 $(Format-Eok ([math]::Abs($o5))) $(& $word $o5)했습니다." }
        if ($hold.Count -ge 21) {
            $hd = $hold[-1] - $hold[-21]
            # 소수 첫째 자리(공통 규칙 4 '필요 이상의 소수', 2026-12-14 표현 점검: 전에는 49.16%, 1.29%p).
            $lines += "외국인 보유율은 $($hold[-1].ToString('0.0', $indInv))%$(if ([math]::Abs($hd) -lt 0.05) { '로 20거래일 전과 거의 같습니다.' } else { "로 20거래일 전보다 $([math]::Abs($hd).ToString('0.0', $indInv))%p $(if ($hd -gt 0) { '높습니다' } else { '낮습니다' })." })"
        }
        [PSCustomObject]@{
            symbol    = $t.Symbol
            title     = "$nmF 외국인"
            tag       = ""   # '최근 5거래일 합계'는 화면에서 큰 숫자 바로 아래에 적는다(오른쪽 위 꼬리표 자리에서는 숫자의 설명으로 읽히지 않았다)
            name      = $nmF
            d         = $dF
            f         = $fAmt
            valueText = $f5Text
            f5        = $f5
            unit      = $(& $word $f5)
            chgText   = $chgTextF
            dir       = $(if ($dirF -gt 0) { "up" } elseif ($dirF -lt 0) { "down" } else { "flat" })
            basis     = ""
            streak    = $streak
            streakDir = $dirF
            lines     = @($lines)
            date      = $dF[-1]
            dateText  = "$(Format-IndDate $dF[-1]) 기준"
        }
    } catch {
        Write-Warning "$nmF 외국인 매매를 받지 못했습니다: $($_.Exception.Message)"
        [void]$indFailed.Add("$nmF 외국인 매매")
    }
})

# 4) VIX 3년. 맨 위 시장 띠도 이 값을 같이 쓴다(같은 숫자).
$vixLong = Get-StripSeries "^VIX" "5y"
$vixItem = $null
if ($vixLong -and @($vixLong.series).Count -ge 2) {
    $vCut = [datetime]::ParseExact([string]@($vixLong.dates)[-1], "yyyy-MM-dd", $indInv).AddYears(-3).ToString("yyyy-MM-dd")
    $vD = @(); $vV = @()
    for ($i = 0; $i -lt @($vixLong.dates).Count; $i++) {
        if ([string]$vixLong.dates[$i] -ge $vCut) { $vD += [string]$vixLong.dates[$i]; $vV += [double]$vixLong.series[$i] }
    }
    $vL = $vV[-1]; $vP = $vV[-2]
    $vDelta = $vL - $vP
    $chgV = New-IndChange $(if ($vP) { ($vL / $vP - 1) * 100 } else { $null }) "$(if ($vDelta -gt 0) { '+' } elseif ($vDelta -lt 0) { '−' })$([math]::Abs($vDelta).ToString('0.00', $indInv))"
    $vixItem = [PSCustomObject]@{
        key = "vix"; title = "VIX 지수"; tag = "미국 증시 불안 정도"; fmt = "idx"
        d = $vD; v = $vV; value = $vL; valueText = $vL.ToString("0.00", $indInv); unit = ""
        chgText = $chgV.text; dir = $chgV.dir; basis = "전일 대비"
        refs = @(20, 30)
        date = $vD[-1]; dateText = "$(Format-IndDate $vD[-1]) 미국 종가"
    }
} else {
    [void]$indFailed.Add("VIX")
}

# 5) 코인 공포·탐욕지수(Alternative.me, 0~100). 3년치.
$coinFgItem = $null
try {
    $cfResp = Invoke-IndRequest { Invoke-RestMethod -Uri "https://api.alternative.me/fng/?limit=1100&format=json" }
    $cfRows = @(@($cfResp.data) | Where-Object { $_ -and $_.timestamp } | Sort-Object { [long]$_.timestamp })
    if ($cfRows.Count -lt 2) { throw "$($cfRows.Count)일치만 왔습니다" }
    $cfD = @($cfRows | ForEach-Object { [DateTimeOffset]::FromUnixTimeSeconds([long]$_.timestamp).UtcDateTime.ToString("yyyy-MM-dd") })
    $cfV = @($cfRows | ForEach-Object { [double][int]$_.value })
    $clsKo = switch ([string]$cfRows[-1].value_classification) {
        "Extreme Fear"  { "극단적 공포" }
        "Fear"          { "공포" }
        "Neutral"       { "중립" }
        "Greed"         { "탐욕" }
        "Extreme Greed" { "극단적 탐욕" }
        default         { [string]$cfRows[-1].value_classification }
    }
    $cfDelta = $cfV[-1] - $cfV[-2]
    $coinFgItem = [PSCustomObject]@{
        key = "coinfg"; title = "코인 공포·탐욕지수"; tag = "비트코인 시장 심리"; fmt = "score"
        d = $cfD; v = $cfV; value = $cfV[-1]; valueText = $cfV[-1].ToString("0", $indInv); unit = $clsKo
        chgText = $(if ($cfDelta -eq 0) { "전일과 같음" } else { "$(if ($cfDelta -gt 0) { '+' } else { '−' })$([math]::Abs($cfDelta))" })
        dir = "flat"; basis = $(if ($cfDelta -eq 0) { "" } else { "전일 대비" })
        fixed = @(0, 100)
        date = $cfD[-1]; dateText = "$(Format-IndDate $cfD[-1]) 기준"
    }
} catch {
    Write-Warning "코인 공포·탐욕지수를 받지 못했습니다: $($_.Exception.Message)"
    [void]$indFailed.Add("코인 공포·탐욕지수")
}

$indFailNote = if ($indFailed.Count) {
    "이번 갱신에서 받지 못한 자료가 있습니다: $($indFailed -join ', ')." + $(if (-not $memOk -and @($memItems | Where-Object { $_.valueText }).Count) { " 메모리 가격은 지난 기록을 보여 줍니다." } else { "" })
} else { "" }
if ($fundsNote) { $indFailNote = ("$indFailNote $fundsNote").Trim() }
$indicators = [PSCustomObject]@{
    memory   = @($memItems)
    memStart = $memStart
    fundsD   = @($fundsD)
    funds    = @($fundItems)
    foreign  = @($foreignItems)
    vix      = $vixItem
    coinFg   = $coinFgItem
    failed   = @($indFailed)
    failNote = [string]$indFailNote
}
# 조사·발표일이 8일 넘게 지난 값은 화면과 메일에 며칠 전 값인지 적는다. DRAMeXchange 서버 모듈 값이 11/9 조사에서 2주째
# 멈춰 있었는데 다른 카드와 똑같이 보였다(2026-11-23 검토).
foreach ($itA in (@($indicators.memory) + @($indicators.funds) + @($indicators.foreign) + @($indicators.vix, $indicators.coinFg))) {
    if (-not $itA -or -not $itA.date) { continue }
    $ageI = ($nowKst.Date - [datetime]::ParseExact([string]$itA.date, "yyyy-MM-dd", $indInv)).Days
    $itA | Add-Member -NotePropertyName ageDays -NotePropertyValue ([int]$ageI) -Force
    # 주간 품목(서버 메모리 모듈, NAND 웨이퍼)은 출처가 조사일 뒤 약 일주일 늦게 올려, 최신 값도 8~14일 전이다. 15일 넘을 때만 오래됨으로 본다(2026-12-11).
    $lim = if ($itA.cadence -eq "week") { 15 } else { 8 }
    $itA | Add-Member -NotePropertyName stale -NotePropertyValue ([bool]($ageI -gt $lim)) -Force
}
Write-Host "관련 지표: 받지 못한 것 $($indFailed.Count)건$(if ($indFailed.Count) { " ($($indFailed -join ', '))" })"

# 간밤 미국 증시(아래)가 같은 시세를 다시 받지 않도록 받은 것을 남겨 둔다.
$stripSrc = @{}
$marketStrip = @(foreach ($d in $stripDefs) {
    $inWatch = @($stocks | Where-Object { $_.symbol -eq $d.sym })[0]
    $src = if ($inWatch) { [PSCustomObject]@{ dates = $inWatch.dates; series = $inWatch.series; gap = [string]$inWatch.d1Gap } }
        elseif ($d.sym -eq "KRW=X") { $usdKrwSeries }
        elseif ($d.sym -eq "^VIX" -and $vixLong) { $vixLong }
        else { Get-StripSeries $d.sym }
    if (-not $src -or @($src.series).Count -lt 2) { continue }
    $stripSrc[$d.sym] = $src
    $sr = @($src.series | ForEach-Object { [double]$_ })
    # ^TNX 는 예전에 금리 × 10(42.5 = 4.25%)으로 오던 때가 있었다. 20 을 넘으면 10 으로 나눠 % 로 맞춘다.
    if ($d.rate -and $sr[-1] -gt 20) { $sr = @($sr | ForEach-Object { [math]::Round($_ / 10, 3) }) }
    $ds = @($src.dates)
    $n = $sr.Count
    # 작은 그래프는 최근 1개월. 코인은 주말에도 거래하므로 개수가 아니라 날짜로 자른다.
    $cut = [datetime]::ParseExact([string]$ds[-1], "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture).AddMonths(-1).ToString("yyyy-MM-dd")
    $k = $n - 1
    while ($k -gt 0 -and [string]$ds[$k - 1] -ge $cut) { $k-- }
    $k = [math]::Max(0, $k - 1)
    [PSCustomObject]@{
        symbol = $d.sym
        name   = $d.name
        dp     = [int]$d.dp
        prefix = [string]$d.prefix
        suffix = [string]$d.suffix
        last   = $sr[$n - 1]
        chg    = [math]::Round($sr[$n - 1] - $sr[$n - 2], 2)
        d1     = [math]::Round(($sr[$n - 1] / $sr[$n - 2] - 1) * 100, 2)
        date   = [string]$ds[-1]
        spark  = @($sr[$k..($n - 1)])
        card   = [bool]$inWatch
        rate   = [bool]$d.rate
        bp     = if ($d.rate) { [math]::Round(($sr[$n - 1] - $sr[$n - 2]) * 100, 1) } else { $null }
        # [string] 으로 감싼다. 누락이 없을 때 함수가 아무것도 내보내지 않으면 JSON 에 {} 로 들어가 화면 스크립트가 '누락 있음'으로 읽고 멈췄다.
        gap    = [string]$(if ($inWatch) { $inWatch.d1Gap } else { $g0 = Get-MissedDay $ds (Get-MarketOf $d.sym ""); if ($g0) { $g0 } else { $src.gap } })
    }
})
Write-Host "시장 띠 $($marketStrip.Count)/$($stripDefs.Count)개"
# 간밤 미국 증시(2026-12-12 요청): 메일이 나가는 아침에는 전날 미국 장이 끝나 있다. 3대 지수 등락과 크게 움직인 지표(숫자)에
# 국내 언론의 뉴욕증시 마감 기사 제목(Google 뉴스)을 붙여, 그날 왜 움직였는지를 기사의 말로 보여 준다.
# 이유를 이 스크립트가 짓지 않는다. 기사 제목을 그대로 옮기고, 제목에 적힌 지수 방향·숫자가 실제 등락과 어긋나면
# 지난 장 기사로 보고 뺀다(12/12 아침 검색 결과에 며칠 전 '뉴욕증시 3% 급락' 기사가 섞여 있었다).
# 기사를 받지 못하거나 맞는 기사가 없으면 숫자만 적고 그렇다고 밝힌다.
function Get-UsWrapCheck {
    # 제목이 실제 등락과 맞으면 빈 문자열, 어긋나면 이유를 돌려준다. $d1Of: 기호 → 그날 등락률(%).
    param([string]$title, [hashtable]$d1Of)
    $upW = '상승|올라|오른|반등|강세|급등|↑|껑충|뛰어|뛴'
    $dnW = '하락|내려|내린|떨어|급락|약세|↓|폭락|밀려|미끄러'
    foreach ($m in [regex]::Matches($title, "(나스닥|S&P\s?500|S&P|에스앤피|다우)(?:존스)?(?:\s?지수)?\s*(?:는|은|도|가|이|만)?\s*(?:(\d+(?:\.\d+)?)\s*%\s*)?(?:대\s*)?($upW|$dnW)")) {
        $nm = $m.Groups[1].Value -replace '\s', ''
        $sym = if ($nm -like "나스닥*") { "^IXIC" } elseif ($nm -like "다우*") { "^DJI" } else { "^GSPC" }
        if (-not $d1Of.ContainsKey($sym)) { continue }
        $act = [double]$d1Of[$sym]
        $up = $m.Groups[3].Value -match "^($upW)$"
        if ([math]::Abs($act) -ge 0.15 -and (($act -gt 0) -ne $up)) { return "$nm 방향이 실제와 반대" }
        if ($m.Groups[2].Success) {
            $num = [double]$m.Groups[2].Value
            if ([math]::Abs($num - [math]::Abs($act)) -gt [math]::Max(0.6, 0.35 * [math]::Abs($act))) { return "$nm $num% 가 실제($([math]::Round($act, 2))%)와 다름" }
        }
    }
    $vals = @($d1Of.Values | ForEach-Object { [double]$_ })
    # '뉴욕증시, … 3% 안팎 급락'처럼 시장 전체 숫자를 적은 제목은 그 크기·방향으로 움직인 지수가 하나는 있어야 한다.
    $g = [regex]::Match($title, '(?:뉴욕\s?증시|3대\s?지수|미\s?증시|美\s?증시|미국\s?증시)\s*,?\s*(?:[^…\d%]{0,25}?(?:에|속|로)\s+)?(\d+(?:\.\d+)?)\s*%\s*(?:안팎|대|넘게|이상)?\s*(급락|하락|폭락|급등|상승|폭등)')
    if ($g.Success) {
        $num = [double]$g.Groups[1].Value; $up = $g.Groups[2].Value -match '급등|상승|폭등'
        $near = @($vals | Where-Object { (($_ -gt 0) -eq $up) -and [math]::Abs([math]::Abs($_) - $num) -le [math]::Max(0.8, 0.4 * $num) }).Count
        if (-not $near) { return "시장 전체 $num% 가 실제와 다름" }
    }
    if ($vals.Count -ge 3) {
        $allUp = @($vals | Where-Object { $_ -ge 0.15 }).Count -eq $vals.Count
        $allDn = @($vals | Where-Object { $_ -le -0.15 }).Count -eq $vals.Count
        $anyUp = @($vals | Where-Object { $_ -ge 0.15 }).Count -gt 0
        $anyDn = @($vals | Where-Object { $_ -le -0.15 }).Count -gt 0
        if ($title -match '일제히\s*(상승|올라|반등|강세|급등)|3대\s?지수\s*(모두\s*)?(상승|올라|급등)' -and $anyDn) { return "'모두 상승'이 실제와 다름" }
        if ($title -match '일제히\s*(하락|내려|급락|약세)|3대\s?지수\s*(모두\s*)?(하락|내려|급락)' -and $anyUp) { return "'모두 하락'이 실제와 다름" }
        if ($title -match '(상승|강세|반등)\s*마감' -and $allDn) { return "'상승 마감'이 실제와 반대" }
        if ($title -match '(하락|약세)\s*마감' -and $allUp) { return "'하락 마감'이 실제와 반대" }
        if ($title -match '혼조' -and ($allUp -or $allDn) -and -not @($vals | Where-Object { [math]::Abs($_) -lt 0.3 }).Count) { return "'혼조'가 실제와 다름" }
    }
    ""
}
function Get-UsWrapPctText {
    # 등락률 글자: 소수 첫째 자리, 10% 이상은 정수, 소수 첫째 자리로 0 이면 보합(Format-Pct1 과 같은 규칙).
    param([double]$v)
    if ([math]::Round($v, 1) -eq 0) { return "보합" }
    $a = [math]::Abs($v)
    $t = if ($a -ge 9.95) { [math]::Round($a).ToString("0", [Globalization.CultureInfo]::InvariantCulture) } else { $a.ToString("0.0", [Globalization.CultureInfo]::InvariantCulture) }
    "$(if ($v -gt 0) { '+' } else { '−' })$t%"
}
function Get-UsSpyWeights {
    # S&P 500 비중 상위 종목. SPY(S&P 500 추종 ETF)를 운용하는 State Street 가 매일 올리는 보유 종목 엑셀(xlsx)을 받아 읽는다.
    # 알파벳은 A주(GOOGL)·C주(GOOG)를 합친다. 받지 못하면 $null(대형주 등락 칸을 그리지 않음).
    param([int]$top = 10)
    $tmp = [IO.Path]::GetTempFileName()
    try {
        Invoke-WebRequest -Uri "https://www.ssga.com/us/en/intermediary/library-content/products/fund-data/etfs/us/holdings-daily-us-en-spy.xlsx" -Headers $headers -UseBasicParsing -TimeoutSec 30 -OutFile $tmp
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($tmp)
        try {
            $readEntry = { param($n) $e = $zip.GetEntry($n); if (-not $e) { return "" }; $rd = New-Object IO.StreamReader($e.Open()); try { $rd.ReadToEnd() } finally { $rd.Close() } }
            $ssXml = & $readEntry "xl/sharedStrings.xml"
            $shXml = & $readEntry "xl/worksheets/sheet1.xml"
        } finally { $zip.Dispose() }
        $ss = @([regex]::Matches($ssXml, '<si>(.*?)</si>', 'Singleline') | ForEach-Object { (@([regex]::Matches($_.Groups[1].Value, '<t[^>]*>(.*?)</t>', 'Singleline') | ForEach-Object { $_.Groups[1].Value }) -join '') })
        $cellOf = {
            param([string]$row, [string]$col)
            $m = [regex]::Match($row, "<c r=""$col\d+""([^>]*)>(?:<f>[^<]*</f>)?<v>([^<]*)</v>")
            if (-not $m.Success) { return $null }
            if ($m.Groups[1].Value -match 't="s"') { [System.Net.WebUtility]::HtmlDecode([string]$ss[[int]$m.Groups[2].Value]) } else { $m.Groups[2].Value }
        }
        $asOf = ""; $wt = @{}
        foreach ($rm in [regex]::Matches($shXml, '<row[^>]*>(.*?)</row>', 'Singleline')) {
            $row = $rm.Groups[1].Value
            if (-not $asOf -and [string](& $cellOf $row "A") -eq "Holdings:") {
                if ([string](& $cellOf $row "B") -match '(\d{1,2}-[A-Za-z]{3}-\d{4})') { $asOf = [datetime]::ParseExact($matches[1], "d-MMM-yyyy", [Globalization.CultureInfo]::InvariantCulture).ToString("yyyy-MM-dd") }
                continue
            }
            $tk = [string](& $cellOf $row "B"); $w0 = [string](& $cellOf $row "E")
            $wv = 0.0
            if (-not $tk -or $tk -eq "Ticker" -or $tk -eq "-" -or -not [double]::TryParse($w0, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$wv)) { continue }
            $key = if ($tk -eq "GOOG") { "GOOGL" } else { $tk }
            $wt[$key] = [double]$wt[$key] + $wv
        }
        if ($wt.Count -lt 100) { throw "보유 종목이 $($wt.Count)개뿐입니다" }
        [PSCustomObject]@{ asOf = $asOf; rows = @($wt.GetEnumerator() | Sort-Object { [double]$_.Value } -Descending | Select-Object -First $top | ForEach-Object { [PSCustomObject]@{ tk = [string]$_.Key; w = [double]$_.Value } }) }
    } catch {
        Write-Warning "간밤 미국 증시: SPY 보유 비중을 받지 못했습니다: $($_.Exception.Message)"
        $null
    } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
# 대형주 한글 이름(국내 언론 표기). 없으면 티커를 쓴다.
$usKoName = @{ AAPL = "애플"; MSFT = "마이크로소프트"; NVDA = "엔비디아"; AMZN = "아마존"; GOOGL = "알파벳"; META = "메타"; AVGO = "브로드컴"; TSLA = "테슬라"
    "BRK.B" = "버크셔 해서웨이"; JPM = "JP모건"; LLY = "일라이 릴리"; V = "비자"; MA = "마스터카드"; WMT = "월마트"; ORCL = "오라클"; XOM = "엑슨모빌"
    NFLX = "넷플릭스"; COST = "코스트코"; PLTR = "팔란티어"; JNJ = "존슨앤드존슨"; UNH = "유나이티드헬스"; HD = "홈디포"; PG = "P&G"; AMD = "AMD"
    ABBV = "애브비"; BAC = "뱅크오브아메리카"; MU = "마이크론"; CRM = "세일즈포스"; KO = "코카콜라"; CVX = "셰브론"; CSCO = "시스코"; GE = "GE" }
$usNight = $null
try {
    $nyTz = $null
    foreach ($tzId in @("America/New_York", "Eastern Standard Time")) { try { $nyTz = [TimeZoneInfo]::FindSystemTimeZoneById($tzId); break } catch {} }
    if (-not $nyTz) { throw "뉴욕 시간대를 찾지 못했습니다" }
    $ivc = [Globalization.CultureInfo]::InvariantCulture
    # 뉴욕 정규장은 현지 16:00 에 끝난다(서머타임이면 한국 05:00, 아니면 06:00).
    $closeUtcOf = { param([string]$d) [TimeZoneInfo]::ConvertTimeToUtc([datetime]::ParseExact("$d 16:00", "yyyy-MM-dd HH:mm", $ivc), $nyTz) }
    $usDefs = @(
        @{ sym = "^IXIC"; name = "나스닥" }, @{ sym = "^GSPC"; name = "S&P 500" }, @{ sym = "^DJI"; name = "다우" },
        @{ sym = "^SOX"; name = "필라델피아 반도체지수"; kind = "pct"; th = 2 },
        @{ sym = "CL=F"; name = "WTI 유가"; kind = "pct"; th = 3 },
        @{ sym = "^TNX"; name = "미국 10년물 금리"; kind = "bp"; th = 8 },
        @{ sym = "^VIX"; name = "VIX"; kind = "pct"; th = 15 },
        @{ sym = "DX-Y.NYB"; name = "달러인덱스"; kind = "pct"; th = 0.7 },
        @{ sym = "GC=F"; name = "금"; kind = "pct"; th = 2 })
    $usSer = @{}
    foreach ($u in $usDefs) {
        $w = @($stocks | Where-Object { $_.symbol -eq $u.sym })[0]
        # 시장 띠에서 이미 받은 것(^SOX, ^TNX, DX-Y.NYB)은 다시 받지 않는다.
        # 다우는 평소 하루 변동폭(1년)을 재려고 2년 치를 받는다.
        $src = if ($w) { [PSCustomObject]@{ dates = $w.dates; series = $w.series; gap = [string]$w.d1Gap } } elseif ($stripSrc.ContainsKey($u.sym)) { $stripSrc[$u.sym] } else { Get-StripSeries $u.sym $(if ($u.sym -eq "^DJI") { "2y" } else { "1mo" }) }
        if ($src -and @($src.series).Count -ge 2) { $usSer[$u.sym] = $src }
    }
    if (-not $usSer["^GSPC"]) { throw "S&P 500 시세가 없습니다" }
    # 그날 = S&P 500 의 마지막 봉. 미국 장중에 돈 실행이면(예약이 밀려 한국 밤에 돈 경우) 아직 끝나지 않은 봉이라 그 앞 봉을 쓴다.
    $gd = @($usSer["^GSPC"].dates | ForEach-Object { [string]$_ })
    $nowUtc = (Get-Date).ToUniversalTime()
    $si = $gd.Count - 1
    if ($nowUtc -lt (& $closeUtcOf $gd[$si]).AddMinutes(15)) { $si-- }
    if ($si -lt 1) { throw "끝난 거래일이 없습니다" }
    $usSession = $gd[$si]
    $closeUtc = & $closeUtcOf $usSession
    $chgOf = {
        param($src, [string]$day, [bool]$rate)
        $ds = @($src.dates | ForEach-Object { [string]$_ }); $sr = @($src.series | ForEach-Object { [double]$_ })
        $i = [array]::LastIndexOf($ds, $day)
        # 그날 봉이 없으면(휴장이 다른 시장, 시세 누락) 쓰지 않는다. 다른 날 등락을 그날 것처럼 적지 않기 위해서다.
        if ($i -lt 1) { return $null }
        # 앞 거래일 봉이 빠졌는데 채우지 못했으면(gap) 이틀 치 변화라 쓰지 않는다(2026-12-24).
        $g0 = [string]$src.gap
        if ($g0 -and $g0 -gt [string]$ds[$i - 1] -and $g0 -lt $day) { return $null }
        $a = $sr[$i - 1]; $b = $sr[$i]
        if ($rate -and $b -gt 20) { $a /= 10; $b /= 10 }
        if ($a -eq 0) { return $null }
        [PSCustomObject]@{ d1 = [math]::Round(($b / $a - 1) * 100, 2); bp = [math]::Round(($b - $a) * 100, 1) }
    }
    # 평소 하루 변동폭: 그날 앞 1년(250거래일) 하루 등락률의 표준편차. 그날 움직임이 그 몇 배였는지(x) 적는다.
    $sigOf = {
        param($src, [string]$day)
        $ds = @($src.dates | ForEach-Object { [string]$_ }); $sr = @($src.series | ForEach-Object { [double]$_ })
        $i = [array]::LastIndexOf($ds, $day)
        if ($i -lt 120) { return $null }
        $rs = @(for ($j = [math]::Max(1, $i - 250); $j -lt $i; $j++) { if ($sr[$j - 1]) { ($sr[$j] / $sr[$j - 1] - 1) * 100 } })
        $mu = ($rs | Measure-Object -Average).Average
        [math]::Sqrt((($rs | ForEach-Object { ($_ - $mu) * ($_ - $mu) }) | Measure-Object -Sum).Sum / ($rs.Count - 1))
    }
    $usGapped = New-Object System.Collections.ArrayList
    $usIdx = @(foreach ($u in $usDefs[0..2]) {
        if (-not $usSer[$u.sym]) { continue }
        $c = & $chgOf $usSer[$u.sym] $usSession $false
        if (-not $c) { if ($usSer[$u.sym].gap) { [void]$usGapped.Add($u.name); $usGapDay = [string]$usSer[$u.sym].gap }; continue }
        $sg = & $sigOf $usSer[$u.sym] $usSession
        [PSCustomObject]@{ sym = $u.sym; name = $u.name; d1 = $c.d1; t = (Get-UsWrapPctText $c.d1)
            sd = $(if ($sg) { [math]::Round($sg, 2) } else { $null }); x = $(if ($sg) { [math]::Round([math]::Abs($c.d1) / $sg, 1) } else { $null }) }
    })
    $d1Of = @{}
    foreach ($x in $usIdx) { $d1Of[$x.sym] = [double]$x.d1 }
    $usMv = @(foreach ($u in $usDefs[3..($usDefs.Count - 1)]) {
        if (-not $usSer[$u.sym]) { continue }
        $c = & $chgOf $usSer[$u.sym] $usSession ($u.kind -eq "bp")
        if (-not $c) { continue }
        $v = if ($u.kind -eq "bp") { $c.bp } else { $c.d1 }
        if ([math]::Abs($v) -lt $u.th) { continue }
        $t = if ($u.kind -eq "bp") { "$(if ($v -gt 0) { '+' } else { '−' })$([math]::Round([math]::Abs($v)).ToString('0', $ivc))bp" } else { Get-UsWrapPctText $v }
        [PSCustomObject]@{ name = $u.name; v = $v; t = $t }
    })
    $nUpI = @($usIdx | Where-Object { [math]::Round([double]$_.d1, 1) -gt 0 }).Count
    $nDnI = @($usIdx | Where-Object { [math]::Round([double]$_.d1, 1) -lt 0 }).Count
    $usState = if (-not $usIdx.Count) { "" } elseif ($nUpI -eq $usIdx.Count) { "3대 지수 모두 상승" } elseif ($nDnI -eq $usIdx.Count) { "3대 지수 모두 하락" } elseif ($nUpI -and $nDnI) { "혼조" } elseif ($nUpI) { "대체로 상승" } elseif ($nDnI) { "대체로 하락" } else { "보합" }
    if ($usIdx.Count -lt 3 -and $usState -like "3대*") { $usState = if ($nUpI) { "상승" } else { "하락" } }

    # ---- 고도화(2026-12-12 두 번째 요청 "좀 더 상세히 … 대시보드나 AI 로직으로 분석") -----------------------------
    # 업종, 대형주 등락, 시장 폭, 같이 본 시장, 그날 일정을 계산하고 사실 문장($usFacts)으로 정리한다. AI 요약이 없을 때 화면·메일은
    # 이 문장을 보여 주고, AI 요약을 쓸 때는 이 숫자들만 근거로 준다.
    $usSec = @(); $usTop = $null; $usBreadth = $null; $usCross = @(); $usEvents = New-Object System.Collections.ArrayList; $usFacts = New-Object System.Collections.ArrayList; $usBrief = New-Object System.Collections.ArrayList
    try {
    $serOf = {
        param([string]$sym, [string]$range = "1mo")
        if ($usSer.ContainsKey($sym)) { return $usSer[$sym] }
        $w = @($stocks | Where-Object { $_.symbol -eq $sym })[0]
        $src = if ($w) { [PSCustomObject]@{ dates = $w.dates; series = $w.series; gap = [string]$w.d1Gap } } elseif ($stripSrc.ContainsKey($sym)) { $stripSrc[$sym] } else { Get-StripSeries $sym $range }
        if ($src -and @($src.series).Count -ge 2) { $usSer[$sym] = $src; return $src }
        $null
    }
    # 업종: S&P 500 업종별 ETF(SPDR 11개). 이름은 GICS 업종 한글 이름.
    $secDefs = @(@{ sym = "XLK"; name = "정보기술" }, @{ sym = "XLC"; name = "커뮤니케이션 서비스" }, @{ sym = "XLY"; name = "경기소비재" },
        @{ sym = "XLF"; name = "금융" }, @{ sym = "XLV"; name = "헬스케어" }, @{ sym = "XLI"; name = "산업재" }, @{ sym = "XLE"; name = "에너지" },
        @{ sym = "XLB"; name = "소재" }, @{ sym = "XLU"; name = "유틸리티" }, @{ sym = "XLRE"; name = "부동산" }, @{ sym = "XLP"; name = "필수소비재" })
    $secRows = @(foreach ($u in $secDefs) {
        $src = & $serOf $u.sym
        if (-not $src) { continue }
        $c = & $chgOf $src $usSession $false
        if ($c) { [PSCustomObject]@{ sym = $u.sym; name = $u.name; d1 = $c.d1; t = (Get-UsWrapPctText $c.d1) } }
    })
    $usSec = @($secRows | Sort-Object { [double]$_.d1 } -Descending)
    # 대형주 등락: S&P 500 비중 상위 10개(미국 시가총액 상위 종목, 비중은 SPY 보유 비중으로 하루 이틀 전 기준)의 그날 등락률.
    # 종목은 자기 등락률로만 말한다. 지수 기여도(비중 × 등락률, %p)는 2026-12-14 사용자 요청으로 뺐다: 'S&P 500 을 가장 크게 끌어올린
    # 브로드컴 +0.22%p'를 브로드컴이 오른 폭으로 읽어, 같은 날 필라델피아 반도체지수 +4.2% 와 어긋나 보였다(브로드컴 자체는 +8.7%).
    # 반도체 종목(semi)은 필라델피아 반도체지수와 이어 말할 때 쓴다.
    $usTop = $null
    $usSemi = @("NVDA", "AVGO", "AMD", "MU", "QCOM", "TXN", "INTC", "AMAT", "LRCX", "KLAC", "ADI", "MRVL")
    $wts = Get-UsSpyWeights 10
    if ($wts) {
        $topRows = @(foreach ($h in $wts.rows) {
            $src = & $serOf ($h.tk -replace '\.', '-')
            if (-not $src) { continue }
            $c = & $chgOf $src $usSession $false
            if (-not $c) { continue }
            [PSCustomObject]@{ sym = $h.tk; name = $(if ($usKoName[$h.tk]) { $usKoName[$h.tk] } else { $h.tk }); w = [math]::Round($h.w, 2); d1 = $c.d1; t = (Get-UsWrapPctText $c.d1); semi = [bool]($usSemi -contains $h.tk) }
        })
        if ($topRows.Count -ge 5) {
            $usTop = [PSCustomObject]@{ asOf = $wts.asOf; n = $topRows.Count
                nUp = @($topRows | Where-Object { [math]::Round([double]$_.d1, 1) -gt 0 }).Count
                rows = @($topRows | Sort-Object { [double]$_.d1 } -Descending) }
        }
    }
    # 시장 폭: 시가총액 가중 S&P 500 과 동일가중 S&P 500(RSP), 중소형주 러셀 2000 을 견준다. 차이가 0.4%p 이상일 때만 한쪽이 강했다고 적는다.
    $usBreadth = $null
    $rspS = & $serOf "RSP"; $rutS = & $serOf "^RUT"
    $rspC = if ($rspS) { & $chgOf $rspS $usSession $false } else { $null }
    $rutC = if ($rutS) { & $chgOf $rutS $usSession $false } else { $null }
    if ($rspC -and $d1Of.ContainsKey("^GSPC")) {
        $gapB = [double]$d1Of["^GSPC"] - [double]$rspC.d1
        $bText = if ($gapB -ge 0.4) { "시가총액이 큰 종목이 나머지 종목보다 강했습니다." } elseif ($gapB -le -0.4) { "시가총액이 큰 종목보다 나머지 종목이 강했습니다." } else { "큰 종목과 나머지 종목이 비슷하게 움직였습니다." }
        $usBreadth = [PSCustomObject]@{ spxT = (Get-UsWrapPctText $d1Of["^GSPC"]); rsp = $rspC.d1; rspT = (Get-UsWrapPctText $rspC.d1)
            rut = $(if ($rutC) { $rutC.d1 } else { $null }); rutT = $(if ($rutC) { Get-UsWrapPctText $rutC.d1 } else { "" }); text = $bText }
    }
    # 같이 본 시장: 반도체 지수, 금리, 달러, 유가, 금, VIX. 그날 값과 변화. 기준을 넘은 것(big)은 '크게 움직인 지표'(movers)와 같다.
    # 화면·메일은 movers 줄을 따로 두지 않고 이 줄에서 big 을 굵게 보인다(같은 숫자를 두 번 적지 않기 위해).
    $usCross = @(foreach ($sym0 in @("^SOX", "^TNX", "DX-Y.NYB", "CL=F", "GC=F", "^VIX")) {
        $u = @($usDefs | Where-Object { $_.sym -eq $sym0 })[0]
        $src = $usSer[$u.sym]
        if (-not $src) { continue }
        $c = & $chgOf $src $usSession ($u.kind -eq "bp")
        if (-not $c) { continue }
        $iL = [array]::LastIndexOf(@($src.dates | ForEach-Object { [string]$_ }), $usSession)
        $lvRaw = [double]@($src.series)[$iL]
        $lv = switch ($u.sym) {
            "^TNX" { $tv = if ($lvRaw -gt 20) { $lvRaw / 10 } else { $lvRaw }; $tv.ToString('0.00', $ivc) + '%' }
            "CL=F" { '$' + $lvRaw.ToString('0.0', $ivc) }
            "GC=F" { '$' + $lvRaw.ToString('#,0', $ivc) }
            "^SOX" { $lvRaw.ToString('#,0', $ivc) }
            default { $lvRaw.ToString('0.0', $ivc) }
        }
        $v = if ($u.kind -eq "bp") { $c.bp } else { $c.d1 }
        $t = if ($u.kind -eq "bp") { if ([math]::Round($v) -eq 0) { "보합" } else { "$(if ($v -gt 0) { '+' } else { '−' })$([math]::Round([math]::Abs($v)).ToString('0', $ivc))bp" } } else { Get-UsWrapPctText $v }
        [PSCustomObject]@{ name = $u.name; lv = $lv; v = $v; t = $t; big = [bool]([math]::Abs($v) -ge $u.th) }
    })
    # 그날 일정: 시장 일정(market-calendar.json)의 미국 일정과 관심 종목 실적 발표(그날 또는 앞 거래일, 장 마감 뒤 발표면 다음 날 반영).
    $prevSession = $gd[$si - 1]
    try {
        $calU = Get-Content -Raw -Encoding UTF8 (Join-Path $root "market-calendar.json") | ConvertFrom-Json
        foreach ($e in @($calU.events | Where-Object { [string]$_.date -eq $usSession -and [string]$_.market -match '미국' })) { [void]$usEvents.Add([string]$e.title) }
    } catch { Write-Warning "간밤 미국 증시: 시장 일정을 읽지 못했습니다: $($_.Exception.Message)" }
    try {
        $ecU = Get-Content -Raw -Encoding UTF8 (Join-Path $root "earnings-cache.json") | ConvertFrom-Json
        foreach ($p in $ecU.PSObject.Properties) {
            if ($p.Name -match '\.K[SQ]$') { continue }
            $eds = @(@($p.Value.past) + @($p.Value.data.date) | Where-Object { $_ } | ForEach-Object { [string]$_ } | Where-Object { $_ -eq $usSession -or $_ -eq $prevSession } | Sort-Object -Unique)
            if (-not $eds.Count) { continue }
            $nm = @($stocks | Where-Object { $_.symbol -eq $p.Name })[0]
            $nmT = if ($nm) { [string]$nm.name } elseif ($usKoName[$p.Name]) { $usKoName[$p.Name] } else { $p.Name }
            $ed = [datetime]::ParseExact($eds[-1], "yyyy-MM-dd", $ivc)
            [void]$usEvents.Add("$nmT 실적 발표 $($ed.Month)/$($ed.Day)($("일월화수목금토"[[int]$ed.DayOfWeek]))")
        }
    } catch { Write-Warning "간밤 미국 증시: 실적 발표일 저장값을 읽지 못했습니다: $($_.Exception.Message)" }
    # 사실 문장: 계산한 숫자를 정해진 틀로 옮긴 것. AI 요약이 없을 때 화면·메일이 보여 주고, AI 요약의 근거로 쓴다.
    $stateSent = @{ "3대 지수 모두 상승" = "3대 지수가 모두 올랐습니다."; "3대 지수 모두 하락" = "3대 지수가 모두 내렸습니다."; "혼조" = "3대 지수는 혼조로 마감했습니다."
        "대체로 상승" = "3대 지수는 대체로 올랐습니다."; "대체로 하락" = "3대 지수는 대체로 내렸습니다."; "보합" = "3대 지수는 보합으로 마감했습니다."; "상승" = "지수는 올랐습니다."; "하락" = "지수는 내렸습니다." }
    if ($usIdx.Count) {
        [void]$usFacts.Add("$($stateSent[$usState]) $((@($usIdx | ForEach-Object { "$($_.name) $($_.t)" }) -join ', '))입니다.")
        foreach ($x in @($usIdx | Where-Object { $_.x -ge 1.5 })) { [void]$usFacts.Add("$($x.name) 움직임은 평소 하루 변동폭의 $(([double]$x.x).ToString('0.0', $ivc))배였습니다.") }
    }
    if ($usSec.Count -ge 5) {
        $nSecUp = @($usSec | Where-Object { [math]::Round([double]$_.d1, 1) -gt 0 }).Count
        [void]$usFacts.Add("$($usSec.Count)개 업종 중 $($nSecUp)개가 올랐습니다. 가장 강한 업종은 $($usSec[0].name) $($usSec[0].t), 가장 약한 업종은 $($usSec[-1].name) $($usSec[-1].t)였습니다.")
    }
    # 대형주와 반도체(2026-12-14 사용자 요청 '브로드컴이 많이 올랐고 그 영향으로 필라델피아 반도체지수도 많이 올랐다처럼 단순하게').
    # 종목은 자기 등락률로, 지수는 이름을 붙여 말한다. 2% 넘게 움직인 대형주만 '크게'로 적는다. 반도체 지수는 30개 종목을 담고 있어
    # 한 종목 때문에 움직였다고 쓰지 않고 'OO 등 반도체주가 강해'로 쓴다. 조사가 필요 없는 틀로 쓴다(Get-Josa 는 이 뒤에 불러온다).
    $capSent = ""; $semiSent = ""; $semiBrief = ""
    if ($usTop) {
        $bigUp = @($usTop.rows | Where-Object { [double]$_.d1 -ge 2 } | Select-Object -First 3)
        $bigDn = @($usTop.rows | Where-Object { [double]$_.d1 -le -2 } | Sort-Object { [double]$_.d1 } | Select-Object -First 3)
        $capJoin = { param($rs) (@($rs | ForEach-Object { "$($_.name) $($_.t)" })) -join ", " }
        $capSent = if ($bigUp.Count -and $bigDn.Count) { "미국 시가총액 상위 $($usTop.n)개 종목 가운데 크게 오른 종목은 $(& $capJoin $bigUp), 크게 내린 종목은 $(& $capJoin $bigDn)였습니다." }
            elseif ($bigUp.Count) { "미국 시가총액 상위 $($usTop.n)개 종목 가운데 크게 오른 종목은 $(& $capJoin $bigUp)였습니다." }
            elseif ($bigDn.Count) { "미국 시가총액 상위 $($usTop.n)개 종목 가운데 크게 내린 종목은 $(& $capJoin $bigDn)였습니다." }
            else { "미국 시가총액 상위 $($usTop.n)개 종목은 모두 2% 안에서 움직였습니다." }
        $soxC = @($usCross | Where-Object { $_.name -eq "필라델피아 반도체지수" })[0]
        if ($soxC -and $soxC.big) {
            $soxSg = [math]::Sign([double]$soxC.v)
            $semiLead = @($usTop.rows | Where-Object { $_.semi -and [math]::Sign([double]$_.d1) -eq $soxSg -and [math]::Abs([double]$_.d1) -ge 2 } |
                Sort-Object { [math]::Abs([double]$_.d1) } -Descending)[0]
            if ($semiLead) {
                $semiMood = if ($soxSg -gt 0) { "강해" } else { "약해" }
                $semiVerb = if ($soxSg -gt 0) { "올랐습니다" } else { "내렸습니다" }
                $semiSent = "$($semiLead.name) 등 반도체주가 $semiMood 필라델피아 반도체지수가 $([string]$soxC.t -replace '^[+−]', '') $semiVerb."
                # 짧은 요약은 바로 위 '크게 움직인 지표' 줄에 반도체 지수 숫자가 있어 숫자 없이 잇는다.
                $semiBrief = "$($semiLead.name) 등 반도체주가 $semiMood 필라델피아 반도체지수도 크게 $semiVerb."
            }
        }
        [void]$usFacts.Add($capSent)
        if ($semiSent) { [void]$usFacts.Add($semiSent) }
    }
    if ($usBreadth) { [void]$usFacts.Add("동일가중 S&P 500 지수는 $($usBreadth.rspT)$(if ($usBreadth.rutT) { ", 러셀 2000 지수는 $($usBreadth.rutT)" })였습니다. $($usBreadth.text)") }
    if ($usMv.Count) { [void]$usFacts.Add("크게 움직인 지표는 $((@($usMv | ForEach-Object { "$($_.name) $($_.t)" }) -join ', '))였습니다.") }
    if ($usEvents.Count) { [void]$usFacts.Add("그날 일정: $(@($usEvents) -join ', ').") }
    # 짧은 요약(brief): AI 요약이 없을 때 화면·메일이 보여 주는 2~5문장. 지수 줄·크게 움직인 지표 줄과 겹치는 문장은 뺀다.
    foreach ($x in @($usIdx | Where-Object { $_.x -ge 1.5 })) { [void]$usBrief.Add("$($x.name) 움직임은 평소 하루 변동폭의 $(([double]$x.x).ToString('0.0', $ivc))배였습니다.") }
    if ($usSec.Count -ge 5) { [void]$usBrief.Add("$($usSec.Count)개 업종 중 $($nSecUp)개가 올랐습니다. 가장 강한 업종은 $($usSec[0].name) $($usSec[0].t), 가장 약한 업종은 $($usSec[-1].name) $($usSec[-1].t)였습니다.") }
    if ($capSent) { [void]$usBrief.Add($capSent) }
    if ($semiBrief) { [void]$usBrief.Add($semiBrief) }
    if ($usBreadth) { [void]$usBrief.Add([string]$usBreadth.text) }
    } catch { Write-Warning "간밤 미국 증시 분석 일부를 만들지 못했습니다: $($_.Exception.Message)" }
    Write-Host "간밤 미국 증시 분석: 업종 $($usSec.Count)/11, 대형주 $(if ($usTop) { "$($usTop.n)개(SPY $($usTop.asOf))" } else { '없음' }), 시장 폭 $(if ($usBreadth) { '있음' } else { '없음' }), 같이 본 시장 $($usCross.Count)개, 일정 $($usEvents.Count)건"

    # 마감 기사 제목. 장이 끝난 뒤 하루 남짓(26시간) 안에 나온 국내 기사만 본다. 검색 기간은 장 마감부터 지금까지를 덮는 최소 일수다.
    # 'when:1d' 로도 100건(한 번에 오는 최대)이 차서, 기간을 넓히면 관련도순으로 새 기사가 밀린다.
    $hrs = ($nowUtc - $closeUtc).TotalHours
    $wDays = [math]::Min(3, [math]::Max(1, [math]::Ceiling(($hrs + 1) / 24)))
    $wrapEnd = $closeUtc.AddHours(26)
    $raw = @{}
    $fetchOk = 0
    foreach ($q in @("뉴욕증시 마감", "뉴욕증시")) {
        $uri = Get-NewsUri -query $q -lang "ko" -withinDays $wDays
        $content = $null
        for ($try = 1; $try -le 3 -and -not $content; $try++) {
            try { $content = (Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing -TimeoutSec 25).Content }
            catch {
                $st = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
                if (($st -ne 503 -and $st -ne 429) -or $try -eq 3) { Write-Warning "간밤 미국 증시: '$q' 검색 결과를 받지 못했습니다(HTTP $st): $($_.Exception.Message)"; break }
                Start-Sleep -Seconds ($try * 4)
            }
        }
        if (-not $content) { continue }
        try { [xml]$rss = $content } catch { Write-Warning "간밤 미국 증시: '$q' 검색 결과를 읽지 못했습니다: $($_.Exception.Message)"; continue }
        $fetchOk++
        foreach ($it in @($rss.rss.channel.item)) {
            $src = [string]$(if ($it.source -is [Xml.XmlElement]) { $it.source.InnerText } else { $it.source })
            $title = [string]$it.title
            if ($src -and $title.EndsWith(" - $src")) { $title = $title.Substring(0, $title.Length - $src.Length - 3).Trim() }
            elseif ($title -match '^(.*) - ([^-]{1,40})$') { $title = $matches[1].Trim(); if (-not $src) { $src = $matches[2].Trim() } }
            $pub = $null
            try { $pub = [DateTimeOffset]::Parse([string]$it.pubDate, $ivc).UtcDateTime } catch { continue }
            if ($pub -lt $closeUtc.AddMinutes(-10) -or $pub -gt $wrapEnd -or $pub -gt $nowUtc.AddMinutes(5)) { continue }
            $key = ($title -replace '\s+', '').ToLowerInvariant()
            if (-not $raw.ContainsKey($key)) { $raw[$key] = [PSCustomObject]@{ title = $title; source = $src; pub = $pub; link = [string]$it.link } }
        }
    }
    # 마감 기사만 남긴다: 미국 증시를 말하고 방향 낱말이 있으며, 개장·장중·야간 거래·전망·국내 증시 기사는 뺀다.
    $reMkt = '뉴욕\s?증시|뉴욕\s?마감|뉴욕마켓|美\s?증시|미\s?증시|미국\s?증시|월가|나스닥|다우|S&P'
    $reDir = '마감|상승|하락|혼조|반등|급락|급등|강세|약세|보합|↑|↓|최고|올라|내려|떨어'
    $reSkip = '야간|프리마켓|개장|출발|장중|선물|전망(?!에|\s?속|으로)|\[주간|주간\s?(전망|증시|시황)|이번\s?주|다음\s?주|서학개미|ETF|머니플로우|코스피|코스닥|일정|특징주|할까|될까|\?'
    $causeDefs = @(
        @{ t = "반도체"; re = '반도체|엔비디아|브로드컴|마이크론|AMD|필리' },
        @{ t = "기술주"; re = '기술주|빅테크|테크주|대형\s?기술' },
        @{ t = "AI"; re = '(?<![A-Za-z])AI(?![A-Za-z])|인공지능|데이터\s?센터' },
        @{ t = "유가"; re = '유가|원유|WTI' },
        @{ t = "금리"; re = '금리|국채|채권' },
        @{ t = "연준"; re = '연준|Fed|FOMC|파월' },
        @{ t = "물가"; re = '물가|CPI|PCE|인플레' },
        @{ t = "고용"; re = '고용|일자리|실업' },
        @{ t = "실적"; re = '실적|어닝' },
        @{ t = "관세"; re = '관세|무역' },
        @{ t = "지정학"; re = '지정학|중동|이란|이스라엘|러시아|우크라이나|(?<!무역\s?)전쟁' },
        @{ t = "중국"; re = '중국|中' },
        @{ t = "저가 매수"; re = '저가\s?매수|반발\s?매수|저점\s?매수' },
        @{ t = "차익 실현"; re = '차익\s?실현|이익\s?실현' },
        @{ t = "트럼프"; re = '트럼프' })
    $tier3 = '^(연합뉴스|연합인포맥스|뉴시스|뉴스1)$'
    $tier2 = '연합뉴스TV|한국경제|한경|매일경제|매경|머니투데이|이데일리|서울경제|이투데이|헤럴드경제|아시아경제|파이낸셜뉴스|조선비즈|조선일보|중앙일보|동아일보|한국일보|경향신문|한겨레|국민일보|세계일보|문화일보|SBS|MBC|KBS|YTN|JTBC|뉴스핌|머니S|비즈니스포스트|글로벌이코노믹|인포스탁'
    $nDrop = 0
    $dropNums = @{}; $dropDirs = @{}
    $wraps = @(foreach ($r in $raw.Values) {
        if (Test-SpamHeadline -title $r.title -source $r.source) { continue }
        if ($r.title -notmatch '[가-힣]' -or $r.title -notmatch $reMkt -or $r.title -notmatch $reDir -or $r.title -match $reSkip) { continue }
        $why = Get-UsWrapCheck $r.title $d1Of
        if ($why) {
            $nDrop++; Write-Host "    (간밤 미국 증시: 뺀 제목 - $why | $($r.source) | $($r.title))"
            if ($why -match '^(\S+) (\d+(?:\.\d+)?)% 가 실제') { if (-not $dropNums[$matches[1]]) { $dropNums[$matches[1]] = New-Object System.Collections.ArrayList }; [void]$dropNums[$matches[1]].Add([double]$matches[2]) }
            elseif ($why -match '^(\S+) 방향이 실제와 반대') { $dropDirs[$matches[1]] = 1 + [int]$dropDirs[$matches[1]] }
            continue
        }
        $clean = (($r.title -replace '^\s*((\[[^\]]{1,20}\]|【[^】]{1,20}】)\s*)+', '') -replace '\s*[\(\[](종합|상보|속보|\d보|마감)[\)\]]\s*', ' ' -replace '\.\.\.', '…' -replace '\s*[|│]\s*$', '' -replace '\s{2,}', ' ').Trim()
        $terms = @($causeDefs | Where-Object { $clean -match $_.re } | ForEach-Object { $_.t })
        $tier = if ($r.source -match $tier3) { 3 } elseif ($r.source -match $tier2) { 2 } else { 1 }
        $hasWhy = $terms.Count -gt 0 -or $clean -match '(에|속에?|여파로?|우려로?|기대로?|영향으로?)\s*\S*\s*(상승|하락|혼조|반등|급락|급등|강세|약세)'
        [PSCustomObject]@{
            title = $clean; source = [string]$r.source; pub = $r.pub; link = $r.link; terms = $terms; hasWhy = $hasWhy
            score = $tier + [math]::Min(2, $terms.Count) + $(if ($r.title -match '종합|상보') { 0.5 } else { 0 }) + $(if ($hasWhy) { 1 } else { 0 })
        }
    })
    # 제목 셋을 고른다: 이유가 적힌 제목, 믿을 만한 통신사·경제지 순. 같은 곳에서 둘을 고르지 않고, 거의 같은 제목(글자 두 개 묶음이 절반 넘게 같음)도 하나만 둔다.
    $bigrams = { param([string]$s) $z = ($s -replace '[\s\p{P}\p{S}]', ''); $h = @{}; for ($i = 0; $i -lt $z.Length - 1; $i++) { $h[$z.Substring($i, 2)] = 1 }; $h }
    $picked = New-Object System.Collections.ArrayList
    foreach ($w in @($wraps | Sort-Object @{ Expression = { $_.score }; Descending = $true }, @{ Expression = { $_.pub }; Descending = $true })) {
        if ($picked.Count -ge 3) { break }
        if (@($picked | Where-Object { $_.source -eq $w.source }).Count) { continue }
        $bw = & $bigrams $w.title
        $dup = $false
        foreach ($p in $picked) {
            $bp = & $bigrams $p.title
            $inter = @($bw.Keys | Where-Object { $bp.ContainsKey($_) }).Count
            $uni = $bw.Count + $bp.Count - $inter
            if ($uni -and $inter / $uni -ge 0.5) { $dup = $true; break }
        }
        if ($dup) { continue }
        # 이유가 적힌 제목이 하나라도 있으면 이유 없는 제목('뉴욕증시 혼조 마감')은 고르지 않는다.
        if (-not $w.hasWhy -and @($wraps | Where-Object { $_.hasWhy }).Count) { continue }
        [void]$picked.Add($w)
    }
    # 기사 제목에 많이 나온 말: 마감 기사 5건 이상일 때, 3건 넘게 그리고 15% 넘게 나온 말 4개까지.
    $termsOut = @()
    if ($wraps.Count -ge 5) {
        $cnt = @{}
        foreach ($w in $wraps) { foreach ($t in $w.terms) { $cnt[$t] = 1 + [int]$cnt[$t] } }
        $termsOut = @($cnt.GetEnumerator() | Where-Object { $_.Value -ge 3 -and $_.Value / $wraps.Count -ge 0.15 } | Sort-Object @{ Expression = { $_.Value }; Descending = $true }, @{ Expression = { $_.Key } } |
            Select-Object -First 4 | ForEach-Object { [PSCustomObject]@{ t = [string]$_.Key; n = [int]$_.Value } })
    }
    # 자료를 의심할 날(2026-12-24): 마감 기사 넷 이상이 같은 지수를 비슷한 숫자(0.3%p 안)로 적었는데 이 칸의 숫자와 다르면
    # 기사가 아니라 시세 자료가 덜 들어온 것으로 본다(그날 기사 15건이 나스닥 1.1% 안팎을 적었고 자료는 0.05%였다).
    # 앞 거래일 봉을 채우지 못해 지수 등락을 뺀 날($usGapped)도 같다. 그런 날은 AI 요약을 부르지도 다시 쓰지도 않고 칸 아래에 적는다.
    $usDoubt = ""
    foreach ($k in @($dropNums.Keys)) {
        $ns = @($dropNums[$k] | Sort-Object)
        if ($ns.Count -lt 4) { continue }
        $med = [double]$ns[[int][math]::Floor(($ns.Count - 1) / 2)]
        $near = @($ns | Where-Object { [math]::Abs($_ - $med) -le 0.3 }).Count
        if ($near -ge 4) { $usDoubt = "마감 기사 $($near)건이 $k 등락을 $($med.ToString('0.0#', $ivc))% 안팎으로 적어 이 칸의 숫자와 다릅니다."; break }
    }
    if (-not $usDoubt) { foreach ($k in @($dropDirs.Keys)) { if ([int]$dropDirs[$k] -ge 4) { $usDoubt = "마감 기사 $($dropDirs[$k])건이 $k 방향을 이 칸의 숫자와 반대로 적었습니다."; break } } }
    if (-not $usDoubt -and $usGapped.Count) {
        $gdT = [datetime]::ParseExact($usGapDay, "yyyy-MM-dd", $ivc)
        $usDoubt = "$($gdT.Month)/$($gdT.Day)($("일월화수목금토"[[int]$gdT.DayOfWeek])) 시세가 빠져 $(@($usGapped) -join ', ') 등락은 적지 않았습니다."
    }
    if ($usDoubt) { Write-Warning "간밤 미국 증시: $usDoubt AI 요약을 쓰지 않습니다." }
    # AI 요약(2026-12-12 사용자 결정 '데이터 분석 + AI 요약'): 위 숫자와 마감 기사 제목만 주고 Claude 가 3~4문장으로 쓴다.
    # 부르는 것은 scripts/usnight_ai.py(Claude Code, 사용자의 Claude 구독). 자료에 없는 숫자, 앞날 예상, 매수·매도 말이 있으면 버리고 사실 문장을 보여 준다.
    # 같은 장은 한 번만 부른다(usnight-ai.json, 봇이 커밋). 처음 부를 때 마감 기사가 8건 미만이었고 지금 8건 넘게 늘었으면 다시 부른다.
    # 구독 토큰 CLAUDE_CODE_OAUTH_TOKEN 이 없으면(로컬 실행, 토큰을 넣기 전) 부르지 않는다. API 키(따로 결제)는 쓰지 않는다(12/12 사용자 요청).
    # 검증에서 버려지거나 실패하면 그 사실(tries)을 적어 두고, 같은 장에서 두 번 실패했으면 기사가 8건 넘게 늘기 전에는 다시 부르지 않는다
    # (실행마다 구독 사용량을 쓰지 않게).
    $usAi = $null
    try {
    $aiPath = Join-Path $root "usnight-ai.json"
    $aiCache = $null
    if (Test-Path $aiPath) { try { $aiCache = Get-Content -Raw -Encoding UTF8 $aiPath | ConvertFrom-Json } catch { $aiCache = $null } }
    # 지시문(scripts/usnight_ai.py)이 바뀌면 같은 장이라도 새로 쓴다. 2026-12-14 기여도 표현을 뺐을 때 12/11 요약이 옛 지시문으로 남아 있었다.
    $aiVer = try { (Get-FileHash (Join-Path $root "scripts/usnight_ai.py") -Algorithm SHA256).Hash.Substring(0, 12) } catch { "" }
    # 근거 숫자(basis): 요약을 쓸 때 준 지수·업종·대형주·같이 본 시장 등락. 다음 실행에서 이 숫자가 달라졌으면(시세가 늦게 바로잡힌 날)
    # 같은 장이라도 새로 쓴다. 12/24 에는 07:30 에 틀린 숫자로 쓴 요약을, 숫자가 바로잡힌 뒤 실행도 그대로 써서 바로 위 숫자와 반대 말을 했다.
    $aiBasisTxt = (@($usIdx | ForEach-Object { "$($_.sym) $($_.t)" }) + @($usSec | ForEach-Object { "$($_.sym) $($_.t)" }) +
        @(if ($usTop) { $usTop.rows | ForEach-Object { "$($_.sym) $($_.t)" } }) + @($usCross | ForEach-Object { "$($_.name) $($_.t)" })) -join "|"
    $aiBasis = -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($aiBasisTxt)) | Select-Object -First 6 | ForEach-Object { $_.ToString("x2") })
    $aiSame = $aiCache -and [string]$aiCache.session -eq $usSession -and [string]$aiCache.ver -eq $aiVer -and [string]$aiCache.basis -eq $aiBasis
    $aiFresh = $aiSame -and $aiCache.text -and ([int]$aiCache.nWrap -ge 8 -or $wraps.Count -lt [int]$aiCache.nWrap + 8)
    $aiTries = if ($aiSame -and -not $aiCache.text) { [int]$aiCache.tries } else { 0 }
    $aiRest = $aiTries -ge 2 -and $wraps.Count -lt [int]$aiCache.nWrap + 8
    if ($usDoubt) {
        Write-Host "    (간밤 미국 증시 AI 요약: 자료를 의심할 날이라 쓰지 않음)"
    } elseif ($aiFresh) {
        $usAi = $aiCache
        Write-Host "    (간밤 미국 증시 AI 요약: $($aiCache.made) 에 쓴 것을 그대로 씀)"
    } elseif ($aiRest) {
        Write-Host "    (간밤 미국 증시 AI 요약: 이 장에서 $($aiTries)번 실패해 기사가 더 늘 때까지 부르지 않음)"
    } elseif ($env:CLAUDE_CODE_OAUTH_TOKEN -and $picked.Count) {
        if ($aiCache -and [string]$aiCache.session -eq $usSession -and $aiCache.text -and [string]$aiCache.basis -ne $aiBasis) { Write-Host "    (간밤 미국 증시 AI 요약: 근거 숫자가 바뀌어 새로 씀)" }
        $sdA = [datetime]::ParseExact($usSession, "yyyy-MM-dd", $ivc)
        $aiIn = [PSCustomObject]@{
            session = "$($sdA.Month)/$($sdA.Day)($("일월화수목금토"[[int]$sdA.DayOfWeek])) 마감"
            state = $usState; facts = @($usFacts)
            indices = @($usIdx | ForEach-Object { [PSCustomObject]@{ name = $_.name; change = $_.t; timesUsual = $_.x } })
            sectors = @($usSec | ForEach-Object { "$($_.name) $($_.t)" })
            largeCaps = $(if ($usTop) { @($usTop.rows | ForEach-Object { "$($_.name) $($_.t)$(if ($_.semi) { ', 반도체주' })" }) } else { @() })
            breadth = $(if ($usBreadth) { "시가총액 가중 S&P 500 $($usBreadth.spxT), 동일가중 $($usBreadth.rspT)$(if ($usBreadth.rutT) { ", 러셀 2000 $($usBreadth.rutT)" })" } else { "" })
            otherMarkets = @($usCross | ForEach-Object { "$($_.name) $($_.lv) $($_.t)" }); events = @($usEvents)
            headlines = @($wraps | Sort-Object @{ Expression = { $_.score }; Descending = $true }, @{ Expression = { $_.pub }; Descending = $true } | Select-Object -First 40 | ForEach-Object { "$($_.title) ($($_.source))" })
        }
        $inF = Join-Path ([IO.Path]::GetTempPath()) "usnight-ai-in.json"
        $outF = Join-Path ([IO.Path]::GetTempPath()) "usnight-ai-out.json"
        [IO.File]::WriteAllText($inF, (ConvertTo-Json -InputObject $aiIn -Depth 6), (New-Object System.Text.UTF8Encoding $false))
        Remove-Item $outF -ErrorAction SilentlyContinue
        $py = if (Get-Command python -ErrorAction SilentlyContinue) { "python" } else { "python3" }
        $env:PYTHONIOENCODING = "utf-8"
        & $py (Join-Path $root "scripts/usnight_ai.py") $inF $outF | ForEach-Object { Write-Host "    $_" }
        if (Test-Path $outF) {
            $aiR = Get-Content -Raw -Encoding UTF8 $outF | ConvertFrom-Json
            if ($aiR.ok) {
                $usAi = [PSCustomObject]@{ session = $usSession; ver = $aiVer; basis = $aiBasis; nWrap = $wraps.Count; text = [string]$aiR.text; model = [string]$aiR.model; made = $nowKst.ToString("yyyy-MM-dd HH:mm") }
                [IO.File]::WriteAllText($aiPath, (ConvertTo-Json -InputObject $usAi -Depth 3), (New-Object System.Text.UTF8Encoding $false))
            } else {
                Write-Warning "간밤 미국 증시 AI 요약을 쓰지 않습니다: $($aiR.reason)"
                $aiFail = [PSCustomObject]@{ session = $usSession; ver = $aiVer; basis = $aiBasis; nWrap = $wraps.Count; text = ""; tries = $aiTries + 1; reason = [string]$aiR.reason; made = $nowKst.ToString("yyyy-MM-dd HH:mm") }
                [IO.File]::WriteAllText($aiPath, (ConvertTo-Json -InputObject $aiFail -Depth 3), (New-Object System.Text.UTF8Encoding $false))
            }
        } else { Write-Warning "간밤 미국 증시 AI 요약: 결과 파일이 없습니다(파이썬 실행 실패)" }
    }
    } catch { Write-Warning "간밤 미국 증시 AI 요약을 만들지 못했습니다: $($_.Exception.Message)"; $usAi = $null }
    $kstOf = { param([datetime]$u) $u.AddHours(9) }
    $sd = [datetime]::ParseExact($usSession, "yyyy-MM-dd", $ivc)
    $usNote = if (-not $fetchOk) { "기사 제목을 받지 못해 숫자만 적었습니다." } elseif (-not $picked.Count) { "장 마감 뒤 26시간 안에 나온 국내 마감 기사를 찾지 못해 숫자만 적었습니다." } else { "" }
    if ($usDoubt) { $usNote = "$usDoubt 시세 자료가 덜 들어왔을 수 있어 AI 요약은 쓰지 않았습니다. $(if ($usNote) { $usNote } else { "기사 제목은 국내 언론의 마감 기사를 그대로 옮긴 것이며, 이유는 기사의 설명입니다." })" }
    $usNight = [PSCustomObject]@{
        session = $usSession
        label   = "$($sd.Month)/$($sd.Day)($("일월화수목금토"[[int]$sd.DayOfWeek]))"
        state   = $usState
        idx     = $usIdx
        movers  = $usMv
        heads   = @($picked | ForEach-Object { $k = & $kstOf $_.pub; [PSCustomObject]@{ title = $_.title; source = $_.source; time = "$($k.Month)/$($k.Day) $($k.ToString('HH:mm'))"; link = $_.link } })
        terms   = $termsOut
        nWrap   = $wraps.Count
        note    = $usNote
        facts   = @($usFacts)
        brief   = @($usBrief)
        sectors = $usSec
        top     = $usTop
        breadth = $usBreadth
        cross   = $usCross
        events  = @($usEvents)
        ai      = $(if ($usAi) { [PSCustomObject]@{ text = [string]$usAi.text; model = [string]$usAi.model; made = [string]$usAi.made } } else { $null })
    }
    Write-Host "간밤 미국 증시: $usSession $usState, 마감 기사 $($wraps.Count)건(어긋나 뺀 것 $($nDrop)건), 고른 제목 $($picked.Count)건, 많이 나온 말 $(@($termsOut | ForEach-Object { "$($_.t) $($_.n)" }) -join ', ')"
} catch {
    Write-Warning "간밤 미국 증시를 만들지 못했습니다: $($_.Exception.Message)"
    $usNight = $null
}

# ConvertTo-Json on $null returns $null (not the string "null"), and String.Replace() coerces a
# $null replacement to "" — which would emit `const fearGreed = ;` into the page, a hard
# SyntaxError that stops the whole script block and renders a completely blank dashboard.
# Any optional value that can legitimately be missing must go through this.
#
# The JSON lands inside a <script> block, where the HTML parser ends the block at the first
# "</script>" no matter that it sits in a JS string. Windows PowerShell escapes < on its own; pwsh
# on the runner does not, so one headline carrying that text would blank the page. "<\/" is the
# same string to JSON and never closes a tag.
function ConvertTo-JsonOrNull {
    param($InputObject, $Depth = 4)
    if ($null -eq $InputObject) { return "null" }
    # 줄바꿈·들여쓰기 없이 한 줄로(페이지에 넣는 자료라 읽기 좋은 모양이 필요 없다). 들여 쓴 모양은 종목 자료만 800KB 가 넘었다.
    $json = ConvertTo-Json -InputObject $InputObject -Depth $Depth -Compress
    if ($null -eq $json -or $json -eq "") { return "null" }
    return $json.Replace("</", "<\/")
}

# 계산(기간별 등락, 지금 주목할 점, 일정, 브리핑, 화면 파일)과 메일은 scripts/ 아래 두 파일에 나눠 두었다(2026-12-04).
# 점(.)으로 불러 이 파일과 같은 범위에서 그대로 이어 실행된다.
. (Join-Path $root "scripts/stock-analysis.ps1")
. (Join-Path $root "scripts/stock-mail.ps1")

# --- Output checks -------------------------------------------------------------------------
# Same idea as work-dashboard's: the checks that used to be made by eye after a run. Failing
# here stops the workflow before the mail and Pages steps, so yesterday's good page stays up
# rather than a half-built one going out with a green checkmark. A ticker with no news in the
# 21-day window is normal and is not checked.
$problems = New-Object System.Collections.Generic.List[string]

$renderedHtml = Get-Content -Path $outPath -Raw -Encoding UTF8
foreach ($token in @("__STOCKS_JSON__", "__USDKRW_JSON__", "__USDKRW_SERIES_JSON__", "__FEARGREED_JSON__", "__FETCHED_AT__", "__HIGHLIGHTS_JSON__", "__SCHEDULE_JSON__", "__STRIP_JSON__", "__BRIEF_JSON__", "__SIGNAL_LOG_JSON__", "__INDICATORS_JSON__", "__USNIGHT_JSON__")) {
    if ($renderedHtml -like "*$token*") { $problems.Add("템플릿 치환 누락: $token") }
}

# One flaky ticker is tolerated above; losing more than half means the run itself went wrong.
if ($stocks.Count -lt [Math]::Ceiling($tickers.Count / 2)) {
    $problems.Add("종목 $($stocks.Count)/$($tickers.Count)개만 수집되었습니다 (절반 미만)")
}
foreach ($s in $stocks) {
    if (@($s.series).Count -eq 0) { $problems.Add("$($s.symbol): 시계열이 비어 있습니다") }
}
# 시세와 52주 고가만 있으면 모든 종목이 단계를 갖는다. 하나도 없으면 계산이 고장 난 것이고, 그날 메일은 신호가 없는
# 평범한 날처럼 보이게 된다.
if ($stocks.Count -and -not @($stocks | Where-Object { $_.dip }).Count) {
    $problems.Add("분할 매수 단계를 한 종목도 계산하지 못했습니다")
}

$newsCut = $nowKst.Date.AddDays(-45)
foreach ($s in $stocks) {
    foreach ($n in @($s.news | Where-Object { $_ })) {
        [DateTime]$nd = Get-Date
        if ([DateTime]::TryParse($n.date, [ref]$nd) -and $nd -lt $newsCut) {
            $problems.Add("$($s.symbol): 오래된 기사가 남아 있습니다 ($($n.date))")
        }
    }
}

foreach ($f in @("email-summary.html", "email-subject.txt")) {
    $p = Join-Path $root $f
    if (-not (Test-Path $p) -or (Get-Item $p).Length -eq 0) { $problems.Add("$f 가 비어 있거나 없습니다") }
}

if ($problems.Count -gt 0) {
    Write-Host ""
    Write-Host "생성물 점검 실패 - 배포를 중단합니다:" -ForegroundColor Red
    foreach ($p in $problems) { Write-Host "  · $p" -ForegroundColor Red }
    if ($env:CI) { Write-Host "::error::생성물 점검 실패 $($problems.Count)건" }
    throw "생성물 점검 $($problems.Count)건 실패 - 이전 배포본을 유지합니다."
}
if ($script:spamBlocked -gt 0) { Write-Host "스팸 헤드라인 $($script:spamBlocked)건 차단됨" }
$newsCount = 0
foreach ($s in $stocks) { $newsCount += @($s.news | Where-Object { $_ }).Count }
Write-Host "생성물 점검 통과 (종목 $($stocks.Count)/$($tickers.Count)개 · 뉴스 ${newsCount}건)"
