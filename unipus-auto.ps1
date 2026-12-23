<#
  unipus-auto.ps1 — U校园学时自动补足程序（单文件，无第三方依赖）
  ==========================================================================
  原理：用 Chrome DevTools Protocol 接管一个已登录的 Chrome 标签页，
        在页面内直接调 U校园接口算缺口，再按 1× 速度把每个 required
        叶子（最小学习单元）播到目标秒数，达标后换下一个叶子。
        全程不改课程内容、不提交答案、不设置倍速。

  前置条件
    1. Windows + PowerShell 5.1 以上
    2. Chrome 以固定配置目录和调试端口在跑：
       chrome.exe --user-data-dir=C:\u5auto --remote-debugging-port=9222 ^
         --autoplay-policy=no-user-gesture-required ^
         --disable-background-timer-throttling ^
         --disable-backgrounding-occluded-windows ^
         --disable-renderer-backgrounding ^
         --disable-background-media-suspend ^
         --disable-features=CalculateNativeWinOcclusion,IntensiveWakeUpThrottling
    3. 该 Chrome 已登录 U校园（没登录就先跑 .\unipus-auto.ps1 login）

  用法
    .\unipus-auto.ps1 doctor   环境自检：端口 / Chrome / 标签 / 计划任务
    .\unipus-auto.ps1 login    SSO 重登（复用 runner8.ps1 里的登录段，不存明文密码）
    .\unipus-auto.ps1 check    三门课缺口报表，写 credit.csv
    .\unipus-auto.ps1 run      自动补时长，直到全部达标或超时
    .\unipus-auto.ps1 keep     保活一次（给计划任务每 5 分钟调一次）

  常用参数
    -Course vls1    只处理一门：rw1 / vls1 / vls2
    -Target 1220    达标阈值（秒），默认 1220
    -Port 9222      DevTools 端口
    -MaxMinutes 180 run 的最长运行时间（0 = 不限）
    -NoLaunch       端口没起来时不自动拉 Chrome，直接报错

  计划任务示例（每 5 分钟保活，每 20 分钟记账）
    schtasks /Create /TN UnipusKeep /SC MINUTE /MO 5  /TR "powershell -NoProfile -ExecutionPolicy Bypass -File C:\...\unipus-auto.ps1 keep"
    schtasks /Create /TN UnipusCheck /SC MINUTE /MO 20 /TR "powershell -NoProfile -ExecutionPolicy Bypass -File C:\...\unipus-auto.ps1 check"
  ==========================================================================
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('doctor', 'login', 'check', 'run', 'keep')]
    [string]$Action = 'check',
    [string]$Course = '',
    [int]$Target = 1220,
    [int]$Port = 9222,
    [int]$MaxMinutes = 180,
    [string]$ApiBase = 'https://uai.unipus.cn',
    [string]$PageBase = 'https://ucontent.unipus.cn',
    [switch]$NoLaunch
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$script:Work = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$script:Port = $Port
$script:Target = $Target
$script:AppUserId = '1838820042321003372'
$script:SsoId = '8e16a0852b1e481f936624af08e09c8f'
$script:Cid = '1838820153990152195'
$script:ApiBase = $ApiBase.TrimEnd('/')
$script:PageBase = $PageBase.TrimEnd('/')
$script:CdpSeq = 0
$script:Ws = $null

$script:Courses = @(
    [pscustomobject]@{ Key = 'rw1';  Name = '读写1';   Id = '20001238642'; Pkg = '750a6eb900020a7+nhce_v4_rw_1+20230116' }
    [pscustomobject]@{ Key = 'vls1'; Name = '视听说1'; Id = '20001238444'; Pkg = '75111cc79002ed8+nhce_4_vls_1+20240205' }
    [pscustomobject]@{ Key = 'vls2'; Name = '视听说2'; Id = '20001238543'; Pkg = '753c6d68e002d03+nhce_4_vls_2+20240205' }
)

# ---------- 日志 ----------
function Write-Log {
    param([string]$Msg)
    $line = "{0} {1}" -f (Get-Date -Format 'MM-dd HH:mm:ss'), $Msg
    try { Add-Content -LiteralPath (Join-Path $script:Work 'auto.log') -Value $line -Encoding utf8 } catch { }
    Write-Host $line
}

