# Phase 9 — Automatisation et exercice final

## Objectif

Automatiser les tâches d'administration récurrentes, traiter les angles morts de détection repérés en phase 7, et dresser le **bilan de sécurité** du projet.

---

## 1. Durcissement et correctifs

### Restriction de WinRM
Le port **5985 (WinRM)** de DC-01 est restreint au réseau d'administration :
`Set-NetFirewallRule -Name "WINRM-HTTP-In-TCP" -RemoteAddress 10.10.10.0/24`.
Vérifié depuis Kali : port vu **filtered**, alors que 389 et 445 restent ouverts.

### Compte honeytoken
Un compte piège **`admin.backup`** a été créé : découvrable à l'énumération, mais inutilisable (LDAP signing imposé + mot de passe fort). Toute activité dessus = intrusion certaine → **détecteur à zéro faux positif**.

### Correctif d'audit (via GPO) — constat → correctif → preuve
- **Constat** : les tentatives d'authentification n'étaient pas journalisées. Les sous-catégories « Ouverture de session » (4624/4625), « Validation des identifiants » (4776) et « Gestion des comptes » (4720) étaient sur « Pas d'audit », et un réglage local n'avait pas survécu à un redémarrage.
- **Correctif durable** : activation de ces sous-catégories dans la **GPO Default Domain Controllers** (Succès **et** échec) — persistant au redémarrage. Sur un contrôleur de domaine, l'audit se pilote par GPO, pas en local.
- **Preuve** : après une tentative d'authentification depuis Kali (`impacket-getTGT`, `nxc`), les événements **4771 / 4625 / 4776** remontent dans Wazuh, classés **MITRE ATT&CK T1558 (Credential Access)**.

---

## 2. Automatisation — création de comptes AD (PowerShell)

Script [`New-UtilisateursAD.ps1`](../scripts/New-UtilisateursAD.ps1) : crée des comptes Active Directory en masse depuis un fichier CSV (`prénom, nom, service, fonction`). Il génère l'identifiant et un **mot de passe aléatoire conforme** à la politique, place le compte dans l'OU du service, l'ajoute au groupe correspondant, force le changement de mot de passe à la première connexion, et **ignore les comptes déjà existants** (ré-exécutable sans doublon — *idempotent*).

Chaque création génère un événement Windows **4720**, détecté par Wazuh (« New user account created »).

---

## 3. Automatisation — durcissement Linux (Ansible)

Playbook [`durcissement-serveur.yml`](../scripts/ansible/durcissement-serveur.yml) : met à jour les paquets et applique le **durcissement SSH** (fichier *drop-in* validé par `sshd -t` avant application), en **une commande**.

- **Idempotent** : rejoué, il ne modifie rien si l'état est déjà conforme (`changed=0`) et ne redémarre SSH **que** si la configuration change.
- La modification de `/etc/ssh/sshd_config.d/99-durcissement.conf` est détectée par la **FIM Wazuh**, aux côtés des événements *sudo* et du redémarrage du service — vision complète de l'opération côté SIEM.

---

## 4. Bilan de synthèse

| Indicateur | État initial | État actuel |
|---|---|---|
| Vulnérabilités DC-01 (critiques / élevées) | 2 / 59 | **0 / 0** |
| Audit d'authentification | Désactivé | **Succès et échec (GPO)** |
| WinRM exposé | Tous réseaux | **Réseau Admin seulement** |
| Détection honeytoken | Inexistante | **Opérationnelle + MITRE** |
| Conformité CIS DC-01 | — | **25 % (baseline)** |

La conformité CIS (25 % sur DC-01, 29 % global) est une **baseline mesurée** servant de feuille de route de durcissement, pas un échec : un système fraîchement installé dépasse rarement 20 à 30 % d'un référentiel CIS, très strict.

---

## À venir

- **Exercice d'attaque complet** : enchaîner reconnaissance → énumération → tentative honeytoken en une séquence, et observer la détection de bout en bout.
- **Rapport d'incident** : chronologie, détection, réponse, leçons retenues.

## Preuves

WinRM « filtered » au `nmap` depuis Kali ; événements 4771/4625/4776 et 4720 dans Wazuh ; FIM `/etc/ssh/sshd_config.d/99-durcissement.conf` ; sorties PowerShell et Ansible (idempotence) ; tableaux de bord Vulnerability Detection (DC-01 à 0) et Configuration Assessment (CIS 25 %).
