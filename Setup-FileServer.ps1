<#
.SYNOPSIS
  Prepare le serveur de fichiers fs1 de Nova Syndicate.

.DESCRIPTION
  A lancer sur fs1 (membre du domaine) en administrateur du domaine.
   1. Initialise le disque de donnees vide et le formate en NTFS (volume "Data").
   2. Cree l'arborescence : Shares\Users et Shares\Services\<Admin, Logistics, Sales, IT, Executive>.
   3. Applique les droits NTFS par groupe (heritage coupe) :
        - GRP-Admin      : controle total partout
        - GRP-<service>  : Modifier sur son dossier de service
        - GRP-Executive  : lecture seule sur tous les dossiers de service
        - Domain Users   : liste du dossier racine seulement
   4. Cree les partages "Users" et "Services" (enumeration basee sur l'acces :
      chacun ne voit que les dossiers auxquels il a droit).
   5. Active les versions precedentes (copies instantanees) sur le volume, 12h00 et 19h00.
  Le script peut etre relance sans risque.

.PARAMETER DriveLetter
  Lettre du volume de donnees (par defaut E ; D est souvent prise par le lecteur CD/DVD).
.PARAMETER Domain
  Nom NetBIOS du domaine.
.PARAMETER ShadowSize
  Espace reserve aux versions precedentes.
#>
param(
    [string]$DriveLetter = "E",
    [string]$Domain      = "NOVASYNDICATE",
    [string]$ShadowSize  = "4GB"
)

$ErrorActionPreference = "Stop"
function Step([string]$m) { Write-Host "[fs1] $m" -ForegroundColor Cyan }

# --- Identites independantes de la langue (SID bien connus) ---
# Administrateurs locaux S-1-5-32-544, SYSTEM S-1-5-18, et SID du domaine -512 (Admins) / -513 (Utilisateurs)
$domSid  = ([System.Security.Principal.NTAccount]"$Domain\GRP-Admin").Translate([System.Security.Principal.SecurityIdentifier]).AccountDomainSid.Value
function SidName([string]$sid) { (New-Object System.Security.Principal.SecurityIdentifier($sid)).Translate([System.Security.Principal.NTAccount]).Value }
$nameDomAdmins = SidName "$domSid-512"
$nameDomUsers  = SidName "$domSid-513"
function Run-Icacls { icacls @args | Out-Null; if ($LASTEXITCODE -ne 0) { throw "icacls a echoue : $($args -join ' ')" } }

# --- 1. Disque de donnees ---
Step "Disque de donnees"
$disk = Get-Disk | Where-Object PartitionStyle -eq 'RAW' | Select-Object -First 1
if ($disk) {
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT
    New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter $DriveLetter |
        Format-Volume -FileSystem NTFS -NewFileSystemLabel "Data" -Confirm:$false | Out-Null
    Write-Host "  Disque initialise : volume ${DriveLetter}: (Data)"
} elseif (Test-Path "${DriveLetter}:\") {
    Write-Host "  Aucun disque vierge : volume ${DriveLetter}: deja present, conserve."
} else {
    throw "Aucun disque vierge et ${DriveLetter}: absent. Ajoutez le disque de donnees ou changez -DriveLetter."
}

# --- 2. Arborescence ---
Step "Arborescence"
$Base  = "${DriveLetter}:\Shares"
$Roles = "Admin","Logistics","Sales","IT","Executive"
New-Item -ItemType Directory -Force -Path "$Base\Users" | Out-Null
foreach ($r in $Roles) { New-Item -ItemType Directory -Force -Path "$Base\Services\$r" | Out-Null }

# --- 3. Droits NTFS ---
Step "Droits NTFS"
$adm = "*S-1-5-32-544:(OI)(CI)F"
$sys = "*S-1-5-18:(OI)(CI)F"

# Racines : seuls les administrateurs ont le controle, Domain Users peut lister ce dossier (lui seul)
foreach ($root in "$Base\Users","$Base\Services") {
    Run-Icacls $root /inheritance:r /grant $adm $sys "*$domSid-513:(RX)"
}

# Dossiers de service
foreach ($r in $Roles) {
    $path  = "$Base\Services\$r"
    $grants = @($adm, $sys, "${Domain}\GRP-Admin:(OI)(CI)F", "${Domain}\GRP-${r}:(OI)(CI)M")
    if ($r -ne "Executive") { $grants += "${Domain}\GRP-Executive:(OI)(CI)RX" }
    Run-Icacls $path /inheritance:r /grant @grants
    Write-Host "  $r : GRP-$r Modifier, GRP-Admin Controle total" $(if ($r -ne "Executive") { ", GRP-Executive Lecture" })
}

# --- 4. Partages ---
Step "Partages SMB"
foreach ($s in @(@{N="Users";P="$Base\Users"}, @{N="Services";P="$Base\Services"})) {
    if (-not (Get-SmbShare -Name $s.N -ErrorAction SilentlyContinue)) {
        New-SmbShare -Name $s.N -Path $s.P -FolderEnumerationMode AccessBased `
            -FullAccess $nameDomAdmins -ChangeAccess $nameDomUsers -ErrorAction Stop | Out-Null
        if (-not (Get-SmbShare -Name $s.N -ErrorAction SilentlyContinue)) { throw "Partage $($s.N) non cree." }
        Write-Host "  Partage \\$env:COMPUTERNAME\$($s.N) cree."
    } else {
        Write-Host "  Partage $($s.N) deja present."
    }
}

# --- 5. Versions precedentes (copies instantanees) ---
Step "Versions precedentes"
vssadmin Add ShadowStorage /For=${DriveLetter}: /On=${DriveLetter}: /MaxSize=$ShadowSize 2>&1 | Out-Null
vssadmin Create Shadow /For=${DriveLetter}: | Out-Null
foreach ($t in @(@{N="VSS-Data-12h";H="12:00"}, @{N="VSS-Data-19h";H="19:00"})) {
    schtasks /Create /TN $t.N /TR "vssadmin create shadow /for=${DriveLetter}:" /SC DAILY /ST $t.H /RU SYSTEM /F | Out-Null
}
Write-Host "  Copie instantanee creee ; planification 12:00 et 19:00."

Step "Termine"
Get-SmbShare -Name Users,Services | Select-Object Name, Path, FolderEnumerationMode | Format-Table -AutoSize
