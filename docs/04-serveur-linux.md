# Phase 4 — Serveur Linux durci (SRV-LINUX-01)

> **Sécurité de publication** : ce dépôt ne contient **aucune clé privée, phrase secrète ni mot de passe**. Les captures sont vérifiées avant publication. Seules les empreintes publiques (`SHA256:…`) peuvent apparaître.

## Objectif

Déployer un serveur web Debian durci selon le principe de **défense en profondeur** : le serveur se protège lui-même, en plus du pare-feu OPNsense qui segmente le réseau.

- SSH uniquement par clé, connexion root interdite
- Pare-feu local `ufw` et protection contre la force brute avec `fail2ban`
- Site web Nginx en HTTPS avec en-têtes de sécurité
- Mises à jour de sécurité automatiques
- Comparatif **avant / après** comme preuve

## Contexte réseau

| Élément | Valeur |
| --- | --- |
| Machine | SRV-LINUX-01 — Debian 13 « Trixie », 1 vCPU, 1 Go de RAM, 20 Go de disque |
| Segment | SERVEURS (`lab-serveurs`), `10.10.20.0/24` |
| Adresse IP | `10.10.20.20/24` (fixe) |
| Passerelle | `10.10.20.1` (OPNsense FW-01) |
| DNS | `10.10.20.10` (DC-01, Active Directory) — enregistrement A `srv-linux-01.cedriclab.local` |
| Administration | Depuis le réseau Admin `10.10.10.0/24` (poste Windows `10.10.10.2`) |
| Accès utilisateurs | Réseau USERS vers `SRV_WEB` sur les ports 80/443 uniquement (règle OPNsense) |

Le poste Windows n'a pas de passerelle sur la carte VMnet2. Une route permanente envoie tout le lab vers le pare-feu :

```cmd
route -p add 10.10.0.0 mask 255.255.0.0 10.10.10.1
```

Enregistrement DNS sur DC-01 :

```powershell
Add-DnsServerResourceRecordA -ZoneName "cedriclab.local" -Name "srv-linux-01" -IPv4Address "10.10.20.20"
```

## 1. Installation

Image `debian-13.x-amd64-netinst.iso`, empreinte SHA256 vérifiée avec le fichier `SHA256SUMS` officiel.

Choix d'installation significatifs :

- **Mot de passe root laissé vide** : le compte root est désactivé et l'utilisateur `cedric` reçoit les droits `sudo`.
- Logiciels : **uniquement** « serveur SSH » et « utilitaires usuels du système » (aucun environnement graphique).
- Réseau configuré manuellement (pas de DHCP sur le segment SERVEURS).

Mise à jour initiale :

```bash
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y open-vm-tools curl
```

## 2. État AVANT durcissement

```bash
sudo ss -tulpn | tee ~/avant-ports.txt
sudo sshd -T | grep -Ei '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|maxauthtries)' | tee ~/avant-ssh.txt
```

```
port 22
maxauthtries 6
permitrootlogin without-password
pubkeyauthentication yes
passwordauthentication yes
```

## 3. Authentification SSH par clé

Sur le poste d'administration Windows :

```powershell
ssh-keygen -t ed25519 -C "cedric@homelab"
Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub | ssh cedric@10.10.20.20 "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
```

La clé privée est protégée par une **phrase secrète**, stockée dans un gestionnaire de mots de passe.

La connexion par clé est **testée avant** de désactiver les mots de passe, pour ne pas perdre l'accès.

## 4. Durcissement de SSH

Fichier `/etc/ssh/sshd_config.d/10-durcissement.conf` (inclus en tête de `sshd_config`, donc prioritaire) :

```
# Durcissement SSH - homelab cedriclab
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
```

```bash
sudo sshd -t && sudo systemctl reload ssh
```

La session en cours reste ouverte pendant le test, comme roue de secours.

## 5. Pare-feu local ufw

```bash
sudo apt install -y ufw
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from 10.10.10.0/24 to any port 22 proto tcp comment 'SSH depuis reseau Admin'
sudo ufw allow 80/tcp comment 'HTTP - redirection vers HTTPS'
sudo ufw allow 443/tcp comment 'HTTPS'
sudo ufw logging on
sudo ufw enable
```

