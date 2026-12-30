# Phase 6 — SIEM Wazuh et détection d'intrusion

> ⚠️ **Avant de publier** : ne mettez jamais sur GitHub les mots de passe (admin Wazuh, indexer, comptes système), le jeton d'enregistrement des agents, les fichiers `credentials.env`, `wazuh-install-files.tar`, `client.keys`, `authd.pass` ou `enrollment_tokens.json`. Floutez la barre d'adresse, les jetons et les identifiants sur toutes les captures.

## Objectif

Centraliser la sécurité du lab dans un SIEM (Wazuh 5.0) : surveiller les machines avec des agents, détecter les modifications de fichiers sensibles, les comportements suspects dans l'Active Directory et les attaques réseau vues par l'IDS Suricata d'OPNsense, puis corréler ces sources au même endroit.

## Architecture

| Machine | Rôle | Adresse |
| --- | --- | --- |
| SIEM-01 | Wazuh 5.0.0 tout-en-un (indexer, manager, dashboard) | 10.10.40.10 (lab-secu) |
| srv-linux-01 (agent 001) | Serveur web + collecteur syslog OPNsense | 10.10.20.20 (lab-serveurs) |
| DC-01 (agent 002) | Contrôleur de domaine cedriclab.local | 10.10.20.10 (lab-serveurs) |
| PC-01 (agent 003) | Poste utilisateur Windows 11 | DHCP (lab-users) |
| FW-01 | OPNsense + Suricata (IDS) | passerelles .1 de chaque réseau |

Flux autorisés vers SIEM-01 :

- agents → SIEM-01 : **TCP 1517 uniquement** (connexion et enregistrement en HTTPS avec certificats) ;
- réseau Admin (10.10.10.0/24) → SIEM-01 : 22 (SSH) et 443 (dashboard).

Chaîne des logs OPNsense :

```
FW-01 ──syslog UDP 514──▶ rsyslog (srv-linux-01) ──fichiers──▶ agent Wazuh ──1517──▶ SIEM-01
```

## 1. Installation de SIEM-01

VM Ubuntu 26.04.1 LTS : 2 cœurs, 6 Go de RAM, 60 Go de disque, segment `lab-secu`. IP fixe `10.10.40.10/24`, passerelle `10.10.40.1`, DNS `10.10.20.10`. Durcissement SSH identique aux phases 4 et 5 (clé uniquement, `AllowUsers cedric`).

```bash
sudo ufw default deny incoming
sudo ufw allow from 10.10.10.0/24 to any port 22 proto tcp comment 'SSH depuis reseau Admin'
sudo ufw allow from 10.10.10.0/24 to any port 443 proto tcp comment 'Dashboard Wazuh depuis reseau Admin'
sudo ufw allow from 10.10.0.0/16 to any port 1517 proto tcp comment 'Wazuh - connexion des agents'
sudo ufw enable
```

Installation (le script vérifie les signatures GPG des paquets) :

```bash
curl -sO https://packages.wazuh.com/production/5.x/installation-assistant/wazuh-install-5.0.0.sh
sudo bash ./wazuh-install-5.0.0.sh -a -id
```

Enregistrement DNS sur DC-01 :

```powershell
Add-DnsServerResourceRecordA -ZoneName "cedriclab.local" -Name "siem-01" -IPv4Address "10.10.40.10"
```

## 2. Agents et moindre privilège

Dans OPNsense : alias `SIEM` (10.10.40.10) et `PORTS_WAZUH`, règles « SERVEURS - Agents Wazuh vers SIEM » et « USERS - Agent Wazuh vers SIEM », placées **au-dessus** de la règle « Bloquer les réseaux privés ».

Agents déployés avec l'assistant **Deploy new agent** (jeton d'enregistrement, vérification du certificat du manager). Linux : paquet `.deb` vérifié par SHA256 ; Windows : MSI puis `NET START Wazuh`.

**Vérification des ports réellement utilisés.** Les connexions des agents sont courtes (toutes les ~10 s), `ss` ne les voit pas. Le **Live View** d'OPNsense (journalisation activée temporairement sur les règles) montre que tout passe par **1517**, enregistrement compris. Les ports 1514/1515 ont donc été fermés :

- alias `PORTS_WAZUH` réduit à `1517` ;
- règle ufw `1514,1515/tcp` supprimée sur SIEM-01 ;
- journalisation des règles agents désactivée ensuite (bruit inutile).

Jeton d'enregistrement **révoqué** après le déploiement des trois agents.

