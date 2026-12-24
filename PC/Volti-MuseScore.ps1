# Volti : convertit tes partitions MuseScore en PDF, et les envoie sur ton iPad.
#
#   Double-clique sur « MuseScore vers Volti.cmd » pour le lancer.
#   Il ne modifie jamais tes fichiers .mscz.
#
# Options : -Dossier <dossier des .mscz>  -Sortie <dossier des PDF>  -Lien <lien de dépôt Volti>
#           -Surveiller (reste ouvert et convertit à chaque enregistrement)  -MuseScore <chemin du .exe>
param(
    [string]$Dossier,
    [string]$Sortie,
    [string]$Lien,
    [string]$MuseScore,
    [switch]$Surveiller,
    [switch]$SansQuestion
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$reglages = Join-Path $env:APPDATA 'Volti\musescore.json'
$memoire = if (Test-Path $reglages) { Get-Content $reglages -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
$documents = [Environment]::GetFolderPath('MyDocuments')

function Demander([string]$question, [string]$defaut) {
    if ($SansQuestion) { return $defaut }
    $reponse = Read-Host "$question`n  [Entrée = $(if ($defaut) { $defaut } else { 'rien' })]"
    if ([string]::IsNullOrWhiteSpace($reponse)) { $defaut } else { $reponse.Trim().Trim('"') }
}

function TrouverMuseScore {
    $candidats = @()
    foreach ($racine in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, "$env:LOCALAPPDATA\Programs")) {
        if ($racine -and (Test-Path $racine)) {
            $candidats += Get-ChildItem $racine -Directory -Filter 'MuseScore*' -ErrorAction SilentlyContinue |
                ForEach-Object { Get-ChildItem (Join-Path $_.FullName 'bin') -Filter 'MuseScore*.exe' -ErrorAction SilentlyContinue }
        }
    }
    $candidats | Where-Object { $_.Name -match '^MuseScore(Studio)?\d*\.exe$' } | Sort-Object { $_.VersionInfo.FileVersion } -Descending | Select-Object -First 1 -ExpandProperty FullName
}

function Empreinte([byte[]]$octets) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { , $sha.ComputeHash($octets) } finally { $sha.Dispose() }
}

# Toujours le même identifiant pour un même fichier : une nouvelle version remplace l'ancienne sur l'iPad.
function Identifiant([string]$texte) {
    $o = (Empreinte ([Text.Encoding]::UTF8.GetBytes($texte)))[0..15]
    $o[6] = ($o[6] -band 0x0F) -bor 0x80
    $o[8] = ($o[8] -band 0x3F) -bor 0x80
    $h = -join ($o | ForEach-Object { $_.ToString('x2') })
    '{0}-{1}-{2}-{3}-{4}' -f $h.Substring(0, 8), $h.Substring(8, 4), $h.Substring(12, 4), $h.Substring(16, 4), $h.Substring(20)
}

function Appeler([string]$methode, [string]$chemin, $corps) {
    $p = @{ Uri = "$serveur$chemin"; Method = $methode; Headers = @{ Authorization = "Bearer $cle" }; UseBasicParsing = $true }
    if ($corps -is [byte[]]) { $p.Body = $corps; $p.ContentType = 'application/octet-stream'; $p.TimeoutSec = 300 }
    elseif ($null -ne $corps) { $p.Body = [Text.Encoding]::UTF8.GetBytes(($corps | ConvertTo-Json -Depth 8 -Compress)); $p.ContentType = 'application/json' }
    Invoke-RestMethod @p
}

function Envoyer([IO.FileInfo]$pdf, [string]$relatif) {
    $octets = [IO.File]::ReadAllBytes($pdf.FullName)
    $hash = -join ((Empreinte $octets) | ForEach-Object { $_.ToString('x2') })
    $manque = (Appeler 'Post' '/v1/files/missing' @{ hashes = @($hash) }).missing
    if (@($manque).Count -gt 0) {
        $taille = 20MB
        $morceaux = [Math]::Max(1, [Math]::Ceiling($octets.Length / $taille))
        for ($n = 0; $n -lt $morceaux; $n++) {
            $debut = $n * $taille
            $longueur = [Math]::Min($taille, $octets.Length - $debut)
            $part = New-Object byte[] $longueur
            [Array]::Copy($octets, $debut, $part, 0, $longueur)
            Appeler 'Put' "/v1/files/$hash/${n}?parts=$morceaux" $part | Out-Null
        }
    }
    $id = Identifiant ('musescore:' + $relatif.ToLowerInvariant())
    $titre = [IO.Path]::GetFileNameWithoutExtension($relatif)
    (Appeler 'Put' "/v1/scores/$id" @{ title = $titre; composer = ''; file = @{ hash = $hash; ext = 'pdf'; size = $octets.Length } }).state
}

