# SPDX-License-Identifier: BSD-2-Clause
#
# Importe un profil de connexion du client nomade Windows (phase zéro, client-windows#4).
# À lancer en administrateur. Le profil (profile.json et certificat de l'autorité) ne contient
# aucun secret ; il est validé, puis copié sous %ProgramData%\CloisonOS\profiles\<nom>\, dans
# un dossier que seuls SYSTEM et les administrateurs peuvent modifier. swanctl.conf est généré
# depuis un modèle fixe : aucune option n'est reprise telle quelle du profil.
#
# Phase zéro, banc seulement : le certificat et la clé du poste sont des fichiers (-Certificate,
# -Key). La clé n'est lisible que par SYSTEM, les administrateurs et le compte -User, qui lance
# l'interface (swanctl lit la clé et la transmet au service). Le module d'accès aux clés du
# magasin Windows (CNG, lot 2) supprimera ce fichier.
#
# Usage :
#   powershell.exe -NoProfile -File Import-CloisonProfile.ps1 -Source <dossier du profil> `
#       -Certificate <poste.crt> -Key <poste.key> -User <DOMAINE\compte>

#Requires -RunAsAdministrator
[CmdletBinding()]
param(
	[Parameter(Mandatory)][string]$Source,
	[Parameter(Mandatory)][string]$Certificate,
	[Parameter(Mandatory)][string]$Key,
	[Parameter(Mandatory)][string]$User,
	[switch]$Force
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'gui\CloisonClient.psm1') -Force

$prof = Read-CloisonProfile (Resolve-Path -LiteralPath $Source).ProviderPath
$caFile = Join-Path $prof.Directory $prof.Ca
foreach ($f in $caFile, $Certificate, $Key) {
	if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "fichier absent : $f" }
}
$certName = 'poste' + [System.IO.Path]::GetExtension($Certificate).ToLowerInvariant()
if ($certName -notmatch '\.(crt|pem|der)$') { throw 'certificat : extension .crt, .pem ou .der attendue' }

# Vérifications minimales des certificats : lisibles, en cours de validité, sans SHA-1 ni MD5.
foreach ($f in $caFile, $Certificate) {
	$c = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 ((Resolve-Path -LiteralPath $f).ProviderPath)
	if ($c.NotAfter -lt (Get-Date) -or $c.NotBefore -gt (Get-Date)) { throw "certificat hors de sa période de validité : $f" }
	if ($c.SignatureAlgorithm.FriendlyName -match 'sha1|md5') { throw "certificat signé en $($c.SignatureAlgorithm.FriendlyName), refusé (ADR-0009) : $f" }
}

$sidUser = (New-Object System.Security.Principal.NTAccount($User)).Translate([System.Security.Principal.SecurityIdentifier])
$sidSystem = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
$sidAdmins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
$sidUsers = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-545')

function Set-StrictAcl([string]$Path, [switch]$Container, [System.Security.Principal.SecurityIdentifier[]]$Readers) {
	# Héritage coupé ; propriétaire Administrateurs ; contrôle total à SYSTEM et Administrateurs ;
	# lecture seule aux lecteurs indiqués.
	$acl = if ($Container) { New-Object System.Security.AccessControl.DirectorySecurity } else { New-Object System.Security.AccessControl.FileSecurity }
	$acl.SetAccessRuleProtection($true, $false)
	$acl.SetOwner($sidAdmins)
	$inherit = if ($Container) { [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit' } else { [System.Security.AccessControl.InheritanceFlags]::None }
	$none = [System.Security.AccessControl.PropagationFlags]::None
	foreach ($sid in $sidSystem, $sidAdmins) {
		$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', $inherit, $none, 'Allow')))
	}
	foreach ($sid in $Readers) {
		$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'ReadAndExecute', $inherit, $none, 'Allow')))
	}
	Set-Acl -LiteralPath $Path -AclObject $acl
}

$paths = Get-CloisonPaths
foreach ($d in $paths.Data, $paths.Profiles) {
	if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d) }
	Set-StrictAcl $d -Container -Readers $sidUsers
}

$dest = Join-Path $paths.Profiles $prof.Name
if (Test-Path -LiteralPath $dest) {
	if (-not $Force) { throw "le profil $($prof.Name) existe déjà (relancer avec -Force pour le remplacer)" }
	Remove-Item -LiteralPath $dest -Recurse -Force
}
[void](New-Item -ItemType Directory -Path $dest)
Set-StrictAcl $dest -Container -Readers $sidUsers
foreach ($sub in 'x509', 'x509ca', 'private') { [void](New-Item -ItemType Directory -Path (Join-Path $dest $sub)) }

Copy-Item -LiteralPath (Join-Path $prof.Directory 'profile.json') -Destination $dest
Copy-Item -LiteralPath $caFile -Destination (Join-Path $dest "x509ca\$($prof.Ca)")
Copy-Item -LiteralPath $Certificate -Destination (Join-Path $dest "x509\$certName")

# Clé du poste : lisible par SYSTEM, les administrateurs et le seul compte -User.
$privDir = Join-Path $dest 'private'
Set-StrictAcl $privDir -Container -Readers $sidUser
$keyDest = Join-Path $privDir 'poste.key'
Copy-Item -LiteralPath $Key -Destination $keyDest
Set-StrictAcl $keyDest -Readers $sidUser

$conf = ConvertTo-SwanctlConf -Prof $prof -Certificate $certName
[System.IO.File]::WriteAllText((Join-Path $dest 'swanctl.conf'), $conf, (New-Object System.Text.UTF8Encoding($false)))

if (-not (Test-AdminOnlyWrite $dest)) { throw "contrôle des droits en échec sur $dest" }
Write-Output "Profil $($prof.Name) importé dans $dest (transport $($prof.Transport))."
