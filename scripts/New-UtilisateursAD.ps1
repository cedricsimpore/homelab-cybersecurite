<#
.SYNOPSIS
    Cree des comptes Active Directory en masse a partir d'un fichier CSV.

.DESCRIPTION
    Pour chaque ligne du CSV (colonnes : Prenom, Nom, Service, Fonction), le script :
      - genere l'identifiant (sAMAccountName = 1re lettre du prenom + nom, sans accents) et l'UPN ;
      - place le compte dans l'OU du service et l'ajoute au groupe correspondant ;
      - genere un mot de passe aleatoire conforme a la politique du domaine ;
      - active le compte et force le changement de mot de passe a la 1re connexion ;
      - ignore les comptes deja existants (le script est re-executable sans doublon) ;
      - journalise le resultat (cree / ignore / erreur) et affiche un resume.

.PARAMETER CsvPath
    Chemin du fichier CSV. Par defaut .\utilisateurs.csv

.PARAMETER Delimiter
    Separateur du CSV. Par defaut ','  (mettre ';' pour un CSV enregistre par Excel FR).

.PARAMETER FichierMotsDePasse
    (Optionnel) Chemin d'un CSV ou ecrire les identifiants et mots de passe initiaux.
    ATTENTION : fichier sensible. A stocker dans KeePass puis supprimer apres distribution.

.EXAMPLE
    .\New-UtilisateursAD.ps1 -CsvPath .\utilisateurs.csv -WhatIf
    Simulation : montre ce qui serait cree, sans rien modifier.

.EXAMPLE
    .\New-UtilisateursAD.ps1 -CsvPath .\utilisateurs.csv

.NOTES
    A executer sur DC-01 (ou une machine avec le module RSAT ActiveDirectory),
    avec un compte autorise a creer des utilisateurs.
    Domaine cible : cedriclab.local
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$CsvPath            = ".\utilisateurs.csv",
    [string]$Delimiter          = ",",
    [string]$Domain             = "cedriclab.local",
    [string]$FichierMotsDePasse
)

# --- Prerequis -------------------------------------------------------------
Import-Module ActiveDirectory -ErrorAction Stop

if (-not (Test-Path $CsvPath)) {
    Write-Error "Fichier CSV introuvable : $CsvPath"
    return
}

# Correspondance Service -> OU et groupe (DN reels du lab cedriclab.local)
$mapServices = @{
    "Compta" = @{ OU = "OU=Compta,OU=Utilisateurs,OU=CEDRICLAB,DC=cedriclab,DC=local"; Groupe = "GRP_Compta" }
    "RH"     = @{ OU = "OU=RH,OU=Utilisateurs,OU=CEDRICLAB,DC=cedriclab,DC=local";     Groupe = "GRP_RH" }
    "IT"     = @{ OU = "OU=IT,OU=Utilisateurs,OU=CEDRICLAB,DC=cedriclab,DC=local";     Groupe = "GRP_IT" }
}

