# Phase 7 — Attaque, détection et vulnérabilités

> Tous les tests ont été menés **uniquement sur mes propres machines**, dans un lab isolé.
> Les captures sont floutées et ne contiennent **aucun secret** (mots de passe, clés, jetons, IP publiques).

## Objectif

Jouer l'attaquant contre le lab construit aux phases 1 à 6, puis répondre à **la vraie question d'un SOC** : *mes défenses voient-elles l'attaque ?* Chaque test est confronté aux journaux du pare-feu, à Suricata et à Wazuh. Ce qui **n'est pas détecté** est documenté comme un angle mort, puis corrigé quand c'est possible.

Machine d'attaque : **KALI-01** (Kali 2026.3), 2 Go de RAM, segment `lab-attaque` (10.10.66.0/24).

## Prérequis de sécurité

- Mot de passe `root` d'OPNsense changé (il était resté au défaut depuis la phase 2).
- Création d'un **compte nominatif** `cedric.admin` (groupe `admins`), utilisé au quotidien ; `root` est conservé en compte de secours (« bris de glace »). Les journaux d'OPNsense tracent désormais **qui** fait quoi, au lieu d'un « root » anonyme.

## Mise en place de la machine d'attaque

- Image **VMware officielle** de Kali téléchargée, puis **empreinte SHA256 vérifiée** contre la valeur publiée sur `cdimage.kali.org`. Une machine d'attaque doit être saine.
- 2 Go de RAM, carte réseau sur le **segment `lab-attaque`** (jamais NAT ni Bridged).
- **Dossiers partagés VMware désactivés** : une machine d'attaque ne doit pas avoir d'accès direct aux fichiers de l'hôte.
- Mot de passe `kali` par défaut changé ; clavier passé en AZERTY (`localectl set-x11-keymap fr`) pour fiabiliser l'écran de connexion.
- IP obtenue en DHCP : `10.10.66.107`.

## Cloisonnement validé avant toute attaque

La règle OPNsense « EXERCICE vers SERVEURS » (conception de la phase 2) reste **désactivée par défaut**. On ne l'active, et on ne la journalise, que pendant la fenêtre de test — comme une autorisation temporaire en entreprise.

```bash
ping -c 2 10.10.20.20   # SRV-LINUX-01 (cible autorisée)  -> RÉPOND
ping -c 2 10.10.10.2    # réseau Admin (PC hôte)          -> BLOQUÉ
ping -c 2 10.10.30.1    # réseau USERS                    -> BLOQUÉ
curl -sk -m 5 https://10.10.66.1   # GUI du pare-feu      -> BLOQUÉ
ping -c 2 kali.org      # Internet (mises à jour)         -> RÉPOND
```

**Résultat :** Kali n'atteint que les cibles autorisées. Le réseau d'administration et le pare-feu lui-même sont injoignables, et chaque tentative bloquée est journalisée dans le Live View d'OPNsense.

## Méthodologie — chaîne d'attaque

1. Reconnaissance réseau (Nmap)
2. Scan de vulnérabilités (Nmap NSE + Wazuh Vulnerability Detection)
3. Énumération de l'annuaire sans compte (LDAP / SMB / RPC / Kerberos)
4. Pulvérisation de mots de passe (password spraying)
5. Boucle correctif : constat → correctif → nouveau test

## 1. Reconnaissance Nmap

```bash
sudo nmap -sn 10.10.20.0/24                                  # découverte d'hôtes
sudo nmap -sS -sV -T4 10.10.20.10 10.10.20.20 -oN scan-serveurs.txt
```

| Cible | Ports ouverts | Lecture |
| --- | --- | --- |
| DC-01 | 53, 88, 135, 139, 389, 445, 464, 593, 636, 3268, 3269, **5985** | services AD normaux ; 988 ports filtrés par le pare-feu Windows |
| SRV-LINUX-01 | **80, 443 seulement** | **SSH (22) invisible** depuis le réseau d'attaque = durcissement de la phase 4 prouvé |

**Point d'attention :** WinRM (5985) sur DC-01 est joignable depuis le réseau d'attaque → correctif à prévoir.

**Détection :**

| Défense | Résultat |
| --- | --- |
| Live View OPNsense | ✅ chaque connexion tracée (règle EXERCICE) |
| Suricata | ✅ alertes **ET SCAN Possible Nmap User-Agent** (SID 2024364) |
| Wazuh | ✅ corrélation **réseau** (Suricata, high) + **hôte** (logs Nginx « recon tools », medium) |
| Balayage de ports SYN | ❌ **non détecté** — seule la phase `-sV` l'est, via le user-agent HTTP |

