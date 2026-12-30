# Phase 8 — Sauvegarde et PRA (Plan de Reprise d'Activité)

> Captures d'écran floutées, aucun secret (mots de passe, clés, hash) n'apparaît dans ce document.

## Objectif

Mettre en place une stratégie de sauvegarde fiable **et** la tester par une
restauration réelle. Une sauvegarde qu'on n'a jamais restaurée ne vaut rien :
le cœur de cette phase est donc le test de reprise, pas la seule copie des
données.

## Stratégie 3-2-1

La règle appliquée :

- **3** copies des données (la production + 2 sauvegardes) ;
- **2** supports différents (disque des VM + disque dédié / PC hôte) ;
- **1** copie hors site (cloud chiffré, type Nextcloud).

Ordre de priorité des briques à protéger, du plus critique au moins critique :

1. **Active Directory** (l'annuaire : sans lui, plus d'authentification) ;
2. **Configuration OPNsense** (le pare-feu : règles, VLAN, VPN) ;
3. **Site web et serveur Linux** (SRV-LINUX-01) ;
4. **SIEM** (Wazuh : utile mais reconstruisible).

### RPO et RTO

- **RPO** (*Recovery Point Objective*) : quantité de données qu'on accepte de
  perdre, exprimée en temps. Cible retenue : **24 h** (une sauvegarde par nuit).
- **RTO** (*Recovery Time Objective*) : temps maximal acceptable de remise en
  service après un sinistre. À **chiffrer** précisément (voir améliorations).

## Sauvegarde par brique

### 1. Configuration OPNsense

Export XML complet de la configuration depuis l'interface, **chiffré** :

- algorithme **AES-256-CBC**, dérivation de clé **PBKDF2** (100000 itérations),
  empreinte **SHA512** ;
- vérification à l'ouverture du fichier : l'en-tête reste lisible
  (`Cipher: AES-256-CBC`), mais le corps du fichier est illisible → le
  chiffrement fonctionne ;
- stockage dans `C:\VM-Lab\backups\opnsense` ;
- une copie cloud chiffrée (Nextcloud) sert de brique **hors site**.

### 2. Active Directory (DC-01)

Sauvegarde de l'**état du système** avec Windows Server Backup :

```powershell
Install-WindowsFeature Windows-Server-Backup
wbadmin start systemstatebackup -backupTarget:E:
```

L'état du système inclut `NTDS.dit` (la base AD), `SYSVOL` (répliqué par
DFS-R), le registre et la base COM+. La sauvegarde se fait **à chaud** grâce à
un cliché **VSS** (Volume Shadow Copy), qui garantit une image cohérente même
pendant que le service tourne.

- volume : ~254 000 fichiers, durée ~1 h ;
- identifiant de version : `12/26/2026-13:19` (visible via
  `wbadmin get versions`).

**Point clé — le volume dédié.** `wbadmin` refuse de sauvegarder l'état système
sur `C:`, car `C:` fait lui-même partie de l'état système (on ne sauvegarde pas
un volume sur lui-même). Solution : ajout d'un **2e disque virtuel de 30 Go**
(volume `E:` nommé « Sauvegardes »). C'est aussi la bonne pratique : **une
sauvegarde doit vivre sur un volume séparé** de ce qu'elle protège.

### 3. SRV-LINUX-01 (site web et services)

On ne sauvegarde que ce qui est **unique et irremplaçable** (le système, lui,
se réinstalle) :

- `/var/www/cedriclab` (le site) ;
- `/etc/nginx` (config du serveur web) ;
- `/etc/ssh/sshd_config.d` (durcissement SSH) ;
- `/etc/fail2ban/jail.local` (règles de bannissement) ;
- `/etc/ufw` (pare-feu local).

Archive `tar.gz` produite par un script `/usr/local/bin/backup-srv.sh`, lancé
chaque nuit par **cron à 02h30**, avec **rotation 7 jours** :

```bash
find /chemin/des/sauvegardes -name "*.tar.gz" -mtime +7 -delete
```

### 4. Concrétisation du 3-2-1

L'archive Linux est copiée vers le **PC hôte** via `scp` (canal SSH chiffré)
dans `C:\VM-Lab\backups\srv-linux` → 2e support, sur une machine différente.

## Test de restauration (le cœur du PRA)

