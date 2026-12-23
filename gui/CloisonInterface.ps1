# SPDX-License-Identifier: BSD-2-Clause
#
# Interface de phase zéro du client nomade Windows, « CloisonOS VPN » (ADR-0033,
# client-windows#4) : PowerShell 5.1 avec WPF et XAML, sans environnement d'exécution à installer.
# Processus sans privilège : il pilote le service charon-svc par swanctl.exe (VICI) et, pour
# un profil en TCP, lance le relais cloison-ikev2-tcpd en mode client.
#
# Lancement (raccourci de l'installation) :
#   conhost.exe --headless powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File "<racine>\gui\CloisonInterface.ps1"
# (conhost --headless : aucune console, même quand le Terminal Windows est le terminal par défaut)

[CmdletBinding()]
param(
	# Contrôles sans fenêtre (tests) : charge la fenêtre puis quitte.
	[switch]$SelfTest
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'CloisonNomade.psm1') -Force
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

function Show-Fatal([string]$Message) {
	if ($SelfTest) { throw $Message }
	[void][System.Windows.MessageBox]::Show($Message, 'CloisonOS VPN', 'OK', 'Error')
	exit 1
}

# --- Préalables ----------------------------------------------------------------------------
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
	Show-Fatal "PowerShell est en mode de langage restreint ($($ExecutionContext.SessionState.LanguageMode)) : l'interface de phase zéro ne peut pas s'y exécuter. L'interface v1 traitera ce cas (client-windows#5)."
}
if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
	Show-Fatal 'Lancer avec powershell.exe -STA.'
}
if ((Test-Elevated) -and -not $SelfTest) {
	Show-Fatal "L'interface ne doit pas tourner en administrateur : relancez-la depuis une session normale."
}

$paths = Get-CloisonPaths
if (-not $SelfTest) {
	foreach ($p in $paths.Swanctl, $paths.Relay, $paths.Conf) {
		if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { Show-Fatal "Installation incomplète : $p absent." }
	}
	# Rien n'est lancé depuis un dossier modifiable par un utilisateur.
	foreach ($p in $paths.Root, (Split-Path -Parent $paths.Swanctl)) {
		if (-not (Test-AdminOnlyWrite $p)) { Show-Fatal "Dossier modifiable par un utilisateur : $p. Réinstallez sous Program Files." }
	}

	# Une seule interface par session : une seconde instance lancerait un second relais.
	$script:instance = New-Object System.Threading.Mutex($false, 'Local\CloisonOS-Interface')
	if (-not $script:instance.WaitOne(0)) {
		[void][System.Windows.MessageBox]::Show("L'interface CloisonOS est déjà ouverte : son icône est dans la zone de notification (bouclier, près de l'horloge).", 'CloisonOS VPN', 'OK', 'Information')
		exit 0
	}

	# Processus laissés par une interface arrêtée brutalement (fermeture de session, mise à jour) :
	# un « swanctl --log » orphelin garde swanctl.exe ouvert et bloque une mise à jour. Seuls les
	# processus de l'utilisateur, lancés depuis bin\ et sans interface parente, sont arrêtés.
	$me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
	Get-CimInstance Win32_Process -Filter "Name='swanctl.exe' OR Name='cloison-ikev2-tcpd.exe'" -ErrorAction SilentlyContinue |
		Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith((Join-Path $paths.Root 'bin\'), [StringComparison]::OrdinalIgnoreCase) } |
		Where-Object { -not (Get-Process -Id $_.ParentProcessId -ErrorAction SilentlyContinue | Where-Object ProcessName -eq 'powershell') } |
		Where-Object { (Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid -ErrorAction SilentlyContinue).Sid -eq $me } |
		ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

# --- Fenêtre -------------------------------------------------------------------------------
$xamlText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'CloisonWindow.xaml'), [System.Text.Encoding]::UTF8)
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xamlText)))
$ui = @{}
foreach ($n in 'LogoIcone', 'NomProduit', 'VersionTexte', 'NavConnexion', 'NavDetails', 'NavParametres', 'NavAPropos',
	'PageConnexion', 'PageDetails', 'PageParametres', 'PageAPropos', 'Anneau', 'Bouclier', 'EtatTitre', 'EtatSous',
	'ProfileList', 'ImportButton', 'RemoveButton', 'ActionButton', 'StepList', 'SessionVide', 'SessionList', 'ProfileDetail', 'LogBox',
	'ThemeSystem', 'ThemeLight', 'ThemeDark', 'CloseTray', 'CloseQuit', 'NotifyCheck', 'TrayPinCheck', 'JournalEssential', 'JournalFull',
	'AboutTitle', 'ComponentList', 'SourcesButton') {
	$ui[$n] = $window.FindName($n)
	if ($null -eq $ui[$n]) { throw "élément $n absent de CloisonWindow.xaml" }
}
$rotation = $window.Resources['Rotation']
$assets = Join-Path $PSScriptRoot 'assets'
$shield = New-Object System.Windows.Media.Imaging.BitmapImage ([Uri](Join-Path $assets 'cloison-os-icone-256.png'))
$ui.LogoIcone.Source = $shield
$ui.Bouclier.Source = $shield
# Petites tailles (barre des tâches, zone de notification) : variante « bouclier seul » du kit
# de marque (docs/brand, décidée par le porteur le 2026-12-23), sur fond transparent. Le logo
# complet reste pour le raccourci et « Applications installées ».
$shieldSource = [System.Drawing.Image]::FromFile((Join-Path $assets 'cloison-os-bouclier-256.png'))
function New-ShieldBitmap([int]$Size) {
	$bmp = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
	$g = [System.Drawing.Graphics]::FromImage($bmp)
	$g.Clear([System.Drawing.Color]::Transparent)
	$g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
	# PNG du kit à la taille exacte s'il existe (16, 24, 32, 48 px : plus net qu'une réduction).
	$exact = Join-Path $assets "cloison-os-bouclier-$Size.png"
	if (Test-Path -LiteralPath $exact) {
		$img = [System.Drawing.Image]::FromFile($exact)
		$g.DrawImage($img, 0, 0, $Size, $Size)
		$img.Dispose()
	} else {
		$g.DrawImage($shieldSource, 0, 0, $Size, $Size)
	}
	$g.Dispose()
	$bmp
}
# Icône de la fenêtre (et de la barre des tâches) : bouclier en 64 px, converti pour WPF.
$iconStream = New-Object System.IO.MemoryStream
(New-ShieldBitmap 64).Save($iconStream, [System.Drawing.Imaging.ImageFormat]::Png)
$iconStream.Position = 0
$window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create($iconStream, 'None', 'OnLoad')

