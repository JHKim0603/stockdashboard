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
    dip = [PSCustomObject]@{ drawdownSteps = @(10.0, 20.0, 30.0); maSteps = @(120, 200); indexMaSteps = @() } }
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

# 같은 엔드포인트를 client 파라미터만 바꿔 순서대로 시도한다.
#
# 쿼터가 IP 하나로만 잡히는 게 아니라 client 값마다 따로 잡힌다. 실측으로, 같은 회선에서
# client=gtx 는 429 를 돌려주는 순간에도 client=dict-chrome-ex 는 10줄 배치를 정상 응답했다.
# 그래서 하나가 막히면 다음 것으로 넘어간다 — 같은 것을 더 조르는 재시도와는 다르다.
#
# dict-chrome-ex 를 앞에 둔 이유는 지금 살아 있는 쪽이기 때문이고, 응답 모양이 gtx 와 같아서
# 파서를 하나만 쓰면 된다.
$translateClients = @("dict-chrome-ex", "gtx")

function Get-KoreanTranslation {
    param($text)

    foreach ($client in $translateClients) {
        $uri = "https://translate.googleapis.com/translate_a/single?client=$client&sl=en&tl=ko&dt=t&q=" + [uri]::EscapeDataString($text)
        try {
            $resp = Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing -TimeoutSec 20
            $parsed = $resp.Content | ConvertFrom-Json
            # 입력이 길면 Google 이 $parsed[0] 아래 여러 세그먼트로 쪼개 돌려준다. 각 세그먼트의
            # 번역문이 [0] 이라, 이어 붙이면 원래 줄바꿈이 그대로 살아난다.
            return (($parsed[0] | ForEach-Object { $_[0] }) -join "").Trim()
        } catch {
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { "?" }
            Write-Warning "번역 실패 (client=$client, HTTP $status)"
        }
    }
    $null
}

# 번역 캐시. 한 번 번역한 제목은 다시 물어보지 않는다.
#
# 이게 핵심인 이유: 이 엔드포인트는 IP 단위 누적 요청 수로 막는데, GitHub Actions 러너는 수많은
# 워크플로가 공유하는 클라우드 IP를 쓴다. 집 IP 에서는 통과하던 요청량이 러너에서는 첫 요청부터
# 429 로 막힌다 — 실제로 한 주 내내 매 실행 40건 넘게 실패했고 페이지 제목의 82% 가 영문으로
# 나갔다. 그러니 "요청을 잘 나눠 보낸다"로는 풀리지 않고, 요청 자체를 없애야 한다.
#
# 캐시가 있으면 어제 번역한 제목은 오늘 네트워크를 타지 않는다. 뉴스 제목은 며칠씩 같은 것이
# 반복되므로, 하루 몇 건만 새로 물어보면 되고 그 몇 건이 429 로 실패해도 나머지는 한글로 남는다.
$translationCachePath = Join-Path $root "translation-cache.json"

function Import-TranslationCache {
    $cache = @{}
    if (-not (Test-Path $translationCachePath)) { return $cache }
    try {
        $raw = Get-Content -Path $translationCachePath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $raw.PSObject.Properties) {
            $cache[$p.Name] = [PSCustomObject]@{ ko = $p.Value.ko; seen = $p.Value.seen; fix = $p.Value.fix }
        }
    } catch {
        Write-Warning "번역 캐시를 읽지 못해 빈 캐시로 시작합니다: $($_.Exception.Message)"
    }
    $cache
}

function Export-TranslationCache {
    param($cache, $today)
    # 오래 안 쓴 항목은 버린다. 안 그러면 파일이 무한정 자라고, 지난달 헤드라인은 다시 나오지 않는다.
    $cutoff = ([datetime]$today).AddDays(-60).ToString("yyyy-MM-dd")
    $out = [ordered]@{}
    foreach ($k in ($cache.Keys | Sort-Object)) {
        $v = $cache[$k]
        if ($v.ko -and $v.seen -ge $cutoff) { $out[$k] = if ($v.fix) { @{ ko = $v.ko; seen = $v.seen; fix = 1 } } else { @{ ko = $v.ko; seen = $v.seen } } }
    }
    $json = ConvertTo-Json -InputObject $out -Depth 4
    [System.IO.File]::WriteAllText($translationCachePath, $json, (New-Object System.Text.UTF8Encoding $false))
    $out.Count
}

# 캐시에 없는 제목만, 여러 건을 줄바꿈으로 이어 한 요청에 보낸다.
#
# 실패했을 때 개별 번역으로 되돌리지 않는 것이 지난번과 달라진 점이다. 그 되돌림이 상황을 정확히
# 거꾸로 만들고 있었다 — 배치가 429 로 막히면 제목 4건을 각각 3회씩 다시 물어봐서, 이미 우리를
# 거절한 엔드포인트에 요청을 1건에서 13건으로 늘렸다. 거절당했을 때 할 일은 더 조르는 게 아니라
# 물러나는 것이다. 줄 수가 어긋난 경우(응답은 왔는데 대응이 깨진 경우)에만 그 묶음을 버린다.
function Invoke-TranslationBatch {
    param([string[]]$texts, $cache, $today)

    # 줄바꿈이 든 제목은 split 을 깨뜨리므로 묶지 않는다 — 그냥 번역하지 않고 원문으로 둔다.
    $batchable = @($texts | Where-Object { $_ -and $_ -notmatch "[`r`n]" })
    if ($batchable.Count -eq 0) { return 0 }

    $done = 0
    # 한 요청에 10줄씩. URL 길이(제목 10건이면 인코딩 후 2~3KB)와 정렬 실패 시 잃는 양 사이의 절충.
    for ($i = 0; $i -lt $batchable.Count; $i += 10) {
        $chunk = @($batchable[$i..([Math]::Min($i + 9, $batchable.Count - 1))])
        $result = Get-KoreanTranslation ($chunk -join "`n")
        if (-not $result) {
            # 429 이거나 응답이 없다. 다음 묶음도 같은 벽에 부딪힐 테니 이번 실행은 여기서 접는다.
            Write-Warning "번역 배치 실패 — 남은 $($batchable.Count - $i)건은 이번 실행에서 원문으로 둡니다."
            break
        }
        $lines = @($result -split "`r?`n")
        if ($lines.Count -ne $chunk.Count) {
            # 응답은 왔지만 줄 대응이 깨졌다. 엉뚱한 링크에 엉뚱한 한글 제목이 붙는 것보다
            # 번역이 안 되는 편이 낫다.
            Write-Warning "번역 배치 줄 수 불일치 ($($lines.Count)/$($chunk.Count)) — 이 묶음은 원문으로 둡니다."
            continue
        }
        for ($j = 0; $j -lt $chunk.Count; $j++) {
            $ko = $lines[$j].Trim()
            if ($ko) { $cache[$chunk[$j]] = [PSCustomObject]@{ ko = $ko; seen = $today }; $done++ }
        }
        Start-Sleep -Milliseconds 700
    }
    $done
}

# 번역기가 주식 기사의 'shares'(주식)를 동사 '공유하다'로 읽는 경우가 있다. 'Palantir shares technical analysis' → '…는 기술적 분석을
# 공유합니다', 'a SpaceX Share' → 'SpaceX 공유'(2026-11-28 캐시 3,071건 중 5건). 대부분은 '주가'·'주식'·'주'로 잘 옮기므로 모든 제목을
# 바꾸지 않는다. 번역에 '공유'가 나왔고 'shares'가 그 종목 이름이나 종목 코드 바로 뒤에 붙은 제목만, 그 'shares'를 'stock'으로 바꿔
# 한 번 더 번역한다. 'Jensen Huang shares vision'(사람 뒤), 'to share data', 'Nvidia shares its plan'(뒤에 목적어)은 동사라 그대로 둔다.
# 다시 번역한 항목은 fix 표시를 남겨 다음 실행에서 또 묻지 않는다.
function Get-ShareNounPattern {
    param([string]$symbol)
    $cfg = @($tickers | Where-Object { $_.Symbol -eq $symbol })[0]
    $words = @((([string]$cfg.NewsQuery) + " " + $symbol) -split '[^A-Za-z0-9&]+' |
        Where-Object { $_.Length -ge 2 -and $_ -notmatch '^(?i:stock|index|etf)$' } | Select-Object -Unique | ForEach-Object { [regex]::Escape($_) })
    if (-not $words.Count) { return $null }
    '(?i)(?<=\b(?:' + ($words -join '|') + ')\)?\s+)shares?\b(?!\s+(?:tokens?|its|his|her|their|our|how|what|why|plans?|vision|views|details|updates?|insights|thoughts|data)\b)'
}
function Repair-ShareTranslations {
    param($pairs, $cache, $today)
    $bad = @($pairs | Where-Object { $cache.ContainsKey($_.title) -and -not $cache[$_.title].fix -and ($cache[$_.title].ko -match '공유') -and ($_.title -match $_.pat) } |
        Sort-Object title -Unique | Select-Object -First 10)
    if ($bad.Count -eq 0) { return 0 }
    $send = @($bad | ForEach-Object { [regex]::Replace($_.title, $_.pat, 'stock') })
    $res = Get-KoreanTranslation ($send -join "`n")
    if (-not $res) { return 0 }
    $lines = @($res -split "`r?`n")
    if ($lines.Count -ne $bad.Count) { Write-Warning "다시 번역 줄 수 불일치 ($($lines.Count)/$($bad.Count)) — 처음 번역을 그대로 둡니다."; return 0 }
    $n = 0
    for ($j = 0; $j -lt $bad.Count; $j++) {
        $ko = $lines[$j].Trim()
        if ($ko) { $cache[$bad[$j].title] = [PSCustomObject]@{ ko = $ko; seen = $today; fix = 1 }; $n++ }
    }
    $n
}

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

function Invoke-Prefetch {
    param([string[]]$urls, [int]$concurrency = 3, [int]$timeoutSec = 25, [int]$pauseMs = 300)
    $urls = @($urls | Where-Object { $_ } | Select-Object -Unique)
    if ($urls.Count -eq 0) { return }
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($timeoutSec)
    [void]$client.DefaultRequestHeaders.TryAddWithoutValidation("User-Agent", $headers["User-Agent"])
    $got = 0
    try {
        for ($i = 0; $i -lt $urls.Count; $i += $concurrency) {
            $batch = @($urls[$i..([Math]::Min($i + $concurrency, $urls.Count) - 1)])
            $tasks = @(foreach ($u in $batch) { $client.GetAsync($u) })
            # 하나라도 실패하면 WaitAll 이 던진다. 개별 상태를 아래에서 보므로 여기서는 삼킨다.
            try { [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$tasks) } catch { }
            for ($j = 0; $j -lt $batch.Count; $j++) {
                $t = $tasks[$j]
                if ($t.Status -ne [System.Threading.Tasks.TaskStatus]::RanToCompletion) { continue }
                if (-not $t.Result.IsSuccessStatusCode) { continue }
                $script:prefetched[$batch[$j]] = $t.Result.Content.ReadAsStringAsync().Result
                $got++
            }
            if ($i + $concurrency -lt $urls.Count) { Start-Sleep -Milliseconds $pauseMs }
        }
    } finally {
        $client.Dispose()
    }
    Write-Host "  동시 조회 $got/$($urls.Count)건 (나머지는 순차 조회로 재시도)"
}

function Get-Prefetched {
    param([string]$url)
    if (-not $script:prefetched.ContainsKey($url)) { return $null }
    $content = $script:prefetched[$url]
    $script:prefetched.Remove($url)
    $content
}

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
$spamSources = @("Calgary Roughnecks", "icaremn\.com", "Spazio Aperto Salento", "Platea Magazine", "plateamagazine", "casinotoki")
$script:spamBlocked = 0
# Test-SpamHeadline 은 work-dashboard·stockdashboard 가 함께 쓰는 news-filter.ps1 에 있다(위 목록을 그대로 쓴다).
. (Join-Path $PSScriptRoot "news-filter.ps1")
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
              '(?i)stock price.*(news|quote)', '(?i)quote.*history')
    foreach ($pt in $pats) { if ($title -match $pt) { return $true } }
    $false
}

