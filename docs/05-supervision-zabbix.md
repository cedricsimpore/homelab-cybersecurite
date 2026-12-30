# Phase 5 — Supervision avec Zabbix

> ⚠️ **Avant de publier** : ne mettez jamais sur GitHub le jeton du bot Telegram, les mots de passe (base de données, Admin Zabbix, comptes système) ni les clés. Floutez la barre d'adresse et la ligne `api_token` sur toutes les captures.

## Objectif

Superviser les serveurs du lab depuis un serveur dédié (MON-01), détecter automatiquement les pannes (serveur éteint, disque plein, site web arrêté) et recevoir les alertes, puis leur résolution, sur Telegram.

## Architecture

| Machine | Rôle | Adresse | Modèle Zabbix |
| --- | --- | --- | --- |
| MON-01 (« Zabbix server ») | Serveur Zabbix 7.0 LTS | 10.10.40.20 (lab-secu) | Linux by Zabbix agent + Zabbix server health |
| srv-linux-01 | Serveur web Nginx | 10.10.20.20 (lab-serveurs) | Linux by Zabbix agent |
| DC-01 | Contrôleur de domaine | 10.10.20.10 (lab-serveurs) | Windows by Zabbix agent |
| FW-01 | Pare-feu OPNsense | 10.10.40.1 (interface SECU) | FreeBSD by Zabbix agent |

**Mode passif uniquement.** MON-01 interroge chaque agent sur le port 10050. On n'utilise pas le mode actif (agent → serveur sur 10051), car il obligerait les serveurs à ouvrir un flux SERVEURS → SÉCURITÉ, que le pare-feu OPNsense bloque volontairement. Le flux SÉCURITÉ → SERVEURS, lui, est autorisé par la règle « SECU → LAB_RESEAUX ».

Chaque agent n'accepte que les requêtes de `10.10.40.20` : paramètre `Server=` de l'agent, plus une règle de pare-feu local (ufw, pare-feu Windows) limitée à cette adresse.

## 1. Installation de MON-01