> Angle mort : un attaquant qui omet `-sV` ou modifie son user-agent passe inaperçu au balayage de ports. Correctif : règle Suricata de seuil.

## 2. Scan de vulnérabilités (Nmap NSE)

```bash
sudo nmap -sV --script "vuln,smb2-security-mode,ldap-rootdse" \
  -p 80,443,445,389,5985 10.10.20.10 10.10.20.20 -oN scan-vulns.txt
```

| Constat | Cible | Verdict |
| --- | --- | --- |
| Signature SMB « enabled and required » | DC-01 | ✅ attaques par relais NTLM bloquées |
| Failles SMB anciennes « could not negotiate » | DC-01 | ✅ SMBv1 désactivé |
| RootDSE LDAP répond sans authentification | DC-01 | normal sur tout AD (nom de domaine, version) |
| CVE-2011-3192 « VULNERABLE » | SRV-LINUX-01 | ❌ **faux positif** : faille Apache, serveur sous Nginx |

> Le faux positif illustre une compétence clé : **un scanner ne remplace pas l'analyse**. La CVE vise Apache, le serveur tourne sous Nginx — donc non applicable.

## 3. Énumération de l'annuaire sans compte

```bash
ldapsearch -x -H ldap://10.10.20.10 -b "DC=cedriclab,DC=local" "(objectClass=user)"
smbclient -N -L //10.10.20.10
rpcclient -U "" -N 10.10.20.10 -c "enumdomusers"
enum4linux-ng -A 10.10.20.10
```

| Technique | Résultat |
| --- | --- |
| LDAP anonyme | `Operations error : a successful bind must be completed` |
| SMB / RPC (utilisateurs, groupes, partages, politique) | `STATUS_ACCESS_DENIED` |

**Aucun** utilisateur, groupe, partage ni politique de mots de passe n'est extractible sans compte.
Détection : `smbclient` laisse le nom de machine `kali` dans les journaux (Wazuh : « Logon failed - kali »), et `enum4linux-ng` teste un faux utilisateur aléatoire (détecté).

### Kerberos (port 88) — la porte qui doit rester ouverte

```bash
nmap -p 88 --script krb5-enum-users \
  --script-args krb5-enum-users.realm='cedriclab.local',userdb=users.txt 10.10.20.10
impacket-GetNPUsers cedriclab.local/ -usersfile users.txt -dc-ip 10.10.20.10 -no-pass
```

- `amartin` et `administrateur` confirmés valides : Kerberos répond différemment selon qu'un compte existe ou non ; ce comportement est **inévitable**.
- Aucun hash `$krb5asrep$` : **aucun compte vulnérable à l'AS-REP Roasting** (pré-authentification active partout).
- IOC : le script Nmap teste lui-même le nom `nmap`, qui trahit l'outil dans les journaux.

## 4. Boucle correctif n°1 — détecter l'énumération Kerberos

**Constat :** par défaut, le contrôleur n'audite que les **succès** Kerberos. Les tentatives sur des comptes **inexistants** ne laissaient aucune trace dans Wazuh.

**Correctif (GPO Default Domain Controllers) :**

```
Configuration ordinateur > Stratégies > Paramètres Windows > Paramètres de sécurité
 > Configuration avancée de la stratégie d'audit > Connexion de compte
 > Auditer le service d'authentification Kerberos : Succès ET Échec
```

```powershell
gpupdate /force
auditpol /get /subcategory:"{0CCE9242-69AE-11D9-BED3-505054503030}"
# -> "Succès et échec"
```

**Nouveau test :** le même scan Kerberos remonte désormais dans Wazuh **les 8 noms testés**, y compris les inexistants (`jdupont`, `svc_sql`…), via l'événement **4768 code 0x6**. Boucle **constat → correctif → nouveau test** réussie.

## 5. Pulvérisation de mots de passe

Politique de verrouillage AD : seuil **5**, fenêtre 15 min ; mots de passe **12 caractères**, complexité activée.

```bash
nxc ldap 10.10.20.10 -u amartin -p 'Hiver2026!'
nxc ldap 10.10.20.10 -u administrateur -p 'Hiver2026!'
```

**Un seul essai par compte** (aucun risque de verrouillage). Résultat : `STATUS_LOGON_FAILURE` sur les deux. La politique résiste. LDAP confirme `signing:Enforced`.

## Vue d'ensemble — Wazuh Vulnerability Detection

| Gravité | Parc | DC-01 | SRV-LINUX-01 |
| --- | --- | --- | --- |
| Critique | 174 | 2 | 0 |
| Élevée | 3 113 | 59 | 14 |
| Moyenne | 1 181 | — | — |
| Faible | 17 | — | — |