Résultat (`sudo ufw status verbose`) :

```
Status: active
Logging: on (low)
Default: deny (incoming), allow (outgoing), disabled (routed)

To                         Action      From
--                         ------      ----
22/tcp                     ALLOW IN    10.10.10.0/24              # SSH depuis reseau Admin
80/tcp                     ALLOW IN    Anywhere                   # HTTP - redirection vers HTTPS
443/tcp                    ALLOW IN    Anywhere                   # HTTPS
80/tcp (v6)                ALLOW IN    Anywhere (v6)              # HTTP - redirection vers HTTPS
443/tcp (v6)               ALLOW IN    Anywhere (v6)              # HTTPS
```

SSH n'a aucune règle IPv6 : il est donc fermé en IPv6.

## 6. fail2ban

```bash
sudo apt install -y fail2ban python3-systemd
```

Fichier `/etc/fail2ban/jail.local` :

```ini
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
```

Debian 13 n'installe pas `rsyslog` : la prison lit directement le **journal systemd** de SSH.

```bash
sudo systemctl enable --now fail2ban
sudo fail2ban-client status sshd
```

```
Status for the jail: sshd
|- Filter
|  |- Currently failed: 0
|  |- Total failed:     0
|  `- Journal matches:  _SYSTEMD_UNIT=ssh.service + _COMM=sshd
`- Actions
   |- Currently banned: 0
   |- Total banned:     0
   `- Banned IP list:
```

Déblocage manuel si besoin : `sudo fail2ban-client unban <IP>`.

## 7. Nginx en HTTPS

### Certificat auto-signé avec SAN

```bash
sudo apt install -y nginx
sudo openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
  -keyout /etc/ssl/private/srv-linux-01.key -out /etc/ssl/certs/srv-linux-01.crt \
  -subj "/C=FR/O=CEDRICLAB/CN=srv-linux-01.cedriclab.local" \
  -addext "subjectAltName=DNS:srv-linux-01.cedriclab.local,DNS:srv-linux-01,IP:10.10.20.20"
sudo chmod 600 /etc/ssl/private/srv-linux-01.key
```

### Site `/etc/nginx/sites-available/cedriclab`

```nginx
# HTTP -> redirection vers HTTPS
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    return 301 https://$host$request_uri;
}

# HTTPS
server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    http2 on;
    server_name srv-linux-01.cedriclab.local;

    ssl_certificate     /etc/ssl/certs/srv-linux-01.crt;
    ssl_certificate_key /etc/ssl/private/srv-linux-01.key;
    ssl_protocols       TLSv1.2 TLSv1.3;

    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "DENY" always;
    add_header Referrer-Policy "no-referrer" always;

    root /var/www/cedriclab;
    index index.html;
    location / { try_files $uri $uri/ =404; }
}
```

```bash
sudo ln -s /etc/nginx/sites-available/cedriclab /etc/nginx/sites-enabled/
sudo rm /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

La version de Nginx est masquée par `server_tokens off;`, déjà présent dans `/etc/nginx/nginx.conf` sur Debian 13.

## 8. Mises à jour de sécurité automatiques

```bash
sudo apt install -y unattended-upgrades apt-listchanges
sudo dpkg-reconfigure -plow unattended-upgrades
```

Fichier `/etc/apt/apt.conf.d/52unattended-cedriclab` :

```
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:00";
```

Vérification :

```bash
cat /etc/apt/apt.conf.d/20auto-upgrades
systemctl list-timers apt-daily*
sudo unattended-upgrade --dry-run --debug 2>&1 | tail -5
```

## 9. Comparatif AVANT / APRÈS

| Point | Avant | Après |
| --- | --- | --- |
| Ports ouverts | 22 | 22, 80, 443 |
| Accès SSH | Depuis n'importe où | Uniquement depuis `10.10.10.0/24` (ufw) |
| Authentification SSH | Mot de passe autorisé | Clé ED25519 + phrase secrète uniquement |
| Connexion root | `without-password` | `no` |
| Essais par connexion | 6 | 3, puis bannissement 1 h (fail2ban) |
| Pare-feu local | Aucun | ufw, refus par défaut, journalisation |
| Web | Aucun | Nginx HTTPS : TLS 1.2/1.3, HTTP/2, redirection 301, 4 en-têtes de sécurité, version masquée |
| Mises à jour | Manuelles | Automatiques chaque jour, redémarrage à 04:00 si nécessaire |

