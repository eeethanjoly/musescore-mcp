# Essai du script MuseScore sur un vrai Windows : faux MuseScore, vrai serveur local.
param([string]$Serveur, [string]$Cle)
$ErrorActionPreference = 'Stop'
$base = Join-Path $env:TEMP ("volti-" + [guid]::NewGuid())
$src = "$base\Mes partitions"; $pdf = "$base\PDF"
New-Item -ItemType Directory -Force "$src\Été", "$src\.mscbackup" | Out-Null
$env:APPDATA = "$base\reglages"
# Le faux MuseScore écrit un petit PDF qui dépend du contenu de la partition.
Add-Type -OutputType ConsoleApplication -OutputAssembly "$base\MuseScore4.exe" -TypeDefinition @'
using System.IO;
public class P { public static int Main(string[] a) { File.WriteAllText(a[1], "%PDF-1.4 " + File.ReadAllText(a[2])); return 0; } }
'@
Set-Content -LiteralPath "$src\Valse [v2].mscz" 'un'
Set-Content -LiteralPath "$src\Été\Prélude n° 1.mscz" 'deux'
Set-Content -LiteralPath "$src\.mscbackup\.Valse.mscz" 'secours'
function Lancer { & "$PSScriptRoot\Volti-MuseScore.ps1" -Dossier $src -Sortie $pdf -Lien "$Serveur/#cle=$Cle" -MuseScore "$base\MuseScore4.exe" -SansQuestion 6>&1 | Out-String }
function Verifier($ok, $quoi) { if ($ok) { "ok  $quoi" } else { throw "RATÉ  $quoi" } }
function Fiches { @((Invoke-RestMethod "$Serveur/v1/changes?since=0" -Headers @{ Authorization = "Bearer $Cle" }).changes | Where-Object { $_.id -like 'score/*' }) }

$un = Lancer; $un
Verifier (Test-Path -LiteralPath "$pdf\Valse [v2].pdf") 'nom avec crochets'
Verifier (Test-Path -LiteralPath "$pdf\Été\Prélude n° 1.pdf") 'nom accentué, dans un sous-dossier'
Verifier ($un -match '2 partition') 'deux partitions, sans la copie de secours'
Verifier ((Fiches).Count -eq 2) 'deux fiches sur le serveur'
$deux = Lancer
Verifier ($deux -match '0 partition') 'rien à refaire la deuxième fois'
Start-Sleep -Seconds 2
Set-Content -LiteralPath "$src\Valse [v2].mscz" 'un, corrigé'
$trois = Lancer; $trois
Verifier ($trois -match 'annotations gardées') 'une correction remplace le PDF'
Verifier ((Fiches).Count -eq 2) 'toujours deux fiches'