# ---------- 页面内 JS ----------
$script:GapJs = @'
(async () => {
  const CID='__CID__', UID='__UID__', SSO='__SSO__', T=__TARGET__;
  const base='__APIBASE__/api/tla/learningDetail/studyRecord/';
  const q='?id='+encodeURIComponent(CID)+'&appUserId='+encodeURIComponent(UID);
  const tj=await (await fetch(base+'totalAndUnitSituation/'+q,{credentials:'include'})).json();
  const v=tj.value||{}; const td=v.totalDetail||{}; const units=v.unitList||[];
  const leaves=[]; let sum=0;
  const walk=(n)=>{
    const ch=n.children||[];
    if(ch.length){ ch.forEach(walk); return; }
    if(!n.required) return;
    const d=+(n.duration||0); sum+=d;
    leaves.push({id:n.nodeId||n.id||'', caption:n.caption||n.name||'', d:d,
                 path:n.path||'', gap:Math.max(0,T-d)});
  };
  for(const u of units){
    const un=u.nodeId||u.id||'';
    try{
      const r=await (await fetch(base+'unitTaskSituation?nodeId='+encodeURIComponent(un)
        +'&id='+encodeURIComponent(CID)+'&appUserId='+encodeURIComponent(UID)
        +'&ssoId='+encodeURIComponent(SSO),{credentials:'include'})).json();
      const list=(r.value&&r.value.list)||[];
      list.forEach(walk);
    }catch(e){}
  }
  leaves.sort((a,b)=>a.gap-b.gap);
  const gapSec=leaves.reduce((s,l)=>s+l.gap,0);
  return JSON.stringify({course:CID, total:td.duration||0, score:td.score||0,
    progress:td.finishProgress||0, leafSum:sum, gapSec:gapSec,
    gapMin:Math.round(gapSec/60), done:leaves.filter(l=>l.gap===0).length,
    n:leaves.length, leaves:leaves});
})()
'@

$script:PlayJs = @'
(() => {
  const a=document.querySelector('audio');
  const st={hasAudio:!!a, click:null, paused:null};
  if(a){ a.playbackRate=1; if(a.paused){ a.play().catch(()=>{}); }
         st.ct=a.currentTime; st.dur=a.duration; st.paused=a.paused; st.rs=a.readyState; }
  const b=document.querySelector('div.btn-play')||document.querySelector('.btn-play');
  if(b){ const r=b.getBoundingClientRect();
         if(r.width>0){ st.click={x:Math.round(r.x+r.width/2), y:Math.round(r.y+r.height/2)}; } }
  return JSON.stringify(st);
})()
'@

$script:StateJs = @'
(() => {
  const a=document.querySelector('audio');
  const o={hidden:document.hidden, href:location.href};
  if(a){ if(a.playbackRate!==1){ a.playbackRate=1; }
         o.a={ct:a.currentTime,d:a.duration,p:a.paused,rs:a.readyState,r:a.playbackRate}; }
  return JSON.stringify(o);
})()
'@

# ---------- CDP ----------
function Test-DevPort {
    param([int]$P = $script:Port)
    try { $null = Invoke-RestMethod -Uri "http://127.0.0.1:$P/json/version" -TimeoutSec 3; return $true } catch { return $false }
}

function Get-DevTargets {
    param([int]$P = $script:Port)
    $list = Invoke-RestMethod -Uri "http://127.0.0.1:$P/json/list" -TimeoutSec 5
    return @($list | Where-Object { $_.type -eq 'page' })
}

function New-DevSession {
    param([string]$WsUrl)
    $ws = [System.Net.WebSockets.ClientWebSocket]::new()
    $ws.Options.KeepAliveInterval = [TimeSpan]::FromSeconds(20)
    $t = $ws.ConnectAsync([Uri]$WsUrl, [Threading.CancellationToken]::None)
    if (-not $t.Wait(15000)) { throw "连接 DevTools 超时: $WsUrl" }
    if ($ws.State -ne [System.Net.WebSockets.WebSocketState]::Open) { throw "WebSocket 状态 $($ws.State)" }
    return $ws
}

function Receive-DevMessage {
    param($Ws, [int]$TimeoutMs = 20000)
    $buf = New-Object byte[] 65536
    $seg = [ArraySegment[byte]]::new($buf)
    $sb = [Text.StringBuilder]::new()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $t = $Ws.ReceiveAsync($seg, [Threading.CancellationToken]::None)
        $left = $TimeoutMs - [int]$sw.ElapsedMilliseconds
        if ($left -lt 1) { $left = 1 }
        if (-not $t.Wait($left)) { throw '接收超时' }
        $r = $t.Result
        if ($r.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) { throw '对端已关闭' }
        [void]$sb.Append([Text.Encoding]::UTF8.GetString($buf, 0, $r.Count))
        if ($r.EndOfMessage) { return $sb.ToString() }
    }
}