# --- Thèmes --------------------------------------------------------------------------------
# Couleurs de la marque (docs/brand) : marine #0A1C40, bleu #1746B8, rouge #E3051B.
$palettes = @{
	light = @{ Fond = '#F3F5F9'; Rail = '#FBFCFE'; Carte = '#FFFFFF'; Bord = '#E2E7EF'; Texte = '#0A1C40'; Discret = '#5B6B85'
		Accent = '#1746B8'; NavActif = '#E6EDFB'; Survol = '#EEF2F8'; Piste = '#E6EBF3'; Champ = '#F7F9FC'; Ok = '#1E8E3E'
		Erreur = '#E3051B'; HaloOk = '#E8F5EC'; HaloAccent = '#EAF0FC'; HaloErreur = '#FDECEE'; SurAccent = '#FFFFFF' }
	dark = @{ Fond = '#0E1526'; Rail = '#111B30'; Carte = '#16223B'; Bord = '#24324F'; Texte = '#E8EEF9'; Discret = '#93A3BF'
		Accent = '#5B8CFF'; NavActif = '#1E2D4F'; Survol = '#1B2844'; Piste = '#24324F'; Champ = '#111B30'; Ok = '#3DD07A'
		Erreur = '#FF4D5E'; HaloOk = '#15362A'; HaloAccent = '#1A2A4D'; HaloErreur = '#3A1820'; SurAccent = '#FFFFFF' }
}
$brushConverter = New-Object System.Windows.Media.BrushConverter
function Get-Brush([string]$Key) { $window.Resources[$Key] }

function Get-SystemTheme {
	# Réglage « mode des applications » de Windows : 0 = sombre.
	$v = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction SilentlyContinue
	if ($v -and $v.AppsUseLightTheme -eq 0) { 'dark' } else { 'light' }
}

function Set-Theme {
	$name = if ($settings.theme -eq 'system') { Get-SystemTheme } else { $settings.theme }
	foreach ($k in $palettes[$name].Keys) {
		$b = $brushConverter.ConvertFromString($palettes[$name][$k]); $b.Freeze()
		$window.Resources[$k] = $b
	}
	$state.Theme = $name
	Update-StateVisual
	Update-StepList
}

# --- État partagé --------------------------------------------------------------------------
$state = @{
	Current   = 'Disconnected'
	Busy      = $false     # commande de connexion ou de déconnexion en cours
	Steps     = New-Object System.Collections.Queue
	Step      = $null      # processus de l'étape en cours
	Poll      = $null      # processus d'interrogation de l'état
	Log       = $null      # processus « swanctl --log »
	Relay     = $null      # relais TCP
	Readers   = New-Object System.Collections.ArrayList
	Quitting  = $false
	LogLines  = New-Object System.Collections.Generic.Queue[string]
	Progress  = [ordered]@{}   # étape → @{ Status ; Detail }
	Failure   = ''
	Info      = $null      # informations de session (Get-TunnelInfo)
	Theme     = 'light'
	HideTipShown = $false
	Spinning  = $false
	Generation = 0       # incrémentée à chaque connexion ou déconnexion demandée
	StepArgs  = $null    # arguments de l'étape swanctl en cours
}
$maxLogLines = 800
$settingsPath = Join-Path $env:APPDATA 'CloisonOS\interface.json'
$settings = Read-CloisonSettings -Path $settingsPath

# Étapes du résumé, dans l'ordre. Le DNS est appliqué par le service (correctif 0004,
# client-windows#12), pendant l'établissement, avant la fin du tunnel.
$stepLabels = [ordered]@{ gateway = 'Passerelle jointe'; auth = 'Authentification'; address = 'Adresse attribuée'; dns = 'DNS appliqué'; tunnel = 'Tunnel établi' }
$glyphs = @{ done = [string][char]0xE73E; running = [string][char]0xE895; wait = [string][char]0xEA3A; failed = [string][char]0xE711 }
foreach ($k in $stepLabels.Keys) { $state.Progress[$k] = @{ Status = 'wait'; Detail = '' } }

function Reset-Progress {
	$state.Progress = [ordered]@{}
	foreach ($k in $stepLabels.Keys) { $state.Progress[$k] = @{ Status = 'wait'; Detail = '' } }
	$state.Failure = ''
	Update-StepList
}

function Update-StepList {
	$items = foreach ($k in $stepLabels.Keys) {
		$p = $state.Progress[$k]
		if ($null -eq $p) { $p = @{ Status = 'wait'; Detail = '' } }
		$color = switch ($p.Status) { 'done' { 'Ok' } 'running' { 'Accent' } 'failed' { 'Erreur' } default { 'Discret' } }
		[pscustomobject]@{
			Glyph   = $glyphs[$p.Status]
			Couleur = Get-Brush $color
			Libelle = $stepLabels[$k]
			Detail  = $p.Detail
			Graisse = if ($p.Status -eq 'running') { [System.Windows.FontWeights]::SemiBold } else { [System.Windows.FontWeights]::Normal }
		}
	}
	$ui.StepList.ItemsSource = @($items)
}

function Set-Progress([string]$Step, [string]$Status, [string]$Detail) {
	$p = $state.Progress[$Step]
	if ($null -eq $p) { return }
	if ($Detail) { $p.Detail = $Detail }
	if ($p.Status -eq 'done' -and $Status -eq 'running') { Update-StepList; return }
	$p.Status = $Status
	if ($Status -eq 'done') {
		# Étape suivante : en cours, sauf si déjà faite.
		$keys = @($stepLabels.Keys); $i = [array]::IndexOf($keys, $Step)
		if ($i -ge 0 -and $i + 1 -lt $keys.Count -and $state.Progress[$keys[$i + 1]].Status -eq 'wait') { $state.Progress[$keys[$i + 1]].Status = 'running' }
	}
	if ($Status -eq 'failed') { $state.Failure = "$($stepLabels[$Step]) : $Detail" }
	Update-StepList
	Update-StateVisual
}

function Update-ConnectionSteps([string]$Line) {
	if ($state.Current -ne 'Connecting') { return }
	$e = Get-ConnectionEvent -Line $Line
	if ($e) { Set-Progress $e.Step $e.Status $e.Detail }
}

