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
            # -WhatIf:$false : le log s'écrit même quand on simule (sinon Add-Content simule aussi)
            Add-Content -Path $script:AgenceLogFile -Value $ligne -Encoding UTF8 -ErrorAction Stop -WhatIf:$false
        }
        catch {
            Write-Warning "Impossible d'écrire dans le log : $($_.Exception.Message)"
        }
    }
}

#endregion

#region Outils communs

function Test-AgenceIPv4 {
    <#
    .SYNOPSIS
        Dit si un texte est une vraie adresse IPv4 (vrai ou faux).
    .DESCRIPTION
        On impose 4 nombres séparés par des points, puis on vérifie que l'adresse existe.
        TryParse tout seul ne suffit pas : il accepte "192.168.100" et le complète en silence.
    .PARAMETER Adresse
        Texte à vérifier.
    .EXAMPLE
        Test-AgenceIPv4 -Adresse '192.168.100.300'   # -> False
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param (
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Adresse
    )

    $ip = $null
    return ($Adresse -match '^\d{1,3}(\.\d{1,3}){3}$' -and [System.Net.IPAddress]::TryParse($Adresse, [ref]$ip))
}

function Import-AgenceCsv {
    <#
    .SYNOPSIS
        Lit un CSV et vérifie qu'il contient bien les colonnes attendues.
    .DESCRIPTION
        Les missions 2 et 3 lisent toutes un CSV : la vérification est écrite une seule fois ici.
        Au moindre problème : throw avec un message clair.
    .PARAMETER Path
        Chemin du fichier CSV.
    .PARAMETER Colonnes
        Colonnes qui doivent être présentes.
    .EXAMPLE
        $serveurs = @(Import-AgenceCsv -Path $config.CsvServeurs -Colonnes 'Nom', 'IP')
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string[]]$Colonnes
    )

    try {
        $lignes = @(Import-Csv -Path $Path -Encoding UTF8 -ErrorAction Stop)
    }
    catch {
        # Cas d'erreur : fichier absent ou droits insuffisants
        throw "Impossible de lire '$Path' : $($_.Exception.Message)"
    }
    # Cas d'erreur : fichier vide, ou seulement la ligne d'en-têtes
    if ($lignes.Count -eq 0) {
        throw "Le fichier '$Path' ne contient aucune ligne."
    }
    foreach ($colonne in $Colonnes) {
        # Cas d'erreur : colonne renommée ou oubliée, ou CSV enregistré par Excel avec des ";"
        if ($lignes[0].PSObject.Properties.Name -notcontains $colonne) {
            throw "Colonne '$colonne' absente de '$Path' (attendu : $($Colonnes -join ','))."
        }
    }
    return $lignes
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
    if (-not (Test-AgenceIPv4 -Adresse ([string]$json.DomainControllerIP))) {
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
        [string]$UserName = 'LAB\Administrator'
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
        $message = "Accès Active Directory impossible sur $Server : $($_.Exception.Message)"
        if (-not (Test-Connection -ComputerName $Server -Count 1 -Quiet)) {
            $message += " $Server ne répond pas au ping : le serveur est-il allumé ?"
        }
        throw $message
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

function ConvertTo-AgenceLogin {
    <#
    .SYNOPSIS
        Fabrique le login "pnom" : Camille Laurent -> claurent.
    .DESCRIPTION
        1re lettre du prénom + nom, le tout en minuscules.
        On enlève aussi les accents, espaces et tirets (Élodie Le-Gall -> elegall),
        et on coupe à 20 caractères : c'est la limite de l'AD pour un SamAccountName.
    .PARAMETER Prenom
        Prénom de l'employé.
    .PARAMETER Nom
        Nom de l'employé.
    .EXAMPLE
        ConvertTo-AgenceLogin -Prenom 'Camille' -Nom 'Laurent'   # -> claurent
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Prenom,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Nom
    )

    # FormD sépare la lettre de son accent (é -> e + ´), ensuite on ne garde que a-z et 0-9
    $nettoyer = {
        param([string]$texte)
        $texte.Normalize([System.Text.NormalizationForm]::FormD).ToLowerInvariant() -replace '[^a-z0-9]', ''
    }
    $p = & $nettoyer $Prenom
    $n = & $nettoyer $Nom

    # Cas d'erreur : prénom ou nom sans aucune lettre utilisable (ex : "-" ou "???")
    if (-not $p -or -not $n) {
        throw "Impossible de fabriquer un login avec '$Prenom' '$Nom'."
    }

    $login = $p.Substring(0, 1) + $n
    return $login.Substring(0, [Math]::Min(20, $login.Length))
}

