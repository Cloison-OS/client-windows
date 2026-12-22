# SPDX-License-Identifier: BSD-2-Clause
# Règles de PSScriptAnalyzer pour les scripts du client Windows : erreurs et avertissements,
# sauf les règles sans objet ici (justification sur chaque ligne).
@{
	Severity     = @('Error', 'Warning')
	ExcludeRules = @(
		# Fonctions internes d'une interface, sans mode -WhatIf ni -Confirm.
		'PSUseShouldProcessForStateChangingFunctions',
		# Noms au pluriel voulus (Get-CloisonPaths, Get-Profiles…).
		'PSUseSingularNouns'
	)
}