# --- Journal -------------------------------------------------------------------------------
function Add-Log([string]$Line, [switch]$Service) {
	# Lignes du journal du service : en mode « Essentiel », seules les étapes IKE, la
	# configuration et le réseau du poste sont affichées.
	if ($Service -and $settings.journal -eq 'essential' -and $Line -notmatch '\[(IKE|CFG|KNL)\]') { return }
	$state.LogLines.Enqueue("$(Get-Date -Format 'HH:mm:ss')  $Line")
	while ($state.LogLines.Count -gt $maxLogLines) { [void]$state.LogLines.Dequeue() }
	$ui.LogBox.Text = ($state.LogLines.ToArray() -join "`r`n")
	$ui.LogBox.ScrollToEnd()
}

# Lecture des sorties sans bloquer la fenêtre : une lecture asynchrone par flux, relevée par
# la minuterie de l'interface (pas de fil supplémentaire, pas d'événement hors du fil WPF).
function Watch-Stream($Process, [string]$Stream, [string]$Prefix, [string]$Kind = 'step') {
	$r = if ($Stream -eq 'out') { $Process.StandardOutput } else { $Process.StandardError }
	[void]$state.Readers.Add(@{ Reader = $r; Task = $r.ReadLineAsync(); Prefix = $Prefix; Sink = $null; Kind = $Kind })
}

function Watch-Capture($Process) {
	# Sortie capturée en mémoire (interrogation de l'état), pas dans le journal.
	$sb = New-Object System.Text.StringBuilder
	[void]$state.Readers.Add(@{ Reader = $Process.StandardOutput; Task = $Process.StandardOutput.ReadLineAsync(); Prefix = $null; Sink = $sb; Kind = 'capture' })
	[void]$state.Readers.Add(@{ Reader = $Process.StandardError; Task = $Process.StandardError.ReadLineAsync(); Prefix = $null; Sink = (New-Object System.Text.StringBuilder); Kind = 'capture' })
	return $sb
}

function Update-Readers {
	foreach ($e in @($state.Readers)) {
		while ($e.Task.IsCompleted) {
			$line = $e.Task.Result
			if ($null -eq $line) { $state.Readers.Remove($e); break }
			if ($e.Sink) { [void]$e.Sink.AppendLine($line) }
			elseif ($line.Trim()) {
				if ($e.Kind -ne 'service') { Update-ConnectionSteps $line }
				Add-Log "$($e.Prefix)$line" -Service:($e.Kind -eq 'service')
			}
			$e.Task = $e.Reader.ReadLineAsync()
		}
	}
}

