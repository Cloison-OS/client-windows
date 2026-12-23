# SPDX-License-Identifier: BSD-2-Clause
#
# Logique de l'interface de phase zéro du client nomade Windows (ADR-0033, client-windows#4) :
# chemins, profils, génération de swanctl.conf, état du tunnel, lancement de processus.
# Sans fenêtre : ce module est testé seul (tests/Test-Client.ps1).

Set-StrictMode -Version 3.0

# Ports locaux du cœur strongSwan (config/strongswan.conf) et du relais TCP en mode client.
# Ni 500 ni 4500 : pas de conflit avec le service IKEEXT de Windows. Comme aucun des deux
# ports n'est 500, charon ajoute le marqueur non-ESP et chaque datagramme correspond à une
# trame RFC 9329 du relais.
$script:CharonPort = 14600
$script:CharonNatPort = 14601
$script:RelayPort = 14500
$script:DefaultTcpPort = 443

# Suites de l'ADR-0009, les plus fortes seulement : le client et la passerelle sont à nous.
$script:IkeProposals = 'aes256gcm16-prfsha512-ecp384, aes256gcm16-prfsha384-ecp384'
$script:EspProposals = 'aes256gcm16-ecp384'

$script:ProfileKeys = @('name', 'label', 'gateway', 'gateway_id', 'transport', 'tcp_port', 'ca', 'remote_ts')

function Get-CloisonPaths {
	<# Chemins de l'application, déduits de l'emplacement du module (jamais du PATH). #>
	param([string]$Root = (Split-Path -Parent $PSScriptRoot))
	$data = Join-Path $env:ProgramData 'CloisonOS'
	[pscustomobject]@{
		Root     = $Root
		Swanctl  = Join-Path $Root 'bin\swanctl.exe'
		Relay    = Join-Path $Root 'bin\cloison-ikev2-tcpd.exe'
		Conf     = Join-Path $Root 'etc\strongswan.conf'
		Licenses = Join-Path $Root 'licenses'
		Data     = $data
		Profiles = Join-Path $data 'profiles'
	}
}

function Test-CloisonProfileName {
	param([string]$Name)
	return [bool]($Name -cmatch '^[a-z0-9][a-z0-9-]{0,30}$')
}

function Test-HostName {
	<# Nom DNS (RFC 1123) ou adresse IP littérale. #>
	param([string]$Value)
	if ([string]::IsNullOrEmpty($Value) -or $Value.Length -gt 253) { return $false }
	$ip = $null
	if ([System.Net.IPAddress]::TryParse($Value, [ref]$ip)) { return $true }
	return [bool]($Value -cmatch '^(?=.{1,253}$)([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$')
}

function Test-Cidr {
	param([string]$Value)
	if ($Value -notmatch '^([^/]+)/(\d{1,3})$') { return $false }
	$ip = $null
	if (-not [System.Net.IPAddress]::TryParse($Matches[1], [ref]$ip)) { return $false }
	$max = if ($ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) { 128 } else { 32 }
	return ([int]$Matches[2] -le $max)
}

