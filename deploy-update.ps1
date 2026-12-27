param(
    [string]$Notes = "Actualización de Cerca App",
    [string]$ServerHost = "hander@192.168.1.50",
    [string]$RemoteDir = "/opt/cerca-server/public/releases",
    [string]$GitHubRepo = "handerg/Cerca-APP"
)

$ErrorActionPreference = "Stop"
$env:Path = "$env:USERPROFILE\.shorebird\bin;$env:Path"
$ghCmd = "$env:USERPROFILE\.gemini\config\plugins\github\skills\github\scripts\gh.cmd"

# 1. Leer version: X.Y.Z+N de pubspec.yaml
$pubspec = Get-Content -Path "pubspec.yaml" -Raw
if ($pubspec -notmatch "version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)") {
    Write-Error "No se pudo leer la versión desde pubspec.yaml (formato esperado: version: 1.0.1+2)"
    exit 1
}
$versionName = $Matches[1]
$versionCode = [int]$Matches[2]
$tag = "v$versionName"

Write-Host "==> Compilando APK release optimizado con Shorebird v$versionName (+$versionCode)..." -ForegroundColor Cyan
shorebird release android --artifact apk --no-confirm
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$apkPath = "build\app\outputs\flutter-apk\app-release.apk"
if (-not (Test-Path $apkPath)) {
    Write-Error "No se encontró el APK compilado en $apkPath"
    exit 1
}

$releasesDir = "server\public\releases"
New-Item -ItemType Directory -Force -Path $releasesDir | Out-Null
$namedApk = Join-Path (Resolve-Path $releasesDir).Path "cerca-latest.apk"

# Empaquetar APK ligero solo arm64-v8a (~20 MB en vez de 54 MB) manteniendo Shorebird
$sdk = "$env:LOCALAPPDATA\Android\Sdk"
$bt = Get-ChildItem "$sdk\build-tools" -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
$keystore = "$env:USERPROFILE\.android\debug.keystore"
if ($bt -and (Test-Path $keystore)) {
    Write-Host "==> Optimizando APK a arm64-v8a ligero..." -ForegroundColor Cyan
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $tmpUnsigned = Join-Path (Resolve-Path $releasesDir).Path "cerca-arm64-unsigned.apk"
    $tmpAligned = Join-Path (Resolve-Path $releasesDir).Path "cerca-arm64-aligned.apk"
    Remove-Item $tmpUnsigned,$tmpAligned -Force -ErrorAction SilentlyContinue
    Copy-Item $apkPath $tmpUnsigned -Force
    $zip = [System.IO.Compression.ZipFile]::Open($tmpUnsigned, [System.IO.Compression.ZipArchiveMode]::Update)
    $toRemove = @($zip.Entries | Where-Object {
        $_.FullName -like "lib/armeabi-v7a/*" -or
        $_.FullName -like "lib/x86_64/*" -or
        $_.FullName -like "lib/x86/*" -or
        $_.FullName -like "META-INF/*.SF" -or
        $_.FullName -like "META-INF/*.RSA" -or
        $_.FullName -like "META-INF/*.DSA" -or
        $_.FullName -like "META-INF/MANIFEST.MF"
    })
    foreach ($e in $toRemove) { $e.Delete() }
    $zip.Dispose()
    & (Join-Path $bt.FullName "zipalign.exe") -f -p 4 $tmpUnsigned $tmpAligned
    & (Join-Path $bt.FullName "apksigner.bat") sign --ks $keystore --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey --out $namedApk $tmpAligned
    Remove-Item $tmpUnsigned,$tmpAligned -Force -ErrorAction SilentlyContinue
} else {
    Copy-Item $apkPath $namedApk -Force
}
$apkSize = (Get-Item $namedApk).Length

# 2. Subir APK a GitHub Releases (CDN rápido) si gh está disponible
$downloadUrl = ""
if (Test-Path $ghCmd) {
    Write-Host "==> Publicando $tag en GitHub Releases ($GitHubRepo)..." -ForegroundColor Cyan
    & $ghCmd release create $tag $namedApk -R $GitHubRepo --title "Cerca $tag" --notes $Notes --latest
    if ($LASTEXITCODE -ne 0) {
        & $ghCmd release upload $tag $namedApk -R $GitHubRepo --clobber
    }
    if ($LASTEXITCODE -eq 0) {
        $downloadUrl = "https://github.com/$GitHubRepo/releases/latest/download/cerca-latest.apk"
    }
}

# 3. Generar version.json sin BOM
$versionObj = [ordered]@{
    versionName = $versionName
    versionCode = $versionCode
    notes       = $Notes
    apkSize     = $apkSize
    updatedAt   = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
}
if ($downloadUrl -ne "") {
    $versionObj["downloadUrl"] = $downloadUrl
}
$versionJsonPath = Join-Path (Resolve-Path $releasesDir) "version.json"
$jsonText = $versionObj | ConvertTo-Json
[System.IO.File]::WriteAllText($versionJsonPath, $jsonText, [System.Text.UTF8Encoding]::new($false))

# 4. Subir version.json (y APK local solo si no se usó GitHub Releases)
Write-Host "==> Actualizando version.json en $ServerHost`:$RemoteDir..." -ForegroundColor Cyan
if ($downloadUrl -eq "") {
    scp -o BatchMode=yes $namedApk "$ServerHost`:$RemoteDir/cerca-latest.apk"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
scp -o BatchMode=yes $versionJsonPath "$ServerHost`:$RemoteDir/version.json"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "==> Publicado v$versionName (+$versionCode) correctamente." -ForegroundColor Green
