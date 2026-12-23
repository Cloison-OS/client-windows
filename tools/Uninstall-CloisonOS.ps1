# SPDX-License-Identifier: BSD-2-Clause
#
# Désinstallation d'une installation faite depuis l'archive .zip (client-windows#6), en
# administrateur. Une installation par le .msi se désinstalle par Paramètres, Applications.
# Les profils et journaux (%ProgramData%\CloisonOS) sont conservés, sauf avec -RemoveData.

#Requires -RunAsAdministrator
[CmdletBinding()]
param([switch]$RemoveData)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$service = 'cloison-nomade'
$product = 'CloisonOS VPN'
$oldProduct = 'CloisonOS accès nomade'   # nom des versions antérieures à la 0.0.1-rc.3
$dest = Join-Path $env:ProgramFiles 'CloisonOS'
if (-not (Test-Path -LiteralPath (Join-Path $dest '.installation-zip'))) {
	Write-Error "Pas d'installation depuis le .zip dans $dest : pour le .msi, passer par Paramètres, Applications."
	exit 1
}

if (Get-Service -Name $service -ErrorAction SilentlyContinue) {
	Stop-Service -Name $service -Force
	(Get-Service -Name $service).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
	& sc.exe delete $service | Out-Null
	if ($LASTEXITCODE -ne 0) { Write-Error "sc.exe delete : code $LASTEXITCODE"; exit 1 }
}
foreach ($n in $product, $oldProduct) {
	$lnk = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\$n.lnk"
	if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force }
}
Remove-Item -LiteralPath $dest -Recurse -Force
if ($RemoveData) {
	$data = Join-Path $env:ProgramData 'CloisonOS'
	if (Test-Path -LiteralPath $data) { Remove-Item -LiteralPath $data -Recurse -Force }
}
Write-Output "Client désinstallé$(if ($RemoveData) { ', données supprimées' } else { ' (profils et journaux conservés)' })."
