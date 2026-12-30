# Phase 3 — Active Directory, GPO et Windows LAPS

> **Règle de publication :** ce dépôt ne contient **aucun mot de passe**, **aucun fichier de configuration XML** (OPNsense ou autre) et **aucune capture non floutée**. Les mots de passe sont saisis à l'exécution (`Read-Host -AsSecureString`) et conservés dans un coffre KeePass hors dépôt.

## Objectif

Mettre en place le socle d'une petite entreprise fictive, **CEDRICLAB**, comme on le trouve dans une PME :

- un domaine Active Directory avec trois services (Compta, RH, IT) ;
- des stratégies de groupe (GPO) qui durcissent les postes et automatisent l'environnement des utilisateurs ;
- des partages de fichiers cloisonnés par service ;
- une gestion sécurisée des comptes administrateurs locaux avec **Windows LAPS** ;
- un poste client qui rejoint le domaine **à travers le pare-feu OPNsense**, avec uniquement les flux AD autorisés.

## Architecture

| Élément | Réseau | Adresse | Rôle |
| --- | --- | --- | --- |
| FW-01 (OPNsense) | toutes les interfaces | passerelle `.1` de chaque réseau | Pare-feu, routage, DHCP (Dnsmasq) |
| DC-01 (Windows Server 2025) | SERVEURS `10.10.20.0/24` | `10.10.20.10` (fixe) | Contrôleur de domaine, DNS, partages |
| PC-01 (Windows 11 Entreprise) | USERS `10.10.30.0/24` | DHCP `.100` à `.200` | Poste utilisateur membre du domaine |

**Flux autorisés de USERS vers SERVEURS** (règles OPNsense, première correspondance) :

| Ordre | Action | Destination | Ports |
| --- | --- | --- | --- |
| 1 | Autoriser | Pare-feu | DNS |
| 2 | Autoriser | `DC01` (10.10.20.10) | Alias `PORTS_AD` : 53, 88, 123, 135, 389, 445, 464, 636, 3268-3269, 49152-65535 |
| 3 | Autoriser | `SRV_WEB` | 80, 443 |
| 4 | **Bloquer + journaliser** | Réseaux privés (RFC 1918) | tous |
| 5 | Autoriser | Internet | tous |

Le DHCP d'OPNsense distribue sur USERS l'option **DNS = 10.10.20.10** et le suffixe **cedriclab.local**, ce qui permet au poste de trouver le domaine.

## Étapes

1. Installer Windows Server 2025 (expérience utilisateur), IP fixe `10.10.20.10`, passerelle `10.10.20.1`.
2. Installer le rôle **Services de domaine Active Directory**, promouvoir en contrôleur d'une nouvelle forêt `cedriclab.local` (NetBIOS `CEDRICLAB`).
3. Configurer le DNS : client sur `127.0.0.1`, redirecteur vers le pare-feu, puis contrôle par `dcdiag /test:dns`.
4. Créer la structure AD par script (OU, groupes, utilisateurs, compte d'administration).
5. Rediriger les nouveaux ordinateurs vers l'OU `Ordinateurs` et durcir la politique de mots de passe.
6. Créer les GPO, les partages et LAPS.
7. Installer PC-01, vérifier DHCP et DNS, puis le joindre au domaine.
8. Tester et prouver chaque règle.

```powershell
# Étape 3 : DNS du contrôleur de domaine
Set-DnsServerForwarder -IPAddress 10.10.20.1
Resolve-DnsName cedriclab.local
dcdiag /test:dns /q
```

## Scripts

### creation-ad.ps1 — OU, groupes, utilisateurs

```powershell
# Creation de la structure Active Directory - cedriclab.local
$domaine = "DC=cedriclab,DC=local"
$racine  = "OU=CEDRICLAB,$domaine"

# 1. Unites d'organisation
New-ADOrganizationalUnit -Name "CEDRICLAB" -Path $domaine
"Utilisateurs","Ordinateurs","Groupes","Serveurs","Admins" |
    ForEach-Object { New-ADOrganizationalUnit -Name $_ -Path $racine }
"Compta","RH","IT" |
    ForEach-Object { New-ADOrganizationalUnit -Name $_ -Path "OU=Utilisateurs,$racine" }

# 2. Groupes de securite (un par service)
"Compta","RH","IT" | ForEach-Object {
    New-ADGroup -Name "GRP_$_" -GroupScope Global -GroupCategory Security -Path "OU=Groupes,$racine"
}

# 3. Utilisateurs
$mdp = Read-Host "Mot de passe initial des utilisateurs" -AsSecureString
$employes = @(
    @{Prenom="Alice"; Nom="Martin";  Service="Compta"},
    @{Prenom="Bruno"; Nom="Petit";   Service="Compta"},
    @{Prenom="Chloe"; Nom="Bernard"; Service="RH"},
    @{Prenom="David"; Nom="Robert";  Service="RH"},
    @{Prenom="Emma";  Nom="Durand";  Service="IT"},
    @{Prenom="Farid"; Nom="Moreau";  Service="IT"}
)
foreach ($e in $employes) {
    $login = ($e.Prenom.Substring(0,1) + $e.Nom).ToLower()
    New-ADUser -Name "$($e.Prenom) $($e.Nom)" -GivenName $e.Prenom -Surname $e.Nom `
        -SamAccountName $login -UserPrincipalName "$login@cedriclab.local" `
        -Department $e.Service -Path "OU=$($e.Service),OU=Utilisateurs,$racine" `
        -AccountPassword $mdp -Enabled $true -ChangePasswordAtLogon $true
    Add-ADGroupMember -Identity "GRP_$($e.Service)" -Members $login
    Write-Host "Cree : $login ($($e.Service))"
}