# 요즘 이슈(고도화 3단계, 2026-11-29): 종목마다 받은 최근 7일 기사 제목을 모두 모은다(화면에는 종목마다 4건만 남김).
$script:newsPool = New-Object System.Collections.ArrayList
function Get-NewsHeadlines {
    # Google News RSS 는 관련도순이고 기간을 묻지 않으면 기간을 따지지 않는다. 그래서 앞에서
    # N건을 자르면 "역대 가장 잘 맞는 기사"가 나온다 - work-dashboard 에서 322일, 1,569일 전
    # 기사가 "최근 이슈"로 올라온 원인이 이것이었다. 이 저장소는 인기 종목뿐이라 아직 드러나지
    # 않았을 뿐 같은 구조였다. 기간을 걸어 묻고, 받은 뒤 날짜로 거르고 최신순으로 자른다.
    param($query, $lang, $max = 4, $withinDays = 21, $sym = "")

    $uri = Get-NewsUri -query $query -lang $lang -withinDays $withinDays
    # Google sheds load on the runner's shared IP with 503/429 in bursts. work-dashboard lost
    # every query to it twice on 2026-09-10 and got a retry; this copy of the fetch never did, so
    # one bounce emptied a ticker's news for the day. Retry only throttling - other errors will
    # not improve by asking again.
    $content = Get-Prefetched $uri
    for ($try = 1; $try -le 3 -and -not $content; $try++) {
        try {
            $content = (Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing -TimeoutSec 25).Content
        } catch {
            $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            if (($status -ne 503 -and $status -ne 429) -or $try -eq 3) {
                Write-Warning "News fetch failed for '$query' (HTTP $status): $($_.Exception.Message)"
                return @()
            }
            Start-Sleep -Seconds ($try * 4)
        }
    }
    try {
        [xml]$rss = $content
        $items = @($rss.rss.channel.item)
        $cutoff = (Get-Date).ToUniversalTime().AddDays(-$withinDays)

        # Titles are cleaned up first, so this query's headlines can be translated as one batch
        # below rather than one request each.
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
            if ($lang -eq "en" -and (Test-ClickbaitTitle -title $title -source $source)) { continue }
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
            if ($p.pubDate.UtcDateTime -ge $poolCut) { [void]$script:newsPool.Add([PSCustomObject]@{ sym = $sym; title = [string]$p.title; date = $p.pubDate.ToString("yyyy-MM-dd"); lang = $lang }) }
        }
        $parsed = @($sortedAll | Select-Object -First $max)
        if ($parsed.Count -eq 0) { Write-Host "    (최근 ${withinDays}일 내 '$query' 기사 없음)" }

        # 여기서는 번역하지 않는다. 종목마다 요청을 내면 20회가 되고, 그 20회가 러너 IP 에서
        # 전부 429 로 막히고 있었다. 전 종목 수집이 끝난 뒤 Resolve-NewsTranslations 가
        # 캐시에 없는 제목만 모아 한 번에 처리한다.
        @(foreach ($p in $parsed) {
            [PSCustomObject]@{
                title         = $p.title
                titleOriginal = $null
                needsKo       = ($lang -eq "en")
                source        = $p.source
                date          = $p.pubDate.ToString("yyyy-MM-dd")
                link          = $p.link
                # 영문 기사는 번역 제목으로 단어를 세면 엉뚱하게 갈려('다운그레이드'가 든 호평 기사가 악재) 표시하지 않는다.
                sentiment     = $(if ($lang -eq "en") { "neutral" } else { Get-NewsSentiment $p.title })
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

# Next earnings date for US listings, from Nasdaq's public analyst endpoint (Zacks data). Yahoo's
# calendar endpoints now answer 401 without a session crumb, so they are not an option for a
# scheduled script. The response distinguishes a date the company has announced ("is expected")
# from one Zacks projects off past reporting dates ("is estimated ... derived from an algorithm"),
# and the page keeps that difference visible - an estimate can move by weeks.
#
# Korean listings have no free equivalent: 잠정실적 dates are not published ahead of the filing,
# so those cards keep showing the next quarter only.
function Get-EarningsDate {
    # 실패하면 던진다 - 아래 캐시가 '발표일 없음'과 '조회 실패'를 구분해야 해서다.
    param($symbol)
    $nasdaqHeaders = @{
        "User-Agent"      = $headers["User-Agent"]
        "Accept"          = "application/json, text/plain, */*"
        "Accept-Language" = "en-US,en;q=0.9"
    }
    $resp = Invoke-RestMethod -Uri "https://api.nasdaq.com/api/analyst/$([uri]::EscapeDataString($symbol))/earnings-date" -Headers $nasdaqHeaders -TimeoutSec 15
    $text = [string]$resp.data.reportText
    $m = [regex]::Match($text, 'on\s+(\d{2})/(\d{2})/(\d{4})')
    if (-not $m.Success) { return $null }
    $timing = if ($text -match 'after market close') { "장 마감 후" } elseif ($text -match 'before market open') { "장 시작 전" } else { $null }
    [PSCustomObject]@{
        date      = "$($m.Groups[3].Value)-$($m.Groups[1].Value)-$($m.Groups[2].Value)"
        confirmed = ($text -match 'is expected')
        timing    = $timing
    }
}

# 실적 발표일은 하루 한 번만 묻는다. 종목당 1~3초인 이 엔드포인트가 실행 시간의 4분의 1 이었는데,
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

function Get-EarningsPast {
    # 지난 실적 발표일(최근 4번). Nasdaq 공개 엔드포인트의 실적 서프라이즈 표에 발표일(dateReported)이 있다(인증키 없음, 2026-11-29 확인).
    param($symbol)
    $nasdaqHeaders = @{ "User-Agent" = $headers["User-Agent"]; "Accept" = "application/json, text/plain, */*"; "Accept-Language" = "en-US,en;q=0.9" }
    $resp = Invoke-RestMethod -Uri "https://api.nasdaq.com/api/company/$([uri]::EscapeDataString($symbol))/earnings-surprise" -Headers $nasdaqHeaders -TimeoutSec 15
    @(foreach ($r in @($resp.data.earningsSurpriseTable.rows)) {
        $m = [regex]::Match([string]$r.dateReported, '^(\d{1,2})/(\d{1,2})/(\d{4})$')
        if ($m.Success) { "{0}-{1:00}-{2:00}" -f [int]$m.Groups[3].Value, [int]$m.Groups[1].Value, [int]$m.Groups[2].Value }
    })
}

function Get-EarningsDateCached {
    # 다음 발표일과 함께 지난 발표일(past, 최근 12번까지)을 쌓는다. '실적 발표 전후 이틀' 반응(과거와 비교, 일정의 볼 점)에 쓴다(2026-11-29).
    param($symbol)
    $hit = $script:earningsCache[$symbol]
    $hasPast = $hit -and $hit.PSObject.Properties['past']
    if ($hit -and $hit.fetched -eq $todayKstStr -and $hasPast) { return $hit.data }
    $past = @(if ($hasPast) { @($hit.past) })
    try { $past = @(@($past) + @(Get-EarningsPast -symbol $symbol) | Where-Object { $_ } | Sort-Object -Unique | Select-Object -Last 12) }
    catch { Write-Warning "지난 실적 발표일 '$symbol' 을 받지 못했습니다: $($_.Exception.Message)" }
    if ($hit -and $hit.fetched -eq $todayKstStr) {
        # 다음 발표일은 오늘 이미 받았고 지난 발표일만 처음 받는 경우(이 기능을 넣은 날)
        $script:earningsCache[$symbol] = [PSCustomObject]@{ fetched = $hit.fetched; data = $hit.data; past = $past }
        return $hit.data
    }
    try {
        $data = Get-EarningsDate -symbol $symbol
        $script:earningsCache[$symbol] = [PSCustomObject]@{ fetched = $todayKstStr; data = $data; past = $past }
        return $data
    } catch {
        Write-Warning "Earnings date fetch failed for '$symbol': $($_.Exception.Message)"
        if ($hit) { $script:earningsCache[$symbol] = [PSCustomObject]@{ fetched = $hit.fetched; data = $hit.data; past = $past } }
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

    $newsQuery = if ($cfg.NewsQuery) { $cfg.NewsQuery } else { $name }
    $news = Get-NewsHeadlines -query $newsQuery -lang $cfg.NewsLang -sym $cfg.Symbol
    $finance = Get-FinanceSnapshot -mode $cfg.FinanceMode -code $cfg.FinanceCode
    $consensus = Get-ConsensusSnapshot -mode $cfg.FinanceMode -code $cfg.FinanceCode
    $pageUrl = Get-StockPageUrl -cfg $cfg
    $earnings = if ($cfg.FinanceMode -eq "overseas") { Get-EarningsDateCached -symbol $cfg.Symbol } else { $null }

    [PSCustomObject]@{
        name      = $name
        symbol    = $cfg.Symbol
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
        dip       = Get-DipSignal -series $fullSeries -lows $fullLows -high $rangeHigh -steps $(if ($cfg.DipSteps) { $cfg.DipSteps } else { $buyRules.dip.drawdownSteps }) -maSteps $dipMaSteps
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
    param($series, $lows, $high, $steps, $maSteps)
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

    $evalAt = {
        param([int]$k)
        $dd = [math]::Max(0.0, (1 - $s[$k] / $hi) * 100)
        $ddTier = @($st | Where-Object { $dd -ge $_ }).Count
        $maTier = 0
        for ($m = 0; $m -lt $maW.Count; $m++) {
            $ma = $mas[$maW[$m]][$k]
            if ($null -ne $ma -and $lw[$k] -le [double]$ma * (1 + $t)) { $maTier = $m + 1 }
        }
        [PSCustomObject]@{ dd = $dd; ddTier = [int]$ddTier; maTier = [int]$maTier; level = [int][math]::Min(3, [math]::Max($ddTier, $maTier)) }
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

    # 오늘 단계를 만든 기준. 고점 대비 하락과 이평선이 같은 단계를 함께 만들면 둘 다 적는다.
    $byDrawdown = [bool]($level -ge 1 -and $today.ddTier -ge $level)
    $byMa = if ($level -ge 1 -and $level -le $maW.Count -and $today.maTier -ge $level) { $maW[$level - 1] } else { 0 }
    $why = @()
    if ($byDrawdown) { $why += "고점 대비 −$($ddVal.ToString('0.0'))%" }
    if ($byMa) { $why += "${byMa}일선 도달" }

    [PSCustomObject]@{
        level      = $level
        label      = $(switch ($level) { 3 { "분할 3단계" } 2 { "분할 2단계" } 1 { "분할 1단계" } default { $null } })
        # 단계가 오늘 오른 날. 지금 주목할 점에 한 줄씩 올리고, 2단계 이상이면 메일 제목에도 싣는다.
        firstDay   = [bool]($level -ge 1 -and $prev.level -lt $level)
        dd         = $ddVal
        byDrawdown = $byDrawdown
        byMa       = [int]$byMa
        why        = ($why -join ", ")
        detail     = $detail
        steps      = $st
        # 페이지 범례가 기본 기준을 적을 때 쓴다(buy-rules.json 을 바꾸면 범례도 따라 바뀌게).
        defSteps   = @($buyRules.dip.drawdownSteps | ForEach-Object { [double]$_ })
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

function Get-FearGreedAction {
    # "공포에 사고 탐욕에 팔라"는 역발상 원칙을 밴드에 그대로 얹은 것. template.html 의 FG_BANDS
    # 와 같은 문구를 써야 페이지와 메일이 서로 다른 말을 하지 않는다 — 한쪽을 고치면 다른 쪽도
    # 같이 고칠 것.
    #
    # 이건 매매 신호가 아니라 "원칙상 지금이 어느 구간인가"를 말해주는 참고 문구다. 극단적 공포는
    # 바닥 직전에도 나오지만 하락이 더 이어지는 구간에도 나오고, 공포가 깊어질수록 매수를 키우는
    # 건 하락장에서는 물타기와 같은 동작이 된다. 그래서 문구 옆에 항상 근거(지수와 전일 대비
    # 방향)를 같이 붙여서, 숫자를 보지 않고 문구만 따라가지 않도록 한다.
    param([string]$rating)
    switch ($rating) {
        "extreme fear"  { return @{ text = "적극 매수"; tone = "buy-strong" } }
        "fear"          { return @{ text = "매수 고려"; tone = "buy" } }
        "neutral"       { return @{ text = "관망";      tone = "hold" } }
        "greed"         { return @{ text = "매도 고려"; tone = "sell" } }
        "extreme greed" { return @{ text = "적극 매도"; tone = "sell-strong" } }
        default         { return $null }
    }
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
    foreach ($t in $tickers) {
        $q = if ($t.NewsQuery) { $t.NewsQuery } else { $t.DisplayName }
        if ($q) { Get-NewsUri -query $q -lang $t.NewsLang }
    }
)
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

function Resolve-NewsTranslations {
    # 전 종목의 영문 제목을 한자리에 모아 캐시를 먼저 적용하고, 남은 것만 네트워크로 보낸다.
    # 종목별로 부르던 때는 실행당 20요청이었고 전부 429 였다. 이제 캐시 적중분은 0요청이고,
    # 새 제목은 10건씩 묶여 보통 1~2요청이면 끝난다.
    param($stocks)

    $today = (Get-Date).ToString("yyyy-MM-dd")
    $cache = Import-TranslationCache
    $items = @(foreach ($s in $stocks) { foreach ($n in @($s.news)) { if ($n.needsKo) { $n } } })
    if ($items.Count -eq 0) { return }

    $titles = @($items | ForEach-Object { $_.title } | Select-Object -Unique)
    $missing = @($titles | Where-Object { -not $cache.ContainsKey($_) })
    $fetched = 0
    if ($missing.Count -gt 0) { $fetched = Invoke-TranslationBatch -texts $missing -cache $cache -today $today }
    $sharePairs = @(foreach ($s in $stocks) {
        $pat = Get-ShareNounPattern $s.symbol
        if ($pat) { foreach ($n in @($s.news)) { if ($n.needsKo) { [PSCustomObject]@{ title = $n.title; pat = $pat } } } }
    })
    $repaired = Repair-ShareTranslations -pairs $sharePairs -cache $cache -today $today
    if ($repaired) { Write-Host "  'shares'를 '공유'로 옮긴 제목 $repaired 건을 다시 번역했습니다." }

    $applied = 0
    foreach ($n in $items) {
        $hit = $cache[$n.title]
        if ($hit -and $hit.ko -and $hit.ko -ne $n.title) {
            $hit.seen = $today          # 계속 쓰이는 제목은 정리 대상에서 살아남는다
            $n.titleOriginal = $n.title
            $n.title = $hit.ko
            # 영문 기사는 호재·악재를 표시하지 않는다(위 수집 단계와 같은 이유).
            $n.sentiment = "neutral"
            $applied++
        }
    }

    # 작업용 표시라 페이지 JSON 까지 따라갈 이유가 없다.
    foreach ($n in $items) { $n.PSObject.Properties.Remove("needsKo") }

    $kept = Export-TranslationCache -cache $cache -today $today
    $pct = if ($titles.Count) { [math]::Round($applied * 100 / $items.Count) } else { 100 }
    # $applied건 처럼 쓰면 안 된다 — PowerShell 은 한글도 변수명 글자로 받아서 $applied건 이라는
    # 없는 변수를 읽고 빈 칸을 찍는다. 실제로 그렇게 찍혀서 잡았다.
    Write-Host "번역: 영문 $($items.Count)건 중 $($applied)건 한글화 ($pct%) · 신규 조회 $($fetched)건 · 캐시 $($kept)건"

    # 조용히 나빠지지 않게 한다. 지난주 이 실패는 아무 신호 없이 한 주를 갔고, 그동안 메일과
    # 페이지에는 영문 제목이 그대로 나갔다.
    if ($env:CI -and $items.Count -ge 5 -and $pct -lt 50) {
        Write-Host "::warning::영문 제목 $($items.Count)건 중 $($applied)건만 번역됨($pct%) - 번역 엔드포인트가 러너 IP를 막고 있을 수 있습니다."
    }
}

Resolve-NewsTranslations -stocks $stocks

function Test-TitleHasAny {
    param([string]$title, [string[]]$words)
    foreach ($w in $words) { if ($title.IndexOf($w, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true } }
    $false
}
# 기사 제목에서 찾을 종목 이름들: 화면 이름, 티커, 뉴스 검색어의 영문 이름(SanDisk, Nvidia 같은), 지수 별칭.
# 카드 '최근 이슈', 주목할 점의 관련 기사, 메일 종목별 상세가 모두 이 목록을 쓴다.
function Get-NewsTerms {
    param($st)
    $t = @([string]$st.name, ([string]$st.symbol -replace '^\^|\..*$|-.*$', ''))
    $raw = @($watchlistRaw | Where-Object { $_.Symbol -eq $st.symbol })[0]
    if ($raw -and $raw.NewsQuery) {
        foreach ($w in ([string]$raw.NewsQuery -split '\s+')) {
            if ($w -match '^[A-Za-z]{4,}$' -and $w -notmatch '^(stock|index|Composite|Technology)$') { $t += $w }
        }
    }
    switch ([string]$st.symbol) { "^KS11" { $t += @("코스피", "KOSPI") } "^IXIC" { $t += @("나스닥", "Nasdaq") } "^GSPC" { $t += @("S&P 500", "S&P500") } }
    @($t | Where-Object { $_ -and $_.Length -ge 2 } | Select-Object -Unique)
}
# 카드 '최근 이슈'에도 제목(번역 전 원문 포함)에 종목 이름이 있는 기사만 남기고 국내 기사를 먼저 둔다.
# 지수 카드에 'IJH 보유자는…', '민주당 스윕…' 같은 번역 기사가 붙었다(2026-11-13 점검).
foreach ($st in $stocks) {
    if (-not $st.news) { continue }
    $terms = Get-NewsTerms $st
    $keep = @($st.news | Where-Object { $_ -and $_.title -and ((Test-TitleHasAny ([string]$_.title) $terms) -or ($_.titleOriginal -and (Test-TitleHasAny ([string]$_.titleOriginal) $terms))) })
    $st.news = @(@($keep | Where-Object { -not $_.titleOriginal }) + @($keep | Where-Object { $_.titleOriginal }))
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
    @{ sym = "KRW=X";   name = "원/달러 환율";      dp = 2; suffix = "원" }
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
        [PSCustomObject]@{ dates = @($pairs.Date); series = @($pairs.Close) }
    } catch {
        Write-Warning "시장 띠 '$sym' 을 받지 못했습니다: $($_.Exception.Message)"
        $null
    }
}
# 시세가 빠진 날: Yahoo 가 어떤 날 봉의 종가를 비워 보내면(2026-11-10 코스피) 그날을 건너뛰어, 이틀 치 변화를 '하루 4.6%'로 적었다.
# 같은 시장 종목들의 최근 날짜를 모아, 마지막 두 봉 사이에 다른 종목은 거래한 날이 있으면 그날을 남긴다(d1Gap).
function Get-MarketOf {
    param([string]$sym, [string]$kind)
    if ($sym -match '\.K[SQ]$|^\^K[SQ]11$') { "kr" } elseif ($kind -eq "crypto" -or $sym -match '-(KRW|USD)$|=X$') { "" } else { "us" }
}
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
    if ($a -ge 10000) { "$sign$(($a / 10000).ToString('N2', $indInv))조원" } else { "$sign$([math]::Round($a).ToString('N0', $indInv))억원" }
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
        $fundsNote = "국내 증시 자금은 금융투자협회 서버가 $(Format-IndDate $since)부터 이 대시보드의 자동 실행에 응답하지 않아, 마지막으로 받은 값($(Format-IndDate $fundsD[-1]) 기준)을 보여 줍니다."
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
            $lines += "외국인 보유율은 $($hold[-1].ToString('0.00', $indInv))%$(if ([math]::Abs($hd) -lt 0.005) { '로 20거래일 전과 같습니다.' } else { "로 20거래일 전보다 $([math]::Abs($hd).ToString('0.00', $indInv))%p $(if ($hd -gt 0) { '높습니다' } else { '낮습니다' })." })"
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
    $itA | Add-Member -NotePropertyName stale -NotePropertyValue ([bool]($ageI -gt 8)) -Force
}
Write-Host "관련 지표: 받지 못한 것 $($indFailed.Count)건$(if ($indFailed.Count) { " ($($indFailed -join ', '))" })"

$marketStrip = @(foreach ($d in $stripDefs) {
    $inWatch = @($stocks | Where-Object { $_.symbol -eq $d.sym })[0]
    $src = if ($inWatch) { [PSCustomObject]@{ dates = $inWatch.dates; series = $inWatch.series } }
        elseif ($d.sym -eq "KRW=X") { $usdKrwSeries }
        elseif ($d.sym -eq "^VIX" -and $vixLong) { $vixLong }
        else { Get-StripSeries $d.sym }
    if (-not $src -or @($src.series).Count -lt 2) { continue }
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
        gap    = [string](Get-MissedDay $ds (Get-MarketOf $d.sym ""))
    }
})
Write-Host "시장 띠 $($marketStrip.Count)/$($stripDefs.Count)개"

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

# --- 기간별 등락·시장 대비·지금 주목할 점·다가오는 일정 ------------------------------------------
# work-dashboard 요약판과 같은 방식: 오늘·1주·1개월·연초 대비·1년 변화를 내고, 평소 변동폭(같은 기간 수익률의
# 표준편차)보다 크게 움직인 칸을 색칠할 수 있게 기준폭도 함께 넘긴다.
function Get-PerfStats {
    param($dates, $series)
    $n = @($series).Count
    if ($n -lt 3) { return $null }
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $ds = @($dates | ForEach-Object { [DateTime]::ParseExact([string]$_, "yyyy-MM-dd", $ci) })
    $vals = @($series | ForEach-Object { [double]$_ })
    $li = $n - 1
    $pctFrom = {
        param([int]$j)
        if ($j -lt 0 -or $vals[$j] -eq 0) { return $null }
        # 넷째 자리까지 둔다(2026-11-28). 둘째 자리로 먼저 줄이면 화면·메일이 첫째 자리로 다시 줄일 때 두 번 반올림돼
        # 원래 값에서 바로 줄이는 수익률 비교와 0.1씩 어긋났다(SK하이닉스 −32.8473 → −32.85 → −32.9, 수익률 비교는 −32.8).
        [math]::Round(($vals[$li] / $vals[$j] - 1) * 100, 4)
    }
    $idxBefore = {
        param([DateTime]$cut)
        $k = $li
        while ($k -ge 0 -and $ds[$k] -gt $cut) { $k-- }
        $k
    }
    $stdOf = {
        param([double]$h)
        $rs = New-Object System.Collections.Generic.List[double]
        $j = 0
        for ($i = 1; $i -le $li; $i++) {
            $cut = $ds[$i].AddDays(-$h)
            while ($j + 1 -lt $i -and $ds[$j + 1] -le $cut) { $j++ }
            if ($ds[$j] -le $cut -and $vals[$j] -ne 0) { $rs.Add(($vals[$i] / $vals[$j] - 1) * 100) }
        }
        if ($rs.Count -lt 20) { return $null }
        $mean = ($rs | Measure-Object -Average).Average
        [math]::Round([math]::Sqrt((($rs | ForEach-Object { ($_ - $mean) * ($_ - $mean) }) | Measure-Object -Sum).Sum / ($rs.Count - 1)), 2)
    }
    $sdD = & $stdOf 1
    $sdW = & $stdOf 7
    $sdM = & $stdOf 30
    $daysYtd = [math]::Max(1, ($ds[$li] - [DateTime]::new($ds[$li].Year, 1, 1)).TotalDays)
    [PSCustomObject]@{
        d1  = & $pctFrom ($li - 1)
        w1  = & $pctFrom (& $idxBefore $ds[$li].AddDays(-7))
        m1  = & $pctFrom (& $idxBefore $ds[$li].AddDays(-30))
        # 3개월(91일 전 그날 또는 그 전 마지막 종가). 화면 수익률 비교의 기본 기간과 같은 계산이다. 메일 '기간별 등락'의
        # 결론 줄과 순위 그림(mail_charts.py)에 쓴다(2026-11-28). 자료가 91일보다 짧으면 비운다.
        m3  = & $pctFrom (& $idxBefore $ds[$li].AddDays(-91))
        ytd = & $pctFrom (& $idxBefore ([DateTime]::new($ds[$li].Year - 1, 12, 31)))
        y1  = & $pctFrom (& $idxBefore $ds[$li].AddDays(-365))
        thr = [PSCustomObject]@{
            d1  = $sdD; w1 = $sdW; m1 = $sdM
            ytd = $(if ($sdM) { [math]::Round($sdM * [math]::Sqrt($daysYtd / 30), 2) } else { $null })
            y1  = $(if ($sdM) { [math]::Round($sdM * [math]::Sqrt(365 / 30), 2) } else { $null })
        }
    }
}
foreach ($st in $stocks) {
    $st | Add-Member -NotePropertyName perf -NotePropertyValue (Get-PerfStats $st.dates $st.series) -Force
}
# 시장 대비: 국내 종목은 코스피, 미국 종목은 나스닥과 최근 1개월 수익률 차이(%p).
$benchOf = @{ kr = @{ sym = "^KS11"; name = "코스피" }; us = @{ sym = "^IXIC"; name = "나스닥" } }
foreach ($st in $stocks) {
    $rel = $null; $relBase = ""
    $b = $benchOf[[string]$st.kind]
    if ($b -and $st.perf -and $null -ne $st.perf.m1) {
        $bs = @($stocks | Where-Object { $_.symbol -eq $b.sym })[0]
        if ($bs -and $bs.perf -and $null -ne $bs.perf.m1) { $rel = [math]::Round($st.perf.m1 - $bs.perf.m1, 1); $relBase = $b.name }
    }
    $st | Add-Member -NotePropertyName relM1 -NotePropertyValue $rel -Force
    $st | Add-Member -NotePropertyName relBase -NotePropertyValue $relBase -Force
}

# 오늘 움직임의 맥락. 증권 시황 기사처럼 크기를 말로 쓰고("평소 하루 움직임의 9배", 급등·급락), 언제 이후인지
# ("2024년 8월 이후 가장 큰 하루 하락", "2025년 4월 이후 가장 낮은 가격"), 며칠째인지("5거래일 연속 하락")를 붙인다.
# 자료는 카드와 같은 2년치 일봉이다. 그래서 기록 전체에서 처음이면 '최근 2년 중'이라고 적는다. 늦게 상장해 자료가 상장 첫날부터인
# 종목은 '상장 뒤'라고 적는다(상장 5개월 된 스페이스X에 '최근 1년 중'은 틀린 말이다).
function Get-MoveContext {
    param($st)
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $vals = @($st.series | ForEach-Object { [double]$_ })
    $ds = @($st.dates | ForEach-Object { [datetime]::ParseExact([string]$_, "yyyy-MM-dd", $ci) })
    $n = $vals.Count
    if ($n -lt 30) { return $null }
    $chgAt = { param($i) if ($vals[$i - 1] -eq 0) { 0.0 } else { ($vals[$i] / $vals[$i - 1] - 1) * 100 } }
    $today = & $chgAt ($n - 1)
    $thrD = if ($st.perf -and $st.perf.thr -and $st.perf.thr.d1) { [double]$st.perf.thr.d1 } else { $null }
    $ratio = if ($thrD) { [math]::Round([math]::Abs($today) / $thrD, 1) } else { $null }
    $yrs = [math]::Max(1, [int][math]::Round(($ds[-1] - $ds[0]).TotalDays / 365))
    $span = if ($st.listed) { "상장 뒤" } else { "최근 ${yrs}년 중" }
    # 하루 변화가 오늘만큼 컸던 가장 최근 날(평소의 2배 이상일 때만 본다)
    $dayRec = ""
    if ($null -ne $ratio -and $ratio -ge 2) {
        $kind = if ($today -lt 0) { "하락" } else { "상승" }
        $j = -1
        for ($i = $n - 2; $i -ge 1; $i--) {
            $c = & $chgAt $i
            if (($today -lt 0 -and $c -le $today) -or ($today -ge 0 -and $c -ge $today)) { $j = $i; break }
        }
        if ($j -lt 0) { $dayRec = "$span 가장 큰 하루 ${kind}입니다" }
        elseif (($ds[-1] - $ds[$j]).TotalDays -ge 90) { $dayRec = "$($ds[$j].Year)년 $($ds[$j].Month)월 이후 가장 큰 하루 ${kind}입니다" }
    }
    # 며칠째 같은 방향인지
    $k = 0; $dir = 0
    for ($i = $n - 1; $i -ge 1; $i--) {
        $c = & $chgAt $i
        $sg = if ($c -gt 0.0001) { 1 } elseif ($c -lt -0.0001) { -1 } else { 0 }
        if ($sg -eq 0) { break }
        if ($dir -eq 0) { $dir = $sg }
        if ($sg -ne $dir) { break }
        $k++
    }
    # 가격이 언제 이후 최고·최저인지. 업무 대시보드와 같은 규칙: 지금이 최근 120일 고점(저점)이거나 그 근처
    # (평소 한 달 움직임의 4분의 1, 최대 2% 안)이고, 그 앞에서 지금 값 이상(이하)이었던 날이 반년보다 앞일 때.
    $priceSince = $null
    $cutD = $ds[-1].AddDays(-120)
    $sdM = if ($st.perf -and $st.perf.thr -and $st.perf.thr.m1) { [double]$st.perf.thr.m1 } else { 4.0 }
    $tol = [math]::Min(2.0, 0.25 * $sdM) / 100
    $last = $vals[-1]
    $recent = @(for ($i = 0; $i -lt $n - 1; $i++) { if ($ds[$i] -ge $cutD) { $vals[$i] } })
    foreach ($pd in @("high", "low")) {
        $exact = $true
        if ($recent.Count) {
            if ($pd -eq "high") { $rm = ($recent | Measure-Object -Maximum).Maximum; if ($rm -gt $last * (1 + $tol)) { continue }; $exact = ($rm -le $last) }
            else { $rm = ($recent | Measure-Object -Minimum).Minimum; if ($rm -lt $last * (1 - $tol)) { continue }; $exact = ($rm -ge $last) }
        }
        $j = -1
        for ($i = $n - 2; $i -ge 0; $i--) {
            if ($ds[$i] -ge $cutD) { continue }
            if (($pd -eq "high" -and $vals[$i] -ge $last) -or ($pd -eq "low" -and $vals[$i] -le $last)) { $j = $i; break }
        }
        if ($j -ge 0 -and ($ds[$j] - $ds[0]).TotalDays -lt 60) { $j = -1 }
        $word = if ($pd -eq "high") { "높은" } else { "낮은" }
        $lvl = if ($exact) { "가장 $word 가격입니다" } else { "가장 $word 수준입니다" }
        if ($j -lt 0) {
            if (($ds[-1] - $ds[0]).TotalDays -ge 365) { $priceSince = [PSCustomObject]@{ dir = $pd; text = "$span $lvl"; far = $true }; break }
        } elseif (($ds[-1] - $ds[$j]).TotalDays -ge 180) {
            $priceSince = [PSCustomObject]@{ dir = $pd; text = "$($ds[$j].Year)년 $($ds[$j].Month)월 이후 $lvl"; far = (($ds[-1] - $ds[$j]).TotalDays -ge 365) }
            break
        }
    }
    [PSCustomObject]@{ today = [math]::Round($today, 2); ratio = $ratio; dayRec = $dayRec; streakDir = $dir; streak = $k; priceSince = $priceSince }
}
foreach ($st in $stocks) {
    $st | Add-Member -NotePropertyName move -NotePropertyValue (Get-MoveContext $st) -Force
}
# 급등·급락은 평소 하루 움직임의 2.5배 이상이면서 2% 넘게 움직였을 때만 쓴다(변동이 아주 작은 날의 2.5배는 큰일이 아니다).
function Test-BigMove { param($d1, $ratio) ($null -ne $d1) -and ([math]::Abs([double]$d1) -ge 2) -and ($null -ne $ratio) -and ([double]$ratio -ge 2.5) }
function Get-DayVerb {
    param([double]$p, $ratio, [bool]$mid)
    $big = Test-BigMove $p $ratio
    if ($p -ge 0) { if ($big) { if ($mid) { "급등해" } else { "급등했습니다" } } elseif ($mid) { "올라" } else { "올랐습니다" } }
    else { if ($big) { if ($mid) { "급락해" } else { "급락했습니다" } } elseif ($mid) { "내려" } else { "내렸습니다" } }
}

# 목표주가 변화. 토스증권의 '한 줄 요약'처럼 증권사 목표주가 평균이 바뀐 날을 알린다. 네이버는 그날 평균만 주므로
# 날마다 target-cache.json 에 적어 두고(봇이 커밋) 전 기록과 비교한다. 같은 날 여러 번 돌면 그날 값만 고쳐 쓴다.
# 1% 이상 바뀐 가장 최근 날을 targetChange 로 남기고, 그날이 오늘이면 지금 주목할 점에 올린다. 기록은 400일치만 둔다.
$targetCachePath = Join-Path $root "target-cache.json"
$targetCacheOriginal = if (Test-Path $targetCachePath) { [System.IO.File]::ReadAllText($targetCachePath) } else { "" }
$targetCache = @{}
if ($targetCacheOriginal) {
    try {
        ($targetCacheOriginal | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $targetCache[$_.Name] = @($_.Value) }
    } catch { Write-Warning "target-cache.json 을 읽지 못해 새로 기록합니다: $($_.Exception.Message)" }
}
foreach ($st in $stocks) {
    $tp = if ($st.consensus -and $st.consensus.targetPrice) { [double]$st.consensus.targetPrice } else { 0 }
    if ($tp -le 0) { continue }
    $hist = @(@($targetCache[$st.symbol]) | Where-Object { $_ -and $_.d -and [string]$_.d -ne $todayKstStr })
    $hist += [PSCustomObject]@{ d = $todayKstStr; v = $tp }
    $hist = @($hist | Select-Object -Last 400)
    $targetCache[$st.symbol] = $hist
    $chg = $null
    for ($j = $hist.Count - 1; $j -ge 1; $j--) {
        $from = [double]$hist[$j - 1].v
        if ($from -le 0) { continue }
        $pctT = ([double]$hist[$j].v / $from - 1) * 100
        if ([math]::Abs($pctT) -ge 1) {
            $older = @($hist[0..($j - 1)] | ForEach-Object { [double]$_.v })
            $chg = [PSCustomObject]@{
                date = [string]$hist[$j].d
                from = $from
                to   = [double]$hist[$j].v
                pct  = [math]::Round($pctT, 1)
                # 기록이 60일 넘게 쌓인 뒤에만 '가장 높은 값'을 말한다. 기록 첫 주에는 무엇이든 최고가 된다.
                recordDays = $hist.Count
                isHigh = [bool]($pctT -gt 0 -and $hist.Count -ge 60 -and [double]$hist[$j].v -gt ($older | Measure-Object -Maximum).Maximum)
            }
            break
        }
    }
    # 카드에는 2주 안에 바뀐 것만 적는다.
    if ($chg -and $chg.date -lt $nowKst.Date.AddDays(-14).ToString("yyyy-MM-dd")) { $chg = $null }
    $st | Add-Member -NotePropertyName targetChange -NotePropertyValue $chg -Force
}
# 관심종목에서 빠진 종목은 버리고, 내용이 같으면 쓰지 않는다. 종목마다 한 줄로 적어 파일이 길어지지 않게 한다.
$tcLines = @(foreach ($k in ($targetCache.Keys | Sort-Object)) {
    if (@($tickers | ForEach-Object { $_.Symbol }) -notcontains $k) { continue }
    $arr = @($targetCache[$k] | ForEach-Object { [PSCustomObject]@{ d = [string]$_.d; v = [double]$_.v } })
    "  $(ConvertTo-Json -InputObject ([string]$k) -Compress): $(ConvertTo-Json -InputObject $arr -Compress)"
})
$tcJson = "{`n" + ($tcLines -join ",`n") + "`n}`n"
if ($tcLines.Count -and $tcJson -ne $targetCacheOriginal) {
    [System.IO.File]::WriteAllText($targetCachePath, $tcJson, (New-Object System.Text.UTF8Encoding $false))
}

# 받침 유무로 조사를 고른다. 영문·숫자로 끝나면 읽는 소리로 판단한다.
function Get-Josa {
    param([string]$word, [string]$withFinal, [string]$withoutFinal)
    # 끝의 괄호 묶음은 떼고 그 앞 말로 고른다: "엔비디아(고점 대비 −25.4%, 200일선 도달)가"(괄호 앞 말 기준).
    $w = ($word -replace '(\s*[\(\[][^\(\)\[\]]*[\)\]])+\s*$', '') -replace '\s+$', ''
    if (-not $w) { return $withoutFinal }
    $ch = $w[$w.Length - 1]
    $code = [int]$ch
    if ($code -ge 0xAC00 -and $code -le 0xD7A3) {
        if ((($code - 0xAC00) % 28) -ne 0) { return $withFinal } else { return $withoutFinal }
    }
    if ("LMNRlmnr0136783".Contains([string]$ch)) { return $withFinal }
    $withoutFinal
}
# '으로/로'는 받침이 없거나 ㄹ 받침이면 '로'다(Get-Josa 는 받침 유무만 본다). 숫자는 읽는 소리로: 20 → 이십 → '으로'.
function Get-JosaRo {
    param([string]$word)
    $w = ($word -replace '(\s*[\(\[][^\(\)\[\]]*[\)\]])+\s*$', '') -replace '\s+$', ''
    if (-not $w) { return "로" }
    $ch = $w[$w.Length - 1]
    $code = [int]$ch
    if ($code -ge 0xAC00 -and $code -le 0xD7A3) { $f = ($code - 0xAC00) % 28; if ($f -eq 0 -or $f -eq 8) { return "로" } else { return "으로" } }
    if ("036".Contains([string]$ch)) { return "으로" }
    if ("LMNlmn".Contains([string]$ch)) { return "으로" }
    "로"
}
function Format-Price {
    param($v, $ccy)
    if ($ccy -eq "₩") { "{0:N0}" -f [double]$v } else { "{0:N2}" -f [double]$v }
}
# 종목 한 줄 해설(카드 가격 아래, 메일 종목 칸). 증권 앱의 AI 종목 요약처럼 '지금 어떤 흐름이고 다음 매수 기준선이
# 어디인지'를 문장으로 적는다. AI 를 부르지 않고 이 스크립트가 계산한 값으로 만든다. 문장: 추세, 매수 신호(있을 때),
# 아래로 가장 가까운 매수 기준선(이평선·분할 매수 기준 중 현재가 바로 아래 값).
# 분할 단계의 행동 이름(2026-11-28, 사용자 요청: '가장 깊은 단계' 같은 표현 대신 '적극 매수' 같은 매매 용어).
# 표시(분할 N단계)는 신호 기록·과거 검증·화면이 함께 쓰는 이름이라 그대로 두고, 문장에서 뜻을 이 이름으로 말한다.
# '추천'은 쓰지 않는다. 화면과 메일이 '본인 매매 기준을 그대로 적용한 표시이며 매매를 권하는 것이 아닙니다'라고 말하기 때문이다.
function Get-StageAct { param([int]$lv) switch ($lv) { 3 { "적극 매수" } 2 { "추가 매수" } 1 { "1차 매수" } default { "관망" } } }

function Get-StockComment {
    # 카드 위 해설은 카드의 다른 곳에 없는 말만 한다(2026-11-13 점검). 추세는 그림 위 추세 줄이, 분할 단계와 이평선 도달은
    # 시세 옆 표시가 이미 말하므로 여기서는 뺀다. 남는 것은 '고점 근처에서 닿아 참고로만 본다'와 '다음 매수 기준선'이다.
    param($st)
    $out = @()
    $series = @($st.series | ForEach-Object { [double]$_ })
    if ($series.Count -lt 2) { return "" }
    $last = $series[-1]
    $ccy = [string]$st.currency
    $dip = $st.dip
    $hit = @($st.maLevels | Where-Object { $_ -and $_.buySignal })
    $refHit = @($st.maLevels | Where-Object { $_ -and $_.refSignal })
    if (-not $hit.Count -and $refHit.Count) {
        $out += "$($refHit[0].window)일선에 닿았지만 52주 고점보다 $(([double]$st.ddNow).ToString('0.0'))%만 낮아 참고로만 봅니다."
    }
    # 아래로 가장 가까운 매수 기준선. 이평선(20·60·180, 분할 매수의 120·200)과 분할 매수 하락 기준을 모아 현재가 바로 아래 값을 고른다.
    $cands = New-Object System.Collections.ArrayList
    # 이평선은 그 값까지 내려가면 52주 고점보다 maMinDrawdownPct% 넘게 낮아지는 경우만 매수 기준선이다(아니면 '참고' 도달이 된다).
    $maCap = if ($st.rangeHigh) { [double]$st.rangeHigh * (1 - [double]$buyRules.maMinDrawdownPct / 100) } else { [double]::MaxValue }
    foreach ($l in @($st.maLevels | Where-Object { $_ -and [double]$_.value -le $maCap })) { [void]$cands.Add([PSCustomObject]@{ name = "$($l.window)일선"; v = [double]$l.value; stage = 0; ma = $true }) }
    if ($dip) {
        # 분할 매수 기준선은 지금 단계보다 높은 단계의 것만 '다음' 기준선이다(이미 지나온 낮은 단계 기준선은 뺀다).
        $lvlNow = [int]$dip.level
        $kMa = 0
        foreach ($w in @($dip.maSteps)) {
            $kMa++
            if ($kMa -le $lvlNow) { continue }
            if (@($cands | Where-Object { $_.name -eq "${w}일선" }).Count) { continue }
            $ma = Get-MovingAverage -series $series -window ([int]$w)
            if ($null -ne $ma[-1]) { [void]$cands.Add([PSCustomObject]@{ name = "${w}일선"; v = [double]$ma[-1]; stage = $kMa; ma = $true }) }
        }
        if ($st.rangeHigh) {
            $k = 0
            foreach ($stp in @($dip.steps | Select-Object -First 3)) {
                $k++
                if ($k -le $lvlNow) { continue }
                [void]$cands.Add([PSCustomObject]@{ name = "분할 ${k}단계"; v = [double]$st.rangeHigh * (1 - [double]$stp / 100); stage = $k; ma = $false })
            }
        }
    }
    # 이미 닿아 있는 선(현재가 1% 안)은 '다음' 기준선이 아니다.
    $below = @($cands | Where-Object { $_.v -lt $last * 0.99 } | Sort-Object v -Descending)
    if ($below.Count) {
        $b = $below[0]
        $gap = (1 - $b.v / $last) * 100
        # 값 뒤에 조사를 붙이지 않는다(숫자 끝자리에 따라 '로/으로'가 바뀐다). '부터', '에'만 붙인다.
        # 2026-11-28: '다음 매수 기준선은 현재가보다 8.1% 아래인 분할 매수 2단계 기준(고점 대비 −20%, 22,178.20)입니다'를
        # '현재가보다 8.1% 아래인 22,178.20부터 추가 매수 구간(분할 2단계)입니다'처럼 가격과 할 일을 먼저 말하게 바꿨다.
        $px = "$ccy$(Format-Price $b.v $ccy)"
        $gapTxt = "현재가보다 $($gap.ToString('0.0'))% 아래인"
        $out += if ($b.stage -ge 1 -and -not $b.ma) { "$gapTxt ${px}부터 $(Get-StageAct $b.stage) 구간(분할 $($b.stage)단계)입니다." }
            elseif ($b.stage -ge 1) { "$gapTxt $($b.name)(${px})에 닿으면 $(Get-StageAct $b.stage) 구간(분할 $($b.stage)단계)입니다." }
            else { "$gapTxt $($b.name)(${px})에 닿으면 이평선 매수 기준입니다." }
    }
    # '아래에 남은 매수 기준선은 없습니다'는 할 일이 없다는 말이라 적지 않는다.
    $out -join " "
}
foreach ($st in $stocks) {
    $st | Add-Member -NotePropertyName comment -NotePropertyValue (Get-StockComment $st) -Force
}

# 과거 검증 성적(backtest-stats.json, backtest/backtest.py 가 만든다). 지금 켜진 신호마다 그 분야(지수, 개별 종목, 레버리지 ETF,
# 코인)의 과거 10년 성적을 붙인다: 이 신호 뒤 1년이 지나 몇 번 중 몇 번 올랐는지와 아무 날이나 샀을 때의 오른 비율. 5건 미만이면
# 우연일 수 있어 붙이지 않는다. 규칙을 바꾸면 backtest.py 를 다시 돌려 이 파일을 새로 만든다.
$btStats = $null
$btPath = Join-Path $root "backtest-stats.json"
if (Test-Path $btPath) {
    try { $btStats = Get-Content -Path $btPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Write-Warning "backtest-stats.json 을 읽지 못해 과거 성적 없이 만듭니다: $($_.Exception.Message)" }
}
function Get-StatGroup {
    param($st)
    if ($st.kind -eq "index") { "지수" } elseif ($st.kind -eq "crypto") { "코인" } elseif ($st.group -eq "레버리지 ETF") { "레버리지 ETF" } else { "개별 종목" }
}
function Get-CompareWord {
    param($a, $b)
    $d = [double]$a - [double]$b
    # 조사까지 돌려준다. '…샀을 때(62%)보다 비슷했습니다'처럼 어색한 문장이 나갔다(2026-11-11 점검).
    if ($d -ge 5) { "보다 높았습니다" } elseif ($d -le -5) { "보다 낮았습니다" } else { "와 비슷했습니다" }
}
function Get-SignalStat {
    param($st, [string]$signal)
    if (-not $btStats -or -not $btStats.groups) { return $null }
    $g = Get-StatGroup $st
    $go = $btStats.groups.$g
    if (-not $go) { return $null }
    $x = $go.$signal
    if (-not $x -or [int]$x.n -lt 5) { return $null }
    $mae = if ($null -ne $x.mae3) { [math]::Abs([double]$x.mae3).ToString("0.0") } else { $null }
    [PSCustomObject]@{
        group = $g; signal = $signal; n = [int]$x.n; up = [int]$x.up; hit = [int]$x.hit; baseHit = [int]$x.baseHit; pct1y = [int]$x.pct1y
        since = [string]$btStats.since
        # 카드·메일: 두 문장. 주목할 점: 한 문장(short).
        # 카드에서는 굵은 '과거 10년 성적' 뒤에 붙는다.
        # '87%(평소 71%)'처럼 숫자만 두지 않고 평소보다 높았는지 낮았는지를 말로 붙인다(차이 5%p 안은 '비슷').
        text  = "$($g)에서 같은 신호는 $($x.n)번 나왔고 1년 뒤 $($x.up)번($($x.hit)%) 올랐습니다. 평소(날마다 샀을 때 $($x.baseHit)%)$(Get-CompareWord $x.hit $x.baseHit)." +
                $(if ($mae) { " 산 뒤 3개월 안에 보통 $mae% 더 내려갔습니다." } else { "" })
        short = "같은 신호 뒤 1년 보유하면 $($x.hit)%가 올랐습니다(평소 $($x.baseHit)%)."
    }
}
foreach ($st in $stocks) {
    $dipStat = $null
    if ($st.dip -and [int]$st.dip.level -ge 1) { $dipStat = Get-SignalStat $st "분할 $($st.dip.level)단계" }
    $lvAll = @($st.maLevels | Where-Object { $_ })
    $maStat = $null
    if (@($lvAll | Where-Object { $_.buySignal }).Count) { $maStat = Get-SignalStat $st "이평선 매수 기준" }
    elseif (@($lvAll | Where-Object { $_.refSignal }).Count) { $maStat = Get-SignalStat $st "이평선 참고" }
    $st | Add-Member -NotePropertyName signalStats -NotePropertyValue ([PSCustomObject]@{ dip = $dipStat; ma = $maStat }) -Force
}

# 지금 주목할 점(페이지 맨 위, 메일 맨 위). 실적 발표 임박, 52주 신고가·신저가, 이동평균 교차, 거래량 급증,
# 평소보다 큰 하루 등락, 알림가 돌파·이탈, 시장보다 크게 강하거나 약한 종목을 문장으로 모은다.
$pageHighlights = New-Object System.Collections.ArrayList
function Add-Highlight {
    # kind 는 메일이 고를 때 쓴다. 'dipGroup'(단계별로 묶은 줄)은 메일의 '오늘의 매수 단계' 상자와 겹쳐 메일에서는 뺀다.
    param([string]$tag, [string]$text, [double]$priority, [string]$symbol, [string]$kind = "")
    [void]$pageHighlights.Add([PSCustomObject]@{ tag = $tag; text = $text; priority = $priority; symbol = $symbol; kind = $kind })
}
foreach ($st in $stocks) {
    $nm = [string]$st.name
    $topic = "$nm$(Get-Josa $nm '은' '는')"
    $lastV = [double]$st.series[-1]
    $prevV = [double]$st.series[-2]
    if ($st.earnings -and $st.earnings.date) {
        $eDate = [datetime]::ParseExact($st.earnings.date, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)
        $dLeft = ($eDate - $nowKst.Date).Days
        if ($dLeft -ge 0 -and $dLeft -le 3) {
            $when = if ($dLeft -eq 0) { "오늘" } elseif ($dLeft -eq 1) { "내일" } else { "${dLeft}일 뒤" }
            $timing = if ($st.earnings.timing) { " $($st.earnings.timing)" } else { "" }
            Add-Highlight "실적" "$topic $when($($eDate.Month)/$($eDate.Day)$timing, 현지 기준) 실적을 발표합니다." (90 - $dLeft) $st.symbol
        }
    }
    # 1년보다 앞의 날까지 거슬러 갈 때만 '언제 이후'를 붙인다(52주 신고가와 같은 말이 되지 않게).
    $farSince = if ($st.move -and $st.move.priceSince -and $st.move.priceSince.far) { $st.move.priceSince } else { $null }
    if ($st.rangeHigh -and $lastV -ge [double]$st.rangeHigh * 0.999) {
        Add-Highlight "신고가" "$topic 52주 신고가를 기록했습니다.$(if ($farSince -and $farSince.dir -eq 'high') { " $($farSince.text)" })" 95 $st.symbol
    } elseif ($st.rangeLow -and $lastV -le [double]$st.rangeLow * 1.001) {
        Add-Highlight "신저가" "$topic 52주 신저가를 기록했습니다.$(if ($farSince -and $farSince.dir -eq 'low') { " $($farSince.text)" })" 95 $st.symbol
    } elseif ($st.rangeHigh -and $lastV -ge [double]$st.rangeHigh * 0.97) {
        $gapHi = ([double]$st.rangeHigh / $lastV - 1) * 100
        Add-Highlight "신고가" "$topic 52주 고점까지 $($gapHi.ToString('0.0'))% 남았습니다." 55 $st.symbol
    }
    # 5거래일 이상 같은 방향(시황 기사의 'n거래일 연속 하락')
    if ($st.move -and $st.move.streak -ge 5) {
        $upS = $st.move.streakDir -gt 0
        Add-Highlight $(if ($upS) { "연속 상승" } else { "연속 하락" }) "$topic $($st.move.streak)거래일 연속 $(if ($upS) { '올랐습니다' } else { '내렸습니다' })." (60 + $st.move.streak) $st.symbol
    }
    if ($st.cross -eq "golden") { Add-Highlight "추세" "$($nm)에서 골든크로스가 나왔습니다(20일선이 60일선 위로)." 80 $st.symbol }
    elseif ($st.cross -eq "dead") { Add-Highlight "추세" "$($nm)에서 데드크로스가 나왔습니다(20일선이 60일선 아래로)." 80 $st.symbol }
    if ($st.volumeRatio -and [double]$st.volumeRatio -ge 2) {
        Add-Highlight "거래량" "$($nm) 거래량이 최근 20거래일 평균의 $(([double]$st.volumeRatio).ToString('0.0'))배입니다." 70 $st.symbol
    }
    if ($st.perf -and $null -ne $st.perf.d1) {
        $d1 = [double]$st.perf.d1
        $big = [math]::Max(5, $(if ($st.perf.thr.d1) { 2 * [double]$st.perf.thr.d1 } else { 5 }))
        if ([math]::Abs($d1) -ge $big) {
            $tagMv = if ($d1 -ge 0) { "급등" } else { "급락" }
            $mvRatio = if ($st.move) { $st.move.ratio } else { $null }
            # 짧은 문장 셋(…올랐습니다. 평소 …배입니다. … 이후 가장 큰 하루 상승입니다.)을 둘로 줄인다. 배수는 괄호로.
            $ratioTxt = if ($null -ne $mvRatio -and [double]$mvRatio -ge 2) { "(평소 하루 움직임의 $(([double]$mvRatio).ToString('0.0'))배)" } else { "" }
            $recTxt = if ($st.move -and $st.move.dayRec) { " $($st.move.dayRec)." } else { "" }
            Add-Highlight $tagMv "$topic 하루 만에 $([math]::Abs($d1).ToString('0.0'))% $(Get-DayVerb $d1 $mvRatio $false)$ratioTxt.$recTxt" (85 + [math]::Abs($d1) / 10) $st.symbol
        }
    }
    if ($null -ne $st.alertBelow -and $lastV -le [double]$st.alertBelow -and $prevV -gt [double]$st.alertBelow) {
        Add-Highlight "알림가" "$topic 알림가 $($st.currency)$(Format-Price $st.alertBelow $st.currency) 아래로 내려갔습니다." 110 $st.symbol
    }
    if ($null -ne $st.alertAbove -and $lastV -ge [double]$st.alertAbove -and $prevV -lt [double]$st.alertAbove) {
        Add-Highlight "알림가" "$topic 알림가 $($st.currency)$(Format-Price $st.alertAbove $st.currency) 위로 올라갔습니다." 110 $st.symbol
    }
    # 이평선 도달 매수 기준
    $lv = @($st.maLevels | Where-Object { $_ })
    $hit = @($lv | Where-Object { $_.buySignal })
    if ($hit.Count) {
        $names = ($hit | ForEach-Object { "$($_.window)일선" }) -join "과 "
        $first = $hit[0]
        $priceTxt = "$($st.currency)$(Format-Price $first.value $st.currency)"
        $slopeTxt = if ($first.slopeUp) { "오르는 중인" } else { "내려가는 중인" }
        $hitTxt = if ($first.intraday) { "장중 $slopeTxt $names($priceTxt)까지 내려왔다가 $(([double]$first.gapPct).ToString('0.0'))% 위에서 마감했습니다" } else { "$slopeTxt $names($priceTxt)에 닿았습니다" }
        $stTxt = if ($st.signalStats.ma) { " $($st.signalStats.ma.short)" } else { "" }
        Add-Highlight "매수 기준" "$topic $hitTxt. 이평선 도달 매수 기준에 해당합니다.$stTxt" (105 + $(if ($first.firstTouch) { 3 } else { 0 })) $st.symbol
    } elseif (@($lv | Where-Object { $_.refSignal }).Count) {
        # 고점 근처에서 닿은 경우. 과거 검증에서 아무 날이나 산 것과 결과가 같아 낮은 순위로만 올린다.
        $ref = @($lv | Where-Object { $_.refSignal })[0]
        $stTxt = if ($st.signalStats.ma) { " $($st.signalStats.ma.short)" } else { "" }
        Add-Highlight "이평선 참고" "$topic $($ref.window)일선에 닿았지만 52주 고점보다 $(([double]$st.ddNow).ToString('0.0'))%만 내려 매수 기준(고점 대비 $($buyRules.maMinDrawdownPct)% 넘게 하락)에는 들지 않습니다." 46 $st.symbol
    } elseif ([double]$st.ddNow -ge [double]$buyRules.maMinDrawdownPct) {
        # 매수 대기는 닿으면 '매수 기준'이 되는 경우(고점보다 충분히 내려온 상태)만 알린다.
        $near = @($lv | Where-Object { $_.state -eq "near" } | Sort-Object gapPct | Select-Object -First 1)
        if ($near.Count) {
            Add-Highlight "매수 대기" "$topic $($near[0].window)일선까지 $(([double]$near[0].gapPct).ToString('0.0'))% 남았습니다." (62 - [double]$near[0].gapPct) $st.symbol
        }
    }
    # 분할 매수 단계가 오늘 오른 종목은 한 줄씩 올린다. 이미 그 단계에 있던 종목은 아래 루프 뒤에서 단계별로 묶는다.
    $dip = $st.dip
    if ($dip -and $dip.level -ge 1 -and $dip.firstDay) {
        $ddPart = "52주 고점보다 $(([double]$dip.dd).ToString('0.0'))%"
        $how = if ($dip.byDrawdown -and $dip.byMa) { "$ddPart 내려오고 $($dip.byMa)일선에 닿아" }
            elseif ($dip.byMa) { "$($dip.byMa)일선에 닿아" } else { "$ddPart 내려와" }
        $prio = switch ([int]$dip.level) { 3 { 118 } 2 { 108 } default { 92 } }
        $stTxt = if ($st.signalStats.dip) { " $($st.signalStats.dip.short)" } else { "" }
        Add-Highlight $dip.label "$topic 오늘 $how $(Get-StageAct ([int]$dip.level)) 구간에 들어왔습니다.$stTxt" $prio $st.symbol
    }
    $tc = $st.targetChange
    if ($tc -and $tc.date -eq $todayKstStr) {
        $tcWord = if ($tc.pct -gt 0) { "올랐습니다" } else { "내렸습니다" }
        $tcHigh = if ($tc.isHigh) { " 기록을 모은 $($tc.recordDays)일 중 가장 높습니다." } else { "" }
        Add-Highlight "목표주가" "$($nm) 증권사 목표주가 평균이 $([math]::Abs([double]$tc.pct).ToString('0.0'))% ${tcWord}($($st.currency)$(Format-Price $tc.from $st.currency)에서 $($st.currency)$(Format-Price $tc.to $st.currency)).$tcHigh" (72 + [math]::Min(10, [math]::Abs([double]$tc.pct))) $st.symbol
    }
    if ($null -ne $st.relM1 -and [math]::Abs([double]$st.relM1) -ge 15) {
        $relWord = if ($st.relM1 -ge 0) { "강했습니다" } else { "약했습니다" }
        Add-Highlight "시장 대비" "$topic 최근 1개월 $($st.relBase)보다 $([math]::Abs([double]$st.relM1).ToString('0.0'))%p $relWord." (40 + [math]::Abs([double]$st.relM1) / 10) $st.symbol
    }
}
# 이미 2단계 이상에 있던 종목은 단계별로 한 줄에 묶는다. 하락장에서는 여러 종목이 한꺼번에 같은 단계에 머물러서, 한 종목씩
# 올리면 지금 주목할 점이 이 표시로 가득 찬다. 1단계는 흔해서 오른 날에만 올린다.
foreach ($lvl in 3, 2) {
    $grp = @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -eq $lvl -and -not $_.dip.firstDay } | Sort-Object { [double]$_.dip.dd } -Descending)
    if (-not $grp.Count) { continue }
    $grpLabel = $grp[0].dip.label
    $prioGrp = if ($lvl -eq 3) { 100 } else { 94 }
    if (-not @($grp | Where-Object { $_.dip.byMa }).Count) {
        # 모두 고점 대비 하락으로 이 단계가 된 경우: '52주 고점 대비 A −48.9%, B −41.2%로'처럼 기준을 한 번만 적는다.
        $items = @($grp | ForEach-Object { "$($_.name) −$(([double]$_.dip.dd).ToString('0.0'))%" })
        Add-Highlight $grpLabel "52주 고점 대비 $($items -join ', ')로 $(Get-StageAct $lvl) 구간입니다." $prioGrp $grp[0].symbol "dipGroup"
    } else {
        $items = @($grp | ForEach-Object { "$($_.name)($($_.dip.why))" })
        Add-Highlight $grpLabel "$($items -join ', ')$(Get-Josa $items[-1] '이' '가') $(Get-StageAct $lvl) 구간입니다." $prioGrp $grp[0].symbol "dipGroup"
    }
}
# 관련 지표(2026-11-23). 메모리 현물가가 크게 움직였을 때(칩은 하루 3%, 모듈·웨이퍼는 한 주 5% 이상), 외국인이 한 종목을
# 5거래일 이상 한쪽으로 매매했을 때, 빚투·예탁금이 최근 3년 중 가장 많거나 적을 때. 조사일이 오래된 값은 올리지 않는다.
foreach ($mi in @($indicators.memory)) {
    if ($null -eq $mi.chg -or -not $mi.date) { continue }
    $ageM = ($nowKst.Date - [datetime]::ParseExact([string]$mi.date, "yyyy-MM-dd", $indInv)).Days
    $isDay = $mi.cadence -eq "day"
    if ($ageM -gt $(if ($isDay) { 4 } else { 8 })) { continue }
    $c = [double]$mi.chg
    if ([math]::Abs($c) -lt $(if ($isDay) { 3 } else { 5 })) { continue }
    Add-Highlight "메모리 가격" "$($mi.say)$(Get-Josa $mi.say '이' '가') $($mi.valueText)$(Get-JosaRo $mi.valueText) $(if ($isDay) { '전일' } else { '전주' })보다 $(Format-IndPct $c)% $(if ($c -gt 0) { '올랐습니다' } else { '내렸습니다' })." (72 + [math]::Min(10, [math]::Abs($c) / 2)) ""
}
foreach ($fi in @($indicators.foreign)) {
    if ([int]$fi.streak -lt 5) { continue }
    $wF = if ([int]$fi.streakDir -gt 0) { "순매수" } else { "순매도" }
    Add-Highlight "외국인" "외국인이 $($fi.name)$(Get-Josa $fi.name '을' '를') $($fi.streak)거래일 연속 ${wF}했습니다." (60 + [math]::Min(15, [int]$fi.streak)) $fi.symbol
}
foreach ($fu in @($indicators.funds | Where-Object { $_.key -eq "credit" -or $_.key -eq "deposit" })) {
    if (-not ($fu.high3y -or $fu.low3y) -or -not $fu.date) { continue }
    if (($nowKst.Date - [datetime]::ParseExact([string]$fu.date, "yyyy-MM-dd", $indInv)).Days -gt 6) { continue }
    Add-Highlight "증시 자금" "$($fu.say)$(Get-Josa $fu.say '이' '가') $(Format-IndDate $fu.date) 기준 $($fu.valueText)으로 최근 3년 중 가장 $(if ($fu.high3y) { '많습니다' } else { '적습니다' })." 66 ""
}
# 왜 움직였나. Perplexity·구글 금융의 시장 요약처럼 숫자 옆에 이유를 둔다. 종목마다 가장 위에 오는 한 줄에만
# 그 종목의 최근 3일 안 기사 제목을 하나 붙인다. 이미 받아 둔 뉴스(번역 끝난 제목)를 쓰므로 AI 를 부르지 않는다.
# 여러 종목을 묶은 줄(dipGroup)과 일정을 알리는 실적 줄에는 붙이지 않는다.
$newsCut = $nowKst.Date.AddDays(-3).ToString("yyyy-MM-dd")
$newsSeen = @{}
foreach ($h in @($pageHighlights | Sort-Object priority -Descending)) {
    if (-not $h.symbol -or $h.kind -eq "dipGroup" -or $h.tag -eq "실적" -or $newsSeen.ContainsKey($h.symbol)) { continue }
    $newsSeen[$h.symbol] = $true
    $stH = @($stocks | Where-Object { $_.symbol -eq $h.symbol })[0]
    if (-not $stH) { continue }
    # 제목에 그 종목 이름이나 티커(지수는 코스피·나스닥 같은 이름)가 있는 기사만 붙이고, 번역하지 않은 국내 기사를 먼저 쓴다.
    # 'S&P 500 데드크로스' 줄에 'Ingram Micro, S&P SmallCap 600 편입' 같은 기사가 붙었다(2026-11-12).
    $terms = Get-NewsTerms $stH
    $cands = @($stH.news | Where-Object { $_ -and $_.title -and [string]$_.date -ge $newsCut -and (Test-TitleHasAny ([string]$_.title) $terms) })
    # 주목할 점에는 국내 기사만 붙인다. 번역 제목이 '…인류 경쟁이 심화됨에 따라'(Anthropic 오역), '…401(k)가 큰 손실로부터…'처럼
    # 뜻이 통하지 않거나 줄과 상관없는 글이 많았다(2026-11-12). 종목별 상세에는 번역 기사도 남는다.
    $koNews = @($cands | Where-Object { -not $_.titleOriginal })
    $nw = if ($koNews.Count) { $koNews[0] } else { $null }
    if ($nw) {
        $h | Add-Member -NotePropertyName news -NotePropertyValue ([PSCustomObject]@{ title = [string]$nw.title; link = [string]$nw.link; source = [string]$nw.source; date = [string]$nw.date }) -Force
    }
}
# 메일은 묶음 줄을 빼고 다시 고르므로 자르기 전 목록을 남겨 둔다.
$allHighlights = @($pageHighlights)
$pageHighlights = @($pageHighlights | Sort-Object priority -Descending | Select-Object -First 8)
if ($pageHighlights.Count -eq 0) {
    $pageHighlights = @([PSCustomObject]@{ tag = "전체"; text = "평소보다 크게 움직인 종목이나 가까운 실적 발표는 없습니다."; priority = 0; symbol = "" })
}

# 다가오는 일정(120일): market-calendar.json 의 시장 일정(FOMC, CPI, 금통위, 휴장일)에 미국 종목 실적 발표일을 더한다.
$scheduleItems = New-Object System.Collections.ArrayList
$calPath = Join-Path $root "market-calendar.json"
$horizonEnd = $nowKst.Date.AddDays(120)
if (Test-Path $calPath) {
    try {
        $cal = Get-Content -Path $calPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($ev in @($cal.events)) {
            if (-not $ev.date -or -not $ev.title) { continue }
            $evStart = [datetime]::ParseExact([string]$ev.date, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)
            $evEnd = if ($ev.end) { [datetime]::ParseExact([string]$ev.end, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture) } else { $evStart }
            if ($evEnd -lt $nowKst.Date -or $evStart -gt $horizonEnd) { continue }
            [void]$scheduleItems.Add([PSCustomObject]@{ date = [string]$ev.date; end = $evEnd.ToString("yyyy-MM-dd"); kind = [string]$ev.kind
                market = [string]$ev.market; title = [string]$ev.title; note = [string]$ev.note })
        }
    } catch { Write-Warning "market-calendar.json 을 읽지 못했습니다: $($_.Exception.Message)" }
}
foreach ($st in $stocks) {
    if (-not $st.earnings -or -not $st.earnings.date) { continue }
    $eDate = [datetime]::ParseExact($st.earnings.date, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)
    if ($eDate -lt $nowKst.Date -or $eDate -gt $horizonEnd) { continue }
    $noteParts = @()
    if ($st.earnings.timing) { $noteParts += $st.earnings.timing }
    $noteParts += $(if ($st.earnings.confirmed) { "확정" } else { "추정(바뀔 수 있음)" })
    $noteParts += "현지 날짜"
    [void]$scheduleItems.Add([PSCustomObject]@{ date = [string]$st.earnings.date; end = [string]$st.earnings.date; kind = "실적"
        market = "미국"; title = "$($st.name) 실적 발표"; note = ($noteParts -join ", "); symbol = $st.symbol })
}
$scheduleItems = @($scheduleItems | Sort-Object date)

# --- 고도화 1~3단계(2026-11-29): 시장 국면, 과거와 비교, 요즘 이슈와 일정의 볼 점 ------------------------------
# 사용자 요청: "주식대시보드도 이런 계획을 기반으로 … 고도화가 가능한지 검토" 뒤 "1단계부터 3단계까지 순차적으로 다 적용"(ROADMAP.md).
# 부동산 대시보드 고도화와 같은 틀이다(방향 → 근거 → 이슈). 계산은 모두 이 구역 한 곳에서 하고, 화면(REGIME, HISTORY, TOPICS,
# SCHEDULE 의 why)과 메일이 같은 값과 같은 문장을 쓴다. 앞날을 단정하지 않고 지금 값과 지난 기록만 적는다. 매매 권유가 아니다.
# 이 구역이 실패해도 나머지 화면과 메일은 그대로 나가게 단계마다 try 로 감싼다($ErrorActionPreference 가 Stop 이다).
$invC = [Globalization.CultureInfo]::InvariantCulture
# 변화율(공통 규칙 4): 10% 이상은 정수, 그 밖은 소수 첫째 자리, 0.0%는 '보합'. -pair 는 나란히 적는 값이라 소수 첫째 자리로 맞춘다.
function Format-Pct1 {
    param($v, [switch]$pair)
    if ($null -eq $v) { return "–" }
    $x = [double]$v
    if ([math]::Round($x, 1) -eq 0) { return "보합" }
    $a = [math]::Abs($x)
    $t = if ($a -ge 9.95 -and -not $pair) { [math]::Round($a).ToString("0", $invC) } else { $a.ToString("0.0", $invC) }
    "$(if ($x -gt 0) { '+' } else { '−' })$t%"
}
$stripMap = @{}
foreach ($x in @($marketStrip)) { $stripMap[[string]$x.symbol] = $x }
function Get-StripMonth {
    # 맨 위 시장 칸의 작은 그래프(최근 1개월) 첫 값과 지금 값의 차이. -bp 는 금리(0.01%p), 아니면 %.
    param([string]$sym, [switch]$bp)
    $x = $stripMap[$sym]
    if (-not $x -or @($x.spark).Count -lt 2) { return $null }
    $a = [double]@($x.spark)[0]; $b = [double]$x.last
    if ($bp) { [math]::Round(($b - $a) * 100) } elseif ($a) { [math]::Round(($b / $a - 1) * 100, 2) } else { $null }
}
function Get-SmaAt {
    # i 번째 날까지 n 일 단순 평균(앞 자료가 모자라면 $null). pre 는 누적 합(pre[k] = 0..k-1 합).
    param($pre, [int]$i, [int]$n)
    if ($i + 1 -lt $n) { return $null }
    ($pre[$i + 1] - $pre[$i + 1 - $n]) / $n
}
function Get-PrefixSum { param([double[]]$a) $p = New-Object double[] ($a.Count + 1); for ($i = 0; $i -lt $a.Count; $i++) { $p[$i + 1] = $p[$i] + $a[$i] }; , $p }
# 국면: 52주 고점 대비 하락률(dd, 양수 %)과 종가가 200일선 위인지. 고점보다 10% 낮으면 조정, 20% 낮으면 약세장이라고 부르는 증권가 관례를 따른다.
# 고점 근처(10% 안)에서 200일선 아래면 횡보장이다. 기준값은 미리 정한 이것 하나이고 과거 성적을 보고 고르지 않았다.
$REG_W = @{ bull = "상승장"; side = "횡보장"; corr = "조정"; bear = "약세장" }
function Get-RegimeKey { param([double]$dd, [bool]$above200) if ($dd -ge 20) { "bear" } elseif ($dd -ge 10) { "corr" } elseif ($above200) { "bull" } else { "side" } }

# ---- 1단계: 시장 국면(나스닥, S&P 500, 코스피) ----
$regimes = @()
try {
    $fgScore = if ($fearGreed) { [double]$fearGreed.score } else { $null }
    $vixNow = if ($stripMap.ContainsKey("^VIX")) { [double]$stripMap["^VIX"].last } else { $null }
    $tnx1m = Get-StripMonth "^TNX" -bp
    $dxy1m = Get-StripMonth "DX-Y.NYB"
    $krw1m = Get-StripMonth "KRW=X"
    $regimes = @(foreach ($ri in @(@{ sym = "^IXIC"; name = "나스닥" }, @{ sym = "^GSPC"; name = "S&P 500" }, @{ sym = "^KS11"; name = "코스피" })) {
        $s0 = @($stocks | Where-Object { $_.symbol -eq $ri.sym })[0]
        if (-not $s0 -or @($s0.series).Count -lt 260) { continue }
        [double[]]$ser = @($s0.series | ForEach-Object { [double]$_ })
        $ds = @($s0.dates)
        $n = $ser.Count; $cl = $ser[$n - 1]
        $pre = Get-PrefixSum $ser
        $m200 = Get-SmaAt $pre ($n - 1) 200; $m20 = Get-SmaAt $pre ($n - 1) 20; $m60 = Get-SmaAt $pre ($n - 1) 60
        $dd = [double]$s0.ddNow
        $d200 = ($cl / $m200 - 1) * 100
        $key = Get-RegimeKey $dd ($cl -ge $m200)
        # 함께 보는 지표: 오르는 쪽(1), 내리는 쪽(-1), 중립(0). 기준은 미리 정한 값이다(README '시장 국면').
        $F = New-Object System.Collections.ArrayList
        $dir200 = if ($d200 -gt 1) { 1 } elseif ($d200 -lt -1) { -1 } else { 0 }
        [void]$F.Add([PSCustomObject]@{ g = "추세"; label = $(if ($dir200 -gt 0) { "200일선 위" } elseif ($dir200 -lt 0) { "200일선 아래" } else { "200일선 근처" }); dir = $dir200
            t = "종가가 200일선보다 $([math]::Abs($d200).ToString('0.0', $invC))% $(if ($d200 -ge 0) { '위' } else { '아래' })" })
        $dirMa = if ($m20 -ge $m60) { 1 } else { -1 }
        [void]$F.Add([PSCustomObject]@{ g = "추세"; label = $(if ($dirMa -gt 0) { "단기 상승세" } else { "단기 하락세" }); dir = $dirMa
            t = "20일선이 60일선보다 $(if ($dirMa -gt 0) { '위' } else { '아래' })" })
        if ($null -ne $vixNow) {
            $dv = if ($vixNow -lt 20) { 1 } elseif ($vixNow -gt 30) { -1 } else { 0 }
            [void]$F.Add([PSCustomObject]@{ g = "심리"; label = $(if ($dv -gt 0) { "VIX 낮음" } elseif ($dv -lt 0) { "VIX 높음" } else { "VIX 보통" }); dir = $dv
                t = "VIX $($vixNow.ToString('0.0', $invC))(20 아래는 안정, 30 위는 불안)" })
        }
        if ($null -ne $fgScore) {
            $df = if ($fgScore -ge 55) { 1 } elseif ($fgScore -lt 45) { -1 } else { 0 }
            [void]$F.Add([PSCustomObject]@{ g = "심리"; label = $(if ($df -gt 0) { "탐욕" } elseif ($df -lt 0) { "공포" } else { "공포·탐욕 중립" }); dir = $df
                t = "CNN 공포·탐욕지수 $([int]$fgScore)(55 이상 탐욕, 45 미만 공포)" })
        }
        if ($null -ne $tnx1m) {
            $dt = if ($tnx1m -ge 25) { -1 } elseif ($tnx1m -le -25) { 1 } else { 0 }
            $bpT = if ($tnx1m -eq 0) { "1개월 변화 없음" } else { "1개월 $(if ($tnx1m -gt 0) { '+' } else { '−' })$([math]::Abs($tnx1m))bp" }
            [void]$F.Add([PSCustomObject]@{ g = "금리·환율"; label = $(if ($dt -lt 0) { "금리 상승" } elseif ($dt -gt 0) { "금리 하락" } else { "금리 보합" }); dir = $dt
                t = "미국 10년물 금리 $bpT(±25bp 넘으면 반영)" })
        }
        if ($null -ne $dxy1m) {
            $dx = if ($dxy1m -ge 2) { -1 } elseif ($dxy1m -le -2) { 1 } else { 0 }
            [void]$F.Add([PSCustomObject]@{ g = "금리·환율"; label = $(if ($dx -lt 0) { "달러 강세" } elseif ($dx -gt 0) { "달러 약세" } else { "달러 보합" }); dir = $dx
                t = "달러인덱스 1개월 $(Format-Pct1 $dxy1m)(±2% 넘으면 반영)" })
        }
        if ($ri.sym -eq "^KS11" -and $null -ne $krw1m) {
            $dk = if ($krw1m -ge 2) { -1 } elseif ($krw1m -le -2) { 1 } else { 0 }
            [void]$F.Add([PSCustomObject]@{ g = "금리·환율"; label = $(if ($dk -lt 0) { "원화 약세" } elseif ($dk -gt 0) { "원화 강세" } else { "환율 보합" }); dir = $dk
                t = "원/달러 환율 1개월 $(Format-Pct1 $krw1m)(±2% 넘으면 반영)" })
        }
        $nU = @($F | Where-Object { $_.dir -gt 0 }).Count; $nD = @($F | Where-Object { $_.dir -lt 0 }).Count; $nF = $F.Count - $nU - $nD
        $sumTxt = "지표 $($F.Count)개 중 상승 요인 ${nU}개, 하락 요인 ${nD}개입니다$(if ($nF) { "(중립 ${nF}개)" })."
        $pos = "$(if ($dd -lt 0.05) { '52주 고점과 같고' } else { "52주 고점보다 $($dd.ToString('0.0', $invC))% 낮고" }), 200일선보다 $([math]::Abs($d200).ToString('0.0', $invC))% $(if ($d200 -ge 0) { '위' } else { '아래' })입니다."
        $hi = [double]$s0.rangeHigh
        $toLv = { param([double]$lv) ($hi * (1 - $lv / 100) / $cl - 1) * 100 }
        $p10 = & $toLv 10; $p20 = & $toLv 20
        $f1 = { param([double]$v) [math]::Abs($v).ToString("0.0", $invC) }
        $nextTxt = switch ($key) {
            "bull" { "$(& $f1 $p10)% 더 내리면 조정 기준(고점 대비 −10%)입니다." }
            "side" { "$(& $f1 $d200)% 오르면 200일선 위로 올라서고, $(& $f1 $p10)% 더 내리면 조정 기준(고점 대비 −10%)입니다." }
            "corr" { "$(& $f1 $p20)% 더 내리면 약세장 기준(고점 대비 −20%)이고, $(& $f1 $p10)% 오르면 조정 기준 위로 돌아갑니다." }
            "bear" { "$(& $f1 $p20)% 오르면 약세장 기준(고점 대비 −20%) 위로 돌아갑니다." }
        }
        # 그림: 최근 1년 종가, 200일선, 고점 대비 −10%·−20% 선
        $k0 = [math]::Max(0, $n - 252)
        $sm = @(for ($i = $k0; $i -lt $n; $i++) { $v = Get-SmaAt $pre $i 200; if ($null -ne $v) { [math]::Round($v, 2) } else { $null } })
        [PSCustomObject]@{
            sym = $ri.sym; name = $ri.name; key = $key; word = $REG_W[$key]
            tone = $(switch ($key) { "bull" { "up" } "side" { "flat" } default { "down" } })
            dd = [math]::Round($dd, 1); d200 = [math]::Round($d200, 1); hi = $hi; last = $cl; date = [string]$ds[-1]
            pos = $pos; next = $nextTxt; sum = $sumTxt; nU = $nU; nD = $nD; nF = $nF; factors = @($F)
            dates = @($ds[$k0..($n - 1)]); closes = @($ser[$k0..($n - 1)] | ForEach-Object { [math]::Round($_, 2) }); sma200 = $sm
            past = ""
        }
    })
    Write-Host "시장 국면: $((@($regimes | ForEach-Object { "$($_.name) $($_.word)" })) -join ', ')"
} catch {
    Write-Warning "시장 국면을 계산하지 못했습니다: $($_.Exception.Message)"
    $regimes = @()
}

# ---- 2단계: 과거와 비교(2001년 이후 일별 시세, FOMC 발표일, 실적 발표일) ----
function Get-LongDaily {
    # 2000-01-01 부터 일봉(종가, 고가). range=max 는 월봉으로 줄여 주므로 period1/period2 로 묻는다(인증키 없음, 2026-11-29 확인).
    param([string]$sym)
    try {
        $p2 = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 86400
        $r = (Invoke-RestMethod -Uri "https://query1.finance.yahoo.com/v8/finance/chart/$([uri]::EscapeDataString($sym))?interval=1d&period1=946684800&period2=$p2" -Headers $headers -TimeoutSec 40).chart.result[0]
        $off = [TimeSpan]::FromSeconds([int]$r.meta.gmtoffset)
        $q = $r.indicators.quote[0]; $ts = @($r.timestamp); $qc = @($q.close); $qh = @($q.high)
        $d = New-Object System.Collections.Generic.List[string]
        $c = New-Object System.Collections.Generic.List[double]
        $h = New-Object System.Collections.Generic.List[double]
        for ($i = 0; $i -lt $ts.Count; $i++) {
            if ($null -eq $qc[$i]) { continue }
            $d.Add([DateTimeOffset]::FromUnixTimeSeconds([long]$ts[$i]).ToOffset($off).ToString("yyyy-MM-dd"))
            $c.Add([double]$qc[$i])
            $h.Add($(if ($null -ne $qh[$i]) { [double]$qh[$i] } else { [double]$qc[$i] }))
        }
        $pos = @{}; for ($i = 0; $i -lt $d.Count; $i++) { $pos[$d[$i]] = $i }
        [PSCustomObject]@{ dates = $d.ToArray(); close = $c.ToArray(); high = $h.ToArray(); pos = $pos }
    } catch {
        Write-Warning "과거 시세 '$sym' 을 받지 못했습니다: $($_.Exception.Message)"
        $null
    }
}
function Get-RegimeSeries {
    # 날마다 52주(252거래일) 최고가 대비 하락률과 200일선으로 국면을 다시 매긴다(Get-RegimeKey 와 같은 규칙, 맨 위 카드와 같음).
    param($L)
    $n = $L.close.Count; $keys = New-Object string[] $n
    $pre = Get-PrefixSum $L.close
    $dq = New-Object System.Collections.Generic.LinkedList[int]   # 최근 252일 고가 최댓값 자리(단조 감소)
    for ($i = 0; $i -lt $n; $i++) {
        while ($dq.Count -gt 0 -and $L.high[$dq.Last.Value] -le $L.high[$i]) { $dq.RemoveLast() }
        [void]$dq.AddLast($i)
        if ($dq.First.Value -le $i - 252) { $dq.RemoveFirst() }
        if ($i -lt 251) { continue }
        $dd = (1 - $L.close[$i] / $L.high[$dq.First.Value]) * 100
        $keys[$i] = Get-RegimeKey $dd ($L.close[$i] -ge (Get-SmaAt $pre $i 200))
    }
    , $keys
}
function Get-FwdStats {
    # idxs 날 종가에서 h 거래일 뒤 수익률: 오른 비율(%), 보통(가운데 값), 날 수. 20일보다 적으면 비움.
    param([double[]]$close, $idxs, [int]$h)
    $r = New-Object System.Collections.Generic.List[double]
    foreach ($i in $idxs) { if ($i + $h -lt $close.Count) { $r.Add(($close[$i + $h] / $close[$i] - 1) * 100) } }
    if ($r.Count -lt 20) { return $null }
    $arr = $r.ToArray(); [Array]::Sort($arr)
    $m = [int][math]::Floor($arr.Count / 2)
    $med = if ($arr.Count % 2) { $arr[$m] } else { ($arr[$m - 1] + $arr[$m]) / 2 }
    $up = 0; foreach ($x in $arr) { if ($x -gt 0) { $up++ } }
    # 보통 수익률은 같은 줄·같은 문장에서 다른 값과 나란히 놓이므로 소수 첫째 자리로 맞춘다(10% 이상도).
    [PSCustomObject]@{ n = $arr.Count; up = [int][math]::Round($up / $arr.Count * 100); med = [math]::Round($med, 1); medT = (Format-Pct1 $med -pair) }
}
$history = $null
$fomcWhy = ""
$earnRx = @{}
try {
    $long = @{}
    foreach ($sy in @("^IXIC", "^GSPC", "^KS11", "^VIX")) { $L = Get-LongDaily $sy; if ($L -and $L.close.Count -gt 600) { $long[$sy] = $L } }
    $hFail = @(@("^IXIC", "^GSPC", "^KS11", "^VIX") | Where-Object { -not $long.ContainsKey($_) })
    $vixL = $long["^VIX"]
    $vb = $null; $vbT = ""
    if ($null -ne $vixNow) { $vb = if ($vixNow -lt 20) { 0 } elseif ($vixNow -le 30) { 1 } else { 2 }; $vbT = @("20 아래", "20~30", "30 넘음")[$vb] }
    $fromY = ""
    $hIdx = @(foreach ($rg in $regimes) {
        $L = $long[$rg.sym]; if (-not $L) { continue }
        $keys = Get-RegimeSeries $L
        $n = $L.close.Count
        # 첫 판정일(자료 시작 뒤 252거래일)이 2000년 12월이라 '2001년 이후'로 적는다(그해 12월이면 다음 해).
        if (-not $fromY) { $fy = [int]$L.dates[251].Substring(0, 4); if ([int]$L.dates[251].Substring(5, 2) -eq 12) { $fy++ }; $fromY = [string]$fy }
        $same = New-Object System.Collections.Generic.List[int]; $all = New-Object System.Collections.Generic.List[int]; $vsame = New-Object System.Collections.Generic.List[int]
        for ($i = 251; $i -lt $n; $i++) {
            $all.Add($i)
            if ($keys[$i] -eq $rg.key) { $same.Add($i) }
            # VIX 구간: 미국 지수만(같은 날 미국 종가). 코스피는 시각이 달라 넣지 않는다.
            if ($vixL -and $null -ne $vb -and $rg.sym -ne "^KS11" -and $vixL.pos.ContainsKey($L.dates[$i])) {
                $v = $vixL.close[$vixL.pos[$L.dates[$i]]]
                if (($(if ($v -lt 20) { 0 } elseif ($v -le 30) { 1 } else { 2 })) -eq $vb) { $vsame.Add($i) }
            }
        }
        if ($keys[$n - 1] -ne $rg.key) { Write-Warning "$($rg.name): 맨 위 국면($($rg.word))과 과거 자료 마지막 날 국면($($REG_W[$keys[$n - 1]]))이 다릅니다(52주 고점 값 차이)." }
        $rows = @(foreach ($hz in @(@{ d = 21; t = "1개월" }, @{ d = 63; t = "3개월" }, @{ d = 252; t = "1년" })) {
            [PSCustomObject]@{ t = $hz.t; same = (Get-FwdStats $L.close $same $hz.d); vix = $(if ($vsame.Count) { Get-FwdStats $L.close $vsame $hz.d } else { $null }); all = (Get-FwdStats $L.close $all $hz.d) }
        })
        $y1 = $rows[2]
        $line = ""
        if ($y1.same -and $y1.all) {
            $line = "${fromY}년 이후 '$($rg.word)'이었던 $($y1.same.n.ToString('N0', $invC))거래일 가운데 1년 뒤 오른 때가 $($y1.same.up)%, 보통 $($y1.same.medT)였습니다. 모든 날은 $($y1.all.up)%, 보통 $($y1.all.medT)입니다."
            if ($y1.same.n -lt 120) { $line += " 날이 적어 참고용입니다." }
        }
        $rg.past = $line
        [PSCustomObject]@{ sym = $rg.sym; name = $rg.name; key = $rg.key; word = $rg.word; rows = $rows; line = $line; vixOn = [bool]$vsame.Count }
    })
    # FOMC 발표일 반응: market-calendar.json 의 fomcHistory(연준 일정 페이지에서 모은 2015년 이후 발표일)와 이미 지난 일정의 FOMC.
    $fomc = @()
    if ($cal) {
        $fomc = @(@($cal.fomcHistory) + @($cal.events | Where-Object { $_.kind -eq "금리" -and $_.market -eq "미국" -and [string]$_.title -match 'FOMC' } | ForEach-Object { [string]$_.date }) |
            Where-Object { $_ -and $_ -lt $nowKst.ToString("yyyy-MM-dd") } | Sort-Object -Unique)
    }
    $fomcRows = @()
    if ($fomc.Count -ge 10) {
        foreach ($sy in @("^IXIC", "^GSPC", "^KS11")) {
            $L = $long[$sy]; if (-not $L) { continue }
            $nm = @{ "^IXIC" = "나스닥"; "^GSPC" = "S&P 500"; "^KS11" = "코스피" }[$sy]
            $mv = New-Object System.Collections.Generic.List[double]
            foreach ($fd in $fomc) {
                # 미국 지수는 발표일(현지 14시 발표) 하루, 코스피는 발표 뒤 첫 거래일(한국 시각 새벽 발표).
                if ($sy -eq "^KS11") { $j = [Array]::BinarySearch($L.dates, $fd, [StringComparer]::Ordinal); $j = if ($j -ge 0) { $j + 1 } else { -bnot $j } }
                else { $j = if ($L.pos.ContainsKey($fd)) { $L.pos[$fd] } else { -1 } }
                if ($j -ge 1 -and $j -lt $L.close.Count) { $mv.Add(($L.close[$j] / $L.close[$j - 1] - 1) * 100) }
            }
            if ($mv.Count -lt 10) { continue }
            $j0 = [Array]::BinarySearch($L.dates, $fomc[0], [StringComparer]::Ordinal); if ($j0 -lt 0) { $j0 = -bnot $j0 }
            $sumAll = 0.0; $cntAll = 0
            for ($i = [math]::Max(1, $j0); $i -lt $L.close.Count; $i++) { $sumAll += [math]::Abs($L.close[$i] / $L.close[$i - 1] - 1) * 100; $cntAll++ }
            $absSum = 0.0; $nUpF = 0; foreach ($x in $mv) { $absSum += [math]::Abs($x); if ($x -gt 0) { $nUpF++ } }
            $fomcRows += [PSCustomObject]@{ sym = $sy; name = $nm; n = $mv.Count; avg = [math]::Round($absSum / $mv.Count, 2); normal = [math]::Round($sumAll / $cntAll, 2); up = $nUpF; next = ($sy -eq "^KS11") }
        }
    }
    $fomcLines = @()
    $fN = @($fomcRows | Where-Object { $_.sym -eq "^IXIC" })[0]; $fK = @($fomcRows | Where-Object { $_.sym -eq "^KS11" })[0]
    if ($fN) {
        $fomcLines += "$($fomc[0].Substring(0, 4))년 이후 FOMC 발표일 $($fN.n)번, 나스닥의 발표일 하루 등락 폭은 평균 $($fN.avg.ToString('0.0', $invC))%였습니다(평소 하루 $($fN.normal.ToString('0.0', $invC))%). 오른 날은 $($fN.up)번입니다."
    }
    if ($fK) { $fomcLines += "코스피는 발표 다음 날 등락 폭이 평균 $($fK.avg.ToString('0.0', $invC))%였습니다(평소 $($fK.normal.ToString('0.0', $invC))%)." }
    # 일정의 볼 점에는 지난번 발표일 반응만 적는다. 2015년 이후 평균은 '과거와 비교'에만 둔다(같은 문장이 두 곳에 나왔음, 2026-12-04).
    $fomcWhy = ""
    if ($fomc.Count) {
        $fl = [string]$fomc[-1]; $fParts = @()
        $Ln = $long["^IXIC"]
        if ($Ln -and $Ln.pos.ContainsKey($fl)) { $j = $Ln.pos[$fl]; if ($j -ge 1) { $fParts += "나스닥은 $(Format-Pct1 (($Ln.close[$j] / $Ln.close[$j - 1] - 1) * 100) -pair)" } }
        $Lk = $long["^KS11"]
        if ($Lk) {
            $j = [Array]::BinarySearch($Lk.dates, $fl, [StringComparer]::Ordinal); $j = if ($j -ge 0) { $j + 1 } else { -bnot $j }
            if ($j -ge 1 -and $j -lt $Lk.close.Count) { $fParts += "코스피는 다음 날 $(Format-Pct1 (($Lk.close[$j] / $Lk.close[$j - 1] - 1) * 100) -pair)" }
        }
        $flD = [datetime]::ParseExact($fl, "yyyy-MM-dd", $invC)
        if ($fParts.Count) { $fomcWhy = "지난번 발표($($flD.Month)/$($flD.Day)) 날 $($fParts -join ', ')였습니다." }
    }
    # 실적 발표 전후 이틀(발표 전날 종가 → 발표 다음 날 종가). 장 시작 전·마감 후 발표를 모두 담는다. 발표일은 Nasdaq 이 주는 최근 4번을 earnings-cache.json 에 쌓는다.
    $earnList = @()
    foreach ($st in @($stocks | Where-Object { $_.kind -eq "us" })) {
        $ce = $script:earningsCache[$st.symbol]
        $past = @(if ($ce -and $ce.PSObject.Properties['past']) { @($ce.past) })
        $dts = @($st.dates); [double[]]$srs = @($st.series | ForEach-Object { [double]$_ })
        $rx = @(foreach ($ed in @($past | Sort-Object)) {
            $j = [Array]::BinarySearch([string[]]$dts, [string]$ed, [StringComparer]::Ordinal); $a = if ($j -ge 0) { $j + 1 } else { -bnot $j }; $b = if ($j -ge 0) { $j - 1 } else { (-bnot $j) - 1 }
            if ($b -ge 0 -and $a -lt $srs.Count) { [PSCustomObject]@{ d = [string]$ed; pct = [math]::Round(($srs[$a] / $srs[$b] - 1) * 100, 1) } }
        })
        if (-not $rx.Count) { continue }
        $rx = @($rx | Select-Object -Last 8)
        $avgA = 0.0; foreach ($x in $rx) { $avgA += [math]::Abs($x.pct) }; $avgA = $avgA / $rx.Count
        $mx = @($rx | Sort-Object { [math]::Abs($_.pct) } -Descending)[0]
        $mxD = "$($mx.d.Substring(0, 4)).$([int]$mx.d.Substring(5, 2))"
        $why = "지난 $($rx.Count)번 실적 발표 전후 이틀 등락 폭은 평균 $($avgA.ToString('0.0', $invC))%였고, 가장 컸던 때는 $mxD $(Format-Pct1 $mx.pct -pair)입니다."
        $earnRx[$st.symbol] = $why
        $earnList += [PSCustomObject]@{ sym = $st.symbol; name = $st.name; list = $rx; avg = [math]::Round($avgA, 1); why = $why
            next = $(if ($st.earnings -and $st.earnings.date) { [string]$st.earnings.date } else { "" }) }
    }
    $history = [PSCustomObject]@{
        from = $fromY; vixNow = $vixNow; vixBand = $vbT; idx = $hIdx
        fomc = [PSCustomObject]@{ n = $fomc.Count; from = $(if ($fomc.Count) { $fomc[0].Substring(0, 4) } else { "" }); rows = $fomcRows; lines = $fomcLines }
        earn = $earnList
        fail = $(if ($hFail.Count) { "$($hFail -join ', ') 과거 시세를 받지 못해 그 부분은 비었습니다." } else { "" })
    }
    Write-Host "과거와 비교: 지수 $($hIdx.Count)개, FOMC $($fomc.Count)번, 실적 반응 $($earnList.Count)종목"
} catch {
    Write-Warning "과거와 비교를 계산하지 못했습니다: $($_.Exception.Message)"
}

# ---- 3단계: 요즘 이슈(뉴스 주제와 관련 지수), 일정의 볼 점 ----
# 관심 종목 기사(최근 7일, 종목마다 받은 기사 전체)를 제목 단어로 주제에 붙인다. 영문 기사는 번역 전 원문 제목으로 센다.
# 날마다 주제별 비율을 news-topic-cache.json 에 남기고(봇이 커밋), 8~28일 전 기록의 평균과 견줘 늘어난 주제를 먼저 보인다.
$topicDefs = @(
    @{ key = "ai";       name = "AI·데이터센터";     kw = '(?<![A-Za-z])(AI|GPU|capex)(?![A-Za-z])|인공지능|데이터 ?센터|data ?cent(er|re)|가속기|블랙웰|Blackwell|루빈|Rubin|OpenAI|오픈AI|xAI|그록|Grok|Gemini|제미나이|클라우드|cloud|hyperscal|설비투자' }
    @{ key = "memory";   name = "메모리 가격";       kw = '메모리|D램|디램|낸드|플래시|(?<![A-Za-z])(DRAM|NAND|HBM|SSD|DDR[45])(?![A-Za-z])|memory|flash' }
    @{ key = "earnings"; name = "실적·전망";         kw = '실적|매출|영업이익|순이익|어닝|가이던스|earnings|revenue|guidance|(?<![A-Za-z])EPS(?![A-Za-z])|quarterly|profit|outlook' }
    @{ key = "target";   name = "목표주가·투자의견"; kw = '목표가|목표주가|투자의견|price target|upgrade|downgrade|(?<![A-Za-z])(overweight|outperform|underperform)(?![A-Za-z])|analyst' }
    @{ key = "rates";    name = "금리·연준";         kw = '금리|연준|파월|국채|인플레|물가|(?<![A-Za-z])(Fed|FOMC|CPI)(?![A-Za-z])|Powell|treasury|yield|inflation|rate cut|rate hike' }
    @{ key = "policy";   name = "관세·규제";         kw = '관세|수출 ?(규제|통제)|제재|반독점|규제|소송|tariff|export (control|curb|ban|restriction)|sanction|antitrust|regulator|lawsuit' }
    @{ key = "fx";       name = "환율·달러";         kw = '환율|원/달러|원·달러|원달러|달러 ?(강세|약세)|외환|(?<![A-Za-z])dollar(?![A-Za-z])' }
    @{ key = "flow";     name = "수급(외국인·개인)"; kw = '외국인|기관|개인 ?투자자|순매수|순매도|빚투|신용융자|예탁금|공매도|개미|short sell|inflow|outflow' }
    @{ key = "crypto";   name = "코인 시장";         kw = '비트코인|이더리움|코인|가상자산|스테이블|(?<![A-Za-z])(Bitcoin|Ethereum|BTC|ETH|crypto)(?![A-Za-z])' }
)
$topics = $null
try {
    $pool = @($script:newsPool)
    $tot = $pool.Count
    if ($tot -ge 20) {
        $cnt = @{}; $bySym = @{}; $perSym = @{}
        foreach ($t in $topicDefs) { $cnt[$t.key] = 0; $bySym[$t.key] = @{} }
        foreach ($p in $pool) {
            $sk = if ($p.sym) { [string]$p.sym } else { "?" }
            if (-not $perSym.ContainsKey($sk)) { $perSym[$sk] = @{ n = 0; t = @{} } }
            $perSym[$sk].n++
            foreach ($t in $topicDefs) {
                if ([regex]::IsMatch([string]$p.title, $t.kw, 'IgnoreCase')) {
                    $cnt[$t.key]++
                    $perSym[$sk].t[$t.key] = 1 + [int]$perSym[$sk].t[$t.key]
                    if ($p.sym) { $bySym[$t.key][$p.sym] = 1 + [int]$bySym[$t.key][$p.sym] }
                }
            }
        }
        # 종목마다 같은 무게로 센 비중(2026-12-04): 종목별 '그 주제 기사 ÷ 그 종목 기사'의 평균(기사 3건 이상인 종목만).
        # 기사 수로만 세면 기사가 많은 코인 두 종목 때문에 '코인 시장'이 늘 1위였다.
        $symsW = @($perSym.Keys | Where-Object { $_ -ne "?" -and $perSym[$_].n -ge 3 })
        $wShare = @{}
        foreach ($t in $topicDefs) {
            $acc = 0.0
            foreach ($sk in $symsW) { $acc += [double]([int]$perSym[$sk].t[$t.key]) / [double]$perSym[$sk].n }
            $wShare[$t.key] = if ($symsW.Count) { $acc / $symsW.Count * 100 } else { $cnt[$t.key] / $tot * 100 }
        }
        # 날짜별 기록(최근 60일). 같은 날 여러 번 돌면 그날 값을 덮어쓴다.
        $topicCachePath = Join-Path $root "news-topic-cache.json"
        $tc = [ordered]@{}
        if (Test-Path $topicCachePath) {
            try { $rawTc = Get-Content -Path $topicCachePath -Raw -Encoding UTF8 | ConvertFrom-Json; foreach ($pp in $rawTc.PSObject.Properties) { $tc[$pp.Name] = $pp.Value } } catch { Write-Warning "news-topic-cache.json 을 읽지 못했습니다: $($_.Exception.Message)" }
        }
        $todayK = $nowKst.ToString("yyyy-MM-dd")
        # v 2: 주제 값이 종목마다 같은 무게로 센 비중(%)이다. v 가 없는 예전 기록(기사 수)은 견줄 때 쓰지 않는다.
        $rec = [ordered]@{ total = $tot; v = 2; nSym = $symsW.Count }; foreach ($t in $topicDefs) { $rec[$t.key] = [math]::Round($wShare[$t.key], 2) }
        $tc[$todayK] = [PSCustomObject]$rec
        $keepFrom = $nowKst.AddDays(-60).ToString("yyyy-MM-dd")
        $tcOut = [ordered]@{}; foreach ($k in @($tc.Keys | Where-Object { $_ -ge $keepFrom } | Sort-Object)) { $tcOut[$k] = $tc[$k] }
        $tcJson = ConvertTo-Json -InputObject $tcOut -Depth 4
        $tcOld = if (Test-Path $topicCachePath) { [System.IO.File]::ReadAllText($topicCachePath) } else { "" }
        if ($tcJson -ne $tcOld) { [System.IO.File]::WriteAllText($topicCachePath, $tcJson, (New-Object System.Text.UTF8Encoding $false)) }
        # 견줄 기록: 8~28일 전(오늘 값은 최근 7일 기사라 겹치지 않게).
        $bFrom = $nowKst.AddDays(-28).ToString("yyyy-MM-dd"); $bTo = $nowKst.AddDays(-8).ToString("yyyy-MM-dd")
        $base = @($tcOut.Keys | Where-Object { $_ -ge $bFrom -and $_ -le $bTo } | ForEach-Object { $tcOut[$_] } | Where-Object { [int]$_.total -gt 0 -and [int]$_.v -eq 2 })
        $symName = @{}; foreach ($s in $stocks) { $symName[[string]$s.symbol] = [string]$s.name }
        $rowsT = @(foreach ($t in $topicDefs) {
            $sh = $wShare[$t.key]
            $bs = if ($base.Count -ge 3) { $acc = 0.0; foreach ($b in $base) { $acc += [double]$b.($t.key) }; $acc / $base.Count } else { $null }
            [PSCustomObject]@{ key = $t.key; name = $t.name; n = $cnt[$t.key]; share = [math]::Round($sh, 1); dv = $(if ($null -ne $bs) { [math]::Round($sh - $bs, 1) } else { $null })
                syms = @($bySym[$t.key].GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 2 | ForEach-Object { $_.Key }) }
        })
        $rise = @($rowsT | Where-Object { $null -ne $_.dv -and $_.dv -ge 5 } | Sort-Object dv -Descending)
        $pick = @(@($rise) + @($rowsT | Where-Object { $_.n -gt 0 -and $rise -notcontains $_ } | Sort-Object share -Descending) | Select-Object -First 3)
        $nextFomc = @($scheduleItems | Where-Object { $_.kind -eq "금리" -and $_.market -eq "미국" } | Select-Object -First 1)[0]
        $dowK = "일월화수목금토"
        $md = { param([string]$d) $dt = [datetime]::ParseExact($d, "yyyy-MM-dd", $invC); "$($dt.Month)/$($dt.Day)($($dowK[[int]$dt.DayOfWeek]))" }
        # 예시 기사: 화면에 보이는 종목 기사 중 그 주제 단어가 든 국내 기사(번역 제목은 '…전략적 AI 입력으로 전환했습니다'처럼 뜻이 어색해 쓰지 않음).
        # 카드마다 다른 기사를 쓰고, 후보가 적은 주제부터 고른다(AI 카드가 'AI 메모리' 기사를 먼저 가져가 메모리 카드에 어색한 번역 기사가 붙었음).
        $exOf = @{}; $usedEx = @{}
        $koNews = @(foreach ($s in $stocks) { foreach ($nw in @($s.news)) { if ($nw -and $nw.title -and -not $nw.titleOriginal) { $nw } } })
        $candOf = @{}
        foreach ($r in $pick) { $kw0 = @($topicDefs | Where-Object { $_.key -eq $r.key })[0].kw; $candOf[$r.key] = @($koNews | Where-Object { [regex]::IsMatch([string]$_.title, $kw0, 'IgnoreCase') } | Sort-Object date -Descending) }
        foreach ($r in @($pick | Sort-Object { @($candOf[$_.key]).Count })) {
            $e0 = @($candOf[$r.key] | Where-Object { -not $usedEx.ContainsKey([string]$_.title) })[0]
            if ($e0) { $usedEx[[string]$e0.title] = 1; $exOf[$r.key] = $e0 }
        }
        $items = @(foreach ($r in $pick) {
            $idx = New-Object System.Collections.ArrayList
            $addI = { param($nn, $vv, $ss, $mm) if ($vv) { [void]$idx.Add([PSCustomObject]@{ n = $nn; v = $vv; s = $ss; m = $mm }) } }
            switch ($r.key) {
                "ai" { $x = Get-StripMonth "^SOX"; if ($null -ne $x) { & $addI "필라델피아 반도체지수" (Format-Pct1 $x) "1개월" "필라델피아 반도체지수 1개월 $(Format-Pct1 $x)" } }
                "memory" {
                    $m5 = @(@($indicators.memory) | Where-Object { $_ -and $_.key -eq "ddr5chip" })[0]
                    if ($m5 -and $m5.valueText) { & $addI "DDR5 현물가" ([string]$m5.valueText) "$([string]$m5.chgText) $([string]$m5.basis), $([string]$m5.dateText)" "DDR5 현물가 $($m5.valueText)($([string]$m5.basis) $([string]$m5.chgText))" }
                }
                "rates" {
                    if ($stripMap.ContainsKey("^TNX")) { $tv = ([double]$stripMap["^TNX"].last).ToString("0.00", $invC); & $addI "미국 10년물 금리" "$tv%" $(if ($null -ne $tnx1m) { "1개월 $(if ($tnx1m -gt 0) { '+' } elseif ($tnx1m -lt 0) { '−' })$([math]::Abs($tnx1m))bp" } else { "" }) "미국 10년물 금리 $tv%" }
                    if ($nextFomc) { & $addI "다음 FOMC" (& $md ([string]$nextFomc.date)) "" "다음 FOMC $(& $md ([string]$nextFomc.date))" }
                }
                "fx" {
                    if ($stripMap.ContainsKey("KRW=X")) { $kv = ([double]$stripMap["KRW=X"].last).ToString("N2", $invC); & $addI "원/달러 환율" "${kv}원" $(if ($null -ne $krw1m) { "1개월 $(Format-Pct1 $krw1m)" } else { "" }) "원/달러 환율 ${kv}원" }
                    if ($null -ne $dxy1m) { & $addI "달러인덱스" (Format-Pct1 $dxy1m) "1개월" "달러인덱스 1개월 $(Format-Pct1 $dxy1m)" }
                }
                "crypto" { $cf = $indicators.coinFg; if ($cf -and $cf.valueText) { & $addI "코인 공포·탐욕지수" ([string]$cf.valueText) ([string]$cf.unit) "코인 공포·탐욕지수 $($cf.valueText)($([string]$cf.unit))" } }
                "earnings" {
                    $ne = @($scheduleItems | Where-Object { $_.kind -eq "실적" -and $r.syms -contains [string]$_.symbol } | Select-Object -First 1)[0]
                    if (-not $ne) { $ne = @($scheduleItems | Where-Object { $_.kind -eq "실적" } | Select-Object -First 1)[0] }
                    if ($ne) { $nn0 = [string]$ne.title -replace ' 실적 발표$', ''; & $addI "다음 실적" "$nn0 $(& $md ([string]$ne.date))" "" "다음 실적 $nn0 $(& $md ([string]$ne.date))" }
                }
            }
            # 주제 기사를 많이 낸 관심 종목(지수 제외)과 그 1개월 수익률
            foreach ($sy in @($r.syms)) {
                $st = @($stocks | Where-Object { $_.symbol -eq $sy -and $_.kind -ne "index" })[0]
                if ($st -and $st.perf -and $null -ne $st.perf.m1) { & $addI $st.name (Format-Pct1 $st.perf.m1) "1개월" "$($st.name) 1개월 $(Format-Pct1 $st.perf.m1)" }
            }
            $ex = $exOf[$r.key]
            $dvTxt = if ($null -eq $r.dv) { "" } elseif ($r.dv -ge 1) { "로 8~28일 전 기록 평균보다 $([math]::Round($r.dv))%p 늘었습니다." } elseif ($r.dv -le -1) { "로 8~28일 전 기록 평균보다 $([math]::Round(-$r.dv))%p 줄었습니다." } else { "로 8~28일 전 기록 평균과 비슷합니다." }
            $shareTxt = "기사 비중이 $([math]::Round($r.share))%$(if ($dvTxt) { $dvTxt } else { '입니다.' })"
            $symTxt = if (@($r.syms).Count) { " 주로 $((@($r.syms) | ForEach-Object { $symName[$_] }) -join '·') 기사입니다." } else { "" }
            [PSCustomObject]@{
                key = $r.key; name = $r.name; n = $r.n; share = $r.share; dv = $r.dv; rise = ($rise -contains $r)
                text = "$shareTxt$symTxt"
                idx = @($idx)
                idxLine = $(if ($idx.Count) { "관련 지수는 $((@($idx) | ForEach-Object { $_.m }) -join ', ')입니다." } else { "" })
                ex = $(if ($ex) { [PSCustomObject]@{ title = [string]$ex.title; link = [string]$ex.link; source = [string]$ex.source; date = [string]$ex.date } } else { $null })
            }
        })
        $topics = [PSCustomObject]@{ total = $tot; days = 7; baseDays = $base.Count; items = $items }
        Write-Host "요즘 이슈: 기사 $tot 건, 주제 $((@($items | ForEach-Object { $_.name })) -join ', ')"
    } else { Write-Warning "요즘 이슈: 최근 7일 기사가 $tot 건뿐이라 주제를 세지 않습니다." }
} catch {
    Write-Warning "요즘 이슈를 계산하지 못했습니다: $($_.Exception.Message)"
}
# 일정의 볼 점: 실적은 그 종목의 지난 발표 전후 이틀 반응, FOMC 는 2015년 이후 발표일 반응. 나머지 일정(CPI, 금통위, 휴장)은
# 공개 자료로 과거 발표일을 모으지 못해 비워 둔다(BLS 일정 페이지는 자동 조회를 막음, 2026-11-29).
# FOMC 문장은 회의마다 같아 가장 가까운 회의에만 붙인다(120일 목록에 두 번 나왔음).
$fomcDone = $false
foreach ($ev in @($scheduleItems)) {
    $why = ""
    if ($ev.kind -eq "실적" -and $ev.symbol -and $earnRx.ContainsKey([string]$ev.symbol)) { $why = $earnRx[[string]$ev.symbol] }
    elseif ($ev.kind -eq "금리" -and $ev.market -eq "미국" -and $fomcWhy -and -not $fomcDone) { $why = $fomcWhy; $fomcDone = $true }
    $ev | Add-Member -NotePropertyName why -NotePropertyValue $why -Force
}

# 오늘의 브리핑(페이지 한눈 요약 맨 위, 메일 맨 위). 증권 앱의 AI 시장 요약처럼 오늘 상황을 항목별로 한두 문장씩 정리한다.
# AI 를 부르지 않고 이 스크립트가 계산한 값으로 문장을 만든다(같은 데이터면 늘 같은 문장이고 숫자가 틀릴 일이 없다).
# 항목: 시장(코스피·나스닥), 관심 종목(오른 수·내린 수, 가장 크게 움직인 종목), 매수 신호(분할 매수 단계, 이평선 도달),
# 심리·일정(공포·탐욕지수, 3일 안 일정). 한 문장에 한 내용.
$brief = New-Object System.Collections.ArrayList
function Add-Brief { param([string]$label, [string]$text) if ($text) { [void]$brief.Add([PSCustomObject]@{ label = $label; text = $text }) } }
$mvMid = { param([double]$p) if ([math]::Abs($p) -lt 0.05) { "보합이었고" } elseif ($p -gt 0) { "$([math]::Abs($p).ToString('0.0'))% 올랐고" } else { "$([math]::Abs($p).ToString('0.0'))% 내렸고" } }
$mvEnd = { param([double]$p) if ([math]::Abs($p) -lt 0.05) { "보합이었습니다." } elseif ($p -gt 0) { "$([math]::Abs($p).ToString('0.0'))% 올랐습니다." } else { "$([math]::Abs($p).ToString('0.0'))% 내렸습니다." } }
$stripBy = @{}
foreach ($x in @($marketStrip)) { $stripBy[[string]$x.symbol] = $x }
$pctW = { param([double]$p) $a = [math]::Abs($p); if ($a -ge 10) { [math]::Round($a).ToString("0") } else { $a.ToString("0.0") } }
# 코스피·나스닥은 관심 종목 목록의 지수 카드(2년 일봉)에서 크기와 연속 기록을 읽는다.
$idxRows = @(foreach ($pair in @(@{ sym = "^KS11"; name = "코스피" }, @{ sym = "^IXIC"; name = "나스닥" })) {
    $s0 = @($stocks | Where-Object { $_.symbol -eq $pair.sym })[0]
    if ($s0 -and $s0.perf -and $null -ne $s0.perf.d1) {
        [PSCustomObject]@{ name = $pair.name; d1 = [double]$s0.perf.d1; ratio = $(if ($s0.move) { $s0.move.ratio } else { $null }); move = $s0.move; gap = [string]$s0.d1Gap }
    }
})
$members = @($stocks | Where-Object { $_.kind -ne "index" -and $_.perf -and $null -ne $_.perf.d1 })
$nUp = @($members | Where-Object { [double]$_.perf.d1 -ge 0.05 }).Count
$nDn = @($members | Where-Object { [double]$_.perf.d1 -le -0.05 }).Count
$newDip = @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -ge 1 -and $_.dip.firstDay })
$maHit = @($stocks | Where-Object { @($_.maLevels | Where-Object { $_ -and $_.buySignal }).Count })

# 한 줄 결론(오늘의 브리핑 위, 메일 맨 위). 증권사 리포트 첫 장처럼 결론을 먼저 쓰고, 끝에 내 매수 기준에 주는 뜻을 붙인다.
# 제목: 지수가 급등·급락했으면 그 지수, 아니면 관심 종목 전체의 방향.
$hlTitle = ""; $hlTone = "flat"
$bigIdx = @($idxRows | Where-Object { -not $_.gap -and (Test-BigMove $_.d1 $_.ratio) } | Sort-Object { [math]::Abs($_.d1) } -Descending)
if ($bigIdx.Count -ge 2 -and (($bigIdx[0].d1 -ge 0) -eq ($bigIdx[1].d1 -ge 0))) {
    $hlTitle = "코스피와 나스닥이 함께 $(if ($bigIdx[0].d1 -ge 0) { '급등' } else { '급락' })했습니다"
    $hlTone = if ($bigIdx[0].d1 -ge 0) { "up" } else { "down" }
} elseif ($bigIdx.Count -ge 1) {
    $b0 = $bigIdx[0]
    $hlTitle = "$($b0.name)$(Get-Josa $b0.name '이' '가') 하루 $(& $pctW $b0.d1)% $(if ($b0.d1 -ge 0) { '급등' } else { '급락' })했습니다"
    $hlTone = if ($b0.d1 -ge 0) { "up" } else { "down" }
} elseif ($members.Count) {
    $maxIdx = if ($idxRows.Count) { ($idxRows | ForEach-Object { [math]::Abs($_.d1) } | Measure-Object -Maximum).Maximum } else { 0 }
    # 4개 오르고 7개 내린 날에 '비슷합니다'가 나갔다(2026-11-13 점검). 차이가 1개 이하일 때만 '비슷'이라 하고,
    # 그보다 벌어지면 많은 쪽을 개수로 적는다.
    if ($nDn -eq $members.Count) { $hlTitle = "관심 종목이 모두 내렸습니다"; $hlTone = "down" }
    elseif ($nUp -eq $members.Count) { $hlTitle = "관심 종목이 모두 올랐습니다"; $hlTone = "up" }
    elseif ($nDn -ge 0.7 * $members.Count) { $hlTitle = "관심 종목 대부분이 내렸습니다"; $hlTone = "down" }
    elseif ($nUp -ge 0.7 * $members.Count) { $hlTitle = "관심 종목 대부분이 올랐습니다"; $hlTone = "up" }
    elseif ([math]::Abs($nUp - $nDn) -le 1) {
        $hlTitle = if ($maxIdx -lt 0.5) { "시장에 큰 움직임이 없었습니다" } else { "오른 종목과 내린 종목이 비슷합니다" }
    }
    elseif ($nDn -gt $nUp) { $hlTitle = "관심 종목 $($members.Count)개 중 ${nDn}개가 내렸습니다"; $hlTone = "down" }
    else { $hlTitle = "관심 종목 $($members.Count)개 중 ${nUp}개가 올랐습니다"; $hlTone = "up" }
}
$hlText = @()
if ($krIntraday) { $hlText += "국내 종목과 코스피는 $krTimeTxt 장중 가격입니다." }
foreach ($x in $idxRows) {
    $topicI = "$($x.name)$(Get-Josa $x.name '은' '는')"
    if ([math]::Abs($x.d1) -lt 0.05) { $hlText += "$topicI 보합이었습니다."; continue }
    $upX = $x.d1 -ge 0
    if ($x.gap) {
        $hlText += "$topicI $(& $fmtGap $x.gap) 시세가 빠져 이틀 동안 $(& $pctW $x.d1)% $(if ($upX) { '올랐습니다' } else { '내렸습니다' })."
        continue
    }
    # '코스피는 1.1% 올랐습니다. 코스피는 3거래일 연속 올랐습니다.'처럼 주어를 되풀이하지 않고 한 문장으로.
    $streakOk = $x.move -and $x.move.streak -ge 3 -and (($x.move.streakDir -gt 0) -eq $upX)
    if ($streakOk) { $hlText += "$topicI $(& $pctW $x.d1)% $(if ($upX) { '올라' } else { '내려' }) $($x.move.streak)거래일 연속 $(if ($upX) { '상승' } else { '하락' })했습니다." }
    else { $hlText += "$topicI $(& $pctW $x.d1)% $(Get-DayVerb $x.d1 $x.ratio $false)." }
    if (Test-BigMove $x.d1 $x.ratio) {
        $rTxt = "평소 하루 움직임의 $([math]::Round([double]$x.ratio))배"
        if ($x.move.dayRec) { $hlText += "$($x.move.dayRec)($rTxt)." } else { $hlText += "${rTxt}입니다." }
    }
}
# 오른 수와 내린 수는 바로 아래 브리핑 '관심 종목' 줄이 말하므로 결론에서는 되풀이하지 않는다(2026-11-13 점검).
# 내 매수 기준에 주는 뜻. 오늘 새로 생긴 신호는 여기서만 말하고 브리핑 '매수 신호'는 단계별 개수만 적는다.
$sigNames = @()
foreach ($s in $newDip) { $sigNames += "$($s.name)(분할 $($s.dip.level)단계)" }
# 이평선 도달은 며칠 이어질 수 있어 오늘 처음 닿은 것(firstTouch)만 '새로'에 넣는다. 이어지는 것은 브리핑 '매수 신호'가 적는다.
$maNew = @($maHit | Where-Object { @($_.maLevels | Where-Object { $_ -and $_.buySignal -and $_.firstTouch }).Count })
foreach ($s in $maNew) {
    if (@($newDip | Where-Object { $_.symbol -eq $s.symbol }).Count) { continue }
    $w = @($s.maLevels | Where-Object { $_ -and $_.buySignal -and $_.firstTouch })[0].window
    $sigNames += "$($s.name)(${w}일선 도달)"
}
if ($sigNames.Count) { $hlText += "오늘 새로 매수 기준에 든 종목은 $($sigNames -join ', ')입니다." }
else { $hlText += "오늘 새로 매수 기준에 든 종목은 없습니다." }
$headline = if ($hlTitle) { [PSCustomObject]@{ tone = $hlTone; title = $hlTitle; text = ($hlText -join " ") } } else { $null }

# 브리핑 '시장': 결론에 쓴 코스피·나스닥 말고 나머지 지수와 불안 지수.
$mk = @()
foreach ($pair in @(@{ sym = "^KQ11"; name = "코스닥" }, @{ sym = "^GSPC"; name = "S&P 500" }, @{ sym = "^SOX"; name = "필라델피아 반도체지수" })) {
    if ($stripBy.ContainsKey($pair.sym)) {
        $sx = $stripBy[$pair.sym]
        $gapTxt = if ($sx.gap) { "$(& $fmtGap ([string]$sx.gap)) 시세가 빠져 이틀 동안 " } else { "" }
        $mk += "$($pair.name)$(Get-Josa $pair.name '은' '는') $gapTxt$(& $mvEnd ([double]$sx.d1))"
    }
}
# 금리·달러: 하루에 10bp(0.1%p) 넘게 움직였거나 달러인덱스가 0.7% 넘게 움직였을 때만 적는다(평소 움직임은 띠에서 본다).
if ($stripBy.ContainsKey("^TNX") -and [math]::Abs([double]$stripBy["^TNX"].bp) -ge 10) {
    $t10 = $stripBy["^TNX"]
    $mk += "미국 10년물 금리가 $(([double]$t10.last).ToString('0.00'))%로 하루 사이 $(([math]::Abs([double]$t10.bp)).ToString('0'))bp $(if ([double]$t10.bp -gt 0) { '올랐습니다' } else { '내렸습니다' })."
}
if ($stripBy.ContainsKey("DX-Y.NYB") -and [math]::Abs([double]$stripBy["DX-Y.NYB"].d1) -ge 0.7) {
    $mk += "달러인덱스는 $(& $mvEnd ([double]$stripBy['DX-Y.NYB'].d1))"
}
if ($stripBy.ContainsKey("^VIX")) {
    $vix = [double]$stripBy["^VIX"].last
    $vixTxt = $vix.ToString("0.0")
    if ($vix -ge 25) { $mk += "미국 증시 불안 지수(VIX)가 $vixTxt$(Get-JosaRo $vixTxt) 높습니다." }
}
Add-Brief "시장" ($mk -join " ")
if ($members.Count) {
    $top = @($members | Sort-Object { [math]::Abs([double]$_.perf.d1) } -Descending)[0]
    $topD = [double]$top.perf.d1
    # 결론 제목이 '모두'나 개수를 이미 말했으면 같은 말을 되풀이하지 않는다.
    $txt = if ($hlTitle -match '모두|개 중') { "" }
        elseif ($nDn -eq $members.Count) { "관심 종목 $($members.Count)개가 모두 내렸습니다." }
        elseif ($nUp -eq $members.Count) { "관심 종목 $($members.Count)개가 모두 올랐습니다." }
        else { "관심 종목 $($members.Count)개 중 ${nUp}개가 오르고 ${nDn}개가 내렸습니다." }
    if ([math]::Abs($topD) -ge 0.05) {
        $bigTop = $top.move -and (Test-BigMove $topD $top.move.ratio)
        $ratioTxt = if ($bigTop) { "(평소 하루 움직임의 $(([double]$top.move.ratio).ToString('0.0'))배)" } else { "" }
        $txt = ("$txt $($top.name)$(Get-Josa ([string]$top.name) '이' '가') $([math]::Abs($topD).ToString('0.0'))% $(if ($topD -ge 0) { '올라' } else { '내려' }) 가장 크게 움직였습니다$ratioTxt.").Trim()
    }
    Add-Brief "관심 종목" $txt
}
$sig = @()
$lv3 = @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -eq 3 })
$lv2 = @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -eq 2 })
$lv1 = @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -eq 1 })
$cnt = @()
if ($lv3.Count) { $cnt += "적극 매수(3단계) $($lv3.Count)개" }
if ($lv2.Count) { $cnt += "추가 매수(2단계) $($lv2.Count)개" }
if ($lv1.Count) { $cnt += "1차 매수(1단계) $($lv1.Count)개" }
if ($cnt.Count) { $sig += "분할 매수 구간에 든 종목은 $($cnt -join ', ')입니다." }
# 오늘 새로 든 종목은 맨 위 결론이 말한다. 여기는 지금 상태(단계별 개수, 며칠째 이평선에 닿아 있는 종목)만 적는다.
$maKeep = @($maHit | Where-Object { -not @($_.maLevels | Where-Object { $_ -and $_.buySignal -and $_.firstTouch }).Count })
if ($maKeep.Count) {
    $sig += "이평선에 닿아 있는 종목은 $(($maKeep | ForEach-Object { $w = @($_.maLevels | Where-Object { $_ -and $_.buySignal })[0].window; "$($_.name) ${w}일선" }) -join ', ')입니다."
}
if (-not $sig.Count -and -not $maHit.Count) { $sig += "분할 매수 단계나 이평선 도달 매수 기준에 해당하는 종목은 없습니다." }
Add-Brief "매수 신호" ($sig -join " ")

