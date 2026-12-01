# =====================================================================
#  KUNA Agent — komputer przy maszynie (POL-SERVICE Expo)
#  - co 30 s melduje w bazie „komputer włączony”
#  - pilnuje folderu: nowy plik rozkroju (.txt + .txt_dat) = nowe zlecenie w kolejce
#  - nowe zlecenie na tę maszynę → okno z szefem „Do roboty!”
#  - małe okienko ▶ Play / ■ Stop (kolejność zleceń ustala kierownik)
#  Konfiguracja: config.json obok skryptu (robi ją Instaluj.cmd)
# =====================================================================
param([string]$Config = (Join-Path $PSScriptRoot 'config.json'))

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$VER = '1.0'

# tylko jeden agent naraz
$script:mtx = New-Object Threading.Mutex($false, 'Local\KunaAgent')
if (-not $script:mtx.WaitOne(0)) { exit }

$cfg = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
$STATION = [string]$cfg.station
$WATCH = [string]$cfg.watch
# rozszerzenia plików, które oznaczają nowe zlecenie (panelówka: .txt; CNC: wg programu, np. .mpr, .bpp, .nc)
$EXTS = @((@(if ($cfg.ext) { [string]$cfg.ext } else { '.txt' }) -split '[,; ]+') | Where-Object { $_ } | ForEach-Object { '.' + $_.Trim().TrimStart('*').TrimStart('.').ToLower() })
$TEST = [bool]$cfg.test
$PFX = if ($TEST) { 'zztest_kuna_' } else { 'kuna_' }
$APIKEY = 'AIzaSyB5qDeta9NuJX0Ixy3NTK1UttjAdatpw5o'
$BASE = 'https://firestore.googleapis.com/v1/projects/archiwum-x-3d094/databases/(default)/documents'
$WEB = 'https://proservice200712-hue.github.io/kuna/' + $(if ($TEST) { '?test' } else { '' })
$DATA = Join-Path $env:APPDATA 'Kuna'
New-Item -ItemType Directory -Force -Path $DATA | Out-Null
$SEEN_FILE = Join-Path $DATA ("seen-{0}{1}.txt" -f $STATION, $(if ($TEST) { '-test' } else { '' }))
$LOG = Join-Path $DATA 'agent.log'
$INV = [Globalization.CultureInfo]::InvariantCulture
$ENC1250 = [Text.Encoding]::GetEncoding(1250)

function Log([string]$m) { try { Add-Content -LiteralPath $LOG -Value ("{0} [{1}] {2}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $STATION, $m) -Encoding UTF8 } catch {} }
function NowIso { [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", $INV) }
function EpochMs { [long]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) }
function NewId { -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 20 | ForEach-Object { [char]$_ }) }

# ------------------------------------------------------------ Firestore REST
function ToFs($v) {
  if ($null -eq $v) { return @{ nullValue = $null } }
  if ($v -is [bool]) { return @{ booleanValue = $v } }
  if ($v -is [int] -or $v -is [long]) { return @{ integerValue = [string]$v } }
  if ($v -is [double] -or $v -is [decimal] -or $v -is [single]) { return @{ doubleValue = [double]$v } }
  if ($v -is [string]) { return @{ stringValue = $v } }
  if ($v -is [System.Collections.IDictionary]) { $f = @{}; foreach ($k in $v.Keys) { $f[[string]$k] = ToFs $v[$k] }; return @{ mapValue = @{ fields = $f } } }
  if ($v -is [System.Collections.IEnumerable]) { $a = New-Object System.Collections.ArrayList; foreach ($x in $v) { [void]$a.Add((ToFs $x)) }; return @{ arrayValue = @{ values = @($a) } } }
  if ($v -is [System.Management.Automation.PSCustomObject]) { $f = @{}; foreach ($p in $v.PSObject.Properties) { $f[$p.Name] = ToFs $p.Value }; return @{ mapValue = @{ fields = $f } } }
  return @{ stringValue = [string]$v }
}
function FromFs($v) {
  $n = $v.PSObject.Properties
  if ($n['stringValue']) { return [string]$v.stringValue }
  if ($n['integerValue']) { return [long]$v.integerValue }
  if ($n['doubleValue']) { return [double]$v.doubleValue }
  if ($n['booleanValue']) { return [bool]$v.booleanValue }
  if ($n['timestampValue']) { return [string]$v.timestampValue }
  if ($n['mapValue']) {
    $o = [ordered]@{}
    if ($v.mapValue.fields) { foreach ($p in $v.mapValue.fields.PSObject.Properties) { $o[$p.Name] = FromFs $p.Value } }
    return [pscustomobject]$o
  }
  if ($n['arrayValue']) {
    $a = New-Object System.Collections.ArrayList
    if ($v.arrayValue.values) { foreach ($x in $v.arrayValue.values) { [void]$a.Add((FromFs $x)) } }
    return , @($a)
  }
  return $null
}
function DocFrom($d) {
  $o = [ordered]@{ id = ($d.name -split '/')[-1] }
  if ($d.fields) { foreach ($p in $d.fields.PSObject.Properties) { $o[$p.Name] = FromFs $p.Value } }
  return [pscustomobject]$o
}
function Fs([string]$method, [string]$path, $body) {
  $uri = if ($path.StartsWith(':')) { "$BASE$path" } else { "$BASE/$path" }
  $uri += $(if ($uri.Contains('?')) { '&' } else { '?' }) + "key=$APIKEY"
  $p = @{ Method = $method; Uri = $uri; ContentType = 'application/json; charset=utf-8'; TimeoutSec = 10; UseBasicParsing = $true }
  if ($null -ne $body) { $p.Body = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 50 -Compress)) }
  Invoke-RestMethod @p
}
# zapis pól (mask = tylko te pola; dokument powstaje, gdy go nie ma)
function SetDoc([string]$coll, [string]$id, $obj, [switch]$Merge) {
  $fields = @{}; foreach ($k in $obj.Keys) { $fields[[string]$k] = ToFs $obj[$k] }
  $q = ''
  if ($Merge) { $q = '?' + (($obj.Keys | ForEach-Object { 'updateMask.fieldPaths=' + [uri]::EscapeDataString([string]$_) }) -join '&') }
  Fs 'PATCH' "$coll/$id$q" @{ fields = $fields } | Out-Null
}
function GetDoc([string]$coll, [string]$id) {
  try { DocFrom (Fs 'GET' "$coll/$id" $null) } catch { if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) { $null } else { throw } }
}
function ActiveJobs {
  $q = @{ structuredQuery = @{ from = @(@{ collectionId = "${PFX}jobs" }); where = @{ compositeFilter = @{ op = 'AND'; filters = @(
          @{ fieldFilter = @{ field = @{ fieldPath = 'station' }; op = 'EQUAL'; value = @{ stringValue = $STATION } } },
          @{ fieldFilter = @{ field = @{ fieldPath = 'active' }; op = 'EQUAL'; value = @{ booleanValue = $true } } }) } } } }
  $r = Fs 'POST' ':runQuery' $q
  $out = New-Object System.Collections.ArrayList
  foreach ($x in @($r)) { if ($x.document) { [void]$out.Add((DocFrom $x.document)) } }
  return $out.ToArray()
}
function LoadUsers {
  $r = Fs 'GET' 'index_users?pageSize=300' $null
  $out = New-Object System.Collections.ArrayList
  foreach ($d in @($r.documents)) { if ($d) { [void]$out.Add((DocFrom $d)) } }
  return $out.ToArray()
}