function New-AgencePassword {
    <#
    .SYNOPSIS
        Génère un mot de passe temporaire complexe, au hasard.
    .DESCRIPTION
        Le sujet interdit tout mot de passe en clair dans le dépôt : on n'en écrit donc aucun,
        on en tire un différent pour chaque compte.
        Il contient toujours au moins une majuscule, une minuscule, un chiffre et un symbole,
        pour respecter la règle de complexité de l'AD.
        Le tirage passe par le générateur cryptographique de Windows : Get-Random n'est pas
        fait pour des secrets en PowerShell 5.1.
    .PARAMETER Length
        Longueur du mot de passe (12 à 64, 14 par défaut).
    .EXAMPLE
        New-AgencePassword -Length 16
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param (
        [Parameter()]
        [ValidateRange(12, 64)]
        [int]$Length = 14
    )

    # Sans les caractères qui se confondent à la lecture (O/0, I/l/1)
    $familles = 'ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnopqrstuvwxyz', '23456789', '!@#%*+-=?'
    $tous     = -join $familles

    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        # Petit outil : un nombre au hasard entre 0 et $max - 1
        $tirer = {
            param([int]$max)
            $octets = New-Object byte[] 4
            $rng.GetBytes($octets)
            [int]([BitConverter]::ToUInt32($octets, 0) % $max)
        }

        # 1 caractère de chaque famille, puis on complète avec n'importe lesquels
        $caracteres = New-Object System.Collections.Generic.List[char]
        foreach ($famille in $familles) { $caracteres.Add($famille[(& $tirer $famille.Length)]) }
        while ($caracteres.Count -lt $Length) { $caracteres.Add($tous[(& $tirer $tous.Length)]) }

        # On mélange, sinon le mot de passe commencerait toujours par majuscule, minuscule, chiffre, symbole
        $resultat = ''
        while ($caracteres.Count -gt 0) {
            $i = & $tirer $caracteres.Count
            $resultat += $caracteres[$i]
            $caracteres.RemoveAt($i)
        }
        return $resultat
    }
    finally {
        $rng.Dispose()
    }
}