## 3. FIM temps réel sur srv-linux-01

Par défaut, l'agent ne scanne qu'une fois toutes les 12 h. Ajout dans `/var/ossec/etc/ossec.conf`, section `<syscheck>` :

```xml
<directories realtime="yes" report_changes="yes">/etc/ssh,/etc/sudoers.d</directories>
<directories realtime="yes" report_changes="yes">/var/www/cedriclab</directories>
```

Test :

```bash
echo "test FIM" | sudo tee /var/www/cedriclab/test-fim.html
echo "fichier modifie" | sudo tee -a /var/www/cedriclab/test-fim.html
sudo rm /var/www/cedriclab/test-fim.html
```

Résultat (FIM → Findings, `file.path: *test-fim*`) : **created**, **modified** et **deleted** en moins d'une seconde. L'événement modified contient le **diff** (`> fichier modifie`), les anciennes et nouvelles empreintes **SHA256**, le mapping **MITRE T1565.001** (Stored Data Manipulation) et **PCI DSS 11.5.2 / RGPD art. 32**.

## 4. FIM whodata sur DC-01

Sur Windows, le mode **whodata** s'appuie sur l'audit Windows pour savoir **qui** a modifié un fichier et **avec quel programme**. Ajout dans `C:\Program Files (x86)\ossec-agent\ossec.conf` (écrit en UTF-8 **sans BOM**) :

```xml
<directories whodata="yes" report_changes="yes">C:\Partages\RH,C:\Partages\Compta,C:\Partages\IT</directories>
<directories whodata="yes">C:\Windows\SYSVOL\sysvol\cedriclab.local\Policies</directories>
```

Surveiller les **GPO** (SYSVOL) est essentiel : modifier une GPO permet de prendre le contrôle de tous les postes du domaine (MITRE T1484.001).

Test dans `C:\Partages\RH` : l'événement indique `user.name: Administrateur` et `process.executable: powershell.exe`.

## 5. Détections Active Directory

**Création d'un administrateur caché** (persistance) :

```powershell
New-ADUser -Name "pirate.test" -SamAccountName "pirate.test" -AccountPassword (Read-Host -AsSecureString) -Enabled $true
Add-ADGroupMember "Admins du domaine" -Members "pirate.test"
Remove-ADUser "pirate.test" -Confirm:$false
```

Wazuh remonte toute la chaîne : compte créé (4720), activé, **ajouté à Admins du domaine**, supprimé (4726).

**Force brute** sur un compte inexistant (pour ne verrouiller aucun vrai compte) : 8 × « Logon failed - inconnu.test » en 1 seconde.

**Faux positif analysé** : deux alertes high « Audit or logging policy changed » au moment de l'activation de whodata — c'est l'agent qui active l'audit Windows. Expliqué et documenté (en réel, cette alerte peut signaler un attaquant qui efface ses traces, MITRE T1562.002).

## 6. Suricata (IDS) sur OPNsense

FW-01 passé à 3 Go de RAM. **Services → Intrusion Detection** :

| Réglage | Valeur |
| --- | --- |
| Capture mode | PCAP live mode (IDS) — détection sans blocage |
| Interfaces | SERVEURS, USERS (internes : on voit la vraie machine, pas le NAT) |
| Logging | Enable eve syslog output (JSON) |
| Règles | ET open : attack_response, exploit, malware, scan |

Le site de test testmynids.org ayant expiré, le trafic suspect est généré depuis le PC hôte (réseau Admin → SERVEURS, en HTTP pour que le contenu soit lisible) :

```powershell
curl.exe -s -o NUL "http://10.10.20.20/uid=0(root)"
curl.exe -s -o NUL -A "Mozilla/5.0 (compatible; Nmap Scripting Engine; https://nmap.org/book/nse.html)" http://10.10.20.20/
```

Alertes obtenues : **ET SCAN Possible Nmap User-Agent Observed** (2024364) et **GPL ATTACK_RESPONSE id check returned root** (2100498, vue dans les deux sens).

## 7. Centraliser Suricata dans Wazuh

Wazuh 5.0 : le manager ne reçoit plus de syslog et n'a pas de `localfile`. On utilise donc srv-linux-01 comme collecteur (en production : un serveur collecteur dédié).

OPNsense : **System → Settings → Logging → Remote** → UDP, applications `filter (filterlog)` + `suricata`, vers `10.10.20.20:514`.

srv-linux-01 :