# ------------------------------------------------------------ pliki rozkroju
function ReadText([string]$p) { if (Test-Path -LiteralPath $p) { [IO.File]::ReadAllText($p, $ENC1250) } else { '' } }
function ParsePattern([string]$txt) {
  $h = @{}; $inCuts = $false; $cuts = New-Object System.Collections.ArrayList
  foreach ($raw in ($txt -split "`r?`n")) {
    $ln = $raw.Trim(); if (-not $ln) { continue }
    if ($ln -match '^(P[A-Z]_\w+)\s*=\s*(.*)$') { $h[$Matches[1]] = $Matches[2].Trim(); $inCuts = ($Matches[1] -eq 'PR_TAGLI'); continue }
    if ($inCuts -and $ln -match '^(\d+)\s*,\s*([\d.]+)\s*(?:,\s*(.*?))?\s*;?\s*$') {
      $lab = if ($Matches[3]) { ($Matches[3] -replace ';$', '').Trim() } else { '' }
      [void]$cuts.Add(@([int]$Matches[1], $lab))
    }
  }
  $parts = 0
  for ($i = 0; $i -lt $cuts.Count; $i++) {
    if ($cuts[$i][1]) { $deeper = ($i + 1 -lt $cuts.Count) -and ($cuts[$i + 1][0] -gt $cuts[$i][0]); if (-not $deeper) { $parts++ } }
  }
  $n = 1; if ($h['PR_NPANN']) { [int]::TryParse($h['PR_NPANN'], [ref]$n) | Out-Null; if ($n -lt 1) { $n = 1 } }
  $th = 0.0; if ($h['PR_SPESS']) { [double]::TryParse($h['PR_SPESS'], [Globalization.NumberStyles]::Float, $INV, [ref]$th) | Out-Null }
  [pscustomobject]@{ nord = [string]$h['PR_NORD']; mater = [string]$h['PR_MATER']; comm = [string]$h['PR_COMM']; name = [string]$h['PR_NOME']; n = $n; parts = $parts; thick = $th }
}
function ExecOf([string]$mater, [string]$folder) {
  $w = @(("$mater" -split '\s+') | Where-Object { $_ })
  if ($w.Count -gt 1) { return $w[-1].ToUpper() }
  $w = @(("$folder" -split '\s+') | Where-Object { $_ })
  if ($w.Count -gt 1) { return $w[-1].ToUpper() }
  return ''
}
function DueOf([string]$dat) {
  $due = ''
  foreach ($ln in ($dat -split "`r?`n")) { $c = $ln -split ';'; if ($c.Count -gt 35 -and $c[5] -match '^\d{4}-\d\d-\d\d$') { if (-not $due -or $c[5] -lt $due) { $due = $c[5] } } }
  return $due
}