Un test de restauration a révélé une **leçon fondamentale sur le RPO** : la
sauvegarde de `13:19` ne contenait **pas** un objet créé à `16:22`. Une
sauvegarde ne peut restaurer que ce qui existait **au moment où elle a été
prise** — d'où l'importance de la fréquence (le RPO).

### Deux outils, deux scénarios

Il faut distinguer **deux besoins différents**, chacun avec son outil :

| Scénario | Outil | Usage |
| --- | --- | --- |
| Perte totale du contrôleur de domaine | Windows Server Backup (`wbadmin`) | Restaurer tout le DC à partir de l'état système |
| Suppression accidentelle d'un objet (compte, OU…) | Corbeille AD | Restaurer un objet précis sans toucher au reste |

### Restauration d'objet via la Corbeille AD

```powershell
Enable-ADOptionalFeature 'Recycle Bin Feature' `
  -Scope ForestOrConfigurationSet -Target "cedriclab.local"
# cycle de test
#   1. créer un objet (ex. utilisateur victime.pra)
#   2. le supprimer
Restore-ADObject -Identity "<DN de l'objet supprimé>"
```

Cycle **créer → supprimer → restaurer réussi en une seconde**, sans
interruption de service.

**Limite importante :** la Corbeille AD ne protège que les objets supprimés
**après** son activation. Elle a donc été activée **avant** les tests — et son
activation est **irréversible**.

## Planification et rétention

Pour tenir le RPO de 24 h, les sauvegardes sont **automatisées** :

- **Windows** : tâche planifiée « Sauvegarde AD quotidienne » à **02h00**
  (compte `SYSTEM`, exécution avec les droits les plus élevés), état **Ready** ;
- **Linux** : `cron` à **02h30**.

Rétention :

- Windows : `wbadmin` gère automatiquement la rétention selon l'espace
  disponible sur le volume `E:` ;
- Linux : rotation **7 jours** via `find -mtime +7 -delete`.

## Tableau récapitulatif — ce qui est protégé

| Brique | Méthode | Fréquence | Emplacement | Hors site |
| --- | --- | --- | --- | --- |
| Config OPNsense | Export XML chiffré AES-256 | À chaque modification | `C:\VM-Lab\backups\opnsense` | Nextcloud chiffré |
| Active Directory | wbadmin (état système, VSS) | Quotidienne 02h00 | Volume `E:` de DC-01 | À mettre en place |
| SRV-LINUX-01 | tar.gz (données + configs) | Quotidienne 02h30 | Local + PC hôte (scp) | — |
| Objets AD | Corbeille AD | Permanent (après activation) | Dans l'annuaire | — |

## Limites et améliorations

- **Limite majeure :** les sauvegardes sont sur le **même disque physique `C:`**
  que les VM. Ce n'est donc **pas encore un vrai PRA** : si le disque hôte lâche,
  tout disparaît. → prévoir un **disque externe** et une **copie hors site**
  (cloud).
- Répliquer le volume `E:` de DC-01 vers un stockage externe.
- **Chiffrer un RTO** (temps de remise en service cible), actuellement non
  mesuré.
- Tester une **restauration complète du DC via DSRM** (mode restauration des
  services d'annuaire, restauration autoritaire), en complément de la
  Corbeille AD.
- L'approche initialement prévue (VM dédiée BKP-01 + BorgBackup) a été
  **remplacée** par `wbadmin` + `tar.gz` + `scp`, plus simple au vu de la RAM
  disponible dans le lab.

## Compétences démontrées

- Conception d'une **stratégie de sauvegarde 3-2-1** avec ordre de priorité.
- Compréhension et application concrète des notions de **RPO / RTO**.
- Sauvegarde d'**Active Directory** (état système, VSS, cohérence à chaud) et
  résolution du blocage `wbadmin` sur `C:` par un volume dédié.
- Distinction **sauvegarde système vs Corbeille AD** selon le type de sinistre.
- **Test de restauration réel** et analyse d'un échec de RPO (leçon tirée).
- **Automatisation** (tâches planifiées Windows, cron Linux) et gestion de la
  **rétention / rotation**.
- Chiffrement des sauvegardes (**AES-256**) et transfert sécurisé (**scp/SSH**).
- Regard critique sur ses propres limites (sauvegardes non délocalisées).