# --- Fonctions -------------------------------------------------------------
function New-MotDePasse {
    # 16 caracteres, au moins 1 majuscule, 1 minuscule, 1 chiffre, 1 special
    # (caracteres ambigus 0/O/1/l/I ecartes pour eviter les erreurs de saisie)
    $maj = "ABCDEFGHJKLMNPQRSTUVWXYZ"
    $min = "abcdefghijkmnpqrstuvwxyz"
    $num = "23456789"
    $spe = "!@#%*-_?"
    $tous = $maj + $min + $num + $spe
    $pw  = "" + $maj[(Get-Random -Maximum $maj.Length)] `
              + $min[(Get-Random -Maximum $min.Length)] `
              + $num[(Get-Random -Maximum $num.Length)] `
              + $spe[(Get-Random -Maximum $spe.Length)]
    1..12 | ForEach-Object { $pw += $tous[(Get-Random -Maximum $tous.Length)] }
    # melange final pour ne pas figer la position des 4 premiers caracteres
    return ( ($pw.ToCharArray() | Sort-Object { Get-Random }) -join '' )
}

function Remove-Accents {
    param([string]$Texte)
    $d = $Texte.Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($c in $d.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne [Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($c)
        }
    }
    return $sb.ToString()
}

# --- Traitement ------------------------------------------------------------
$lignes  = Import-Csv -Path $CsvPath -Delimiter $Delimiter -Encoding UTF8
$resume  = [ordered]@{ Crees = 0; Ignores = 0; Erreurs = 0 }
$exports = @()

foreach ($u in $lignes) {

    $prenom   = ("" + $u.Prenom).Trim()
    $nom      = ("" + $u.Nom).Trim()
    $service  = ("" + $u.Service).Trim()
    $fonction = ("" + $u.Fonction).Trim()

    if (-not $prenom -or -not $nom -or -not $service) {
        Write-Warning "Ligne incomplete ignoree (Prenom/Nom/Service obligatoires)."
        $resume.Erreurs++ ; continue
    }

    if (-not $mapServices.ContainsKey($service)) {
        Write-Warning "Service inconnu '$service' pour $prenom $nom (attendu : Compta, RH ou IT) -- ignore."
        $resume.Erreurs++ ; continue
    }

    # Identifiant : 1re lettre du prenom + nom, sans accents ni caracteres speciaux
    $sam = (Remove-Accents ("{0}{1}" -f $prenom.Substring(0,1), $nom)).ToLower() -replace '[^a-z0-9]', ''
    if ($sam.Length -gt 20) { $sam = $sam.Substring(0,20) }  # limite sAMAccountName
    $upn = "{0}@{1}" -f $sam, $Domain
    $ou  = $mapServices[$service].OU
    $grp = $mapServices[$service].Groupe

    if (Get-ADUser -Filter "sAMAccountName -eq '$sam'" -ErrorAction SilentlyContinue) {
        Write-Host "= $sam existe deja -- ignore." -ForegroundColor DarkYellow
        $resume.Ignores++ ; continue
    }

    if (-not (Get-ADOrganizationalUnit -Filter "distinguishedName -eq '$ou'" -ErrorAction SilentlyContinue)) {
        Write-Warning "OU absente : $ou -- $sam ignore."
        $resume.Erreurs++ ; continue
    }

    if ($PSCmdlet.ShouldProcess("$prenom $nom ($sam)", "Creer le compte AD et l'ajouter a $grp")) {
        try {
            $mdp = New-MotDePasse
            New-ADUser `
                -Name               "$prenom $nom" `
                -GivenName          $prenom `
                -Surname            $nom `
                -DisplayName        "$prenom $nom" `
                -SamAccountName     $sam `
                -UserPrincipalName  $upn `
                -Department         $service `
                -Title              $fonction `
                -Path               $ou `
                -AccountPassword    (ConvertTo-SecureString $mdp -AsPlainText -Force) `
                -ChangePasswordAtLogon $true `
                -Enabled            $true `
                -ErrorAction        Stop

            Add-ADGroupMember -Identity $grp -Members $sam -ErrorAction Stop

            Write-Host "+ $sam cree dans $service et ajoute a $grp." -ForegroundColor Green
            $resume.Crees++
            if ($FichierMotsDePasse) {
                $exports += [pscustomobject]@{ Identifiant = $sam; MotDePasseInitial = $mdp; Service = $service }
            }
        }
        catch {
            Write-Warning "Echec pour $sam : $($_.Exception.Message)"
            $resume.Erreurs++
        }
    }
}

# --- Export optionnel des mots de passe initiaux ---------------------------
if ($FichierMotsDePasse -and $exports.Count -gt 0) {
    $exports | Export-Csv -Path $FichierMotsDePasse -NoTypeInformation -Encoding UTF8 -Delimiter $Delimiter
    Write-Host ""
    Write-Warning "Mots de passe initiaux ecrits dans '$FichierMotsDePasse'. Fichier SENSIBLE : securise-le (KeePass) puis supprime-le."
}

# --- Resume ----------------------------------------------------------------
Write-Host ""
Write-Host ("Resume : {0} cree(s), {1} ignore(s), {2} erreur(s)." -f $resume.Crees, $resume.Ignores, $resume.Erreurs) -ForegroundColor Cyan
Write-Host "Chaque utilisateur devra changer son mot de passe a la premiere connexion." -ForegroundColor Cyan