function Read-CloisonProfile {
	<#
	Lit et valide profile.json (profil sans secret). Toute clé inconnue, tout champ invalide,
	toute combinaison incohérente est refusée : rien n'est deviné ni corrigé.
	#>
	param([Parameter(Mandatory)][string]$Directory)
	$file = Join-Path $Directory 'profile.json'
	if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "profil absent : $file" }
	$text = [System.IO.File]::ReadAllText($file, [System.Text.Encoding]::UTF8)
	try { $json = $text | ConvertFrom-Json } catch { throw "profile.json illisible : $($_.Exception.Message)" }
	if ($null -eq $json -or $json.GetType().FullName -ne 'System.Management.Automation.PSCustomObject') { throw 'profile.json : objet JSON attendu' }

	$keys = @($json.PSObject.Properties.Name)
	foreach ($k in $keys) {
		if ($script:ProfileKeys -cnotcontains $k) { throw "profile.json : clé inconnue « $k »" }
	}
	foreach ($k in 'name', 'gateway', 'transport', 'ca') {
		if ($keys -cnotcontains $k -or $json.$k -isnot [string]) { throw "profile.json : « $k » manquant ou non textuel" }
	}

	if (-not (Test-CloisonProfileName $json.name)) {
		throw 'profile.json : « name » invalide (minuscules, chiffres et tirets, 31 caractères au plus)'
	}
	if (-not (Test-HostName $json.gateway)) { throw 'profile.json : « gateway » invalide (nom DNS ou adresse IP)' }
	$gatewayId = $json.gateway
	if ($keys -ccontains 'gateway_id') {
		if ($json.gateway_id -isnot [string] -or -not (Test-HostName $json.gateway_id)) {
			throw 'profile.json : « gateway_id » invalide (nom DNS ou adresse IP)'
		}
		$gatewayId = $json.gateway_id
	}

	# Transport explicite, sans repli (ADR-0019).
	if ($json.transport -cnotin 'udp', 'tcp') { throw 'profile.json : « transport » doit valoir "udp" ou "tcp"' }
	$tcpPort = $null
	if ($keys -ccontains 'tcp_port') {
		if ($json.transport -ne 'tcp') { throw 'profile.json : « tcp_port » ne vaut que pour le transport "tcp"' }
		if ($json.tcp_port -isnot [int] -or $json.tcp_port -lt 1 -or $json.tcp_port -gt 65535) {
			throw 'profile.json : « tcp_port » doit être un entier de 1 à 65535'
		}
		$tcpPort = [int]$json.tcp_port
	} elseif ($json.transport -eq 'tcp') {
		$tcpPort = $script:DefaultTcpPort
	}

	# Nom affiché, facultatif et libre (ex. « scaleway.clientname.internal ») ; « name » reste
	# l'identifiant technique (nom de connexion swanctl et de dossier).
	$label = $json.name
	if ($keys -ccontains 'label') {
		if ($json.label -isnot [string] -or $json.label.Trim().Length -lt 1 -or $json.label.Length -gt 64 -or $json.label -match '[\p{C}]') {
			throw 'profile.json : « label » invalide (1 à 64 caractères, sans caractère de contrôle)'
		}
		$label = $json.label.Trim()
	}

	if ($json.ca -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}\.(crt|pem|der)$') {
		throw 'profile.json : « ca » doit être un nom de fichier de certificat (.crt, .pem ou .der), sans chemin'
	}

	$remoteTs = @('0.0.0.0/0', '::/0')
	if ($keys -ccontains 'remote_ts') {
		$remoteTs = @($json.remote_ts)
		if ($remoteTs.Count -lt 1 -or $remoteTs.Count -gt 64) { throw 'profile.json : « remote_ts » doit lister de 1 à 64 réseaux' }
		foreach ($n in $remoteTs) {
			if ($n -isnot [string] -or -not (Test-Cidr $n)) { throw "profile.json : réseau invalide dans « remote_ts » : $n" }
		}
	}

	[pscustomobject]@{
		Name      = $json.name
		Label     = $label
		Gateway   = $json.gateway
		GatewayId = $gatewayId
		Transport = $json.transport
		TcpPort   = $tcpPort
		Ca        = $json.ca
		RemoteTs  = $remoteTs
		Directory = $Directory
	}
}

