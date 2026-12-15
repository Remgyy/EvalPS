<#
.SYNOPSIS
    Module AgenceTools : fonctions métier de l'outil d'automatisation de l'agence.

.DESCRIPTION
    Toutes les fonctions appelées par Main.ps1. Chaque fonction devra avoir :
      - [CmdletBinding()] et des paramètres typés ([string], [int], [PSCredential], [CimSession])
      - des attributs de validation (Mandatory, ValidateScript, ValidateRange...)
      - Try / Catch / Finally avec -ErrorAction Stop
      - un bloc d'aide (.SYNOPSIS, .PARAMETER, .EXAMPLE)

    Compatible Windows PowerShell 5.1.
#>

Set-StrictMode -Version Latest

#region Journalisation

# Fichier de log de l'exécution en cours (défini par Initialize-AgenceLog)
$script:AgenceLogFile = $null

function Initialize-AgenceLog {
    <#
    .SYNOPSIS
        Prépare le fichier de log de l'exécution.
    .DESCRIPTION
        Crée le dossier Logs\ s'il n'existe pas et choisit un fichier horodaté
        (Agence_AAAAMMJJ_HHmmss.log). Write-AgenceLog écrira dedans ensuite.
        Logs\ est ignoré par Git : c'est généré, pas du code.
    .PARAMETER Directory
        Dossier où ranger les logs.
    .EXAMPLE
        Initialize-AgenceLog -Directory "$PSScriptRoot\Logs"
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Directory
    )

    try {
        if (-not (Test-Path -Path $Directory -PathType Container)) {
            New-Item -Path $Directory -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        $nomFichier = 'Agence_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss')
        $script:AgenceLogFile = Join-Path -Path $Directory -ChildPath $nomFichier
    }
    catch {
        throw "Impossible de créer le dossier de logs '$Directory' : $($_.Exception.Message)"
    }
}

function Write-AgenceLog {
    <#
    .SYNOPSIS
        Affiche un message horodaté et le garde dans le fichier de log.
    .DESCRIPTION
        Le sujet demande de "journaliser l'information" (ex : un compte qui existe déjà)
        et d'afficher des erreurs claires. Plutôt que des Write-Host partout, tout passe ici :
        une couleur par niveau à l'écran + une ligne dans le fichier de log.
        Si l'écriture du log rate, on prévient mais on ne bloque jamais le script.
    .PARAMETER Message
        Le texte à afficher.
    .PARAMETER Level
        INFO (par défaut), OK, AVERTISSEMENT ou ERREUR.
    .EXAMPLE
        Write-AgenceLog -Message "Utilisateur claurent créé" -Level OK
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string]$Message,

        [Parameter(Position = 1)]
        [ValidateSet('INFO', 'OK', 'AVERTISSEMENT', 'ERREUR')]
        [string]$Level = 'INFO'
    )

    $ligne = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message

    $couleur = switch ($Level) {
        'OK'            { 'Green' }
        'AVERTISSEMENT' { 'Yellow' }
        'ERREUR'        { 'Red' }
        default         { 'Gray' }
    }
    Write-Host $ligne -ForegroundColor $couleur

    if ($script:AgenceLogFile) {
        try {
            Add-Content -Path $script:AgenceLogFile -Value $ligne -Encoding UTF8 -ErrorAction Stop
        }
        catch {
            Write-Warning "Impossible d'écrire dans le log : $($_.Exception.Message)"
        }
    }
}

#endregion

#region Mission 1 - Validation de l'environnement et connexion

