# SPDX-License-Identifier: BSD-2-Clause
#
# Contrôles des scripts PowerShell (CI et poste) : version de PowerShell, encodage, analyse
# syntaxique, PSScriptAnalyzer, tests de l'interface de phase zéro.
# Usage : powershell.exe -NoProfile -STA -File ci\check-powershell.ps1 (depuis la racine du dépôt)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$fail = 0
function Fail([string]$Message) { Write-Output "ÉCHEC : $Message"; $script:fail = 1 }

Write-Output "== PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)), $($ExecutionContext.SessionState.LanguageMode)"
if ($PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1) {
	Fail 'Windows PowerShell 5.1 attendu, celui des postes'
}

$files = @(Get-ChildItem -LiteralPath $root -Recurse -File |
	Where-Object { $_.Extension -in '.ps1', '.psm1', '.psd1' -and $_.FullName -notmatch '\\(build|\.git)\\' })
Write-Output "== $($files.Count) script(s)"

# Windows PowerShell 5.1 lit un script sans BOM dans la page de code locale : les accents
# seraient corrompus. Le BOM UTF-8 est donc exigé.
Write-Output '== Encodage (UTF-8 avec BOM)'
foreach ($f in $files) {
	$b = [System.IO.File]::ReadAllBytes($f.FullName)
	if ($b.Length -lt 3 -or $b[0] -ne 0xEF -or $b[1] -ne 0xBB -or $b[2] -ne 0xBF) { Fail "$($f.Name) : BOM UTF-8 absent" }
}

Write-Output '== Analyse syntaxique'
foreach ($f in $files) {
	$tokens = $null; $errors = $null
	[void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
	foreach ($e in $errors) { Fail "$($f.Name):$($e.Extent.StartLineNumber) : $($e.Message)" }
}

Write-Output '== PSScriptAnalyzer'
$psa = Get-Module -ListAvailable PSScriptAnalyzer | Sort-Object Version -Descending | Select-Object -First 1
if ($null -eq $psa) {
	Fail 'PSScriptAnalyzer absent (non téléchargé : il doit être fourni par l''image)'
} else {
	Write-Output "   version $($psa.Version)"
	Import-Module $psa.Path
	$settings = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
	foreach ($f in $files) {
		foreach ($r in Invoke-ScriptAnalyzer -Path $f.FullName -Settings $settings) {
			Fail "$($f.Name):$($r.Line) [$($r.Severity)] $($r.RuleName) : $($r.Message)"
		}
	}
}

Write-Output '== Tests de l''interface de phase zéro'
& powershell.exe -NoProfile -NonInteractive -STA -File (Join-Path $root 'gui\tests\Test-Client.ps1')
if ($LASTEXITCODE -ne 0) { Fail 'tests de l''interface' }

if ($fail -eq 0) { Write-Output '== Tous les contrôles PowerShell sont passés' } else { exit 1 }