```bash
sudo apt install -y rsyslog
sudo tee /etc/rsyslog.d/10-opnsense.conf > /dev/null <<'EOF'
module(load="imudp")
template(name="SuricataJson" type="list") {
  property(name="msg" position.from="2")
  constant(value="\n")
}
input(type="imudp" port="514" ruleset="opnsense")
ruleset(name="opnsense") {
  if $programname == 'suricata' then {
    action(type="omfile" file="/var/log/opnsense/suricata-eve.json" template="SuricataJson" FileCreateMode="0640")
  }
  action(type="omfile" file="/var/log/opnsense/opnsense.log" FileCreateMode="0640")
  stop
}
EOF
sudo rsyslogd -N1 && sudo systemctl restart rsyslog
sudo ufw allow from 10.10.20.1 to any port 514 proto udp comment 'Syslog depuis FW-01 uniquement'
```

Rotation (`/etc/logrotate.d/opnsense`) : quotidienne, 7 jours, compressée.

Agent (`ossec.conf`, bloc séparé) :

```xml
<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>/var/log/opnsense/suricata-eve.json</location>
  </localfile>
</ossec_config>
```

Dashboard : **Ruleset management → Overview → Standard → suricata → Actions → Enable**.

Résultat : finding **« Suricata alert - Exploit or web application attack detected - ET SCAN… »**, niveau **high**.

## Tests et preuves

| Scénario | Détection | Source |
| --- | --- | --- |
| Défacement du site web | created / modified (diff) / deleted, temps réel | FIM srv-linux-01 |
| Modification d'un fichier RH | utilisateur + processus | FIM whodata DC-01 |
| Administrateur caché | 4720 → Admins du domaine → 4726 | Événements Windows DC-01 |
| Force brute | 8 échecs en 1 s | Événements Windows DC-01 |
| Scan Nmap | « Suspicious user-agents related to recon tools » (medium) | Logs Nginx srv-linux-01 |
| Scan Nmap | ET SCAN Nmap (high), **10 s plus tard** | Suricata OPNsense |

Les deux dernières lignes montrent la **défense en profondeur** : la même attaque est vue par l'hôte et par le réseau, et corrélée dans le SIEM.

## Problèmes rencontrés et solutions

| Problème | Solution |
| --- | --- |
| SIEM-01 figé après la mise en veille du PC hôte | Redémarrage, veille de l'hôte désactivée, VM réduite à 2 cœurs |
| Règles Wazuh sous la règle de blocage OPNsense | Règles remontées (premier qui correspond gagne) |
| `ss` ne voit aucune connexion d'agent | Connexions courtes : vérification dans le Live View |
| `grep '<server>'` vide | La config agent 5.0 utilise `<endpoint>` |
| Manager 5.0 sans syslog ni localfile | Collecteur rsyslog + agent |
| JSON Suricata précédé de l'en-tête syslog | Modèle rsyslog qui écrit le JSON pur |
| Intégration suricata inactive | Désactivée par défaut → Enable |
| testmynids.org expiré | Trafic de test généré depuis l'hôte |
| Diff illisible côté Windows | PowerShell 5.1 écrit en UTF-16 |
| Clavier QWERTY sur PC-01 | Win + Espace |
| Logs filterlog non décodés | Intégration pfsense activée mais décodeurs non évalués (Asset Traces) → reporté |

## Améliorations prévues (phase 9)

1. Remonter l'ajout aux **Admins du domaine** en niveau critique (règle personnalisée).
2. Règle de **corrélation force brute** (N échecs en quelques secondes depuis la même source).
3. **Décodeur OPNsense filterlog** dans l'espace Custom (ou déploiement de l'espace), puis règle « blocages répétés ».
4. Désactiver le listener **legacy 1514** et **authd 1515** sur le manager (inutiles, moins de surface d'attaque).

## Compétences démontrées

- Déploiement et durcissement d'un SIEM (Wazuh 5.0) et de ses agents Linux/Windows
- Moindre privilège prouvé par les journaux du pare-feu (ports réellement utilisés)
- FIM temps réel et whodata, mapping MITRE ATT&CK et conformité (PCI DSS, RGPD, NIST)
- Détection de persistance et de force brute dans Active Directory, tri d'un faux positif
- IDS Suricata (règles ET Open) et tests de détection contrôlés
- Collecte syslog (rsyslog), normalisation JSON, corrélation hôte + réseau
- Diagnostic méthodique (Log test, Asset Traces) avant toute conclusion

> Rappel : captures floutées, aucun secret (mots de passe, jetons, clés, fichiers d'identifiants) dans le dépôt.
