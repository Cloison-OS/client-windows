# SPDX-License-Identifier: BSD-2-Clause
#
# Interface de phase zéro du client nomade Windows (ADR-0033, client-windows#4) :
# PowerShell 5.1 avec WPF et XAML, sans environnement d'exécution à installer.
# Processus sans privilège : il pilote le service charon-svc par swanctl.exe (VICI) et, pour
# un profil en TCP, lance le relais cloison-ikev2-tcpd en mode client.
#
# Lancement (raccourci de l'installation) :
#   powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "<racine>\gui\CloisonInterface.ps1"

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
	[void][System.Windows.MessageBox]::Show($Message, 'CloisonOS : accès nomade', 'OK', 'Error')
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
		[void][System.Windows.MessageBox]::Show("L'interface CloisonOS est déjà ouverte : son icône est dans la zone de notification (bouclier, près de l'horloge).", 'CloisonOS : accès nomade', 'OK', 'Information')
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
$reader = New-Object System.Xml.XmlNodeReader ([xml]$xamlText)
$window = [Windows.Markup.XamlReader]::Load($reader)
$ui = @{}
foreach ($n in 'ProfileList', 'ProfileDetail', 'StateLight', 'StateText', 'ConnectButton', 'DisconnectButton', 'LogBox', 'AboutButton') {
	$ui[$n] = $window.FindName($n)
	if ($null -eq $ui[$n]) { throw "élément $n absent de CloisonWindow.xaml" }
}

# --- Fenêtre « À propos et licences » ---------------------------------------------------------
$aboutXaml = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'CloisonAbout.xaml'), [System.Text.Encoding]::UTF8)
function New-AboutWindow {
	$w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$aboutXaml)))
	$a = @{ Window = $w }
	foreach ($n in 'AboutTitle', 'ComponentList', 'LicenseText', 'SourcesButton', 'CloseAboutButton') {
		$a[$n] = $w.FindName($n)
		if ($null -eq $a[$n]) { throw "élément $n absent de CloisonAbout.xaml" }
	}
	$a
}

function Show-About {
	try {
		$info = Read-CloisonComponents -Directory $paths.Licenses
	} catch {
		[void][System.Windows.MessageBox]::Show("Liste des licences illisible : $($_.Exception.Message)`nLes textes sont dans $($paths.Licenses).", 'CloisonOS : à propos et licences', 'OK', 'Warning')
		return
	}
	$a = New-AboutWindow
	$a.AboutTitle.Text = '{0}, version {1}' -f $info.Product, $info.Version
	$a.ComponentList.ItemsSource = $info.Components
	$a.ComponentList.add_SelectionChanged({
		$c = $a.ComponentList.SelectedItem
		if ($null -eq $c) { return }
		# Texte borné : un fichier de licence ne dépasse pas quelques dizaines de Kio.
		$f = Get-Item -LiteralPath $c.Path
		$a.LicenseText.Text = if ($f.Length -le 1MB) { [System.IO.File]::ReadAllText($c.Path, [System.Text.Encoding]::UTF8) } else { "Fichier trop grand : $($c.Path)" }
		$a.LicenseText.ScrollToHome()
	}.GetNewClosure())
	$a.ComponentList.SelectedIndex = 0
	$sources = $info.Sources
	$a.SourcesButton.ToolTip = $sources
	# Adresse vérifiée par Read-CloisonComponents (versions CloisonOS sur GitHub seulement).
	$a.SourcesButton.add_Click({ Start-Process $sources }.GetNewClosure())
	$w = $a.Window
	$a.CloseAboutButton.add_Click({ $w.Close() }.GetNewClosure())
	if ($window.IsVisible) { $w.Owner = $window } else { $w.WindowStartupLocation = 'CenterScreen' }
	[void]$w.ShowDialog()
}

if ($SelfTest) {
	$window.Close()
	[void](New-AboutWindow)
	Write-Output 'SelfTest : fenêtre chargée'
	return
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
}
$maxLogLines = 500

function Add-Log([string]$Line) {
	$state.LogLines.Enqueue("$(Get-Date -Format 'HH:mm:ss')  $Line")
	while ($state.LogLines.Count -gt $maxLogLines) { [void]$state.LogLines.Dequeue() }
	$ui.LogBox.Text = ($state.LogLines.ToArray() -join "`r`n")
	$ui.LogBox.ScrollToEnd()
}

