# Phase 2 — Pare-feu OPNsense et réseaux

## Objectif

Installer le pare-feu OPNsense (FW-01) et segmenter le lab en **5 réseaux isolés**, comme les VLAN d'une entreprise. Tout le trafic inter-réseaux passe par le pare-feu, où Suricata surveillera (phase 6).

## Plan d'adressage

| Segment | Réseau VMware | Sous-réseau | Passerelle | Machines |
|---|---|---|---|---|
| WAN | NAT (VMnet8) | attribué par VMware | — | FW-01 |
| Admin | Host-only VMnet2 | 10.10.10.0/24 | 10.10.10.1 | Hôte Windows (.2) |
| Serveurs | LAN « lab-serveurs » | 10.10.20.0/24 | 10.10.20.1 | DC-01 (.10), SRV-LINUX-01 (.20) |
| Utilisateurs | LAN « lab-users » | 10.10.30.0/24 | 10.10.30.1 | PC-01 (DHCP) |
| Sécurité | LAN « lab-secu » | 10.10.40.0/24 | 10.10.40.1 | SIEM-01 (.10), MON-01 (.20), BKP-01 (.30) |
| Attaque | LAN « lab-attaque » | 10.10.66.0/24 | 10.10.66.1 | KALI-01 |

## Réalisé

- VM **FW-01** créée (type « Other → FreeBSD 64 bits »), avec **6 cartes réseau** : WAN (NAT), Admin (VMnet2) et 4 segments LAN (un par segment).
- OPNsense installé, les 6 interfaces et leurs IP attribuées selon le plan d'adressage.
- Interface d'administration accessible depuis l'hôte sur `https://10.10.10.1`.
- DHCP activé sur **Utilisateurs** et **Attaque** ; IP fixes pour les serveurs.
- **Politique par défaut : tout bloqué entre réseaux**, puis ouverture du strict nécessaire :
  - **Utilisateurs → Serveurs** : uniquement les ports Active Directory (DNS 53, Kerberos 88, LDAP 389, SMB 445) et le web (443).
  - **Attaque** : isolé de tout, sauf des cibles choisies pendant les exercices (règle activée ponctuellement).
- Chaque autre VM : une seule carte réseau, en Segment LAN sur son segment.
- Configuration OPNsense **exportée (XML)** après chaque modification majeure.

## Preuves

Tableau des règles de pare-feu ; test d'une connexion bloquée entre deux réseaux, visible dans le Live View d'OPNsense.