function Invoke-Dev {
    param($Ws, [string]$Method, $Params, [int]$TimeoutMs = 20000)
    $script:CdpSeq++
    $id = $script:CdpSeq
    $body = [ordered]@{ id = $id; method = $Method }
    if ($null -ne $Params) { $body['params'] = $Params }
    $json = $body | ConvertTo-Json -Depth 16 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $send = $Ws.SendAsync([ArraySegment[byte]]::new($bytes), [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [Threading.CancellationToken]::None)
    if (-not $send.Wait(10000)) { throw '发送超时' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $left = $TimeoutMs - [int]$sw.ElapsedMilliseconds
        if ($left -lt 1) { throw "CDP $Method 超时" }
        $msg = Receive-DevMessage -Ws $Ws -TimeoutMs $left
        $obj = $msg | ConvertFrom-Json
        if ($obj.PSObject.Properties['id'] -and $obj.id -eq $id) {
            if ($obj.PSObject.Properties['error'] -and $obj.error) { throw "CDP ${Method}: $($obj.error.message)" }
            return $obj.result
        }
    }
}

function Invoke-Js {
    param($Ws, [string]$Expr, [int]$TimeoutMs = 30000, [switch]$Await)
    $p = [ordered]@{ expression = $Expr; returnByValue = $true; awaitPromise = [bool]$Await }
    $r = Invoke-Dev -Ws $Ws -Method 'Runtime.evaluate' -Params $p -TimeoutMs $TimeoutMs
    if ($r.PSObject.Properties['exceptionDetails'] -and $r.exceptionDetails) {
        $d = $r.exceptionDetails
        $ex = if ($d.PSObject.Properties['exception'] -and $d.exception) { $d.exception.description } else { $d.text }
        throw "页面脚本报错: $ex"
    }
    if ($r.result.PSObject.Properties['value']) { return $r.result.value }
    return $null
}

function Invoke-Navigate {
    param($Ws, [string]$Url, [int]$WaitSec = 45)
    Invoke-Dev -Ws $Ws -Method 'Page.navigate' -Params @{ url = $Url } -TimeoutMs 20000 | Out-Null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $WaitSec) {
        Start-Sleep -Milliseconds 900
        try {
            if ((Invoke-Js -Ws $Ws -Expr 'document.readyState' -TimeoutMs 8000) -eq 'complete') {
                Start-Sleep -Milliseconds 1500
                return
            }
        } catch { }
    }
}

# ---------- 会话 / Chrome ----------
function Start-Chrome {
    $exe = @(
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe"
        "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe"
        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $exe) { throw '找不到 chrome.exe' }
    $flags = @(
        '--user-data-dir=C:\u5auto'
        "--remote-debugging-port=$($script:Port)"
        '--autoplay-policy=no-user-gesture-required'
        '--disable-background-timer-throttling'
        '--disable-backgrounding-occluded-windows'
        '--disable-renderer-backgrounding'
        '--disable-background-media-suspend'
        '--disable-features=CalculateNativeWinOcclusion,IntensiveWakeUpThrottling'
        '--no-first-run'
        '--no-default-browser-check'
        'about:blank'
    )
    Write-Log "拉起 Chrome: $exe"
    Start-Process -FilePath $exe -ArgumentList $flags | Out-Null
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 800
        if (Test-DevPort) { return }
    }
    throw "调试端口 $($script:Port) 未就绪"
}

function Ensure-Chrome {
    if (Test-DevPort) { return }
    if ($NoLaunch) { throw "端口 $($script:Port) 未监听（指定了 -NoLaunch）" }
    Start-Chrome
}

function Get-Session {
    if ($script:Ws) {
        try { $null = Invoke-Js -Ws $script:Ws -Expr '1+1' -TimeoutMs 6000; return $script:Ws }
        catch { try { $script:Ws.Dispose() } catch { }; $script:Ws = $null }
    }
    $t = Get-DevTargets | Where-Object { $_.url -match 'courseResourceId=' } | Select-Object -First 1
    if (-not $t) { $t = Get-DevTargets | Where-Object { $_.url -notmatch '^(devtools://|chrome-extension://)' } | Select-Object -First 1 }
    if (-not $t) { throw '没有可用的页面标签' }
    $script:Ws = New-DevSession -WsUrl $t.webSocketDebuggerUrl
    Invoke-Dev -Ws $script:Ws -Method 'Page.enable' -Params $null | Out-Null
    Invoke-Dev -Ws $script:Ws -Method 'Runtime.enable' -Params $null | Out-Null
    return $script:Ws
}

