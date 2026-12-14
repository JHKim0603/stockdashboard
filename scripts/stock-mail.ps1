# stock-mail.ps1 - Update-StockDashboard.ps1 이 점(.)으로 불러 쓰는 메일 부분(2026-12-04, 점검 뒤 4번 구조 정리로 본 파일에서 나눔).
# 혼자 실행하지 않는다. 변수와 함수는 본 파일과 같은 범위에 있고, 파일 경로는 본 파일의 $root 를 쓴다.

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
    # 공통 규칙 4: 10% 이상은 정수(2026-12-14 표현 점검, 전에는 100% 이상만 정수라 +62.0% 꼴). 화면 fmtPct 와 같다.
    $digits = if ([math]::Abs($d) -ge 9.95) { "0" } else { "0.0" }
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
    if ($s.cardAs) { continue }   # 나스닥·S&P 500 은 QQQ·SPY 카드와 겹쳐 메일 상세에서도 뺀다(2026-12-11)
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
        # VIX 40 이상으로만 단계가 오른 미국 지수는 여러 개가 같은 날 함께 오르므로 아래에서 한 줄로 묶는다(2026-12-05).
        if ($dp.firstDay -and $dp.level -ge 2 -and -not ($dp.byVix -and -not $dp.byDrawdown)) {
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
        $nPick = @($nCands | Select-Object -First 1)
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
$vixDip = @($stocks | Where-Object { $_.dip -and $_.dip.firstDay -and [int]$_.dip.level -ge 2 -and $_.dip.byVix -and -not $_.dip.byDrawdown })
if ($vixDip.Count) {
    [void]$highlights.Add([PSCustomObject]@{ text = "미국 지수 분할 $([int]$vixDip[0].dip.level)단계(VIX $(([double]$vixDip[0].dip.vixRule.vix).ToString('0.#')) 이상)"; priority = 115 })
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
$mailBriefHtml = if ($briefRows.Count -or $mailHeadHtml) { "$(Get-MailLabel '오늘의 브리핑')<div style='$mailCard'>$mailHeadHtml<table cellpadding=0 cellspacing=0 style='border-collapse:collapse;'>$($briefRows -join '')</table></div>" } else { "" }
# 간밤 미국 증시(2026-12-12 요청): 화면 '간밤 미국 증시' 칸과 같은 내용. 3대 지수 등락(평소의 몇 배), 크게 움직인 지표, AI 요약(있을 때),
# 숫자 표(업종 강약 셋씩, 많이 움직인 대형주, 시장 폭, 같이 본 시장, 그날 일정), 국내 마감 기사 제목 셋(링크), 많이 나온 말.
# 이유는 기사 제목을 그대로 옮긴 것이다. AI 요약은 숫자를 자료와 맞춰 본 것만 온다. 짧은 사실 문장(brief)은 숫자 표와 같은 내용이라 표가 없을 때만 쓴다.
$usNightMailHtml = ""
if ($usNight -and @($usNight.idx).Count) {
    $unEnc = { param($s) [System.Net.WebUtility]::HtmlEncode([string]$s) }
    $unCol = { param($v) $r1 = [math]::Round([double]$v, 1); if ($r1 -gt 0) { "#c62828" } elseif ($r1 -lt 0) { "#1f5fcc" } else { "#52514e" } }
    $unIvc = [Globalization.CultureInfo]::InvariantCulture
    $unIdx = @($usNight.idx | ForEach-Object {
        $xs = if ($null -ne $_.x -and [double]$_.x -ge 1.5) { " <span style='font-size:12px;font-weight:700;color:#0b0b0b;'>평소의 $(([double]$_.x).ToString('0.0', $unIvc))배</span>" } else { "" }
        "$(& $unEnc $_.name) <b style='color:$(& $unCol $_.d1);'>$(& $unEnc $_.t)</b>$xs" }) -join ", "
    $unRows = "<div style='font-size:14px;color:#0b0b0b;line-height:1.6;'>$unIdx</div>"
    if (@($usNight.movers).Count) {
        $unRows += "<div style='font-size:12.5px;color:#52514e;line-height:1.6;margin-top:2px;'>크게 움직인 지표: " + (@($usNight.movers | ForEach-Object { "$(& $unEnc $_.name) <span style='color:$(& $unCol $_.v);'>$(& $unEnc $_.t)</span>" }) -join ", ") + "</div>"
    }
    # 숫자 표: 왼쪽 항목 이름, 오른쪽 내용. 휴대폰 메일에서도 두 칸이 들어가도록 이름 칸을 좁게 둔다.
    $unKv = New-Object System.Collections.ArrayList
    $unSec = @($usNight.sectors)
    if ($unSec.Count) {
        $unSf = { param($s) "$(& $unEnc $s.name) <span style='color:$(& $unCol $s.d1);'>$(& $unEnc $s.t)</span>" }
        if ($unSec.Count -le 6) { [void]$unKv.Add(@("업종", ((@($unSec | ForEach-Object { & $unSf $_ })) -join ", "))) }
        else {
            [void]$unKv.Add(@("강한 업종", ((@($unSec[0..2] | ForEach-Object { & $unSf $_ })) -join ", ")))
            [void]$unKv.Add(@("약한 업종", ((@($unSec[-1..-3] | ForEach-Object { & $unSf $_ })) -join ", ")))
        }
    }
    # 대형주(2026-12-14): 미국 시가총액 상위 10개 중 많이 움직인 셋의 자기 등락률. 지수 기여도(%p)는 종목이 오른 폭으로 읽혀 뺐다(사용자 요청).
    if ($usNight.top -and @($usNight.top.rows).Count) {
        $unTop3 = @($usNight.top.rows | Sort-Object { [math]::Abs([double]$_.d1) } -Descending | Select-Object -First 3 | Sort-Object { [double]$_.d1 } -Descending)
        # 배열 안에서는 쉼표가 + 보다 먼저 묶이므로 두 번째 칸은 통째로 괄호에 넣는다.
        $unTopTxt = ((@($unTop3 | ForEach-Object { "$(& $unEnc $_.name) <span style='color:$(& $unCol $_.d1);'>$(& $unEnc $_.t)</span>" })) -join ", ") +
            ". 미국 시가총액 상위 $($usNight.top.n)개 중 $($usNight.top.nUp)개 상승"
        [void]$unKv.Add(@("대형주", $unTopTxt))
    }
    if ($usNight.breadth) {
        $unB = $usNight.breadth
        $unSpx = @($usNight.idx | Where-Object { $_.sym -eq "^GSPC" })[0]
        $unBTxt = $(if ($unSpx) { "S&amp;P 500 <span style='color:$(& $unCol $unSpx.d1);'>$(& $unEnc $unSpx.t)</span>, " } else { "" }) +
            "동일가중 <span style='color:$(& $unCol $unB.rsp);'>$(& $unEnc $unB.rspT)</span>" +
            $(if ($unB.rutT) { ", 러셀 2000 <span style='color:$(& $unCol $unB.rut);'>$(& $unEnc $unB.rutT)</span>" } else { "" }) + ". $(& $unEnc $unB.text)"
        [void]$unKv.Add(@("시장 폭", $unBTxt))
    }
    if (@($usNight.cross).Count) {
        [void]$unKv.Add(@("같이 본 시장", ((@($usNight.cross | ForEach-Object {
            $cw = if ($_.big) { "font-weight:700;" } else { "" }
            "<span style='$cw'>$(& $unEnc $_.name) $(& $unEnc $_.lv) <span style='color:$(& $unCol $_.v);'>$(& $unEnc $_.t)</span></span>" })) -join ", ")))
    }
    if (@($usNight.events).Count) { [void]$unKv.Add(@("그날 일정", (& $unEnc (@($usNight.events) -join ", ")))) }
    # 요약: AI 요약이 있으면 그것. 없으면 스크립트의 짧은 요약(brief)인데, 아래 숫자 표와 같은 내용이라 표가 없을 때만 넣는다.
    $unAi = if ($usNight.ai -and $usNight.ai.text) { $usNight.ai } else { $null }
    $unFacts = if (@($usNight.brief).Count) { @($usNight.brief) } else { @($usNight.facts | Select-Object -Skip 1) }
    if ($unAi) {
        $unRows += "<div style='font-size:13.5px;color:#0b0b0b;line-height:1.7;margin-top:8px;word-break:keep-all;'><span style='display:inline-block;font-size:12px;font-weight:700;color:#0f766e;background:#e3f1ef;border-radius:4px;padding:0 6px;margin-right:6px;'>AI 요약</span>$(& $unEnc $unAi.text)</div>"
    } elseif ($unFacts.Count -and -not $unKv.Count) {
        $unRows += "<div style='font-size:13.5px;color:#0b0b0b;line-height:1.7;margin-top:8px;word-break:keep-all;'>$(& $unEnc ($unFacts -join ' '))</div>"
    }
    if ($unKv.Count) {
        $unRows += "<table cellpadding=0 cellspacing=0 style='border-collapse:collapse;margin-top:10px;width:100%;'>" +
            (@($unKv | ForEach-Object { "<tr><td style='width:82px;padding:3px 8px 3px 0;font-size:12px;font-weight:700;color:#52514e;vertical-align:top;white-space:nowrap;'>$($_[0])</td><td style='padding:3px 0;font-size:12.5px;color:#0b0b0b;line-height:1.55;word-break:keep-all;'>$($_[1])</td></tr>" }) -join "") + "</table>"
    }
    if (@($usNight.heads).Count) {
        $unRows += "<div style='font-size:12px;font-weight:700;color:#0f766e;margin:10px 0 3px;'>기사 제목으로 본 이유</div>" +
            (@($usNight.heads | ForEach-Object { "<div style='font-size:13px;color:#0b0b0b;line-height:1.6;margin-bottom:2px;'>· <a href='$(& $unEnc $_.link)' style='color:#0b0b0b;'>$(& $unEnc $_.title)</a> <span style='font-size:12px;color:#6e6c66;'>($(& $unEnc $_.source), $(& $unEnc $_.time))</span></div>" }) -join "")
    }
    if (@($usNight.terms).Count) {
        $unRows += "<div style='font-size:12px;color:#52514e;line-height:1.6;margin-top:6px;'>마감 기사 $($usNight.nWrap)건에 많이 나온 말: " + (@($usNight.terms | ForEach-Object { "$(& $unEnc $_.t) $($_.n)건" }) -join ", ") + "</div>"
    }
    $unFoot = if ($usNight.note) { [string]$usNight.note } else { "국내 언론의 뉴욕증시 마감 기사 제목을 그대로 옮겼습니다. 이유는 기사의 설명이며 이 메일이 판단한 것이 아닙니다." }
    if ($unAi) { $unFoot += " AI 요약은 Claude($($unAi.model))가 이 칸의 숫자와 기사 제목만 보고 썼고, 숫자는 자료와 맞는지 확인했습니다." }
    $unRows += "<div style='font-size:12px;color:#898781;line-height:1.5;margin-top:6px;'>$(& $unEnc $unFoot)</div>"
    # 상태(혼조, 3대 지수 모두 상승…)는 화면처럼 구역 제목에 둔다. 지수 줄 끝에 두면 휴대폰 메일에서 혼자 한 줄로 떨어졌다.
    $unState = if ($usNight.state) { "$($usNight.state) " } else { "" }
    $usNightMailHtml = "$(Get-MailLabel "간밤 미국 증시 $($usNight.label) $($unState)마감")<div style='$mailCard'>$unRows</div>"
}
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
# QQQ·SPY 매수 지표(2026-12-05, 사용자 요청 "특히 qqq SPY의 매수신호를 줄 수 있는 지표도 검토해줘 반영해줘 이제 지수투자 위주로").
# 화면 'QQQ·SPY 매수 지표'와 같은 값. 시장 국면 바로 다음.
# 같은 날 계기판으로 바꿨다(사용자: "1,2번 적용해줘"). 표 대신 mail_charts.py 가 <!--MAIL_CHART_IDX--> 자리에 계기판 그림을
# 넣고, 그림을 못 만든 날에도 같은 내용이 글로 나가도록 종목마다 한 줄(단계, 다음 가격, VIX, 10개월선)과 '과거 이 조합' 문장을 둔다.
# 2026-12-06 판정 중심으로 바꿨다(사용자: "가시성 개선할 수 있는 것도 최대한 해줘 내가 원하는건 이미지를 보고 내가 매수할지 안할지
# 가이드를 얻는것임"). 종목마다 판정(✓ 켜짐·! 주의·– 없음)을 맨 앞에, 과거 같은 자리 성적, 다음 단계 가격, 10개월선이 바뀌는 가격 순.
$ixMailHtml = ""
$ixSubject = ""
# 메일 제목의 판정(2026-12-06, 가시성 추천 2번): 공포·탐욕 '매수 고려' 대신 QQQ·SPY 판정을 짧게. 화면 '오늘의 판정'과 같은 판정.
$ixVdSubject = ""
$ixVdSubj = @()
$ixVdShort = @{ good = "매수 신호(성적 높음)"; mid = "매수 신호(성적 비슷)"; warn = "매수 신호(성적 낮음)"; off = "신호 없음" }
$ixEnc = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }
$ixPct = {
    param($v)
    $x = [math]::Abs([double]$v) * 100
    if ($x -ge 9.95) { "$([math]::Round($x, [MidpointRounding]::AwayFromZero).ToString('0', $invC))%" } else { "$($x.ToString('0.0', $invC))%" }
}
$ixHit = { param($v) "$([math]::Round([double]$v * 100, [MidpointRounding]::AwayFromZero).ToString('0', $invC))%" }
$ixMd = { param($d) $t = [datetime]::ParseExact([string]$d, "yyyy-MM-dd", $invC); "$($t.Month)/$($t.Day)($('일월화수목금토'[[int]$t.DayOfWeek]))" }
$ixZn = @("관망", "1차 매수", "추가 매수", "적극 매수")
# 판정: 내 규칙(분할 단계)이 켜졌는지 + 그 종목이 따라가는 지수의 과거 같은 조건(단계 × 10개월선) 1년 뒤 오른 비율이 평소보다
# 3%p 넘게 높은지·낮은지. 화면 verdictOf, 메일 그림(mail_charts.py stock_idxgauge)과 같은 기준·같은 말이다. 단계 전이면 1단계가 켜질 때의 자리.
$ixVdTitle = @{ good = "매수 신호 켜짐 · 과거 성적 평소보다 높음"; mid = "매수 신호 켜짐 · 과거 성적 평소와 비슷"; warn = "매수 신호 켜짐 · 과거 성적 평소보다 낮음"; off = "추가 매수 신호 없음" }
$ixVdColor = @{ good = "#0f766e"; mid = "#0f766e"; warn = "#8f5200"; off = "#52514e" }
$ixVdMark = @{ good = "✓"; mid = "✓"; warn = "!"; off = "–" }
$ixUsd = { param($v) "`$$(([double]$v).ToString('#,0.00', $invC))" }
if ($idxSig -and @($idxSig.items).Count) {
    $ixNames = @{}; foreach ($s in @($idxSig.signals)) { $ixNames[[string]$s.k] = [string]$s.name }
    $ixPass = @{}; if ($idxSig.stats) { foreach ($p in $idxSig.stats.items.PSObject.Properties) { $ixPass[$p.Name] = [bool]$p.Value.pass } }
    $vNow = if ($idxSig.vix) { [double]$idxSig.vix.v } else { $null }
    $ixOthers = @()
    $ixRows = foreach ($it in @($idxSig.items)) {
        # 분할 단계는 종목 카드와 같은 값(stocks 의 dip)
        $stk = @($stocks | Where-Object { $_.symbol -eq $it.sym }) | Select-Object -First 1
        $dip = if ($stk) { $stk.dip } else { $null }
        $steps = if ($dip -and @($dip.steps).Count -ge 3) { @(@($dip.steps)[0..2] | ForEach-Object { [double]$_ }) } else { @(10.0, 20.0, 30.0) }
        $ddP = if ($dip -and $null -ne $dip.dd) { [double]$dip.dd } else { [double]$it.dd * 100 }
        $lv = if ($dip) { [math]::Min(3, [int]$dip.level) } else { @($steps | Where-Object { $ddP -ge $_ }).Count }
        $hi = if ($stk -and $stk.rangeHigh) { [double]$stk.rangeHigh } else { [double]$it.close / (1 - [double]$it.dd) }
        $px = if ($stk -and @($stk.series).Count) { [double]@($stk.series)[-1] } else { [double]$it.close }
        $stTxt = if ($lv) { "$($ixZn[$lv]) 구간($($lv)단계$(if ($dip -and $dip.byVix) { ', VIX 40 이상' }))" } else { "1단계 전(관망), 적립은 그대로" }
        $mEnd = if ($it.trend) { [datetime]::ParseExact([string]$it.trend.monthEnd, "yyyy-MM-dd", $invC).Month } else { 0 }
        $nextTxt = if ($lv -ge 3) { "더 아래 단계는 없습니다." } else {
            $np = $hi * (1 - $steps[$lv] / 100)
            "$($ixZn[$lv + 1])($($lv + 1)단계)는 `$$($np.ToString('#,0.00', $invC))부터(지금보다 $([math]::Max(0.0, (1 - $np / $px) * 100).ToString('0.0', $invC))% 아래)."
        }
        $vTxt = if ($null -ne $vNow) { " VIX $($vNow.ToString('0.0', $invC))$(if ($vNow -ge 40) { '(40 이상)' } else { "(40까지 $((40 - $vNow).ToString('0.0', $invC)))" })." } else { "" }
        $tr = $it.trend
        $tTxt = if ($tr) {
            $w = if ($tr.hold) { "<font color=#c62828><b>위</b></font>" } else { "<font color=#1f5fcc><b>아래</b></font>" }
            " 10개월선 $w(${mEnd}월 말 $(if ([double]$tr.gap -lt 0) { '−' } else { '+' })$(& $ixPct $tr.gap)$(if ($tr.changed) { ', 이번에 바뀜' }))."
        } else { "" }
        # 10개월선이 바뀌는 가격: 이번 달 말 종가가 flipPx(지난 9개 월말 평균)보다 높으면 위
        if ($tr -and $tr.flipPx -and $tr.flipMonth) {
            $fp = [double]$tr.flipPx; $cl = [double]$it.close
            $fm = "$([int]([string]$tr.flipMonth).Substring(5, 2))월 말"
            $tTxt += if ($tr.hold) {
                if ($cl -ge $fp) { " $fm 종가가 $(& $ixUsd $fp) 아래면 아래로 바뀝니다(지금보다 $((($fp / $cl - 1) * -100).ToString('0.0', $invC))% 아래)." } else { " $fm 종가가 지금 가격이면 아래로 바뀝니다($(& $ixUsd $fp) 넘어야 유지)." }
            } else {
                if ($cl -lt $fp) { " $fm 종가가 $(& $ixUsd $fp) 넘으면 위로 바뀝니다(지금보다 $((($fp / $cl - 1) * 100).ToString('0.0', $invC))% 위)." } else { " $fm 종가가 지금 가격이면 위로 바뀝니다." }
            }
        }
        # 판정
        $cbAll = if ($idxSig.stats) { $idxSig.stats.combo } else { $null }
        $cbP = if ($cbAll) { $cbAll.PSObject.Properties[[string]$it.index] } else { $null }
        $cbI = if ($cbP) { $cbP.Value } else { $null }
        $vKey = "$(if ($lv -ge 3) { '3' } else { '1-2' })|$(if ($tr -and $tr.hold) { '위' } else { '아래' })"
        $vCell = if ($cbI -and $tr) { $cbI.cells.$vKey } else { $null }
        $vBase = if ($cbI) { $cbI.base } else { $null }
        $vs = if (-not $lv) { "off" } elseif ($vCell -and [double]$vCell.hit -gt [double]$vBase.hit + 0.03) { "good" } elseif ($vCell -and [double]$vCell.hit -lt [double]$vBase.hit - 0.03) { "warn" } else { "mid" }
        $ixVdSubj += "$($it.name) $($ixVdShort[$vs])"
        # 가까워진 가격(2026-12-06, 고도화 추천 5번): 다음 단계까지 2% 안, 또는 월말까지 7일 안이고 10개월선이 바뀌는 가격과 2% 안.
        # 화면 nearOf, 메일 그림 stock_idxgauge 와 같은 기준. 제목에 붙이고 글 맨 앞에 한 줄 둔다.
        $nearTxt = ""
        if ($lv -lt 3) {
            $npN = $hi * (1 - $steps[$lv] / 100); $gN = 1 - $npN / $px
            if ($gN -ge 0 -and $gN -le 0.02) {
                $ixSubject += " · $($it.name) $($lv + 1)단계까지 $(($gN * 100).ToString('0.0', $invC))%"
                $nearTxt += "<font color=#8f5200><b>가까움:</b> $($lv + 1)단계 가격 $(& $ixUsd $npN)까지 $(($gN * 100).ToString('0.0', $invC))% 남았습니다.</font> "
            }
        }
        if ($tr -and $tr.flipPx -and $it.date) {
            $dN = [datetime]::ParseExact([string]$it.date, "yyyy-MM-dd", $invC)
            $leftN = [datetime]::DaysInMonth($dN.Year, $dN.Month) - $dN.Day
            $gF = [double]$it.close / [double]$tr.flipPx - 1
            if ($leftN -le 7 -and [math]::Abs($gF) -le 0.02) {
                $ixSubject += " · $($it.name) 10개월선 경계"
                $nearTxt += "<font color=#8f5200><b>가까움:</b> $($dN.Month)월 말까지 ${leftN}일, 10개월선이 바뀌는 가격($(& $ixUsd $tr.flipPx))과 $(([math]::Abs($gF) * 100).ToString('0.0', $invC))% 차이입니다.</font> "
            }
        }
        $pastTxt = if ($vCell -and $vBase) {
            " $(if ($lv) { '과거 같은 조건' } else { '1단계가 켜지면' })($(if ($lv -ge 3) { '3단계' } else { '1·2단계' }), 10개월선 $(if ($tr.hold) { '위' } else { '아래' })) 1년 뒤 오른 비율 <b>$(& $ixHit $vCell.hit)</b>($(& $ixEnc $it.index) $($vCell.n)번, 평소 $(& $ixHit $vBase.hit))."
        } else { "" }
        $sg = @{}; foreach ($s in @($it.sig)) { $sg[[string]$s.k] = $s }
        $on = @($it.sig | Where-Object { $_.on -and -not $ixPass[[string]$_.k] } | ForEach-Object { $ixNames[[string]$_.k] })
        if ($on.Count) { $ixOthers += "$($it.name) $($on -join ', ')" }
        if ($sg["vix40"] -and $sg["vix40"].new -and -not $ixSubject.Contains("VIX 40")) { $ixSubject += " · VIX 40 넘음" }
        if ($tr -and $tr.changed -and [int]$tr.daysAfter -eq 1) { $ixSubject += " · $($it.name) 10개월선 $(if ($tr.hold) { '위로' } else { '아래로' })" }
        "<div style='margin:0 0 9px;'><div style='font-size:14px;line-height:1.5;'><b>$(& $ixEnc $it.name)</b> <font color=$($ixVdColor[$vs])><b>$($ixVdMark[$vs]) $($ixVdTitle[$vs])</b></font></div>" +
        "<div style='font-size:12.5px;color:#0b0b0b;line-height:1.6;'>$nearTxt내 규칙: $stTxt, 고점 대비 −$($ddP.ToString('0.0', $invC))%.$pastTxt $nextTxt$tTxt$vTxt</div></div>"
    }
    if ($ixVdSubj.Count) { $ixVdSubject = " · " + ($ixVdSubj -join ", ") }
    $b40 = if ($idxSig.stats) { $idxSig.stats.items.vix40.by.SPY } else { $null }
    $ixRec = if ($b40) { " VIX 40 이상만 검증을 통과했습니다(S&amp;P 500 기준 $($b40.from)년 이후 $($b40.n)번, 서로 다른 시기 $($b40.episodes)번, 1년 뒤 오른 비율 $(& $ixHit $b40.hit1y), 평소 $(& $ixHit $b40.baseHit1y))." } else { "" }
    # 2026-12-05 부터 분할 매수 단계에도 같은 기준을 쓴다(buy-rules.json 의 dip.vixRule).
    $vrS = @($stocks | Where-Object { $_.dip -and $_.dip.vixRule })
    if ($vrS.Count) { $ixRec += " 분할 매수 단계에서도 미국 지수는 VIX $(([double]$vrS[0].dip.vixRule.vix).ToString('0.#')) 이상이면 $([int]$vrS[0].dip.vixRule.level)단계입니다." }
    $tS = if ($idxSig.stats) { $idxSig.stats.timing.SPY.m10 } else { $null }
    $tRec = if ($tS) { " 10개월선은 월말 종가가 10개월 평균 아래면 다음 달 현금으로 두는 보유 기준입니다. SPY에 썼다면 $($tS.from)년 이후 최대 낙폭이 −$(& $ixPct $tS.mddBH)에서 −$(& $ixPct $tS.mdd)로 줄었고, 연 수익률은 $(([double]$tS.cagrBH * 100).ToString('0.0', $invC))%에서 $(([double]$tS.cagr * 100).ToString('0.0', $invC))%로 조금 낮았습니다." } else { "" }
    $ixMailHtml = @"
$(Get-MailLabel 'QQQ·SPY 매수 지표')
<div style="$mailCard border-left:4px solid #0f766e;">
  <!--MAIL_CHART_IDX-->
  $($ixRows -join "")
  <div style="font-size:12.5px;color:#52514e;margin-top:6px;line-height:1.6;">$(if ($ixOthers.Count) { "그 밖에 켜진 지표: $(& $ixEnc ($ixOthers -join '. ')). 검증에서 평소와 큰 차이가 없던 지표입니다." } else { "그 밖에 켜진 지표는 없습니다." })</div>
  <div style="font-size:12px;color:#898781;margin-top:6px;line-height:1.5;">판정은 내 분할 매수 규칙이 켜졌는지와, 과거 같은 조건의 1년 뒤 오른 비율이 평소보다 3%p 넘게 높은지·낮은지로 정합니다(미리 정한 조건으로 시험한 것이 아니라 나눠 본 결과라 앞으로는 차이가 더 작을 수 있습니다). 1단계는 1차 매수, 2단계는 추가 매수, 3단계는 적극 매수 구간입니다. 후보 13개를 S&amp;P 500(1950년~)과 나스닥100(1985년~)으로 검증했습니다.$ixRec$tRec 과거 흐름이며 매매를 권하는 것이 아닙니다.</div>
  $(if ($idxSigNote) { "<div style='font-size:12px;color:#a15c00;margin-top:6px;line-height:1.5;'>$(& $ixEnc $idxSigNote)</div>" })
</div>
"@
} elseif ($idxSigNote) {
    $ixMailHtml = "$(Get-MailLabel 'QQQ·SPY 매수 지표')<div style='$mailCard'><div style='font-size:12.5px;color:#a15c00;'>$(& $ixEnc $idxSigNote)</div></div>"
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
    $grp = @($stocks | Where-Object { $_.dip -and [int]$_.dip.level -eq $lvl -and -not $_.cardAs } | Sort-Object { [double]$_.dip.dd } -Descending)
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
    if ($stk.cardAs) { continue }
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
# 미국 지수의 VIX 기준(buy-rules.json 의 dip.vixRule, 2026-12-05). 기준을 쓰는 종목이 있을 때만 설명에 적는다.
$vixRuleStk = @($stocks | Where-Object { $_.dip -and $_.dip.vixRule })
$vixRuleTxt = if ($vixRuleStk.Count) {
    " 미국 지수($(($vixRuleStk | ForEach-Object { $_.name }) -join ', '))는 VIX가 $(([double]$vixRuleStk[0].dip.vixRule.vix).ToString('0.#')) 이상이면 하락 폭과 관계없이 $([int]$vixRuleStk[0].dip.vixRule.level)단계입니다."
} else { "" }
$ladderBody = if ($ladderLines.Count) {
    "<table width=100% cellpadding=4 cellspacing=0 style='margin-top:4px;font-size:12.5px;color:#0b0b0b;line-height:1.5;'>$($ladderLines -join '')</table>"
} else { "<div style='font-size:12.5px;color:#52514e;margin-top:4px;'>오늘은 매수 단계에 든 종목이 없습니다.</div>" }
$ladderHtml = @"
$(Get-MailLabel '오늘의 매수 단계')
<div style="$($mailCard)border-left:4px solid #0f766e;">
  $ladderBody
  <div style="font-size:12px;color:#898781;margin-top:6px;line-height:1.5;">괄호 안 %는 52주 고점 대비 하락률입니다. $($ruleParts -join ', ')입니다. 1단계는 1차 매수, 2단계는 추가 매수, 3단계는 적극 매수 구간입니다. 지수는 이평선 대신 고점 대비 하락을 보고, 코인은 20%, 40%, 60% 기준입니다.$vixRuleTxt 이평선 도달은 52주 고점보다 $($buyRules.maMinDrawdownPct)% 넘게 내려온 상태일 때만 매수 기준입니다. 과거 10년 검증에서 뚜렷하게 나았던 것은 지수와 대형주의 3단계와 이평선 매수 기준이었습니다. 본인 매매 기준을 그대로 적용한 표시이며 매매를 권하는 것이 아닙니다.</div>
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
    $members = @($stocks | Where-Object { (Get-GroupName $_) -eq $g -and -not $_.cardAs })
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

# 과거 기반 예상(2026-12-05, 사용자 결정 B). 화면 '과거 기반 예상'과 같은 값과 같은 문장이다. 메일은 1개월만 싣는다.
# 검증 성적(오를 확률은 평소 비율보다 잘 맞지 않았음)을 같은 상자에 둔다. 만들지 못한 날은 그렇다고 적는다.
$fcMailHtml = ""
$fcEnc = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }
$fcPct = { param($v) if ($null -eq $v) { "–" } else { "$([math]::Round([double]$v * 100, [MidpointRounding]::AwayFromZero).ToString('0', $invC))%" } }
$fcOne = {
    param($v)
    $v = [double]$v; $x = [math]::Abs($v) * 100
    $sgn = if ($v -lt 0) { "−" } else { "" }
    if ($x -ge 9.95) { "$sgn$([math]::Round($x, [MidpointRounding]::AwayFromZero).ToString('0', $invC))%" } else { "$sgn$($x.ToString('0.0', $invC))%" }
}
$fcPair = {
    param($a, $b)
    $a = [double]$a; $b = [double]$b
    $big = [math]::Max([math]::Abs($a), [math]::Abs($b)) -ge 0.0995
    $one = foreach ($v in @($a, $b)) {
        $sgn = if ($v -gt 0) { "+" } elseif ($v -lt 0) { "−" } else { "" }
        $x = [math]::Abs($v) * 100
        if ($big) { "$sgn$([math]::Round($x, [MidpointRounding]::AwayFromZero).ToString('0', $invC))%" } else { "$sgn$($x.ToString('0.0', $invC))%" }
    }
    "$($one[0]) ~ $($one[1])"
}
if ($forecast -and @($forecast.items).Count) {
    $fcRows = foreach ($it in @($forecast.items)) {
        $a = $it.h.'21'
        $df = if ($a.diff) { "<font color=#8f5200><b>다름</b></font>" } else { "비슷함" }
        "<tr><td>$(& $fcEnc $it.name)</td><td align=right><b>$(& $fcPct $a.p)</b> <font color=#898781>평소 $(& $fcPct $a.p0)</font></td><td align=right>$(& $fcPair $a.lo $a.hi)</td><td align=right>$(& $fcOne $a.dd)</td><td align=right>$df</td></tr>"
    }
    $fcSt = $forecast.stats.items
    $fcCov = @(foreach ($k in @("지수", "개별 종목")) { $s = $fcSt."$k|21"; if ($s) { "$k $(& $fcPct $s.cov80)" } }) -join ", "
    $fcChk = "검증에서 오를 확률은 모든 분야에서 평소 오른 비율보다 잘 맞지 않았습니다. 높게 본 때와 낮게 본 때 실제로 오른 비율도 비슷했습니다."
    if ($fcCov) { $fcChk += " 1개월 범위는 열에 여덟 맞아야 하는데, 실제로 든 비율은 ${fcCov}입니다." }
    $fcT1 = $forecast.track.'전체|21'
    $fcTrk = if ($fcT1 -and [int]$fcT1.n -gt 0 -and $null -ne $fcT1.skill) {
        $sk = [double]$fcT1.skill; $ax = [math]::Abs($sk) * 100
        $errTxt = if ($ax -lt 0.05) { "평소 비율과 같았고" } else { "평소 비율보다 $($ax.ToString('0.0', $invC))% $(if ($sk -lt 0) { '컸고' } else { '작았고' })" }
        " 지금까지 채점한 1개월 예상은 $([int]$fcT1.n)번입니다. 오를 확률의 오차는 ${errTxt}, 범위 안에 든 비율은 $(& $fcPct $fcT1.cov80)입니다."
    } else { " 실제 기록은 날마다 남기고, 1개월이 지나면 채점합니다." }
    $fcMailHtml = @"
$(Get-MailLabel '과거 기반 예상 (1개월)')
<div style="$mailCard border-left:4px solid #8f5200;">
  <table width="100%" cellpadding=3 cellspacing=0 style="font-size:12.5px;color:#0b0b0b;">
    <tr style="font-size:12px;color:#898781;"><td>종목</td><td align=right>오를 확률</td><td align=right>범위</td><td align=right>최대 하락</td><td align=right>이번은 다르다</td></tr>
    $($fcRows -join "")
  </table>
  <div style="font-size:12px;color:#898781;margin-top:8px;line-height:1.5;">지금과 비슷했던 과거에 1개월 뒤 어떻게 움직였는지로 낸 값입니다. 범위는 열에 여덟 들어간 폭, 최대 하락은 열에 아홉은 이보다 덜 빠졌다는 폭입니다. $fcChk$fcTrk 과거 흐름이며 매매를 권하는 것이 아닙니다.</div>
  $(if ($forecastNote) { "<div style='font-size:12px;color:#a15c00;margin-top:6px;line-height:1.5;'>$(& $fcEnc $forecastNote)</div>" })
</div>
"@
} elseif ($forecastNote) {
    $fcMailHtml = "$(Get-MailLabel '과거 기반 예상 (1개월)')<div style='$mailCard'><div style='font-size:12.5px;color:#a15c00;'>$(& $fcEnc $forecastNote)</div></div>"
}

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

# 환율은 세 대시보드 모두 '원/달러'로 쓴다(국내 기사 표기, 2026-12-14 표현 점검. 전에는 USD/KRW 1,320.18).
$fxLine = if ($usdKrw) { " · 원/달러 $($usdKrw.ToString('N1', $invC))원" } else { "" }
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
    # 2026-12-06 부터 행동 문구(매수 고려 등)와 행동 색을 뺐다(사용자: "추천순서대로 적용해줘" — 가시성 추천 2번). 검증한 매수 지표에
    # 없는 값이 '매수 고려'라고 해 QQQ·SPY 판정과 엇갈렸다. 회색 띠의 참고 값으로만 두고 매수 판단은 'QQQ·SPY 매수 지표' 판정으로 한다.
    if ($fearGreed.ratingKo) {
        $pal = @{ fg = "#52514e"; edge = "#a3a199" }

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
  </div>
  $trendRow
  <div style="font-size:12px;color:#898781;margin-top:7px;line-height:1.5;">
    미국 증시 전체의 투자 심리를 보여 주는 참고 값입니다. 검증한 매수 지표 13개에 들어 있지 않아 매수 판단에는 쓰지 않고,
    매수 판단은 위 'QQQ·SPY 매수 지표'의 판정으로 합니다. 극단적 공포는 바닥 직전에도 나오지만 하락이 더 이어지는 구간에도 나옵니다.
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
  $usNightMailHtml
  $regMailHtml
  $ixMailHtml
  <div style="margin-top:22px;"><!--MAIL_CHARTS--></div>
  $mailHlHtml
  $topicMailHtml
  <!--FALLBACK_START-->$ladderHtml
  $fgBlockHtml<!--FALLBACK_END-->
  $perfHtml
  $indMailHtml
  $fcMailHtml
  $scheduleMailHtml
  $(Get-MailLabel '종목별 상세')
  $detailHtml
  <div style="margin-top:22px;font-size:12px;color:#898781;line-height:1.6;">
    출처: 시세 Yahoo Finance, 뉴스 Google 뉴스(국내 기사가 없는 종목만 영문 원문 제목, 간밤 미국 증시는 국내 언론 마감 기사 제목), 메모리 가격 DRAMeXchange(TrendForce), 증시 자금 금융투자협회, 외국인 매매 네이버 증권, 코인 공포·탐욕지수 Alternative.me. 개인 투자 판단의 참고용 요약입니다.<br>
    실적, 목표주가, 이동평균선, 전체 차트는 <a href="$dashboardUrl" style="color:#0f766e;">대시보드</a>에서 볼 수 있습니다.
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
# 2026-12-06 부터 행동 문구('매수 고려' 등)는 붙이지 않는다. 제목의 판단은 QQQ·SPY 판정($ixVdSubject)이 맡는다.
$fgSubject = if ($fearGreed) {
    if ($fearGreed.ratingKo) { " · $($fearGreed.ratingKo) $($fearGreed.score)" } else { "" }
} else { " · 공포지수 수집실패" }
# 특이사항이 공포·탐욕지수보다 앞에 온다. 지수는 매일 있는 상시 정보지만 특이사항은 있는 날만
# 붙는 예외 정보라 먼저 읽혀야 하고, 무엇보다 받은편지함 목록(특히 모바일은 40자 안팎에서 잘림)
# 에서 뒤에 두면 정작 알려야 할 내용이 통째로 잘려 나간다. 없는 날은 예전과 똑같은 제목이 된다.
$topHighlights = @($highlights | Sort-Object priority -Descending | Select-Object -First 3 -ExpandProperty text)
$highlightSubject = if ($topHighlights.Count -gt 0) { " · ⚠ " + ($topHighlights -join ", ") } else { "" }
# 시장 국면(2026-11-29): 나스닥과 코스피의 국면을 특이사항 뒤, 공포·탐욕지수 앞에 둔다.
$regSubject = if (@($regimes).Count) { " · " + ((@($regimes | Where-Object { $_.sym -eq "^IXIC" -or $_.sym -eq "^KS11" } | ForEach-Object { "$($_.name) $($_.word)" })) -join ", ") } else { "" }
# 2026-12-06 부터 QQQ·SPY 판정($ixVdSubject)과 가까워진 가격($ixSubject)을 날짜 바로 뒤, 특이사항보다 앞에 둔다(사용자는 지수 위주로 투자,
# 가시성 추천 1·2·5번). 받은편지함 목록에서 잘려도 판정은 보이게 한다.
[System.IO.File]::WriteAllText((Join-Path $root "email-subject.txt"), "JH 투자 DASHBOARD - $emailDateStr$ixVdSubject$ixSubject$highlightSubject$regSubject$fgSubject", $utf8NoBom)
$emailKb = [math]::Round($utf8NoBom.GetByteCount($emailHtml) / 1KB, 1)
Write-Host "Email summary written: email-summary.html ($emailKb KB)"
# work-dashboard 와 같은 경고. Gmail 은 본문이 102KB 를 넘으면 뒷부분을 '[메시지 잘림]'으로 접는다(이 메일에서는
# 맨 아래 종목별 상세가 사라진다). 2026-10-29 개편으로 34KB 에서 46KB 가 됐다. 배포는 막지 않는다.
if ($emailKb -gt 90) {
    Write-Warning "메일 본문 $emailKb KB - Gmail 잘림 기준(102KB)에 가깝습니다. 종목별 기사 수나 섹션을 줄이세요."
    if ($env:CI) { Write-Host "::warning::메일 본문 $emailKb KB - Gmail 잘림 기준 102KB 의 $([math]::Round($emailKb / 102 * 100))%" }
}