# --- État et affichage ---------------------------------------------------------------------
function Format-Duration([long]$Seconds) {
	$t = [TimeSpan]::FromSeconds($Seconds)
	'{0:00}:{1:00}:{2:00}' -f [math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds
}

function Set-Ring([double]$Degrees) {
	# Anneau de progression : arc de $Degrees degrés depuis le haut (0 : aucun, 360 : complet).
	if ($Degrees -le 0) { $ui.Anneau.Data = $null; return }
	if ($Degrees -ge 360) { $ui.Anneau.Data = [System.Windows.Media.Geometry]::Parse('M 95,5 A 90,90 0 1 1 94.99,5'); return }
	$rad = ($Degrees - 90) * [Math]::PI / 180
	$inv = [Globalization.CultureInfo]::InvariantCulture
	$big = if ($Degrees -gt 180) { 1 } else { 0 }
	$ui.Anneau.Data = [System.Windows.Media.Geometry]::Parse(('M 95,5 A 90,90 0 {0} 1 {1},{2}' -f $big, (95 + 90 * [Math]::Cos($rad)).ToString($inv), (95 + 90 * [Math]::Sin($rad)).ToString($inv)))
}

function Update-StateVisual {
	$res = $window.Resources
	switch ($state.Current) {
		'Connecting' {
			$color = 'Accent'; $halo = 'HaloAccent'; Set-Ring 250
			$ui.EtatTitre.Text = 'Connexion en cours…'
			$running = @($stepLabels.Keys | Where-Object { $state.Progress[$_].Status -eq 'running' }) | Select-Object -First 1
			$ui.EtatSous.Text = if ($running) { "$($stepLabels[$running])…" } else { 'Préparation' }
			$ui.ActionButton.Content = 'Annuler'
			$ui.ActionButton.Background = $res['Accent']; $ui.ActionButton.Foreground = $res['SurAccent']; $ui.ActionButton.BorderBrush = $res['Accent']
			if (-not $state.Spinning) { $rotation.Begin($window, $true); $state.Spinning = $true }
		}
		'Connected' {
			$color = 'Ok'; $halo = 'HaloOk'; Set-Ring 360
			$ui.EtatTitre.Text = 'Protégé'
			$ui.EtatSous.Text = if ($state.Info) { "Tunnel chiffré actif depuis $(Format-Duration $state.Info.Established)" } else { 'Tunnel chiffré actif' }
			$ui.ActionButton.Content = 'Se déconnecter'
			$ui.ActionButton.Background = $res['Champ']; $ui.ActionButton.Foreground = $res['Erreur']; $ui.ActionButton.BorderBrush = $res['Bord']
			if ($state.Spinning) { $rotation.Stop($window); $state.Spinning = $false }
		}
		'Error' {
			$color = 'Erreur'; $halo = 'HaloErreur'; Set-Ring 360
			$ui.EtatTitre.Text = 'Échec de la connexion'
			$ui.EtatSous.Text = if ($state.Failure) { "$($state.Failure). Détails dans « Détails et journal »." } else { 'Détails dans « Détails et journal ».' }
			$ui.ActionButton.Content = 'Réessayer'
			$ui.ActionButton.Background = $res['Accent']; $ui.ActionButton.Foreground = $res['SurAccent']; $ui.ActionButton.BorderBrush = $res['Accent']
			if ($state.Spinning) { $rotation.Stop($window); $state.Spinning = $false }
		}
		default {
			$color = 'Discret'; $halo = 'Champ'; Set-Ring 0
			$ui.EtatTitre.Text = 'Non connecté'
			$ui.EtatSous.Text = if ($null -eq $ui.ProfileList.SelectedItem) { 'Aucun profil : importez-en un avec le bouton +.' } else { 'Choisissez un profil, puis connectez-vous.' }
			$ui.ActionButton.Content = 'Se connecter'
			$ui.ActionButton.Background = $res['Accent']; $ui.ActionButton.Foreground = $res['SurAccent']; $ui.ActionButton.BorderBrush = $res['Accent']
			if ($state.Spinning) { $rotation.Stop($window); $state.Spinning = $false }
		}
	}
	$res['EtatCouleur'] = $res[$color]
	$res['Halo'] = $res[$halo]
}

function Set-State([string]$New) {
	$old = $state.Current
	$state.Current = $New
	if ($New -ne 'Connected') { $state.Info = $null; Update-Session }
	Update-StateVisual
	Update-TrayIcon
	Update-Buttons
	if ($settings.notifications -and $old -ne $New) {
		if ($New -eq 'Connected') { $notify.ShowBalloonTip(4000, 'CloisonOS VPN : protégé', "Tunnel établi ($($ui.ProfileList.SelectedItem.Label)).", 'Info') }
		elseif ($New -eq 'Disconnected' -and $old -eq 'Connected') { $notify.ShowBalloonTip(4000, 'CloisonOS VPN', 'Déconnecté.', 'Info') }
		elseif ($New -eq 'Error') { $notify.ShowBalloonTip(5000, 'CloisonOS VPN : échec', 'La connexion a échoué. Détails dans « Détails et journal ».', 'Warning') }
	}
}

function Update-Buttons {
	$hasProfile = $null -ne $ui.ProfileList.SelectedItem
	$ui.ActionButton.IsEnabled = switch ($state.Current) {
		'Connected' { -not $state.Busy }
		'Connecting' { $true }   # « Annuler » reste possible pendant la connexion
		default { $hasProfile -and -not $state.Busy }
	}
	$ui.ProfileList.IsEnabled = -not $state.Busy -and $state.Current -in 'Disconnected', 'Error'
	$ui.ImportButton.IsEnabled = -not $state.Busy -and $state.Current -in 'Disconnected', 'Error'
	$ui.RemoveButton.IsEnabled = $hasProfile -and -not $state.Busy -and $state.Current -in 'Disconnected', 'Error'
	$menuConnect.Enabled = $hasProfile -and -not $state.Busy -and $state.Current -in 'Disconnected', 'Error'
	$menuDisconnect.Enabled = $state.Current -in 'Connected', 'Connecting'
}

function Format-Networks([string[]]$Networks) {
	# Un réseau par ligne, 4 au plus ; au-delà, « , … » sur la quatrième (liste complète en info-bulle).
	$n = @($Networks)
	if ($n.Count -le 4) { return ($n -join "`n") }
	(($n[0..2] + ($n[3] + ', …')) -join "`n")
}

function Update-Session {
	$i = $state.Info
	if ($null -eq $i) { $ui.SessionList.ItemsSource = $null; $ui.SessionVide.Visibility = 'Visible'; return }
	$p = $ui.ProfileList.SelectedItem
	$v4 = @($i.Vips | Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' }) | Select-Object -First 1
	$rows = @(
		@('Passerelle', $(if ($p) { $p.Gateway } else { $i.RemoteId })),
		@('Adresse', $(if ($v4) { $v4 } else { ($i.Vips -join ', ') })),
		@('Réseaux', (Format-Networks $i.RemoteTs), ($i.RemoteTs -join "`n")),
		@('Chiffrement', $i.Suite),
		@('Reçu', (Format-CloisonBytes $i.BytesIn)),
		@('Envoyé', (Format-CloisonBytes $i.BytesOut))
	)
	$ui.SessionList.ItemsSource = @($rows | ForEach-Object {
		$tip = if ($_.Count -gt 2) { $_[2] } else { $null }
		[pscustomobject]@{ Cle = $_[0]; Valeur = $_[1]; Tip = $tip }
	})
	$ui.SessionVide.Visibility = 'Collapsed'
}

function Invoke-Swanctl([string[]]$Arguments) {
	Start-CloisonProcess -FilePath $paths.Swanctl -Arguments $Arguments -Conf $paths.Conf
}

# --- Profils -------------------------------------------------------------------------------
function Get-Profiles {
	$list = New-Object System.Collections.ArrayList
	if (-not (Test-Path -LiteralPath $paths.Profiles -PathType Container)) { return , $list }
	foreach ($d in Get-ChildItem -LiteralPath $paths.Profiles -Directory) {
		try {
			if (-not (Test-AdminOnlyWrite $d.FullName)) { throw 'dossier modifiable par un utilisateur' }
			$p = Read-CloisonProfile $d.FullName
			if ($p.Name -cne $d.Name) { throw "nom du dossier différent du nom du profil ($($p.Name))" }
			if (-not (Test-Path -LiteralPath (Join-Path $d.FullName 'swanctl.conf') -PathType Leaf)) { throw 'swanctl.conf absent : profil non importé' }
			[void]$list.Add($p)
		} catch {
			Add-Log "Profil ignoré ($($d.Name)) : $($_.Exception.Message)"
		}
	}
	return , $list
}

function Show-ProfileDetail {
	$p = $ui.ProfileList.SelectedItem
	if ($null -eq $p) { $ui.ProfileDetail.Text = 'Aucun profil importé : bouton + à côté du choix du profil (droits d''administrateur).'; return }
	$t = if ($p.Transport -eq 'tcp') { "TCP, port $($p.TcpPort), par le relais local" } else { 'UDP' }
	$ui.ProfileDetail.Text = "Profil $($p.Label) ($($p.Name)) : passerelle $($p.Gateway) ; transport $t ; réseaux : $($p.RemoteTs -join ', ')."
}

function Update-Profiles([string]$Select) {
	$script:profiles = Get-Profiles
	$ui.ProfileList.ItemsSource = $script:profiles
	$i = -1
	for ($k = 0; $k -lt $script:profiles.Count; $k++) { if ($script:profiles[$k].Name -ceq $Select) { $i = $k } }
	if ($i -lt 0 -and $script:profiles.Count -gt 0) { $i = 0 }
	$ui.ProfileList.SelectedIndex = $i
	Show-ProfileDetail
	Update-StateVisual
	Update-Buttons
}

# --- Import et suppression de profils (outils lancés avec élévation) ----------------------
function Show-Message([string]$Text, [string]$Icon = 'Information') {
	[void][System.Windows.MessageBox]::Show($window, $Text, 'CloisonOS VPN', 'OK', $Icon)
}

function Invoke-ElevatedTool([string]$Tool, [string[]]$ToolArgs) {
	<#
	Lance un outil de tools\ avec élévation (invite UAC), sans console (conhost --headless).
	L'outil écrit son résultat (« OK : … » ou « ERREUR : … ») dans un fichier temporaire de
	l'utilisateur. Arguments : chemins choisis par l'utilisateur et noms validés ; un guillemet
	(impossible dans un nom de fichier Windows) ou une barre oblique inverse finale, qui
	casseraient la ligne de commande, sont refusés.
	#>
	$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
	$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
	$result = Join-Path ([System.IO.Path]::GetTempPath()) ('cloison-' + [guid]::NewGuid().ToString() + '.txt')
	$all = @('--headless', $ps, '-NoProfile', '-ExecutionPolicy', 'RemoteSigned', '-File', (Join-Path $paths.Root "tools\$Tool")) + $ToolArgs + @('-ResultFile', $result)
	foreach ($a in $all) {
		if ($a -match '"' -or $a.EndsWith('\')) { return @{ Ok = $false; Message = "argument refusé : $a" } }
	}
	$line = ($all | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
	try {
		$proc = Start-Process -FilePath $conhost -ArgumentList $line -Verb RunAs -Wait -PassThru
	} catch {
		return @{ Ok = $false; Message = 'Opération annulée : élévation refusée.' }
	}
	$msg = "aucun résultat (code $($proc.ExitCode))"
	if (Test-Path -LiteralPath $result) {
		$msg = [System.IO.File]::ReadAllText($result, [System.Text.Encoding]::UTF8)
		Remove-Item -LiteralPath $result -Force -ErrorAction SilentlyContinue
	}
	@{ Ok = $msg.StartsWith('OK'); Message = ($msg -replace '^(OK|ERREUR) : ', '') }
}

function Select-File([string]$Title, [string]$Filter, [string]$Directory) {
	$d = New-Object Microsoft.Win32.OpenFileDialog
	$d.Title = $Title; $d.Filter = $Filter
	if ($Directory) { $d.InitialDirectory = $Directory }
	if ($d.ShowDialog($window)) { return $d.FileName }
	$null
}

function Import-ProfileFromUi {
	$file = Select-File 'Profil CloisonOS : choisir profile.json' 'Profil CloisonOS (profile.json)|profile.json'
	if (-not $file) { return }
	$dir = Split-Path -Parent $file
	try { $prof = Read-CloisonProfile $dir } catch { Show-Message "Profil refusé : $($_.Exception.Message)" 'Warning'; return }
	# Certificat et clé du poste : pris dans le dossier du profil s'ils y sont seuls, sinon demandés.
	$certs = @(Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Extension -in '.crt', '.pem', '.der' -and $_.Name -ne $prof.Ca })
	$keys = @(Get-ChildItem -LiteralPath $dir -File -Filter '*.key')
	$cert = if ($certs.Count -eq 1) { $certs[0].FullName } else { Select-File 'Certificat du poste' 'Certificat (*.crt, *.pem, *.der)|*.crt;*.pem;*.der' $dir }
	if (-not $cert) { return }
	$key = if ($keys.Count -eq 1) { $keys[0].FullName } else { Select-File 'Clé privée du poste' 'Clé privée (*.key, *.pem)|*.key;*.pem' $dir }
	if (-not $key) { return }
	$toolArgs = @('-Source', $dir, '-Certificate', $cert, '-Key', $key, '-User', [System.Security.Principal.WindowsIdentity]::GetCurrent().Name)
	if (@($script:profiles | Where-Object { $_.Name -ceq $prof.Name }).Count -gt 0) {
		$r = [System.Windows.MessageBox]::Show($window, "Le profil « $($prof.Label) » existe déjà. Le remplacer ?", 'CloisonOS VPN', 'YesNo', 'Question')
		if ($r -ne 'Yes') { return }
		$toolArgs += '-Force'
	}
	Add-Log "Import du profil $($prof.Name) (élévation demandée)."
	$res = Invoke-ElevatedTool 'Import-CloisonProfile.ps1' $toolArgs
	Add-Log "Import : $($res.Message)"
	if ($res.Ok) { Update-Profiles $prof.Name; Show-Message "Profil « $($prof.Label) » importé." }
	else { Show-Message "Import impossible : $($res.Message)" 'Warning' }
}

function Remove-ProfileFromUi {
	$p = $ui.ProfileList.SelectedItem
	if ($null -eq $p) { return }
	if ($state.Current -in 'Connected', 'Connecting') { Show-Message 'Déconnectez-vous avant de supprimer ce profil.' 'Warning'; return }
	$r = [System.Windows.MessageBox]::Show($window, "Supprimer le profil « $($p.Label) » et sa clé ?", 'CloisonOS VPN', 'YesNo', 'Warning')
	if ($r -ne 'Yes') { return }
	Add-Log "Suppression du profil $($p.Name) (élévation demandée)."
	$res = Invoke-ElevatedTool 'Remove-CloisonProfile.ps1' @('-Name', $p.Name)
	Add-Log "Suppression : $($res.Message)"
	if ($res.Ok) { Update-Profiles ''; Show-Message "Profil « $($p.Label) » supprimé." }
	else { Show-Message "Suppression impossible : $($res.Message)" 'Warning' }
}

# --- Connexion et déconnexion --------------------------------------------------------------
# Une suite d'étapes exécutées l'une après l'autre ; un échec arrête la suite.
function Start-Steps([object[]]$Steps) {
	$state.Steps.Clear()
	foreach ($s in $Steps) { $state.Steps.Enqueue($s) }
	$state.Busy = $true
	Update-Buttons
	Start-NextStep
}

function Start-NextStep {
	if ($state.Steps.Count -eq 0) {
		# Fin de la séquence : toute interrogation encore en route date d'avant, elle est périmée.
		$state.Generation++
		$state.Busy = $false; $state.Step = $null; $state.StepArgs = $null; Update-Buttons; return
	}
	$s = $state.Steps.Dequeue()
	if ($s -is [scriptblock]) { & $s; Start-NextStep; return }
	Add-Log "> swanctl $($s -join ' ')"
	$state.StepArgs = $s
	$state.Step = Invoke-Swanctl $s
	Watch-Stream $state.Step 'out' '  '
	Watch-Stream $state.Step 'err' '  '
}

function Update-Step {
	if ($null -eq $state.Step -or -not $state.Step.HasExited) { return }
	$code = $state.Step.ExitCode
	$state.Step = $null
	if ($code -ne 0 -and $state.StepArgs -and $state.StepArgs[0] -eq '--terminate') {
		# Tunnel déjà fermé (ou jamais établi, après « Annuler ») : rien à fermer, pas une erreur.
		Add-Log 'Aucun tunnel à fermer.'
		Start-NextStep
		return
	}
	if ($code -ne 0) {
		Add-Log "Échec de l'étape (code $code)."
		$state.Steps.Clear()
		$state.Busy = $false
		Stop-Relay
		if ($state.Current -eq 'Connecting') {
			# Étape en cours marquée en échec si aucune ligne ne l'a déjà fait.
			$running = @($stepLabels.Keys | Where-Object { $state.Progress[$_].Status -eq 'running' }) | Select-Object -First 1
			if ($running -and -not $state.Failure) { Set-Progress $running 'failed' 'voir le journal' }
		}
		Set-State 'Error'
		return
	}
	Start-NextStep
}

function Start-Relay($p) {
	Stop-Relay
	$gw = if ($p.Gateway -match ':') { "[$($p.Gateway)]:$($p.TcpPort)" } else { "$($p.Gateway):$($p.TcpPort)" }
	Add-Log "Relais TCP : 127.0.0.1:$RelayPort vers $gw"
	$state.Relay = Start-CloisonProcess -FilePath $paths.Relay -Arguments @('client', '--listen', "127.0.0.1:$RelayPort", '--gateway', $gw)
	Watch-Stream $state.Relay 'out' 'relais : ' 'relay'
	Watch-Stream $state.Relay 'err' 'relais : ' 'relay'
}

function Stop-ChildProcess($Process) {
	# Le processus peut s'être arrêté entre le test et l'arrêt : ce n'est pas une erreur.
	if ($null -eq $Process -or $Process.HasExited) { return }
	try { $Process.Kill() } catch [System.InvalidOperationException] { Write-Verbose "déjà arrêté : $($_.Exception.Message)" }
}

function Stop-Relay {
	if ($state.Relay -and -not $state.Relay.HasExited) {
		Stop-ChildProcess $state.Relay
		Add-Log 'Relais TCP arrêté.'
	}
	$state.Relay = $null
}

function Connect-Profile {
	$p = $ui.ProfileList.SelectedItem
	if ($null -eq $p) { return }
	$conf = Join-Path $p.Directory 'swanctl.conf'
	$steps = @(
		# Crédits et connexion du seul profil choisi ; les anciens crédits sont retirés.
		, @('--load-all', '--clear', '--file', $conf)
	)
	if ($p.Transport -eq 'tcp') { $steps += , ({ Start-Relay $ui.ProfileList.SelectedItem }) }
	$steps += , @('--initiate', '--child', $p.Name, '--timeout', '30')
	$state.Generation++
	Reset-Progress
	$state.Progress['gateway'].Status = 'running'
	$state.Progress['gateway'].Detail = if ($p.Transport -eq 'tcp') { "TCP, $($p.Gateway):$($p.TcpPort)" } else { "UDP, $($p.Gateway)" }
	Set-State 'Connecting'
	Update-StepList
	Start-Steps $steps
}

function Disconnect-Profile([switch]$ThenQuit) {
	# Déconnexion déjà en cours : rien à faire (ne pas interrompre --terminate).
	if ($state.Busy -and $state.StepArgs -and $state.StepArgs[0] -eq '--terminate') { return }
	# Pendant une connexion : l'étape en cours est arrêtée (« Annuler »).
	if ($state.Busy -and $state.Step) { Stop-ChildProcess $state.Step; $state.Step = $null; $state.Steps.Clear(); $state.Busy = $false }
	$state.Generation++
	$p = $ui.ProfileList.SelectedItem
	$steps = @()
	if ($p) { $steps += , @('--terminate', '--ike', $p.Name, '--timeout', '10') }
	$steps += , ({ Stop-Relay; Reset-Progress; Set-State 'Disconnected' })
	if ($ThenQuit) { $steps += , ({ $state.Quitting = $true; $window.Close() }) }
	Start-Steps $steps
}

function Invoke-Action {
	switch ($state.Current) {
		'Connected' { Disconnect-Profile }
		'Connecting' { Add-Log 'Connexion annulée.'; Disconnect-Profile }
		default { Connect-Profile }
	}
}

function Exit-Interface {
	if ($state.Current -in 'Connected', 'Connecting') { Disconnect-Profile -ThenQuit }
	else { $state.Quitting = $true; $window.Close() }
}

# --- Interrogations périodiques ------------------------------------------------------------
function Update-Poll {
	$p = $ui.ProfileList.SelectedItem
	if ($state.Poll) {
		if (-not $state.Poll.Process.HasExited) { return }
		Update-Readers
		$raw = $state.Poll.Output.ToString()
		$gen = $state.Poll.Generation
		$state.Poll = $null
		# Interrogation lancée avant une connexion ou une déconnexion : résultat périmé, ignoré.
		if ($gen -ne $state.Generation) { return }
		if ($p -and -not $state.Busy -and $state.Current -ne 'Error') {
			$s = Get-TunnelState -Raw $raw -Name $p.Name
			if ($s -ne $state.Current) {
				if ($s -eq 'Disconnected' -and $state.Current -eq 'Connected') { Add-Log 'Tunnel fermé.'; Stop-Relay }
				if ($s -eq 'Connected') { foreach ($k in $stepLabels.Keys) { if ($state.Progress[$k].Status -ne 'done') { $state.Progress[$k].Status = 'done' } }; Update-StepList }
				Set-State $s
			}
		}
		if ($state.Current -eq 'Connected') {
			$state.Info = Get-TunnelInfo -Raw $raw -Name $p.Name
			Update-Session
			Update-StateVisual
		}
		# Relais TCP arrêté pendant une connexion : le tunnel ne peut plus passer.
		if (-not $state.Busy -and $p -and $p.Transport -eq 'tcp' -and $state.Current -eq 'Connected' -and ($null -eq $state.Relay -or $state.Relay.HasExited)) {
			Add-Log 'Relais TCP arrêté : déconnexion.'
			Disconnect-Profile
		}
		return
	}
	# Pas d'interrogation pendant une connexion ou une déconnexion : son résultat serait périmé.
	if ($null -eq $p -or $state.Busy) { return }
	$proc = Invoke-Swanctl @('--list-sas', '--ike', $p.Name, '--raw')
	$state.Poll = @{ Process = $proc; Output = (Watch-Capture $proc); Generation = $state.Generation }
}

function Update-LogStream {
	# « swanctl --log » relaie le journal du service ; relancé si le service redémarre.
	if ($state.Log -and -not $state.Log.HasExited) { return }
	$state.Log = Invoke-Swanctl @('--log')
	Watch-Stream $state.Log 'out' '' 'service'
	Watch-Stream $state.Log 'err' '' 'service'
}

# --- Pages ---------------------------------------------------------------------------------
function Show-Page([string]$Name) {
	foreach ($n in 'PageConnexion', 'PageDetails', 'PageParametres', 'PageAPropos') {
		$ui[$n].Visibility = if ($n -eq $Name) { 'Visible' } else { 'Collapsed' }
	}
	if ($Name -eq 'PageAPropos') { Show-About }
}

function Show-About {
	if ($ui.ComponentList.ItemsSource) { return }
	try {
		$info = Read-CloisonComponents -Directory $paths.Licenses
	} catch {
		$ui.AboutTitle.Text = "Liste des licences illisible : $($_.Exception.Message). Les textes sont dans $($paths.Licenses)."
		$ui.SourcesButton.IsEnabled = $false
		return
	}
	$ui.AboutTitle.Text = 'CloisonOS VPN, version {0}' -f $info.Version
	# Accordéon : chaque composant porte son texte, affiché quand il est déplié (un seul à la fois).
	$ui.ComponentList.ItemsSource = @($info.Components | ForEach-Object {
		# Texte borné : un fichier de licence ne dépasse pas quelques dizaines de Kio.
		$f = Get-Item -LiteralPath $_.Path
		$text = if ($f.Length -le 1MB) { [System.IO.File]::ReadAllText($_.Path, [System.Text.Encoding]::UTF8) } else { "Fichier trop grand : $($_.Path)" }
		$_ | Add-Member -NotePropertyName Text -NotePropertyValue $text -PassThru
	})
	# Tout replié au départ : la liste entière est visible sans défilement.
	$ui.ComponentList.SelectedIndex = -1
	$script:sourcesUrl = $info.Sources
	$ui.SourcesButton.ToolTip = $info.Sources
}

function Switch-License($e) {
	# Un clic sur l'en-tête d'un composant déjà déplié le replie (hors du texte de licence).
	$o = $e.OriginalSource -as [System.Windows.DependencyObject]
	while ($o -and $o -isnot [System.Windows.Controls.ListBoxItem]) {
		if ($o -is [System.Windows.Controls.TextBox] -or $o -is [System.Windows.Controls.Primitives.ScrollBar]) { return }
		$o = if ($o -is [System.Windows.Media.Visual] -or $o -is [System.Windows.Media.Media3D.Visual3D]) { [System.Windows.Media.VisualTreeHelper]::GetParent($o) } else { [System.Windows.LogicalTreeHelper]::GetParent($o) }
	}
	if ($o -and $o.IsSelected) { $o.IsSelected = $false; $e.Handled = $true }
}

# --- Paramètres ----------------------------------------------------------------------------
function Show-Settings {
	$ui.ThemeSystem.IsChecked = $settings.theme -eq 'system'
	$ui.ThemeLight.IsChecked = $settings.theme -eq 'light'
	$ui.ThemeDark.IsChecked = $settings.theme -eq 'dark'
	$ui.CloseTray.IsChecked = $settings.close -eq 'tray'
	$ui.CloseQuit.IsChecked = $settings.close -eq 'quit'
	$ui.NotifyCheck.IsChecked = [bool]$settings.notifications
	$ui.TrayPinCheck.IsChecked = [bool]$settings.trayPinned
	$ui.JournalEssential.IsChecked = $settings.journal -eq 'essential'
	$ui.JournalFull.IsChecked = $settings.journal -eq 'full'
}

function Set-Setting([string]$Key, $Value) {
	if ($settings.$Key -eq $Value) { return }
	$settings.$Key = $Value
	try { Save-CloisonSettings -Path $settingsPath -Settings $settings } catch { Add-Log "Paramètres non enregistrés : $($_.Exception.Message)" }
	if ($Key -eq 'theme') { Set-Theme }
	if ($Key -eq 'trayPinned') { Set-TrayPromotion }
}

# --- Zone de notification ------------------------------------------------------------------
# Bouclier seul (variante petite taille, voir New-ShieldBitmap) et pastille de couleur selon
# l'état ; quatre icônes créées une fois, à la taille des petites icônes de Windows, sur un
# fond explicitement transparent (sinon les pixels non dessinés sont quelconques).
function New-StateIcon([string]$Color, [string]$Glyph) {
	# Pastille d'état à la manière de Windows Defender : environ 60 % de l'icône, en bas à
	# droite, avec un symbole blanc (coche : connecté ; croix : échec).
	$size = [Math]::Max(16, [System.Windows.Forms.SystemInformation]::SmallIconSize.Width)
	$bmp = New-ShieldBitmap $size
	$g = [System.Drawing.Graphics]::FromImage($bmp)
	$g.SmoothingMode = 'AntiAlias'; $g.PixelOffsetMode = 'HighQuality'
	if ($Color) {
		$d = [single][Math]::Round($size * 0.6); $o = [single]($size - $d)
		$g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.ColorTranslator]::FromHtml($Color))), $o, $o, $d, $d)
		$pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::White), ([single][Math]::Max(1.3, $d * 0.16))
		$pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
		$pt = { param($x, $y) New-Object System.Drawing.PointF ([single]($o + $d * $x)), ([single]($o + $d * $y)) }
		if ($Glyph -eq 'check') { $g.DrawLines($pen, [System.Drawing.PointF[]]@((& $pt 0.27 0.52), (& $pt 0.44 0.69), (& $pt 0.74 0.34))) }
		if ($Glyph -eq 'cross') { $g.DrawLine($pen, (& $pt 0.32 0.32), (& $pt 0.68 0.68)); $g.DrawLine($pen, (& $pt 0.68 0.32), (& $pt 0.32 0.68)) }
		$pen.Dispose()
	}
	$g.Dispose()
	[System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}