- Top package : **Microsoft Windows Server 2025** (4 078 détections) → OS non patché.
- Les CVE restantes de SRV-LINUX-01 sont en grande partie des **faux positifs** dus au rétroportage Debian (correctifs appliqués sans changement de version de paquet).
- **Conformité SCA (CIS)** : score **29 %** (310 réussis / 750 échoués).
- **MITRE ATT&CK** : 13 techniques observées, menées par Exploit Public-Facing Application.

## Correctif et vérification

Boucle **constat → correctif → vérification** menée jusqu'au bout.

- **Correctif — SRV-LINUX-01** : déjà à jour (`apt update && apt upgrade`).
- **Correctif — DC-01** : Windows Update de décembre 2026 (KB5143580, .NET KB5137282, plateforme Windows Security, Defender), avec redémarrages.
- **Vérification** : après redémarrage de l'agent (`Restart-Service WazuhSvc`) et ré-inventaire, nouveau scan Wazuh.

| Vulnérabilités | Avant patch | Après patch |
| --- | --- | --- |
| DC-01 critiques | 2 | **0** |
| DC-01 élevées | 59 | **0** |
| Parc critiques | 174 | en baisse |
| Parc élevées | 3 113 | en baisse |

- **Preuve explicite** : Wazuh génère des événements **« Vulnerability remediated - CVE-2026-… »** (CVE-2026-96988, 69297, 119955…) traçant chaque CVE comme corrigée.
- Wazuh détecte seul le **changement de version de l'OS** (« Operating system version changed … replaced », intégration `wazuh-it-hygiene`).
- **Bonus conformité** : après durcissement de la politique de mots de passe, plusieurs contrôles CIS **« SCA check » passent de failed à passed** (verrouillage, âge minimal et maximal, historique).
- **Clôture** : règle pare-feu **EXERCICE (ATTAQUE → SERVEURS) désactivée et appliquée** (fenêtre de test refermée), snapshots pris, KALI-01 éteint.

## Améliorations identifiées

- Restreindre **WinRM (5985)** au réseau Admin (pare-feu Windows + règle OPNsense).
- **Renommer et piéger** (honeytoken) le compte `Administrateur` intégré.
- Règle **Suricata de seuil** pour détecter le balayage de ports.
- Règle de **corrélation Wazuh** : « plus de 5 demandes Kerberos pour comptes inexistants en 10 s depuis une même IP » → niveau high.
- Durcir **Nginx** (`max_ranges 1`) contre les requêtes multi-plages.
- **Rappel :** désactiver la règle EXERCICE à la fin de la phase.

## Problèmes rencontrés et solutions

| Problème | Solution |
| --- | --- |
| Disque C: plein, VM en risque | Suppression d'un gros jeu de données personnel sans rapport avec le lab ; règle « snapshots VM éteinte » pour ne pas stocker la RAM |
| Snapshots DC-01 (121 Go) et SIEM-01 (109 Go) gonflés par la capture mémoire | Ménage des snapshots intermédiaires, jalons conservés |
| testmynids.org expiré | Trafic de test généré en HTTP depuis l'hôte (user-agent Nmap, `uid=0(root)`) |
| Clavier Kali en QWERTY | `localectl set-x11-keymap fr` |
| kerbrute / enum4linux-ng absents des dépôts | rpcclient, Nmap NSE, impacket et nxc à la place |
| nxc smb coupé par le pare-feu stateful (NETBIOS timeout) | Bascule sur nxc ldap |
| RAM insuffisante pour 5 VM | SIEM-01 réduit à 4 Go ; MON-01 et PC-01 éteintes |
| Re-scan de vulnérabilités non instantané (anciens chiffres affichés) | Redémarrer l'agent (`Restart-Service WazuhSvc`) puis attendre le ré-inventaire ; vérifier l'horodatage des résultats avant de conclure |

## Compétences démontrées

- Méthodologie offensive structurée (reconnaissance, énumération, pulvérisation) sur un AD et un serveur Linux.
- Lecture croisée **attaque / défense** : Suricata, journaux du pare-feu, Wazuh (FIM, détections, Vulnerability Detection, SCA, MITRE ATT&CK).
- Identification et justification d'un **faux positif** et d'**angles morts**.
- Boucle d'amélioration continue : **constat → correctif (GPO, patch) → nouveau test**.
- Hygiène d'un environnement de test : machine d'attaque isolée, fenêtre d'exercice contrôlée, vérification d'intégrité des images.
