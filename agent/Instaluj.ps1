# KUNA — instalacja agenta na komputerze przy maszynie
# Wybór maszyny + folderu zleceń → config.json, skrót w Autostarcie, uruchomienie agenta.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
[Windows.Forms.Application]::EnableVisualStyles()
$KEY = 'AIzaSyB5qDeta9NuJX0Ixy3NTK1UttjAdatpw5o'
$BASE = 'https://firestore.googleapis.com/v1/projects/archiwum-x-3d094/databases/(default)/documents'
$here = $PSScriptRoot
$cfgPath = Join-Path $here 'config.json'
$old = if (Test-Path $cfgPath) { Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
$startup = [Environment]::GetFolderPath('Startup')
$lnk = Join-Path $startup 'KUNA Agent.lnk'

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
$chkHook = New-Object Windows.Forms.CheckBox; $chkHook.Text = 'Start i Stop z programu maszyny (bez przycisku Play w okienku KUNA):'; $chkHook.Location = "16,$y"; $chkHook.AutoSize = $true; $y += 26
$txtProg = New-Object Windows.Forms.TextBox; $txtProg.Location = "34,$y"; $txtProg.Width = 220; $txtProg.Text = ''
$lProg = New-Object Windows.Forms.Label; $lProg.Text = 'nazwa programu (Form AT4, InfoCAM…)'; $lProg.Location = "262,$($y + 3)"; $lProg.AutoSize = $true; $lProg.ForeColor = [Drawing.Color]::Gray; $lProg.Font = New-Object Drawing.Font('Segoe UI', 8.5); $y += 36
$chk = New-Object Windows.Forms.CheckBox; $chk.Text = 'Piaskownica (test — osobne dane, nie produkcja)'; $chk.Location = "16,$y"; $chk.AutoSize = $true; $y += 30
$chkImp = New-Object Windows.Forms.CheckBox; $chkImp.Text = 'Wczytaj też pliki, które już są w folderze'; $chkImp.Location = "16,$y"; $chkImp.AutoSize = $true; $y += 44
$ok = New-Object Windows.Forms.Button; $ok.Text = 'Zainstaluj i uruchom'; $ok.Location = "16,$y"; $ok.Size = '200,36'
$un = New-Object Windows.Forms.Button; $un.Text = 'Odinstaluj'; $un.Location = "386,$y"; $un.Size = '100,36'
$f.Controls.AddRange(@($l1, $cmb, $l2, $txt, $bf, $l3, $txtExt, $l4, $txt2, $bf2, $l5, $txtExt2, $chkHook, $txtProg, $lProg, $chk, $chkImp, $ok, $un))
$below = @($chkHook, $txtProg, $lProg, $chk, $chkImp, $ok, $un)
$baseTop = @{}; foreach ($c in $below) { $baseTop[$c] = $c.Top }
$CNC_H = 128

$script:sts = @()
function Fill { $script:sts = Stations $chk.Checked; $cmb.Items.Clear(); foreach ($s in $script:sts) { [void]$cmb.Items.Add("$($s.name)  ($($s.id))") }
  $i = 0; if ($old) { for ($k = 0; $k -lt $script:sts.Count; $k++) { if ($script:sts[$k].id -eq $old.station) { $i = $k } } }; if ($cmb.Items.Count) { $cmb.SelectedIndex = $i } }
if ($old) { $txt.Text = [string]$old.watch; $chk.Checked = [bool]$old.test; if ($old.ext) { $txtExt.Text = [string]$old.ext }; if ($old.hook) { $chkHook.Checked = [bool]$old.hook.on; $txtProg.Text = [string]$old.hook.prog }
  foreach ($t in @($old.targets)) {
    if (-not $t) { continue }
    if ([string]$t.station -match '^cnc') { $txt2.Text = [string]$t.watch; if ($t.ext) { $txtExt2.Text = [string]$t.ext } }
    else { $txt.Text = [string]$t.watch; if ($t.ext) { $txtExt.Text = [string]$t.ext } }
  } }
Fill
$chk.add_CheckedChanged({ Fill })
function KindOf($s) { if ($s.kind) { [string]$s.kind } elseif ($s.id -match '^(cad|panel|cnc|lak)') { $Matches[1] } else { 'panel' } }
function OnStation {
  $s0 = $script:sts[$cmb.SelectedIndex]; if (-not $s0) { return }
  $k = KindOf $s0
  if ($k -eq 'cnc' -and $txtExt.Text -eq '.txt' -and -not ($old -and $old.ext)) { $txtExt.Text = '.mpr, .bpp, .nc, .txt' }
  # program maszyny: panelówka — Form AT4, CNC — InfoCAM Pro 5.1
  if (-not $txtProg.Text -or $txtProg.Text -in @('Form AT4', 'InfoCAM Pro 5.1')) { $txtProg.Text = if ($k -eq 'cnc') { 'InfoCAM Pro 5.1' } elseif ($k -eq 'panel') { 'Form AT4' } else { '' } }
  if (-not ($old -and $old.hook) -and $k -in @('panel', 'cnc')) { $chkHook.Checked = $true }
  $machine = $k -in @('panel', 'cnc', 'lak')
  foreach ($c in @($chkHook, $txtProg, $lProg)) { $c.Enabled = $machine }
  if (-not $machine) { $chkHook.Checked = $false }
  foreach ($c in @($txt, $bf, $txtExt, $chkImp)) { $c.Enabled = ($k -ne 'boss') }
  if ($k -eq 'boss') { $txt.Text = '' }
  $cad = ($k -eq 'cad'); $dy = $(if ($cad) { $CNC_H } else { 0 })
  foreach ($c in @($l4, $txt2, $bf2, $l5, $txtExt2)) { $c.Visible = $cad }
  foreach ($c in $below) { $c.Top = $baseTop[$c] + $dy }
  $f.Height = 480 + $dy
  $l2.Text = if ($cad) { 'Folder dla PANELÓWKI — tu rysownik zapisuje rozkroje:' } elseif ($k -eq 'boss') { 'Folder kolejki — niepotrzebny:' } else { 'Folder kolejki — TYLKO gdy rysownik nie wysyła przez swojego agenta:' }
  $l3.Text = if ($cad) { 'Rozszerzenia plików dla panelówki:' } else { 'Rozszerzenia plików zleceń (panelówka: .txt; CNC: np. .mpr, .bpp, .nc):' }
}
$cmb.add_SelectedIndexChanged({ OnStation })
OnStation
$bf.add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Folder z plikami rozkroju'; if ($txt.Text) { $d.SelectedPath = $txt.Text }; if ($d.ShowDialog() -eq 'OK') { $txt.Text = $d.SelectedPath } })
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
  $cfg = [ordered]@{ station = $st.id; name = [string]$st.name; kind = $k; watch = $(if ($k -eq 'boss' -or $k -eq 'cad') { '' } else { $txt.Text }); ext = $(if ($txtExt.Text.Trim()) { $txtExt.Text.Trim() } else { '.txt' }); test = $chk.Checked; importExisting = $chkImp.Checked; operator = $(if ($old -and $old.station -eq $st.id) { [string]$old.operator } else { '' }) }
  # nauczone wcześniej przyciski PLAY/STOP zostają, jeśli to ta sama maszyna
  $keep = $old -and $old.station -eq $st.id -and $old.hook
  if ($k -eq 'cad') { $cfg.targets = (BuildTargets) }
  $cfg.gate = [ordered]@{ on = $false }
  $cfg.hook = [ordered]@{ on = $chkHook.Checked; prog = $txtProg.Text.Trim(); play = $(if ($keep) { $old.hook.play } else { $null }); stop = $(if ($keep) { $old.hook.stop } else { $null }) }
  [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
  # zatrzymaj starego agenta, zapisz skrót w Autostarcie, uruchom
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*KunaAgent.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  $sh = New-Object -ComObject WScript.Shell
  $s = $sh.CreateShortcut($lnk); $s.TargetPath = "$env:WINDIR\System32\wscript.exe"; $s.Arguments = '"' + (Join-Path $here 'Kuna.vbs') + '"'; $s.WorkingDirectory = $here; $s.Description = 'KUNA Agent'; $s.Save()
  Start-Process "$env:WINDIR\System32\wscript.exe" -ArgumentList ('"' + (Join-Path $here 'Kuna.vbs') + '"')
  $more = if ($chkHook.Checked -and -not $cfg.hook.play) { "`n`nZa chwilę KUNA poprosi, żeby raz kliknąć PLAY, a potem STOP w programie $($cfg.hook.prog) — wtedy zapamięta te przyciski." } else { '' }
  [Windows.Forms.MessageBox]::Show("Gotowe. Agent działa jako: $($st.name)`nBędzie startował sam po włączeniu komputera.$more", 'KUNA') | Out-Null
  $f.Close()
})
[void]$f.ShowDialog()
