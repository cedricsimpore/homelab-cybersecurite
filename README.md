# 🛡️ Homelab Cybersécurité

> Réseau d'entreprise virtualisé pour la pratique **défensive et offensive** : pare-feu segmenté, Active Directory durci, supervision, SIEM, détection d'intrusion, tests d'intrusion, sauvegarde et PRA.

**🌍 [English version](README.en.md)**

Projet personnel réalisé par **Cédric K. I. Simpore** — alternant cybersécurité. Toute la démarche est documentée phase par phase, avec preuves à l'appui.

---

## 🎯 Objectif

Reproduire le réseau sécurisé d'une PME dans **VMware Workstation**, puis le construire de bout en bout : infrastructure, durcissement, supervision, détection, attaque/défense et résilience. Chaque phase se termine par des **preuves** (captures, configurations exportées, scripts) et une boucle **constat → correctif → vérification**.

---

## 🗺️ Architecture

Un pare-feu OPNsense sépare le lab en **5 réseaux isolés** (comme des VLAN d'entreprise). Tout le trafic inter-réseaux passe par lui, où Suricata surveille.

```mermaid
graph TD
    NET[Internet] --> FW
    HOST[Poste d'administration Windows<br/>10.10.10.2] -. VMnet2 Admin .- FW
    FW[FW-01 · OPNsense<br/>pare-feu + Suricata IDS]
    FW --> SRV[lab-serveurs · 10.10.20.0/24<br/>DC-01 · SRV-LINUX-01]
    FW --> USR[lab-users · 10.10.30.0/24<br/>PC-01]
    FW --> SEC[lab-secu · 10.10.40.0/24<br/>SIEM-01 · MON-01 · BKP-01]
    FW --> ATK[lab-attaque · 10.10.66.0/24<br/>KALI-01]
```

| Segment | Réseau | Rôle |
|---|---|---|
| Admin | 10.10.10.0/24 (host-only) | Poste d'administration |
| Serveurs | 10.10.20.0/24 | Contrôleur de domaine, serveur web |
| Utilisateurs | 10.10.30.0/24 | Poste client joint au domaine |
| Sécurité | 10.10.40.0/24 | SIEM, supervision, sauvegarde |
| Attaque | 10.10.66.0/24 | Machine offensive (isolée hors exercices) |

---

## 🧰 Stack technique

| Domaine | Technologies |
|---|---|
| Pare-feu / IDS | OPNsense, Suricata (ET open rules) |
| Active Directory | Windows Server 2025, GPO, Windows LAPS, audit avancé |
| Serveur Linux | Debian 13, Nginx (TLS), SSH par clé, fail2ban, ufw |
| Supervision | Zabbix 7.0 LTS (+ alertes Telegram) |
| SIEM | Wazuh 5.0 — FIM, SCA/CIS, Vulnerability Detection, MITRE ATT&CK |
| Offensive | Kali Linux, nmap, netexec (nxc), impacket |
| Sauvegarde / PRA | Windows Server Backup, tar + cron, Corbeille AD, règle 3-2-1 |
| Automatisation | PowerShell (comptes AD depuis CSV), Ansible (durcissement idempotent) |

---

## 📚 Les 9 phases

| # | Phase | Documentation |
|---|---|---|
| 1 | VMware Workstation et réseaux virtuels | [docs/01-vmware.md](docs/01-vmware.md) |
| 2 | Pare-feu OPNsense et segmentation | [docs/02-opnsense-reseaux.md](docs/02-opnsense-reseaux.md) |
| 3 | Active Directory (OU, GPO, LAPS) | [docs/03-active-directory.md](docs/03-active-directory.md) |
| 4 | Serveur Linux durci (Nginx, SSH, fail2ban) | [docs/04-serveur-linux.md](docs/04-serveur-linux.md) |
| 5 | Supervision avec Zabbix | [docs/05-supervision-zabbix.md](docs/05-supervision-zabbix.md) |
| 6 | SIEM Wazuh et détection d'intrusion | [docs/06-siem-wazuh.md](docs/06-siem-wazuh.md) |
| 7 | Attaque, détection et vulnérabilités | [docs/07-attaque-vulnerabilites.md](docs/07-attaque-vulnerabilites.md) |
| 8 | Sauvegarde et PRA | [docs/08-sauvegarde-pra.md](docs/08-sauvegarde-pra.md) |
| 9 | Automatisation et exercice final | [docs/09-automatisation-exercice.md](docs/09-automatisation-exercice.md) |

---

## 📊 Résultats clés

- **Vulnérabilités DC-01** : 2 critiques / 59 élevées → **0 / 0** après application des correctifs (événements « Vulnerability remediated » tracés par Wazuh).
- **Audit d'authentification** : sous-catégories (ouverture de session, validation d'identifiants, gestion des comptes) activées **via GPO** — persistant au redémarrage.
- **Détection honeytoken** : compte piège `admin.backup` — toute activité dessus = intrusion certaine, **zéro faux positif**, classé **MITRE ATT&CK T1558 (Credential Access)**.
- **Conformité CIS** : baseline mesurée (25 % DC-01) servant de **feuille de route de durcissement**.
- **Durcissement WinRM** : port 5985 restreint au réseau d'administration.
- **Automatisation** : création de comptes AD (PowerShell/CSV) et durcissement Linux (Ansible **idempotent**), tous deux **détectés par le SIEM** (événements 4720, FIM, sudo).

---

## 🔐 Sécurité du dépôt

Ce dépôt ne contient **aucun secret** : pas de mot de passe, de clé, de jeton, de configuration OPNsense exportée ni d'adresse IP publique. Les captures d'écran sont floutées sur les informations sensibles. Les adresses IP affichées sont privées (RFC 1918) et propres au lab.

---

## 💡 Compétences démontrées

Administration Active Directory · durcissement système (Windows & Linux) · segmentation réseau et pare-feu · détection d'intrusion (IDS/SIEM) · analyse de logs et threat hunting · gestion des vulnérabilités · tests d'intrusion internes · sauvegarde et plan de reprise d'activité · automatisation (PowerShell, Ansible) · cartographie MITRE ATT&CK et conformité CIS.