VM Debian 13 « netinst » : 2 cœurs, 2 Go de RAM, 20 Go de disque, segment LAN `lab-secu`.
Installation : IP fixe `10.10.40.20/24`, passerelle `10.10.40.1`, DNS `10.10.20.10`, nom `mon-01.cedriclab.local`, mot de passe root vide (root désactivé, sudo pour l'utilisateur), uniquement « serveur SSH » et « utilitaires usuels ».

Enregistrement DNS (sur DC-01) :

```powershell
Add-DnsServerResourceRecordA -ZoneName "cedriclab.local" -Name "mon-01" -IPv4Address "10.10.40.20"
```

### Durcissement (identique à SRV-LINUX-01)

```bash
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y ufw fail2ban python3-systemd curl unattended-upgrades

# SSH : cle uniquement (meme fichier que la phase 4)
sudo tee /etc/ssh/sshd_config.d/10-durcissement.conf > /dev/null <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
AllowUsers cedric
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
sudo sshd -t && sudo systemctl reload ssh

# Pare-feu local
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from 10.10.10.0/24 to any port 22 proto tcp comment 'SSH depuis reseau Admin'
sudo ufw allow from 10.10.10.0/24 to any port 80,443 proto tcp comment 'Web Zabbix depuis reseau Admin'
sudo ufw allow from 10.10.0.0/16 to any port 10051 proto tcp comment 'Zabbix - donnees des agents'
sudo ufw logging on
sudo ufw --force enable

# fail2ban
sudo tee /etc/fail2ban/jail.local > /dev/null <<'EOF'
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 3
ignoreip = 127.0.0.1/8 ::1
banaction = ufw

[sshd]
enabled = true
backend = systemd
port    = ssh
EOF
sudo systemctl enable fail2ban && sudo systemctl restart fail2ban

# Mises a jour automatiques
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' | sudo tee /etc/apt/apt.conf.d/20auto-upgrades > /dev/null
```

## 2. Installation de Zabbix 7.0 LTS

Version 7.0 LTS (support long terme), paquets officiels pour Debian 13. La version 8.0 demande au moins 4 Go de RAM.

```bash
cd /tmp
curl -LO https://repo.zabbix.com/zabbix/7.0/debian/pool/main/z/zabbix-release/zabbix-release_latest_7.0+debian13_all.deb
sudo dpkg -i zabbix-release_latest_7.0+debian13_all.deb
sudo apt update
sudo apt install -y zabbix-server-mysql zabbix-frontend-php zabbix-nginx-conf zabbix-sql-scripts zabbix-agent2 mariadb-server
```

### Base de données

Le mot de passe est saisi sans affichage (`read -s`) : il n'apparaît ni à l'écran ni dans l'historique. Utilisez un mot de passe sans symbole (lettres et chiffres), sinon la commande `sed` plus bas peut casser.

```bash
read -s -p "Mot de passe BDD zabbix : " ZBXPW; echo
sudo mysql -e "CREATE DATABASE zabbix CHARACTER SET utf8mb4 COLLATE utf8mb4_bin; CREATE USER zabbix@localhost IDENTIFIED BY '${ZBXPW}'; GRANT ALL PRIVILEGES ON zabbix.* TO zabbix@localhost; SET GLOBAL log_bin_trust_function_creators = 1;"
zcat /usr/share/zabbix-sql-scripts/mysql/server.sql.gz | mysql --default-character-set=utf8mb4 -uzabbix -p"${ZBXPW}" zabbix
sudo mysql -e "SET GLOBAL log_bin_trust_function_creators = 0;"
sudo mysql -e "SELECT COUNT(*) AS nb_tables FROM information_schema.tables WHERE table_schema='zabbix';"   # 203 tables
```

### Configuration du serveur et de l'interface web

```bash
sudo sed -i "s/^# DBPassword=.*/DBPassword=${ZBXPW}/" /etc/zabbix/zabbix_server.conf
unset ZBXPW
sudo sed -i 's/^#\s*listen\s*8080;/        listen          80;/; s/^#\s*server_name\s*example.com;/        server_name     mon-01.cedriclab.local;/' /etc/zabbix/nginx.conf
sudo rm -f /etc/nginx/sites-enabled/default
sudo sed -i 's/^# en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen && sudo locale-gen
sudo nginx -t
sudo systemctl restart zabbix-server zabbix-agent2 nginx php8.4-fpm
sudo systemctl enable zabbix-server zabbix-agent2 nginx php8.4-fpm
```

Vérifications :

```bash
sudo grep -c '^DBPassword=' /etc/zabbix/zabbix_server.conf          # 1
systemctl is-active zabbix-server zabbix-agent2 nginx php8.4-fpm mariadb   # 5 x active
sudo ss -tlpn | grep -E ':80 |:10050|:10051'
```

Assistant web sur `http://10.10.40.20` : langue fr_FR, base MySQL `localhost` / `zabbix`, nom du serveur « CEDRICLAB Supervision », fuseau Europe/Paris.

**Première connexion :** `Admin` / `zabbix`, puis changement immédiat du mot de passe (Utilisateurs → Utilisateurs → Admin → Changer le mot de passe).

## 3. Agents

### Linux (srv-linux-01)

```bash
cd /tmp
curl -LO https://repo.zabbix.com/zabbix/7.0/debian/pool/main/z/zabbix-release/zabbix-release_latest_7.0+debian13_all.deb
sudo dpkg -i zabbix-release_latest_7.0+debian13_all.deb
sudo apt update && sudo apt install -y zabbix-agent2

# Seul MON-01 peut interroger l'agent ; pas de mode actif
sudo sed -i 's/^Server=.*/Server=10.10.40.20/; s/^ServerActive=.*/# ServerActive desactive : le flux SERVEURS vers SECU est bloque par le pare-feu/; s/^Hostname=.*/Hostname=srv-linux-01/' /etc/zabbix/zabbix_agent2.conf
sudo systemctl restart zabbix-agent2 && sudo systemctl enable zabbix-agent2

sudo ufw allow from 10.10.40.20 to any port 10050 proto tcp comment 'Zabbix - supervision par MON-01'
```

### Windows (DC-01)

1. Télécharger l'agent sur zabbix.com : Windows, **Server 2016+**, amd64, **7.0 LTS** (même version que le serveur, pas la 8.0 proposée par défaut), OpenSSL, MSI, **Zabbix agent 2**.
2. Installer avec : Host name `DC-01`, Zabbix server `10.10.40.20`, port `10050`, contrôles actifs **vides**.
3. Restreindre le pare-feu Windows à MON-01 et désactiver la règle trop large créée par l'installeur :

```powershell
New-NetFirewallRule -DisplayName "Zabbix agent - MON-01 uniquement" -Direction Inbound -Protocol TCP -LocalPort 10050 -RemoteAddress 10.10.40.20 -Action Allow

# L'installeur MSI cree sa propre regle ouverte a toutes les adresses (Any) : on la desactive
Get-NetFirewallRule | Where-Object { $_.DisplayName -like "*Zabbix*" -and $_.DisplayName -ne "Zabbix agent - MON-01 uniquement" } | Disable-NetFirewallRule

Get-NetFirewallRule | Where-Object DisplayName -like "*Zabbix*" | Select-Object DisplayName, Enabled
```

### OPNsense (FW-01)

Système → Firmware → Plugins → `os-zabbix7-agent` (même version que le serveur).
Services → Zabbix Agent → Paramètres : activé, hostname `FW-01`, Listen IPs `10.10.40.1` (interface SECU uniquement), port `10050`, Zabbix Servers `10.10.40.20`, contrôles actifs désactivés, sans droits sudo root.

### Tests depuis MON-01

```bash
sudo apt install -y zabbix-get
zabbix_get -s 10.10.20.20 -k agent.ping        # 1
zabbix_get -s 10.10.20.20 -k system.hostname   # srv-linux-01
zabbix_get -s 10.10.20.10 -k agent.ping        # 1  (DC-01)
zabbix_get -s 10.10.40.1  -k agent.ping        # 1  (FW-01)
```

Puis, dans Zabbix : Collecte de données → Hôtes → Créer un hôte (nom identique au `Hostname` de l'agent, modèle, groupe, interface Agent IP:10050). Les 4 hôtes affichent **ZBX en vert**.

## 4. Alertes

| Alerte demandée | Déclencheur | Origine | Sévérité |
| --- | --- | --- | --- |
| Serveur éteint ou injoignable | « Zabbix agent is not available » | Modèle Linux / Windows | Moyen |
| Disque plein à 90 % | « FS [/]: Space is critically low » (`{$VFS.FS.PUSED.MAX.CRIT}` = 90) | Modèle Linux | Moyen |
| Site web arrêté | « Intranet CEDRICLAB inaccessible » | Scénario web créé à la main | Haut |

### Scénario web

srv-linux-01 → Scénarios web → Créer :

- Nom `Intranet CEDRICLAB`, intervalle `1m`, tentatives `2`
- Étape « Page d'accueil » : URL `https://10.10.20.20/`, code requis `200`, chaîne requise `Intranet CEDRICLAB`
- Vérification SSL décochée (certificat auto-signé)

Déclencheur associé (sévérité **Haut**) :

```
last(/srv-linux-01/web.test.fail[Intranet CEDRICLAB])<>0
```

## 5. Notifications Telegram

1. **@BotFather** → `/newbot` → nom « CEDRICLAB Alertes ». Le jeton fourni est un secret : à ranger dans un gestionnaire de mots de passe.
2. Envoyer un message au bot, puis ouvrir `https://api.telegram.org/bot<JETON>/getUpdates` pour lire le **chat ID** (`"chat":{"id":…}`).
3. Alertes → Types de média → **Telegram** : `api_token` = jeton, `api_parse_mode` = `HTML`, activé.
4. Test du média : en mode test, Zabbix ne remplace pas les macros `{EVENT.*}`. Il faut saisir des valeurs d'exemple : `event_source` = `0`, `event_value` = `1`, `event_nseverity` = `4`, `event_tags` = `[]`, `event_update_*` = `0`.
5. Utilisateurs → Admin → Média : Telegram, chat ID, sévérités **Moyen, Haut, Désastre**.
6. Alertes → Actions → Actions de déclencheur → activer « Report problems to Zabbix administrators ».

## 6. Tests et preuves

| Test | Commande | Résultat |
| --- | --- | --- |
| Service web arrêté | `sudo systemctl stop nginx` | Problème « Intranet CEDRICLAB inaccessible » (Haut) à 15:32, alerte Telegram, résolution en 3 min après `start` |
| Serveur éteint | `sudo poweroff` | « Zabbix agent is not available », alerte Telegram, résolution au redémarrage |
| Disque plein (à faire) | `sudo fallocate -l 15G /tmp/remplissage` | « FS [/]: Space is critically low » attendu après 5 min |

Captures à joindre (`screen/phase5/`) :

- `01-zabbix-tableau-de-bord.png` — tableau de bord « CEDRICLAB Supervision »
- `02-hotes-zbx-vert.png` — les 4 hôtes avec ZBX en vert
- `03-zabbix-get.png` — tests `zabbix_get` depuis MON-01
- `04-pare-feu-windows.png` — règle restreinte active, règle « Any » désactivée
- `05-scenario-web-ok.png` — Surveillance → Web, état OK
- `06-probleme-nginx.png` — Surveillance → Problèmes pendant le test
- `07-telegram-alerte-resolution.png` — alerte puis résolution sur Telegram (sans jeton visible)
- `08-echecs-connexion-journalises.png` — bandeau « tentatives de connexion échouées » de Zabbix

## 7. Réglage des alertes (alert tuning)

Après l'ajout de DC-01, des alertes arrivaient pour des services Windows **normalement arrêtés** (AppXSvc, InventorySvc, GoogleUpdater). Trop de faux positifs mènent à la « fatigue d'alerte » : on finit par ignorer les vraies.

Solution : surcharger la macro de découverte sur l'hôte DC-01 seulement (le modèle reste intact). Hôte DC-01 → Macros → Macros héritées et de l'hôte → `{$SERVICE.NAME.NOT_MATCHES}` → Changer, coller la valeur complète du modèle, puis compléter la fin :

```
...|cbdhsvc_.+|AppXSvc|InventorySvc|GoogleUpdater.+)$
```

⚠️ « Changer » vide le champ au lieu de recopier la valeur : un filtre vide exclurait **tous** les services. Toujours recopier la valeur du modèle avant d'enregistrer.

Les services GoogleUpdater venaient de Chrome, installé sur le contrôleur de domaine : il est désinstallé, car un serveur ne doit pas servir à naviguer sur Internet (réduction de la surface d'attaque).

## 8. Problèmes rencontrés et solutions

| Problème | Solution |
| --- | --- |
| `server.sql.gz` absent du chemin attendu | Trouvé avec `find` dans `/usr/share/zabbix-sql-scripts/mysql/` |
| Connexion Admin refusée | Nom sensible à la casse (`Admin`) et compte bloqué 30 s après plusieurs échecs ; Zabbix journalise ces tentatives avec l'IP |
| Agent 8.0 proposé par défaut alors que le serveur est en 7.0 | Agent 7.0 LTS choisi : un agent ne doit pas être plus récent que le serveur |
| L'installeur MSI ouvre le port 10050 à toutes les adresses | Règle « Any » désactivée, seule la règle limitée à MON-01 reste active |
| Test du webhook Telegram en échec (`event_source` invalide) | Macros non résolues en mode test : valeurs d'exemple saisies |
| Faux positifs sur des services Windows | Macro `{$SERVICE.NAME.NOT_MATCHES}` surchargée sur DC-01 |
| Chrome installé sur le contrôleur de domaine | Désinstallé (réduction de la surface d'attaque) |

## 9. Améliorations futures

- [ ] Tester l'alerte disque plein avec `fallocate`
- [ ] Chiffrer les échanges agent ↔ serveur avec une clé PSK
- [ ] Passer l'interface web de Zabbix en HTTPS

## Compétences démontrées

- Déploiement d'une solution de supervision (Zabbix 7.0 LTS, MariaDB, Nginx, PHP-FPM) sur un serveur Linux durci
- Supervision multi-plateforme : Linux, Windows Server, pare-feu OPNsense
- Respect de la segmentation réseau : mode passif choisi pour ne pas ouvrir de flux SERVEURS → SÉCURITÉ
- Moindre privilège : agents limités à un seul serveur, règles de pare-feu restreintes, vérification des règles créées par un installeur
- Supervision applicative par scénario web et déclencheur personnalisé
- Notification temps réel par webhook Telegram, avec message de résolution
- Tests de bout en bout (panne simulée → détection → alerte → résolution)
- Réduction du bruit (alert tuning) et gestion des secrets (jeton de bot, mot de passe de base saisi avec `read -s`)