# --- 먼저 볼 종목 (2026-11-08) ----------------------------------------------------------------
# 시장 전체가 빠지면 관심 종목 대부분이 분할 매수 단계에 들어 신호만으로는 구분이 안 된다(11/7: 14개 중 12개).
# 단계에 든 종목을 네 가지로 점수 내 '먼저 볼 3개'를 고른다. 2026-11-28 부터 화면과 메일에서 '우선 매수 후보'라고 부른다
# (사용자 요청: 매매 용어로). 순서 매김 방법은 같다.
#   과거 성적 35점: 그 분야·그 단계 신호의 1년 뒤 백분위(backtest-stats, 50 = 아무 날이나 산 것). 45 이하 0점, 70 이상 만점.
#   단계 15점: 3단계 15, 2단계 10, 1단계 5.
#   시장보다 더 빠짐 25점: 최근 1개월 수익률 - 시장(국내 코스피, 미국 나스닥) 수익률. -30%p 이하 만점. 지수는 중간값.
#   평소보다 큰 하락 25점: 최근 1개월 하락이 평소 1개월 움직임(표준편차)의 몇 배인지. 2배 이상 만점.
$clamp01 = { param([double]$v) [math]::Max(0.0, [math]::Min(1.0, $v)) }
$prioList = @(foreach ($s in @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -ge 1 })) {
    $pct = if ($s.signalStats -and $s.signalStats.dip -and $null -ne $s.signalStats.dip.pct1y) { [double]$s.signalStats.dip.pct1y } else { 50 }
    $sHist = 35 * (& $clamp01 (($pct - 45) / 25))
    $sStage = 5 * [int]$s.dip.level
    $rel = if ($null -ne $s.relM1) { [double]$s.relM1 } else { $null }
    $sRel = if ($null -ne $rel) { 25 * (& $clamp01 (-$rel / 30)) } else { 12.5 }
    $m1 = if ($s.perf) { $s.perf.m1 } else { $null }
    $thr = if ($s.perf -and $s.perf.thr) { $s.perf.thr.m1 } else { $null }
    $z = if ($null -ne $m1 -and $thr) { -[double]$m1 / [double]$thr } else { 0 }
    $sZ = 25 * (& $clamp01 ($z / 2))
    $why = @("$($s.dip.label)")
    if ($null -ne $rel -and $rel -le -5) { $why += "시장보다 $([math]::Abs($rel).ToString('0'))%p 더 빠짐" }
    if ($z -ge 1) { $why += "평소 한 달 움직임의 $($z.ToString('0.0'))배 하락" }
    # 브리핑에서 종목 이름 뒤 괄호 안에 들어가므로 괄호를 겹쳐 쓰지 않는다.
    if ($pct -ge 60 -or $pct -le 50) { $why += "과거 성적 백분위 $([int]$pct)" }
    [PSCustomObject]@{ symbol = $s.symbol; name = $s.name; score = [math]::Round($sHist + $sStage + $sRel + $sZ, 1); why = $why
        parts = [PSCustomObject]@{ hist = [math]::Round($sHist, 1); stage = $sStage; rel = [math]::Round($sRel, 1); z = [math]::Round($sZ, 1) } }
})
$prioList = @($prioList | Sort-Object score -Descending)
for ($i = 0; $i -lt $prioList.Count; $i++) {
    $pr = $prioList[$i]
    $st = @($stocks | Where-Object { $_.symbol -eq $pr.symbol })[0]
    if ($st) { $st | Add-Member -NotePropertyName prio -NotePropertyValue ([PSCustomObject]@{ rank = $i + 1; of = $prioList.Count; score = $pr.score; why = $pr.why; parts = $pr.parts }) -Force }
}
# 단계에 든 종목이 세 개 이상일 때만 브리핑에 순서를 적는다(한두 개면 매수 신호 줄로 충분하다).
if ($prioList.Count -ge 3) {
    $top = @($prioList | Select-Object -First 3)
    # 괄호 속 '과거 성적 백분위 62, 시장보다 28%p 더 빠짐' 나열은 빼고 이름과 순서 기준만 적는다(이유는 화면의 ① ② ③ 설명에 있다).
    Add-Brief "우선 매수 후보" "$(($top | ForEach-Object { $_.name }) -join ', ') 순입니다. 낙폭과 시장 대비 약세가 크고 같은 신호의 과거 성과가 좋을수록 앞에 둡니다."
}