$trayIcons = @{
	Disconnected = New-StateIcon ''
	Connecting   = New-StateIcon '#F5A623'
	Connected    = New-StateIcon '#22A045' 'check'
	Error        = New-StateIcon '#E3051B' 'cross'
}
$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = $trayIcons.Disconnected
$notify.Text = 'CloisonOS VPN'
function Set-TrayPromotion {
	# Windows 11 range une nouvelle icône derrière la flèche ^ ; l'utilisateur peut l'afficher près
	# de l'horloge (Paramètres > Personnalisation > Barre des tâches). Ce choix est stocké pour
	# l'utilisateur dans HKCU\Control Panel\NotifyIconSettings (IsPromoted). Seule l'entrée de
	# l'icône CloisonOS est touchée, selon le paramètre « trayPinned ». Réglage non documenté :
	# sans effet ailleurs que sous Windows 11.
	$root = 'HKCU:\Control Panel\NotifyIconSettings'
	if (-not (Test-Path -LiteralPath $root)) { return }
	foreach ($k in Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue) {
		$p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
		if ($p -and $p.PSObject.Properties['ExecutablePath'] -and $p.PSObject.Properties['InitialTooltip'] -and
			$p.ExecutablePath -like '*\WindowsPowerShell\v1.0\powershell.exe' -and $p.InitialTooltip -like 'CloisonOS*') {
			Set-ItemProperty -LiteralPath $k.PSPath -Name IsPromoted -Value ([int][bool]$settings.trayPinned) -Type DWord -ErrorAction SilentlyContinue
		}
	}
}