# ---------- 业务 ----------
function Get-CourseUrl {
    param([string]$CourseId, [string]$Pkg, [string]$Path)
    $ms = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    $u = "$($script:PageBase)/_explorationpc_default/pc.html?cid=$($script:Cid)&theme=3264FA&aitutorialId=36883&cloudCurriculaId=361320&schoolId=9345&source=cloud&courseResourceId=$CourseId&_r=$ms"
    if ($Path) { $u = $u + "#/course-v2:$Pkg/courseware/$Path" }
    return $u
}

function Get-Gap {
    param($Ws, [string]$CourseId)
    $js = $script:GapJs.Replace('__APIBASE__', $script:ApiBase).Replace('__CID__', $CourseId).Replace('__UID__', $script:AppUserId).Replace('__SSO__', $script:SsoId).Replace('__TARGET__', [string]$script:Target)
    $raw = Invoke-Js -Ws $Ws -Expr $js -TimeoutMs 90000 -Await
    if (-not $raw) { throw '接口返回空' }
    return ($raw | ConvertFrom-Json)
}

function Read-State {
    param($Ws)
    try { $raw = Invoke-Js -Ws $Ws -Expr $script:StateJs -TimeoutMs 12000 } catch { return $null }
    if (-not $raw) { return $null }
    try { return ($raw | ConvertFrom-Json) } catch { return $null }
}

function Start-Play {
    param($Ws, [switch]$ForceClick)
    $raw = Invoke-Js -Ws $Ws -Expr $script:PlayJs -TimeoutMs 15000
    if (-not $raw) { return }
    try { $st = $raw | ConvertFrom-Json } catch { return }
    if ($st.click -and ($ForceClick -or -not $st.hasAudio)) {
        $p = [ordered]@{ type = 'mousePressed'; x = $st.click.x; y = $st.click.y; button = 'left'; clickCount = 1 }
        Invoke-Dev -Ws $Ws -Method 'Input.dispatchMouseEvent' -Params $p -TimeoutMs 10000 | Out-Null
        $p['type'] = 'mouseReleased'
        Invoke-Dev -Ws $Ws -Method 'Input.dispatchMouseEvent' -Params $p -TimeoutMs 10000 | Out-Null
    }
}

function Get-LoginScript {
    $cached = Join-Path $script:Work '_login.js'
    $runner = Join-Path $script:Work 'runner8.ps1'
    if (Test-Path $runner) {
        $raw = Get-Content -LiteralPath $runner -Raw -Encoding utf8
        $m = [regex]::Match($raw, "(?s)\`$loginJs\s*=\s*@'\r?\n(.*?)\r?\n'@")
        if ($m.Success -and $m.Groups[1].Value.Trim().Length -gt 40) {
            $js = $m.Groups[1].Value
            try { Set-Content -LiteralPath $cached -Value $js -Encoding utf8 } catch { }
            return $js
        }
    }
    if (Test-Path $cached) { return (Get-Content -LiteralPath $cached -Raw -Encoding utf8) }
    return $null
}

function Invoke-Login {
    Ensure-Chrome
    $ws = Get-Session
    $c = $script:Courses | Where-Object { $_.Key -eq 'vls1' } | Select-Object -First 1
    $svc = [uri]::EscapeDataString((Get-CourseUrl -CourseId $c.Id -Pkg $c.Pkg -Path $null))
    $loginUrl = "https://sso.unipus.cn/sso/login?service=$svc"
    Write-Log '导航到 SSO 登录页'
    Invoke-Navigate -Ws $ws -Url $loginUrl -WaitSec 40
    Start-Sleep -Seconds 2
    $js = Get-LoginScript
    if (-not $js) { Write-Log 'ERROR 找不到登录段：把 _login.js 放在脚本目录，或保证 runner8.ps1 中有 $loginJs 段'; return $false }
    try { Write-Log "登录脚本返回: $(Invoke-Js -Ws $ws -Expr $js -TimeoutMs 60000 -Await)" }
    catch { Write-Log "登录脚本报错: $($_.Exception.Message)" }
    Start-Sleep -Seconds 3
    $href = Invoke-Js -Ws $ws -Expr 'location.href' -TimeoutMs 10000
    Write-Log "落地页: $href"
    if ($href -match 'ticket=' -or $href -match 'courseResourceId=') { Write-Log '登录成功'; return $true }
    Write-Log '登录未确认，需人工看一眼'
    return $false
}