$script:seen = New-Object 'System.Collections.Generic.HashSet[string]'
$script:pending = @{}            # ścieżka → kiedy pierwszy raz zauważona
$firstRun = -not (Test-Path -LiteralPath $SEEN_FILE)
if (-not $firstRun) { foreach ($l in [IO.File]::ReadAllLines($SEEN_FILE)) { if ($l) { [void]$script:seen.Add($l) } } }
function FileKey($f) { '{0}|{1}|{2}' -f $f.FullName.ToLower(), $f.Length, $f.LastWriteTimeUtc.Ticks }
function MarkSeen($f) { $k = FileKey $f; if ($script:seen.Add($k)) { Add-Content -LiteralPath $SEEN_FILE -Value $k -Encoding UTF8 } }
function ListTxt {
  if (-not $WATCH -or -not (Test-Path -LiteralPath $WATCH)) { return , @() }
  # UWAGA: filtr *.txt w Windows łapie też .txt_dat — sprawdzamy rozszerzenie ręcznie
  return , @(Get-ChildItem -LiteralPath $WATCH -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $EXTS -contains $_.Extension.ToLower() })
}
if ($firstRun) {
  New-Item -ItemType File -Force -Path $SEEN_FILE | Out-Null
  if (-not $cfg.importExisting) { foreach ($f in (ListTxt)) { MarkSeen $f } }
  Log "pierwsze uruchomienie, folder: $WATCH"
}