function Import-AgenceConfig {
    <#
    .SYNOPSIS
        Charge config.json, vérifie tout, et renvoie les valeurs pour la suite.
    .DESCRIPTION
        Initialise les valeurs ($config) que les autres fonctions prennent en paramètres.
        Avant de les renvoyer, on vérifie :
          - que le fichier existe, se lit, et que c'est du JSON valide (try/catch sur ConvertFrom-Json) ;
          - que les 8 clés obligatoires (les champs de config.json) sont présentes ET non vides ;
          - que DomainControllerIP est une vraie IPv4 et DiskWarningThresholdGB un entier > 0 ;
          - que les 2 CSV existent et ne sont pas vides (leur contenu sera lu en missions 2 et 3) ;
          - que le dossier des rapports existe, sinon on le crée.
        Au moindre problème : throw avec un message clair (c'est Main.ps1 qui fera exit 1).
        Les chemins relatifs (.\Data\...) sont calculés depuis le dossier de config.json,
        comme ça le script marche peu importe d'où on le lance.
    .PARAMETER Path
        Chemin du fichier config.json.
    .EXAMPLE
        $config = Import-AgenceConfig -Path "$PSScriptRoot\config.json"
        $config.DomainControllerIP   # -> 192.168.100.10
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Path
    )

    # 1. Le fichier existe ?
    # Cas d'erreur : mauvais chemin, fichier renommé ou supprimé (ex : -Path .\confg.json)
    if (-not (Test-Path -Path $Path -PathType Leaf)) {
        throw "Fichier de configuration introuvable : '$Path'."
    }
    $cheminConfig = (Resolve-Path -Path $Path).ProviderPath
    $dossierBase  = Split-Path -Path $cheminConfig -Parent

    # 2. On le lit, puis 3. on vérifie que c'est du JSON valide
    try {
        $contenu = Get-Content -Path $cheminConfig -Raw -Encoding UTF8 -ErrorAction Stop
    }
    catch {
        # Cas d'erreur : fichier verrouillé par un autre programme ou droits insuffisants
        throw "Impossible de lire '$cheminConfig' : $($_.Exception.Message)"
    }
    try {
        $json = $contenu | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        # Cas d'erreur : virgule oubliée entre deux lignes, guillemet manquant, accolade pas fermée,
        # ou backslash simple dans un chemin ("C:\Temp" au lieu de "C:\\Temp")
        throw "config.json n'est pas un JSON valide : $($_.Exception.Message)"
    }

    # 4. Les clés obligatoires : présentes et non vides
    $clesObligatoires = 'DomainControllerIP', 'DomainName', 'DomainDN', 'CredentialFile',
                        'CsvEmployes', 'CsvServeurs', 'ReportDirectory', 'DiskWarningThresholdGB'
    foreach ($cle in $clesObligatoires) {
        # Cas d'erreur : clé supprimée ou mal orthographiée (ex : "DomainControlerIP" avec un seul l)
        if ($json.PSObject.Properties.Name -notcontains $cle) {
            throw "Clé obligatoire absente de config.json : '$cle'."
        }
        # Cas d'erreur : clé présente mais vide (ex : "DomainName": "" ou "DomainName": "   ")
        if ([string]::IsNullOrWhiteSpace([string]$json.$cle)) {
            throw "Clé obligatoire vide dans config.json : '$cle'."
        }
    }

    # On vérifie aussi que les valeurs ont du sens (une IP qui n'en est pas une = plantage plus loin)
    # Cas d'erreur : faute de frappe dans l'IP (ex : "192.168.100" ou "192.168.100.300")
    # (le -match impose 4 nombres séparés par des points : TryParse seul accepterait "192.168.100")
    $ip = $null
    if ([string]$json.DomainControllerIP -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or
        -not [System.Net.IPAddress]::TryParse([string]$json.DomainControllerIP, [ref]$ip)) {
        throw "DomainControllerIP n'est pas une adresse IP valide : '$($json.DomainControllerIP)'."
    }
    # Cas d'erreur : seuil pas numérique (ex : "15Go"), à 0 ou négatif
    $seuil = 0
    if (-not [int]::TryParse([string]$json.DiskWarningThresholdGB, [ref]$seuil) -or $seuil -le 0) {
        throw "DiskWarningThresholdGB doit être un entier supérieur à 0 (valeur : '$($json.DiskWarningThresholdGB)')."
    }

    # Petit outil : transforme un chemin relatif (.\Data\x.csv) en chemin complet depuis le dossier de config.json
    $versCheminComplet = {
        param([string]$chemin)
        if ([System.IO.Path]::IsPathRooted($chemin)) { return $chemin }
        return [System.IO.Path]::GetFullPath((Join-Path -Path $dossierBase -ChildPath $chemin))
    }

    # 5. Les 2 CSV existent et ne sont pas vides
    $cheminsCsv = @{}
    foreach ($cle in 'CsvEmployes', 'CsvServeurs') {
        $cheminCsv = & $versCheminComplet ([string]$json.$cle)
        # Cas d'erreur : CSV déplacé, renommé, ou chemin faux dans config.json (ex : .\Datas\employes.csv)
        if (-not (Test-Path -Path $cheminCsv -PathType Leaf)) {
            throw "Fichier CSV introuvable ($cle) : '$cheminCsv'."
        }
        try {
            $lignes = @(Import-Csv -Path $cheminCsv -ErrorAction Stop)
        }
        catch {
            # Cas d'erreur : CSV ouvert et verrouillé par Excel, ou droits insuffisants
            throw "Impossible de lire le CSV '$cheminCsv' : $($_.Exception.Message)"
        }
        # Cas d'erreur : fichier vide, ou seulement la ligne d'en-têtes (Prenom,Nom,...) sans données
        if ($lignes.Count -eq 0) {
            throw "Le fichier CSV '$cheminCsv' ($cle) est vide."
        }
        $cheminsCsv[$cle] = $cheminCsv
    }

    # 6. Le dossier des rapports : on le crée s'il n'existe pas
    $dossierRapports = & $versCheminComplet ([string]$json.ReportDirectory)
    if (-not (Test-Path -Path $dossierRapports -PathType Container)) {
        try {
            New-Item -Path $dossierRapports -ItemType Directory -Force -ErrorAction Stop | Out-Null
            Write-AgenceLog "Dossier des rapports créé : $dossierRapports"
        }
        catch {
            # Cas d'erreur : chemin impossible (ex : lecteur Z:\ qui n'existe pas) ou pas les droits d'écriture
            throw "Impossible de créer le dossier des rapports '$dossierRapports' : $($_.Exception.Message)"
        }
    }

    Write-AgenceLog "Configuration chargée et validée : $cheminConfig" -Level OK

    # On renvoie un objet propre, avec des chemins complets, pour les autres fonctions
    return [pscustomobject]@{
        DomainControllerIP     = [string]$json.DomainControllerIP
        DomainName             = [string]$json.DomainName
        DomainDN               = [string]$json.DomainDN
        CredentialFile         = & $versCheminComplet ([string]$json.CredentialFile)
        CsvEmployes            = $cheminsCsv['CsvEmployes']
        CsvServeurs            = $cheminsCsv['CsvServeurs']
        ReportDirectory        = $dossierRapports
        DiskWarningThresholdGB = $seuil
    }
}

