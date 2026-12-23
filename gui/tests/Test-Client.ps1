# SPDX-License-Identifier: BSD-2-Clause
#
# Tests de l'interface de phase zéro (client-windows#4), sans dépendance (ni Pester) :
# validation des profils, génération de swanctl.conf, lecture de l'état du tunnel, contrôle
# des droits, chargement de la fenêtre XAML. Sans service ni élévation.
# Usage : powershell.exe -NoProfile -STA -File gui\tests\Test-Client.ps1

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$gui = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $gui 'CloisonNomade.psm1') -Force

$script:failed = 0
$script:passed = 0
function Check([string]$Name, [scriptblock]$Test) {
	try {
		$r = & $Test
		if ($r -ne $true) { throw "résultat : $r" }
		$script:passed++
	} catch {
		$script:failed++
		Write-Output "ÉCHEC : $Name ($($_.Exception.Message))"
	}
}
function Throws([scriptblock]$Block, [string]$Like) {
	try { & $Block; return 'aucune erreur' } catch { if ($_.Exception.Message -like "*$Like*") { return $true } else { return $_.Exception.Message } }
}

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("cloison-test-" + [guid]::NewGuid())
[void](New-Item -ItemType Directory -Path $tmp)
function New-Profile([string]$Json) {
	$d = Join-Path $tmp ([guid]::NewGuid())
	[void](New-Item -ItemType Directory -Path $d)
	[System.IO.File]::WriteAllText((Join-Path $d 'profile.json'), $Json, (New-Object System.Text.UTF8Encoding($false)))
	return $d
}