# Lecture des sorties sans bloquer la fenêtre : une lecture asynchrone par flux, relevée par
# la minuterie de l'interface (pas de fil supplémentaire, pas d'événement hors du fil WPF).
function Watch-Stream($Process, [string]$Stream, [string]$Prefix) {
	$r = if ($Stream -eq 'out') { $Process.StandardOutput } else { $Process.StandardError }
	[void]$state.Readers.Add(@{ Reader = $r; Task = $r.ReadLineAsync(); Prefix = $Prefix; Sink = $null })
}

function Watch-Capture($Process) {
	# Sortie capturée en mémoire (interrogation de l'état), pas dans le journal.
	$sb = New-Object System.Text.StringBuilder
	[void]$state.Readers.Add(@{ Reader = $Process.StandardOutput; Task = $Process.StandardOutput.ReadLineAsync(); Prefix = $null; Sink = $sb })
	[void]$state.Readers.Add(@{ Reader = $Process.StandardError; Task = $Process.StandardError.ReadLineAsync(); Prefix = $null; Sink = (New-Object System.Text.StringBuilder) })
	return $sb
}

function Update-Readers {
	foreach ($e in @($state.Readers)) {
		while ($e.Task.IsCompleted) {
			$line = $e.Task.Result
			if ($null -eq $line) { $state.Readers.Remove($e); break }
			if ($e.Sink) { [void]$e.Sink.AppendLine($line) } elseif ($line.Trim()) { Add-Log "$($e.Prefix)$line" }
			$e.Task = $e.Reader.ReadLineAsync()
		}
	}
}

function Set-State([string]$New) {
	$state.Current = $New
	$label, $color = switch ($New) {
		'Connected'  { 'Connecté', 'ForestGreen' }
		'Connecting' { 'Connexion en cours', 'DarkOrange' }
		'Error'      { 'Erreur (voir le journal)', 'Firebrick' }
		default      { 'Déconnecté', 'Gray' }
	}
	$ui.StateText.Text = $label
	$ui.StateLight.Fill = [System.Windows.Media.Brushes]::$color
	$notify.Text = "CloisonOS : $label"
	Update-Buttons
}

function Update-Buttons {
	$hasProfile = $null -ne $ui.ProfileList.SelectedItem
	$ui.ConnectButton.IsEnabled = $hasProfile -and -not $state.Busy -and $state.Current -in 'Disconnected', 'Error'
	$ui.DisconnectButton.IsEnabled = -not $state.Busy -and $state.Current -in 'Connected', 'Connecting'
	$ui.ProfileList.IsEnabled = -not $state.Busy -and $state.Current -in 'Disconnected', 'Error'
	$menuConnect.Enabled = $ui.ConnectButton.IsEnabled
	$menuDisconnect.Enabled = $ui.DisconnectButton.IsEnabled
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
	if ($null -eq $p) { $ui.ProfileDetail.Text = 'Aucun profil importé (tools\Import-CloisonProfile.ps1, en administrateur).'; return }
	$t = if ($p.Transport -eq 'tcp') { "TCP, port $($p.TcpPort), par le relais local" } else { 'UDP' }
	$ui.ProfileDetail.Text = "Passerelle $($p.Gateway) ; transport $t ; réseaux : $($p.RemoteTs -join ', ')."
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
	if ($state.Steps.Count -eq 0) { $state.Busy = $false; $state.Step = $null; Update-Buttons; return }
	$s = $state.Steps.Dequeue()
	if ($s -is [scriptblock]) { & $s; Start-NextStep; return }
	Add-Log "> swanctl $($s -join ' ')"
	$state.Step = Invoke-Swanctl $s
	Watch-Stream $state.Step 'out' '  '
	Watch-Stream $state.Step 'err' '  '
}

