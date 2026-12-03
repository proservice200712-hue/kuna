# KUNA — instalacja agenta na komputerze przy maszynie
# Wybór maszyny + folderu zleceń → config.json, skrót w Autostarcie, uruchomienie agenta.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
[Windows.Forms.Application]::EnableVisualStyles()
$KEY = 'AIzaSyB5qDeta9NuJX0Ixy3NTK1UttjAdatpw5o'
$BASE = 'https://firestore.googleapis.com/v1/projects/archiwum-x-3d094/databases/(default)/documents'
$here = $PSScriptRoot
# agent jest kopiowany na stałe na dysk tego komputera — pobrany folder można potem usunąć, a pendrive wyjąć
$dest = [IO.Path]::Combine($env:LOCALAPPDATA, 'KunaAgent')
$cfgPath = [IO.Path]::Combine($dest, 'config.json')
$startup = [Environment]::GetFolderPath('Startup')
$lnk = Join-Path $startup 'KUNA Agent.lnk'
# poprzednie ustawienia: z miejsca, z którego agent startował dotąd, potem z miejsca docelowego, na końcu obok instalatora
# ([IO.Path], bo Join-Path wywraca się na dysku, którego już nie ma)
$oldDir = ''
if (Test-Path -LiteralPath $lnk) { try { $a = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk).Arguments.Trim().Trim('"'); if ($a) { $oldDir = [IO.Path]::GetDirectoryName($a) } } catch {} }
$old = $null
foreach ($d in @($oldDir, $dest, $here)) {
  if (-not $d) { continue }
  $p = [IO.Path]::Combine($d, 'config.json')
  if (Test-Path -LiteralPath $p) { try { $old = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
  if ($old) { break }
}
$FILES = @('KunaAgent.ps1', 'Kuna.vbs', 'szef.png', 'szef.jpg', 'Instaluj.ps1', 'Instaluj.cmd', 'CZYTAJ.txt')
function CopyAgent {
  New-Item -ItemType Directory -Force -Path $dest | Out-Null
  if ($here.TrimEnd('') -ieq $dest.TrimEnd('')) { return }
  foreach ($n in $FILES) { $src = [IO.Path]::Combine($here, $n); if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination ([IO.Path]::Combine($dest, $n)) -Force } }
}

function Stations([bool]$test) {
  $pfx = if ($test) { 'zztest_kuna_' } else { 'kuna_' }
  $list = @()
  try {
    $r = Invoke-RestMethod -Uri "$BASE/${pfx}stations?pageSize=100&key=$KEY" -UseBasicParsing -TimeoutSec 10
    foreach ($d in @($r.documents)) { if ($d) { $list += [pscustomobject]@{ id = ($d.name -split '/')[-1]; name = $d.fields.name.stringValue; kind = [string]$d.fields.kind.stringValue; order = [double]("0" + $d.fields.order.integerValue) } } }
  } catch {}
  if (-not $list.Count) { $list = @([pscustomobject]@{ id = 'cad'; name = 'Rysownik CAD'; kind = 'cad'; order = 1 }, [pscustomobject]@{ id = 'panel'; name = 'Panelówka'; kind = 'panel'; order = 2 }, [pscustomobject]@{ id = 'cnc'; name = 'CNC'; kind = 'cnc'; order = 3 }, [pscustomobject]@{ id = 'lak'; name = 'Lakiernia'; kind = 'lak'; order = 4 }) }
  # komputer kierownika: zawsze na liście (bez folderu — tylko „komputer włączony” + dymki o pracy maszyn)
  if (-not ($list | Where-Object { $_.kind -eq 'boss' })) { $list += [pscustomobject]@{ id = 'kierownik'; name = 'Kierownik'; kind = 'boss'; order = 0 } }
  return , @($list | Sort-Object @{ e = { $_.kind -eq 'boss' } }, order)   # Kierownik na końcu listy
}

$f = New-Object Windows.Forms.Form
$f.Text = 'KUNA — instalacja agenta'; $f.Size = New-Object Drawing.Size(520, 480); $f.StartPosition = 'CenterScreen'; $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false
$f.Font = New-Object Drawing.Font('Segoe UI', 10)
$y = 16
$l1 = New-Object Windows.Forms.Label; $l1.Text = 'Która to maszyna?'; $l1.Location = "16,$y"; $l1.AutoSize = $true; $y += 24
$cmb = New-Object Windows.Forms.ComboBox; $cmb.DropDownStyle = 'DropDownList'; $cmb.Location = "16,$y"; $cmb.Width = 470; $y += 40
$l2 = New-Object Windows.Forms.Label; $l2.Text = 'Folder kolejki — tu rysownik wysyła pliki (puste = tylko „komputer włączony”):'; $l2.Location = "16,$y"; $l2.AutoSize = $true; $y += 24
$txt = New-Object Windows.Forms.TextBox; $txt.Location = "16,$y"; $txt.Width = 380
$bf = New-Object Windows.Forms.Button; $bf.Text = 'Wybierz…'; $bf.Location = "402,$($y - 1)"; $bf.Width = 84; $y += 42
$l3 = New-Object Windows.Forms.Label; $l3.Text = 'Rozszerzenia plików zleceń (panelówka: .txt; CNC: np. .mpr, .bpp, .nc):'; $l3.Location = "16,$y"; $l3.AutoSize = $true; $y += 24
$txtExt = New-Object Windows.Forms.TextBox; $txtExt.Location = "16,$y"; $txtExt.Width = 200; $txtExt.Text = '.txt'; $y += 36
# rysownik CAD: drugi folder — osobne pliki dla CNC
$l4 = New-Object Windows.Forms.Label; $l4.Text = 'Folder dla CNC — tu rysownik zapisuje programy na CNC:'; $l4.Location = "16,$y"; $l4.AutoSize = $true
$txt2 = New-Object Windows.Forms.TextBox; $txt2.Location = "16,$($y + 24)"; $txt2.Width = 380
$bf2 = New-Object Windows.Forms.Button; $bf2.Text = 'Wybierz…'; $bf2.Location = "402,$($y + 23)"; $bf2.Width = 84
$l5 = New-Object Windows.Forms.Label; $l5.Text = 'Rozszerzenia plików dla CNC:'; $l5.Location = "16,$($y + 66)"; $l5.AutoSize = $true
$txtExt2 = New-Object Windows.Forms.TextBox; $txtExt2.Location = "16,$($y + 90)"; $txtExt2.Width = 200; $txtExt2.Text = '.mpr, .bpp, .nc, .txt'
# maszyna: po STOP pliki zlecenia przechodzą do folderu „Gotowe”
$chkDone = New-Object Windows.Forms.CheckBox; $chkDone.Text = 'Po STOP przenieś pliki zlecenia do folderu „Gotowe”'; $chkDone.Location = "16,$y"; $chkDone.AutoSize = $true
$ld1 = New-Object Windows.Forms.Label; $ld1.Text = 'Folder, w którym leżą pliki zleceń (ten, do którego wysyła rysownik):'; $ld1.Location = "34,$($y + 28)"; $ld1.AutoSize = $true
$txtD1 = New-Object Windows.Forms.TextBox; $txtD1.Location = "34,$($y + 52)"; $txtD1.Width = 362
$bd1 = New-Object Windows.Forms.Button; $bd1.Text = 'Wybierz…'; $bd1.Location = "402,$($y + 51)"; $bd1.Width = 84
$ld2 = New-Object Windows.Forms.Label; $ld2.Text = 'Folder „Gotowe” (puste = podfolder Gotowe w folderze powyżej):'; $ld2.Location = "34,$($y + 86)"; $ld2.AutoSize = $true
$txtD2 = New-Object Windows.Forms.TextBox; $txtD2.Location = "34,$($y + 110)"; $txtD2.Width = 362
$bd2 = New-Object Windows.Forms.Button; $bd2.Text = 'Wybierz…'; $bd2.Location = "402,$($y + 109)"; $bd2.Width = 84
$doneCtl = @($chkDone, $ld1, $txtD1, $bd1, $ld2, $txtD2, $bd2)
$chkHook = New-Object Windows.Forms.CheckBox; $chkHook.Text = 'Start i Stop z programu maszyny (bez przycisku Play w okienku KUNA):'; $chkHook.Location = "16,$y"; $chkHook.AutoSize = $true; $y += 26
$txtProg = New-Object Windows.Forms.TextBox; $txtProg.Location = "34,$y"; $txtProg.Width = 220; $txtProg.Text = ''
$lProg = New-Object Windows.Forms.Label; $lProg.Text = 'nazwa programu (Format 4, InfoCAM…)'; $lProg.Location = "262,$($y + 3)"; $lProg.AutoSize = $true; $lProg.ForeColor = [Drawing.Color]::Gray; $lProg.Font = New-Object Drawing.Font('Segoe UI', 8.5); $y += 36
$chk = New-Object Windows.Forms.CheckBox; $chk.Text = 'Piaskownica (test — osobne dane, nie produkcja)'; $chk.Location = "16,$y"; $chk.AutoSize = $true; $y += 30
$chkImp = New-Object Windows.Forms.CheckBox; $chkImp.Text = 'Wczytaj też pliki, które już są w folderze'; $chkImp.Location = "16,$y"; $chkImp.AutoSize = $true; $y += 44
$ok = New-Object Windows.Forms.Button; $ok.Text = 'Zainstaluj i uruchom'; $ok.Location = "16,$y"; $ok.Size = '200,36'
$un = New-Object Windows.Forms.Button; $un.Text = 'Odinstaluj'; $un.Location = "386,$y"; $un.Size = '100,36'
$f.Controls.AddRange(@($l1, $cmb, $l2, $txt, $bf, $l3, $txtExt, $l4, $txt2, $bf2, $l5, $txtExt2, $chkHook, $txtProg, $lProg, $chk, $chkImp, $ok, $un))
$f.Controls.AddRange($doneCtl)
$below = @($chkHook, $txtProg, $lProg, $chk, $chkImp, $ok, $un)
$baseTop = @{}; foreach ($c in $below) { $baseTop[$c] = $c.Top }
$CNC_H = 128
$DONE_H = 150

$script:sts = @()
function Fill { $script:sts = Stations $chk.Checked; $cmb.Items.Clear(); foreach ($s in $script:sts) { [void]$cmb.Items.Add("$($s.name)  ($($s.id))") }
  $i = 0; if ($old) { for ($k = 0; $k -lt $script:sts.Count; $k++) { if ($script:sts[$k].id -eq $old.station) { $i = $k } } }; if ($cmb.Items.Count) { $cmb.SelectedIndex = $i } }
if ($old) { $txt.Text = [string]$old.watch; $chk.Checked = [bool]$old.test; if ($old.ext) { $txtExt.Text = [string]$old.ext }; if ($old.hook) { $chkHook.Checked = [bool]$old.hook.on; $txtProg.Text = ([string]$old.hook.prog) -replace '^Form AT4$', 'Format 4' }
  foreach ($t in @($old.targets)) {
    if (-not $t) { continue }
    if ([string]$t.station -match '^cnc') { $txt2.Text = [string]$t.watch; if ($t.ext) { $txtExt2.Text = [string]$t.ext } }
    else { $txt.Text = [string]$t.watch; if ($t.ext) { $txtExt.Text = [string]$t.ext } }
  } }
if ($old -and $old.done) { $chkDone.Checked = [bool]$old.done.on; $txtD1.Text = [string]$old.done.from; $txtD2.Text = [string]$old.done.to }
Fill
$chk.add_CheckedChanged({ Fill })
function KindOf($s) { if ($s.kind) { [string]$s.kind } elseif ($s.id -match '^(cad|panel|cnc|lak)') { $Matches[1] } else { 'panel' } }
function OnStation {
  $s0 = $script:sts[$cmb.SelectedIndex]; if (-not $s0) { return }
  $k = KindOf $s0
  if ($k -eq 'cnc' -and $txtExt.Text -eq '.txt' -and -not ($old -and $old.ext)) { $txtExt.Text = '.mpr, .bpp, .nc, .txt' }
  # program maszyny: panelówka — Format 4, CNC — InfoCAM Pro 5.1
  if (-not $txtProg.Text -or $txtProg.Text -in @('Format 4', 'InfoCAM Pro 5.1')) { $txtProg.Text = if ($k -eq 'cnc') { 'InfoCAM Pro 5.1' } elseif ($k -eq 'panel') { 'Format 4' } else { '' } }
  if (-not ($old -and $old.hook) -and $k -in @('panel', 'cnc')) { $chkHook.Checked = $true }
  $machine = $k -in @('panel', 'cnc', 'lak')
  foreach ($c in @($chkHook, $txtProg, $lProg)) { $c.Enabled = $machine }
  if (-not $machine) { $chkHook.Checked = $false }
  foreach ($c in @($txt, $bf, $txtExt, $chkImp)) { $c.Enabled = ($k -ne 'boss') }
  if ($k -eq 'boss') { $txt.Text = '' }
  $cad = ($k -eq 'cad'); $dy = $(if ($cad) { $CNC_H } elseif ($machine) { $DONE_H } else { 0 })
  foreach ($c in @($l4, $txt2, $bf2, $l5, $txtExt2)) { $c.Visible = $cad }
  foreach ($c in $doneCtl) { $c.Visible = $machine }
  if (-not ($old -and $old.done)) {
    $chkDone.Checked = ($k -in @('panel', 'cnc'))
    if (-not $txtD1.Text -or $txtD1.Text -eq 'C:\F4Classic\Prog') { $txtD1.Text = if ($txt.Text) { $txt.Text } elseif ($k -eq 'panel' -and (Test-Path -LiteralPath 'C:\F4Classic\Prog')) { 'C:\F4Classic\Prog' } else { '' } }
  }
  foreach ($c in $below) { $c.Top = $baseTop[$c] + $dy }
  $f.Height = 480 + $dy
  $l2.Text = if ($cad) { 'Folder dla PANELÓWKI — tu rysownik zapisuje rozkroje:' } elseif ($k -eq 'boss') { 'Folder kolejki — niepotrzebny:' } else { 'Folder kolejki — TYLKO gdy rysownik nie wysyła przez swojego agenta:' }
  $l3.Text = if ($cad) { 'Rozszerzenia plików dla panelówki:' } else { 'Rozszerzenia plików zleceń (panelówka: .txt; CNC: np. .mpr, .bpp, .nc):' }
}
$cmb.add_SelectedIndexChanged({ OnStation })
OnStation
$bf.add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Folder z plikami rozkroju'; if ($txt.Text) { $d.SelectedPath = $txt.Text }; if ($d.ShowDialog() -eq 'OK') { $txt.Text = $d.SelectedPath } })
$bd1.add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Folder, w którym leżą pliki zleceń'; if ($txtD1.Text) { $d.SelectedPath = $txtD1.Text }; if ($d.ShowDialog() -eq 'OK') { $txtD1.Text = $d.SelectedPath } })
$bd2.add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Folder „Gotowe”'; if ($txtD2.Text) { $d.SelectedPath = $txtD2.Text } elseif ($txtD1.Text) { $d.SelectedPath = $txtD1.Text }; if ($d.ShowDialog() -eq 'OK') { $txtD2.Text = $d.SelectedPath } })
$bf2.add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Folder z plikami dla CNC'; if ($txt2.Text) { $d.SelectedPath = $txt2.Text }; if ($d.ShowDialog() -eq 'OK') { $txt2.Text = $d.SelectedPath } })
function StationId([string]$kind) { $s = $script:sts | Where-Object { (KindOf $_) -eq $kind } | Select-Object -First 1; if ($s) { $s.id } else { $kind } }
function StationName([string]$kind, [string]$dflt) { $s = $script:sts | Where-Object { (KindOf $_) -eq $kind } | Select-Object -First 1; if ($s) { $s.name } else { $dflt } }
function BuildTargets {
  $list = @()
  if ($txt.Text.Trim()) { $list += [ordered]@{ station = (StationId 'panel'); name = (StationName 'panel' 'Panelówka'); watch = $txt.Text.Trim(); ext = $(if ($txtExt.Text.Trim()) { $txtExt.Text.Trim() } else { '.txt' }) } }
  if ($txt2.Text.Trim()) { $list += [ordered]@{ station = (StationId 'cnc'); name = (StationName 'cnc' 'CNC'); watch = $txt2.Text.Trim(); ext = $(if ($txtExt2.Text.Trim()) { $txtExt2.Text.Trim() } else { '.mpr, .bpp, .nc, .txt' }) } }
  return , @($list)
}
function FoldersClash([string]$a, [string]$b) {
  if (-not $a -or -not $b) { return $false }
  $x = $a.Trim().TrimEnd('\') + '\'; $y2 = $b.Trim().TrimEnd('\') + '\'
  $x.StartsWith($y2, [StringComparison]::OrdinalIgnoreCase) -or $y2.StartsWith($x, [StringComparison]::OrdinalIgnoreCase)
}
$un.add_Click({
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*KunaAgent.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  if (Test-Path $lnk) { Remove-Item $lnk -Force }
  [Windows.Forms.MessageBox]::Show('Agent zatrzymany i usunięty z autostartu.', 'KUNA') | Out-Null; $f.Close()
})
$ok.add_Click({
  if ($cmb.SelectedIndex -lt 0) { return }
  $st = $script:sts[$cmb.SelectedIndex]
  $k = KindOf $st
  if ($txt.Text -and -not (Test-Path -LiteralPath $txt.Text)) { [Windows.Forms.MessageBox]::Show("Nie ma takiego folderu:`n$($txt.Text)", 'KUNA') | Out-Null; return }
  if ($k -eq 'cad') {
    if ($txt2.Text -and -not (Test-Path -LiteralPath $txt2.Text)) { [Windows.Forms.MessageBox]::Show("Nie ma takiego folderu:`n$($txt2.Text)", 'KUNA') | Out-Null; return }
    if (-not $txt.Text.Trim() -and -not $txt2.Text.Trim()) { [Windows.Forms.MessageBox]::Show('Wskaż folder dla panelówki lub dla CNC.', 'KUNA') | Out-Null; return }
    if (FoldersClash $txt.Text $txt2.Text) { [Windows.Forms.MessageBox]::Show('Foldery dla panelówki i CNC muszą być osobne (jeden nie może być w drugim).', 'KUNA') | Out-Null; return }
  }
  $done = [ordered]@{ on = $false; from = ''; to = '' }
  if ($k -in @('panel', 'cnc', 'lak') -and $chkDone.Checked) {
    $from = $txtD1.Text.Trim().TrimEnd('\'); $to = $txtD2.Text.Trim().TrimEnd('\')
    if (-not $from -or -not (Test-Path -LiteralPath $from)) { [Windows.Forms.MessageBox]::Show('„Gotowe”: wskaż istniejący folder, w którym leżą pliki zleceń (albo odznacz przenoszenie).', 'KUNA') | Out-Null; return }
    if (-not $to) { $to = Join-Path $from 'Gotowe' }
    if (($from + '\').StartsWith($to + '\', [StringComparison]::OrdinalIgnoreCase)) { [Windows.Forms.MessageBox]::Show('Folder „Gotowe” musi być inny niż folder z plikami (i nie może go zawierać).', 'KUNA') | Out-Null; return }
    if (($to + '\').StartsWith($from + '\', [StringComparison]::OrdinalIgnoreCase) -and -not (@($to.Substring($from.Length + 1) -split '\\') -contains 'Gotowe')) { [Windows.Forms.MessageBox]::Show('Folder wewnątrz folderu z plikami musi nazywać się „Gotowe” — po tej nazwie KUNA wie, że to zrobione zlecenia.', 'KUNA') | Out-Null; return }
    $done = [ordered]@{ on = $true; from = $from; to = $to }
  }
  $cfg = [ordered]@{ station = $st.id; name = [string]$st.name; kind = $k; watch = $(if ($k -eq 'boss' -or $k -eq 'cad') { '' } else { $txt.Text }); ext = $(if ($txtExt.Text.Trim()) { $txtExt.Text.Trim() } else { '.txt' }); test = $chk.Checked; importExisting = $chkImp.Checked; operator = $(if ($old -and $old.station -eq $st.id) { [string]$old.operator } else { '' }) }
  # nauczone wcześniej przyciski PLAY/STOP zostają, jeśli to ta sama maszyna
  $keep = $old -and $old.station -eq $st.id -and $old.hook
  if ($k -eq 'cad') { $cfg.targets = (BuildTargets) }
  $cfg.done = $done
  $cfg.gate = [ordered]@{ on = $false }
  $cfg.hook = [ordered]@{ on = $chkHook.Checked; prog = $txtProg.Text.Trim(); play = $(if ($keep) { $old.hook.play } else { $null }); stop = $(if ($keep) { $old.hook.stop } else { $null }) }
  # zatrzymaj starego agenta, skopiuj program na dysk, zapisz ustawienia i skrót w Autostarcie, uruchom
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*KunaAgent.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  try { CopyAgent; [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false))) }
  catch { [Windows.Forms.MessageBox]::Show("Nie udało się skopiować agenta do:`n$dest`n`n$($_.Exception.Message)", 'KUNA') | Out-Null; return }
  $sh = New-Object -ComObject WScript.Shell
  $s = $sh.CreateShortcut($lnk); $s.TargetPath = "$env:WINDIR\System32\wscript.exe"; $s.Arguments = '"' + (Join-Path $dest 'Kuna.vbs') + '"'; $s.WorkingDirectory = $dest; $s.Description = 'KUNA Agent'; $s.Save()
  Start-Process "$env:WINDIR\System32\wscript.exe" -ArgumentList ('"' + (Join-Path $dest 'Kuna.vbs') + '"')
  $more = if ($chkHook.Checked -and -not $cfg.hook.play) { "`n`nZa chwilę otworzy się kalibracja przycisków. KUNA nic nie zapamiętuje, dopóki nie klikniesz [Ustaw PLAY] i nie minie odliczanie — jest czas, żeby przejść do programu $($cfg.hook.prog)." } else { '' }
  [Windows.Forms.MessageBox]::Show("Gotowe. Agent działa jako: $($st.name)`nBędzie startował sam po włączeniu komputera.`nProgram jest skopiowany do: $dest — pobrany folder nie jest już potrzebny.$more", 'KUNA') | Out-Null
  $f.Close()
})
[void]$f.ShowDialog()