# 4. Compte d'administration personnel (on n'utilise pas "Administrateur" au quotidien)
$mdpAdmin = Read-Host "Mot de passe du compte adm-cedric" -AsSecureString
New-ADUser -Name "adm-cedric" -SamAccountName "adm-cedric" `
    -UserPrincipalName "adm-cedric@cedriclab.local" -Path "OU=Admins,$racine" `
    -AccountPassword $mdpAdmin -Enabled $true
Add-ADGroupMember -Identity "Admins du domaine" -Members "adm-cedric"
Write-Host "Structure AD creee avec succes."
```

### Redirection des ordinateurs et politique de mots de passe

```powershell
# Les PC qui rejoignent le domaine arrivent dans une OU (et non le conteneur Computers),
# ce qui permet de leur appliquer des GPO.
redircmp "OU=Ordinateurs,OU=CEDRICLAB,DC=cedriclab,DC=local"

# Politique de mots de passe du domaine (inspirée des recommandations CNIL / ANSSI)
Set-ADDefaultDomainPasswordPolicy -Identity cedriclab.local `
    -MinPasswordLength 12 -ComplexityEnabled $true -PasswordHistoryCount 24 `
    -MinPasswordAge 1.00:00:00 -MaxPasswordAge 365.00:00:00 `
    -LockoutThreshold 5 -LockoutDuration 00:15:00 -LockoutObservationWindow 00:15:00

Get-ADDefaultDomainPasswordPolicy
```

### partages.ps1 — dossiers partagés par service

Principe : **partage ouvert, sécurité portée par NTFS**. Les partages de service se terminent par `$` (partages cachés), car l'énumération basée sur l'accès (ABE) masque le contenu d'un partage, pas la liste des partages du serveur. Le script utilise des SID pour fonctionner quelle que soit la langue de Windows.

```powershell
# Creation des dossiers partages - cedriclab.local
$base      = "C:\Partages"
$sidDom    = (Get-ADDomain).DomainSID.Value
$admins    = ([Security.Principal.SecurityIdentifier]"S-1-5-32-544").Translate([Security.Principal.NTAccount]).Value
$authUsers = ([Security.Principal.SecurityIdentifier]"S-1-5-11").Translate([Security.Principal.NTAccount]).Value

# Dossier -> nom du partage + groupe qui a le droit "Modification"
$dossiers = [ordered]@{
    "Compta" = @{ Partage = 'Compta$'; Groupe = "CEDRICLAB\GRP_Compta" }
    "RH"     = @{ Partage = 'RH$';     Groupe = "CEDRICLAB\GRP_RH" }
    "IT"     = @{ Partage = 'IT$';     Groupe = "CEDRICLAB\GRP_IT" }
    "Commun" = @{ Partage = 'Commun';  Groupe = "*$sidDom-513" }   # Utilisateurs du domaine
}

New-Item -Path $base -ItemType Directory -Force | Out-Null

foreach ($nom in $dossiers.Keys) {
    $chemin = "$base\$nom"
    $d      = $dossiers[$nom]
    New-Item -Path $chemin -ItemType Directory -Force | Out-Null

    # NTFS : heritage coupe, Admins + SYSTEM = Controle total, groupe du service = Modification
    icacls $chemin /inheritance:r /grant "*S-1-5-32-544:(OI)(CI)F" "*S-1-5-18:(OI)(CI)F" "$($d.Groupe):(OI)(CI)M" | Out-Null

    # Partage ouvert aux utilisateurs authentifies, ABE active
    New-SmbShare -Name $d.Partage -Path $chemin -FullAccess $admins -ChangeAccess $authUsers `
        -FolderEnumerationMode AccessBased | Out-Null

    Write-Host "Partage cree : \\DC-01\$($d.Partage) -> $($d.Groupe)"
}
```

### Windows LAPS

```powershell
# Sur DC-01 : extension du schema (irreversible, snapshot avant) et droits d'ecriture des PC
Update-LapsADSchema
Set-LapsADComputerSelfPermission -Identity "OU=Ordinateurs,OU=CEDRICLAB,DC=cedriclab,DC=local"