function Get-AgenceCredential {
    <#
    .SYNOPSIS
        Récupère les identifiants admin du domaine, sans jamais de mot de passe en clair.
    .DESCRIPTION
        Si le fichier CredentialFile existe : Import-Clixml dessus.
        Sinon : Get-Credential, puis on propose de l'écrire (Export-Clixml) pour le garder.
        Dans les deux cas, on renvoie un objet PSCredential, que les autres fonctions
        prennent en paramètre (-Credential $cred).

        Le XML créé par Export-Clixml est chiffré par Windows (DPAPI) : seul TON compte,
        sur TON PC, peut le relire. Il est rangé hors du dépôt (C:\Temp) et .gitignore
        exclut *.xml en plus : il ne peut pas finir dans Git.
    .PARAMETER CredentialFile
        Chemin du fichier XML d'identifiants (config.json : CredentialFile).
    .PARAMETER UserName
        Compte proposé par défaut dans la fenêtre de saisie.
    .EXAMPLE
        $cred = Get-AgenceCredential -CredentialFile $config.CredentialFile
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.PSCredential])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$CredentialFile,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$UserName = 'LAB\Administrateur'
    )

    # 1. Le fichier existe : on le relit
    if (Test-Path -Path $CredentialFile -PathType Leaf) {
        try {
            $credential = Import-Clixml -Path $CredentialFile -ErrorAction Stop
            if ($credential -isnot [System.Management.Automation.PSCredential]) {
                throw "le fichier ne contient pas des identifiants."
            }
            Write-AgenceLog "Identifiants chargés depuis '$CredentialFile' (compte $($credential.UserName))." -Level OK
            return $credential
        }
        catch {
            # Cas d'erreur : XML créé sur un autre PC ou par un autre compte Windows (DPAPI refuse),
            # ou fichier abîmé -> pas bloquant, on redemande les identifiants
            Write-AgenceLog "Fichier d'identifiants inutilisable ($($_.Exception.Message)) : nouvelle saisie." -Level AVERTISSEMENT
        }
    }

    # 2. Pas de fichier (ou inutilisable) : on demande
    $credential = Get-Credential -UserName $UserName -Message 'Identifiants administrateur du domaine lab.local'
    if ($null -eq $credential) {
        # Cas d'erreur : l'utilisateur a cliqué sur Annuler
        throw "Saisie des identifiants annulée."
    }

    # 3. On propose de les garder pour la prochaine fois
    $reponse = Read-Host "Sauvegarder ces identifiants (chiffrés) dans '$CredentialFile' ? (O/N)"
    if ($reponse -match '^(o|oui)$') {
        try {
            $dossier = Split-Path -Path $CredentialFile -Parent
            if ($dossier -and -not (Test-Path -Path $dossier -PathType Container)) {
                New-Item -Path $dossier -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }
            $credential | Export-Clixml -Path $CredentialFile -Force -ErrorAction Stop
            Write-AgenceLog "Identifiants sauvegardés (chiffrés) dans '$CredentialFile'." -Level OK
        }
        catch {
            # Cas d'erreur : pas le droit d'écrire dans le dossier -> pas grave, on continue sans sauvegarde
            Write-AgenceLog "Sauvegarde des identifiants impossible : $($_.Exception.Message)" -Level AVERTISSEMENT
        }
    }

    return $credential
}

