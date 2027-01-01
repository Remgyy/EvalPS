# EvalPS : préparer une nouvelle agence en PowerShell

Cet outil prépare la nouvelle agence sur le domaine `lab.local`, depuis un poste Windows 11 **hors domaine**. Une seule commande fait tout, dans cet ordre :

1. **Vérifier** : la configuration, les identifiants et la connexion au contrôleur de domaine DC01.
2. **Créer** : les OU, les comptes Active Directory et les enregistrements DNS.
3. **Auditer** : l'état du réseau et des serveurs, avec un rapport CSV.

On peut le relancer autant de fois qu'on veut : ce qui existe déjà est noté, puis ignoré.

## Démarrage rapide

Une fois les [prérequis](#prérequis) en place, dans **Windows PowerShell 5.1** :

```powershell
git clone https://github.com/Remgyy/EvalPS.git
cd EvalPS

# Autorise les scripts dans cette fenêtre seulement
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned -Force

.\Main.ps1 -WhatIf   # simulation : montre ce qui serait créé, sans rien créer
.\Main.ps1           # exécution complète
```

Au premier lancement, le script demande le compte administrateur du domaine et propose de le sauvegarder (chiffré) pour la fois suivante.

## Prérequis

### Sur le poste Windows 11

Les commandes suivantes se lancent **une seule fois**, dans un PowerShell ouvert **en administrateur**.

**1. Les outils RSAT** (modules `ActiveDirectory` et `DnsServer`) :

```powershell
Add-WindowsCapability -Online -Name Rsat.ActiveDirectory.DS-LDS.Tools~~~~0.0.1.0
Add-WindowsCapability -Online -Name Rsat.Dns.Tools~~~~0.0.1.0
```

**2. WinRM et TrustedHosts.** Le poste n'est pas dans le domaine : il faut lui dire à quelles machines il a le droit d'envoyer des identifiants.

```powershell
Start-Service WinRM
Set-Item WSMan:\localhost\Client\TrustedHosts -Value '192.168.100.10' -Concatenate -Force
Get-Item WSMan:\localhost\Client\TrustedHosts   # pour vérifier
```

Pour auditer un autre serveur à distance, son IP doit aussi être dans cette liste.

### Sur DC01

- Windows Server 2022, contrôleur du domaine `lab.local`, avec le rôle DNS.
- Ports ouverts depuis le poste : 5985 (WinRM), 9389 (services web Active Directory) et 53 (DNS).
- Un compte administrateur du domaine.

## Configuration

Tout se règle dans `config.json`, rien n'est écrit en dur dans le code. Les chemins relatifs partent du dossier de `config.json`.

| Clé | Valeur actuelle | Rôle |
| --- | --- | --- |
| `DomainControllerIP` | `192.168.100.10` | Adresse de DC01 |
| `DomainName` | `lab.local` | Nom du domaine et de la zone DNS |
| `DomainDN` | `DC=lab,DC=local` | Racine de l'annuaire, où sont créées les OU |
| `CredentialFile` | `C:\\Temp\\AdminCreds.xml` | Identifiants chiffrés, hors du dépôt |
| `CsvEmployes` | `.\\Data\\employes.csv` | Comptes à créer |
| `CsvServeurs` | `.\\Data\\serveurs.csv` | Serveurs à déclarer dans le DNS et à auditer |
| `ReportDirectory` | `.\\Reports` | Dossier des rapports, créé si besoin |
| `DiskWarningThresholdGB` | `15` | Espace libre minimum sur C:, en Go |

Les adresses IP du sujet (`172.18.96.x`) ont été adaptées au réseau du lab (`192.168.100.x`).

**Format des CSV**, séparés par des virgules :

- `employes.csv` : `Prenom,Nom,Departement,Titre`
- `serveurs.csv` : `Nom,IP`

## Ce que fait chaque étape

### 1. Prérequis

Si quelque chose manque, le script affiche une erreur claire et s'arrête **avant d'avoir modifié quoi que ce soit**. Si DC01 ne répond pas, il demande s'il est allumé. Ce message met environ 50 secondes à arriver : le script attend la réponse du serveur, il n'est pas bloqué.

### 2. Comptes et DNS

- **OU** : une par département (`IT`, `Finance`, `RH`).
- **Comptes** : login au format `pnom` (Camille Laurent devient `claurent`), avec un mot de passe temporaire à changer à la première connexion.
- **DNS** : un enregistrement A par serveur. Si un nom existe déjà avec une autre IP, le script prévient et demande avant de corriger.

> **Mots de passe temporaires :** ils sont tirés au hasard et s'affichent **une seule fois**, à la création. Ils ne sont écrits ni dans le log, ni dans un fichier.

Si une partie échoue, le script continue jusqu'à l'audit, puis liste ce qui a raté.

### 3. Audit

Pour chaque serveur : résolution DNS par DC01, ping, ports 5985 (WinRM) et 3389 (RDP). Si WinRM est ouvert, il relève aussi l'espace libre sur C: et l'état des services DNS et NTDS.

| Statut | Signification |
| --- | --- |
| `OK` | Rien à signaler |
| `ALERTE` | Le serveur répond, mais il y a un souci, expliqué dans la colonne `Detail` |
| `INJOIGNABLE` | Ni ping, ni port ouvert |

Dans le lab, `srv-agence-app` et `srv-agence-data` sortent en `INJOIGNABLE`. C'est normal : leurs noms DNS sont prêts, mais ces machines n'existent pas encore. Attendre leur réponse prend environ 2 minutes.

Le rapport est écrit dans `Reports\Audit_Agence_AAAAMMJJ_HHmm.csv`, avec des `;` pour s'ouvrir directement dans Excel en français.

## Codes de sortie

| Code | Signification |
| --- | --- |
| `0` | Tout est passé |
| `1` | Prérequis manquant, rien n'a été modifié |
| `2` | Partiellement échoué, voir le bilan affiché à la fin |

Le code s'affiche avec `$LASTEXITCODE`.

## Sécurité

- **Identifiants administrateur :** sauvegardés avec `Export-Clixml`, donc chiffrés par Windows. Seul le même utilisateur, sur le même poste, peut les relire.
- **Git :** `.gitignore` exclut les `*.xml`, `Logs/`, `Reports/`, `*.html` et tous les CSV, sauf les deux de `Data/`.

## Arborescence

```
EvalPS/
├── Main.ps1                  # Appelle les fonctions dans l'ordre, sans traitement métier
├── Modules/
│   └── AgenceTools.psm1      # Toutes les fonctions, rangées par mission
├── config.json               # Configuration
├── Data/
│   ├── employes.csv          # Comptes à créer
│   └── serveurs.csv          # Serveurs à déclarer et à auditer
├── README.md
└── .gitignore
```

`Logs/` et `Reports/` sont créés à l'exécution et ne sont jamais versionnés.

## Utiliser une fonction toute seule

Chaque fonction a son aide intégrée :

```powershell
Import-Module .\Modules\AgenceTools.psm1 -Force
Get-Command -Module AgenceTools
Get-Help New-AgenceUsers -Full
```

## En cas de problème

| Message | Cause probable | Solution |
| --- | --- | --- |
| `l'exécution de scripts est désactivée sur ce système` | Windows bloque les scripts par défaut | Lancer la commande `Set-ExecutionPolicy` du démarrage rapide |
| `le serveur est-il allumé ?` | DC01 est éteint, ou l'IP de `config.json` est fausse | Démarrer la VM, vérifier `DomainControllerIP` |
| `Le serveur a rejeté les informations d'identification du client` | Mauvais compte ou mot de passe | Supprimer le fichier `CredentialFile` et relancer. Le compte s'appelle `Administrator` sur un Windows Server en anglais, `Administrateur` en français |
| `Module 'ActiveDirectory' introuvable` | RSAT n'est pas installé | Voir [Prérequis](#prérequis) |
| `Ouverture de la CimSession … impossible` | L'IP n'est pas dans TrustedHosts, ou WinRM est fermé | Voir [Prérequis](#prérequis) |