# --- 신호 실전 기록부 (2026-11-08) -------------------------------------------------------------
# 과거 10년 검증(backtest)은 지난 일이다. 앞으로 신호가 켜진 날짜와 가격을 signal-log.json 에 남겨, 그 뒤 실제 수익률을
# 과거 성적과 나란히 본다. 워크플로가 다른 캐시와 함께 커밋한다.
#   분할 단계: 0단계에서 1단계 이상으로 들어간 날이 한 '구간'의 시작. 구간 안에서 더 높은 단계에 처음 든 날마다 한 줄.
#   단계가 0으로 돌아오면 구간이 끝난다(끝난 날을 적는다). 끝난 뒤 5일 안에 다시 들면 같은 구간으로 이어 본다(오락가락 방지).
#   이평선 매수 기준: 켜진 날 한 줄. 같은 종목에서 20일 안에 다시 켜지면 새로 적지 않는다.
#   기록을 처음 시작한 날 이미 단계 안에 있던 종목은 atStart = true 로 표시한다(신호 첫날 가격이 아니다).
#   관심 종목에 새로 넣은 날 이미 단계 안에 있던 종목도 같다(2026-11-28 스페이스X). 기록이 없는 종목이 오늘 처음 단계에 든 것이
#   아니면(어제도 단계 안) 새로 넣은 종목으로 본다.
$signalLogPath = Join-Path $PSScriptRoot "signal-log.json"
$sigLog = $null
if (Test-Path $signalLogPath) {
    try { $sigLog = Get-Content $signalLogPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Write-Warning "signal-log.json 읽기 실패: $($_.Exception.Message)" }
}
$firstLog = -not $sigLog
$entries = New-Object System.Collections.ArrayList
$episodes = @{}
if ($sigLog) {
    foreach ($e in @($sigLog.entries)) { if ($e) { [void]$entries.Add($e) } }
    if ($sigLog.episodes) { foreach ($pp in $sigLog.episodes.PSObject.Properties) { $episodes[$pp.Name] = $pp.Value } }
}
$benchOf = @{ kr = "^KS11"; us = "^IXIC" }
foreach ($s in $stocks) {
    if (-not $s.series -or @($s.series).Count -lt 2) { continue }
    $day = [string]@($s.dates)[-1]
    $px = [double]@($s.series)[-1]
    $bSym = if ($benchOf.ContainsKey([string]$s.kind)) { $benchOf[[string]$s.kind] } else { $null }
    $bSt = if ($bSym) { @($stocks | Where-Object { $_.symbol -eq $bSym })[0] } else { $null }
    $bPx = if ($bSt) { [double]@($bSt.series)[-1] } else { $null }
    $lvl = if ($s.dip) { [int]$s.dip.level } else { 0 }
    $ep = $episodes[[string]$s.symbol]
    $newHere = (-not $ep) -and $lvl -ge 1 -and -not $s.dip.firstDay
    if ($lvl -ge 1) {
        $reopen = $ep -and $ep.end -and ((([DateTime]$day) - ([DateTime]$ep.end)).TotalDays -le 5)
        if (-not $ep -or ($ep.end -and -not $reopen)) {
            $ep = [PSCustomObject]@{ start = $day; maxLevel = 0; end = $null }
        } elseif ($reopen) { $ep.end = $null }
        if ($lvl -gt [int]$ep.maxLevel) {
            [void]$entries.Add([PSCustomObject]@{ symbol = $s.symbol; name = $s.name; kind = $s.kind; signal = [string]$s.dip.label; level = $lvl
                date = $day; price = $px; currency = $s.currency; bench = $bSym; benchPrice = $bPx; atStart = [bool]($firstLog -or $newHere) })
            $ep.maxLevel = $lvl
            Write-Host "  신호 기록: $($s.name) $($s.dip.label) $day $px"
        }
        $episodes[[string]$s.symbol] = $ep
    } elseif ($ep -and -not $ep.end) {
        $ep.end = $day
        $episodes[[string]$s.symbol] = $ep
    }
    $hit = @($s.maLevels | Where-Object { $_ -and $_.buySignal })
    if ($hit.Count) {
        $recent = @($entries | Where-Object { $_.symbol -eq $s.symbol -and $_.signal -like "이평선*" -and ((([DateTime]$day) - ([DateTime]$_.date)).TotalDays -lt 20) })
        if (-not $recent.Count) {
            [void]$entries.Add([PSCustomObject]@{ symbol = $s.symbol; name = $s.name; kind = $s.kind; signal = "이평선 매수 기준($($hit[0].window)일선)"; level = 0
                date = $day; price = $px; currency = $s.currency; bench = $bSym; benchPrice = $bPx; atStart = [bool]$newHere })
            Write-Host "  신호 기록: $($s.name) 이평선 $($hit[0].window)일선 $day $px"
        }
    }
}
$sigLogOut = [ordered]@{
    "//"     = "신호 실전 기록부. Update-StockDashboard.ps1 이 신호가 켜진 날짜와 가격을 남기고 대시보드가 그 뒤 수익률을 계산한다."
    started  = if ($sigLog -and $sigLog.started) { [string]$sigLog.started } else { $nowKst.ToString("yyyy-MM-dd") }
    entries  = @($entries | Sort-Object date, symbol)
    episodes = $episodes
}
try {
    $sigJson = ConvertTo-Json -InputObject $sigLogOut -Depth 6
    [System.IO.File]::WriteAllText($signalLogPath, $sigJson, (New-Object System.Text.UTF8Encoding $false))
} catch { Write-Warning "signal-log.json 저장 실패: $($_.Exception.Message)" }
$signalLogJs = [PSCustomObject]@{ started = $sigLogOut.started; entries = @($sigLogOut.entries) }
$mood = @()
if ($fearGreed) { $mood += "공포·탐욕지수는 $($fearGreed.score)$(Get-JosaRo ([string]$fearGreed.score)) $($fearGreed.ratingKo) 구간입니다." }
$soonEnd = $nowKst.Date.AddDays(3).ToString("yyyy-MM-dd")
$soon = @($scheduleItems | Where-Object { [string]$_.date -le $soonEnd -and [string]$_.end -ge $nowKst.Date.ToString("yyyy-MM-dd") } | Select-Object -First 3)
if ($soon.Count) {
    $dowKo = "일월화수목금토"
    $soonTxt = @($soon | ForEach-Object {
        $d = [datetime]::ParseExact([string]$_.date, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)
        "$($d.Month)/$($d.Day)($($dowKo[[int]$d.DayOfWeek])) $($_.title)"
    })
    $mood += "3일 안 일정은 $($soonTxt -join ', ')입니다."
}
Add-Brief "심리·일정" ($mood -join " ")
$headlineJson = if ($headline) { (ConvertTo-Json -InputObject $headline -Depth 3 -Compress).Replace("</", "<\/") } else { "null" }
$briefJson = ConvertTo-Json -InputObject @($brief) -Depth 3 -Compress
if (-not $briefJson -or $briefJson -eq "null") { $briefJson = "[]" }
$briefJson = $briefJson.Replace("</", "<\/")