function Passer {
    $faits = 0
    $racine = (Get-Item -LiteralPath $Dossier).FullName.TrimEnd('\')
    foreach ($source in Get-ChildItem -LiteralPath $racine -Recurse -File -Filter '*.mscz') {
        $relatif = $source.FullName.Substring($racine.Length + 1)
        # Les copies de secours de MuseScore ne sont pas des partitions.
        if ($relatif -match '(^|\\)\.mscbackup\\') { continue }
        $pdf = Join-Path $Sortie ([IO.Path]::ChangeExtension($relatif, '.pdf'))
        $aJour = (Test-Path -LiteralPath $pdf) -and ((Get-Item -LiteralPath $pdf).LastWriteTimeUtc -ge $source.LastWriteTimeUtc)
        $envoi = "$pdf.envoye"
        if (-not $aJour) {
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($pdf)) | Out-Null
            $provisoire = "$pdf.tmp.pdf"
            Remove-Item -LiteralPath $provisoire -ErrorAction SilentlyContinue
            $p = Start-Process -FilePath $MuseScore -ArgumentList @('-o', "`"$provisoire`"", "`"$($source.FullName)`"") -PassThru -WindowStyle Hidden
            if (-not $p.WaitForExit(120000)) { $p.Kill(); Write-Host "  [!] $relatif : MuseScore ne répond pas" -ForegroundColor Red; continue }
            if (-not (Test-Path -LiteralPath $provisoire)) { Write-Host "  [!] $relatif : conversion impossible" -ForegroundColor Red; continue }
            Move-Item -LiteralPath $provisoire -Destination $pdf -Force
            Remove-Item -LiteralPath $envoi -Force -ErrorAction SilentlyContinue
            Write-Host "  [ok] $relatif" -ForegroundColor Green
            $faits++
        }
        if ($serveur -and -not (Test-Path -LiteralPath $envoi)) {
            try {
                $etat = Envoyer (Get-Item -LiteralPath $pdf) $relatif
                Set-Content -LiteralPath $envoi '' -Encoding ASCII
                (Get-Item -LiteralPath $envoi).Attributes = 'Hidden'
                $texte = @{ ajoutee = 'ajoutée sur ton iPad'; remplacee = 'mise à jour sur ton iPad, annotations gardées'; identique = 'déjà à jour' }[$etat]
                Write-Host "       $texte" -ForegroundColor DarkGray
            } catch {
                Write-Host "  [!] envoi impossible : $($_.Exception.Message)" -ForegroundColor Red
            }
        }
    }
    $faits
}

Write-Host "`nMuseScore vers Volti`n" -ForegroundColor Cyan

if (-not $MuseScore) { $MuseScore = TrouverMuseScore }
if (-not $MuseScore -or -not (Test-Path $MuseScore)) { $MuseScore = Demander 'MuseScore est introuvable. Colle le chemin de MuseScore4.exe' '' }
if (-not $MuseScore -or -not (Test-Path $MuseScore)) { Write-Host 'Installe MuseScore Studio, puis relance ce script.' -ForegroundColor Red; exit 1 }

if (-not $Dossier) {
    $defaut = if ($memoire.dossier) { $memoire.dossier } else {
        @("$documents\MuseScore4\Scores", "$documents\MuseScore4\Partitions", "$documents\MuseScore3\Scores", $documents) | Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    $Dossier = Demander 'Où sont tes partitions MuseScore ?' $defaut
}
if (-not (Test-Path -LiteralPath $Dossier)) { Write-Host "Ce dossier n'existe pas : $Dossier" -ForegroundColor Red; exit 1 }
if (-not $Sortie) { $Sortie = Demander 'Où ranger les PDF ?' $(if ($memoire.sortie) { $memoire.sortie } else { "$documents\Volti PDF" }) }
if (-not $Lien) { $Lien = Demander "Lien de dépôt Volti, pour envoyer tout seul sur l'iPad (Réglages, Synchronisation) ?" $(if ($memoire.lien) { $memoire.lien } else { '' }) }

$serveur = $null
$cle = $null
if ($Lien) {
    if ($Lien -notmatch '^(https?://[^/#]+)/?#cle=([0-9a-f]{16,200})$') { Write-Host "Ce lien n'est pas un lien de dépôt Volti." -ForegroundColor Red; exit 1 }
    $serveur = $Matches[1]
    $cle = $Matches[2]
}

New-Item -ItemType Directory -Force $Sortie, (Split-Path $reglages) | Out-Null
@{ dossier = $Dossier; sortie = $Sortie; lien = $Lien } | ConvertTo-Json | Set-Content $reglages -Encoding UTF8

$n = Passer
Write-Host "`n$n partition(s) convertie(s). PDF dans : $Sortie"
if (-not $serveur) { Write-Host "Pour les mettre sur l'iPad : Volti, bouton +, « Depuis un ordinateur »." }
if ($Surveiller) {
    Write-Host "Je surveille le dossier. Ferme cette fenêtre pour arrêter.`n"
    while ($true) { Start-Sleep -Seconds 15; Passer | Out-Null }
}