function Update-TrayIcon {
	$notify.Icon = $trayIcons[$state.Current]
	$label = switch ($state.Current) { 'Connected' { 'protégé' } 'Connecting' { 'connexion en cours' } 'Error' { 'échec' } default { 'non connecté' } }
	$notify.Text = "CloisonOS VPN : $label"
}
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menuOpen = $menu.Items.Add('Ouvrir')
$menuConnect = $menu.Items.Add('Se connecter')
$menuDisconnect = $menu.Items.Add('Se déconnecter')
$menuAbout = $menu.Items.Add('À propos et licences')
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$menuQuit = $menu.Items.Add('Quitter')
$notify.ContextMenuStrip = $menu

if ($SelfTest) {
	# Contrôles sans fenêtre : thèmes, états, étapes et pages se construisent sans erreur.
	foreach ($t in 'light', 'dark') {
		$settings.theme = $t; Set-Theme
		Reset-Progress; Set-Progress 'gateway' 'done' 'TCP, passerelle:443'; Set-Progress 'auth' 'failed' 'test'
		foreach ($s in 'Disconnected', 'Connecting', 'Connected', 'Error') { $state.Current = $s; Update-StateVisual }
	}
	foreach ($pg in 'PageConnexion', 'PageDetails', 'PageParametres') { Show-Page $pg }
	Show-Settings
	$window.Close()
	$notify.Dispose()
	Write-Output 'SelfTest : fenêtre chargée'
	return
}