function New-AgenceUsers {
    <#
    .SYNOPSIS
        Crée les OU des départements et les comptes AD des employés.
    .DESCRIPTION
        1. On lit employes.csv et on vérifie les colonnes (Prenom, Nom, Departement, Titre).
        2. Les OU d'abord : un compte a besoin de son OU pour être créé au bon endroit.
        3. Puis les comptes : login pnom en minuscules (Camille Laurent -> claurent),
           mot de passe temporaire au hasard, à changer à la première connexion.

        Idempotence : avant chaque création on check. Si l'OU ou le compte existe déjà,
        on le note dans le log et on passe au suivant, sans rien supprimer ni modifier.
        On peut donc relancer le script autant de fois qu'on veut.

        Une erreur sur un employé n'arrête pas les autres.
        Avec -WhatIf, on affiche ce qui serait créé sans rien créer.

        Les mots de passe temporaires s'affichent une seule fois, à la création, pour que
        l'admin les transmette. Ils ne vont ni dans le log, ni dans un fichier, ni dans Git.
        S'il en rate un, il faut le réinitialiser dans l'AD.
    .PARAMETER CsvPath
        Chemin de employes.csv (config.json : CsvEmployes).
    .PARAMETER Server
        Adresse IP du contrôleur de domaine (config.json : DomainControllerIP).
    .PARAMETER Credential
        Identifiants admin renvoyés par Get-AgenceCredential.
    .PARAMETER DomainName
        Nom du domaine, pour l'identifiant complet claurent@lab.local (config.json : DomainName).
    .PARAMETER DomainDN
        Racine de l'annuaire où créer les OU (config.json : DomainDN).
    .EXAMPLE
        New-AgenceUsers -CsvPath $config.CsvEmployes -Server $config.DomainControllerIP -Credential $cred `
                        -DomainName $config.DomainName -DomainDN $config.DomainDN -WhatIf

        Simulation : montre les OU et les comptes qui seraient créés.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^DC=')]
        [string]$DomainDN
    )

    # 1. Lire le CSV et vérifier les colonnes
    $employes = @(Import-AgenceCsv -Path $CsvPath -Colonnes 'Prenom', 'Nom', 'Departement', 'Titre')

    # Paramètres communs à toutes les commandes AD, pour ne pas les répéter à chaque ligne
    $ad = @{ Server = $Server; Credential = $Credential; ErrorAction = 'Stop' }

    # 2. Les OU d'abord, une par département
    $cheminsOU = @{}
    $departements = $employes | ForEach-Object { ([string]$_.Departement).Trim() } | Where-Object { $_ } | Sort-Object -Unique
    foreach ($departement in $departements) {
        try {
            # Dans un filtre AD, une apostrophe se double (ex : Bureau d''etudes)
            $nomFiltre = $departement -replace "'", "''"
            $ou = Get-ADOrganizationalUnit -Filter "Name -eq '$nomFiltre'" -SearchBase $DomainDN -SearchScope OneLevel @ad

            if ($ou) {
                Write-AgenceLog "OU '$departement' déjà présente, on passe."
                $cheminsOU[$departement] = $ou.DistinguishedName
            }
            elseif ($PSCmdlet.ShouldProcess("OU=$departement,$DomainDN", "Créer l'OU")) {
                $ou = New-ADOrganizationalUnit -Name $departement -Path $DomainDN -PassThru @ad
                Write-AgenceLog "OU '$departement' créée." -Level OK
                $cheminsOU[$departement] = $ou.DistinguishedName
            }
            else {
                # En simulation l'OU n'existe pas : on note où elle serait, pour simuler aussi les comptes
                $cheminsOU[$departement] = "OU=$departement,$DomainDN"
            }
        }
        catch {
            # Cas d'erreur : DC01 injoignable en cours de route, ou compte sans droit de créer une OU
            Write-AgenceLog "OU '$departement' : $($_.Exception.Message)" -Level ERREUR
        }
    }

    # 3. Les comptes
    foreach ($employe in $employes) {
        $prenom      = ([string]$employe.Prenom).Trim()
        $nom         = ([string]$employe.Nom).Trim()
        $departement = ([string]$employe.Departement).Trim()
        $titre       = ([string]$employe.Titre).Trim()

        # Cas d'erreur : une case vide dans le CSV
        if (-not $prenom -or -not $nom -or -not $departement -or -not $titre) {
            Write-AgenceLog "Ligne incomplète dans le CSV ('$prenom' '$nom'), ignorée." -Level AVERTISSEMENT
            [pscustomobject]@{ Login = $null; Nom = "$prenom $nom".Trim(); Departement = $departement; Statut = 'Ligne ignorée'; MotDePasseTemporaire = $null }
            continue
        }
        # Cas d'erreur : l'OU n'a pas pu être créée juste au-dessus
        if (-not $cheminsOU.ContainsKey($departement)) {
            Write-AgenceLog "$prenom $nom : pas d'OU '$departement', compte non créé." -Level ERREUR
            [pscustomobject]@{ Login = $null; Nom = "$prenom $nom"; Departement = $departement; Statut = 'Erreur'; MotDePasseTemporaire = $null }
            continue
        }

        $motDePasse = $null
        $login      = $null
        try {
            $login    = ConvertTo-AgenceLogin -Prenom $prenom -Nom $nom
            $existant = Get-ADUser -Filter "SamAccountName -eq '$login'" @ad

            if ($existant) {
                if ($existant.GivenName -eq $prenom -and $existant.Surname -eq $nom) {
                    Write-AgenceLog "Compte '$login' déjà présent, on passe."
                    $statut = 'Déjà présent'
                }
                else {
                    # Cas d'erreur : homonyme de login (Camille et Chloé Laurent -> claurent) : à régler à la main
                    Write-AgenceLog "Login '$login' déjà pris par $($existant.Name) : $prenom $nom non créé." -Level AVERTISSEMENT
                    $statut = 'Login déjà pris'
                }
            }
            elseif ($PSCmdlet.ShouldProcess("$login ($prenom $nom) dans $($cheminsOU[$departement])", 'Créer le compte')) {
                $motDePasse = New-AgencePassword
                $compte = @{
                    Name                  = "$prenom $nom"
                    DisplayName           = "$prenom $nom"
                    GivenName             = $prenom
                    Surname               = $nom
                    SamAccountName        = $login
                    UserPrincipalName     = "$login@$DomainName"
                    Department            = $departement
                    Title                 = $titre
                    Path                  = $cheminsOU[$departement]
                    AccountPassword       = ConvertTo-SecureString -String $motDePasse -AsPlainText -Force
                    ChangePasswordAtLogon = $true
                    Enabled               = $true
                }
                New-ADUser @compte @ad
                Write-AgenceLog "Compte '$login' créé ($prenom $nom, $departement)." -Level OK
                $statut = 'Créé'
            }
            else {
                $statut = 'Simulé'
            }
        }
        catch {
            # Cas d'erreur : mot de passe refusé par la stratégie du domaine, droits insuffisants, DC01 injoignable
            Write-AgenceLog "$prenom $nom : $($_.Exception.Message)" -Level ERREUR
            $motDePasse = $null
            $statut     = 'Erreur'
        }

        [pscustomobject]@{
            Login                = $login
            Nom                  = "$prenom $nom"
            Departement          = $departement
            Statut               = $statut
            MotDePasseTemporaire = $motDePasse
        }
    }
}

function Add-AgenceDnsRecords {
    <#
    .SYNOPSIS
        Crée les enregistrements DNS (A) des serveurs de l'agence sur DC01.
    .DESCRIPTION
        Un enregistrement A, c'est un lien nom -> IP (srv-agence-app -> 192.168.100.20).
        Pour chaque ligne de serveurs.csv, on regarde d'abord ce que le DNS connaît déjà :
          - nom inconnu : on crée l'enregistrement ;
          - nom connu avec la bonne IP : le lien est déjà fait, on skip (c'est le cas de dc01) ;
          - nom connu avec une AUTRE IP : on prévient et on demande si on veut corriger.
            Sans un "oui" explicite, on ne touche à rien.

        On peut donc relancer le script sans créer de doublon.
        Tout passe par la CimSession ouverte en mission 1 : pas de nouvelle connexion.
        Avec -WhatIf, on affiche ce qui serait fait, sans rien créer ni poser de question.

        Pas besoin que les serveurs existent déjà : on prépare juste leurs noms.
    .PARAMETER CsvPath
        Chemin de serveurs.csv (config.json : CsvServeurs).
    .PARAMETER CimSession
        Session vers DC01 renvoyée par Connect-AgenceInfrastructure.
    .PARAMETER ZoneName
        Zone DNS où créer les enregistrements (config.json : DomainName).
    .EXAMPLE
        Add-AgenceDnsRecords -CsvPath $config.CsvServeurs -CimSession $cim -ZoneName $config.DomainName -WhatIf

        Simulation : montre les enregistrements qui seraient créés ou corrigés.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [CimSession]$CimSession,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ZoneName
    )

    # 1. Lire le CSV et vérifier les colonnes
    $serveurs = @(Import-AgenceCsv -Path $CsvPath -Colonnes 'Nom', 'IP')

    # Paramètres communs à toutes les commandes DNS
    $dns = @{ ZoneName = $ZoneName; CimSession = $CimSession; ErrorAction = 'Stop' }

    # 2. La zone existe ?
    try {
        Get-DnsServerZone -Name $ZoneName -CimSession $CimSession -ErrorAction Stop | Out-Null
    }
    catch {
        # Cas d'erreur : DomainName faux dans config.json, ou rôle DNS absent / arrêté sur DC01
        throw "Zone DNS '$ZoneName' inaccessible : $($_.Exception.Message)"
    }

    # 3. Un serveur après l'autre
    foreach ($serveur in $serveurs) {
        $nom = ([string]$serveur.Nom).Trim()
        $ip  = ([string]$serveur.IP).Trim()

        # Cas d'erreur : nom vide ou avec des caractères interdits (ex : "srv agence app" avec des espaces)
        if ($nom -notmatch '^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$') {
            Write-AgenceLog "Nom de serveur invalide dans le CSV : '$nom', ligne ignorée." -Level AVERTISSEMENT
            [pscustomobject]@{ Nom = $nom; IP = $ip; Statut = 'Ligne ignorée' }
            continue
        }
        # Cas d'erreur : IP vide ou mal tapée (ex : "192.168.100" ou "192.168.100.300")
        if (-not (Test-AgenceIPv4 -Adresse $ip)) {
            Write-AgenceLog "IP invalide pour '$nom' dans le CSV : '$ip', ligne ignorée." -Level AVERTISSEMENT
            [pscustomobject]@{ Nom = $nom; IP = $ip; Statut = 'Ligne ignorée' }
            continue
        }

        try {
            # On lit les A de la zone puis on filtre : demander directement un nom absent ferait une erreur
            $existants = @(Get-DnsServerResourceRecord -RRType A @dns | Where-Object { $_.HostName -eq $nom })
            $anciennesIP = @($existants | ForEach-Object { $_.RecordData.IPv4Address.IPAddressToString })

            if ($anciennesIP -contains $ip) {
                # Le lien est déjà fait : on skip
                Write-AgenceLog "DNS '$nom' -> $ip déjà présent, on passe."
                $statut = 'Déjà présent'
            }
            elseif ($anciennesIP.Count -eq 0) {
                if ($PSCmdlet.ShouldProcess("$nom.$ZoneName -> $ip", "Créer l'enregistrement A")) {
                    Add-DnsServerResourceRecordA -Name $nom -IPv4Address $ip @dns
                    Write-AgenceLog "DNS '$nom' -> $ip créé." -Level OK
                    $statut = 'Créé'
                }
                else {
                    $statut = 'Simulé'
                }
            }
            else {
                # Cas d'erreur : le nom existe avec une autre IP (serveur déplacé, ou faute dans le CSV)
                $ancien = $anciennesIP -join ', '
                Write-AgenceLog "DNS '$nom' pointe vers $ancien, mais le CSV dit $ip." -Level AVERTISSEMENT

                if (-not $PSCmdlet.ShouldProcess("$nom.$ZoneName : $ancien -> $ip", "Corriger l'enregistrement A")) {
                    $statut = 'Simulé'
                }
                elseif ((Read-Host "Corriger '$nom' : remplacer $ancien par $ip ? (O/N)") -match '^(o|oui)$') {
                    # On ajoute la bonne IP avant d'enlever l'ancienne : le nom répond toujours entre les deux
                    Add-DnsServerResourceRecordA -Name $nom -IPv4Address $ip @dns
                    foreach ($ancienneIP in $anciennesIP) {
                        Remove-DnsServerResourceRecord -Name $nom -RRType A -RecordData $ancienneIP -Force @dns
                    }
                    Write-AgenceLog "DNS '$nom' corrigé : $ancien -> $ip." -Level OK
                    $statut = 'Corrigé'
                }
                else {
                    Write-AgenceLog "DNS '$nom' laissé sur $ancien." -Level AVERTISSEMENT
                    $statut = 'IP différente'
                }
            }
        }
        catch {
            # Cas d'erreur : CimSession coupée, ou compte sans droit d'écrire dans la zone
            Write-AgenceLog "DNS '$nom' : $($_.Exception.Message)" -Level ERREUR
            $statut = 'Erreur'
        }

        [pscustomobject]@{
            Nom    = $nom
            IP     = $ip
            Statut = $statut
        }
    }
}

#endregion

#region Mission 3 - Supervision et audit

function Get-AgenceSystemInfo {
    <#
    .SYNOPSIS
        Récupère à distance l'espace libre de C: et l'état des services DNS et NTDS.
    .DESCRIPTION
        Ouvre une CimSession (WinRM) vers le serveur, pose les questions, puis referme
        toujours la session dans le Finally, même si une question échoue.
        Un service absent n'est pas une erreur : seul un contrôleur de domaine a NTDS.
    .PARAMETER ComputerName
        Adresse IP du serveur à interroger.
    .PARAMETER Credential
        Identifiants admin renvoyés par Get-AgenceCredential.
    .EXAMPLE
        Get-AgenceSystemInfo -ComputerName '192.168.100.10' -Credential $cred
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerName,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential
    )

    $session = $null
    try {
        $session = New-CimSession -ComputerName $ComputerName -Credential $Credential -OperationTimeoutSec 30 -ErrorAction Stop

        $disque = Get-CimInstance -CimSession $session -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop
        if (-not $disque) {
            throw 'disque C: introuvable.'
        }

        # On note l'état de chaque service, "Absent" s'il n'est pas installé
        $etats = @{ DNS = 'Absent'; NTDS = 'Absent' }
        Get-CimInstance -CimSession $session -ClassName Win32_Service -Filter "Name='DNS' OR Name='NTDS'" -ErrorAction Stop |
            ForEach-Object { $etats[$_.Name] = if ($_.State -eq 'Running') { 'Démarré' } else { 'Arrêté' } }

        return [pscustomobject]@{
            EspaceLibreGo = [Math]::Round($disque.FreeSpace / 1GB, 2)
            ServiceDNS    = $etats['DNS']
            ServiceNTDS   = $etats['NTDS']
        }
    }
    catch {
        # Cas d'erreur : IP absente des TrustedHosts du poste, identifiants refusés, ou WinRM qui coupe
        throw "Audit système impossible : $($_.Exception.Message)"
    }
    finally {
        if ($session) { Remove-CimSession -CimSession $session }
    }
}

function Export-AgenceReport {
    <#
    .SYNOPSIS
        Écrit le rapport d'audit dans un CSV horodaté.
    .DESCRIPTION
        Crée Audit_Agence_AAAAMMJJ_HHmm.csv : une ligne par serveur, une colonne par test.
        Séparateur ";" : Excel en français ouvre alors le fichier directement en colonnes.
        Reports\ est ignoré par Git : c'est généré, pas du code.
    .PARAMETER Resultats
        Les lignes du rapport.
    .PARAMETER ReportDirectory
        Dossier des rapports (config.json : ReportDirectory).
    .EXAMPLE
        Export-AgenceReport -Resultats $resultats -ReportDirectory $config.ReportDirectory
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [pscustomobject[]]$Resultats,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Container })]
        [string]$ReportDirectory
    )

    $nomFichier = 'Audit_Agence_{0}.csv' -f (Get-Date -Format 'yyyyMMdd_HHmm')
    $chemin     = Join-Path -Path $ReportDirectory -ChildPath $nomFichier
    try {
        $Resultats | Export-Csv -Path $chemin -Delimiter ';' -Encoding UTF8 -NoTypeInformation -ErrorAction Stop
    }
    catch {
        # Cas d'erreur : rapport de la même minute encore ouvert dans Excel, ou pas le droit d'écrire
        throw "Impossible d'écrire le rapport '$chemin' : $($_.Exception.Message)"
    }
    return $chemin
}

function Invoke-AgenceAudit {
    <#
    .SYNOPSIS
        Vérifie l'état de chaque serveur de l'agence et écrit un rapport CSV.
    .DESCRIPTION
        Pour chaque ligne de serveurs.csv :
          1. Réseau : le nom est-il connu de DC01 (DNS) ? Répond-il au ping ?
             Les ports 5985 (WinRM) et 3389 (RDP) sont-ils ouverts ?
          2. Système, seulement si WinRM est ouvert : espace libre sur C: et services DNS et NTDS.

        Si un serveur ne répond pas, on prévient et on avance : il est noté INJOIGNABLE dans
        le rapport et l'audit continue. C'est normal pour srv-agence-app et srv-agence-data
        tant que les machines n'existent pas, seuls leurs noms DNS sont prêts.

        Colonne Statut :
          - OK          : rien à signaler ;
          - ALERTE      : il répond, mais il y a un souci (expliqué dans la colonne Detail) ;
          - INJOIGNABLE : ni ping, ni port ouvert.

        Un port RDP fermé est juste noté dans sa colonne, sans passer en ALERTE : Windows Server
        ne l'active pas par défaut.

        L'audit ne modifie rien sur les serveurs.
    .PARAMETER CsvPath
        Chemin de serveurs.csv (config.json : CsvServeurs).
    .PARAMETER Server
        Adresse IP de DC01, à qui on pose les questions DNS (config.json : DomainControllerIP).
    .PARAMETER DomainName
        Nom du domaine, pour former le nom complet (config.json : DomainName).
    .PARAMETER Credential
        Identifiants admin renvoyés par Get-AgenceCredential.
    .PARAMETER DiskWarningThresholdGB
        En dessous de ce nombre de Go libres sur C:, le disque passe en ALERTE (config.json).
    .PARAMETER ReportDirectory
        Dossier où écrire le rapport (config.json : ReportDirectory).
    .EXAMPLE
        Invoke-AgenceAudit -CsvPath $config.CsvServeurs -Server $config.DomainControllerIP -DomainName $config.DomainName `
                           -Credential $cred -DiskWarningThresholdGB $config.DiskWarningThresholdGB `
                           -ReportDirectory $config.ReportDirectory
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param (
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential,

        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 100000)]
        [int]$DiskWarningThresholdGB,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Container })]
        [string]$ReportDirectory
    )

    $serveurs  = @(Import-AgenceCsv -Path $CsvPath -Colonnes 'Nom', 'IP')
    $dateAudit = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'

    $resultats = foreach ($serveur in $serveurs) {
        $nom = ([string]$serveur.Nom).Trim()
        $ip  = ([string]$serveur.IP).Trim()

        # Cas d'erreur : nom vide ou IP mal tapée dans le CSV
        if (-not $nom -or -not (Test-AgenceIPv4 -Adresse $ip)) {
            Write-AgenceLog "Ligne invalide dans le CSV ('$nom', '$ip'), ignorée." -Level AVERTISSEMENT
            continue
        }

        Write-AgenceLog "Audit de '$nom' ($ip), ça peut prendre une minute s'il ne répond pas..."
        $problemes = @()

        # 1. DNS : on interroge DC01 directement, pas le DNS de la box
        try {
            $reponse = Resolve-DnsName -Name "$nom.$DomainName" -Type A -Server $Server -DnsOnly -ErrorAction Stop
            $ipDns   = @($reponse | Where-Object { $_.Type -eq 'A' } | ForEach-Object { $_.IPAddress })
            if ($ipDns -contains $ip) {
                $dns = 'OK'
            }
            else {
                # Cas d'erreur : le DNS et le CSV ne donnent pas la même IP
                $dns = 'IP différente'
                $problemes += "le DNS répond $($ipDns -join ', ')"
            }
        }
        catch {
            # Cas d'erreur : nom inconnu (mission 2 pas encore lancée) ou service DNS arrêté
            $dns = 'Échec'
            $problemes += "DNS : $($_.Exception.Message)"
        }

        # 2. Ping et ports : on teste l'IP, le poste hors domaine ne sait pas résoudre les noms du lab
        $ping  = Test-Connection -ComputerName $ip -Count 2 -Quiet
        $winrm = Test-NetConnection -ComputerName $ip -Port 5985 -InformationLevel Quiet -WarningAction SilentlyContinue
        $rdp   = Test-NetConnection -ComputerName $ip -Port 3389 -InformationLevel Quiet -WarningAction SilentlyContinue
        $joignable = $ping -or $winrm -or $rdp

        # 3. Système, seulement si WinRM est ouvert
        $systeme      = $null
        $statutDisque = 'Non testé'
        if ($winrm) {
            try {
                $systeme = Get-AgenceSystemInfo -ComputerName $ip -Credential $Credential
                if ($systeme.EspaceLibreGo -lt $DiskWarningThresholdGB) {
                    $statutDisque = 'ALERTE'
                    # -f garde la virgule française (45,23), comme dans la colonne EspaceLibreGo
                    $problemes += "C: n'a plus que {0} Go libres (seuil : {1} Go)" -f $systeme.EspaceLibreGo, $DiskWarningThresholdGB
                }
                else {
                    $statutDisque = 'OK'
                }
                if ($systeme.ServiceDNS -eq 'Arrêté')  { $problemes += 'service DNS arrêté' }
                if ($systeme.ServiceNTDS -eq 'Arrêté') { $problemes += 'service NTDS arrêté' }
            }
            catch {
                $problemes += $_.Exception.Message
            }
        }
        elseif ($joignable) {
            $problemes += 'WinRM fermé, audit système impossible'
        }

        # 4. Bilan du serveur : on prévient, et on avance
        if (-not $joignable) {
            $statut = 'INJOIGNABLE'
            $problemes += 'ne répond ni au ping ni sur les ports 5985 et 3389'
            Write-AgenceLog "'$nom' ne répond pas, on continue." -Level AVERTISSEMENT
        }
        elseif ($problemes.Count -gt 0) {
            $statut = 'ALERTE'
            Write-AgenceLog "'$nom' : $($problemes -join ' ; ')" -Level AVERTISSEMENT
        }
        else {
            $statut = 'OK'
            Write-AgenceLog "'$nom' : tout est bon." -Level OK
        }

        [pscustomobject]@{
            Date          = $dateAudit
            Serveur       = $nom
            IP            = $ip
            Statut        = $statut
            DNS           = $dns
            Ping          = if ($ping)  { 'OK' } else { 'Échec' }
            WinRM_5985    = if ($winrm) { 'Ouvert' } else { 'Fermé' }
            RDP_3389      = if ($rdp)   { 'Ouvert' } else { 'Fermé' }
            EspaceLibreGo = if ($systeme) { $systeme.EspaceLibreGo } else { '' }
            StatutDisque  = $statutDisque
            ServiceDNS    = if ($systeme) { $systeme.ServiceDNS }  else { 'Non testé' }
            ServiceNTDS   = if ($systeme) { $systeme.ServiceNTDS } else { 'Non testé' }
            Detail        = $problemes -join ' ; '
        }
    }

    # Cas d'erreur : toutes les lignes du CSV étaient invalides, donc rien à mettre dans le rapport
    if (-not $resultats) {
        throw "Aucun serveur valide dans '$CsvPath' : pas de rapport."
    }

    $rapport = Export-AgenceReport -Resultats $resultats -ReportDirectory $ReportDirectory
    Write-AgenceLog "Rapport d'audit écrit : $rapport" -Level OK

    return $resultats
}

#endregion

# Fonctions visibles depuis Main.ps1 (liste complétée au fur et à mesure)
Export-ModuleMember -Function Initialize-AgenceLog, Write-AgenceLog, Import-AgenceConfig, Get-AgenceCredential,
                              Connect-AgenceInfrastructure, New-AgenceUsers, Add-AgenceDnsRecords,
                              Invoke-AgenceAudit