function ConvertTo-SwanctlConf {
	<#
	Génère la connexion swanctl d'un profil validé. Aucune option n'est reprise telle quelle du
	profil : seules des valeurs validées remplissent un modèle fixe.
	#>
	param(
		[Parameter(Mandatory)]$Prof,
		[Parameter(Mandatory)][string]$Certificate
	)
	if ($Certificate -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}\.(crt|pem|der)$') { throw 'nom de certificat invalide' }
	$n = $Prof.Name
	if ($Prof.Transport -eq 'tcp') {
		# IKE et ESP vers le relais local, qui les transporte en TCP (RFC 9329) jusqu'à la passerelle.
		$addr = @(
			"`t`tremote_addrs = 127.0.0.1"
			"`t`tremote_port = $script:RelayPort"
			"`t`tlocal_port = $script:CharonNatPort"
		)
	} else {
		$addr = @("`t`tremote_addrs = $($Prof.Gateway)")
	}
	$lines = @(
		"# Généré par Import-CloisonProfile.ps1 depuis profile.json : ne pas modifier à la main."
		"# Profil « $n », transport $($Prof.Transport.ToUpperInvariant())$(if ($Prof.TcpPort) { ", port TCP $($Prof.TcpPort)" })."
		'connections {'
		"`t$n {"
		"`t`tversion = 2"
	) + $addr + @(
		"`t`t# ESP toujours encapsulé dans UDP : l'ESP brut n'est pas pris en charge (kernel-libipsec)."
		"`t`tencap = yes"
		"`t`tproposals = $script:IkeProposals"
		"`t`tvips = 0.0.0.0, ::"
		"`t`tsend_certreq = yes"
		"`t`tsend_cert = always"
		"`t`tfragmentation = yes"
		"`t`tdpd_delay = 30s"
		"`t`tlocal {"
		"`t`t`tauth = pubkey"
		"`t`t`tcerts = $Certificate"
		"`t`t}"
		"`t`tremote {"
		"`t`t`t# RFC 7427, empreinte SHA-2 seulement (ADR-0009)."
		"`t`t`tauth = pubkey-sha256-sha384-sha512"
		"`t`t`tid = $($Prof.GatewayId)"
		"`t`t`tcacerts = $($Prof.Ca)"
		"`t`t}"
		"`t`tchildren {"
		"`t`t`t$n {"
		"`t`t`t`tremote_ts = $($Prof.RemoteTs -join ', ')"
		"`t`t`t`tesp_proposals = $script:EspProposals"
		"`t`t`t`tdpd_action = clear"
		"`t`t`t}"
		"`t`t}"
		"`t}"
		'}'
	)
	return ($lines -join "`r`n") + "`r`n"
}

function Get-TunnelState {
	<#
	Déduit l'état du tunnel de la sortie de « swanctl --list-sas --ike <nom> --raw ».
	Renvoie Connected, Connecting ou Disconnected.
	#>
	param([string]$Raw, [Parameter(Mandatory)][string]$Name)
	if ([string]::IsNullOrWhiteSpace($Raw)) { return 'Disconnected' }
	$n = [regex]::Escape($Name)
	if ($Raw -notmatch "(?s)\b$n \{.*?\bstate=(\w+)") { return 'Disconnected' }
	$ike = $Matches[1]
	if ($ike -eq 'ESTABLISHED') {
		if ($Raw -match "(?s)child-sas \{.*?\bstate=INSTALLED") { return 'Connected' }
		return 'Connecting'
	}
	if ($ike -in 'CREATED', 'CONNECTING', 'PASSIVE', 'REKEYING', 'REKEYED') { return 'Connecting' }
	return 'Disconnected'
}