function ScanFolder {
  $ready = New-Object System.Collections.ArrayList
  $now = Get-Date
  foreach ($f in (ListTxt)) {
    $k = FileKey $f
    if ($script:seen.Contains($k)) { continue }
    if (-not $script:pending.ContainsKey($k)) { $script:pending[$k] = $now; continue }   # poczekaj, aż plik się dopisze
    $age = ($now - $script:pending[$k]).TotalSeconds
    $needDat = $f.Extension -ieq '.txt'
    $hasDat = (-not $needDat) -or (Test-Path -LiteralPath ($f.FullName + '_dat'))
    if ($age -ge 4 -and ($hasDat -or $age -ge 25)) { [void]$ready.Add($f) }
  }
  if ($ready.Count -eq 0) { return }
  $jobs = @(ActiveJobs)
  $groups = [ordered]@{}
  foreach ($f in $ready) {
    # rozkrój panelówki (.txt z PR_TAGLI) czytamy w całości; inne pliki (np. programy CNC) tylko z nazwy
    $txt = ''; $dat = ''
    if ($f.Extension -ieq '.txt' -and $f.Length -lt 1MB) { $txt = ReadText $f.FullName; $dat = ReadText ($f.FullName + '_dat') }
    if ($txt -notmatch 'PR_TAGLI') { $txt = ''; $dat = '' }
    $p = ParsePattern $txt
    # bez numeru zlecenia: pliki z jednego folderu = jedno zlecenie
    $key = if ($p.nord) { $p.nord } elseif ($f.DirectoryName -ne (Get-Item -LiteralPath $WATCH).FullName) { 'dir:' + $f.DirectoryName } else { $f.FullName }
    if (-not $groups.Contains($key)) { $groups[$key] = New-Object System.Collections.ArrayList }
    [void]$groups[$key].Add([pscustomobject]@{ f = $f; p = $p; txt = $txt; dat = $dat })
  }
  foreach ($key in $groups.Keys) {
    $g = $groups[$key]
    $filesNew = @($g | ForEach-Object { [ordered]@{ name = $_.f.Name; folder = $_.f.Directory.Name; txt = $_.txt; dat = $_.dat; mtime = $_.f.LastWriteTimeUtc.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", $INV) } })
    $p0 = $g[0].p
    # to samo zlecenie wciąż czeka w kolejce → dopisz pliki
    $same = $null
    if ($p0.nord) { $same = @($jobs | Where-Object { $_.nord -eq $p0.nord -and $_.status -eq 'new' }) | Select-Object -First 1 }
    $all = New-Object System.Collections.ArrayList
    if ($same -and $same.files) { foreach ($x in $same.files) { if (-not ($filesNew | Where-Object { $_.name -eq $x.name })) { [void]$all.Add($x) } } }
    foreach ($x in $filesNew) { [void]$all.Add($x) }
    $sheets = 0; $parts = 0; $thick = 0.0; $due = ''
    foreach ($x in $all) {
      $pp = ParsePattern ([string]$x.txt); $sheets += $pp.n; $parts += $pp.parts * $pp.n; if (-not $thick) { $thick = $pp.thick }
      $d = DueOf ([string]$x.dat); if ($d -and (-not $due -or $d -lt $due)) { $due = $d }
    }
    $title = if ($p0.nord) { ($p0.nord -split '\\')[0] } elseif ($p0.name) { $p0.name } elseif ($key.StartsWith('dir:')) { $g[0].f.Directory.Name } else { [IO.Path]::GetFileNameWithoutExtension($g[0].f.Name) }
    $sum = [ordered]@{ files = @($all); sheets = [long]$sheets; parts = [long]$parts; thick = [double]$thick; due = $due }
    try {
      if ($same) {
        SetDoc "${PFX}jobs" $same.id $sum -Merge
        Log "dopisano $($g.Count) plik(ów) do $title"
      } else {
        $doc = [ordered]@{ station = $STATION; route = @($STATION); status = 'new'; active = $true; order = (EpochMs); createdAt = (NowIso)
          by = "agent:$env:COMPUTERNAME"; steps = @(); ann = ''; title = $title; nord = $p0.nord; mater = $p0.mater; comm = $p0.comm
          exec = (ExecOf $p0.mater $g[0].f.Directory.Name); note = '' }
        foreach ($k in $sum.Keys) { $doc[$k] = $sum[$k] }
        SetDoc "${PFX}jobs" (NewId) $doc
        Log "nowe zlecenie $title ($($g.Count) plik(ów))"
      }
      foreach ($x in $g) { MarkSeen $x.f; $script:pending.Remove((FileKey $x.f)) }
    } catch { Log "błąd zapisu zlecenia ${title}: $($_.Exception.Message)" }
  }
}

# ------------------------------------------------------------ stan
$script:stDoc = $null; $script:users = @(); $script:jobs = @(); $script:online = $false
$script:operator = [string]$cfg.operator
$script:popup = $null; $script:busy = $false

function OperatorsFor([string]$kind) {
  @($script:users | Where-Object { $_.kuna -and $_.kuna.on -and $_.kuna.role -eq $kind } | Sort-Object { if ($_.name) { $_.name } else { $_.login } })
}
function NameOf([string]$id) { $u = $script:users | Where-Object { $_.id -eq $id } | Select-Object -First 1; if ($u) { if ($u.name) { $u.name } else { $u.login } } else { $id } }
function RunJob { $script:jobs | Where-Object { $_.status -eq 'run' } | Select-Object -First 1 }
function QueueJobs { @($script:jobs | Where-Object { $_.status -eq 'new' } | Sort-Object { $o = @($_.order)[0]; if ($o -is [string] -or $null -eq $o) { 0 } else { [double]$o } }) }

function Heartbeat([switch]$Off) {
  try {
    SetDoc "${PFX}stations" $STATION ([ordered]@{ seenAt = $(if ($Off) { '' } else { NowIso }); host = $env:COMPUTERNAME; agentVer = $VER; watch = $WATCH; operator = $script:operator }) -Merge
    $script:online = $true
  } catch { $script:online = $false; Log "heartbeat: $($_.Exception.Message)" }
}
function EnsureStation {
  try {
    $script:stDoc = GetDoc "${PFX}stations" $STATION
    if (-not $script:stDoc) {
      $kind = if ($cfg.kind) { [string]$cfg.kind } elseif ($STATION -match '^(cad|panel|cnc|lak)') { $Matches[1] } else { 'panel' }
      SetDoc "${PFX}stations" $STATION ([ordered]@{ name = $STATION; kind = $kind; order = [long]9; service = @{} })
      $script:stDoc = GetDoc "${PFX}stations" $STATION
    }
  } catch { Log "stanowisko: $($_.Exception.Message)" }
}
function Kind { if ($script:stDoc -and $script:stDoc.kind) { [string]$script:stDoc.kind } else { 'panel' } }
function StName { if ($script:stDoc -and $script:stDoc.name) { [string]$script:stDoc.name } else { $STATION } }

function StartJob($j) {
  if (RunJob) { return }
  SetDoc "${PFX}jobs" $j.id ([ordered]@{ status = 'run'; startedAt = (NowIso); operator = $script:operator; ann = $STATION }) -Merge
  Log "PLAY $($j.title) ($script:operator)"
}
function StopJob($j) {
  $now = NowIso
  $steps = New-Object System.Collections.ArrayList
  if ($j.steps) { foreach ($s in $j.steps) { [void]$steps.Add($s) } }
  [void]$steps.Add([ordered]@{ st = $STATION; op = [string]$j.operator; start = $(if ($j.startedAt) { [string]$j.startedAt } else { $now }); end = $now })
  $route = @(if ($j.route) { $j.route } else { $STATION })
  $i = [array]::IndexOf($route, $STATION)
  if ($i -ge 0 -and $i -lt $route.Count - 1) {
    SetDoc "${PFX}jobs" $j.id ([ordered]@{ station = [string]$route[$i + 1]; status = 'new'; startedAt = ''; operator = ''; steps = @($steps); order = (EpochMs); ann = '' }) -Merge
  } else {
    SetDoc "${PFX}jobs" $j.id ([ordered]@{ status = 'done'; active = $false; doneAt = $now; steps = @($steps) }) -Merge
  }
  Log "STOP $($j.title)"
}
function SaveOperator {
  try { $cfg | Add-Member -NotePropertyName operator -NotePropertyValue $script:operator -Force; [IO.File]::WriteAllText($Config, ($cfg | ConvertTo-Json), (New-Object Text.UTF8Encoding($false))) } catch {}
}

# ------------------------------------------------------------ wygląd
$FONT = 'Segoe UI'
$cGreen = [Drawing.Color]::FromArgb(56, 161, 105); $cRed = [Drawing.Color]::FromArgb(229, 62, 62)
$cDark = [Drawing.Color]::FromArgb(26, 32, 44); $cGray = [Drawing.Color]::FromArgb(74, 85, 104); $cAccent = [Drawing.Color]::FromArgb(221, 107, 32)
$bossImg = $null; $bossPath = Join-Path $PSScriptRoot 'szef.png'
if (Test-Path -LiteralPath $bossPath) { $bossImg = [Drawing.Image]::FromFile($bossPath) }

[System.Windows.Forms.Application]::EnableVisualStyles()
EnsureStation
$isCad =((Kind) -eq 'cad') -or ($cfg.mode -eq 'heartbeat')

# --- małe okienko
$form = New-Object Windows.Forms.Form
$form.Text = 'KUNA'; $form.FormBorderStyle = 'FixedToolWindow'; $form.TopMost = $true; $form.ShowInTaskbar = $true
$form.Size = New-Object Drawing.Size(400, 236); $form.BackColor = [Drawing.Color]::White; $form.StartPosition = 'Manual'
$wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.Location = New-Object Drawing.Point(($wa.Right - $form.Width - 12), ($wa.Bottom - $form.Height - 12))

$top = New-Object Windows.Forms.Panel; $top.Dock = 'Top'; $top.Height = 34; $top.BackColor = $cDark
$lblSt = New-Object Windows.Forms.Label; $lblSt.ForeColor = [Drawing.Color]::White; $lblSt.Font = New-Object Drawing.Font($FONT, 10.5, [Drawing.FontStyle]::Bold)
$lblSt.Location = New-Object Drawing.Point(30, 7); $lblSt.AutoSize = $true
$dot = New-Object Windows.Forms.Panel; $dot.Size = New-Object Drawing.Size(12, 12); $dot.Location = New-Object Drawing.Point(10, 11); $dot.BackColor = [Drawing.Color]::Gray
$lblQ = New-Object Windows.Forms.Label; $lblQ.ForeColor = [Drawing.Color]::FromArgb(203, 213, 224); $lblQ.Font = New-Object Drawing.Font($FONT, 9)
$lblQ.AutoSize = $true; $lblQ.Location = New-Object Drawing.Point(260, 9)
$top.Controls.AddRange(@($dot, $lblSt, $lblQ))

$lblOp = New-Object Windows.Forms.Label; $lblOp.Text = 'Kto pracuje:'; $lblOp.Location = New-Object Drawing.Point(12, 46); $lblOp.AutoSize = $true; $lblOp.ForeColor = $cGray
$cmbOp = New-Object Windows.Forms.ComboBox; $cmbOp.DropDownStyle = 'DropDownList'; $cmbOp.Location = New-Object Drawing.Point(96, 42); $cmbOp.Width = 280
$cmbOp.Font = New-Object Drawing.Font($FONT, 10)
$lblJob = New-Object Windows.Forms.Label; $lblJob.Location = New-Object Drawing.Point(12, 76); $lblJob.Size = New-Object Drawing.Size(370, 26)
$lblJob.Font = New-Object Drawing.Font($FONT, 13, [Drawing.FontStyle]::Bold); $lblJob.ForeColor = $cDark; $lblJob.AutoEllipsis = $true
$lblInfo = New-Object Windows.Forms.Label; $lblInfo.Location = New-Object Drawing.Point(12, 104); $lblInfo.Size = New-Object Drawing.Size(370, 20); $lblInfo.ForeColor = $cGray
$lblInfo.Font = New-Object Drawing.Font($FONT, 9.5); $lblInfo.AutoEllipsis = $true
$btn = New-Object Windows.Forms.Button; $btn.Location = New-Object Drawing.Point(12, 130); $btn.Size = New-Object Drawing.Size(250, 56)
$btn.FlatStyle = 'Flat'; $btn.FlatAppearance.BorderSize = 0; $btn.ForeColor = [Drawing.Color]::White; $btn.Font = New-Object Drawing.Font($FONT, 17, [Drawing.FontStyle]::Bold)
$lblTimer = New-Object Windows.Forms.Label; $lblTimer.Location = New-Object Drawing.Point(268, 140); $lblTimer.Size = New-Object Drawing.Size(116, 36)
$lblTimer.Font = New-Object Drawing.Font('Consolas', 16, [Drawing.FontStyle]::Bold); $lblTimer.ForeColor = [Drawing.Color]::FromArgb(49, 130, 206); $lblTimer.TextAlign = 'MiddleCenter'
$form.Controls.AddRange(@($top, $lblOp, $cmbOp, $lblJob, $lblInfo, $btn, $lblTimer))

# --- ikona w zasobniku
$tray = New-Object Windows.Forms.NotifyIcon
$bmp = New-Object Drawing.Bitmap 32, 32; $gr = [Drawing.Graphics]::FromImage($bmp); $gr.Clear($cAccent)
$gr.DrawString('K', (New-Object Drawing.Font($FONT, 17, [Drawing.FontStyle]::Bold)), [Drawing.Brushes]::White, 4, 1); $gr.Dispose()
$tray.Icon = [Drawing.Icon]::FromHandle($bmp.GetHicon()); $form.Icon = $tray.Icon
$tray.Text = 'KUNA'; $tray.Visible = $true
$menu = New-Object Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('Pokaż okienko', $null, { $form.Show(); $form.WindowState = 'Normal'; $form.Activate() })
$miTop = New-Object Windows.Forms.ToolStripMenuItem('Zawsze na wierzchu'); $miTop.Checked = $true
$miTop.add_Click({ $miTop.Checked = -not $miTop.Checked; $form.TopMost = $miTop.Checked }); [void]$menu.Items.Add($miTop)
[void]$menu.Items.Add('Otwórz Kuna w przeglądarce', $null, { Start-Process $WEB })
[void]$menu.Items.Add('Pokaż szefa (test)', $null, { ShowBoss $null })
[void]$menu.Items.Add('-')
[void]$menu.Items.Add('Zakończ agenta', $null, { $script:quit = $true; $form.Close() })
$tray.ContextMenuStrip = $menu
$tray.add_DoubleClick({ $form.Show(); $form.WindowState = 'Normal'; $form.Activate() })
$form.add_FormClosing({ param($s, $e) if (-not $script:quit -and $e.CloseReason -eq 'UserClosing') { $e.Cancel = $true; $form.Hide() } })

# --- okno szefa „Do roboty!”
function ShowBoss($j) {
  Log ("szef: " + $(if ($j) { $j.title } else { 'test' }))
  if ($script:popup -and -not $script:popup.IsDisposed) { $script:popup.Activate(); return }
  $p = New-Object Windows.Forms.Form
  $p.FormBorderStyle = 'None'; $p.TopMost = $true; $p.StartPosition = 'CenterScreen'; $p.Size = New-Object Drawing.Size(660, 300)
  $p.BackColor = [Drawing.Color]::White; $p.ShowInTaskbar = $true; $p.Text = 'KUNA — Do roboty!'
  $p.add_Paint({ param($s, $e) $e.Graphics.DrawRectangle((New-Object Drawing.Pen($cAccent, 6)), 3, 3, $s.Width - 7, $s.Height - 7) })
  $pic = New-Object Windows.Forms.PictureBox; $pic.Location = New-Object Drawing.Point(26, 40); $pic.Size = New-Object Drawing.Size(210, 210); $pic.SizeMode = 'Zoom'
  if ($bossImg) { $pic.Image = $bossImg }
  $title = if ($j) { [string]$j.title } else { 'test' }
  $sub = if ($j) { ('{0} {1} · {2} płyt · {3} elem.' -f $j.exec, $j.comm, $j.sheets, $j.parts).Trim() } else { 'tak będzie wyglądało nowe zlecenie' }
  $bub = New-Object Windows.Forms.Panel; $bub.Location = New-Object Drawing.Point(250, 30); $bub.Size = New-Object Drawing.Size(390, 240); $bub.BackColor = [Drawing.Color]::White
  $bub.add_Paint({ param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $r = New-Object Drawing.Rectangle(22, 4, 362, 230); $d = 30
    $path.AddArc($r.X, $r.Y, $d, $d, 180, 90); $path.AddArc($r.Right - $d, $r.Y, $d, $d, 270, 90)
    $path.AddArc($r.Right - $d, $r.Bottom - $d, $d, $d, 0, 90); $path.AddArc($r.X, $r.Bottom - $d, $d, $d, 90, 90); $path.CloseFigure()
    $g.FillPath((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 250, 240))), $path)
    $g.DrawPath((New-Object Drawing.Pen($cDark, 3)), $path)
    $tail = [Drawing.Point[]]@((New-Object Drawing.Point(24, 70)), (New-Object Drawing.Point(2, 92)), (New-Object Drawing.Point(24, 100)))
    $g.FillPolygon((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 250, 240))), $tail)
    $g.DrawLine((New-Object Drawing.Pen($cDark, 3)), 24, 70, 2, 92); $g.DrawLine((New-Object Drawing.Pen($cDark, 3)), 2, 92, 24, 100)
  })
  $say = New-Object Windows.Forms.Label; $say.Text = 'Do roboty!'; $say.Font = New-Object Drawing.Font($FONT, 30, [Drawing.FontStyle]::Bold); $say.ForeColor = $cDark
  $say.BackColor = [Drawing.Color]::FromArgb(255, 250, 240); $say.Location = New-Object Drawing.Point(44, 20); $say.AutoSize = $true
  $what = New-Object Windows.Forms.Label; $what.Text = "Nowe zlecenie: $title`n$sub"; $what.Font = New-Object Drawing.Font($FONT, 11.5); $what.ForeColor = $cDark
  $what.BackColor = $say.BackColor; $what.Location = New-Object Drawing.Point(48, 82); $what.Size = New-Object Drawing.Size(325, 60)
  $bp = New-Object Windows.Forms.Button; $bp.Text = '▶  PLAY'; $bp.BackColor = $cGreen; $bp.ForeColor = [Drawing.Color]::White; $bp.FlatStyle = 'Flat'; $bp.FlatAppearance.BorderSize = 0
  $bp.Font = New-Object Drawing.Font($FONT, 16, [Drawing.FontStyle]::Bold); $bp.Location = New-Object Drawing.Point(48, 156); $bp.Size = New-Object Drawing.Size(180, 56)
  $bl = New-Object Windows.Forms.Button; $bl.Text = 'Później'; $bl.FlatStyle = 'Flat'; $bl.Font = New-Object Drawing.Font($FONT, 11)
  $bl.Location = New-Object Drawing.Point(240, 164); $bl.Size = New-Object Drawing.Size(120, 42); $bl.BackColor = [Drawing.Color]::White
  $bub.Controls.AddRange(@($say, $what, $bp, $bl))
  $p.Controls.AddRange(@($pic, $bub))
  # uwaga: obsługa zdarzeń nie widzi zmiennych funkcji — tylko $script:
  $script:popupJob = $j
  $bl.add_Click({ try { $script:popup.Close() } catch {} })
  $bp.add_Click({ try { $script:popup.Close(); if ($script:popupJob) { DoPlay } } catch { Log ("szef play: {0}" -f $_.Exception.Message) } })
  $script:popup = $p
  [System.Media.SystemSounds]::Exclamation.Play()
  $p.Show(); $p.Activate()
  Log "szef pokazany: $($p.Visible) $($p.Bounds)"
}

