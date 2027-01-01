<#
.SYNOPSIS
    Script principal de l'outil d'automatisation de la nouvelle agence.

.DESCRIPTION
    Main.ps1 ne fait qu'appeler, dans l'ordre, les fonctions de Modules\AgenceTools.psm1 :

      1. Mission 1 - Prérequis : config.json, identifiants, connexion à DC01.
         Si ça échoue dès le départ, on affiche l'erreur (et on demande si le serveur est
         allumé s'il ne répond pas), puis on s'arrête : rien n'a été modifié.

      2. Mission 2 - Provisionnement : OU et comptes AD, puis enregistrements DNS.
         Si une partie plante, on continue quand même jusqu'à l'audit.

      3. Mission 3 - Audit : tests réseau et système, rapport CSV dans Reports\.

      4. Bilan : tout est passé, ou "ça a partiellement échoué" avec la liste de ce qui a raté.

    La CimSession vers DC01 est toujours refermée à la fin, même si une étape plante.

    Codes de sortie :
      0 = tout est passé
      1 = prérequis non remplis, rien n'a été modifié
      2 = partiellement échoué, voir le bilan

.PARAMETER ConfigPath
    Chemin du fichier de configuration. Par défaut : config.json, à côté de Main.ps1.

.EXAMPLE
    .\Main.ps1 -WhatIf

    Simulation : montre les OU, comptes et enregistrements DNS qui seraient créés, sans rien créer.
    L'audit tourne quand même, puisqu'il ne modifie rien sur les serveurs.

.EXAMPLE
    .\Main.ps1

    Exécution complète.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param (
    [Parameter()]
    [string]$ConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# On garde la simulation pour les comptes et le DNS, et on la coupe pour le reste :
# sinon le log, le rapport et la fermeture de la CimSession seraient simulés aussi
$simulation = [bool]$WhatIfPreference
$WhatIfPreference = $false

if (-not $ConfigPath) { $ConfigPath = Join-Path -Path $PSScriptRoot -ChildPath 'config.json' }

# ---------- Mission 1 : si un prérequis manque, on s'arrête avant d'avoir touché à quoi que ce soit ----------
try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'Modules\AgenceTools.psm1') -Force
    Initialize-AgenceLog -Directory (Join-Path -Path $PSScriptRoot -ChildPath 'Logs')

    Write-AgenceLog '=== Mission 1 : prérequis ==='
    $config     = Import-AgenceConfig -Path $ConfigPath
    $credential = Get-AgenceCredential -CredentialFile $config.CredentialFile
    $cimSession = Connect-AgenceInfrastructure -Server $config.DomainControllerIP -Credential $credential
}
catch {
    $message = "ARRÊT, rien n'a été modifié. $($_.Exception.Message)"
    if (Get-Command -Name Write-AgenceLog -ErrorAction SilentlyContinue) {
        Write-AgenceLog $message -Level ERREUR
    }
    else {
        # Cas d'erreur : c'est le module lui-même qui n'a pas chargé, donc le log n'existe pas encore
        Write-Host $message -ForegroundColor Red
    }
    exit 1
}

# ---------- Missions 2 et 3 : une étape qui plante n'empêche pas les suivantes, on note juste ce qui a raté ----------
$echecs = @()

# Statuts normaux renvoyés par les fonctions : tout le reste est un échec à signaler dans le bilan
$statutsOK = 'Créé', 'Corrigé', 'Déjà présent', 'Simulé'

try {
    Write-AgenceLog '=== Mission 2 : comptes AD ==='
    try {
        $comptes = @(New-AgenceUsers -CsvPath $config.CsvEmployes -Server $config.DomainControllerIP -Credential $credential `
                                     -DomainName $config.DomainName -DomainDN $config.DomainDN -WhatIf:$simulation)
        $comptes | Format-Table -AutoSize | Out-Host
        $comptes | Where-Object { $statutsOK -notcontains $_.Statut } | ForEach-Object { $echecs += "Compte '$($_.Nom)' : $($_.Statut)" }
    }
    catch {
        $echecs += "Comptes AD : $($_.Exception.Message)"
    }

    Write-AgenceLog '=== Mission 2 : enregistrements DNS ==='
    try {
        $dns = @(Add-AgenceDnsRecords -CsvPath $config.CsvServeurs -CimSession $cimSession -ZoneName $config.DomainName -WhatIf:$simulation)
        $dns | Format-Table -AutoSize | Out-Host
        $dns | Where-Object { $statutsOK -notcontains $_.Statut } | ForEach-Object { $echecs += "DNS '$($_.Nom)' : $($_.Statut)" }
    }
    catch {
        $echecs += "DNS : $($_.Exception.Message)"
    }

    if ($echecs.Count -gt 0) {
        Write-AgenceLog 'La mission 2 a partiellement échoué, on lance quand même l''audit.' -Level AVERTISSEMENT
    }

    Write-AgenceLog '=== Mission 3 : audit ==='
    try {
        $audit = @(Invoke-AgenceAudit -CsvPath $config.CsvServeurs -Server $config.DomainControllerIP -DomainName $config.DomainName `
                                      -Credential $credential -DiskWarningThresholdGB $config.DiskWarningThresholdGB `
                                      -ReportDirectory $config.ReportDirectory)
        $audit | Format-Table -Property Serveur, IP, Statut, DNS, Ping, WinRM_5985, RDP_3389, EspaceLibreGo, StatutDisque -AutoSize | Out-Host
    }
    catch {
        $echecs += "Audit : $($_.Exception.Message)"
    }
}
finally {
    # Passe ici dans tous les cas, même avec Ctrl+C
    Remove-CimSession -CimSession $cimSession -ErrorAction SilentlyContinue
}

# ---------- Bilan ----------
if ($echecs.Count -gt 0) {
    Write-AgenceLog 'Ça a partiellement échoué, voilà ce qui a raté :' -Level AVERTISSEMENT
    foreach ($echec in $echecs) { Write-AgenceLog "  - $echec" -Level AVERTISSEMENT }
    exit 2
}
Write-AgenceLog 'Terminé, tout est passé.' -Level OK
exit 0
