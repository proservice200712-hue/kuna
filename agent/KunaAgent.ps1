# =====================================================================
#  KUNA Agent — komputer przy maszynie (POL-SERVICE Expo)
#  - co 30 s melduje w bazie „komputer włączony”
#  - pilnuje folderu: nowy plik rozkroju (.txt + .txt_dat) = nowe zlecenie w kolejce
#  - rysownik CAD: dwa foldery (panelówka, CNC) — plik trafia od razu do kolejki tej maszyny,
#    także gdy na maszynie nie ma jeszcze agenta
#  - nowe zlecenie na tę maszynę → okno z szefem „Do roboty!”
#  - Start/Stop: przyciski PLAY/STOP oryginalnego programu maszyny (Format 4, InfoCAM…)
#    — agent raz „uczy się”, gdzie są, i potem sam je rozpoznaje; bez tego małe okienko ▶ Play / ■ Stop
#  - PLAY innego zlecenia niż pierwsze w kolejce → alarm u kierownika i administratora
#  - po STOP pliki zlecenia same przechodzą do folderu „Gotowe” (config `done`)
#  - DEFCON 1 (kierownik zdjął blokadę): operator sam ustala kolejność w okienku
#  - plik wewnętrzny panelówki: operator sam zrobił plik w programie maszyny i od razu go wykonuje — wolno,
#    zlecenie dostaje znacznik „plik wewnętrzny panelówki” (bez alarmu o kolejności)
#  - stanowisko „Kierownik”: tylko „komputer włączony” + dymki o starcie i końcu prac
#  Konfiguracja: config.json obok skryptu (robi ją Instaluj.cmd)
# =====================================================================
param([string]$Config = (Join-Path $PSScriptRoot 'config.json'))

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$VER = '1.7'

# tylko jeden agent naraz
$script:mtx = New-Object Threading.Mutex($false, 'Local\KunaAgent')
if (-not $script:mtx.WaitOne(0)) { exit }