function Update-Step {
	if ($null -eq $state.Step -or -not $state.Step.HasExited) { return }
	$code = $state.Step.ExitCode
	$state.Step = $null
	if ($code -ne 0) {
		Add-Log "Échec de l'étape (code $code)."
		$state.Steps.Clear()
		$state.Busy = $false
		Stop-Relay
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
	Watch-Stream $state.Relay 'out' 'relais : '
	Watch-Stream $state.Relay 'err' 'relais : '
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
	Set-State 'Connecting'
	Start-Steps $steps
}

function Disconnect-Profile([switch]$ThenQuit) {
	$p = $ui.ProfileList.SelectedItem
	$steps = @()
	if ($p) { $steps += , @('--terminate', '--ike', $p.Name, '--timeout', '10') }
	$steps += , ({ Stop-Relay })
	if ($ThenQuit) { $steps += , ({ $state.Quitting = $true; $window.Close() }) }
	Start-Steps $steps
}

# --- Interrogations périodiques ------------------------------------------------------------
function Update-Poll {
	$p = $ui.ProfileList.SelectedItem
	if ($state.Poll) {
		if (-not $state.Poll.Process.HasExited) { return }
		Update-Readers
		$raw = $state.Poll.Output.ToString()
		$state.Poll = $null
		if ($p -and -not $state.Busy -and $state.Current -ne 'Error') {
			$s = Get-TunnelState -Raw $raw -Name $p.Name
			if ($s -ne $state.Current) {
				if ($s -eq 'Disconnected' -and $state.Current -eq 'Connected') { Add-Log 'Tunnel fermé.'; Stop-Relay }
				Set-State $s
			}
		}
		# Relais TCP arrêté pendant une connexion : le tunnel ne peut plus passer.
		if ($p -and $p.Transport -eq 'tcp' -and $state.Current -eq 'Connected' -and ($null -eq $state.Relay -or $state.Relay.HasExited)) {
			Add-Log 'Relais TCP arrêté : déconnexion.'
			Disconnect-Profile
		}
		return
	}
	if ($null -eq $p) { return }
	$proc = Invoke-Swanctl @('--list-sas', '--ike', $p.Name, '--raw')
	$state.Poll = @{ Process = $proc; Output = (Watch-Capture $proc) }
}

function Update-LogStream {
	# « swanctl --log » relaie le journal du service ; relancé si le service redémarre.
	if ($state.Log -and -not $state.Log.HasExited) { return }
	$state.Log = Invoke-Swanctl @('--log')
	Watch-Stream $state.Log 'out' ''
	Watch-Stream $state.Log 'err' ''
}

# --- Barre des tâches ----------------------------------------------------------------------
$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = [System.Drawing.SystemIcons]::Shield
$notify.Text = 'CloisonOS'
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menuOpen = $menu.Items.Add('Ouvrir')
$menuConnect = $menu.Items.Add('Connecter')
$menuDisconnect = $menu.Items.Add('Déconnecter')
$menuAbout = $menu.Items.Add('À propos et licences')
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$menuQuit = $menu.Items.Add('Quitter')
$notify.ContextMenuStrip = $menu
$notify.Visible = $true

$showWindow = { $window.Show(); $window.WindowState = 'Normal'; [void]$window.Activate() }
$notify.add_DoubleClick($showWindow)
$menuOpen.add_Click($showWindow)
$menuConnect.add_Click({ Connect-Profile })
$menuDisconnect.add_Click({ Disconnect-Profile })
$menuAbout.add_Click({ Show-About })
$menuQuit.add_Click({
	if ($state.Current -in 'Connected', 'Connecting') { Disconnect-Profile -ThenQuit }
	else { $state.Quitting = $true; $window.Close() }
})

# --- Événements de la fenêtre --------------------------------------------------------------
$ui.ConnectButton.add_Click({ Connect-Profile })
$ui.DisconnectButton.add_Click({ Disconnect-Profile })
$ui.AboutButton.add_Click({ Show-About })
$ui.ProfileList.add_SelectionChanged({ Show-ProfileDetail; Set-State 'Disconnected' })

# Fermer la fenêtre la range dans la barre des tâches ; « Quitter » arrête l'interface.
$window.add_Closing({
	# $args[1] : CancelEventArgs de l'événement Closing.
	if (-not $state.Quitting) {
		$args[1].Cancel = $true
		$window.Hide()
		# La croix range la fenêtre : le dire la première fois, sinon l'utilisateur croit avoir quitté.
		if (-not $state.HideTipShown) {
			$state.HideTipShown = $true
			$notify.ShowBalloonTip(8000, 'CloisonOS reste actif', "L'interface continue dans la zone de notification. Pour la quitter : clic droit sur le bouclier, puis « Quitter ».", 'Info')
		}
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
	} catch {
		Add-Log "Erreur interne : $($_.Exception.Message)"
	}
})

# --- Démarrage -----------------------------------------------------------------------------
$profiles = Get-Profiles
$ui.ProfileList.ItemsSource = $profiles
if ($profiles.Count -gt 0) { $ui.ProfileList.SelectedIndex = 0 }
Show-ProfileDetail
Set-State 'Disconnected'
Add-Log "Interface démarrée ; $($profiles.Count) profil(s)."
Update-LogStream
$timer.Start()

try {
	$app = New-Object System.Windows.Application
	$app.ShutdownMode = 'OnExplicitShutdown'
	$window.add_Closed({ $app.Shutdown() })
	$window.Show()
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