Set-TrayPromotion
$notify.Visible = $true
$showWindow = { $window.Show(); $window.WindowState = 'Normal'; [void]$window.Activate() }
$notify.add_DoubleClick($showWindow)
$menuOpen.add_Click($showWindow)
$menuConnect.add_Click({ Connect-Profile })
$menuDisconnect.add_Click({ Invoke-Action })
$menuAbout.add_Click({ & $showWindow; $ui.NavAPropos.IsChecked = $true })
$menuQuit.add_Click({ Exit-Interface })

# --- Événements de la fenêtre --------------------------------------------------------------
$ui.ActionButton.add_Click({ Invoke-Action })
$ui.ImportButton.add_Click({ Import-ProfileFromUi })
$ui.RemoveButton.add_Click({ Remove-ProfileFromUi })
$ui.ProfileList.add_SelectionChanged({ Show-ProfileDetail; Reset-Progress; Set-State 'Disconnected' })
$ui.NavConnexion.add_Checked({ Show-Page 'PageConnexion' })
$ui.NavDetails.add_Checked({ Show-Page 'PageDetails' })
$ui.NavParametres.add_Checked({ Show-Page 'PageParametres' })
$ui.NavAPropos.add_Checked({ Show-Page 'PageAPropos' })
$ui.ComponentList.add_PreviewMouseLeftButtonDown({ Switch-License $args[1] })
# Adresse vérifiée par Read-CloisonComponents (versions CloisonOS sur GitHub seulement).
$ui.SourcesButton.add_Click({ if ($script:sourcesUrl) { Start-Process $script:sourcesUrl } })
$ui.ThemeSystem.add_Checked({ Set-Setting 'theme' 'system' })
$ui.ThemeLight.add_Checked({ Set-Setting 'theme' 'light' })
$ui.ThemeDark.add_Checked({ Set-Setting 'theme' 'dark' })
$ui.CloseTray.add_Checked({ Set-Setting 'close' 'tray' })
$ui.CloseQuit.add_Checked({ Set-Setting 'close' 'quit' })
$ui.NotifyCheck.add_Click({ Set-Setting 'notifications' ([bool]$ui.NotifyCheck.IsChecked) })
$ui.TrayPinCheck.add_Click({ Set-Setting 'trayPinned' ([bool]$ui.TrayPinCheck.IsChecked) })
$ui.JournalEssential.add_Checked({ Set-Setting 'journal' 'essential' })
$ui.JournalFull.add_Checked({ Set-Setting 'journal' 'full' })