function Test-AdminOnlyWrite {
	<#
	Vrai si seuls SYSTEM, Administrateurs et TrustedInstaller peuvent écrire dans le chemin.
	L'interface refuse de lancer un programme, ou de charger un profil, depuis un dossier
	modifiable par un utilisateur.
	#>
	param([Parameter(Mandatory)][string]$Path)
	$allowed = @(
		'S-1-5-18',      # SYSTEM
		'S-1-5-32-544',  # Administrateurs
		'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'  # TrustedInstaller
	)
	# Droits qui permettent de modifier : écriture, ajout, attributs, suppression, ACL,
	# propriétaire, et les droits génériques GENERIC_ALL et GENERIC_WRITE.
	$write = [int64]0x500D0156
	$acl = Get-Acl -LiteralPath $Path
	$owner = (New-Object System.Security.Principal.NTAccount($acl.Owner)).Translate([System.Security.Principal.SecurityIdentifier]).Value
	if ($allowed -notcontains $owner) { return $false }
	foreach ($ace in $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])) {
		if ($ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
		$rights = [int64][int]$ace.FileSystemRights -band [int64]0xFFFFFFFF
		if (($rights -band $write) -eq 0) { continue }
		# CREATOR OWNER ne s'applique qu'aux objets créés ensuite, par qui peut déjà créer.
		if ($ace.IdentityReference.Value -eq 'S-1-3-0') { continue }
		if ($allowed -notcontains $ace.IdentityReference.Value) { return $false }
	}
	return $true
}

function Set-CloisonAcl {
	<#
	Droits stricts : héritage coupé, propriétaire Administrateurs, contrôle total à SYSTEM et
	aux Administrateurs, lecture seule aux lecteurs indiqués (SID).
	#>
	param(
		[Parameter(Mandatory)][string]$Path,
		[switch]$Container,
		[System.Security.Principal.SecurityIdentifier[]]$Readers = @()
	)
	$system = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
	$admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
	$acl = if ($Container) { New-Object System.Security.AccessControl.DirectorySecurity } else { New-Object System.Security.AccessControl.FileSecurity }
	$acl.SetAccessRuleProtection($true, $false)
	$acl.SetOwner($admins)
	$inherit = if ($Container) { [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit' } else { [System.Security.AccessControl.InheritanceFlags]::None }
	$none = [System.Security.AccessControl.PropagationFlags]::None
	foreach ($sid in $system, $admins) {
		$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', $inherit, $none, 'Allow')))
	}
	foreach ($sid in $Readers) {
		$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'ReadAndExecute', $inherit, $none, 'Allow')))
	}
	Set-Acl -LiteralPath $Path -AclObject $acl
}

function Test-CloisonManifest {
	<#
	Compare un dossier à son MANIFEST.sha256 : chaque fichier listé doit exister avec la même
	empreinte, et aucun fichier non listé ne doit être présent (DLL déposée, par exemple).
	Renvoie la liste des écarts (vide si conforme).
	#>
	param(
		[Parameter(Mandatory)][string]$Directory,
		[string[]]$Allow = @()
	)
	$problems = New-Object System.Collections.ArrayList
	$manifest = Join-Path $Directory 'MANIFEST.sha256'
	if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) { return @('MANIFEST.sha256 absent') }
	$expected = @{}
	foreach ($line in [System.IO.File]::ReadAllLines($manifest)) {
		if ($line -notmatch '^([0-9a-f]{64})  ([A-Za-z0-9._/-]+)$' -or $Matches[2] -match '(^|/)\.\.(/|$)') {
			[void]$problems.Add("ligne invalide : $line"); continue
		}
		$expected[$Matches[2]] = $Matches[1]
	}
	$root = (Resolve-Path -LiteralPath $Directory).ProviderPath.TrimEnd('\')
	foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -File -Force) {
		$rel = $f.FullName.Substring($root.Length + 1).Replace('\', '/')
		if ($rel -eq 'MANIFEST.sha256' -or $Allow -contains $rel) { continue }
		if (-not $expected.ContainsKey($rel)) { [void]$problems.Add("fichier non prévu : $rel"); continue }
		$h = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
		if ($h -ne $expected[$rel]) { [void]$problems.Add("empreinte différente : $rel") }
		$expected.Remove($rel)
	}
	foreach ($k in $expected.Keys) { [void]$problems.Add("fichier absent : $k") }
	return , $problems.ToArray()
}