$highlightsJson = ConvertTo-Json -InputObject @($pageHighlights) -Depth 3 -Compress
if (-not $highlightsJson -or $highlightsJson -eq "null") { $highlightsJson = "[]" }
$scheduleJson = ConvertTo-Json -InputObject @($scheduleItems) -Depth 3 -Compress
if (-not $scheduleJson -or $scheduleJson -eq "null") { $scheduleJson = "[]" }
$highlightsJson = $highlightsJson.Replace("</", "<\/")
$scheduleJson = $scheduleJson.Replace("</", "<\/")

$stocksJson = ConvertTo-JsonOrNull -InputObject @($stocks) -Depth 8
$usdKrwJson = ConvertTo-JsonOrNull -InputObject $usdKrw
$usdKrwSeriesJson = ConvertTo-JsonOrNull -InputObject $usdKrwSeries -Depth 4
$fearGreedJson = ConvertTo-JsonOrNull -InputObject $fearGreed
$stripJson = ConvertTo-JsonOrNull -InputObject @($marketStrip) -Depth 4
$signalLogJson = ConvertTo-JsonOrNull -InputObject $signalLogJs -Depth 6
$indicatorsJson = ConvertTo-JsonOrNull -InputObject $indicators -Depth 6
$fetchedAt = $nowKst.ToString("yyyy-MM-ddTHH:mm:ss") + "+09:00"  # $nowKst's DateTimeKind is still Utc after the manual +9h shift, so "zzz" would report +00:00 — append the known-fixed KST offset literally instead.

