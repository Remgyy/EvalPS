# EvalPS : outil d'automatisation PowerShell de l'agence

Outil PowerShell exécuté depuis un poste d'administration Windows 11 (hors domaine)
pour préparer la nouvelle agence régionale sur le domaine `lab.local` (DC01).

> Documentation en cours de rédaction : elle sera complétée à chaque mission.

## Arborescence

```
EvalPS/
├── Main.ps1                  # Orchestrateur : appelle les fonctions dans l'ordre, aucun traitement métier
├── Modules/
│   └── AgenceTools.psm1      # Toutes les fonctions métier (missions 1, 2 et 3)
├── config.json               # Configuration externe (IP du DC, domaine, chemins, seuil disque)
├── Data/
│   ├── employes.csv          # Entrée mission 2 : comptes AD à créer
│   └── serveurs.csv          # Entrée missions 2 et 3 : enregistrements DNS + serveurs à auditer
├── README.md                 # Ce fichier
└── .gitignore                # Exclut credentials XML, Logs/, Reports/, CSV de sortie, HTML
```

Dossiers générés à l'exécution (jamais versionnés) : `Logs/`, `Reports/`.

## Prérequis

_À compléter : RSAT AD + DNS, WinRM / TrustedHosts, environnement du lab._

## Configuration

_À compléter : description des clés de `config.json`._

## Utilisation

_À compléter : lancement de `Main.ps1`, option `-WhatIf`, rapports produits._
