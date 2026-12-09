# Spinback

A now-playing overlay for OBS. A record slides out of the album sleeve when a song starts and spins while it plays, with synced lyrics if you want them.

**Set it up and customise it at [actualmist.github.io/spinback](https://actualmist.github.io/spinback/).**

- Works with the Spotify desktop app on Windows 10 and 11
- No Spotify login, no API keys, nothing installed
- One-click **Add to OBS** through OBS's WebSocket server

## How it works

`helper/server.ps1` is a small PowerShell script that reads the current song from Windows' own media controls (the same source as the volume flyout) and serves the overlay at `http://localhost:8974/`. OBS shows that page as a Browser source. Every setting on the website becomes part of that URL.

Synced lyrics come from [lrclib.net](https://lrclib.net) and are only looked up when turned on.

## Building

`build.ps1` copies the page and overlay into place and builds `Spinback.zip`.

Not affiliated with Spotify.