$template = Get-Content -Path (Join-Path $root "template.html") -Raw -Encoding UTF8
$output = $template.Replace("__STOCKS_JSON__", $stocksJson).Replace("__USDKRW_JSON__", $usdKrwJson).Replace("__USDKRW_SERIES_JSON__", $usdKrwSeriesJson).Replace("__FEARGREED_JSON__", $fearGreedJson).Replace("__FETCHED_AT__", $fetchedAt).Replace("__HIGHLIGHTS_JSON__", $highlightsJson).Replace("__SCHEDULE_JSON__", $scheduleJson).Replace("__STRIP_JSON__", $stripJson).Replace("__BRIEF_JSON__", $briefJson).Replace("__SIGNAL_LOG_JSON__", $signalLogJson).Replace("__HEADLINE_JSON__", $headlineJson).Replace("__INDICATORS_JSON__", $indicatorsJson).Replace("__KR_INTRADAY__", $(if ($krIntraday) { $krTimeTxt } else { "" }))

# 고도화 1~3단계(2026-11-29): 시장 국면, 과거와 비교, 요즘 이슈
$output = $output.Replace("__REGIME_JSON__", (ConvertTo-JsonOrNull -InputObject @($regimes) -Depth 6)).Replace("__HISTORY_JSON__", (ConvertTo-JsonOrNull -InputObject $history -Depth 8)).Replace("__TOPICS_JSON__", (ConvertTo-JsonOrNull -InputObject $topics -Depth 6))

$outPath = Join-Path $root "dashboard.html"
Set-Content -Path $outPath -Value $output -Encoding UTF8

Write-Host "Dashboard updated: $outPath"
if (-not $env:CI) {
    Start-Process $outPath
}

# --- Email summary -----------------------------------------------------------------
# Generates email-summary.html + email-subject.txt every run (harmless, useful for local
# preview) — actually SENDING the email is a separate step, done only by the GitHub Actions
# workflow, so testing locally never spams the inbox.
Write-Host "Building email summary..."

$dayNames = @("일", "월", "화", "수", "목", "금", "토")
$emailDateStr = "{0}년 {1}월 {2}일 ({3})" -f $nowKst.Year, $nowKst.Month, $nowKst.Day, $dayNames[[int]$nowKst.DayOfWeek]

# Notable-condition scan for the subject line — 공포·탐욕지수 already covers the market-wide
# mood there, but a per-stock event (big move, fresh cross, 52-week extreme) can still get lost
# inside the body's per-row list. This pulls the loudest ones up to the subject, same spot the
# Fear & Greed suffix already lives, so the inbox list alone says whether today needs a look.
# Priority: 52-week extreme > fresh cross > plain move (biggest move first within that tier).
$MOVE_THRESHOLD_PCT = 7
$highlights = New-Object System.Collections.ArrayList

