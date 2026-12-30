# Phase 1 — VMware Workstation, la base

## Objectif

Préparer le poste hôte et le réseau d'administration qui servent de socle au lab : virtualisation activée, VMware Workstation installé, et un réseau *host-only* dédié à l'administration.

## Prérequis matériel

| Élément | Besoin | Poste utilisé |
|---|---|---|
| Processeur | 4 cœurs, virtualisation (VT-x / AMD-V) | OK |
| RAM | 16 Go minimum | 16 Go |
| Stockage | 200 à 300 Go libres | 1 To |

Sur un portable : rester branché sur secteur, en mode « Performances ». La RAM étant souvent soudée (16 Go), on n'allume **jamais** toutes les VM en même temps.

## Réalisé

- Virtualisation vérifiée (Gestionnaire des tâches → Performance → Processeur → « Virtualisation : Activé »).
- Point de restauration Windows créé par précaution.
- Compte Broadcom créé, VMware Workstation Pro téléchargé et installé.
- Dossier `C:\VM-Lab` défini comme dossier des machines virtuelles.
- **Réseau d'administration** : VMnet2 ajouté en *Host-only*, sous-réseau `10.10.10.0/24`, **DHCP désactivé**. L'hôte Windows reçoit l'IP fixe `10.10.10.2` sur la carte VMnet2 (le `.1` est réservé au pare-feu).
- ISO téléchargées : OPNsense, Windows Server 2025, Windows 11, Debian, Ubuntu Server, Kali (image prête pour VMware).

## Plan des machines virtuelles

| Machine | Système | RAM | Segment |
|---|---|---|---|
| FW-01 | OPNsense | 1 à 3 Go | routeur (tous les réseaux) |
| DC-01 | Windows Server 2025 | 2 à 4 Go | Serveurs |
| SRV-LINUX-01 | Debian 13 | 1 Go | Serveurs |
| PC-01 | Windows 11 | 4 Go | Utilisateurs |
| SIEM-01 | Ubuntu + Wazuh | 4 à 8 Go | Sécurité |
| MON-01 | Debian + Zabbix | 2 Go | Sécurité |
| KALI-01 | Kali Linux | 2 Go | Attaque |

> **Règle RAM** : garder ~4 Go pour Windows et n'allumer que les VM de la phase en cours.

## Preuves

Capture de VMware et de l'Éditeur de réseau virtuel (VMnet2 *host-only*, `10.10.10.0/24`, DHCP décoché) ; carte VMnet2 de l'hôte en IP fixe `10.10.10.2`.