function Invoke-Check {
    Ensure-Chrome
    $ws = Get-Session
    $href = $null
    try { $href = Invoke-Js -Ws $ws -Expr 'location.href' -TimeoutMs 8000 } catch { }
    if (-not $href -or $href -notmatch 'courseResourceId=') {
        $c0 = $script:Courses[0]
        Invoke-Navigate -Ws $ws -Url (Get-CourseUrl -CourseId $c0.Id -Pkg $c0.Pkg -Path $null) -WaitSec 50
    }
    $vals = @{ rw1 = ''; vls1 = ''; vls2 = '' }
    $sum = 0
    foreach ($c in $script:Courses) {
        try {
            $g = Get-Gap -Ws $ws -CourseId $c.Id
            $vals[$c.Key] = $g.gapMin
            $sum += $g.gapMin
            Write-Log ("[{0}] 缺口 {1}m  达标 {2}/{3}  tot={4}  score={5}" -f $c.Name, $g.gapMin, $g.done, $g.n, $g.total, $g.score)
        } catch {
            Write-Log ("[{0}] 取缺口失败: {1}" -f $c.Name, $_.Exception.Message)
        }
    }
    $line = "{0},{1},{2},{3},{4}" -f (Get-Date -Format 'MM-dd HH:mm'), $vals['rw1'], $vals['vls1'], $vals['vls2'], $sum
    try { Add-Content -LiteralPath (Join-Path $script:Work 'credit.csv') -Value $line -Encoding utf8 } catch { }
    Write-Host ''
    Write-Host ("读写1 {0}m | 视听说1 {1}m | 视听说2 {2}m | 总缺口 {3}m" -f $vals['rw1'], $vals['vls1'], $vals['vls2'], $sum)
}

function Invoke-PlayLeaf {
    param($Ws, $Course, $Leaf)
    Start-Play -Ws $Ws
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $span = [double]$script:Target - [double]$Leaf.d
    if ($span -lt 1) { $span = 1 }
    $budget = [int]($span * 1.6) + 120
    $checkEvery = [math]::Min(120, [math]::Max(15, [int]($budget / 5)))
    $poll = if ($budget -lt 400) { 5 } else { 20 }
    $lastCheck = 0
    while ($sw.Elapsed.TotalSeconds -lt $budget) {
        Start-Sleep -Seconds $poll
        $st = Read-State -Ws $Ws
        if (-not $st -or -not $st.a) { Start-Play -Ws $Ws }
        elseif ($st.a.d -gt 0 -and $st.a.ct -ge ($st.a.d - 1)) {
            Write-Log ("  叶子 {0} 播完，重开同叶" -f $Leaf.id)
            Invoke-Navigate -Ws $Ws -Url (Get-CourseUrl -CourseId $Course.Id -Pkg $Course.Pkg -Path $Leaf.path) -WaitSec 50
            Invoke-Dev -Ws $Ws -Method 'Page.bringToFront' -Params $null | Out-Null
            Start-Sleep -Seconds 2
            Start-Play -Ws $Ws
        }
        elseif ($st.a.p) { Start-Play -Ws $Ws -ForceClick }

        if (($sw.Elapsed.TotalSeconds - $lastCheck) -ge $checkEvery) {
            $lastCheck = $sw.Elapsed.TotalSeconds
            try {
                $g = Get-Gap -Ws $Ws -CourseId $Course.Id
                $cur = $g.leaves | Where-Object { $_.id -eq $Leaf.id } | Select-Object -First 1
                if ($cur -and $cur.gap -le 0) { Write-Log ("  {0} 已达标 {1}s" -f $Leaf.id, $cur.d); return $true }
                if ($cur) { Write-Log ("  账本 {0}s / {1}s" -f $cur.d, $script:Target) }
            } catch { }
        }
    }
    return $false
}