# 메일 표 칸. 칸마다 style 을 반복하면 표가 금세 커져서(Gmail 은 102KB 가 넘으면 메일을 자른다) work-dashboard 처럼
# 여백은 표의 cellpadding, 색은 bgcolor 와 font 속성으로 준다.
function Get-MailPctText {
    param($v)
    if ($null -eq $v) { return "–" }
    $d = [double]$v
    $digits = if ([math]::Abs($d) -ge 100) { "0" } else { "0.0" }
    "$(if ($d -gt 0) { '+' } elseif ($d -lt 0) { '−' })$([math]::Abs($d).ToString($digits))%"
}
function Get-MailPctCell {
    # 페이지 기간별 표와 같은 규칙: 그 종목의 평소 등락 폭(같은 기간 수익률의 표준편차)보다 크면 옅게, 2배 이상이면 진하게.
    param($v, $thr)
    if ($null -eq $v) { return "<td align=right nowrap><font color=#898781>–</font></td>" }
    $d = [double]$v
    $fc = if ($d -gt 0.005) { "#c62828" } elseif ($d -lt -0.005) { "#1f5fcc" } else { "#52514e" }
    $bg = ""
    if ($thr -and [double]$thr -gt 0) {
        $r = [math]::Abs($d) / [double]$thr
        if ($r -ge 2) { $bg = if ($d -gt 0) { " bgcolor=#f6caca" } else { " bgcolor=#cfdcf6" } }
        elseif ($r -ge 1) { $bg = if ($d -gt 0) { " bgcolor=#fbe6e6" } else { " bgcolor=#e7eefb" } }
    }
    "<td align=right nowrap$bg><font color=$fc>$(Get-MailPctText $d)</font></td>"
}
function Get-MailSignal {
    # 기간별 표의 종목 이름 아래 한 줄. 페이지 '이평선' 칸과 같은 순서로 하나만 고른다:
    # 분할 매수 2단계 이상, 이평선 도달(매수 기준), 분할 매수 1단계, 매수 대기.
    param($stk)
    $dp = $stk.dip
    if ($dp -and [int]$dp.level -ge 2) { return "<font color=#0f766e><b>$($dp.label)</b></font>" }
    $touched = @($stk.maLevels | Where-Object { $_ -and $_.buySignal })
    if ($touched.Count) { return "<font color=#0f766e><b>◎ $(($touched | ForEach-Object { "$($_.window)일선" }) -join ', ') 도달</b></font>" }
    if ($dp -and [int]$dp.level -eq 1) { return "<font color=#0f766e>$($dp.label)</font>" }
    $nearest = @($stk.maLevels | Where-Object { $_ -and $_.state -eq "near" } | Sort-Object gapPct | Select-Object -First 1)
    if ($nearest.Count) { return "<font color=#0f766e>$($nearest[0].window)일선까지 $(([double]$nearest[0].gapPct).ToString('0.0'))%</font>" }
    return ""
}
# 메일도 페이지처럼 분야(watchlist.json 의 Group)별로 묶는다. 순서는 관심 종목 목록에 처음 나온 순서다.
function Get-GroupName { param($stk) if ($stk.group) { [string]$stk.group } else { "기타" } }
$groupOrder = @($stocks | ForEach-Object { Get-GroupName $_ } | Select-Object -Unique)
$inv = [Globalization.CultureInfo]::InvariantCulture