# Sur PC-01 (administrateur) : appliquer la strategie immediatement
gpupdate /force
Invoke-LapsPolicyProcessing
Reset-LapsPassword            # force une rotation (preuve)

# Sur DC-01 : lire le mot de passe (reserve aux Admins du domaine) -- a flouter sur toute capture
Get-LapsADPassword -Identity PC-01 -AsPlainText
```

### Jonction de PC-01 au domaine

```powershell
ipconfig /all                                  # DNS attendu : 10.10.20.10, suffixe cedriclab.local
Resolve-DnsName cedriclab.local
Test-NetConnection 10.10.20.10 -Port 389
Add-Computer -DomainName cedriclab.local -NewName PC-01 -Credential CEDRICLAB\adm-cedric -Restart
```

## Stratégies de groupe

| GPO | Liée à | Rôle |
| --- | --- | --- |
| Default Domain Policy | Domaine | Politique de mots de passe et de verrouillage |
| GPO_Securite_Postes | OU Ordinateurs | Durcissement des postes |
| GPO_LAPS | OU Ordinateurs | Mots de passe admin locaux uniques |
| GPO_Lecteurs_Reseau | OU Utilisateurs | Lecteurs réseau automatiques |

### GPO_Securite_Postes (Configuration ordinateur)

| Paramètre | Valeur |
| --- | --- |
| Ouverture de session interactive : limite d'inactivité de l'ordinateur | 600 secondes |
| Ouverture de session interactive : titre du message | Avertissement - CEDRICLAB |
| Ouverture de session interactive : texte du message | Ce système est réservé aux utilisateurs autorisés. Toute activité est journalisée. |
| Système > Accès au stockage amovible : toutes les classes, refuser tout accès | Activé |

### GPO_LAPS (Configuration ordinateur > Modèles d'administration > Système > LAPS)

| Paramètre | Valeur |
| --- | --- |
| Configurer le répertoire de sauvegarde du mot de passe | Active Directory |
| Paramètres du mot de passe | Majuscules, minuscules, chiffres et caractères spéciaux ; 20 caractères ; 30 jours |
| Configurer la gestion automatique des comptes | Compte personnalisé `lapsadmin`, activé |

Après déploiement, l'ancien compte local de secours est désactivé (`Disable-LocalUser -Name pc01-admin`) : `lapsadmin` est le seul compte administrateur local actif.

### GPO_Lecteurs_Reseau (Configuration utilisateur > Préférences > Mappages de lecteurs)

| Lettre | Chemin | Action | Ciblage |
| --- | --- | --- | --- |
| P: | `\\DC-01\Commun` | Mettre à jour | Aucun (tout le monde) |
| S: | `\\DC-01\Compta$` | Remplacer | Membre de GRP_Compta |
| S: | `\\DC-01\RH$` | Remplacer | Membre de GRP_RH |
| S: | `\\DC-01\IT$` | Remplacer | Membre de GRP_IT |

## Tests et preuves

| Test | Commande ou action | Résultat attendu | Obtenu |
| --- | --- | --- | --- |
| Comptes créés | `Get-ADUser -Filter * -SearchBase "OU=CEDRICLAB,..."` | 7 comptes | ✅ |
| PC dans la bonne OU | `Get-ADComputer PC-01` | `OU=Ordinateurs,OU=CEDRICLAB` | ✅ |
| DNS par DHCP | `ipconfig /all` sur PC-01 | DNS 10.10.20.10, suffixe cedriclab.local | ✅ |
| LDAP vers DC-01 | `Test-NetConnection 10.10.20.10 -Port 389` | `True` | ✅ |
| Lecteurs automatiques | `net use` en amartin | P: Commun, S: `Compta$` | ✅ |
| Cloisonnement | amartin ouvre `\\DC-01\RH$` | Accès refusé | ✅ |
| Partages masqués | amartin ouvre `\\DC-01` | Commun, netlogon, sysvol uniquement | ✅ |
| GPO appliquées | `gpresult /r /scope user` | GPO_Lecteurs_Reseau, groupe GRP_Compta | ✅ |
| Stockage amovible | ouverture du lecteur D: | Accès refusé | ✅ |
| Pare-feu | `Test-NetConnection 10.10.20.10 -Port 3389` | `False`, blocage visible dans Live View | ✅ |
| LAPS | `Get-LapsADPassword -Identity PC-01` | Compte lapsadmin, `EncryptedPassword`, expiration à 30 jours | ✅ |
| Rotation LAPS | `Reset-LapsPassword` puis relecture | Nouvelle date `PasswordUpdateTime` | ✅ |

### Captures à joindre (`captures/phase3/`)

1. `01-arborescence-ad.png` — Utilisateurs et ordinateurs Active Directory, OU CEDRICLAB dépliée
2. `02-politique-mdp.png` — sortie de `Get-ADDefaultDomainPasswordPolicy`
3. `03-gpo-securite-postes.png` — paramètres de la GPO (message légal, inactivité)
4. `04-mappages-lecteurs.png` — les 4 lecteurs de GPO_Lecteurs_Reseau
5. `05-explorateur-amartin.png` — P: et S: dans « Ce PC »
6. `06-acces-refuse-rh.png` — message « Vous n'avez pas l'autorisation d'accéder »
7. `07-partages-masques.png` — `\\DC-01` vu par amartin
8. `08-stockage-amovible-refuse.png` — lecteur D: inaccessible
9. `09-liveview-blocage-3389.png` — OPNsense Live View, lignes rouges USERS vers 10.10.20.10:3389
10. `10-laps.png` — `Get-LapsADPassword`, **mot de passe flouté**
11. Rapports HTML des GPO (`Get-GPOReport ... -ReportType Html`), relus avant publication

## Problèmes rencontrés et solutions

| Problème | Cause | Solution |
| --- | --- | --- |
| Les commandes PowerShell sortaient déformées (`Get)GPOReport`) | Clavier passé en QWERTY par Alt + Maj | Retour en FRA avec Windows + Espace |
| RH et IT restaient visibles dans `\\DC-01` | L'ABE masque le contenu d'un partage, pas la liste des partages | Partages renommés avec un `$` final |
| Le lecteur S: pointait encore vers l'ancien chemin | L'action « Mettre à jour » ne change pas le chemin d'une lettre déjà connectée | Action passée à « Remplacer » sur les lecteurs S: |
| Impossible de réparer VMware Tools sur PC-01 | La GPO « toutes les classes de stockage amovible » bloque aussi le lecteur DVD | Blocage limité aux disques amovibles le temps de la maintenance, puis retour au blocage total |
| Copier-coller indisponible de l'hôte vers PC-01 | Programme utilisateur de VMware Tools absent de la session | Relance de `vmtoolsd.exe -n vmusr`, puis réparation de VMware Tools |

## Compétences démontrées

- Déploiement et administration d'un domaine **Active Directory** (Windows Server 2025, DNS intégré)
- Automatisation de l'administration en **PowerShell** (module ActiveDirectory, SMB, LAPS)
- Conception et dépannage de **GPO** : sécurité des postes, préférences, ciblage au niveau de l'élément
- Gestion des droits **NTFS** et des partages selon le principe du moindre privilège
- Sécurisation des comptes privilégiés : compte admin dédié, **Windows LAPS** chiffré, désactivation des comptes locaux inutiles
- Intégration réseau : **DHCP / DNS** via OPNsense, filtrage des flux AD, preuve par la journalisation du pare-feu
- Démarche de **test et de preuve**, documentation des incidents et de leur résolution
