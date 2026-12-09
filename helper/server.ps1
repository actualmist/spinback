# Now-playing server for the OBS widget.
# Reads Spotify from Windows' own media controls (no Spotify login, no API key)
# and serves the widget at http://localhost:8974/
param([int]$Port = 8974, [switch]$NoBrowser)
$Host.UI.RawUI.WindowTitle = 'Spinback (keep open while streaming)'

Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTaskOp = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
  $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
  $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Await($op, [Type]$type) {
  $task = $asTaskOp.MakeGenericMethod($type).Invoke($null, @($op))
  $task.Wait(-1) | Out-Null
  $task.Result
}

$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime]
$MgrType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]
$mgr = Await ($MgrType::RequestAsync()) $MgrType

$AsStreamForRead = [System.IO.WindowsRuntimeStreamExtensions].GetMethod('AsStreamForRead', [Type[]]@([Windows.Storage.Streams.IInputStream]))
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:artKey = ''
$script:artBytes = $null

function Get-SpotifySession {
  foreach ($s in $mgr.GetSessions()) { if ($s.SourceAppUserModelId -match 'Spotify') { return $s } }
  return $null
}

function Get-NowPlaying {
  $s = Get-SpotifySession
  if (-not $s) { return @{ active = $false } }
  $p = Await ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
  if (-not $p -or -not $p.Title) { return @{ active = $false } }
  $info = $s.GetPlaybackInfo()
  $tl = $s.GetTimelineProperties()
  $playing = $info.PlaybackStatus -eq 'Playing'

  # Windows only refreshes the position every few seconds: extrapolate while playing.
  $pos = $tl.Position.TotalSeconds
  if ($playing) { $pos += ([DateTimeOffset]::Now - $tl.LastUpdatedTime).TotalSeconds }
  $dur = $tl.EndTime.TotalSeconds
  if ($dur -gt 0) { $pos = [Math]::Min($pos, $dur) }

  $key = "$($p.Artist)|$($p.Title)|$($p.AlbumTitle)"
  if ($key -ne $script:artKey) {
    $script:artKey = $key
    $script:artBytes = $null
    if ($p.Thumbnail) {
      try {
        $ws = Await ($p.Thumbnail.OpenReadAsync()) ([Windows.Storage.Streams.IRandomAccessStreamWithContentType])
        # PowerShell can't pick this overload for a WinRT object by itself; call it by reflection.
        $src = $AsStreamForRead.Invoke($null, @($ws))
        $ms = New-Object System.IO.MemoryStream
        $src.CopyTo($ms); $src.Dispose()
        $script:artBytes = $ms.ToArray()
      } catch { }
    }
  }

  return @{
    active   = $true
    playing  = $playing
    title    = $p.Title
    artist   = $p.Artist
    album    = $p.AlbumTitle
    position = [Math]::Round($pos, 2)
    duration = [Math]::Round($dur, 2)
    art      = if ($script:artBytes) { '/art?k=' + [Uri]::EscapeDataString($key) } else { $null }
  }
}

function Send($ctx, [byte[]]$bytes, [string]$type) {
  $r = $ctx.Response
  $r.ContentType = $type
  $r.Headers.Add('Cache-Control', 'no-store')
  $r.Headers.Add('Access-Control-Allow-Origin', '*')
  $r.ContentLength64 = $bytes.Length
  $r.OutputStream.Write($bytes, 0, $bytes.Length)
  $r.Close()
}

function Get-ImageType([byte[]]$b) {
  if ($b.Length -gt 3 -and $b[0] -eq 0x89 -and $b[1] -eq 0x50) { return 'image/png' }
  return 'image/jpeg'
}

$http = New-Object System.Net.HttpListener
$http.Prefixes.Add("http://localhost:$Port/")
try { $http.Start() } catch {
  Write-Host ""
  Write-Host "Could not start on port $Port. It is probably already running in another window." -ForegroundColor Yellow
  Write-Host "If so, you're fine: OBS will use that one. Otherwise close the other window and try again."
  Write-Host ""
  Read-Host "Press Enter to close"
  exit 1
}
Write-Host ""
Write-Host "  Spinback is running." -ForegroundColor Green
Write-Host ""
Write-Host "  OBS: add a Browser Source with this URL:  http://localhost:$Port/"
Write-Host "  Size and options are on the setup page: http://localhost:$Port/setup"
Write-Host ""
Write-Host "  Keep this window open while you stream (minimise it). Close it to stop."
if (-not $NoBrowser) { Start-Process "http://localhost:$Port/setup" }

$utf8 = New-Object System.Text.UTF8Encoding($false)

# Synced lyrics from lrclib.net (free, no key). Only asked for when the widget has lyrics turned on.
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$script:lyricsCache = @{}
function Get-Json([string]$url) {
  $wc = New-Object System.Net.WebClient
  $wc.Encoding = [System.Text.Encoding]::UTF8
  $wc.Headers.Add('User-Agent', 'spotify-obs-widget/1.0')
  try { return ($wc.DownloadString($url) | ConvertFrom-Json) } catch { return $null } finally { $wc.Dispose() }
}
function Get-Lyrics($artist, $title, $album, $duration) {
  $e = { param($s) [Uri]::EscapeDataString([string]$s) }
  $r = Get-Json ("https://lrclib.net/api/get?artist_name={0}&track_name={1}&album_name={2}&duration={3}" -f (& $e $artist), (& $e $title), (& $e $album), [int][double]$duration)
  if (-not $r -or (-not $r.syncedLyrics -and -not $r.instrumental)) {
    $list = Get-Json ("https://lrclib.net/api/search?artist_name={0}&track_name={1}" -f (& $e $artist), (& $e $title))
    $hit = @($list) | Where-Object { $_.syncedLyrics } | Select-Object -First 1
    if ($hit) { $r = $hit }
  }
  return @{ synced = if ($r) { $r.syncedLyrics } else { $null }; instrumental = [bool]($r -and $r.instrumental) }
}

while ($http.IsListening) {
  $ctx = $http.GetContext()
  try {
    switch ($ctx.Request.Url.AbsolutePath) {
      '/now' {
        try { $now = Get-NowPlaying } catch { $now = @{ active = $false } }
        $json = $now | ConvertTo-Json -Compress
        Send $ctx $utf8.GetBytes($json) 'application/json; charset=utf-8'
      }
      '/art' {
        if ($script:artBytes) { Send $ctx $script:artBytes (Get-ImageType $script:artBytes) }
        else { $ctx.Response.StatusCode = 404; $ctx.Response.Close() }
      }
      '/lyrics' {
        $qs = $ctx.Request.QueryString
        $k = "$($qs['artist'])|$($qs['title'])"
        if (-not $script:lyricsCache.ContainsKey($k)) {
          $script:lyricsCache[$k] = Get-Lyrics $qs['artist'] $qs['title'] $qs['album'] $qs['duration']
        }
        $json = $script:lyricsCache[$k] | ConvertTo-Json -Compress
        Send $ctx $utf8.GetBytes($json) 'application/json; charset=utf-8'
      }
      '/setup' {
        $html = [IO.File]::ReadAllBytes((Join-Path $root 'setup.html'))
        Send $ctx $html 'text/html; charset=utf-8'
      }
      default {
        $html = [IO.File]::ReadAllBytes((Join-Path $root 'widget.html'))
        Send $ctx $html 'text/html; charset=utf-8'
      }
    }
  } catch {
    try { $ctx.Response.StatusCode = 500; $ctx.Response.Close() } catch { }
  }
}
