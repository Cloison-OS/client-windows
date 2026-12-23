# SPDX-License-Identifier: BSD-2-Clause
#
# Installation depuis l'archive .zip du client nomade Windows (client-windows#6), en
# administrateur. Le .msi est la voie recommandée ; le .zip sert à l'inspection et aux
# administrateurs.
#
# Avant ce script : vérifier la signature de la version (SHA256SUMS.p7s, SHA256SUMS), puis
# extraire l'archive dans un dossier que seuls les administrateurs peuvent modifier, par
# exemple sous C:\Program Files (voir le README de la version). Ce script refuse de
# s'exécuter depuis un dossier modifiable par un utilisateur, vérifie chaque fichier contre
# MANIFEST.sha256 (aucun fichier non prévu), copie sous Program Files\CloisonOS, vérifie à
# nouveau, puis installe le service et le raccourci.

#Requires -RunAsAdministrator
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$service = 'cloison-nomade'
$product = 'CloisonOS VPN'
$oldProduct = 'CloisonOS accès nomade'   # nom des versions antérieures à la 0.0.1-rc.3
$src = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $src 'gui\CloisonNomade.psm1') -Force

function Stop-Install([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 1 }

# 1. Emplacement de l'archive extraite : rien ne s'exécute en administrateur depuis un
#    dossier modifiable par un utilisateur.
foreach ($d in @($src) + @(Get-ChildItem -LiteralPath $src -Recurse -Directory | ForEach-Object FullName)) {
	if (-not (Test-AdminOnlyWrite $d)) {
		Stop-Install "Dossier modifiable par un utilisateur : $d. Extraire l'archive vérifiée sous C:\Program Files (voir le README de la version)."
	}
}

# 2. Contenu conforme au manifeste.
$problems = Test-CloisonManifest -Directory $src
if ($problems.Count -gt 0) { Stop-Install ("Archive non conforme :`n  " + ($problems -join "`n  ")) }
Write-Output "Archive conforme au manifeste : $src"

# 3. Pas d'installation par le .msi déjà présente.
$dest = Join-Path $env:ProgramFiles 'CloisonOS'
$marker = '.installation-zip'
$existing = Get-Service -Name $service -ErrorAction SilentlyContinue
if ($existing -and -not (Test-Path -LiteralPath (Join-Path $dest $marker))) {
	Stop-Install "Le client est déjà installé par le .msi : le désinstaller d'abord (Paramètres, Applications)."
}

# 4. Copie sous Program Files\CloisonOS, puis nouvelle vérification sur place.
if ($existing) {
	Stop-Service -Name $service -Force
	(Get-Service -Name $service).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
}
$same = (Resolve-Path -LiteralPath $src).ProviderPath.TrimEnd('\') -ieq $dest.TrimEnd('\')
if (-not $same) {
	if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
	[void](New-Item -ItemType Directory -Path $dest)
	Get-ChildItem -LiteralPath $src -Force | Copy-Item -Destination $dest -Recurse -Force
}
$problems = Test-CloisonManifest -Directory $dest -Allow @($marker)
if ($problems.Count -gt 0) { Stop-Install ("Copie non conforme :`n  " + ($problems -join "`n  ")) }
foreach ($d in @($dest) + @(Get-ChildItem -LiteralPath $dest -Recurse -Directory | ForEach-Object FullName)) {
	if (-not (Test-AdminOnlyWrite $d)) { Stop-Install "Droits inattendus sur $d" }
}
[System.IO.File]::WriteAllText((Join-Path $dest $marker), "Installé depuis l'archive .zip ; désinstallation : tools\Uninstall-CloisonOS.ps1`r`n")

# 5. Dossiers de données : écriture réservée à SYSTEM et aux administrateurs.
$users = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-545')
$data = Join-Path $env:ProgramData 'CloisonOS'
foreach ($d in $data, (Join-Path $data 'logs'), (Join-Path $data 'profiles')) {
	if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d) }
}
foreach ($d in $data, (Join-Path $data 'logs'), (Join-Path $data 'profiles')) {
	Set-CloisonAcl -Path $d -Container -Readers $users
}

# 6. Service (LocalSystem, démarrage automatique).
$bin = '"' + (Join-Path $dest 'bin\charon-svc.exe') + '"'
if ($existing) {
	& sc.exe config $service binPath= $bin start= auto DisplayName= $product | Out-Null
	if ($LASTEXITCODE -ne 0) { Stop-Install "sc.exe config : code $LASTEXITCODE" }
} else {
	New-Service -Name $service -BinaryPathName $bin -DisplayName $product -StartupType Automatic `
		-Description 'Cœur IKEv2 (strongSwan) du client nomade CloisonOS' | Out-Null
}
Start-Service -Name $service

# 7. Raccourci du menu Démarrer pour tous les utilisateurs (l'ancien nom est retiré).
$old = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\$oldProduct.lnk"
if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
$lnk = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\$product.lnk"
$shell = New-Object -ComObject WScript.Shell
$s = $shell.CreateShortcut($lnk)
# conhost --headless : aucune console visible (le Terminal Windows ignore -WindowStyle Hidden).
$s.TargetPath = Join-Path $env:SystemRoot 'System32\conhost.exe'
$s.Arguments = '--headless "' + (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') + '" -NoProfile -STA -ExecutionPolicy RemoteSigned -File "' + (Join-Path $dest 'gui\CloisonInterface.ps1') + '"'
$s.WorkingDirectory = $dest
# Icône CloisonOS (sinon celle de conhost.exe).
$s.IconLocation = (Join-Path $dest 'gui\assets\cloison-os.ico') + ',0'
$s.Save()

Write-Output "Installé dans $dest ; service $service démarré ; raccourci « $product » créé."
if (-not $same) { Write-Output "Le dossier d'extraction $src peut être supprimé." }