## 10. Tests et preuves

**Mot de passe refusé en SSH :**

```
PS> ssh -o PubkeyAuthentication=no cedric@10.10.20.20
cedric@10.10.20.20: Permission denied (publickey).
```

**Configuration SSH après durcissement (`apres-ssh.txt`) :**

```
port 22
maxauthtries 3
permitrootlogin no
pubkeyauthentication yes
passwordauthentication no
```

**Redirection HTTP et en-têtes HTTPS :**

```
$ curl -sI http://localhost | head -3
HTTP/1.1 301 Moved Permanently
Server: nginx

$ curl -skI https://localhost
HTTP/2 200
server: nginx
strict-transport-security: max-age=31536000
x-content-type-options: nosniff
x-frame-options: DENY
referrer-policy: no-referrer
```

**Ports finaux (`apres-ports.txt`) :** seuls 22 (sshd), 80 et 443 (nginx) sont à l'écoute.

**Navigateur :** la page « Intranet CEDRICLAB » s'affiche sur `https://10.10.20.20` depuis le poste d'administration. L'avertissement du navigateur est dû au certificat auto-signé ; la connexion est chiffrée.

### Fichiers de preuve (`screen/phase4/`)

| Fichier | Contenu |
| --- | --- |
| `avant-ports.txt` | Ports ouverts avant durcissement |
| `avant-ssh.txt` | Configuration SSH effective avant |
| `apres-ssh.txt` | Configuration SSH effective après |
| `apres-ufw.txt` | Règles ufw numérotées |
| `apres-ports.txt` | Ports ouverts après |
| `01-installation-debian.png` | `ip a`, ping vers Internet, `sudo whoami` |
| `02-ssh-mot-de-passe-refuse.png` | `Permission denied (publickey)` |
| `03-ufw-status.png` | `ufw status verbose` |
| `04-fail2ban-status.png` | `fail2ban-client status sshd` |
| `05-nginx-entetes.png` | Réponses 301 et 200 avec les en-têtes |
| `06-intranet-navigateur.png` | Page « Intranet CEDRICLAB » dans le navigateur |

## Problèmes rencontrés et solutions

| Problème | Cause | Solution |
| --- | --- | --- |
| `ssh` vers 10.10.20.20 en délai dépassé depuis Windows | Pas de passerelle sur VMnet2, trafic envoyé vers la box | `route -p add 10.10.0.0 mask 255.255.0.0 10.10.10.1` |
| `dpkg a été interrompu` | VM mise en pause pendant une installation | `sudo dpkg --configure -a` |
| `"server_tokens" directive is duplicate` | Directive déjà présente dans `nginx.conf` sur Debian 13 | Suppression du fichier ajouté dans `conf.d` |
| `curl : commande introuvable` | Absent de l'installation minimale | `sudo apt install curl` |
| `Connection closed` pendant la saisie de la phrase secrète | `LoginGraceTime 30` : 30 s pour s'authentifier | Saisir la phrase secrète sans attendre |

## Améliorations futures

- Remplacer le certificat auto-signé par un certificat signé par une **autorité de certification interne** (AD CS sur DC-01), approuvée par les postes du domaine.
- **Phase 7** : tester le bannissement fail2ban par une attaque par force brute SSH depuis Kali (ATTACK-01), et vérifier l'alerte dans Wazuh.

## Compétences démontrées

- Administration Linux Debian : installation minimale, gestion des paquets, systemd
- Durcissement SSH : authentification par clé ED25519, désactivation du mot de passe et de root, limitation des essais
- Pare-feu hôte (ufw) et défense en profondeur avec un pare-feu périmétrique (OPNsense)
- Prévention d'intrusion (fail2ban sur journal systemd)
- Serveur web Nginx : TLS, HTTP/2, redirection, en-têtes de sécurité HTTP
- PKI : certificat X.509 avec SAN
- Gestion des correctifs automatisée (unattended-upgrades)
- Routage et diagnostic réseau (route statique, `Test-NetConnection`, `ss`)
- Démarche de preuve : relevés avant/après et tests documentés
