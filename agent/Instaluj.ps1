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
    foreach ($d in @($r.documents)) { if ($d) { $list += [pscustomobject]@{ id = ($d.name -split '/')[-1]; name = $d.fields.name.stringValue; order = [double]("0" + $d.fields.order.integerValue) } } }
  } catch {}
  if (-not $list.Count) { $list = @([pscustomobject]@{ id = 'cad'; name = 'Rysownik CAD'; order = 1 }, [pscustomobject]@{ id = 'panel'; name = 'Panelówka'; order = 2 }, [pscustomobject]@{ id = 'cnc'; name = 'CNC'; order = 3 }, [pscustomobject]@{ id = 'lak'; name = 'Lakiernia'; order = 4 }) }
  return , @($list | Sort-Object order)
}

$f = New-Object Windows.Forms.Form
$f.Text = 'KUNA — instalacja agenta'; $f.Size = New-Object Drawing.Size(520, 400); $f.StartPosition = 'CenterScreen'; $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false
$f.Font = New-Object Drawing.Font('Segoe UI', 10)
$y = 16
$l1 = New-Object Windows.Forms.Label; $l1.Text = 'Która to maszyna?'; $l1.Location = "16,$y"; $l1.AutoSize = $true; $y += 24
$cmb = New-Object Windows.Forms.ComboBox; $cmb.DropDownStyle = 'DropDownList'; $cmb.Location = "16,$y"; $cmb.Width = 470; $y += 40
$l2 = New-Object Windows.Forms.Label; $l2.Text = 'Folder, do którego CAD wysyła pliki (puste = tylko „komputer włączony”):'; $l2.Location = "16,$y"; $l2.AutoSize = $true; $y += 24
$txt = New-Object Windows.Forms.TextBox; $txt.Location = "16,$y"; $txt.Width = 380
$bf = New-Object Windows.Forms.Button; $bf.Text = 'Wybierz…'; $bf.Location = "402,$($y - 1)"; $bf.Width = 84; $y += 42
$l3 = New-Object Windows.Forms.Label; $l3.Text = 'Rozszerzenia plików zleceń (panelówka: .txt; CNC: np. .mpr, .bpp, .nc):'; $l3.Location = "16,$y"; $l3.AutoSize = $true; $y += 24
$txtExt = New-Object Windows.Forms.TextBox; $txtExt.Location = "16,$y"; $txtExt.Width = 200; $txtExt.Text = '.txt'; $y += 38
$chk = New-Object Windows.Forms.CheckBox; $chk.Text = 'Piaskownica (test — osobne dane, nie produkcja)'; $chk.Location = "16,$y"; $chk.AutoSize = $true; $y += 30
$chkImp = New-Object Windows.Forms.CheckBox; $chkImp.Text = 'Wczytaj też pliki, które już są w folderze'; $chkImp.Location = "16,$y"; $chkImp.AutoSize = $true; $y += 44
$ok = New-Object Windows.Forms.Button; $ok.Text = 'Zainstaluj i uruchom'; $ok.Location = "16,$y"; $ok.Size = '200,36'
$un = New-Object Windows.Forms.Button; $un.Text = 'Odinstaluj'; $un.Location = "386,$y"; $un.Size = '100,36'
$f.Controls.AddRange(@($l1, $cmb, $l2, $txt, $bf, $l3, $txtExt, $chk, $chkImp, $ok, $un))

$script:sts = @()
function Fill { $script:sts = Stations $chk.Checked; $cmb.Items.Clear(); foreach ($s in $script:sts) { [void]$cmb.Items.Add("$($s.name)  ($($s.id))") }
  $i = 0; if ($old) { for ($k = 0; $k -lt $script:sts.Count; $k++) { if ($script:sts[$k].id -eq $old.station) { $i = $k } } }; if ($cmb.Items.Count) { $cmb.SelectedIndex = $i } }
if ($old) { $txt.Text = [string]$old.watch; $chk.Checked = [bool]$old.test; if ($old.ext) { $txtExt.Text = [string]$old.ext } }
Fill
$chk.add_CheckedChanged({ Fill })
$cmb.add_SelectedIndexChanged({ $s0 = $script:sts[$cmb.SelectedIndex]; if ($s0 -and $s0.id -like 'cnc*' -and $txtExt.Text -eq '.txt' -and -not ($old -and $old.ext)) { $txtExt.Text = '.mpr, .bpp, .nc, .txt' } })
$bf.add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = 'Folder z plikami rozkroju'; if ($txt.Text) { $d.SelectedPath = $txt.Text }; if ($d.ShowDialog() -eq 'OK') { $txt.Text = $d.SelectedPath } })
$un.add_Click({
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*KunaAgent.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  if (Test-Path $lnk) { Remove-Item $lnk -Force }
  [Windows.Forms.MessageBox]::Show('Agent zatrzymany i usunięty z autostartu.', 'KUNA') | Out-Null; $f.Close()
})
$ok.add_Click({
  if ($cmb.SelectedIndex -lt 0) { return }
  $st = $script:sts[$cmb.SelectedIndex]
  if ($txt.Text -and -not (Test-Path -LiteralPath $txt.Text)) { [Windows.Forms.MessageBox]::Show('Nie ma takiego folderu.', 'KUNA') | Out-Null; return }
  $cfg = [ordered]@{ station = $st.id; watch = $txt.Text; ext = $(if ($txtExt.Text.Trim()) { $txtExt.Text.Trim() } else { '.txt' }); test = $chk.Checked; importExisting = $chkImp.Checked; operator = $(if ($old) { [string]$old.operator } else { '' }) }
  [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
  # zatrzymaj starego agenta, zapisz skrót w Autostarcie, uruchom
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*KunaAgent.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  $sh = New-Object -ComObject WScript.Shell
  $s = $sh.CreateShortcut($lnk); $s.TargetPath = "$env:WINDIR\System32\wscript.exe"; $s.Arguments = '"' + (Join-Path $here 'Kuna.vbs') + '"'; $s.WorkingDirectory = $here; $s.Description = 'KUNA Agent'; $s.Save()
  Start-Process "$env:WINDIR\System32\wscript.exe" -ArgumentList ('"' + (Join-Path $here 'Kuna.vbs') + '"')
  [Windows.Forms.MessageBox]::Show("Gotowe. Agent działa jako: $($st.name)`nBędzie startował sam po włączeniu komputera.", 'KUNA') | Out-Null
  $f.Close()
})
[void]$f.ShowDialog()