# La croix range la fenêtre (ou quitte, selon les paramètres) ; « Quitter » arrête l'interface.
$window.add_Closing({
	# $args[1] : CancelEventArgs de l'événement Closing.
	if ($state.Quitting) { return }
	$args[1].Cancel = $true
	if ($settings.close -eq 'quit') { Exit-Interface; return }
	$window.Hide()
	# La croix range la fenêtre : le dire la première fois, sinon l'utilisateur croit avoir quitté.
	if (-not $state.HideTipShown) {
		$state.HideTipShown = $true
		$notify.ShowBalloonTip(8000, 'CloisonOS VPN reste actif', "L'interface continue dans la zone de notification. Pour la quitter : clic droit sur le bouclier, puis « Quitter ». Réglable dans les Paramètres.", 'Info')
	}
})

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(500)
$tick = 0
$timer.add_Tick({
	try {
		Update-Readers
		Update-Step
		$script:tick++
		if ($script:tick % 4 -eq 0) { Update-Poll; Update-LogStream }
		# L'entrée de l'icône n'existe qu'après sa première apparition : promotion reprise une fois.
		if ($script:tick -eq 6) { Set-TrayPromotion }
		# Thème « Système » : suit un changement de Windows en cours de session.
		if ($script:tick % 10 -eq 0 -and $settings.theme -eq 'system' -and (Get-SystemTheme) -ne $state.Theme) { Set-Theme }
	} catch {
		Add-Log "Erreur interne : $($_.Exception.Message)"
	}
})

# --- Démarrage -----------------------------------------------------------------------------
Set-Theme
Show-Settings
try { $ui.VersionTexte.Text = 'Version ' + (Read-CloisonComponents -Directory $paths.Licenses).Version } catch { $ui.VersionTexte.Text = '' }
Update-Profiles ''
Reset-Progress
Set-State 'Disconnected'
Add-Log "Interface démarrée ; $($script:profiles.Count) profil(s)."
Update-LogStream
$timer.Start()

try {
	$app = New-Object System.Windows.Application
	$app.ShutdownMode = 'OnExplicitShutdown'
	$window.add_Closed({ $app.Shutdown() })
	$window.Show()
	[void]$window.Activate()
	[void]$app.Run()
} finally {
	$timer.Stop()
	Stop-Relay
	Stop-ChildProcess $state.Log
	Stop-ChildProcess $state.Step
	if ($state.Poll) { Stop-ChildProcess $state.Poll.Process }
	$notify.Visible = $false
	$notify.Dispose()
}