# --- odświeżanie okienka
function Refresh-UI {
  $lblSt.Text = StName
  $dot.BackColor = if ($script:online) { $cGreen } else { [Drawing.Color]::Gray }
  $q = @(QueueJobs); $run = RunJob
  $lblQ.Text = "kolejka: $($q.Count)"
  # lista operatorów
  $ops = @(OperatorsFor (Kind))
  $want = @('—') + @($ops | ForEach-Object { if ($_.name) { $_.name } else { $_.login } })
  $have = @($cmbOp.Items | ForEach-Object { [string]$_ })
  if (($want -join '|') -ne ($have -join '|')) {
    $cmbOp.Items.Clear(); [void]$cmbOp.Items.AddRange($want)
  }
  $idx = 0; for ($i = 0; $i -lt $ops.Count; $i++) { if ($ops[$i].id -eq $script:operator) { $idx = $i + 1 } }
  if ($cmbOp.SelectedIndex -ne $idx -and -not $cmbOp.DroppedDown) { $script:muteCombo = $true; $cmbOp.SelectedIndex = $idx; $script:muteCombo = $false }
  if ($run) {
    $lblJob.Text = [string]$run.title
    $lblInfo.Text = ('{0} · {1} {2} · {3} płyt' -f (NameOf $run.operator), $run.exec, $run.comm, $run.sheets)
    $btn.Text = '■  STOP'; $btn.BackColor = $cRed; $btn.Enabled = $true
    $cmbOp.Enabled = $false
  } elseif ($q.Count) {
    $n = $q[0]
    $lblJob.Text = 'Następne: ' + [string]$n.title
    $lblInfo.Text = ('{0} {1} · {2} płyt · {3} elem.' -f $n.exec, $n.comm, $n.sheets, $n.parts).Trim()
    $btn.Text = '▶  PLAY'; $btn.BackColor = $cGreen; $btn.Enabled = $true
    $cmbOp.Enabled = $true; $lblTimer.Text = ''
  } else {
    $lblJob.Text = 'Brak zleceń'; $lblInfo.Text = 'czekam na pliki z CAD…'
    $btn.Text = '▶  PLAY'; $btn.BackColor = [Drawing.Color]::FromArgb(160, 174, 192); $btn.Enabled = $false
    $cmbOp.Enabled = $true; $lblTimer.Text = ''
  }
  $tray.Text = ('KUNA · ' + (StName) + ' · kolejka ' + $q.Count).Substring(0, [Math]::Min(63, ('KUNA · ' + (StName) + ' · kolejka ' + $q.Count).Length))
}
$cmbOp.add_SelectedIndexChanged({ try { OnOperator } catch { Log ("operator: {0}" -f $_.Exception.Message) } })
function OnOperator {
  if ($script:muteCombo) { return }
  $ops = @(OperatorsFor (Kind))
  $script:operator = if ($cmbOp.SelectedIndex -gt 0) { [string]$ops[$cmbOp.SelectedIndex - 1].id } else { '' }
  SaveOperator; Heartbeat
}
function DoPlay {
  if ($script:busy) { return }
  $ops = @(OperatorsFor (Kind))
  if ($ops.Count -and -not $script:operator) {
    [Windows.Forms.MessageBox]::Show($form, 'Najpierw wybierz, kto pracuje na maszynie.', 'KUNA', 'OK', 'Information') | Out-Null
    $form.Show(); $cmbOp.Focus(); $cmbOp.DroppedDown = $true; return
  }
  $script:busy = $true
  try { $script:jobs = @(ActiveJobs); $q = @(QueueJobs); if (-not (RunJob) -and $q.Count) { StartJob $q[0] }; $script:jobs = @(ActiveJobs) }
  catch { [Windows.Forms.MessageBox]::Show($form, "Nie udało się zapisać (sieć?): $($_.Exception.Message)", 'KUNA') | Out-Null }
  $script:busy = $false; try { Refresh-UI } catch { Log ("ui: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) }
}
function DoStop {
  if ($script:busy) { return }
  $script:busy = $true
  try { $script:jobs = @(ActiveJobs); $r = RunJob; if ($r) { StopJob $r }; $script:jobs = @(ActiveJobs) }
  catch { [Windows.Forms.MessageBox]::Show($form, "Nie udało się zapisać (sieć?): $($_.Exception.Message)", 'KUNA') | Out-Null }
  $script:busy = $false; try { Refresh-UI } catch { Log ("ui: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) }
}
$btn.add_Click({ try { if (RunJob) { DoStop } else { DoPlay } } catch { Log ("klik: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) } })

# ------------------------------------------------------------ pętle
function Poll {
  if ($script:busy) { return }
  try {
    $script:jobs = @(ActiveJobs); $script:online = $true
    # nowe zlecenie na tę maszynę, jeszcze nie ogłoszone → szef
    $fresh = @($script:jobs | Where-Object { $_.status -eq 'new' -and $_.ann -ne $STATION } | Sort-Object { $o = @($_.order)[0]; if ($o -is [string] -or $null -eq $o) { 0 } else { [double]$o } })
    if ($fresh.Count) { Log ("nowe w kolejce: {0}, cad={1}, run={2}" -f $fresh.Count, $isCad, [bool](RunJob)) }
    if ($fresh.Count -and -not $isCad) {
      foreach ($f in $fresh) { try { SetDoc "${PFX}jobs" $f.id ([ordered]@{ ann = $STATION }) -Merge } catch {} }
      if (-not (RunJob)) { ShowBoss $fresh[0] } else { $tray.ShowBalloonTip(5000, 'KUNA — nowe zlecenie', [string]$fresh[0].title, 'Info') }
    }
  } catch { $script:online = $false; Log "odczyt: $($_.Exception.Message)" }
  if (-not $isCad) { try { Refresh-UI } catch { Log ("ui: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) } }
}
$script:tick = 0
$timer = New-Object Windows.Forms.Timer; $timer.Interval = 1000
$timer.add_Tick({ try { Tick } catch { Log ("tick: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) } })
function Tick {
  $script:tick++
  $r = RunJob
  if ($r -and $r.startedAt) {
    $t = [DateTime]::UtcNow - [DateTime]::Parse([string]$r.startedAt, $INV, [Globalization.DateTimeStyles]::AdjustToUniversal)
    if ($t.TotalSeconds -lt 0) { $t = [TimeSpan]::Zero }
    $lblTimer.Text = '{0:00}:{1:00}:{2:00}' -f [Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds
  }
  if ($script:tick % 30 -eq 0) { Heartbeat }
  if ($script:tick % 300 -eq 0) { try { $script:users = @(LoadUsers) } catch {}; EnsureStation }
  if ($script:tick % 5 -eq 0 -and $WATCH) { try { ScanFolder } catch { Log "folder: $($_.Exception.Message)" } }
  if ($script:tick % 4 -eq 0) { Poll }
}

# ------------------------------------------------------------ start
Log "start agenta $VER (test=$TEST, folder=$WATCH)"
try { $script:users = @(LoadUsers) } catch { Log "użytkownicy: $($_.Exception.Message)" }
Heartbeat
Poll
$timer.Start()
if ($isCad) {
  $tray.ShowBalloonTip(4000, 'KUNA', 'Agent działa — komputer zgłoszony jako włączony.', 'Info')
  $ctx = New-Object Windows.Forms.ApplicationContext
  $script:ctx = $ctx
  $menu.Items[0].Visible = $false; $miTop.Visible = $false
  $menu.Items[$menu.Items.Count - 1].add_Click({ $script:ctx.ExitThread() })
  [Windows.Forms.Application]::Run($ctx)
} else {
  try { Refresh-UI } catch { Log ("ui: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) }
  [Windows.Forms.Application]::Run($form)
}
$timer.Stop()
Heartbeat -Off
$tray.Visible = $false; $tray.Dispose()
Log 'koniec agenta'
