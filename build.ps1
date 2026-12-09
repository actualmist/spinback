# Builds the GitHub Pages copy and Spinback.zip from the sources.
#   index.html          the site, and also the helper's local setup page
#   helper/widget.html  the overlay (copied to the site root for the live preview)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path

Copy-Item "$root\index.html" "$root\helper\setup.html" -Force
Copy-Item "$root\helper\widget.html" "$root\widget.html" -Force

$stage = Join-Path ([IO.Path]::GetTempPath()) ("spinback-" + [guid]::NewGuid())
New-Item -ItemType Directory "$stage\Spinback" | Out-Null
'start.bat', 'server.ps1', 'widget.html', 'setup.html', 'README.txt' | ForEach-Object { Copy-Item "$root\helper\$_" "$stage\Spinback\" }
Compress-Archive -Path "$stage\Spinback" -DestinationPath "$root\Spinback.zip" -Force
Remove-Item $stage -Recurse -Force
"Built Spinback.zip ({0:N1} KB)" -f ((Get-Item "$root\Spinback.zip").Length / 1KB)