function Connect-AgenceInfrastructure {
    <#
    .SYNOPSIS
        Vérifie qu'on peut parler à DC01 (AD + WinRM) et ouvre la CimSession.
    .DESCRIPTION
        On fait un try Get-ADDomain -Server <IP de DC01> -Credential $cred : si ça répond,
        l'AD est joignable ET les identifiants sont bons.
        Puis on ouvre une CimSession (connexion WinRM) vers DC01 : c'est elle que la
        mission 2 réutilise pour créer les enregistrements DNS.
        Si un des deux tests rate, on remonte l'erreur exacte ($_.Exception.Message) avec throw.
        Pas d'exit ici (ça fermerait la console) : c'est Main.ps1 qui attrape et fait exit 1.
        La CimSession renvoyée doit être fermée par Main.ps1 dans son bloc Finally.
    .PARAMETER Server
        Adresse IP du contrôleur de domaine (config.json : DomainControllerIP).
        On prend l'IP et pas "DC01" : le PC hors domaine ne sait pas forcément résoudre ce nom.
    .PARAMETER Credential
        Identifiants admin renvoyés par Get-AgenceCredential.
    .EXAMPLE
        $cim = Connect-AgenceInfrastructure -Server $config.DomainControllerIP -Credential $cred
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Management.Infrastructure.CimSession])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential
    )

    # 1. Les modules RSAT sont là ?
    foreach ($module in 'ActiveDirectory', 'DnsServer') {
        if (-not (Get-Module -ListAvailable -Name $module)) {
            # Cas d'erreur : RSAT pas installé sur le poste (Paramètres > Fonctionnalités facultatives)
            throw "Module '$module' introuvable : installe les outils RSAT correspondants."
        }
    }
    try {
        # Sur un PC hors domaine, le module AD essaie de monter un lecteur AD: et râle : on lui dit de ne pas le faire
        $env:ADPS_LoadDefaultDrive = 0
        Import-Module -Name ActiveDirectory -ErrorAction Stop -WarningAction SilentlyContinue
        Import-Module -Name DnsServer -ErrorAction Stop
    }
    catch {
        throw "Chargement des modules RSAT impossible : $($_.Exception.Message)"
    }

    # 2. Test Active Directory
    try {
        $domaine = Get-ADDomain -Server $Server -Credential $Credential -ErrorAction Stop
        Write-AgenceLog "Accès AD OK : domaine $($domaine.DNSRoot) ($($domaine.NetBIOSName)) via $Server." -Level OK
    }
    catch {
        # Cas d'erreur : DC01 éteint, mauvaise IP, port 9389 (AD Web Services) bloqué,
        # ou mauvais login / mot de passe
        throw "Accès Active Directory impossible sur $Server : $($_.Exception.Message)"
    }

    # 3. Ouverture de la CimSession (WinRM, port 5985)
    try {
        $cimSession = New-CimSession -ComputerName $Server -Credential $Credential -ErrorAction Stop
        Write-AgenceLog "CimSession ouverte vers $Server." -Level OK
        return $cimSession
    }
    catch {
        # Cas d'erreur : WinRM pas activé sur DC01, port 5985 bloqué par le pare-feu,
        # ou IP absente des TrustedHosts du poste (obligatoire hors domaine)
        throw "Ouverture de la CimSession vers $Server impossible : $($_.Exception.Message)"
    }
}
#endregion

#region Mission 2 - Provisionnement AD et DNS
# TODO : New-AgenceUsers       -> OU par département + comptes (SupportsShouldProcess / -WhatIf)
# TODO : Add-AgenceDnsRecords  -> enregistrements A dans la zone lab.local via la CimSession
#endregion

#region Mission 3 - Supervision et audit
# TODO : Invoke-AgenceAudit    -> DNS, ping, ports 5985/3389, disque C:, services DNS/NTDS
# TODO : export du rapport Audit_Agence_AAAAMMJJ_HHmm (.csv / .html) dans Reports\
#endregion

# Fonctions visibles depuis Main.ps1 (liste complétée au fur et à mesure)
Export-ModuleMember -Function Initialize-AgenceLog, Write-AgenceLog, Import-AgenceConfig, Get-AgenceCredential,
                              Connect-AgenceInfrastructure
