<#
.V2
.SYNOPSIS
  Cree les comptes Active Directory de Nova Syndicate a partir d'un fichier CSV.

.DESCRIPTION
  Pour chaque ligne du CSV (FirstName, LastName, Username, Department, Site, Role) :
   - cree le compte dans l'OU du site (OU=Users,OU=<Site>)
   - genere un mot de passe aleatoire, a changer a la premiere connexion
   - ajoute le compte au groupe GRP-<Role>
   - avec -CreateHome : cree le dossier personnel sur le serveur de fichiers,
     donne le droit Modifier a l'utilisateur seul (plus administrateurs et SYSTEM)
  Le script peut etre relance sans risque : un compte existant n'est pas recree.
  Les mots de passe generes sont ecrits dans un fichier a part (a supprimer apres remise).

.PARAMETER CsvPath
  Chemin du CSV (UTF-8).
.PARAMETER HomeBasePath
  Partage racine des dossiers personnels, utilise avec -CreateHome.
.PARAMETER CreateHome
  Cree les dossiers personnels et leurs droits NTFS (serveur de fichiers requis).

.EXAMPLE
  .\Create-ADUsers.ps1
  .\Create-ADUsers.ps1 -CreateHome -HomeBasePath "\\fs1\Users"
#>
param(
    [string]$CsvPath      = "C:\Scripts\users.csv",
    [string]$HomeBasePath = "\\fs1\Users",
    [switch]$CreateHome
)

Import-Module ActiveDirectory -ErrorAction Stop

# --- Domaine lu automatiquement ---
$Dom     = Get-ADDomain
$DomainDN = $Dom.DistinguishedName
$DnsRoot  = $Dom.DNSRoot
$NetBios  = $Dom.NetBIOSName

# --- Journal et fichier de mots de passe ---
$LogDir = "C:\Scripts\logs"
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$Stamp   = Get-Date -Format "yyyyMMdd-HHmmss"
$LogFile = Join-Path $LogDir "create-users-$Stamp.log"
$PwdFile = Join-Path $LogDir "passwords-$Stamp.csv"

function Write-Log([string]$Message, [string]$Level = "INFO") {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Level, $Message
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
    $color = switch ($Level) { "ERROR" {"Red"} "WARN" {"Yellow"} "OK" {"Green"} default {"Gray"} }
    Write-Host $line -ForegroundColor $color
}

# --- Mot de passe aleatoire de 14 caracteres (majuscule, minuscule, chiffre, symbole) ---
function New-RandomPassword {
    $sets = @("ABCDEFGHJKLMNPQRSTUVWXYZ", "abcdefghijkmnpqrstuvwxyz", "23456789", "!#%+-=?@")
    $chars = foreach ($s in $sets) { $s[(Get-Random -Maximum $s.Length)] }
    $all = ($sets -join "")
    $chars += 1..10 | ForEach-Object { $all[(Get-Random -Maximum $all.Length)] }
    -join ($chars | Sort-Object { Get-Random })
}

if (-not (Test-Path $CsvPath)) { Write-Log "CSV introuvable : $CsvPath" "ERROR"; exit 1 }
$Users = Import-Csv -Path $CsvPath -Encoding UTF8
Write-Log "Domaine $DnsRoot - $($Users.Count) ligne(s) lue(s) dans $CsvPath"
if ($CreateHome) { Write-Log "Mode dossiers personnels actif : $HomeBasePath" }

$Created = 0; $Skipped = 0; $Errors = 0

foreach ($U in $Users) {
    $Sam  = $U.Username.Trim().ToLower()
    $Full = "$($U.FirstName) $($U.LastName)"

    # OU cible selon le site
    $OU = switch ($U.Site.Trim()) {
        "Lyon"      { "OU=Users,OU=Lyon,$DomainDN" }
        "Marseille" { "OU=Users,OU=Marseille,$DomainDN" }
        "Remote"    { "OU=Users,OU=Remote,$DomainDN" }
        default     { $null }
    }
    if (-not $OU) { Write-Log "$Sam : site inconnu '$($U.Site)'. Ignore." "ERROR"; $Errors++; continue }

    $Group = "GRP-$($U.Role.Trim())"
    if (-not (Get-ADGroup -Filter "Name -eq '$Group'")) {
        Write-Log "$Sam : groupe $Group introuvable. Ignore." "ERROR"; $Errors++; continue
    }

    try {
        # --- Compte ---
        if (Get-ADUser -Filter "SamAccountName -eq '$Sam'") {
            Write-Log "$Sam existe deja, compte non recree." "WARN"; $Skipped++
        } else {
            $Pass = New-RandomPassword
            New-ADUser -Name $Full -GivenName $U.FirstName -Surname $U.LastName `
                -SamAccountName $Sam -UserPrincipalName "$Sam@$DnsRoot" -Path $OU `
                -AccountPassword (ConvertTo-SecureString $Pass -AsPlainText -Force) `
                -Enabled $true -ChangePasswordAtLogon $true `
                -Description "Departement : $($U.Department)"
            [pscustomobject]@{ Username = $Sam; Password = $Pass } |
                Export-Csv -Path $PwdFile -Append -NoTypeInformation -Encoding UTF8
            Write-Log "$Sam cree ($($U.Site), $Group)." "OK"; $Created++
        }

        # --- Groupe (idempotent) ---
        if (-not (Get-ADGroupMember -Identity $Group | Where-Object SamAccountName -eq $Sam)) {
            Add-ADGroupMember -Identity $Group -Members $Sam
            Write-Log "$Sam ajoute a $Group." "OK"
        }

        # --- Dossier personnel et droits NTFS ---
        if ($CreateHome) {
            $HomeDir = Join-Path $HomeBasePath $Sam
            # CreateDirectory fonctionne sur un chemin reseau (New-Item -Force echoue sur \\serveur\partage)
            [System.IO.Directory]::CreateDirectory($HomeDir) | Out-Null
            # Groupes locaux identifies par SID (Administrateurs S-1-5-32-544, SYSTEM S-1-5-18) : independant de la langue
            icacls $HomeDir /inheritance:r /grant "${NetBios}\${Sam}:(OI)(CI)M" "*S-1-5-32-544:(OI)(CI)F" "*S-1-5-18:(OI)(CI)F" | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "icacls a echoue sur $HomeDir" }
            Set-ADUser -Identity $Sam -HomeDirectory $HomeDir -HomeDrive "U:"
            Write-Log "$Sam : dossier $HomeDir cree, droits appliques." "OK"
        }
    } catch {
        Write-Log "$Sam : $($_.Exception.Message)" "ERROR"; $Errors++
    }
}

Write-Log "Termine : $Created cree(s), $Skipped existant(s), $Errors erreur(s)."
if (Test-Path $PwdFile) { Write-Log "Mots de passe initiaux : $PwdFile (a transmettre puis supprimer)." "WARN" }