function Invoke-Run {
    Ensure-Chrome
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        if ($MaxMinutes -gt 0 -and $sw.Elapsed.TotalMinutes -ge $MaxMinutes) { Write-Log "达到 -MaxMinutes=$MaxMinutes，收工"; break }
        $ws = Get-Session
        $href = $null
        try { $href = Invoke-Js -Ws $ws -Expr 'location.href' -TimeoutMs 8000 } catch { }
        if ($href -match 'sso\.unipus\.cn') { if (-not (Invoke-Login)) { break }; $ws = Get-Session; $href = $null }
        if (-not $href -or $href -notmatch 'courseResourceId=') {
            $first = if ($Course) { $script:Courses | Where-Object { $_.Key -eq $Course } | Select-Object -First 1 } else { $script:Courses[0] }
            Invoke-Navigate -Ws $ws -Url (Get-CourseUrl -CourseId $first.Id -Pkg $first.Pkg -Path $null) -WaitSec 50
        }

        $pending = @()
        foreach ($c in $script:Courses) {
            if ($Course -and $c.Key -ne $Course) { continue }
            try {
                $g = Get-Gap -Ws $ws -CourseId $c.Id
                Write-Log ("[{0}] 缺口 {1}m  达标 {2}/{3}  tot={4}" -f $c.Name, $g.gapMin, $g.done, $g.n, $g.total)
                if ($g.gapSec -gt 0) { $pending += [pscustomobject]@{ C = $c; G = $g } }
            } catch { Write-Log ("[{0}] 取缺口失败: {1}" -f $c.Name, $_.Exception.Message) }
        }
        if ($pending.Count -eq 0) { Write-Log 'ALL-DONE 全部达标'; break }

        $job = $pending[0]
        $leaf = $job.G.leaves | Where-Object { $_.gap -gt 0 -and $_.path } | Select-Object -First 1
        if (-not $leaf) { Write-Log ("[{0}] 有缺口但叶子 path 为空，停" -f $job.C.Name); break }
        Write-Log ("[{0}] 进入 {1} 「{2}」 {3}s → 目标 {4}s" -f $job.C.Name, $leaf.id, $leaf.caption, $leaf.d, $script:Target)

        Invoke-Navigate -Ws $ws -Url (Get-CourseUrl -CourseId $job.C.Id -Pkg $job.C.Pkg -Path $leaf.path) -WaitSec 50
        Invoke-Dev -Ws $ws -Method 'Page.bringToFront' -Params $null | Out-Null
        Start-Sleep -Seconds 2
        if (-not (Invoke-PlayLeaf -Ws $ws -Course $job.C -Leaf $leaf)) {
            Write-Log ("[{0}] 叶子 {1} 本轮未达标，进下一轮" -f $job.C.Name, $leaf.id)
        }
    }
}

function Invoke-Keep {
    Ensure-Chrome
    $ws = Get-Session
    Invoke-Dev -Ws $ws -Method 'Page.bringToFront' -Params $null | Out-Null
    Start-Play -Ws $ws
    $st = Read-State -Ws $ws
    if ($st -and $st.a) {
        Write-Log ("keep hidden={0} ct={1:N0}/{2:N0} paused={3} rs={4} rate={5}" -f $st.hidden, $st.a.ct, $st.a.d, $st.a.p, $st.a.rs, $st.a.r)
    } else {
        Write-Log 'keep 页面无 audio（可能不在课程页）'
    }
}

function Invoke-Doctor {
    Write-Host "工作目录 : $script:Work"
    Write-Host ("调试端口 : {0}  (监听 {1})" -f $script:Port, (Test-DevPort))
    foreach ($p in @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe")) {
        if (Test-Path $p) { Write-Host "Chrome   : $p" }
    }
    if (Test-DevPort) {
        foreach ($t in (Get-DevTargets)) { Write-Host ("标签     : {0}  ->  {1}" -f $t.title, $t.url) }
    }
    $sch = "$env:SystemRoot\System32\schtasks.exe"
    foreach ($n in @('UnipusKeepAlive', 'UnipusProbe', 'UnipusLeaf', 'UnipusKeep', 'UnipusCheck')) {
        try {
            $o = & $sch /Query /TN $n /FO LIST 2>&1
            $s = ($o | Select-String 'Status' | Select-Object -First 1) -replace '\s+', ' '
            if ($s) { Write-Host ("计划任务 : {0} {1}" -f $n, $s) }
        } catch { }
    }
    try {
        $lp = @(Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -like '*remote-debugging-port*' }).Count
        Write-Host "Chrome 进程(带调试端口): $lp"
    } catch { Write-Host 'Chrome 进程: 非 Windows 环境，跳过' }
}

switch ($Action) {
    'doctor' { Invoke-Doctor }
    'login'  { Invoke-Login | Out-Null }
    'check'  { Invoke-Check }
    'run'    { Invoke-Run }
    'keep'   { Invoke-Keep }
}
