# stock-analysis.ps1 - Update-StockDashboard.ps1 이 점(.)으로 불러 쓰는 계산·화면 부분(2026-12-04, 점검 뒤 4번 구조 정리로 본 파일에서 나눔).
# 혼자 실행하지 않는다. 변수와 함수는 본 파일과 같은 범위에 있고, 파일 경로는 본 파일의 $root 를 쓴다.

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
    # QQQ·SPY(분야 '지수 ETF', 2026-12-05)는 지수와 같은 성적을 붙인다.
    if ($st.kind -eq "index" -or $st.group -eq "지수 ETF") { "지수" } elseif ($st.kind -eq "crypto") { "코인" } elseif ($st.group -eq "레버리지 ETF") { "레버리지 ETF" } else { "개별 종목" }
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
        text  = "$($g)에서 같은 신호는 $($x.n)번 나왔고 1년 뒤 $($x.up)번($($x.hit)%) 올랐습니다. 평소(모든 날 $($x.baseHit)%)$(Get-CompareWord $x.hit $x.baseHit)." +
                $(if ($mae) { " 산 뒤 3개월 안에 보통 $mae% 더 내려갔습니다." } else { "" })
        short = "같은 신호가 켜진 뒤 1년이 지나 오른 경우는 $($x.hit)%였습니다(평소 $($x.baseHit)%)."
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
        # 국내 장중 실행이면 아직 마감 전이라 '마감했습니다'가 아니라 '지금 n% 위에 있습니다'로 쓴다(2026-12-14 표현 점검: 11:17 메일에 '마감했습니다').
        $krOpen = $krIntraday -and ([string]$st.symbol -match '\.K[SQ]$|^\^K[SQ]')
        $hitEnd = if ($krOpen) { "지금 $(([double]$first.gapPct).ToString('0.0'))% 위에 있습니다" } else { "$(([double]$first.gapPct).ToString('0.0'))% 위에서 마감했습니다" }
        $hitTxt = if ($first.intraday) { "장중 $slopeTxt $names($priceTxt)까지 내려왔다가 $hitEnd" } else { "$slopeTxt $names($priceTxt)에 닿았습니다" }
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
        # 미국 지수는 VIX 40 이상으로도 3단계가 된다(buy-rules.json 의 dip.vixRule). 숫자 뒤에는 조사를 붙이지 않는다.
        $vixPart = if ($dip.vixRule) { "VIX가 $(([double]$dip.vixRule.vix).ToString('0.#')) 이상($(([double]$dip.vix).ToString('0.0')))이 되어" } else { "" }
        $how = if ($dip.byVix -and $dip.byDrawdown) { "$ddPart 내려오고 $vixPart" }
            elseif ($dip.byVix) { $vixPart }
            elseif ($dip.byDrawdown -and $dip.byMa) { "$ddPart 내려오고 $($dip.byMa)일선에 닿아" }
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
        $relA = [math]::Abs([double]$st.relM1)
        $relT = if ($relA -ge 9.95) { [math]::Round($relA).ToString("0") } else { $relA.ToString("0.0") }   # 공통 규칙 4(10% 이상 정수)
        Add-Highlight "시장 대비" "$topic 최근 1개월 $($st.relBase)보다 ${relT}%p $relWord." (40 + [math]::Abs([double]$st.relM1) / 10) $st.symbol
    }
}
# 이미 2단계 이상에 있던 종목은 단계별로 한 줄에 묶는다. 하락장에서는 여러 종목이 한꺼번에 같은 단계에 머물러서, 한 종목씩
# 올리면 지금 주목할 점이 이 표시로 가득 찬다. 1단계는 흔해서 오른 날에만 올린다.
foreach ($lvl in 3, 2) {
    $grp = @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -eq $lvl -and -not $_.dip.firstDay } | Sort-Object { [double]$_.dip.dd } -Descending)
    if (-not $grp.Count) { continue }
    $grpLabel = $grp[0].dip.label
    $prioGrp = if ($lvl -eq 3) { 100 } else { 94 }
    if (-not @($grp | Where-Object { $_.dip.byMa -or $_.dip.byVix }).Count) {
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
    # 뜻이 통하지 않거나 줄과 상관없는 글이 많았다(2026-11-12). 2026-12-08 부터는 번역을 하지 않고, 국내 기사가 없는 종목만 영문 원문 제목이 남는다.
    $koNews = @($cands | Where-Object { -not $_.en })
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
        # 없는 쪽을 '0개'로 세지 않는다(2026-12-14 표현 점검: '상승 요인 0개, 하락 요인 4개' → '4개가 하락 요인이고, 상승 요인은 없습니다').
        $nfTxt = if ($nF) { "(중립 ${nF}개)" } else { "" }
        $sumTxt = if ($nU -eq 0 -and $nD -gt 0) { "지표 $($F.Count)개 중 ${nD}개가 하락 요인이고, 상승 요인은 없습니다$nfTxt." }
            elseif ($nD -eq 0 -and $nU -gt 0) { "지표 $($F.Count)개 중 ${nU}개가 상승 요인이고, 하락 요인은 없습니다$nfTxt." }
            elseif ($nU -eq 0 -and $nD -eq 0) { "지표 $($F.Count)개가 모두 중립입니다." }
            else { "지표 $($F.Count)개 중 상승 요인 ${nU}개, 하락 요인 ${nD}개입니다$nfTxt." }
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
            # 나란히 적는 두 값은 자릿수를 맞추되, 둘 다 10% 이상이면 정수로 쓴다(공통 규칙 4, 2026-12-14: '+19.2%, +14.5%' → '+19%, +15%').
            $bothBig = [math]::Abs([double]$y1.same.med) -ge 9.95 -and [math]::Abs([double]$y1.all.med) -ge 9.95
            $medS = if ($bothBig) { Format-Pct1 $y1.same.med } else { $y1.same.medT }
            $medA = if ($bothBig) { Format-Pct1 $y1.all.med } else { $y1.all.medT }
            $line = "${fromY}년 이후 '$($rg.word)'이었던 $($y1.same.n.ToString('N0', $invC))거래일 가운데 1년 뒤 오른 때가 $($y1.same.up)%, 보통 ${medS}였습니다. 모든 날은 $($y1.all.up)%, 보통 ${medA}입니다."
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
        # 문장 속 날짜는 '2026.6'이 아니라 '2026년 6월'(공통 규칙 4, 2026-12-14 표현 점검). 표의 칸은 그대로 '2026.6'.
        $mxD = "$($mx.d.Substring(0, 4))년 $([int]$mx.d.Substring(5, 2))월"
        $why = "지난 $($rx.Count)번 실적 발표 전후 이틀 등락 폭은 평균 $($avgA.ToString('0.0', $invC))%였고, 가장 컸던 때는 $mxD $(Format-Pct1 $mx.pct)입니다."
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
        $koNews = @(foreach ($s in $stocks) { foreach ($nw in @($s.news)) { if ($nw -and $nw.title -and -not $nw.en) { $nw } } })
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
            # '8~28일 전 기록 평균'은 개발자 말이라 '직전 3주 평균'으로 쓴다(최근 7일 앞의 3주, 부동산 '직전 4주 평균'과 같은 꼴, 2026-12-14).
            $dvTxt = if ($null -eq $r.dv) { "" } elseif ($r.dv -ge 1) { "로 직전 3주 평균보다 $([math]::Round($r.dv))%p 늘었습니다." } elseif ($r.dv -le -1) { "로 직전 3주 평균보다 $([math]::Round(-$r.dv))%p 줄었습니다." } else { "로 직전 3주 평균과 비슷합니다." }
            $shareTxt = "기사 비중이 $([math]::Round($r.share))%$(if ($dvTxt) { $dvTxt } else { '입니다.' })"
            $symTxt = if (@($r.syms).Count) { " 주로 $((@($r.syms) | ForEach-Object { $symName[$_] }) -join '·') 기사입니다." } else { "" }
            [PSCustomObject]@{
                key = $r.key; name = $r.name; n = $r.n; share = $r.share; dv = $r.dv; rise = ($rise -contains $r)
                text = "$shareTxt$symTxt"
                idx = @($idx)
                idxLine = $(if ($idx.Count) { "관련 수치는 $((@($idx) | ForEach-Object { $_.m }) -join ', ')입니다." } else { "" })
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
# 같은 쪽으로 움직인 지수를 한 문장으로 묶는다(2026-12-14 표현 점검, 국내 시황 기사처럼). '코스닥은 2.9% 올랐습니다. S&P 500은 0.3% 올랐습니다.'처럼
# 같은 끝맺음이 이어지던 것을 '코스닥은 2.9%, S&P 500은 0.3% 올랐습니다.'로. 연속 기록·급등 같은 다른 꼴의 문장은 그대로 둔다.
function Join-SameMove {
    param([string[]]$sents)
    $out = New-Object System.Collections.ArrayList
    $parts = New-Object System.Collections.ArrayList
    $verb = ""
    $flush = {
        if ($parts.Count) { [void]$out.Add("$($parts -join ', ') $verb.") }
        $parts.Clear()
    }
    foreach ($s in @($sents)) {
        $m = [regex]::Match([string]$s, '^(\S.*?[은는] [\d.,]+%) (올랐습니다|내렸습니다)\.$')
        if ($m.Success -and $m.Groups[1].Value -notmatch '(니다|었고|였고)') {
            if ($parts.Count -and $verb -ne $m.Groups[2].Value) { & $flush }
            $verb = $m.Groups[2].Value
            [void]$parts.Add($m.Groups[1].Value)
        } else {
            & $flush
            if ($s) { [void]$out.Add([string]$s) }
        }
    }
    & $flush
    @($out)
}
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
$headline = if ($hlTitle) { [PSCustomObject]@{ tone = $hlTone; title = $hlTitle; text = ((Join-SameMove $hlText) -join " ") } } else { $null }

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
Add-Brief "시장" ((Join-SameMove $mk) -join " ")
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
    # 'KOSPI 20일선'은 종목이 아니라 선 이름으로 읽혀 'KOSPI(20일선)'으로 쓴다(2026-12-14 표현 점검).
    $sig += "이평선에 닿아 있는 종목은 $(($maKeep | ForEach-Object { $w = @($_.maLevels | Where-Object { $_ -and $_.buySignal })[0].window; "$($_.name)(${w}일선)" }) -join ', ')입니다."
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
    if ($pct -ge 60 -or $pct -le 50) { $why += "과거 성적 $([int]$pct)점" }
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
$signalLogPath = Join-Path $root "signal-log.json"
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

# 과거 기반 예상(2026-12-05, 사용자 결정 B). 워크플로가 이 스크립트보다 먼저 돌리는 scripts/forecast.py 의 결과(forecast.json)를
# 읽어 화면(FORECAST)과 메일이 같이 쓴다. 파일이 없거나 30시간 넘게 지났으면 그렇다고 적는다(말없이 빼지 않음).
$forecast = $null
$forecastRaw = "null"
$forecastNote = ""
$fcPath = Join-Path $root "forecast.json"
if (Test-Path $fcPath) {
    try {
        $forecastRaw = [System.IO.File]::ReadAllText($fcPath, [System.Text.Encoding]::UTF8)
        $forecast = $forecastRaw | ConvertFrom-Json
        $fcAt = [datetime]::ParseExact(([string]$forecast.asOf), "yyyy-MM-dd HH:mm", $invC)
        if (($nowKst - $fcAt).TotalHours -gt 30) {
            $forecastNote = "과거 기반 예상은 $($fcAt.Month)/$($fcAt.Day) $($fcAt.ToString('HH:mm', $invC))에 계산한 값입니다. 이번 갱신에서는 새로 만들지 못했습니다."
        }
        if (@($forecast.fail).Count) { $forecastNote = ($forecastNote + " 이번에 시세를 받지 못해 예상이 없는 종목이 있습니다: $(@($forecast.fail) -join ', ').").Trim() }
    } catch {
        $forecast = $null; $forecastRaw = "null"
        $forecastNote = "과거 기반 예상 파일을 읽지 못했습니다."
        Write-Warning "forecast.json 을 읽지 못했습니다: $($_.Exception.Message)"
    }
} else {
    $forecastNote = "이번 갱신에서는 과거 기반 예상을 만들지 못했습니다."
}
Write-Host "과거 기반 예상: $(if ($forecast) { "$(@($forecast.items).Count)종목, $($forecast.asOf) 계산" } else { '없음' })$(if ($forecastNote) { " ($forecastNote)" })"
$forecastJson = '{"note":' + (ConvertTo-Json -InputObject ([string]$forecastNote) -Compress) + ',"d":' + $forecastRaw.Trim().Replace("</", "<\/") + '}'

# QQQ·SPY 매수 지표(2026-12-05, 사용자 요청 "특히 qqq SPY의 매수신호를 줄 수 있는 지표도 검토해줘 반영해줘").
# 워크플로가 먼저 돌리는 scripts/index_signals_live.py 의 결과(index-signals.json)를 화면(IDXSIG)과 메일이 같이 쓴다.
# 검증 성적은 그 파일 안의 stats(index-signal-stats.json)다. 없거나 30시간 넘게 지났으면 그렇다고 적는다.
$idxSig = $null
$idxSigRaw = "null"
$idxSigNote = ""
$isPath = Join-Path $root "index-signals.json"
if (Test-Path $isPath) {
    try {
        $idxSigRaw = [System.IO.File]::ReadAllText($isPath, [System.Text.Encoding]::UTF8)
        $idxSig = $idxSigRaw | ConvertFrom-Json
        $isAt = [datetime]::ParseExact(([string]$idxSig.asOf), "yyyy-MM-dd HH:mm", $invC)
        if (($nowKst - $isAt).TotalHours -gt 30) {
            $idxSigNote = "QQQ·SPY 매수 지표는 $($isAt.Month)/$($isAt.Day) $($isAt.ToString('HH:mm', $invC))에 계산한 값입니다. 이번 갱신에서는 새로 만들지 못했습니다."
        }
        if (@($idxSig.fail).Count) { $idxSigNote = ($idxSigNote + " 이번에 시세를 받지 못한 종목이 있습니다: $(@($idxSig.fail) -join ', ').").Trim() }
        if ($idxSig.vixFail) { $idxSigNote = ($idxSigNote + " VIX를 받지 못해 VIX 지표는 비어 있습니다.").Trim() }
    } catch {
        $idxSig = $null; $idxSigRaw = "null"
        $idxSigNote = "QQQ·SPY 매수 지표 파일을 읽지 못했습니다."
        Write-Warning "index-signals.json 을 읽지 못했습니다: $($_.Exception.Message)"
    }
} else {
    $idxSigNote = "이번 갱신에서는 QQQ·SPY 매수 지표를 만들지 못했습니다."
}
Write-Host "QQQ·SPY 매수 지표: $(if ($idxSig) { "$(@($idxSig.items).Count)종목, $($idxSig.asOf) 계산" } else { '없음' })$(if ($idxSigNote) { " ($idxSigNote)" })"
$idxSigJson = '{"note":' + (ConvertTo-Json -InputObject ([string]$idxSigNote) -Compress) + ',"d":' + $idxSigRaw.Trim().Replace("</", "<\/") + '}'

$template = Get-Content -Path (Join-Path $root "template.html") -Raw -Encoding UTF8
$output = $template.Replace("__STOCKS_JSON__", $stocksJson).Replace("__USDKRW_JSON__", $usdKrwJson).Replace("__USDKRW_SERIES_JSON__", $usdKrwSeriesJson).Replace("__FEARGREED_JSON__", $fearGreedJson).Replace("__FETCHED_AT__", $fetchedAt).Replace("__HIGHLIGHTS_JSON__", $highlightsJson).Replace("__SCHEDULE_JSON__", $scheduleJson).Replace("__STRIP_JSON__", $stripJson).Replace("__BRIEF_JSON__", $briefJson).Replace("__SIGNAL_LOG_JSON__", $signalLogJson).Replace("__HEADLINE_JSON__", $headlineJson).Replace("__INDICATORS_JSON__", $indicatorsJson).Replace("__KR_INTRADAY__", $(if ($krIntraday) { $krTimeTxt } else { "" }))

# 고도화 1~3단계(2026-11-29): 시장 국면, 과거와 비교, 요즘 이슈
$output = $output.Replace("__REGIME_JSON__", (ConvertTo-JsonOrNull -InputObject @($regimes) -Depth 6)).Replace("__HISTORY_JSON__", (ConvertTo-JsonOrNull -InputObject $history -Depth 8)).Replace("__TOPICS_JSON__", (ConvertTo-JsonOrNull -InputObject $topics -Depth 6)).Replace("__FORECAST_JSON__", $forecastJson).Replace("__IDXSIG_JSON__", $idxSigJson)
# 간밤 미국 증시(2026-12-12): 3대 지수 등락, 크게 움직인 지표, 마감 기사 제목. 만들지 못했으면 null(칸을 그리지 않음).
$output = $output.Replace("__USNIGHT_JSON__", (ConvertTo-JsonOrNull -InputObject $usNight -Depth 5))

$outPath = Join-Path $root "dashboard.html"
Set-Content -Path $outPath -Value $output -Encoding UTF8

Write-Host "Dashboard updated: $outPath"
if (-not $env:CI) {
    Start-Process $outPath
}