$cfg = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
$STATION = [string]$cfg.station
$WATCH = [string]$cfg.watch
# rozszerzenia plików, które oznaczają nowe zlecenie (panelówka: .txt; CNC: wg programu, np. .mpr, .bpp, .nc)
function ExtList([string]$s) { , @((@(if ($s) { $s } else { '.txt' }) -split '[,; ]+') | Where-Object { $_ } | ForEach-Object { '.' + $_.Trim().TrimStart('*').TrimStart('.').ToLower() }) }
$EXTS = ExtList ([string]$cfg.ext)
# pilnowane foldery: który folder → kolejka której maszyny. Rysownik CAD ma ich kilka (config `targets`),
# komputer przy maszynie jeden (`watch`). Starsza instalacja rysownika z samym `watch` = folder panelówki.
function LoadTargets($c) {
  $list = New-Object System.Collections.ArrayList
  $isCadCfg = ([string]$c.kind -eq 'cad') -or ([string]$c.station -match '^cad')
  $src = if ($c.targets) { @($c.targets) } elseif ($c.watch) { @([pscustomobject]@{ station = $(if ($isCadCfg) { 'panel' } else { [string]$c.station }); name = $(if ($isCadCfg) { 'Panelówka' } else { [string]$c.name }); watch = [string]$c.watch; ext = [string]$c.ext }) } else { @() }
  foreach ($x in $src) {
    if (-not $x -or -not $x.watch -or -not $x.station) { continue }
    [void]$list.Add([pscustomobject]@{ station = [string]$x.station; name = $(if ($x.name) { [string]$x.name } else { [string]$x.station }); watch = [string]$x.watch; exts = (ExtList ([string]$x.ext)) })
  }
  return , @($list)
}
$TARGETS = LoadTargets $cfg
$WATCHES = (@($TARGETS | ForEach-Object { $_.watch }) -join ' ; ')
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
function ActiveJobs([switch]$All) {
  $fActive = @{ fieldFilter = @{ field = @{ fieldPath = 'active' }; op = 'EQUAL'; value = @{ booleanValue = $true } } }
  $where = if ($All) { $fActive } else { @{ compositeFilter = @{ op = 'AND'; filters = @(
          @{ fieldFilter = @{ field = @{ fieldPath = 'station' }; op = 'EQUAL'; value = @{ stringValue = $STATION } } }, $fActive) } } }
  $q = @{ structuredQuery = @{ from = @(@{ collectionId = "${PFX}jobs" }); where = $where } }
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
function LoadStations {
  $r = Fs 'GET' "${PFX}stations?pageSize=100" $null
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

# ------------------------------------------------------------ po STOP: pliki zlecenia do folderu „Gotowe”
# config `done` (komputer przy maszynie): from = folder, w którym leżą pliki zleceń, to = folder „Gotowe”
$DONE_FROM = ''; $DONE_TO = ''
if ($cfg.done -and $cfg.done.on -and $cfg.done.from -and $cfg.done.to) { $DONE_FROM = ([string]$cfg.done.from).TrimEnd('\'); $DONE_TO = ([string]$cfg.done.to).TrimEnd('\') }
$DONE_FILE = Join-Path $DATA ("done-{0}{1}.json" -f $STATION, $(if ($TEST) { '-test' } else { '' }))
$script:doneQ = New-Object System.Collections.ArrayList          # pliki czekające na przeniesienie (przetrwają restart)
$script:doneKeys = New-Object 'System.Collections.Generic.HashSet[string]'
$script:runIds = New-Object 'System.Collections.Generic.HashSet[string]'
if ($DONE_TO -and (Test-Path -LiteralPath $DONE_FILE)) { try { $old = Get-Content -LiteralPath $DONE_FILE -Raw -Encoding UTF8 | ConvertFrom-Json; foreach ($x in @($old)) { if ($x -and $x.name) { [void]$script:doneQ.Add($x) } } } catch { Log "Gotowe: $($_.Exception.Message)" } }
# pliki w folderze „Gotowe” to zrobione zlecenia — nigdy nie są nowym zleceniem (także dla agenta rysownika)
function InDone([string]$full, [string]$root) {
  if ($DONE_TO -and $full.StartsWith($DONE_TO + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
  $r = $root.TrimEnd('\') + '\'
  if (-not $full.StartsWith($r, [StringComparison]::OrdinalIgnoreCase)) { return $false }
  $parts = @($full.Substring($r.Length) -split '\\')
  for ($i = 0; $i -lt $parts.Count - 1; $i++) { if ($parts[$i] -ieq 'Gotowe') { return $true } }
  return $false
}
function SaveDone { try { [IO.File]::WriteAllText($DONE_FILE, (ConvertTo-Json -InputObject @($script:doneQ.ToArray()) -Depth 5), (New-Object Text.UTF8Encoding($false))) } catch { Log "Gotowe: $($_.Exception.Message)" } }
# zlecenie skończone na tej maszynie → jego pliki do kolejki przenoszenia
function QueueDone($j, [string]$end) {
  if (-not $DONE_TO -or -not $j) { return }
  if (-not $script:doneKeys.Add(('{0}|{1}' -f $j.id, $end))) { return }
  foreach ($f in @($j.files)) {
    if (-not $f -or -not $f.name -or ([string]$f.name) -match '_dat$') { continue }
    [void]$script:doneQ.Add([pscustomobject]@{ title = [string]$j.title; name = [string]$f.name; path = [string]$f.path; mtime = [string]$f.mtime; at = (NowIso) })
  }
  SaveDone
}
# ten sam plik, co w zleceniu (nowsza wersja od rysownika zostaje na miejscu — to już osobne zlecenie)
function SameTime($file, [string]$mt) {
  if (-not $mt) { return $true }
  try { $t = [DateTimeOffset]::Parse($mt, $INV).UtcDateTime } catch { return $true }
  [Math]::Abs(($file.LastWriteTimeUtc - $t).TotalSeconds) -le 2.5
}
function FindDoneSource($q) {
  if ($q.path) { $p = Join-Path $DONE_FROM ([string]$q.path); if ((Test-Path -LiteralPath $p -PathType Leaf) -and -not (InDone (Get-Item -LiteralPath $p).FullName $DONE_FROM)) { $f = Get-Item -LiteralPath $p; if (SameTime $f $q.mtime) { return $f } } }
  $root = (Get-Item -LiteralPath $DONE_FROM).FullName
  Get-ChildItem -LiteralPath $DONE_FROM -Recurse -File -Filter ([string]$q.name) -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -ieq [string]$q.name -and -not (InDone $_.FullName $root) -and (SameTime $_ $q.mtime) } | Select-Object -First 1
}
$script:doneWarn = @{}
function DoneMoves {
  if (-not $DONE_TO -or -not $script:doneQ.Count) { return }
  if (-not (Test-Path -LiteralPath $DONE_FROM)) { return }     # np. dysk sieciowy chwilowo niedostępny — później
  $moved = 0; $changed = $false
  foreach ($q in @($script:doneQ.ToArray())) {
    try {
      $f = FindDoneSource $q
      if (-not $f) {
        $age = 0; try { $age = ([DateTime]::UtcNow - [DateTimeOffset]::Parse([string]$q.at, $INV).UtcDateTime).TotalMinutes } catch { $age = 99 }
        if ($age -ge 3) { Log "Gotowe: nie ma pliku $($q.name) z tego zlecenia (przeniesiony ręcznie albo zmieniony) — pomijam"; $script:doneQ.Remove($q); $changed = $true }
        continue
      }
      $root = (Get-Item -LiteralPath $DONE_FROM).FullName.TrimEnd('\')
      $sub = Split-Path -Parent (RelOf $f.FullName $DONE_FROM)
      $dir = if ($sub) { Join-Path $DONE_TO $sub } else { $DONE_TO }
      [void][IO.Directory]::CreateDirectory($dir)
      $dest = Join-Path $dir $f.Name
      if ((Test-Path -LiteralPath $dest) -or (Test-Path -LiteralPath ($dest + '_dat'))) {      # nic nie nadpisujemy
        $dest = Join-Path $dir ('{0}_{1}{2}' -f $f.BaseName, (Get-Date).ToString('yyyyMMdd-HHmmss'), $f.Extension)
      }
      $src = $f.FullName; $srcDir = $f.DirectoryName; $dat = $src + '_dat'; $datMoved = $false
      if (Test-Path -LiteralPath $dat) { Move-Item -LiteralPath $dat -Destination ($dest + '_dat'); $datMoved = $true }
      try { Move-Item -LiteralPath $src -Destination $dest }
      catch { if ($datMoved) { Move-Item -LiteralPath ($dest + '_dat') -Destination $dat }; throw }      # para .txt + .txt_dat zostaje razem
      $script:doneQ.Remove($q); $changed = $true; $moved++
      Log ("Gotowe: {0} -> {1}" -f $src, $dest)
      if ($srcDir.TrimEnd('\') -ine $root -and -not (Get-ChildItem -LiteralPath $srcDir -Force | Select-Object -First 1)) { Remove-Item -LiteralPath $srcDir -Force }
    } catch {
      $k = [string]$q.name
      if (-not $script:doneWarn.ContainsKey($k)) { $script:doneWarn[$k] = 1; Log "Gotowe: nie mogę przenieść $k ($($_.Exception.Message)) — próbuję dalej"
        try { $tray.ShowBalloonTip(5000, 'KUNA', "Nie mogę przenieść $k do folderu Gotowe (otwarty w programie?). Spróbuję ponownie.", 'Warning') } catch {} }
    }
  }
  if ($changed) { SaveDone }
  if ($moved) { try { $tray.ShowBalloonTip(3000, 'KUNA', "Do folderu Gotowe przeniesiono plików: $moved", 'Info') } catch {} }
}
# STOP kliknięty na stronie (nie w agencie): zlecenie, które tu trwało, zostało skończone
function DoneWatch {
  if (-not $DONE_TO) { return }
  $now = New-Object 'System.Collections.Generic.HashSet[string]'
  foreach ($j in @($script:jobs)) { if ($j.status -eq 'run') { [void]$now.Add([string]$j.id) } }
  foreach ($id in @($script:runIds)) {
    if ($now.Contains($id)) { continue }
    $d = GetDoc "${PFX}jobs" $id                                  # błąd sieci → wyjątek, spróbujemy przy następnym odczycie
    $last = if ($d -and $d.steps) { @($d.steps)[-1] } else { $null }
    if ($d -and -not $d.skipped -and $last -and [string]$last.st -eq $STATION -and ($d.status -eq 'done' -or [string]$d.station -ne $STATION)) { QueueDone $d ([string]$last.end) }
    [void]$script:runIds.Remove($id)
  }
  foreach ($id in $now) { [void]$script:runIds.Add($id) }
}

$PARK = '_KUNA_odlozone'
# wymuszona kolejność: program maszyny (Format 4, InfoCAM) otwiera pliki z osobnego folderu, w którym agent trzyma TYLKO bieżące zlecenie
# folder programu z jednym zleceniem — WYŁĄCZONE (decyzja 2026-12-02): operator widzi wszystkie pliki,
# a uruchomienie zlecenia poza kolejnością daje alarm u kierownika (Alarm / WhichJob)
$GATE = ''
if ($GATE -and ((($GATE + '\').StartsWith($WATCH.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) -or (($WATCH.TrimEnd('\') + '\').StartsWith($GATE + '\', [StringComparison]::OrdinalIgnoreCase)))) {
  Log "folder programu nie może być w folderze kolejki (ani odwrotnie) — wymuszanie kolejności wyłączone"; $GATE = ''
}
$GATE_SINCE = [DateTime]::MinValue
if ($GATE -and $cfg.gate.since) { try { $GATE_SINCE = [DateTime]::Parse([string]$cfg.gate.since, $INV) } catch {} }
$GATE_FILE = Join-Path $DATA ("gate-{0}{1}.txt" -f $STATION, $(if ($TEST) { '-test' } else { '' }))
function RelOf([string]$full, [string]$dir = $WATCH) {
  $root = (Get-Item -LiteralPath $dir).FullName.TrimEnd('\')
  if ($full.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) { $full.Substring($root.Length + 1) } else { [IO.Path]::GetFileName($full) }
}
$script:seen = New-Object 'System.Collections.Generic.HashSet[string]'
$script:pending = @{}            # ścieżka → kiedy pierwszy raz zauważona
$firstRun = -not (Test-Path -LiteralPath $SEEN_FILE)
if (-not $firstRun) { foreach ($l in [IO.File]::ReadAllLines($SEEN_FILE)) { if ($l) { [void]$script:seen.Add($l) } } }
$DIRS_FILE = Join-Path $DATA ("folders-{0}{1}.txt" -f $STATION, $(if ($TEST) { '-test' } else { '' }))
$script:dirs = New-Object 'System.Collections.Generic.HashSet[string]'
if (-not $firstRun -and (Test-Path -LiteralPath $DIRS_FILE)) { foreach ($l in [IO.File]::ReadAllLines($DIRS_FILE)) { if ($l) { [void]$script:dirs.Add($l) } } }
# Liczą się tylko zlecenia od 2026-12-02 (wyzerowanie kolejek): starsze pliki w folderze nigdy nie stają się zleceniem,
# także przy „importuj istniejące”. Plik skopiowany dziś ze starą datą zapisu ma nową datę utworzenia — też się liczy.
$SINCE = New-Object DateTime 2026, 12, 2
function IsOld($f) { $f.LastWriteTime -lt $SINCE -and $f.CreationTime -lt $SINCE }
function FileKey($f) { '{0}|{1}|{2}' -f $f.FullName.ToLower(), $f.Length, $f.LastWriteTimeUtc.Ticks }
function MarkSeen($f) { $k = FileKey $f; if ($script:seen.Add($k)) { Add-Content -LiteralPath $SEEN_FILE -Value $k -Encoding UTF8 } }
function ListTxt {
  # UWAGA: filtr *.txt w Windows łapie też .txt_dat — sprawdzamy rozszerzenie ręcznie
  # pomijamy folder _KUNA_odlozone (stare pliki zabrane z folderu programu maszyny)
  $out = New-Object System.Collections.ArrayList
  $had = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach ($tg in $TARGETS) {
    if (-not (Test-Path -LiteralPath $tg.watch)) { continue }
    $root = (Get-Item -LiteralPath $tg.watch).FullName
    foreach ($x in @(Get-ChildItem -LiteralPath $tg.watch -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $tg.exts -contains $_.Extension.ToLower() -and $_.FullName -notlike "*\$PARK\*" -and -not (InDone $_.FullName $root) })) {
      if ($had.Add($x.FullName)) { Add-Member -InputObject $x -NotePropertyName KunaTarget -NotePropertyValue $tg -Force; [void]$out.Add($x) }
    }
  }
  return , @($out)
}
# folder widziany pierwszy raz (instalacja albo świeżo dodany): to, co już w nim leży, nie jest nowym zleceniem
function InitFolders {
  foreach ($tg in $TARGETS) {
    $dk = $tg.watch.TrimEnd('\').ToLower()
    if ($script:dirs.Contains($dk) -or -not (Test-Path -LiteralPath $tg.watch)) { continue }
    $root = (Get-Item -LiteralPath $tg.watch).FullName.TrimEnd('\').ToLower() + '\'
    $knownBefore = @($script:seen | Where-Object { $_.StartsWith($root) } | Select-Object -First 1).Count -gt 0     # aktualizacja ze starszej wersji
    if (-not $knownBefore -and -not $cfg.importExisting) { foreach ($f in (ListTxt)) { if ($f.KunaTarget.watch -eq $tg.watch) { MarkSeen $f } } }
    [void]$script:dirs.Add($dk); Add-Content -LiteralPath $DIRS_FILE -Value $dk -Encoding UTF8
    Log "folder: $($tg.watch) -> $($tg.name)"
  }
}
if ($firstRun) { New-Item -ItemType File -Force -Path $SEEN_FILE | Out-Null; Remove-Item -LiteralPath $DIRS_FILE -Force -ErrorAction SilentlyContinue }
InitFolders

function ScanFolder {
  InitFolders
  $ready = New-Object System.Collections.ArrayList
  $now = Get-Date
  foreach ($f in (ListTxt)) {
    $k = FileKey $f
    if ($script:seen.Contains($k)) { continue }
    if (IsOld $f) { MarkSeen $f; continue }
    if (-not $script:pending.ContainsKey($k)) { $script:pending[$k] = $now; continue }   # poczekaj, aż plik się dopisze
    $age = ($now - $script:pending[$k]).TotalSeconds
    $needDat = $f.Extension -ieq '.txt'
    $hasDat = (-not $needDat) -or (Test-Path -LiteralPath ($f.FullName + '_dat'))
    if ($age -ge 4 -and ($hasDat -or $age -ge 25)) { [void]$ready.Add($f) }
  }
  if ($ready.Count -eq 0) { return }
  $jobs = @(ActiveJobs -All)
  $groups = [ordered]@{}
  foreach ($f in $ready) {
    # rozkrój panelówki (.txt z PR_TAGLI) czytamy w całości; inne pliki (np. programy CNC) tylko z nazwy
    $txt = ''; $dat = ''
    if ($f.Extension -ieq '.txt' -and $f.Length -lt 1MB) { $txt = ReadText $f.FullName; $dat = ReadText ($f.FullName + '_dat') }
    if ($txt -notmatch 'PR_TAGLI') { $txt = ''; $dat = '' }
    $p = ParsePattern $txt
    # bez numeru zlecenia: pliki z jednego folderu = jedno zlecenie
    $tg = $f.KunaTarget
    $key = if ($p.nord) { $p.nord } elseif ($f.DirectoryName -ne (Get-Item -LiteralPath $tg.watch).FullName) { 'dir:' + $f.DirectoryName } else { $f.FullName }
    $gk = $tg.station + '|' + $key
    if (-not $groups.Contains($gk)) { $groups[$gk] = New-Object System.Collections.ArrayList }
    [void]$groups[$gk].Add([pscustomobject]@{ f = $f; p = $p; txt = $txt; dat = $dat; key = $key; tg = $tg })
  }
  foreach ($gk in $groups.Keys) {
    $tg = $groups[$gk][0].tg; $key = $groups[$gk][0].key; $to = $tg.station
    # ten sam plik jest już w zleceniu tej maszyny (np. wysłał go agent rysownika, a ten sam folder pilnuje agent maszyny) → bez dubla
    $g = New-Object System.Collections.ArrayList
    foreach ($x in $groups[$gk]) {
      $mt = $x.f.LastWriteTimeUtc.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", $INV)
      $dup = @($jobs | Where-Object { $_.station -eq $to -and @($_.files | Where-Object { $_.name -eq $x.f.Name -and $_.mtime -eq $mt }).Count }).Count
      # plik wewnętrzny panelówki (zrobił go operator na maszynie) jest już zleceniem — także gdy potem zapisał go jeszcze raz
      $own = @($jobs | Where-Object { $_.internal -and @($_.files | Where-Object { $_.name -eq $x.f.Name -and (-not $_.folder -or $_.folder -eq $x.f.Directory.Name) }).Count }) | Select-Object -First 1
      if ($own -and -not $dup) {
        $fl = @(@($own.files) | ForEach-Object { if ($_.name -eq $x.f.Name) { [ordered]@{ name = $x.f.Name; folder = $x.f.Directory.Name; path = (RelOf $x.f.FullName $x.tg.watch); txt = $x.txt; dat = $x.dat; mtime = $mt } } else { $_ } })
        try { SetDoc "${PFX}jobs" $own.id ([ordered]@{ files = $fl }) -Merge } catch { Log "plik wewnętrzny: $($_.Exception.Message)" }
        $dup = 1
      }
      if ($dup) { MarkSeen $x.f; $script:pending.Remove((FileKey $x.f)) } else { [void]$g.Add($x) }
    }
    if (-not $g.Count) { continue }
    $filesNew = @($g | ForEach-Object { [ordered]@{ name = $_.f.Name; folder = $_.f.Directory.Name; path = (RelOf $_.f.FullName $_.tg.watch); txt = $_.txt; dat = $_.dat; mtime = $_.f.LastWriteTimeUtc.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", $INV) } })
    $p0 = $g[0].p
    # to samo zlecenie wciąż czeka w kolejce → dopisz pliki
    $same = $null
    if ($p0.nord) { $same = @($jobs | Where-Object { $_.station -eq $to -and $_.nord -eq $p0.nord -and $_.status -eq 'new' }) | Select-Object -First 1 }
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
        $doc = [ordered]@{ station = $to; route = @($to); status = 'new'; active = $true; order = (EpochMs); createdAt = (NowIso)
          by = "agent:$env:COMPUTERNAME"; steps = @(); ann = ''; title = $title; nord = $p0.nord; mater = $p0.mater; comm = $p0.comm
          exec = (ExecOf $p0.mater $g[0].f.Directory.Name); note = '' }
        foreach ($k in $sum.Keys) { $doc[$k] = $sum[$k] }
        SetDoc "${PFX}jobs" (NewId) $doc
        Log "nowe zlecenie $title ($($g.Count) plik(ów)) -> $($tg.name)"
        if ($to -ne $STATION) { try { $tray.ShowBalloonTip(4000, 'KUNA — wysłane', "$title → $($tg.name)", 'Info') } catch {} }
      }
      foreach ($x in $g) { MarkSeen $x.f; $script:pending.Remove((FileKey $x.f)) }
    } catch { Log "błąd zapisu zlecenia ${title}: $($_.Exception.Message)" }
  }
}

# ------------------------------------------------------------ wymuszona kolejność w programie maszyny
# Rysownik wysyła pliki do folderu kolejki ($WATCH). Agent kopiuje do folderu programu ($GATE) tylko pliki
# zlecenia, które trwa albo jest pierwsze w kolejce. Po STOP kopie znikają i pojawia się następne zlecenie.
# Obce pliki zleceń w folderze programu: nowe -> do kolejki (staną się zleceniem), stare -> $WATCH\_KUNA_odlozone.
function IsJobFile([string]$name) { $e = [IO.Path]::GetExtension($name).ToLower(); ($EXTS -contains $e) -or ($e -eq '.txt_dat') }
function GateWant($t) {
  $want = @{}
  if (-not $t) { return $want }
  $all = $null
  foreach ($f in @($t.files)) {
    if (-not $f -or -not $f.name) { continue }
    $rel = [string]$f.path
    if (-not $rel) {   # starsze zlecenia (bez ścieżki): szukamy po nazwie w folderze kolejki
      if ($null -eq $all) { $all = ListTxt }
      $hit = $all | Where-Object { $_.Name -eq [string]$f.name -and (-not $f.folder -or $_.Directory.Name -eq [string]$f.folder) } | Select-Object -First 1
      if ($hit) { $rel = RelOf $hit.FullName }
    }
    if ($rel -and (Test-Path -LiteralPath (Join-Path $WATCH $rel))) {
      $want[(Join-Path $GATE $rel)] = @{ src = (Join-Path $WATCH $rel) }
      if (Test-Path -LiteralPath (Join-Path $WATCH ($rel + '_dat'))) { $want[(Join-Path $GATE ($rel + '_dat'))] = @{ src = (Join-Path $WATCH ($rel + '_dat')) } }
    } elseif ($f.txt) {   # zlecenie wrzucone ręcznie na stronie: pliki odtwarzamy z bazy
      $sub = if ($f.folder) { Join-Path $GATE ([string]$f.folder) } else { $GATE }
      $want[(Join-Path $sub ([string]$f.name))] = @{ txt = [string]$f.txt }
      if ($f.dat) { $want[(Join-Path $sub ([string]$f.name + '_dat'))] = @{ txt = [string]$f.dat } }
    }
  }
  return $want
}
$script:gateJob = '#'; $script:gateErr = @{}
function GateErr([string]$k, [string]$m) { if (-not $script:gateErr.ContainsKey($k)) { $script:gateErr[$k] = 1; Log "folder programu: $m" } }
function GateSafe { if ($GATE) { try { GateSync } catch { GateErr 'sync' ("{0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) } } }
function GateSync {
  if (-not (Test-Path -LiteralPath $GATE)) { New-Item -ItemType Directory -Force -Path $GATE | Out-Null }
  $t = RunJob; if (-not $t) { $t = @(QueueJobs) | Select-Object -First 1 }
  $want = GateWant $t
  $placed = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  if (Test-Path -LiteralPath $GATE_FILE) { foreach ($l in [IO.File]::ReadAllLines($GATE_FILE)) { if ($l) { [void]$placed.Add($l) } } }
  $changed = $false
  # 1) nasze kopie, które już nie są potrzebne (zlecenie zrobione / przestawione)
  foreach ($p in @($placed)) {
    if ($want.ContainsKey($p)) { continue }
    try {
      if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
      [void]$placed.Remove($p); $changed = $true
      $d = Split-Path -Parent $p
      if ($d.TrimEnd('\') -ne $GATE -and (Test-Path -LiteralPath $d) -and -not (Get-ChildItem -LiteralPath $d -Force | Select-Object -First 1)) { Remove-Item -LiteralPath $d -Force }
    } catch { GateErr "del|$p" "nie mogę usunąć $p (otwarty w programie?)" }
  }
  # 2) obce pliki zleceń w folderze programu — operator nie może mieć wyboru
  foreach ($x in @(Get-ChildItem -LiteralPath $GATE -Recurse -File -ErrorAction SilentlyContinue)) {
    if ($want.ContainsKey($x.FullName) -or $placed.Contains($x.FullName) -or -not (IsJobFile $x.Name)) { continue }
    if (((Get-Date) - $x.LastWriteTime).TotalSeconds -lt 5) { continue }   # jeszcze się zapisuje
    $rel = $x.FullName.Substring($GATE.Length + 1)
    $isNew = $x.LastWriteTime -gt $GATE_SINCE
    $dest = Join-Path $(if ($isNew) { $WATCH } else { Join-Path $WATCH $PARK }) $rel
    if (Test-Path -LiteralPath $dest) { $dest = Join-Path (Split-Path -Parent $dest) ('{0}_{1}{2}' -f [IO.Path]::GetFileNameWithoutExtension($dest), (Get-Date).ToString('HHmmss'), [IO.Path]::GetExtension($dest)) }
    try {
      New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
      Move-Item -LiteralPath $x.FullName -Destination $dest
      Log ("folder programu: {0} -> {1}" -f $rel, $(if ($isNew) { 'do kolejki' } else { $PARK }))
      if ($isNew) { $tray.ShowBalloonTip(5000, 'KUNA', "Plik $($x.Name) trafił prosto do programu maszyny — przeniesiony do kolejki.", 'Info') }
    } catch { GateErr "mv|$($x.FullName)" "nie mogę przenieść $($x.FullName)" }
  }
  # 3) pliki bieżącego zlecenia
  foreach ($p in @($want.Keys)) {
    if (Test-Path -LiteralPath $p) { if ($placed.Add($p)) { $changed = $true }; continue }
    try {
      New-Item -ItemType Directory -Force -Path (Split-Path -Parent $p) | Out-Null
      $w = $want[$p]
      if ($w.src) { Copy-Item -LiteralPath $w.src -Destination $p } else { [IO.File]::WriteAllText($p, [string]$w.txt, $ENC1250) }
      [void]$placed.Add($p); $changed = $true
    } catch { GateErr "cp|$p" "nie mogę skopiować $p ($($_.Exception.Message))" }
  }
  if ($changed) { [IO.File]::WriteAllLines($GATE_FILE, [string[]]@($placed)) }
  $tid = if ($t) { [string]$t.id } else { '' }
  if ($tid -ne $script:gateJob) { $script:gateJob = $tid; Log ("folder programu: " + $(if ($t) { "$($t.title) ($($want.Count) plik(ów))" } else { 'pusto — brak zleceń' })) }
}

# ------------------------------------------------------------ stan
$script:stDoc = $null; $script:users = @(); $script:jobs = @(); $script:online = $false
$script:operator = [string]$cfg.operator
$script:popup = $null; $script:busy = $false
$script:defcon = $false; $script:stList = @(); $script:prev = $null; $script:selJob = ''
$script:lastHook = [DateTime]::MinValue; $script:learn = $null; $script:pnames = @{}

# --- config.json: zapis zmian (operator, nauczone przyciski programu)
function SetCfg([string]$name, $val) { $cfg | Add-Member -NotePropertyName $name -NotePropertyValue $val -Force }
function SaveCfg { try { [IO.File]::WriteAllText($Config, ($cfg | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false))) } catch { Log "config: $($_.Exception.Message)" } }
# Start/Stop z programu maszyny: włączone w instalatorze i nauczony przycisk PLAY
function HookWanted { [bool]($cfg.hook -and $cfg.hook.on) }
function Hooked { [bool]((HookWanted) -and $cfg.hook.play) }
function ProgName { if ($cfg.hook -and $cfg.hook.prog) { [string]$cfg.hook.prog } else { 'programie maszyny' } }

function OperatorsFor([string]$kind) {
  @($script:users | Where-Object { $_.kuna -and $_.kuna.on -and $_.kuna.role -eq $kind } | Sort-Object { if ($_.name) { $_.name } else { $_.login } })
}
function NameOf([string]$id) { $u = $script:users | Where-Object { $_.id -eq $id } | Select-Object -First 1; if ($u) { if ($u.name) { $u.name } else { $u.login } } else { $id } }
function RunJob { $script:jobs | Where-Object { $_.status -eq 'run' } | Select-Object -First 1 }
function QueueJobs { @($script:jobs | Where-Object { $_.status -eq 'new' } | Sort-Object { $o = @($_.order)[0]; if ($o -is [string] -or $null -eq $o) { 0 } else { [double]$o } }) }

function Heartbeat([switch]$Off) {
  try {
    SetDoc "${PFX}stations" $STATION ([ordered]@{ seenAt = $(if ($Off) { '' } else { NowIso }); host = $env:COMPUTERNAME; agentVer = $VER; watch = $WATCHES; operator = $script:operator
        hook = (Hooked); prog = $(if (HookWanted) { [string]$cfg.hook.prog } else { '' }); hookProc = $(if (Hooked) { [string]$cfg.hook.play.proc } else { '' }); gate = [bool]$GATE; gateOut = $GATE }) -Merge
    $script:online = $true
  } catch { $script:online = $false; Log "heartbeat: $($_.Exception.Message)" }
}
function EnsureStation {
  try {
    $script:stDoc = GetDoc "${PFX}stations" $STATION
    if (-not $script:stDoc) {
      $kind = if ($cfg.kind) { [string]$cfg.kind } elseif ($STATION -match '^(cad|panel|cnc|lak)') { $Matches[1] } else { 'panel' }
      SetDoc "${PFX}stations" $STATION ([ordered]@{ name = $(if ($cfg.name) { [string]$cfg.name } else { $STATION }); kind = $kind; order = [long]$(if ($kind -eq 'boss') { 0 } else { 9 }); service = @{} })
      $script:stDoc = GetDoc "${PFX}stations" $STATION
    }
  } catch { Log "stanowisko: $($_.Exception.Message)" }
}
function Kind { if ($script:stDoc -and $script:stDoc.kind) { [string]$script:stDoc.kind } elseif ($cfg.kind) { [string]$cfg.kind } else { 'panel' } }
function StName { if ($script:stDoc -and $script:stDoc.name) { [string]$script:stDoc.name } else { $STATION } }

function StartJob($j) {
  if (RunJob) { return }
  SetDoc "${PFX}jobs" $j.id ([ordered]@{ status = 'run'; startedAt = (NowIso); operator = $script:operator; ann = $STATION }) -Merge
  $script:lastMark = Get-Date
  Log "PLAY $($j.title) ($script:operator)"
}
# ------------------------------------------------------------ które zlecenie naprawdę ruszyło (PLAY z programu maszyny)
# 1) tytuł okna programu (np. „Format 4 - 02307.txt”) zawiera nazwę pliku albo numer zlecenia,
# 2) plik z kolejki otwarty niedawno w programie (Windows zapisuje go w „Ostatnich” — %APPDATA%\Microsoft\Windows\Recent).
# Nie da się rozpoznać → zakładamy pierwsze z kolejki (bez alarmu).
$script:lastMark = (Get-Date).AddHours(-3); $script:playTitle = ''
function JobFileNames($j) { @(@($j.files) | Where-Object { $_ -and $_.name -and ([string]$_.name) -notmatch '_dat$' } | ForEach-Object { [string]$_.name }) }
function WhichJob($q) {
  $title = [string]$script:playTitle
  Log ("PLAY z programu — tytuł okna: '{0}'" -f $title)
  if ($title) {
    foreach ($j in $q) { foreach ($n in (JobFileNames $j)) { $b = [IO.Path]::GetFileNameWithoutExtension($n); if ($b.Length -ge 3 -and $title.IndexOf($b, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return @{ job = $j; how = 'tytuł okna programu'; file = $n } } } }
    foreach ($j in $q) { $nr = (([string]$j.nord) -split '\\')[0]; if ($nr.Length -ge 5 -and $title.Contains($nr)) { return @{ job = $j; how = 'tytuł okna programu'; file = '' } } }
  }
  try {
    $rec = [Environment]::GetFolderPath('Recent')
    $lnks = @(Get-ChildItem -LiteralPath $rec -Filter '*.lnk' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $script:lastMark } | Sort-Object LastWriteTime -Descending | Select-Object -First 30)
    foreach ($l in $lnks) {
      $nm = [IO.Path]::GetFileNameWithoutExtension($l.Name)
      foreach ($j in $q) { foreach ($n in (JobFileNames $j)) { if ($nm -ieq $n -or $nm -ieq [IO.Path]::GetFileNameWithoutExtension($n)) { Log "PLAY z programu — ostatnio otwarty plik: $nm"; return @{ job = $j; how = 'ostatnio otwarty plik'; file = $n } } } }
    }
  } catch {}
  return $null
}
# ------------------------------------------------------------ plik wewnętrzny panelówki
# Operator może sam zrobić plik w programie maszyny (zapisuje go w tym samym folderze sieciowym co rysownik) i od razu go wykonać.
# Rozpoznanie: zapis w programie dodaje plik do „Ostatnich” Windows (Recent) — skrót powstaje razem z plikiem.
# Plik rysownika otwierany na maszynie ma skrót dużo późniejszy niż swoje utworzenie, a jego zlecenie jest w KUNA wcześniej.
# Takie zlecenie dostaje znacznik internal (plik wewnętrzny panelówki): stoi na początku kolejki, PLAY bez alarmu.
$script:wsh = $null; $script:ownSeen = New-Object 'System.Collections.Generic.HashSet[string]'
function LnkTarget([string]$p) { try { if (-not $script:wsh) { $script:wsh = New-Object -ComObject WScript.Shell }; [string]$script:wsh.CreateShortcut($p).TargetPath } catch { '' } }
function JobFileRec($fi) {
  $txt = ''; $dat = ''
  if ($fi.Extension -ieq '.txt' -and $fi.Length -lt 1MB) { $txt = ReadText $fi.FullName; $dat = ReadText ($fi.FullName + '_dat') }
  if ($txt -notmatch 'PR_TAGLI') { $txt = ''; $dat = '' }
  [ordered]@{ name = $fi.Name; folder = $fi.Directory.Name; path = $fi.FullName; txt = $txt; dat = $dat; mtime = $fi.LastWriteTimeUtc.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", $INV) }
}
function FrontOrder { $q = @(QueueJobs); if ($q.Count) { (OrderOf $q[0]) - 1000 } else { [double](EpochMs) } }
function NewInternalJob($rec, [string]$status, [string]$how) {
  $p = ParsePattern ([string]$rec.txt)
  $title = if ($p.nord) { ($p.nord -split '\\')[0] } elseif ($p.name) { $p.name } else { [IO.Path]::GetFileNameWithoutExtension([string]$rec.name) }
  $doc = [ordered]@{ station = $STATION; route = @($STATION); status = $status; active = $true; order = (FrontOrder); createdAt = (NowIso)
    by = "agent:$env:COMPUTERNAME"; steps = @(); ann = $STATION; title = $title; nord = $p.nord; mater = $p.mater; comm = $p.comm
    exec = (ExecOf $p.mater ([string]$rec.folder)); note = ''; files = @($rec); sheets = [long]$p.n; parts = [long]($p.parts * $p.n); thick = [double]$p.thick; due = (DueOf ([string]$rec.dat))
    internal = $true; internalBy = $script:operator; internalAt = (NowIso); internalHow = $how }
  if ($status -eq 'run') { $doc.startedAt = (NowIso); $doc.operator = $script:operator }
  $id = NewId; SetDoc "${PFX}jobs" $id $doc
  Log "plik wewnętrzny panelówki: $title ($how)"
  return $id
}
# co kilka sekund: nowe skróty w „Ostatnich” do plików zleceń, zrobione w chwili utworzenia pliku
function OwnScan {
  if ($isCad -or (Kind) -ne 'panel' -or -not $script:online) { return }
  $rec = [Environment]::GetFolderPath('Recent'); $now = Get-Date
  foreach ($l in @(Get-ChildItem -LiteralPath $rec -Filter '*.lnk' -ErrorAction SilentlyContinue | Where-Object { ($now - $_.CreationTime).TotalSeconds -lt 180 })) {
    $nm = [IO.Path]::GetFileNameWithoutExtension($l.Name)
    if (-not ($EXTS -contains [IO.Path]::GetExtension($nm).ToLower())) { continue }
    $ck = $l.FullName + '|' + $l.CreationTimeUtc.Ticks; if ($script:ownSeen.Contains($ck)) { continue }
    $t = LnkTarget $l.FullName
    if (-not $t -or -not (Test-Path -LiteralPath $t)) { continue }                   # plik jeszcze się zapisuje — spróbujemy za chwilę
    $fi = Get-Item -LiteralPath $t
    if (((Get-Date) - $fi.LastWriteTime).TotalSeconds -lt 3) { continue }
    [void]$script:ownSeen.Add($ck)
    if ([Math]::Abs(($fi.CreationTime - $l.CreationTime).TotalSeconds) -gt 120) { continue }   # stary plik (np. od rysownika) tylko otwarty na maszynie
    $all = @(ActiveJobs -All)
    $known = @($all | Where-Object { @($_.files | Where-Object { $_.name -eq $fi.Name -and (-not $_.folder -or $_.folder -eq $fi.Directory.Name) }).Count }) | Select-Object -First 1
    if ($known) {
      # zlecenie już jest (agent rysownika był szybszy) — jeśli powstało po zapisie pliku na maszynie, to też plik wewnętrzny
      $ca = try { [DateTime]::Parse([string]$known.createdAt, $INV, [Globalization.DateTimeStyles]::AdjustToUniversal) } catch { [DateTime]::MinValue }
      if (-not $known.internal -and $ca -ge $l.CreationTime.ToUniversalTime().AddSeconds(-5)) {
        try { SetDoc "${PFX}jobs" $known.id ([ordered]@{ internal = $true; internalBy = $script:operator; internalAt = (NowIso); internalHow = 'zapis w programie maszyny'; order = (FrontOrder) }) -Merge; Log "plik wewnętrzny panelówki (oznaczone zlecenie): $($known.title)" } catch { Log "plik wewnętrzny: $($_.Exception.Message)" }
      }
      continue
    }
    try { [void](NewInternalJob (JobFileRec $fi) 'new' 'zapis w programie maszyny'); $script:jobs = @(ActiveJobs); $tray.ShowBalloonTip(5000, 'KUNA', "Plik wewnętrzny panelówki: $($fi.Name) — dodany na początek kolejki.", 'Info') } catch { Log "plik wewnętrzny: $($_.Exception.Message)" }
  }
}
# PLAY pliku spoza kolejki (tytuł okna pokazuje plik, którego KUNA nie zna) → pytanie, czy to plik wewnętrzny panelówki
function TitleFile {
  $title = [string]$script:playTitle; if (-not $title) { return '' }
  foreach ($e in $EXTS) { $m = [regex]::Match($title, '([^\\/:*?"<>|\[\]]+' + [regex]::Escape($e) + ')(?![a-z0-9_])', 'IgnoreCase'); if ($m.Success) { $v = $m.Groups[1].Value; if ($v -match '^.* - (.+)$') { $v = $Matches[1] }; return $v.Trim() } }      # „Format 4 - nazwa-pliku.txt” → nazwa-pliku.txt
  return ''
}
function Alarm($exp, $got, [string]$how, [string]$file) {
  Log "ALARM: $($got.title) zamiast $($exp.title) ($how)"
  try { SetDoc "${PFX}alerts" (NewId) ([ordered]@{ at = (NowIso); station = $STATION; stName = (StName); op = $script:operator; expId = [string]$exp.id; expTitle = [string]$exp.title
      gotId = [string]$got.id; gotTitle = [string]$got.title; file = $file; how = $how; seen = $false }) } catch { Log "alarm: $($_.Exception.Message)" }
  $tray.ShowBalloonTip(8000, 'KUNA — poza kolejnością!', "Uruchomiono $($got.title), a pierwsze w kolejce jest $($exp.title). Kierownik dostał alarm.", 'Warning')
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
  [void]$script:runIds.Remove([string]$j.id)
  QueueDone $j $now
}
function SaveOperator { SetCfg 'operator' $script:operator; SaveCfg }
function OrderOf($j) { $o = @($j.order)[0]; if ($o -is [string] -or $null -eq $o) { 0.0 } else { [double]$o } }

# ------------------------------------------------------------ przyciski programu maszyny (globalny podgląd myszy i klawiszy F)
# Hak działa w osobnym wątku C# (nie blokuje go sieć ani okienka) i tylko zapisuje kliknięcia do kolejki;
# agent co 150 ms sprawdza, czy kliknięto nauczony PLAY / STOP. Kliknięcia nie są nigdzie wysyłane ani zapisywane.
$HOOK_CS = @'
using System;
using System.Text;
using System.Threading;
using System.Diagnostics;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
public class KunaHook {
  public class Ev { public int Kind, X, Y, Pid, Vk, RL, RT, RR, RB, CL, CT, CR, CB; public bool IsRoot; public string Cls, RCls, Title; }
  static ConcurrentQueue<Ev> Q = new ConcurrentQueue<Ev>();
  delegate IntPtr HookProc(int n, IntPtr w, IntPtr l);
  static HookProc mp = new HookProc(MouseCb), kp = new HookProc(KeyCb);
  static IntPtr mh = IntPtr.Zero, kh = IntPtr.Zero;
  static Thread th;
  static int own = Process.GetCurrentProcess().Id;
  [StructLayout(LayoutKind.Sequential)] struct POINT { public int x, y; }
  [StructLayout(LayoutKind.Sequential)] struct MSLL { public POINT pt; public uint data, flags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] struct KBLL { public uint vk, scan, flags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public POINT pt; }
  [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
  [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int n, IntPtr w, IntPtr l);
  [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string n);
  [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
  [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out int pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  public static bool Running { get { return mh != IntPtr.Zero; } }
  public static void Start() {
    if (th != null) return;
    th = new Thread(delegate () {
      IntPtr mod = GetModuleHandle(null);
      mh = SetWindowsHookEx(14, mp, mod, 0);   // WH_MOUSE_LL
      kh = SetWindowsHookEx(13, kp, mod, 0);   // WH_KEYBOARD_LL
      MSG m; while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) { }
    });
    th.IsBackground = true; th.Start();
  }
  public static Ev Next() { Ev e; return Q.TryDequeue(out e) ? e : null; }
  public static void Clear() { Ev e; while (Q.TryDequeue(out e)) { } }
  static IntPtr MouseCb(int n, IntPtr w, IntPtr l) {
    if (n >= 0 && (int)w == 0x0201) {   // WM_LBUTTONDOWN
      try { MSLL m = (MSLL)Marshal.PtrToStructure(l, typeof(MSLL)); Ev e = Describe(WindowFromPoint(m.pt)); if (e != null) { e.Kind = 1; e.X = m.pt.x; e.Y = m.pt.y; if (Q.Count < 200) Q.Enqueue(e); } } catch { }
    }
    return CallNextHookEx(mh, n, w, l);
  }
  static IntPtr KeyCb(int n, IntPtr w, IntPtr l) {
    if (n >= 0 && ((int)w == 0x0100 || (int)w == 0x0104)) {   // WM_KEYDOWN / WM_SYSKEYDOWN — tylko klawisze F1–F24
      try { KBLL k = (KBLL)Marshal.PtrToStructure(l, typeof(KBLL)); if (k.vk >= 0x70 && k.vk <= 0x87) { Ev e = Describe(GetForegroundWindow()); if (e != null) { e.Kind = 2; e.Vk = (int)k.vk; if (Q.Count < 200) Q.Enqueue(e); } } } catch { }
    }
    return CallNextHookEx(kh, n, w, l);
  }
  static Ev Describe(IntPtr h) {
    if (h == IntPtr.Zero) return null;
    IntPtr root = GetAncestor(h, 2); if (root == IntPtr.Zero) root = h;
    int pid; GetWindowThreadProcessId(root, out pid);
    if (pid == own) return null;
    Ev e = new Ev(); e.Pid = pid; e.IsRoot = (root == h);
    RECT r; GetWindowRect(root, out r); e.RL = r.L; e.RT = r.T; e.RR = r.R; e.RB = r.B;
    RECT c; GetWindowRect(h, out c); e.CL = c.L; e.CT = c.T; e.CR = c.R; e.CB = c.B;
    StringBuilder sb = new StringBuilder(256); GetClassName(h, sb, 256); e.Cls = sb.ToString();
    sb = new StringBuilder(256); GetClassName(root, sb, 256); e.RCls = sb.ToString();
    sb = new StringBuilder(256); GetWindowText(root, sb, 256); e.Title = sb.ToString();
    return e;
  }
}
'@
function EnsureHook {
  if (-not ('KunaHook' -as [type])) { Add-Type -TypeDefinition $HOOK_CS -Language CSharp }
  [KunaHook]::Start()
}
$SKIP_PROCS = @('explorer', 'shellexperiencehost', 'startmenuexperiencehost', 'searchui', 'searchapp', 'searchhost', 'taskmgr', 'textinputhost', 'lockapp')
function ProcName([int]$id) {
  if (-not $script:pnames.ContainsKey($id)) { $n = ''; try { $n = [Diagnostics.Process]::GetProcessById($id).ProcessName } catch {}; $script:pnames[$id] = $n }
  [string]$script:pnames[$id]
}
# z kliknięcia → opis przycisku: proces + strefa względem okna programu (przycisk Windows albo kwadrat 36 px wokół kliknięcia)
function BtnFromEv($e) {
  $proc = ProcName $e.Pid
  if ($e.Kind -eq 2) { return [pscustomobject]@{ proc = $proc; key = [int]$e.Vk; rcls = [string]$e.RCls; title = [string]$e.Title } }
  $rx = $e.X - $e.RL; $ry = $e.Y - $e.RT; $cw = $e.CR - $e.CL; $ch = $e.CB - $e.CT
  $z = if (-not $e.IsRoot -and $cw -ge 8 -and $ch -ge 8 -and $cw -le 400 -and $ch -le 200) { @(($e.CL - $e.RL), ($e.CT - $e.RT), ($e.CR - $e.RL), ($e.CB - $e.RT)) } else { @(($rx - 18), ($ry - 18), ($rx + 18), ($ry + 18)) }
  [pscustomobject]@{ proc = $proc; key = 0; w = ($e.RR - $e.RL); h = ($e.RB - $e.RT); zone = $z; x = $rx; y = $ry; cls = [string]$e.Cls; rcls = [string]$e.RCls; title = [string]$e.Title }
}
# czy kliknięcie trafiło w nauczony przycisk (okno innej wielkości: sprawdzamy też odległość od prawej/dolnej krawędzi)
function BtnMatch($e, $b) {
  if (-not $b -or -not $b.proc) { return $false }
  if ((ProcName $e.Pid) -ne [string]$b.proc) { return $false }
  if ($b.rcls -and [string]$e.RCls -ne [string]$b.rcls) { return $false }   # to samo okno programu (nie np. okienko dialogowe)
  if ([int]$b.key) { return ($e.Kind -eq 2 -and $e.Vk -eq [int]$b.key) }
  if ($e.Kind -ne 1) { return $false }
  $W = $e.RR - $e.RL; $H = $e.RB - $e.RT; $rx = $e.X - $e.RL; $ry = $e.Y - $e.RT
  $xs = @($rx); if ($W -ne [int]$b.w) { $xs += ($rx - $W + [int]$b.w) }
  $ys = @($ry); if ($H -ne [int]$b.h) { $ys += ($ry - $H + [int]$b.h) }
  $z = @($b.zone | ForEach-Object { [int]$_ }); $t = 4
  foreach ($x in $xs) { foreach ($y in $ys) { if ($x -ge $z[0] - $t -and $x -le $z[2] + $t -and $y -ge $z[1] - $t -and $y -le $z[3] + $t) { return $true } } }
  return $false
}
function BtnText($b) {
  if (-not $b) { return '—' }
  if ([int]$b.key) { return ('{0} · klawisz F{1}' -f $b.proc, ([int]$b.key - 0x6F)) }
  return ('{0} · miejsce {1},{2}' -f $b.proc, $b.x, $b.y)
}

# ------------------------------------------------------------ wygląd
$FONT = 'Segoe UI'
$cGreen = [Drawing.Color]::FromArgb(56, 161, 105); $cRed = [Drawing.Color]::FromArgb(229, 62, 62)
$cDark = [Drawing.Color]::FromArgb(26, 32, 44); $cGray = [Drawing.Color]::FromArgb(74, 85, 104); $cAccent = [Drawing.Color]::FromArgb(221, 107, 32)
$bossImg = $null; $bossPath = Join-Path $PSScriptRoot 'szef.png'
if (Test-Path -LiteralPath $bossPath) { $bossImg = [Drawing.Image]::FromFile($bossPath) }

[System.Windows.Forms.Application]::EnableVisualStyles()
EnsureStation
$isBossPc = (Kind) -eq 'boss'
# bez okienka (tylko ikona przy zegarze): rysownik CAD, komputer kierownika, tryb „heartbeat”
$isCad = ((Kind) -eq 'cad') -or ($cfg.mode -eq 'heartbeat') -or $isBossPc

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
# zamiast naszego Play: podpowiedź, że start i stop są w programie maszyny
$lblHook = New-Object Windows.Forms.Label; $lblHook.Location = $btn.Location; $lblHook.Size = $btn.Size; $lblHook.TextAlign = 'MiddleCenter'
$lblHook.Font = New-Object Drawing.Font($FONT, 10, [Drawing.FontStyle]::Bold); $lblHook.BorderStyle = 'FixedSingle'; $lblHook.Visible = $false
# DEFCON: lista kolejki + ▲▼ (tylko gdy kierownik zdjął blokadę)
$H_NORMAL = 236; $H_DEFCON = 396
$lblDef = New-Object Windows.Forms.Label; $lblDef.Location = New-Object Drawing.Point(12, 196); $lblDef.Size = New-Object Drawing.Size(372, 20)
$lblDef.Font = New-Object Drawing.Font($FONT, 9, [Drawing.FontStyle]::Bold); $lblDef.ForeColor = $cRed; $lblDef.Text = '⚠ DEFCON 1 — sam ustalasz kolejność: zaznacz i przesuń ▲▼'
$lst = New-Object Windows.Forms.ListBox; $lst.Location = New-Object Drawing.Point(12, 218); $lst.Size = New-Object Drawing.Size(300, 132); $lst.Font = New-Object Drawing.Font($FONT, 10)
$lst.IntegralHeight = $false
$bUp = New-Object Windows.Forms.Button; $bUp.Text = '▲'; $bUp.Location = New-Object Drawing.Point(318, 218); $bUp.Size = New-Object Drawing.Size(66, 62); $bUp.Font = New-Object Drawing.Font($FONT, 16, [Drawing.FontStyle]::Bold)
$bDn = New-Object Windows.Forms.Button; $bDn.Text = '▼'; $bDn.Location = New-Object Drawing.Point(318, 288); $bDn.Size = New-Object Drawing.Size(66, 62); $bDn.Font = $bUp.Font
foreach ($c in @($lblDef, $lst, $bUp, $bDn)) { $c.Visible = $false }
$form.Controls.AddRange(@($top, $lblOp, $cmbOp, $lblJob, $lblInfo, $btn, $lblHook, $lblTimer, $lblDef, $lst, $bUp, $bDn))

# --- ikona w zasobniku
$tray = New-Object Windows.Forms.NotifyIcon
$bmp = New-Object Drawing.Bitmap 32, 32; $gr = [Drawing.Graphics]::FromImage($bmp); $gr.Clear([Drawing.Color]::FromArgb(49, 130, 206))
$gr.DrawString('K', (New-Object Drawing.Font($FONT, 17, [Drawing.FontStyle]::Bold)), [Drawing.Brushes]::White, 4, 1); $gr.Dispose()
$tray.Icon = [Drawing.Icon]::FromHandle($bmp.GetHicon()); $form.Icon = $tray.Icon
$tray.Text = 'KUNA'; $tray.Visible = $true
$menu = New-Object Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('Pokaż okienko', $null, { $form.Show(); $form.WindowState = 'Normal'; $form.Activate() })
$miTop = New-Object Windows.Forms.ToolStripMenuItem('Zawsze na wierzchu'); $miTop.Checked = $true
$miTop.add_Click({ $miTop.Checked = -not $miTop.Checked; $form.TopMost = $miTop.Checked }); [void]$menu.Items.Add($miTop)
[void]$menu.Items.Add('Otwórz Kuna w przeglądarce', $null, { Start-Process $WEB })
$miLearn = New-Object Windows.Forms.ToolStripMenuItem('Naucz przyciski PLAY / STOP programu maszyny…')
$miLearn.add_Click({ try { LearnStart } catch { Log ("nauka: {0}" -f $_.Exception.Message) } }); [void]$menu.Items.Add($miLearn)
$miHookOff = New-Object Windows.Forms.ToolStripMenuItem('Wyłącz start/stop z programu (wróć do ▶ Play w okienku)')
$miHookOff.add_Click({ try { if ($cfg.hook) { $cfg.hook.on = $false; SaveCfg; Heartbeat; Refresh-UI } } catch {} }); [void]$menu.Items.Add($miHookOff)
[void]$menu.Items.Add('Pokaż szefa (test)', $null, { ShowBoss $null })
$menu.add_Opening({ $miHookOff.Visible = (HookWanted) })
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
  if (Hooked) {
    # start idzie z programu maszyny — zamiast naszego PLAY podpowiedź
    $bp.Visible = $false; $bl.Text = 'OK'
    $hint = New-Object Windows.Forms.Label; $hint.Text = "Naciśnij ▶ PLAY w $(ProgName)"; $hint.Font = New-Object Drawing.Font($FONT, 12.5, [Drawing.FontStyle]::Bold)
    $hint.ForeColor = $cGreen; $hint.BackColor = $say.BackColor; $hint.Location = New-Object Drawing.Point(48, 150); $hint.Size = New-Object Drawing.Size(325, 26)
    $bl.Location = New-Object Drawing.Point(48, 182); $bl.Size = New-Object Drawing.Size(120, 40)
    $bub.Controls.Add($hint)
  }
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
  $hk = Hooked
  $btn.Visible = -not $hk; $lblHook.Visible = $hk
  if ($hk) {
    $lblHook.Text = if ($run) { "■ STOP: przycisk w $(ProgName)" } elseif ($q.Count) { "▶ START: PLAY w $(ProgName)" } else { "start i stop: w $(ProgName)" }
    $lblHook.BackColor = if ($run) { [Drawing.Color]::FromArgb(255, 245, 245) } elseif ($q.Count) { [Drawing.Color]::FromArgb(240, 255, 244) } else { [Drawing.Color]::FromArgb(247, 250, 252) }
    $lblHook.ForeColor = if ($run) { $cRed } elseif ($q.Count) { $cGreen } else { $cGray }
  }
  # DEFCON: operator sam ustala kolejność
  $def = $script:defcon -and $q.Count -gt 1
  foreach ($c in @($lblDef, $lst, $bUp, $bDn)) { $c.Visible = $def }
  $wantH = if ($def) { $H_DEFCON } else { $H_NORMAL }
  if ($form.Height -ne $wantH) { $form.Height = $wantH; $form.Top = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea.Bottom - $wantH - 12 }
  if ($def) {
    $items = @(for ($i = 0; $i -lt $q.Count; $i++) { ('{0}. {1}   {2} · {3} płyt' -f ($i + 1), $q[$i].title, $q[$i].exec, $q[$i].sheets) })
    $have = @($lst.Items | ForEach-Object { [string]$_ })
    if (($items -join '|') -ne ($have -join '|')) {
      $lst.BeginUpdate(); $lst.Items.Clear(); [void]$lst.Items.AddRange([object[]]$items); $lst.EndUpdate()
      for ($i = 0; $i -lt $q.Count; $i++) { if ($q[$i].id -eq $script:selJob) { $lst.SelectedIndex = $i } }
    }
  }
  if ($run) {
    $lblJob.Text = [string]$run.title
    $lblInfo.Text = ('{0} · {1} {2} · {3} płyt' -f $(if ($run.operator) { NameOf $run.operator } else { 'kto pracuje? wybierz wyżej' }), $run.exec, $run.comm, $run.sheets)
    $btn.Text = '■  STOP'; $btn.BackColor = $cRed; $btn.Enabled = $true
    $cmbOp.Enabled = -not $run.operator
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
  # praca ruszyła z programu maszyny, zanim ktoś się wybrał → dopisz operatora
  $r = RunJob
  if ($r -and -not $r.operator -and $script:operator) { try { SetDoc "${PFX}jobs" $r.id ([ordered]@{ operator = $script:operator }) -Merge; $script:jobs = @(ActiveJobs); Refresh-UI } catch {} }
}
# -Auto = sygnał z programu maszyny: bez okienek z pytaniami (nie zasłaniamy programu), najwyżej dymek
function NetErr([string]$m, [switch]$Auto) {
  Log "zapis: $m"
  if ($Auto) { $tray.ShowBalloonTip(6000, 'KUNA — brak zapisu', "Nie udało się zapisać (sieć?): $m", 'Warning') }
  else { [Windows.Forms.MessageBox]::Show($form, "Nie udało się zapisać (sieć?): $m", 'KUNA') | Out-Null }
}
function DoPlay([switch]$Auto) {
  if ($script:busy) { return }
  $ops = @(OperatorsFor (Kind))
  if ($ops.Count -and -not $script:operator -and -not $Auto) {
    [Windows.Forms.MessageBox]::Show($form, 'Najpierw wybierz, kto pracuje na maszynie.', 'KUNA', 'OK', 'Information') | Out-Null
    $form.Show(); $cmbOp.Focus(); $cmbOp.DroppedDown = $true; return
  }
  $script:busy = $true
  try {
    $script:jobs = @(ActiveJobs); $q = @(QueueJobs)
    if (-not (RunJob) -and $q.Count) {
      $pick = $q[0]; $m = $null
      if ($Auto) { $m = WhichJob $q; if ($m) { $pick = $m.job } }
      $tf = if ($Auto -and -not $m -and (Kind) -eq 'panel') { TitleFile } else { '' }
      if ($tf -and -not @($q | Where-Object { @(JobFileNames $_) -contains $tf }).Count) {
        $ans = [Windows.Forms.MessageBox]::Show($form, ("Ruszył plik {0}, którego nie ma w kolejce KUNA.`n`nCzy to plik wewnętrzny panelówki (zrobiony przez operatora na maszynie)?`n`nTak — zlecenie dostanie znacznik: plik wewnętrzny panelówki.`nNie — KUNA przyjmie, że to pierwsze zlecenie z kolejki." -f $tf), 'KUNA — plik spoza kolejki', 'YesNo', 'Question')
        if ($ans -eq 'Yes') {
          [void](NewInternalJob ([ordered]@{ name = $tf; folder = ''; path = ''; txt = ''; dat = ''; mtime = '' }) 'run' 'potwierdzone przez operatora przy PLAY')
          $script:lastMark = Get-Date; $script:jobs = @(ActiveJobs); GateSafe
          $script:busy = $false; try { Refresh-UI } catch {}; return
        }
      }
      StartJob $pick
      if ($pick.id -ne $q[0].id -and -not $script:defcon -and -not $pick.internal) { Alarm $q[0] $pick $m.how $m.file }
      $script:jobs = @(ActiveJobs); GateSafe
      if ($Auto -and $ops.Count -and -not $script:operator) { $form.Show(); $tray.ShowBalloonTip(6000, 'KUNA — kto pracuje?', "Ruszyło: $($pick.title). Wybierz w okienku KUNA, kto pracuje.", 'Info') }
    }
    $script:jobs = @(ActiveJobs)
  } catch { NetErr $_.Exception.Message -Auto:$Auto }
  $script:busy = $false; try { Refresh-UI } catch { Log ("ui: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) }
}
function DoStop([switch]$Auto) {
  if ($script:busy) { return }
  $script:busy = $true
  try { $script:jobs = @(ActiveJobs); $r = RunJob; if ($r) { StopJob $r }; $script:jobs = @(ActiveJobs); GateSafe; DoneMoves }
  catch { NetErr $_.Exception.Message -Auto:$Auto }
  $script:busy = $false; try { Refresh-UI } catch { Log ("ui: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) }
}
$btn.add_Click({ try { if (RunJob) { DoStop } else { DoPlay } } catch { Log ("klik: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) } })

# --- DEFCON: przesuwanie zaznaczonego zlecenia w kolejce (▲▼)
function MoveSel([int]$d) {
  if (-not $script:defcon) { return }
  $q = @(QueueJobs); $i = $lst.SelectedIndex; $k = $i + $d
  if ($i -lt 0 -or $i -ge $q.Count -or $k -lt 0 -or $k -ge $q.Count) { return }
  if ($d -lt 0) { $b = OrderOf $q[$k]; $new = if ($k -gt 0) { ((OrderOf $q[$k - 1]) + $b) / 2 } else { $b - 1000 } }
  else { $a = OrderOf $q[$k]; $new = if ($k + 1 -lt $q.Count) { ($a + (OrderOf $q[$k + 1])) / 2 } else { $a + 1000 } }
  $script:selJob = [string]$q[$i].id
  try { SetDoc "${PFX}jobs" $q[$i].id ([ordered]@{ order = [double]$new }) -Merge; $script:jobs = @(ActiveJobs); Log "DEFCON 1: $($q[$i].title) → poz. $($k + 1)" } catch { NetErr $_.Exception.Message }
  Refresh-UI
}
$bUp.add_Click({ try { MoveSel -1 } catch { Log ("defcon: {0}" -f $_.Exception.Message) } })
$bDn.add_Click({ try { MoveSel 1 } catch { Log ("defcon: {0}" -f $_.Exception.Message) } })
$lst.add_SelectedIndexChanged({ $q = @(QueueJobs); if ($lst.SelectedIndex -ge 0 -and $lst.SelectedIndex -lt $q.Count) { $script:selJob = [string]$q[$lst.SelectedIndex].id } })

# --- sygnały z programu maszyny (nauczone PLAY / STOP)
$hookTimer = New-Object Windows.Forms.Timer; $hookTimer.Interval = 150
$hookTimer.add_Tick({ try { HookTick } catch { Log ("hak: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) } })
function HookTick {
  while ($true) {
    $e = [KunaHook]::Next(); if ($null -eq $e) { break }
    if ($script:learn) { LearnEv $e; continue }
    if (-not (Hooked) -or $script:busy) { continue }
    $isPlay = BtnMatch $e $cfg.hook.play; $isStop = BtnMatch $e $cfg.hook.stop
    if (-not ($isPlay -or $isStop)) { continue }
    if (((Get-Date) - $script:lastHook).TotalSeconds -lt 2) { continue }   # podwójne kliknięcie = jeden sygnał
    $script:lastHook = Get-Date
    $script:jobs = @(ActiveJobs); $run = RunJob
    Log ("program: {0} (praca w toku: {1})" -f $(if ($isPlay -and $isStop) { 'PLAY/STOP' } elseif ($isPlay) { 'PLAY' } else { 'STOP' }), [bool]$run)
    if ($run -and ($isStop -or -not $cfg.hook.stop)) {
      # STOP (albo PLAY, gdy program nie ma osobnego STOP i ten sam przycisk przełącza) → koniec pracy; bez STOP: PLAY = koniec poprzedniej i start następnej
      DoStop -Auto
      if ($isPlay -and -not $cfg.hook.stop) { $script:playTitle = [string]$e.Title; DoPlay -Auto }
    } elseif (-not $run -and $isPlay) { $script:playTitle = [string]$e.Title; DoPlay -Auto }
  }
}

# --- nauka: operator klika raz PLAY i raz STOP w programie maszyny
# Program maszyny (Format 4) zajmuje cały ekran, więc nasłuch rusza dopiero po odliczaniu — jest czas,
# żeby się do niego przełączyć. Stany: ready → count → play → readystop → count → stop → done
function LearnStart {
  if ($isCad) { return }
  EnsureHook; [KunaHook]::Clear(); $hookTimer.Start()
  if ($script:learnForm -and -not $script:learnForm.IsDisposed) { $script:learnForm.Activate(); return }
  $script:learn = @{ step = 'ready'; play = $null; stop = $null; next = 'play'; left = 0 }
  $lf = New-Object Windows.Forms.Form; $lf.Text = 'KUNA — połączenie z programem maszyny'; $lf.FormBorderStyle = 'FixedToolWindow'; $lf.TopMost = $true
  $lf.StartPosition = 'Manual'; $lf.BackColor = [Drawing.Color]::White
  $script:lfHead = New-Object Windows.Forms.Label; $script:lfHead.ForeColor = $cDark
  $script:lfText = New-Object Windows.Forms.Label; $script:lfText.ForeColor = $cGray
  $script:lfWaitL = New-Object Windows.Forms.Label; $script:lfWaitL.Text = 'Czas na przejście do programu [sekundy]:'; $script:lfWaitL.AutoSize = $true; $script:lfWaitL.Font = New-Object Drawing.Font($FONT, 10); $script:lfWaitL.Location = New-Object Drawing.Point(18, 176)
  $script:lfWait = New-Object Windows.Forms.NumericUpDown; $script:lfWait.Minimum = 5; $script:lfWait.Maximum = 120; $script:lfWait.Value = 15; $script:lfWait.Font = New-Object Drawing.Font($FONT, 11); $script:lfWait.Location = New-Object Drawing.Point(360, 173); $script:lfWait.Width = 70
  $script:lfOk = New-Object Windows.Forms.Button
  $script:lfOk.BackColor = $cGreen; $script:lfOk.ForeColor = [Drawing.Color]::White; $script:lfOk.FlatStyle = 'Flat'; $script:lfOk.Font = New-Object Drawing.Font($FONT, 11, [Drawing.FontStyle]::Bold)
  $script:lfNo = New-Object Windows.Forms.Button; $script:lfNo.Text = 'Bez STOP'
  $script:lfSkip = New-Object Windows.Forms.Button
  $script:lfCancel = New-Object Windows.Forms.Button; $script:lfCancel.Text = 'Anuluj'
  $lf.Controls.AddRange(@($script:lfHead, $script:lfText, $script:lfWaitL, $script:lfWait, $script:lfOk, $script:lfNo, $script:lfSkip, $script:lfCancel))
  $script:lfTimer = New-Object Windows.Forms.Timer; $script:lfTimer.Interval = 1000
  $script:lfTimer.add_Tick({ try { LearnTick } catch { Log ("nauka: {0}" -f $_.Exception.Message) } })
  $script:lfOk.add_Click({ try { switch ($script:learn.step) { 'ready' { LearnCount 'play' } 'readystop' { LearnCount 'stop' } 'done' { LearnSave } } } catch { Log ("nauka: {0}" -f $_.Exception.Message) } })
  $script:lfNo.add_Click({ try { $script:learn.stop = $null; $script:learn.step = 'done'; LearnShow } catch { Log ("nauka: {0}" -f $_.Exception.Message) } })
  $script:lfSkip.add_Click({ try { LearnBack } catch { Log ("nauka: {0}" -f $_.Exception.Message) } })
  $script:lfCancel.add_Click({ $script:learnForm.Close() })
  $lf.add_FormClosed({ $script:lfTimer.Stop(); $script:learn = $null })
  $script:learnForm = $lf; $script:lfSmall = $null
  LearnShow
  $lf.Show(); $lf.Activate()
}
# duże okienko na środku u góry; w czasie odliczania i nasłuchu małe przy prawej krawędzi, żeby nie zasłaniać programu
function LearnPlace([bool]$small) {
  if ($null -ne $script:lfSmall -and $script:lfSmall -eq $small) { return }
  $script:lfSmall = $small
  $wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  function At($c, $x, $y, $w, $h) { $c.Location = New-Object Drawing.Point($x, $y); $c.Size = New-Object Drawing.Size($w, $h) }
  if ($small) {
    $script:learnForm.Size = New-Object Drawing.Size(420, 190)
    $script:learnForm.Location = New-Object Drawing.Point(($wa.Right - 436), ($wa.Top + [int](($wa.Height - 190) / 2)))
    At $script:lfHead 12 8 390 34; At $script:lfText 14 46 388 52; At $script:lfSkip 12 106 130 38; At $script:lfCancel 272 106 130 38
    $script:lfHead.Font = New-Object Drawing.Font($FONT, 14, [Drawing.FontStyle]::Bold); $script:lfText.Font = New-Object Drawing.Font($FONT, 9.5)
  } else {
    $script:learnForm.Size = New-Object Drawing.Size(560, 306)
    $script:learnForm.Location = New-Object Drawing.Point(($wa.Left + [int](($wa.Width - 560) / 2)), ($wa.Top + 40))
    At $script:lfHead 16 14 520 34; At $script:lfText 18 52 520 112; At $script:lfOk 16 214 180 40; At $script:lfNo 204 214 110 40; At $script:lfSkip 322 214 106 40; At $script:lfCancel 436 214 100 40
    $script:lfHead.Font = New-Object Drawing.Font($FONT, 15, [Drawing.FontStyle]::Bold); $script:lfText.Font = New-Object Drawing.Font($FONT, 10)
  }
}
function LearnCount([string]$next) {
  $script:learn.next = $next; $script:learn.left = [int]$script:lfWait.Value; $script:learn.step = 'count'
  LearnShow; $script:lfTimer.Start()
}
function LearnTick {
  $L = $script:learn
  if (-not $L -or $L.step -ne 'count') { $script:lfTimer.Stop(); return }
  $L.left = $L.left - 1
  if ($L.left -le 0) { $script:lfTimer.Stop(); [KunaHook]::Clear(); $L.step = $L.next; [System.Media.SystemSounds]::Asterisk.Play() }
  LearnShow
}
# Przerwij (odliczanie / nasłuch) wraca do początku kroku; Od nowa wraca do kroku 1
function LearnBack {
  $L = $script:learn; $script:lfTimer.Stop()
  if (($L.step -eq 'count' -and $L.next -eq 'stop') -or $L.step -eq 'stop') { $L.step = 'readystop' }
  else { $L.step = 'ready'; $L.play = $null; $L.stop = $null }
  [KunaHook]::Clear(); LearnShow
}
function LearnShow {
  $L = $script:learn; $prog = ProgName
  $busy = $L.step -in @('count', 'play', 'stop')
  LearnPlace $busy
  $script:lfOk.Visible = -not $busy; $script:lfNo.Visible = ($L.step -eq 'readystop'); $script:lfSkip.Visible = ($L.step -ne 'ready')
  $script:lfWaitL.Visible = $L.step -in @('ready', 'readystop'); $script:lfWait.Visible = $script:lfWaitL.Visible
  $script:lfSkip.Text = if ($busy) { 'Przerwij' } else { 'Od nowa' }
  $script:learnForm.BackColor = if ($L.step -in @('play', 'stop')) { [Drawing.Color]::FromArgb(255, 245, 200) } else { [Drawing.Color]::White }
  $key = if ($L.next -eq 'stop') { 'STOP' } else { 'PLAY' }
  switch ($L.step) {
    'ready' { $script:lfHead.Text = 'Krok 1 z 2:  przycisk ▶ PLAY'
      $script:lfText.Text = "1. Kliknij [Ustaw PLAY].`n2. W czasie odliczania przejdź do programu $prog — nic jeszcze nie jest zapamiętywane.`n3. Po sygnale kliknij w nim PLAY (start). Może to być też klawisz F, np. F5.`n`nUwaga: PLAY naprawdę uruchamia maszynę — rób to, gdy jest gotowa."
      $script:lfOk.Text = 'Ustaw PLAY' }
    'count' { $script:lfHead.Text = "Za $($L.left) s nasłuchuję: $key"
      $script:lfText.Text = "Przejdź teraz do programu $prog. Kliknięcia nie są jeszcze zapamiętywane." }
    'play' { $script:lfHead.Text = 'TERAZ kliknij ▶ PLAY'
      $script:lfText.Text = "Następne kliknięcie w $prog (albo klawisz F) zostanie zapamiętane jako PLAY." }
    'readystop' { $script:lfHead.Text = 'Krok 2 z 2:  przycisk ■ STOP'
      $script:lfText.Text = "✓ PLAY zapamiętany: $(BtnText $L.play)`n`nGdy będziesz gotów, kliknij [Ustaw STOP] — znów będzie odliczanie na przejście do programu.`nJeśli program nie ma osobnego STOP, kliknij [Bez STOP] — wtedy następny PLAY zakończy poprzednią pracę."
      $script:lfOk.Text = 'Ustaw STOP' }
    'stop' { $script:lfHead.Text = 'TERAZ kliknij ■ STOP'
      $script:lfText.Text = "Następne kliknięcie w $prog (albo klawisz F) zostanie zapamiętane jako STOP." }
    'done' { $script:lfHead.Text = '✓ Gotowe — sprawdź i zapisz'
      $script:lfText.Text = "PLAY:  $(BtnText $L.play)`nSTOP:  $(if ($L.stop) { BtnText $L.stop } else { 'brak — następny PLAY kończy poprzednią pracę' })`n`nPo zapisaniu okienko KUNA nie pokazuje już swojego ▶ Play — start i stop idą z $prog."
      $script:lfOk.Text = 'Zapisz' }
  }
}
function LearnEv($e) {
  $L = $script:learn
  if ($L.step -ne 'play' -and $L.step -ne 'stop') { return }
  $b = BtnFromEv $e
  if (-not $b.proc -or $SKIP_PROCS -contains $b.proc.ToLower()) { return }   # pasek zadań, menu Start itp.
  if ($L.step -eq 'stop' -and $L.play -and $b.proc -ne $L.play.proc) { return }   # STOP musi być w tym samym programie
  Log ("nauka {0}: {1} [{2}] '{3}'" -f $L.step, (BtnText $b), $b.cls, $b.title)
  $L[$L.step] = $b
  $L.step = if ($L.step -eq 'play') { 'readystop' } else { 'done' }
  [System.Media.SystemSounds]::Exclamation.Play()
  LearnShow; $script:learnForm.Activate()
}
function LearnSave {
  $L = $script:learn
  $prog = if ($cfg.hook -and $cfg.hook.prog) { [string]$cfg.hook.prog } else { [string]$L.play.proc }
  SetCfg 'hook' ([pscustomobject]@{ on = $true; prog = $prog; play = $L.play; stop = $L.stop })
  SaveCfg
  $script:learnForm.Close()
  try { if ($script:popup -and -not $script:popup.IsDisposed) { $script:popup.Close() } } catch {}
  Log "nauczone przyciski programu: PLAY $(BtnText $L.play) / STOP $(BtnText $L.stop)"
  Heartbeat; Refresh-UI
  $tray.ShowBalloonTip(5000, 'KUNA', "Połączono z $prog — start i stop idą teraz z programu maszyny.", 'Info')
}

# --- komputer kierownika: dymki o tym, co dzieje się na maszynach
function StNameOf([string]$id) { $s = $script:stList | Where-Object { $_.id -eq $id } | Select-Object -First 1; if ($s -and $s.name) { [string]$s.name } else { $id } }
$script:alertSeen = $null
function BossAlerts {
  $q = @{ structuredQuery = @{ from = @(@{ collectionId = "${PFX}alerts" }); where = @{ fieldFilter = @{ field = @{ fieldPath = 'seen' }; op = 'EQUAL'; value = @{ booleanValue = $false } } } } }
  $list = @(foreach ($x in @(Fs 'POST' ':runQuery' $q)) { if ($x.document) { DocFrom $x.document } })
  $first = $null -eq $script:alertSeen
  if ($first) { $script:alertSeen = New-Object 'System.Collections.Generic.HashSet[string]' }
  foreach ($a in $list) {
    if ($script:alertSeen.Add([string]$a.id) -and -not $first) {
      $tray.ShowBalloonTip(10000, 'KUNA — poza kolejnością!', ('{0}: {1} uruchomił {2}, a pierwsze w kolejce było {3}' -f $a.stName, (NameOf $a.op), $a.gotTitle, $a.expTitle), 'Warning')
      [System.Media.SystemSounds]::Exclamation.Play(); Log "alarm u kierownika: $($a.gotTitle) zamiast $($a.expTitle)"
    }
  }
}
function BossPoll {
  try { BossAlerts } catch { Log "alarmy: $($_.Exception.Message)" }
  try {
    $all = @(ActiveJobs -All); $script:online = $true
    $cur = @{}; foreach ($j in $all) { $cur[[string]$j.id] = $j }
    if ($null -ne $script:prev) {
      $msgs = New-Object System.Collections.ArrayList
      foreach ($j in $all) {
        $p = $script:prev[[string]$j.id]
        if (-not $p) { [void]$msgs.Add(('Nowe: {0} → {1}' -f $j.title, (StNameOf $j.station))) }
        elseif ($p.station -ne [string]$j.station) { [void]$msgs.Add(('✓ {0}: {1} → dalej {2}' -f (StNameOf $p.station), $j.title, (StNameOf $j.station))) }
        elseif ($p.status -ne 'run' -and $j.status -eq 'run') { [void]$msgs.Add(('▶ {0}: {1}{2}' -f (StNameOf $j.station), $j.title, $(if ($j.operator) { ' · ' + (NameOf $j.operator) } else { '' }))) }
      }
      foreach ($id in @($script:prev.Keys)) {
        if ($cur.ContainsKey($id)) { continue }
        $p = $script:prev[$id]; $d = $null; try { $d = GetDoc "${PFX}jobs" $id } catch {}
        if ($d -and $d.status -eq 'done') { [void]$msgs.Add(('✓ Gotowe: {0} ({1})' -f $p.title, (StNameOf $p.station))) }
      }
      if ($msgs.Count) { $t = (@($msgs) | Select-Object -First 4) -join "`n"; if ($t.Length -gt 250) { $t = $t.Substring(0, 250) }; $tray.ShowBalloonTip(6000, 'KUNA — produkcja', $t, 'Info'); Log ("dymek: " + ($t -replace "`n", ' | ')) }
    }
    $script:prev = @{}; foreach ($j in $all) { $script:prev[[string]$j.id] = [pscustomobject]@{ status = [string]$j.status; station = [string]$j.station; title = [string]$j.title } }
  } catch { $script:online = $false; Log "odczyt: $($_.Exception.Message)" }
}

# ------------------------------------------------------------ pętle
function Poll {
  if ($script:busy) { return }
  if ($isBossPc) { BossPoll; return }
  try {
    $script:jobs = @(ActiveJobs); $script:online = $true
    try { $r = GetDoc "${PFX}settings" 'rules'; $script:defcon = [bool]($r -and $r.defcon) } catch {}
    # nowe zlecenie na tę maszynę, jeszcze nie ogłoszone → szef
    $fresh = @($script:jobs | Where-Object { $_.status -eq 'new' -and $_.ann -ne $STATION } | Sort-Object { $o = @($_.order)[0]; if ($o -is [string] -or $null -eq $o) { 0 } else { [double]$o } })
    if ($fresh.Count) { Log ("nowe w kolejce: {0}, cad={1}, run={2}" -f $fresh.Count, $isCad, [bool](RunJob)) }
    if ($fresh.Count -and -not $isCad) {
      foreach ($f in $fresh) { try { SetDoc "${PFX}jobs" $f.id ([ordered]@{ ann = $STATION }) -Merge } catch {} }
      if (-not (RunJob)) { ShowBoss $fresh[0] } else { $tray.ShowBalloonTip(5000, 'KUNA — nowe zlecenie', [string]$fresh[0].title, 'Info') }
    }
  } catch { $script:online = $false; Log "odczyt: $($_.Exception.Message)" }
  if (-not $isCad -and $script:online) { GateSafe; try { DoneWatch } catch { Log "Gotowe: $($_.Exception.Message)" } }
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
  if ($script:tick % 300 -eq 0) { try { $script:users = @(LoadUsers) } catch {}; EnsureStation; $script:pnames = @{}; if ($isBossPc) { try { $script:stList = @(LoadStations) } catch {} } }
  if ($script:tick % 5 -eq 0 -and $TARGETS.Count) { try { ScanFolder } catch { Log "folder: $($_.Exception.Message)" } }
  if ($script:tick % 3 -eq 0 -and -not $isCad) { try { DoneMoves } catch { Log "Gotowe: $($_.Exception.Message)" } }
  if ($script:tick % 4 -eq 0) { Poll }
  if ($script:tick % 4 -eq 2 -and -not $isCad) { try { OwnScan } catch { Log ("plik wewnętrzny: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) } }
}

# ------------------------------------------------------------ start
Log "start agenta $VER (test=$TEST, folder=$WATCHES, rodzaj=$(Kind), program=$(if (HookWanted) { ProgName } else { '-' }), Gotowe=$(if ($DONE_TO) { "$DONE_FROM -> $DONE_TO" } else { '-' }))"
try { $script:users = @(LoadUsers) } catch { Log "użytkownicy: $($_.Exception.Message)" }
if ($isBossPc) { try { $script:stList = @(LoadStations) } catch { Log "maszyny: $($_.Exception.Message)" } }
Heartbeat
Poll
$timer.Start()
if ($isCad) {
  $ctx = New-Object Windows.Forms.ApplicationContext
  $script:ctx = $ctx
  $menu.Items[0].Visible = $false; $miTop.Visible = $false; $miLearn.Visible = $false; $miHookOff.Visible = $false
  $menu.add_Opening({ $miHookOff.Visible = $false })
  $menu.Items[$menu.Items.Count - 1].add_Click({ $script:ctx.ExitThread() })
  if ($isBossPc) {
    # komputer kierownika: panel Kuna w przeglądarce (dwuklik w „K”), dymki o starcie/końcu prac
    $tray.add_DoubleClick({ Start-Process $WEB })
    $tray.ShowBalloonTip(4000, 'KUNA — kierownik', 'Komputer kierownika zgłoszony. Dymki pokażą start i koniec prac na maszynach.', 'Info')
    if ($cfg.openWeb -ne $false) { try { Start-Process $WEB } catch {} }
  } else { $tray.ShowBalloonTip(4000, 'KUNA', 'Agent działa — komputer zgłoszony jako włączony.', 'Info') }
  [Windows.Forms.Application]::Run($ctx)
} else {
  try { Refresh-UI } catch { Log ("ui: {0} @{1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) }
  if (HookWanted) {
    try { EnsureHook; $hookTimer.Start(); Log "hak programu maszyny: $([KunaHook]::Running)" } catch { Log "hak: $($_.Exception.Message)" }
    # włączone w instalatorze, ale przycisków jeszcze nie nauczono → od razu kreator
    if (-not (Hooked)) { $form.add_Shown({ try { LearnStart } catch { Log ("nauka: {0}" -f $_.Exception.Message) } }) }
  }
  [Windows.Forms.Application]::Run($form)
}
$timer.Stop(); $hookTimer.Stop()
Heartbeat -Off
$tray.Visible = $false; $tray.Dispose()
Log 'koniec agenta'
