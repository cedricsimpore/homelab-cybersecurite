# 🛡️ Cybersecurity Homelab

> A virtualized enterprise network for **defensive and offensive** practice: segmented firewall, hardened Active Directory, monitoring, SIEM, intrusion detection, penetration testing, backup and disaster recovery.

**🌍 [Version française](README.md)**

Personal project by **Cédric K. I. Simpore** — cybersecurity apprentice. The whole process is documented phase by phase, with supporting evidence.

---

## 🎯 Goal

Rebuild a small company's secure network inside **VMware Workstation**, then build it end to end: infrastructure, hardening, monitoring, detection, attack/defense and resilience. Each phase ends with **evidence** (screenshots, exported configs, scripts) and a **finding → fix → verification** loop.

---

## 🗺️ Architecture

An OPNsense firewall splits the lab into **5 isolated networks** (like enterprise VLANs). All inter-network traffic flows through it, where Suricata inspects it.

```mermaid
graph TD
    NET[Internet] --> FW
    HOST[Windows admin workstation<br/>10.10.10.2] -. VMnet2 Admin .- FW
    FW[FW-01 · OPNsense<br/>firewall + Suricata IDS]
    FW --> SRV[lab-servers · 10.10.20.0/24<br/>DC-01 · SRV-LINUX-01]
    FW --> USR[lab-users · 10.10.30.0/24<br/>PC-01]
    FW --> SEC[lab-security · 10.10.40.0/24<br/>SIEM-01 · MON-01 · BKP-01]
    FW --> ATK[lab-attack · 10.10.66.0/24<br/>KALI-01]
```

| Segment | Network | Role |
|---|---|---|
| Admin | 10.10.10.0/24 (host-only) | Administration workstation |
| Servers | 10.10.20.0/24 | Domain controller, web server |
| Users | 10.10.30.0/24 | Domain-joined client |
| Security | 10.10.40.0/24 | SIEM, monitoring, backup |
| Attack | 10.10.66.0/24 | Offensive machine (isolated outside exercises) |

---

## 🧰 Tech stack

| Area | Technologies |
|---|---|
| Firewall / IDS | OPNsense, Suricata (ET open rules) |
| Active Directory | Windows Server 2025, GPOs, Windows LAPS, advanced auditing |
| Linux server | Debian 13, Nginx (TLS), key-only SSH, fail2ban, ufw |
| Monitoring | Zabbix 7.0 LTS (+ Telegram alerts) |
| SIEM | Wazuh 5.0 — FIM, SCA/CIS, Vulnerability Detection, MITRE ATT&CK |
| Offensive | Kali Linux, nmap, netexec (nxc), impacket |
| Backup / DR | Windows Server Backup, tar + cron, AD Recycle Bin, 3-2-1 rule |
| Automation | PowerShell (AD accounts from CSV), Ansible (idempotent hardening) |

---

## 📚 The 9 phases

| # | Phase | Documentation |
|---|---|---|
| 1 | VMware Workstation and virtual networks | [docs/01-vmware.md](docs/01-vmware.md) |
| 2 | OPNsense firewall and segmentation | [docs/02-opnsense-reseaux.md](docs/02-opnsense-reseaux.md) |
| 3 | Active Directory (OUs, GPOs, LAPS) | [docs/03-active-directory.md](docs/03-active-directory.md) |
| 4 | Hardened Linux server (Nginx, SSH, fail2ban) | [docs/04-serveur-linux.md](docs/04-serveur-linux.md) |
| 5 | Monitoring with Zabbix | [docs/05-supervision-zabbix.md](docs/05-supervision-zabbix.md) |
| 6 | Wazuh SIEM and intrusion detection | [docs/06-siem-wazuh.md](docs/06-siem-wazuh.md) |
| 7 | Attack, detection and vulnerabilities | [docs/07-attaque-vulnerabilites.md](docs/07-attaque-vulnerabilites.md) |
| 8 | Backup and disaster recovery | [docs/08-sauvegarde-pra.md](docs/08-sauvegarde-pra.md) |
| 9 | Automation and final exercise | [docs/09-automatisation-exercice.md](docs/09-automatisation-exercice.md) |

---

## 📊 Key results

- **DC-01 vulnerabilities**: 2 critical / 59 high → **0 / 0** after patching (Wazuh traced "Vulnerability remediated" events).
- **Authentication auditing**: logon, credential validation and account management subcategories enabled **via GPO** — persistent across reboots.
- **Honeytoken detection**: decoy account `admin.backup` — any activity on it means a certain intrusion, **zero false positives**, mapped to **MITRE ATT&CK T1558 (Credential Access)**.
- **CIS compliance**: measured baseline (25% on DC-01) used as a **hardening roadmap**.
- **WinRM hardening**: port 5985 restricted to the administration network.
- **Automation**: AD account creation (PowerShell/CSV) and Linux hardening (**idempotent** Ansible), both **detected by the SIEM** (4720, FIM and sudo events).

---

## 🔐 Repository security

This repository contains **no secrets**: no passwords, keys, tokens, exported OPNsense configuration or public IP addresses. Screenshots are blurred over sensitive information. The IP addresses shown are private (RFC 1918) and specific to the lab.

---

## 💡 Skills demonstrated

Active Directory administration · system hardening (Windows & Linux) · network segmentation and firewalling · intrusion detection (IDS/SIEM) · log analysis and threat hunting · vulnerability management · internal penetration testing · backup and disaster recovery · automation (PowerShell, Ansible) · MITRE ATT&CK mapping and CIS compliance.
