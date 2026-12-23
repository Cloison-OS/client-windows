# SPDX-License-Identifier: BSD-2-Clause
#
# Supprime un profil de connexion du client nomade Windows (phase zéro, client-windows#4).
# À lancer en administrateur ; l'interface le lance avec élévation. Le nom est validé, et seul
# le dossier de ce profil sous %ProgramData%\CloisonOS\profiles\ est supprimé (clé du poste
# comprise).
#
# Usage :
#   powershell.exe -NoProfile -File Remove-CloisonProfile.ps1 -Name <profil> [-ResultFile <fichier>]
# -ResultFile : résultat écrit dans ce fichier (« OK : … » ou « ERREUR : … »).

#Requires -RunAsAdministrator
[CmdletBinding()]
param(
	[Parameter(Mandatory)][string]$Name,
	[string]$ResultFile
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
trap {
	if ($ResultFile) { [System.IO.File]::WriteAllText($ResultFile, "ERREUR : $($_.Exception.Message)", (New-Object System.Text.UTF8Encoding($false))) }
	Write-Error $_ -ErrorAction Continue
	exit 1
}
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'gui\CloisonNomade.psm1') -Force

if (-not (Test-CloisonProfileName $Name)) { throw "nom de profil invalide : $Name" }
$paths = Get-CloisonPaths
$dir = Join-Path $paths.Profiles $Name
if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw "profil absent : $Name" }
# Le dossier doit être directement sous profiles\ (aucun lien ni chemin détourné).
$item = Get-Item -LiteralPath $dir -Force
if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw "dossier de profil détourné (lien) : $dir" }
if ((Split-Path -Parent $item.FullName) -ne (Get-Item -LiteralPath $paths.Profiles).FullName) { throw "chemin inattendu : $dir" }
Remove-Item -LiteralPath $dir -Recurse -Force

$msg = "Profil $Name supprimé."
if ($ResultFile) { [System.IO.File]::WriteAllText($ResultFile, "OK : $msg", (New-Object System.Text.UTF8Encoding($false))) }
Write-Output $msg