try {
	# --- Profils valides ---
	$tcp = Read-CloisonProfile (New-Profile '{"name":"banc-tcp","gateway":"ike0.banc.cloisonos","transport":"tcp","ca":"ca.crt"}')
	Check 'TCP : port par défaut 443' { $tcp.TcpPort -eq 443 }
	Check 'TCP : réseaux par défaut' { ($tcp.RemoteTs -join ',') -eq '0.0.0.0/0,::/0' }
	Check 'identité de la passerelle par défaut' { $tcp.GatewayId -eq 'ike0.banc.cloisonos' }
	$udp = Read-CloisonProfile (New-Profile '{"name":"bureau","gateway":"2001:db8::1","gateway_id":"vpn.example.org","transport":"udp","ca":"ca.pem","remote_ts":["10.0.0.0/8","fd00::/8"]}')
	Check 'UDP : pas de port TCP' { $null -eq $udp.TcpPort }
	Check 'UDP : passerelle IPv6' { $udp.Gateway -eq '2001:db8::1' }
	Check 'réseaux du tunnel partagé' { ($udp.RemoteTs -join ',') -eq '10.0.0.0/8,fd00::/8' }
	$port = Read-CloisonProfile (New-Profile '{"name":"p","gateway":"192.0.2.1","transport":"tcp","tcp_port":4500,"ca":"ca.crt"}')
	Check 'TCP : port explicite' { $port.TcpPort -eq 4500 }

	# --- Profils refusés ---
	$bad = @{
		'clé inconnue'               = @('{"name":"a","gateway":"g","transport":"udp","ca":"ca.crt","proposals":"aes128"}', 'clé inconnue')
		'nom en majuscules'          = @('{"name":"Banc","gateway":"g","transport":"udp","ca":"ca.crt"}', '« name » invalide')
		'nom avec espace'            = @('{"name":"a b","gateway":"g","transport":"udp","ca":"ca.crt"}', '« name » invalide')
		'transport inconnu'          = @('{"name":"a","gateway":"g","transport":"auto","ca":"ca.crt"}', '« transport »')
		'transport en majuscules'    = @('{"name":"a","gateway":"g","transport":"TCP","ca":"ca.crt"}', '« transport »')
		'port TCP en UDP'            = @('{"name":"a","gateway":"g","transport":"udp","tcp_port":443,"ca":"ca.crt"}', '« tcp_port » ne vaut')
		'port TCP hors bornes'       = @('{"name":"a","gateway":"g","transport":"tcp","tcp_port":70000,"ca":"ca.crt"}', '1 à 65535')
		'port TCP textuel'           = @('{"name":"a","gateway":"g","transport":"tcp","tcp_port":"443","ca":"ca.crt"}', '1 à 65535')
		'passerelle injectée'        = @('{"name":"a","gateway":"g\nremote_addrs = %any","transport":"udp","ca":"ca.crt"}', '« gateway » invalide')
		'passerelle avec espace'     = @('{"name":"a","gateway":"g h","transport":"udp","ca":"ca.crt"}', '« gateway » invalide')
		'autorité avec chemin'       = @('{"name":"a","gateway":"g","transport":"udp","ca":"..\\ca.crt"}', '« ca »')
		'réseau invalide'            = @('{"name":"a","gateway":"g","transport":"udp","ca":"ca.crt","remote_ts":["10.0.0.0/33"]}', 'réseau invalide')
		'réseau injecté'             = @('{"name":"a","gateway":"g","transport":"udp","ca":"ca.crt","remote_ts":["10.0.0.0/8 }"]}', 'réseau invalide')
		'champ manquant'             = @('{"name":"a","gateway":"g","transport":"udp"}', '« ca » manquant')
		'tableau au lieu d''un objet' = @('[1,2]', 'objet JSON attendu')
	}
	foreach ($k in $bad.Keys) {
		$j, $msg = $bad[$k]
		$d = New-Profile $j
		Check "refus : $k" { Throws { Read-CloisonProfile $d } $msg }
	}
	Check 'refus : profil absent' { Throws { Read-CloisonProfile (Join-Path $tmp 'absent') } 'profil absent' }

	# --- swanctl.conf ---
	$c = ConvertTo-SwanctlConf -Prof $tcp -Certificate 'poste.crt'
	Check 'TCP : vers le relais local' { $c -match 'remote_addrs = 127\.0\.0\.1' -and $c -match 'remote_port = 14500' -and $c -match 'local_port = 14601' }
	Check 'TCP : passerelle absente des adresses' { $c -notmatch 'remote_addrs = ike0' }
	Check 'encapsulation UDP imposée' { $c -match 'encap = yes' }
	Check 'RFC 7427, SHA-2 seulement' { $c -match 'auth = pubkey-sha256-sha384-sha512' }
	Check 'suites IKE de l''ADR-0009' { $c -match 'proposals = aes256gcm16-prfsha512-ecp384, aes256gcm16-prfsha384-ecp384' }
	Check 'suite ESP avec PFS' { $c -match 'esp_proposals = aes256gcm16-ecp384' }
	Check 'identité de la passerelle' { $c -match 'id = ike0\.banc\.cloisonos' }
	Check 'pas de SHA-1 ni de MD5' { $c -notmatch 'sha1|md5|modp1024' }
	$u = ConvertTo-SwanctlConf -Prof $udp -Certificate 'poste.crt'
	Check 'UDP : directement vers la passerelle' { $u -match 'remote_addrs = 2001:db8::1' -and $u -notmatch 'remote_port|local_port' }
	Check 'UDP : tunnel partagé' { $u -match 'remote_ts = 10\.0\.0\.0/8, fd00::/8' }
	Check 'refus : nom de certificat avec chemin' { Throws { ConvertTo-SwanctlConf -Prof $udp -Certificate '..\x.crt' } 'certificat invalide' }

	# --- État du tunnel (sortie « swanctl --list-sas --raw ») ---
	$up = 'list-sa event {banc-tcp {uniqueid=1 version=2 state=ESTABLISHED local-host=127.0.0.1 child-sas {banc-tcp-1 {name=banc-tcp uniqueid=1 state=INSTALLED mode=TUNNEL}}}}'
	$half = 'list-sa event {banc-tcp {uniqueid=1 version=2 state=ESTABLISHED child-sas {}}}'
	$conn = 'list-sa event {banc-tcp {uniqueid=1 version=2 state=CONNECTING}}'
	Check 'état : connecté' { (Get-TunnelState -Raw $up -Name 'banc-tcp') -eq 'Connected' }
	Check 'état : IKE sans CHILD' { (Get-TunnelState -Raw $half -Name 'banc-tcp') -eq 'Connecting' }
	Check 'état : connexion' { (Get-TunnelState -Raw $conn -Name 'banc-tcp') -eq 'Connecting' }
	Check 'état : rien' { (Get-TunnelState -Raw '' -Name 'banc-tcp') -eq 'Disconnected' }
	Check 'état : autre profil' { (Get-TunnelState -Raw $up -Name 'bureau') -eq 'Disconnected' }

	# --- Arguments des processus ---
	Check 'refus : argument avec espace' { Throws { Start-CloisonProcess -FilePath 'C:\Windows\System32\whoami.exe' -Arguments @('a b') } 'argument refusé' }
	Check 'refus : argument avec guillemet' { Throws { Start-CloisonProcess -FilePath 'C:\Windows\System32\whoami.exe' -Arguments @('a"b') } 'argument refusé' }
	Check 'refus : argument avec esperluette' { Throws { Start-CloisonProcess -FilePath 'C:\Windows\System32\whoami.exe' -Arguments @('a&b') } 'argument refusé' }

	# --- Droits des dossiers ---
	Check 'System32 : écriture réservée aux administrateurs' { Test-AdminOnlyWrite "$env:SystemRoot\System32" }
	Check 'dossier temporaire de l''utilisateur : refusé' { -not (Test-AdminOnlyWrite $tmp) }

	# --- Manifeste de l'archive .zip ---
	$m = Join-Path $tmp 'manifeste'
	[void](New-Item -ItemType Directory -Path (Join-Path $m 'bin'))
	[System.IO.File]::WriteAllText((Join-Path $m 'bin\a.exe'), 'binaire')
	[System.IO.File]::WriteAllText((Join-Path $m 'NOTICE.txt'), 'avis')
	function Write-Manifest {
		$lines = foreach ($rel in 'NOTICE.txt', 'bin/a.exe') {
			'{0}  {1}' -f (Get-FileHash -LiteralPath (Join-Path $m $rel) -Algorithm SHA256).Hash.ToLowerInvariant(), $rel
		}
		[System.IO.File]::WriteAllText((Join-Path $m 'MANIFEST.sha256'), (($lines -join "`n") + "`n"))
	}
	Write-Manifest
	Check 'manifeste : conforme' { (Test-CloisonManifest -Directory $m).Count -eq 0 }
	[System.IO.File]::WriteAllText((Join-Path $m 'bin\version.dll'), 'déposée')
	Check 'manifeste : fichier non prévu détecté' { (Test-CloisonManifest -Directory $m) -contains 'fichier non prévu : bin/version.dll' }
	Check 'manifeste : fichier autorisé' { (Test-CloisonManifest -Directory $m -Allow @('bin/version.dll')).Count -eq 0 }
	Remove-Item -LiteralPath (Join-Path $m 'bin\version.dll')
	[System.IO.File]::WriteAllText((Join-Path $m 'bin\a.exe'), 'modifié')
	Check 'manifeste : modification détectée' { (Test-CloisonManifest -Directory $m) -contains 'empreinte différente : bin/a.exe' }
	Remove-Item -LiteralPath (Join-Path $m 'bin\a.exe')
	Check 'manifeste : fichier absent détecté' { (Test-CloisonManifest -Directory $m) -contains 'fichier absent : bin/a.exe' }
	[System.IO.File]::WriteAllText((Join-Path $m 'MANIFEST.sha256'), ('0' * 64) + "  ../hors.txt`n")
	Check 'manifeste : chemin remontant refusé' { @(Test-CloisonManifest -Directory $m | Where-Object { $_ -like 'ligne invalide*' }).Count -eq 1 }
	Remove-Item -LiteralPath (Join-Path $m 'MANIFEST.sha256')
	Check 'manifeste : absent' { (Test-CloisonManifest -Directory $m) -contains 'MANIFEST.sha256 absent' }

	# --- Composants et licences ---
	$lic = Join-Path $tmp 'licenses'
	New-Item -ItemType Directory -Path $lic | Out-Null
	[System.IO.File]::WriteAllText((Join-Path $lic 'A.txt'), 'texte A')
	function Write-Components([string]$File = 'A.txt', [string]$Sources = 'https://github.com/Cloison-OS/client-windows/releases/tag/v0.0.1-rc.3') {
		$j = @{ product = 'CloisonOS accès nomade'; version = '0.0.1-rc.3'; sources = $Sources
			components = @(@{ name = 'Composant A'; version = '1.0'; license = 'BSD-2-Clause'; file = $File }) } | ConvertTo-Json -Depth 4
		[System.IO.File]::WriteAllText((Join-Path $lic 'components.json'), $j, (New-Object System.Text.UTF8Encoding $false))
	}
	Write-Components
	Check 'licences : liste lue' {
		$i = Read-CloisonComponents -Directory $lic
		$i.Version -eq '0.0.1-rc.3' -and $i.Components.Count -eq 1 -and $i.Components[0].Label -eq 'Composant A 1.0 : BSD-2-Clause' -and (Test-Path $i.Components[0].Path)
	}
	Write-Components -File '..\hors.txt'
	Check 'licences : nom de fichier remontant refusé' { Throws { Read-CloisonComponents -Directory $lic } 'refusé' }
	Write-Components -File 'B.txt'
	Check 'licences : texte absent détecté' { Throws { Read-CloisonComponents -Directory $lic } 'absente' }
	Write-Components -Sources 'https://exemple.invalid/sources'
	Check 'licences : adresse des sources étrangère refusée' { Throws { Read-CloisonComponents -Directory $lic } 'inattendue' }
	Remove-Item -LiteralPath (Join-Path $lic 'components.json')
	Check 'licences : components.json absent' { Throws { Read-CloisonComponents -Directory $lic } 'absent' }

	# --- Fenêtre ---
	Check 'fenêtre XAML chargée' {
		$out = & powershell.exe -NoProfile -STA -File (Join-Path $gui 'CloisonInterface.ps1') -SelfTest 2>&1
		if ($LASTEXITCODE -ne 0) { return "$out" }
		return ("$out" -match 'fenêtre chargée')
	}
} finally {
	Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output "$script:passed réussi(s), $script:failed échec(s)"
if ($script:failed -gt 0) { exit 1 }
