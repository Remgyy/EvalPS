<#
.SYNOPSIS
    Script orchestrateur de l'outil d'automatisation de la nouvelle agence.

.DESCRIPTION
    Main.ps1 ne contient AUCUN traitement métier : il se contente d'appeler,
    dans l'ordre, les fonctions du module Modules\AgenceTools.psm1.

    Déroulé prévu :
      1. Mission 1 - Prérequis
         - Charger et valider config.json
         - Récupérer les identifiants (Import-Clixml ou Get-Credential)
         - Tester l'accès AD (Get-ADDomain) et ouvrir la CimSession vers DC01
         - En cas d'échec : message clair + exit 1
      2. Mission 2 - Provisionnement
         - Créer les OU et les utilisateurs AD (Data\employes.csv)
         - Créer les enregistrements DNS A (Data\serveurs.csv)
      3. Mission 3 - Audit
         - Tests réseau + audit système distant
         - Export du rapport horodaté dans Reports\
      4. Nettoyage : fermeture de la CimSession (bloc Finally)

.EXAMPLE
    .\Main.ps1
#>

# TODO : à écrire après les missions 1, 2 et 3.