$rowsHtml = foreach ($s in $stocks) {
    $last = $s.series[-1]
    $prev = $s.series[-2]
    $diff = $last - $prev
    $pct = if ($prev -ne 0) { ($diff / $prev) * 100 } else { 0 }
    $up = $diff -ge 0
    $sign = if ($up) { "+" } else { "" }
    # 국내 증권 앱과 같은 색: 상승 빨강, 하락 파랑
    $color = if ($up) { "#c62828" } else { "#1f5fcc" }
    $arrow = if ($up) { "▲" } else { "▼" }
    $priceFmt = if ($s.currency -eq "₩") { "{0:N0}" -f $last } else { "{0:N2}" -f $last }
    # 메일 종목별 상세의 등락률은 기간별 등락 표의 '오늘'(perf.d1)과 같은 값을 공통 규칙 4로 적는다(2026-11-28). 전에는 여기서 따로
    # 계산해 소수 둘째 자리로 적어 같은 메일에 +4.6%와 4.55%가 함께 나왔다.
    $dayPct = if ($s.perf -and $null -ne $s.perf.d1) { [double]$s.perf.d1 } else { $pct }

    if ([math]::Abs($pct) -ge $MOVE_THRESHOLD_PCT) {
        $dir = if ($up) { "급등" } else { "급락" }
        [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) $dir $sign$($pct.ToString('N1'))%"; priority = [math]::Abs($pct) })
    }
    $cross = $s.cross
    if ($cross -eq "golden") { [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) 골든크로스"; priority = 80 }) }
    elseif ($cross -eq "dead") { [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) 데드크로스"; priority = 80 }) }
    if ($last -ge ($s.rangeHigh * 0.999)) { [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) 52주 신고가"; priority = 100 }) }
    elseif ($last -le ($s.rangeLow * 1.001)) { [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) 52주 신저가"; priority = 100 }) }

    # Watchlist alert levels. The subject only carries the day the level is crossed - a price that
    # stays under its level would otherwise sit in every subject until it recovers, and a constant
    # warning is one nobody reads. The row below says where it stands every day.
    $alertNotes = @()
    if ($null -ne $s.alertBelow) {
        $lv = if ($s.currency -eq "₩") { "{0:N0}" -f $s.alertBelow } else { "{0:N2}" -f $s.alertBelow }
        if ($last -le $s.alertBelow) {
            $alertNotes += "알림가 $($s.currency)$lv 아래"
            if ($prev -gt $s.alertBelow) { [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) $($s.currency)$lv 이탈"; priority = 110 }) }
        }
    }
    if ($null -ne $s.alertAbove) {
        $lv = if ($s.currency -eq "₩") { "{0:N0}" -f $s.alertAbove } else { "{0:N2}" -f $s.alertAbove }
        if ($last -ge $s.alertAbove) {
            $alertNotes += "알림가 $($s.currency)$lv 위"
            if ($prev -lt $s.alertAbove) { [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) $($s.currency)$lv 돌파"; priority = 110 }) }
        }
    }

    # Earnings within two weeks go on the row; within three days, in the subject too - a report
    # moves the price more than anything else this mail tracks, and it is scheduled.
    $earnHtml = ""
    if ($s.earnings -and $s.earnings.date) {
        $eDate = [datetime]::ParseExact($s.earnings.date, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)
        $dLeft = ($eDate - $nowKst.Date).Days
        if ($dLeft -ge 0 -and $dLeft -le 14) {
            $kind = if ($s.earnings.confirmed) { "확정" } else { "추정" }
            $when = "$($eDate.Month)/$($eDate.Day)" + $(if ($s.earnings.timing) { " $($s.earnings.timing)" } else { "" })
            $dText = if ($dLeft -eq 0) { "D-day" } else { "D-$dLeft" }
            $earnHtml = "<div style='font-size:12px;font-weight:600;color:#7a4a00;margin-top:3px;'>실적 발표 $when($kind, 현지 기준), $dText</div>"
            if ($dLeft -le 3) { [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) 실적 $dText"; priority = 75 }) }
        }
    }
    $alertHtml = if ($alertNotes.Count) { "<div style='font-size:12px;font-weight:700;color:#8f5200;margin-top:3px;'>⚑ $($alertNotes -join ', ')</div>" } else { "" }

    # 이평선 도달(매수 기준). 제목에는 처음 닿은 날만 올린다(이평선 근처에 며칠 머물면 매일 제목을 차지하므로).
    $maHtml = ""
    $hitLv = @($s.maLevels | Where-Object { $_ -and $_.buySignal })
    if ($hitLv.Count) {
        # 과거 성적 문장은 종목마다 같은 문장이 되풀이돼(10여 곳) 메일 상세에서는 뺐다. 주목할 점과 대시보드에 있다.
        $maStatTxt = ""
        $maHtml = "<div style='font-size:12px;font-weight:700;color:#0f766e;margin-top:3px;'>◎ $(($hitLv | ForEach-Object { "$($_.window)일선" }) -join ', ') 도달(매수 기준)</div>$maStatTxt"
        if (@($hitLv | Where-Object { $_.firstTouch }).Count) {
            [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) $($hitLv[0].window)일선 도달"; priority = 105 })
        }
    } elseif (@($s.maLevels | Where-Object { $_ -and $_.refSignal }).Count) {
        $refLv = @($s.maLevels | Where-Object { $_ -and $_.refSignal })
        $maHtml = "<div style='font-size:12px;color:#6e6c66;margin-top:3px;'>$(($refLv | ForEach-Object { "$($_.window)일선" }) -join ', ') 도달(참고, 고점 대비 $(([double]$s.ddNow).ToString('0.0'))%)</div>"
    } elseif ([double]$s.ddNow -ge [double]$buyRules.maMinDrawdownPct) {
        $nearLv = @($s.maLevels | Where-Object { $_ -and $_.state -eq "near" } | Sort-Object gapPct | Select-Object -First 1)
        if ($nearLv.Count) { $maHtml = "<div style='font-size:12px;color:#0f766e;margin-top:3px;'>$($nearLv[0].window)일선까지 $(([double]$nearLv[0].gapPct).ToString('0.0'))%(매수 대기)</div>" }
    }

    # 분할 매수 단계. 3단계는 색을 채운 표시로 눈에 띄게 하고, 제목에는 2단계 이상으로 오른 날만 올린다. 아래에 과거 성적.
    $dipHtml = ""
    $dp = $s.dip
    if ($dp -and $dp.level -ge 1) {
        $dipLabel = if ($dp.level -ge 3) {
            "<span style='background:#0f766e;color:#ffffff;font-weight:700;padding:1px 6px;border-radius:4px;'>$($dp.label)</span>"
        } elseif ($dp.level -eq 2) { "<b>$($dp.label)</b>:" } else { "$($dp.label):" }
        $dipStatTxt = ""
        $dipHtml = "<div style='font-size:12px;color:#0f766e;margin-top:4px;'>${dipLabel} $($dp.detail)</div>$dipStatTxt"
        if ($dp.firstDay -and $dp.level -ge 2) {
            [void]$highlights.Add([PSCustomObject]@{ text = "$($s.name) $($dp.label)"; priority = $(if ($dp.level -ge 3) { 115 } else { 104 }) })
        }
    }

    $trend = $s.maTrend
    $trendHtml = ""
    if ($trend) {
        $trendColor = if ($trend.tone -eq "up") { "#c62828" } elseif ($trend.tone -eq "down") { "#1f5fcc" } else { "#898781" }
        $trendHtml = "<div style='font-size:12px;font-weight:600;color:$trendColor;margin-top:4px;'>$($trend.text)</div>"
    }

    # 한 줄 해설은 바로 위 추세·단계 줄을 다시 말하는 문장이라 메일 상세에서는 뺐다(대시보드 카드에는 있다).
    $commentHtml = ""

    $newsHtml = ""
    if ($s.news -and $s.news.Count -gt 0) {
        # 종목 이름이나 티커가 제목에 있는 기사만, 국내 기사를 먼저(S&P 500 칸에 'Ingram Micro, S&P SmallCap 600 편입'이 붙었다).
        $nTerms = Get-NewsTerms $s
        $nCands = @($s.news | Where-Object { $_ -and $_.title -and (Test-TitleHasAny ([string]$_.title) $nTerms) })
        $nPick = @(@($nCands | Where-Object { -not $_.titleOriginal }) + @($nCands | Where-Object { $_.titleOriginal }) | Select-Object -First 1)
        $newsLines = foreach ($n in $nPick) {
            $tag = switch ($n.sentiment) {
                "good" { "<span style='color:#c62828;font-weight:700;'>[호재]</span> " }
                "bad"  { "<span style='color:#1f5fcc;font-weight:700;'>[악재]</span> " }
                default { "" }
            }
            # Headlines come from arbitrary outlets: an & or < in one is markup here, and a quote
            # in a link would end the href early.
            $nTitle = [System.Net.WebUtility]::HtmlEncode([string]$n.title)
            $nLink = [System.Net.WebUtility]::HtmlEncode([string]$n.link)
            "<div style='font-size:12px;color:#52514e;margin-top:3px;'>· $tag<a href='$nLink' style='color:#0f766e;text-decoration:none;'>$nTitle</a></div>"
        }
        $newsHtml = $newsLines -join ""
    }

    # 1개월 등락은 위 기간별 표로 옮겼다(이 칸에는 오늘 값만 둔다).
    $priceInner = @"
<div style="font-weight:650;font-size:14px;color:#0b0b0b;">$($s.currency)$priceFmt</div>
    $(if ([math]::Abs($dayPct) -lt 0.05) { "<div style='font-size:12px;font-weight:600;color:#52514e;'>보합</div>" } else { "<div style='font-size:12px;font-weight:600;color:$color;'>$arrow $((Format-RulePct $dayPct) -replace '^[+−]', '')</div>" })
"@
    $priceHtml = if ($s.pageUrl) { "<a href='$($s.pageUrl)' style='text-decoration:none;display:block;'>$priceInner</a>" } else { $priceInner }

    $rowHtml = @"
<tr>
  <td style="padding:10px 12px;border-bottom:1px solid #e1e0d9;width:auto;">
    <div style="font-weight:600;font-size:13px;color:#0b0b0b;">$($s.name)</div>
    <div style="font-size:12px;color:#898781;">$($s.ticker)</div>
    $trendHtml
    $commentHtml
    $maHtml
    $dipHtml
    $alertHtml
    $earnHtml
    $newsHtml
  </td>
  <td width="112" style="padding:10px 12px;border-bottom:1px solid #e1e0d9;text-align:right;white-space:nowrap;vertical-align:top;width:112px;max-width:112px;">
    $priceHtml
  </td>
</tr>
"@
    [PSCustomObject]@{ group = (Get-GroupName $s); html = $rowHtml }
}

# --- 메일 본문 덩어리. 순서는 페이지와 같다: 지금 주목할 점, 매수 단계, 공포·탐욕지수, 기간별 표, 일정, 종목별 상세.

# 지금 주목할 점. 단계별로 묶은 매수 단계 줄은 아래 '오늘의 매수 단계' 상자와 겹쳐서 빼고 다시 8개를 고른다.
$mailHighlights = @($allHighlights | Where-Object { $_.kind -ne "dipGroup" } | Sort-Object priority -Descending | Select-Object -First 8)
$mailHlLines = if ($mailHighlights.Count) {
    @($mailHighlights | ForEach-Object {
        $tagColor = if ($_.tag -match '^(매수 기준|분할 [123]단계)$') { "#0f766e" } else { "#6e6c66" }
        $hlItem = $_
        $hlNews = ""
        if ($hlItem.news) {
            $nd = [string]$hlItem.news.date
            $ndTxt = if ($nd -match '^\d{4}-(\d{2})-(\d{2})$') { "$([int]$matches[1])/$([int]$matches[2])" } else { "" }
            $nMeta = (@([string]$hlItem.news.source, $ndTxt) | Where-Object { $_ }) -join ", "
            $hlNews = "<br>&nbsp;&nbsp;&nbsp;<font size=2 color=#6e6c66>관련 기사: <a href='$([System.Net.WebUtility]::HtmlEncode([string]$hlItem.news.link))' style='color:#52514e;'>$([System.Net.WebUtility]::HtmlEncode([string]$hlItem.news.title))</a> ($([System.Net.WebUtility]::HtmlEncode($nMeta)))</font>"
        }
        "· <font color=$tagColor>[$($hlItem.tag)]</font> $([System.Net.WebUtility]::HtmlEncode([string]$hlItem.text))$hlNews"
    })
} else { @("· 평소보다 크게 움직인 종목이나 가까운 실적 발표는 없습니다.") }
$briefRows = @($brief | ForEach-Object {
    "<tr><td valign=top nowrap style='padding:3px 10px 3px 0;font-size:12px;font-weight:700;color:#0f766e;'>$([System.Net.WebUtility]::HtmlEncode([string]$_.label))</td><td style='padding:3px 0;font-size:12.5px;color:#0b0b0b;line-height:1.6;'>$([System.Net.WebUtility]::HtmlEncode([string]$_.text))</td></tr>"
})
# 한 줄 결론: 브리핑 상자 맨 위에 제목과 설명. 왼쪽 띠 색은 오늘 방향.
$mailHeadHtml = if ($headline) {
    $hc = switch ($headline.tone) { "up" { "#c62828" } "down" { "#1f5fcc" } default { "#6e6c66" } }
    "<div style='border-left:4px solid $hc;padding:1px 0 1px 10px;margin:2px 0 10px;'><div style='font-size:16px;font-weight:700;color:#0b0b0b;line-height:1.4;'>$([System.Net.WebUtility]::HtmlEncode([string]$headline.title))</div><div style='font-size:13px;color:#52514e;line-height:1.6;margin-top:3px;'>$([System.Net.WebUtility]::HtmlEncode([string]$headline.text))</div></div>"
} else { "" }
# 메일 모양은 업무 메일(work-dashboard)과 같게 맞춘다(2026-11-17): 구역 제목은 상자 밖 작은 회색 글씨, 상자는 흰 바탕,
# 상태(오늘 방향, 매수 구간)는 상자 왼쪽 띠 색으로만 보인다. 예전에는 상자마다 바탕색과 안쪽 제목이 달랐다.
$mailCard = "background:#ffffff;border:1px solid #e1e0d9;border-radius:8px;padding:13px 15px;"
$mailSub = "font-size:13.5px;font-weight:700;color:#0b0b0b;"
function Get-MailLabel { param([string]$t) "<div style='margin:22px 0 7px;font-size:12px;font-weight:700;color:#6e6c66;letter-spacing:0.6px;'>$t</div>" }
$mailBriefHtml = if ($briefRows.Count -or $mailHeadHtml) { "$(Get-MailLabel '오늘의 브리핑')<div style='$mailCard'>$mailHeadHtml<table cellpadding=0 cellspacing=0 style='border-collapse:collapse;'>$($briefRows -join '')</table></div>" } else { "" }
$mailHlHtml = "$(Get-MailLabel '지금 주목할 점')<div style='$mailCard'><div style='font-size:12.5px;color:#0b0b0b;line-height:1.65;'>$($mailHlLines -join '<br>')</div></div>"

# 시장 국면(고도화 1·2단계, 2026-11-29): 화면 '시장 국면' 카드와 같은 문장. 지수마다 국면, 위치, 다음 기준, 지표, 과거 비교 한 줄.
# 세 지수의 상태가 달라 상자 띠 대신 지수마다 왼쪽 3px 띠로 나타낸다.
function ConvertTo-MailText { param($s) [System.Net.WebUtility]::HtmlEncode([string]$s) }
$regMailHtml = ""
if (@($regimes).Count) {
    $regRows = @(foreach ($rg in $regimes) {
        $rc = switch ($rg.tone) { "up" { "#c62828" } "down" { "#1f5fcc" } default { "#6e6c66" } }
        $chips = (@($rg.factors | ForEach-Object {
            $c2 = if ($_.dir -gt 0) { "#c62828" } elseif ($_.dir -lt 0) { "#1f5fcc" } else { "#6e6c66" }
            $ar = if ($_.dir -gt 0) { "▲" } elseif ($_.dir -lt 0) { "▼" } else { "–" }
            "<font color=$c2>$ar $(ConvertTo-MailText $_.label)</font>"
        })) -join ", "
        "<div style='border-left:3px solid $rc;padding:1px 0 1px 10px;margin:0 0 12px;'>" +
        "<div><b style='font-size:13.5px;color:#0b0b0b;'>$(ConvertTo-MailText $rg.name)</b> <b style='font-size:15px;color:$rc;'>$(ConvertTo-MailText $rg.word)</b></div>" +
        "<div style='font-size:12.5px;color:#0b0b0b;line-height:1.6;'>$(ConvertTo-MailText $rg.pos) $(ConvertTo-MailText $rg.next)</div>" +
        "<div style='font-size:12.5px;line-height:1.6;'>$chips</div>" +
        "<div style='font-size:12.5px;color:#52514e;line-height:1.6;'>$(ConvertTo-MailText $rg.sum)</div>" +
        $(if ($rg.past) { "<div style='font-size:12.5px;color:#52514e;line-height:1.6;'><b style='color:#0b0b0b;'>과거 비교</b> $(ConvertTo-MailText $rg.past)</div>" } else { "" }) + "</div>"
    })
    $regMailHtml = "$(Get-MailLabel '시장 국면')<div style='$mailCard'>$($regRows -join '')<div style='font-size:12px;color:#898781;line-height:1.5;'>국면은 52주 고점 대비 하락률(10%면 조정, 20%면 약세장)과 200일선으로 정합니다. ▲는 상승 요인, ▼는 하락 요인입니다. 과거 비교는 지난 흐름이며 앞으로도 같다는 뜻은 아닙니다.</div></div>"
}
# 요즘 이슈(고도화 3단계): 화면 '요즘 이슈' 카드와 같은 주제·문장·관련 지수
$topicMailHtml = ""
if ($topics -and @($topics.items).Count) {
    $tl = @(foreach ($it in $topics.items) { "<div style='margin:0 0 7px;font-size:12.5px;color:#0b0b0b;line-height:1.6;'><b>$(ConvertTo-MailText $it.name)</b> $(ConvertTo-MailText $it.text) $(ConvertTo-MailText $it.idxLine)</div>" })
    $topicMailHtml = "$(Get-MailLabel '요즘 이슈')<div style='$mailCard'>$($tl -join '')<div style='font-size:12px;color:#898781;line-height:1.5;'>최근 7일 관심 종목 기사 $($topics.total)건을 제목 단어로 주제에 붙여 종목마다 같은 무게로 센 결과입니다. 한 기사가 여러 주제에 들 수 있습니다.</div></div>"
}

# 오늘의 매수 단계. 분할 매수 3, 2, 1단계와 이평선 도달(매수 기준) 종목을 한 상자에 모은다. 페이지에서는 카드와 표에
# 흩어져 있는 표시라, 메일에서는 오늘 살 구간인 종목을 한눈에 보이게 한다.
$ladderLines = @(foreach ($lvl in 3, 2, 1) {
    $grp = @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -eq $lvl } | Sort-Object { [double]$_.dip.dd } -Descending)
    if (-not $grp.Count) { continue }
    $lab = $grp[0].dip.label
    $tag = if ($lvl -ge 3) { "<span style='background:#0f766e;color:#ffffff;font-weight:700;padding:1px 6px;border-radius:4px;'>$lab</span>" }
        elseif ($lvl -eq 2) { "<font color=#0f766e><b>$lab</b></font>" } else { "<font color=#0f766e><b>$lab</b></font>" }
    # 종목 사이와 이유 사이가 모두 쉼표면 어디서 종목이 바뀌는지 안 보여서, 이유는 종목 이름 뒤 괄호에 넣는다.
    # 괄호 안 % 는 52주 고점 대비 하락률이다(아래 설명 줄에 적는다).
    $items = @($grp | ForEach-Object { "$($_.name)<font color=#6e6c66>($($_.dip.why -replace '고점 대비 ', ''))</font>$(if ($_.dip.firstDay) { ' <font color=#c62828><b>오늘 진입</b></font>' })" })
    "<tr><td valign=top nowrap>$tag</td><td>$($items -join ', ')</td></tr>"
})
$touchItems = @(foreach ($stk in $stocks) {
    $touched = @($stk.maLevels | Where-Object { $_ -and $_.buySignal })
    if ($touched.Count) { "$($stk.name)<font color=#6e6c66>($(($touched | ForEach-Object { "$($_.window)일선$(if ($_.intraday) { ' 장중' })" }) -join ', '))</font>" }
})
if ($touchItems.Count) { $ladderLines += "<tr><td valign=top nowrap><font color=#0f766e><b>◎ 이평선 도달</b></font></td><td>$($touchItems -join ', ')</td></tr>" }
$ddStepsM = @($buyRules.dip.drawdownSteps)
$maStepsM = @($buyRules.dip.maSteps)
$stepNames = @("분할 1단계", "분할 2단계", "분할 3단계")
$ruleParts = @(for ($i = 0; $i -lt [math]::Min(3, $ddStepsM.Count); $i++) {
    "$(if ($i -eq 0) { '52주 고점보다 ' })$($ddStepsM[$i])% 낮$(if ($i -lt $maStepsM.Count) { "거나 $($maStepsM[$i])일선에 닿으면" } else { '으면' }) $($stepNames[$i])"
})
$ladderBody = if ($ladderLines.Count) {
    "<table width=100% cellpadding=4 cellspacing=0 style='margin-top:4px;font-size:12.5px;color:#0b0b0b;line-height:1.5;'>$($ladderLines -join '')</table>"
} else { "<div style='font-size:12.5px;color:#52514e;margin-top:4px;'>오늘은 매수 단계에 든 종목이 없습니다.</div>" }
$ladderHtml = @"
$(Get-MailLabel '오늘의 매수 단계')
<div style="$($mailCard)border-left:4px solid #0f766e;">
  $ladderBody
  <div style="font-size:12px;color:#898781;margin-top:6px;line-height:1.5;">괄호 안 %는 52주 고점 대비 하락률입니다. $($ruleParts -join ', ')입니다. 1단계는 1차 매수, 2단계는 추가 매수, 3단계는 적극 매수 구간입니다. 지수는 고점 대비 하락만 보고, 코인은 20%, 40%, 60% 기준입니다. 이평선 도달은 52주 고점보다 $($buyRules.maMinDrawdownPct)% 넘게 내려온 상태일 때만 매수 기준입니다. 과거 10년 검증에서 뚜렷하게 나았던 것은 지수와 대형주의 3단계와 이평선 매수 기준이었습니다. 본인 매매 기준을 그대로 적용한 표시이며 매매를 권하는 것이 아닙니다.</div>
</div>
"@

# 3개월 수익률 결론 줄(2026-11-28). 화면 수익률 비교의 기본 화면(3개월, 원화 기준 꺼짐)과 같은 계산과 같은 문장이다.
# 모두 내림, 모두 오름, 섞임에 따라 문장을 나눈다. 값은 공통 규칙 4(10% 이상 정수, 0.0%는 보합)다.
# 순위 그림은 mail_charts.py 가 <!--MAIL_CHART_RETURNS--> 자리에 끼운다. 그림을 못 만든 날에도 이 줄은 글로 나간다.
function Get-RulePctHtml {
    param([double]$v)
    $c = if ([math]::Abs($v) -lt 0.05) { "#52514e" } elseif ($v -gt 0) { "#c62828" } else { "#1f5fcc" }
    "<b style='color:$c;'>$(Format-RulePct $v)</b>"
}
$retLine = ""
$retStk = @($stocks | Where-Object { $_.kind -ne "index" -and $_.perf -and $null -ne $_.perf.m3 } | Sort-Object { [double]$_.perf.m3 } -Descending)
if ($retStk.Count -ge 2) {
    $retTop = $retStk[0]; $retBot = $retStk[-1]
    $retTv = [double]$retTop.perf.m3; $retBv = [double]$retBot.perf.m3
    $retA = "$($retTop.name)($(Get-RulePctHtml $retTv))"; $retB = "$($retBot.name)($(Get-RulePctHtml $retBv))"
    $retAllDown = @($retStk | Where-Object { [double]$_.perf.m3 -gt -0.05 }).Count -eq 0
    $retAllUp = @($retStk | Where-Object { [double]$_.perf.m3 -lt 0.05 }).Count -eq 0
    $retLine = if ($retAllDown) { "3개월 동안 관심 종목이 모두 내렸습니다. 가장 적게 내린 종목은 $retA, 가장 많이 내린 종목은 ${retB}입니다." }
        elseif ($retAllUp) { "3개월 동안 관심 종목이 모두 올랐습니다. 가장 많이 오른 종목은 $retA, 가장 적게 오른 종목은 ${retB}입니다." }
        elseif ($retTv -ge 0.05 -and $retBv -le -0.05) { "3개월 동안 가장 많이 오른 종목은 $retA, 가장 많이 내린 종목은 ${retB}입니다." }
        else { "3개월 동안 수익률이 가장 높은 종목은 $retA, 가장 낮은 종목은 ${retB}입니다." }
    $retIdx = @($stocks | Where-Object { $_.kind -eq "index" -and $_.perf -and $null -ne $_.perf.m3 } | ForEach-Object { "$($_.name) $(Get-RulePctHtml ([double]$_.perf.m3))" })
    if ($retIdx.Count) { $retLine += " 같은 기간 시장 지수는 $($retIdx -join ', ')입니다." }
}

# 기간별 등락. 페이지 한눈 요약의 기간별 표와 분야별 등락 지도를 합친 모양이다(분야 소제목에 오늘 상승과 하락 종목 수).
$perfRows = @(foreach ($g in $groupOrder) {
    $members = @($stocks | Where-Object { (Get-GroupName $_) -eq $g })
    if (-not $members.Count) { continue }
    $d1s = @($members | ForEach-Object { if ($_.perf) { $_.perf.d1 } } | Where-Object { $null -ne $_ })
    $nUp = @($d1s | Where-Object { [double]$_ -gt 0 }).Count
    $nDown = @($d1s | Where-Object { [double]$_ -lt 0 }).Count
    $dirColor = if ($nUp -gt $nDown) { "#c62828" } elseif ($nDown -gt $nUp) { "#1f5fcc" } else { "#898781" }
    $dirArrow = if ($nUp -gt $nDown) { "▲ " } elseif ($nDown -gt $nUp) { "▼ " } else { "" }
    $dirTxt = (@($(if ($nUp) { "상승 $nUp" }), $(if ($nDown) { "하락 $nDown" })) | Where-Object { $_ }) -join ", "
    if (-not $dirTxt) { $dirTxt = "보합" }
    "<tr><td colspan=6 style='padding-top:10px;border-bottom:1px solid #e1e0d9;'><font style='font-size:12px' color=#6e6c66><b>$g</b></font> <font style='font-size:12px' color=$dirColor><b>$dirArrow$dirTxt</b></font></td></tr>"
    foreach ($stk in $members) {
        $trendM = $stk.maTrend
        $tc = if ($trendM -and $trendM.tone -eq "up") { "#c62828" } elseif ($trendM -and $trendM.tone -eq "down") { "#1f5fcc" } else { "#898781" }
        $sig = Get-MailSignal $stk
        $pf = $stk.perf
        $thr = if ($pf) { $pf.thr } else { $null }
        $valTxt = "$($stk.currency)$(Format-Price ([double]$stk.series[-1]) $stk.currency)"
        "<tr><td><b>$($stk.name)</b>$(if ($trendM) { " <font style='font-size:12px' color=$tc>$($trendM.text)</font>" })$(if ($sig) { "<br><font style='font-size:12px'>$sig</font>" })</td><td align=right nowrap>$valTxt</td>$(Get-MailPctCell $pf.d1 $thr.d1)$(Get-MailPctCell $pf.w1 $thr.w1)$(Get-MailPctCell $pf.m1 $thr.m1)$(Get-MailPctCell $pf.y1 $thr.y1)</tr>"
    }
})
$perfHtml = @"
$(Get-MailLabel '기간별 등락')
<div style="$mailCard">
  $(if ($retLine) { "<div style='font-size:13.5px;line-height:1.6;color:#0b0b0b;margin:0 0 10px;'>$retLine</div>" })<!--MAIL_CHART_RETURNS-->
  <table width="100%" cellpadding=4 cellspacing=0 style="margin-top:2px;font-size:12.5px;color:#0b0b0b;">
    <tr style="font-size:12px;color:#898781;"><td>종목 (최근 흐름)</td><td align=right>현재가</td><td align=right>오늘</td><td align=right>1주</td><td align=right>1개월</td><td align=right>1년</td></tr>
    $($perfRows -join "")
  </table>
  <div style="font-size:12px;color:#898781;margin-top:8px;line-height:1.5;">빨강은 상승, 파랑은 하락입니다. 칸 배경은 그 종목의 평소 등락 폭보다 크게 움직인 칸이고, 2배 이상이면 진하게 칠합니다.</div>
</div>
"@

# 관련 지표(2026-11-23). 화면 '관련 지표'와 같은 값·변화·기준일 글을 표 하나로 싣는다. 그래프는 화면에서 본다.
$indMailColor = @{ up = "#c62828"; down = "#1f5fcc"; flat = "#52514e" }
$indMailRows = New-Object System.Collections.ArrayList
$addIndGroup = {
    param([string]$g, [string]$note = "")
    [void]$indMailRows.Add("<tr><td colspan=4 style='padding:9px 0 2px;font-size:12px;font-weight:700;color:#6e6c66;'>$([System.Net.WebUtility]::HtmlEncode($g))$(if ($note) { "<span style='font-weight:400;'> $([System.Net.WebUtility]::HtmlEncode($note))</span>" })</td></tr>")
}
$addIndRow = {
    param($it, [string]$nameTxt)
    $chgM = if ($it.chgText) { "<font color=$($indMailColor[[string]$it.dir])>$([System.Net.WebUtility]::HtmlEncode([string]$it.chgText))</font>" } else { "" }
    $valM = [System.Net.WebUtility]::HtmlEncode("$($it.valueText)$(if ($it.unit) { " $($it.unit)" })")
    $dtM = if ($it.date) { Format-IndDate ([string]$it.date) } else { "" }
    $dtCell = if ($it.stale) { "<font color=#a15c00>$dtM, $($it.ageDays)일 전</font>" } else { "<font color=#898781>$dtM</font>" }
    [void]$indMailRows.Add("<tr><td>$([System.Net.WebUtility]::HtmlEncode($nameTxt))</td><td align=right nowrap>$valM</td><td align=right nowrap>$chgM</td><td align=right nowrap>$dtCell</td></tr>")
}
$memMail = @($indicators.memory | Where-Object { $_.valueText })
if ($memMail.Count) {
    & $addIndGroup "메모리 가격(DRAMeXchange 현물가, 달러)" "칩은 전일 대비, 모듈과 웨이퍼는 전주 대비입니다."
    foreach ($it in $memMail) { & $addIndRow $it "$($it.title)($($it.tag))" }
}
if (@($indicators.funds).Count) {
    & $addIndGroup "국내 증시 자금(금융투자협회)" "전일 대비입니다."
    foreach ($it in @($indicators.funds)) { & $addIndRow $it "$($it.title)" }
}
if (@($indicators.foreign).Count) {
    & $addIndGroup "외국인 매매(최근 5거래일 합계)" "금액은 수량에 종가를 곱해 어림했습니다."
    foreach ($it in @($indicators.foreign)) { & $addIndRow $it "$($it.name)" }
}
if ($indicators.vix -or $indicators.coinFg) {
    & $addIndGroup "시장 심리" "전일 대비입니다."
    foreach ($it in @($indicators.vix, $indicators.coinFg | Where-Object { $_ })) { & $addIndRow $it "$($it.title)" }
}
$indMailHtml = if ($indMailRows.Count) { @"
$(Get-MailLabel '관련 지표')
<div style="$mailCard">
  <table width="100%" cellpadding=3 cellspacing=0 style="font-size:12.5px;color:#0b0b0b;">
    <tr style="font-size:12px;color:#898781;"><td>지표</td><td align=right>값</td><td align=right>변화</td><td align=right>기준일</td></tr>
    $($indMailRows -join "")
  </table>
  $(if ($indicators.failNote) { "<div style='font-size:12px;color:#a15c00;margin-top:8px;line-height:1.5;'>$([System.Net.WebUtility]::HtmlEncode([string]$indicators.failNote))</div>" })
</div>
"@ } elseif ($indicators.failNote) { "$(Get-MailLabel '관련 지표')<div style='$mailCard'><div style='font-size:12.5px;color:#a15c00;'>$([System.Net.WebUtility]::HtmlEncode([string]$indicators.failNote))</div></div>" } else { "" }

# 다가오는 일정(14일). 페이지 '다가오는 일정'(120일)에서 가까운 것만 싣는다(실적 발표, FOMC, CPI, 금통위, 휴장).
$schedLines = @(foreach ($ev in $scheduleItems) {
    $d0 = [datetime]::ParseExact([string]$ev.date, "yyyy-MM-dd", $inv)
    $dEnd = [datetime]::ParseExact([string]$ev.end, "yyyy-MM-dd", $inv)
    $left = ($d0 - $nowKst.Date).Days
    if ($left -gt 14) { continue }
    $dTxt = if ($left -lt 0) { "진행 중" } elseif ($left -eq 0) { "오늘" } else { "D-$left" }
    $when = "$($d0.Month)/$($d0.Day)($($dayNames[[int]$d0.DayOfWeek]))$(if ($dEnd -gt $d0) { "~$($dEnd.Month)/$($dEnd.Day)" })"
    $evNote = if ($ev.note) { " <font style='font-size:12px' color=#898781>$([System.Net.WebUtility]::HtmlEncode([string]$ev.note))</font>" } else { "" }
    # 일정의 볼 점(고도화 3단계, 2026-11-29): 실적은 지난 발표 전후 이틀 반응, FOMC 는 2015년 이후 발표일 반응
    $evWhy = if ($ev.why) { "<br><font style='font-size:12px' color=#52514e>$([System.Net.WebUtility]::HtmlEncode([string]$ev.why))</font>" } else { "" }
    "<tr><td nowrap valign=top>$when</td><td nowrap valign=top><font color=#6e6c66>$dTxt</font></td><td><font color=#6e6c66>[$($ev.kind)]</font> $([System.Net.WebUtility]::HtmlEncode([string]$ev.title))$evNote$evWhy</td></tr>"
})
$scheduleMailHtml = if ($schedLines.Count) { @"
$(Get-MailLabel '다가오는 일정 (14일)')
<div style="$mailCard">
  <table width="100%" cellpadding=3 cellspacing=0 style="margin-top:4px;font-size:12.5px;color:#0b0b0b;">
    $($schedLines -join "")
  </table>
</div>
"@ } else { "" }

# 종목별 상세. 분야마다 소제목과 표를 따로 둔다(페이지 카드 구역과 같다).
$detailHtml = (@(foreach ($g in $groupOrder) {
    $rows = @($rowsHtml | Where-Object { $_.group -eq $g } | ForEach-Object { $_.html })
    if (-not $rows.Count) { continue }
    @"
<div style="margin:14px 0 6px;$mailSub">$g</div>
  <table style="width:100%;border-collapse:collapse;background:#ffffff;border:1px solid #e1e0d9;border-radius:8px;">
    $($rows -join "`n")
  </table>
"@
})) -join "`n"

$fxLine = if ($usdKrw) { " · USD/KRW $($usdKrw.ToString('N2'))" } else { "" }
$fgLine = if ($fearGreed) { " · 공포·탐욕지수 $($fearGreed.score)($($fearGreed.ratingKo))" } else { "" }
$intraLine = if ($krIntraday) { " · 국내 종목은 $krTimeTxt 장중 가격" } else { "" }

# 공포·탐욕지수 안내 블록. 지금까지 메일에는 제목줄에 점수와 밴드만 붙어 있었는데, 이 숫자 하나로
# 매수 시점을 잡는다면 판단에 필요한 절반이 빠져 있는 셈이었다 — 원칙상 어느 구간인지가 없었다.
#
# 방향을 같이 싣는 이유: 같은 "공포 40" 이라도 어제 52 에서 내려온 40 과 어제 28 에서 올라온 40 은
# 역발상 전략에서 다른 뜻이다. 전자는 공포가 깊어지는 중이고 후자는 풀리는 중이다. 숫자 하나만
# 던져두면 그 차이가 안 보인다.
$fgBlockHtml = ""
if ($fearGreed) {
    $act = Get-FearGreedAction -rating $fearGreed.rating
    if ($act) {
        # 메일은 라이트 전용이라 페이지 토큰 대신 고정 hex 를 쓴다. 매수 구간은 초록, 매도 구간은
        # 빨강 — 밴드 색(공포=빨강)이 아니라 '행동' 색이다. 공포 구간이 빨간 배경에 "매수"라고
        # 적혀 있으면 한눈에 반대로 읽힌다.
        $pal = switch ($act.tone) {
            "buy-strong"  { @{ fg = "#0a6b0a"; bg = "#eaf4ea"; br = "#bcd9bc"; edge = "#0a6b0a" } }
            "buy"         { @{ fg = "#0a6b0a"; bg = "#f1f6f1"; br = "#cfe3cf"; edge = "#5ba25b" } }
            "hold"        { @{ fg = "#52514e"; bg = "#f5f5f3"; br = "#e1e0d9"; edge = "#a3a199" } }
            "sell"        { @{ fg = "#b3221f"; bg = "#fdeeee"; br = "#f3caca"; edge = "#d97a78" } }
            "sell-strong" { @{ fg = "#b3221f"; bg = "#fbe3e3"; br = "#eebbbb"; edge = "#b3221f" } }
        }

        $prev = @($fearGreed.history | Where-Object { $_.label -eq "전일" })[0]
        $trendHtml = ""
        if ($prev) {
            $delta = $fearGreed.score - $prev.score
            $trendHtml = if ($delta -lt 0) {
                "전일 $($prev.score)에서 오늘 $($fearGreed.score)$(Get-JosaRo ([string]$fearGreed.score)) $([math]::Abs($delta))p 내려 <b>공포가 깊어졌습니다</b>."
            } elseif ($delta -gt 0) {
                "전일 $($prev.score)에서 오늘 $($fearGreed.score)$(Get-JosaRo ([string]$fearGreed.score)) ${delta}p 올라 <b>공포가 누그러졌습니다</b>."
            } else {
                "전일과 같은 $($fearGreed.score)입니다."
            }
        }
        $trendRow = if ($trendHtml) { "<div style='font-size:12px;color:#52514e;margin-top:6px;'>$trendHtml</div>" } else { "" }

        $fgBlockHtml = @"
$(Get-MailLabel '시장 심리 (CNN 공포·탐욕지수)')
<div style="$($mailCard)border-left:4px solid $($pal.edge);">
  <div>
    <span style="font-size:26px;font-weight:bold;color:#0b0b0b;vertical-align:middle;">$($fearGreed.score)</span>
    <span style="font-size:13px;color:#52514e;vertical-align:middle;">$($fearGreed.ratingKo)</span>
    <span style="font-size:14px;font-weight:bold;color:$($pal.fg);vertical-align:middle;margin-left:6px;">$($act.text)</span>
  </div>
  $trendRow
  <div style="font-size:12px;color:#898781;margin-top:7px;line-height:1.5;">
    "공포에 사고 탐욕에 팔라"는 원칙을 CNN 구간에 붙인 참고 문구이며 매매 신호가 아닙니다.
    극단적 공포는 바닥 직전에도 나오지만 하락이 더 이어지는 구간에도 나옵니다.
  </div>
</div>
"@
    }
} else {
    # CNN 이 끝내 응답하지 않은 날. 전에는 이 블록과 제목의 "공포 NN · 매수 고려"가 둘 다 말없이
    # 사라져서, 지수를 보고 매수 시점을 잡는 사람에게는 신호가 빠진 날과 평범한 날이 구분되지
    # 않았다. 빠졌다는 사실 자체를 보여준다.
    $fgBlockHtml = @"
$(Get-MailLabel '시장 심리 (CNN 공포·탐욕지수)')
<div style="$($mailCard)border-left:4px solid #a15c00;">
  <div style="font-size:13px;font-weight:bold;color:#a15c00;">⚠ 오늘은 공포·탐욕지수를 받지 못했습니다</div>
  <div style="font-size:12px;color:#52514e;margin-top:4px;">CNN 사이트가 응답하지 않았습니다. 다음 실행 때 자동으로 다시 조회합니다. 급한 경우 <a href="https://edition.cnn.com/markets/fear-and-greed" style="color:#0f766e;">CNN Fear &amp; Greed</a>에서 직접 확인하시기 바랍니다.</div>
</div>
"@
}

# Email subject lines are plain text by spec — a hyperlink can't live there. The equivalent is a
# prominent button at the very top of the body, which is one tap away in any mail client.
$dashboardUrl = "https://jhkim0603.github.io/stockdashboard/"

# The color-scheme meta pair says this mail is designed for light and only light. Without it,
# Gmail's and Apple Mail's dark modes decide for themselves which colours to invert, and they
# invert backgrounds more eagerly than text - which is how a card ends up dark grey with the
# near-black heading still sitting on it. Declaring one scheme opts the message out of that
# guesswork. Kept as a PowerShell comment rather than an HTML one so it is not mailed.
# 메일 그림: <!--MAIL_CHARTS--> 자리에 워크플로의 mail_charts.py 가 브리핑 바로 아래 그림 두 장(매수 단계 지도,
# 공포·탐욕지수 1년)을 끼운다(첨부 그림을 cid 로 부름). 그림을 못 만들면 주석 그대로 남아 글로만 나간다.
# 3개월 수익률 순위 그림은 기간별 등락 상자 안 <!--MAIL_CHART_RETURNS--> 자리에 따로 들어간다(2026-11-28).
$emailHtml = @"
<!DOCTYPE html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta name="color-scheme" content="light">
<meta name="supported-color-schemes" content="light">
</head>
<body style="margin:0;padding:0;background:#f9f9f7;font-family:'Malgun Gothic',sans-serif;">
<div style="max-width:600px;margin:0 auto;padding:24px 16px;">
  <h2 style="margin:0 0 4px;color:#0b0b0b;">JH 투자 DASHBOARD</h2>
  <div style="font-size:12px;color:#898781;margin-bottom:14px;">$emailDateStr 기준$fxLine$fgLine$intraLine</div>
  <div style="margin-bottom:4px;">
    <a href="$dashboardUrl" style="display:inline-block;background:#0f766e;color:#ffffff;font-size:13px;font-weight:bold;text-decoration:none;padding:10px 18px;border-radius:6px;">📊 대시보드 열기 →</a>
  </div>
  $mailBriefHtml
  $regMailHtml
  <div style="margin-top:22px;"><!--MAIL_CHARTS--></div>
  $mailHlHtml
  $topicMailHtml
  <!--FALLBACK_START-->$ladderHtml
  $fgBlockHtml<!--FALLBACK_END-->
  $perfHtml
  $indMailHtml
  $scheduleMailHtml
  $(Get-MailLabel '종목별 상세')
  $detailHtml
  <div style="margin-top:22px;font-size:12px;color:#898781;line-height:1.6;">
    출처: 시세 Yahoo Finance, 뉴스 Google 뉴스(영문 기사는 자동 번역), 메모리 가격 DRAMeXchange(TrendForce), 증시 자금 금융투자협회, 외국인 매매 네이버 증권, 코인 공포·탐욕지수 Alternative.me. 개인 투자 판단의 참고용 요약입니다.<br>
    실적, 목표주가, 이동평균선, 전체 차트는 <a href="$dashboardUrl" style="color:#0f766e;">대시보드</a>에서 확인하시기 바랍니다.
  </div>
</div>
</body></html>
"@

# Set-Content -Encoding UTF8 writes a BOM, which would leak into the mail subject/body as a
# stray character in some clients — write both files BOM-less instead.
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllText((Join-Path $root "email-summary.html"), $emailHtml, $utf8NoBom)
# 제목에도 지수와 구간을 넣는다. 받은편지함 목록에서 메일을 열지 않고도 오늘이 어느 구간인지
# 보이고, 나중에 "공포 20" 같은 말로 지난 메일을 찾을 수도 있다.
$fgSubject = if ($fearGreed) {
    $a = Get-FearGreedAction -rating $fearGreed.rating
    if ($a) { " · $($fearGreed.ratingKo) $($fearGreed.score) · $($a.text)" } else { "" }
} else { " · 공포지수 수집실패" }
# 특이사항이 공포·탐욕지수보다 앞에 온다. 지수는 매일 있는 상시 정보지만 특이사항은 있는 날만
# 붙는 예외 정보라 먼저 읽혀야 하고, 무엇보다 받은편지함 목록(특히 모바일은 40자 안팎에서 잘림)
# 에서 뒤에 두면 정작 알려야 할 내용이 통째로 잘려 나간다. 없는 날은 예전과 똑같은 제목이 된다.
$topHighlights = @($highlights | Sort-Object priority -Descending | Select-Object -First 3 -ExpandProperty text)
$highlightSubject = if ($topHighlights.Count -gt 0) { " · ⚠ " + ($topHighlights -join ", ") } else { "" }
# 시장 국면(2026-11-29): 나스닥과 코스피의 국면을 특이사항 뒤, 공포·탐욕지수 앞에 둔다.
$regSubject = if (@($regimes).Count) { " · " + ((@($regimes | Where-Object { $_.sym -eq "^IXIC" -or $_.sym -eq "^KS11" } | ForEach-Object { "$($_.name) $($_.word)" })) -join ", ") } else { "" }
[System.IO.File]::WriteAllText((Join-Path $root "email-subject.txt"), "JH 투자 DASHBOARD - $emailDateStr$highlightSubject$regSubject$fgSubject", $utf8NoBom)
$emailKb = [math]::Round($utf8NoBom.GetByteCount($emailHtml) / 1KB, 1)
Write-Host "Email summary written: email-summary.html ($emailKb KB)"
# work-dashboard 와 같은 경고. Gmail 은 본문이 102KB 를 넘으면 뒷부분을 '[메시지 잘림]'으로 접는다(이 메일에서는
# 맨 아래 종목별 상세가 사라진다). 2026-10-29 개편으로 34KB 에서 46KB 가 됐다. 배포는 막지 않는다.
if ($emailKb -gt 90) {
    Write-Warning "메일 본문 $emailKb KB - Gmail 잘림 기준(102KB)에 가깝습니다. 종목별 기사 수나 섹션을 줄이세요."
    if ($env:CI) { Write-Host "::warning::메일 본문 $emailKb KB - Gmail 잘림 기준 102KB 의 $([math]::Round($emailKb / 102 * 100))%" }
}

# --- Output checks -------------------------------------------------------------------------
# Same idea as work-dashboard's: the checks that used to be made by eye after a run. Failing
# here stops the workflow before the mail and Pages steps, so yesterday's good page stays up
# rather than a half-built one going out with a green checkmark. A ticker with no news in the
# 21-day window is normal and is not checked.
$problems = New-Object System.Collections.Generic.List[string]

$renderedHtml = Get-Content -Path $outPath -Raw -Encoding UTF8
foreach ($token in @("__STOCKS_JSON__", "__USDKRW_JSON__", "__USDKRW_SERIES_JSON__", "__FEARGREED_JSON__", "__FETCHED_AT__", "__HIGHLIGHTS_JSON__", "__SCHEDULE_JSON__", "__STRIP_JSON__", "__BRIEF_JSON__", "__SIGNAL_LOG_JSON__", "__INDICATORS_JSON__")) {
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
