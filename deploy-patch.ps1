$ErrorActionPreference = "Stop"
$env:Path = "$env:USERPROFILE\.shorebird\bin;$env:Path"

Write-Host "==> Publicando parche OTA (Shorebird) para Android..." -ForegroundColor Cyan
shorebird patch --platforms=android --release-version=latest --track=stable --no-confirm
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "==> Parche OTA publicado. Los teléfonos descargarán ~1-3 MB en segundo plano al abrir la app." -ForegroundColor Green