function Test-Elevated {
	$id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
	return (New-Object System.Security.Principal.WindowsPrincipal($id)).IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Start-CloisonProcess {
	<#
	Lance un programme de l'application sans fenêtre, sorties redirigées. Les arguments sont
	des jetons déjà validés (aucun espace ni guillemet) : la ligne de commande ne peut pas être
	détournée.
	#>
	param(
		[Parameter(Mandatory)][string]$FilePath,
		[Parameter(Mandatory)][string[]]$Arguments,
		[string]$Conf
	)
	foreach ($a in $Arguments) {
		if ($a -notmatch '^[A-Za-z0-9._:/\\\[\]-]+$') { throw "argument refusé : $a" }
	}
	$psi = New-Object System.Diagnostics.ProcessStartInfo
	$psi.FileName = $FilePath
	# Jetons sans espace ni guillemet : aucun échappement nécessaire.
	$psi.Arguments = $Arguments -join ' '
	$psi.UseShellExecute = $false
	$psi.CreateNoWindow = $true
	$psi.RedirectStandardOutput = $true
	$psi.RedirectStandardError = $true
	$psi.WorkingDirectory = Split-Path -Parent $FilePath
	if ($Conf) { $psi.EnvironmentVariables['STRONGSWAN_CONF'] = $Conf }
	return [System.Diagnostics.Process]::Start($psi)
}

function Read-CloisonComponents {
	<#
	Composants livrés et leurs licences (licenses\components.json, écrit par scripts/package.py),
	pour la fenêtre « À propos et licences ». Chaque fichier de licence doit être un simple nom
	dans le dossier des licences, et exister ; l'adresse des sources doit être celle des versions
	CloisonOS sur GitHub. Lève une erreur sinon.
	#>
	param([Parameter(Mandatory)][string]$Directory)
	$json = Join-Path $Directory 'components.json'
	if (-not (Test-Path -LiteralPath $json -PathType Leaf)) { throw "components.json absent de $Directory" }
	$d = [System.IO.File]::ReadAllText($json, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
	foreach ($k in 'product', 'version', 'sources', 'components') {
		if ($null -eq $d.PSObject.Properties[$k]) { throw "components.json : champ $k absent" }
	}
	if ($d.sources -notmatch '^https://github\.com/Cloison-OS/client-windows/releases/tag/v[0-9A-Za-z.\-]+$') {
		throw "components.json : adresse des sources inattendue : $($d.sources)"
	}
	$list = foreach ($c in @($d.components)) {
		foreach ($k in 'name', 'version', 'license', 'file') {
			if ([string]::IsNullOrWhiteSpace([string]$c.$k)) { throw "components.json : champ $k vide" }
		}
		if ($c.file -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.txt$') { throw "components.json : nom de fichier refusé : $($c.file)" }
		$path = Join-Path $Directory $c.file
		if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "licence absente : $($c.file)" }
		[pscustomobject]@{
			Name    = [string]$c.name
			Version = [string]$c.version
			License = [string]$c.license
			Path    = $path
			Label   = '{0} {1} : {2}' -f $c.name, $c.version, $c.license
		}
	}
	if (@($list).Count -eq 0) { throw 'components.json : aucun composant' }
	[pscustomobject]@{ Product = [string]$d.product; Version = [string]$d.version; Sources = [string]$d.sources; Components = @($list) }
}

function Format-CloisonProposal {
	<# Suite négociée lisible : « AES_GCM_16_256/PRF_HMAC_SHA2_512/ECP_384 » → « AES-256-GCM, ECP-384 ». #>
	param([string]$Proposal)
	$parts = @()
	if ($Proposal -match 'AES_GCM_16_(\d+)') { $parts += "AES-$($Matches[1])-GCM" }
	elseif ($Proposal -match 'AES_CBC_(\d+)') { $parts += "AES-$($Matches[1])-CBC" }
	if ($Proposal -match 'ECP_(\d+)') { $parts += "ECP-$($Matches[1])" }
	elseif ($Proposal -match 'CURVE_25519') { $parts += 'X25519' }
	elseif ($Proposal -match 'MODP_(\d+)') { $parts += "MODP-$($Matches[1])" }
	if ($parts.Count -eq 0) { return $Proposal }
	$parts -join ', '
}

function Get-ConnectionEvent {
	<#
	Étape de connexion signalée par une ligne de « swanctl --initiate » ou du relais TCP, pour le
	résumé de l'interface. Renvoie $null, ou un objet { Step ; Status ; Detail } :
	Step = gateway | auth | address | tunnel | dns ; Status = done | running | failed ;
	Proposal = suite négociée (Detail vide) pour les lignes « selected proposal ».
	#>
	param([string]$Line)
	if ([string]::IsNullOrWhiteSpace($Line)) { return $null }
	$l = $Line.Trim()
	$ev = { param($s, $st, $d) [pscustomobject]@{ Step = $s; Status = $st; Detail = $d } }
	switch -Regex ($l) {
		'^cloison-ikev2-tcpd: connect\S*\s+\S+\s+(\S+)$' { return & $ev 'gateway' 'done' "TCP, $($Matches[1])" }
		'parsed IKE_SA_INIT response' { return & $ev 'gateway' 'done' '' }
		'selected proposal: IKE:(\S+)' { return & $ev 'auth' 'running' (Format-CloisonProposal $Matches[1]) }
		"authentication of '([^']+)' with \S+ successful" {
			if ($l -match '\(myself\)') { return $null }
			return & $ev 'auth' 'done' "passerelle $($Matches[1])"
		}
		'authentication of .* failed|AUTHENTICATION_FAILED|no trusted .* found|constraint check failed|signature validation failed' { return & $ev 'auth' 'failed' 'authentification refusée' }
		'installing new virtual IP (\d{1,3}(\.\d{1,3}){3})' { return & $ev 'address' 'done' $Matches[1] }
		'selected proposal: ESP:(\S+)' { return & $ev 'tunnel' 'running' (Format-CloisonProposal $Matches[1]) }
		'CHILD_SA \S+ established with SPIs' { return & $ev 'tunnel' 'done' '' }
		'establishing CHILD_SA .* failed|TS_UNACCEPTABLE|NO_PROPOSAL_CHOSEN|INVALID_SYNTAX' { return & $ev 'tunnel' 'failed' 'tunnel refusé par la passerelle' }
		'giving up after \d+ retransmits|initiate failed' { return & $ev 'gateway' 'failed' 'passerelle injoignable' }
		# Correctif 0004 (client-windows#12) : DNS du tunnel appliqué par le service.
		'DNS of the tunnel: servers \S+, domains (\S+)' { return & $ev 'dns' 'done' ($Matches[1] -replace ',', ', ' -replace '^none$', 'serveur seul') }
		'setting DNS of the tunnel interface failed|adding NRPT rule .* failed|tunnel interface .* not found, DNS not set' { return & $ev 'dns' 'failed' 'DNS non appliqué (voir le journal)' }
	}
	$null
}

function Get-TunnelInfo {
	<#
	Informations de session tirées de « swanctl --list-sas --ike <nom> --raw » : passerelle,
	adresses virtuelles, réseaux distants, octets reçus et envoyés, durée en secondes, suites.
	Renvoie $null si le tunnel n'est pas établi.
	#>
	param([string]$Raw, [Parameter(Mandatory)][string]$Name)
	if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
	$n = [regex]::Escape($Name)
	if ($Raw -notmatch "(?s)\b$n \{(.*)") { return $null }
	$body = $Matches[1]
	$one = { param($k) if ($body -match "\b$k=([^ \}\]]+)") { $Matches[1] } else { $null } }
	$list = { param($k) if ($body -match "\b$k=\[([^\]]*)\]") { @($Matches[1] -split ' ' | Where-Object { $_ }) } else { @() } }
	$num = { param($k) $v = & $one $k; if ($v -match '^\d+$') { [long]$v } else { [long]0 } }
	if ((& $one 'state') -ne 'ESTABLISHED') { return $null }
	$encr = & $one 'encr-alg'; $size = & $one 'encr-keysize'; $dh = & $one 'dh-group'
	[pscustomobject]@{
		RemoteId    = if ($body -match '\bremote-id=([^ ]+)') { $Matches[1] } else { '' }
		Vips        = & $list 'local-vips'
		RemoteTs    = & $list 'remote-ts'
		BytesIn     = & $num 'bytes-in'
		BytesOut    = & $num 'bytes-out'
		Established = & $num 'established'
		Suite       = Format-CloisonProposal "$($encr)_$size/$dh"
	}
}

function Format-CloisonBytes {
	<# Volume lisible en français : 1536 → « 1,5 Kio ». #>
	param([long]$Bytes)
	if ($Bytes -lt 1024) { return "$Bytes o" }
	$v = [double]$Bytes; $i = 0; $units = 'o', 'Kio', 'Mio', 'Gio', 'Tio'
	while ($v -ge 1024 -and $i -lt $units.Count - 1) { $v /= 1024; $i++ }
	$v.ToString('0.0', [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR')) + ' ' + $units[$i]
}

# Paramètres de l'interface, propres à l'utilisateur (%APPDATA%\CloisonOS\interface.json).
$script:SettingsDefaults = [ordered]@{ theme = 'system'; close = 'tray'; notifications = $true; journal = 'essential'; trayPinned = $true }
$script:SettingsBool = @('notifications', 'trayPinned')
$script:SettingsAllowed = @{ theme = @('system', 'light', 'dark'); close = @('tray', 'quit'); journal = @('essential', 'full') }

function New-CloisonSettings {
	<# Paramètres par défaut. #>
	$s = [ordered]@{}
	foreach ($k in $script:SettingsDefaults.Keys) { $s[$k] = $script:SettingsDefaults[$k] }
	[pscustomobject]$s
}

function Merge-CloisonSettings($Into, $From) {
	# Ne reprend de $From que les valeurs autorisées.
	$has = { param($k) $null -ne $From.PSObject.Properties[$k] }
	foreach ($k in $script:SettingsAllowed.Keys) {
		if ((& $has $k) -and $script:SettingsAllowed[$k] -contains [string]$From.$k) { $Into.$k = [string]$From.$k }
	}
	foreach ($k in $script:SettingsBool) { if ((& $has $k) -and $From.$k -is [bool]) { $Into.$k = $From.$k } }
	$Into
}

function Read-CloisonSettings {
	<# Paramètres lus et validés ; toute valeur absente ou invalide reprend sa valeur par défaut. #>
	param([Parameter(Mandatory)][string]$Path)
	$s = New-CloisonSettings
	if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $s }
	try { $d = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $s }
	Merge-CloisonSettings $s $d
}

function Save-CloisonSettings {
	<# Écrit les paramètres (valeurs validées seulement) ; crée le dossier au besoin. #>
	param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Settings)
	$clean = Merge-CloisonSettings (New-CloisonSettings) $Settings
	$dir = Split-Path -Parent $Path
	if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
	[System.IO.File]::WriteAllText($Path, ($clean | ConvertTo-Json), (New-Object System.Text.UTF8Encoding $false))
}

Export-ModuleMember -Function Get-CloisonPaths, Read-CloisonComponents, Test-CloisonProfileName, Test-HostName, Test-Cidr, `
	Read-CloisonProfile, ConvertTo-SwanctlConf, Get-TunnelState, Test-AdminOnlyWrite, Test-Elevated, `
	Set-CloisonAcl, Test-CloisonManifest, Get-ConnectionEvent, Get-TunnelInfo, Format-CloisonProposal, `
	Format-CloisonBytes, Read-CloisonSettings, Save-CloisonSettings, `
	Start-CloisonProcess -Variable CharonPort, CharonNatPort, RelayPort, DefaultTcpPort
