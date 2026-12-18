<!-- SPDX-FileCopyrightText: AIGENERATED/GitHub Copilot -->
<!-- SPDX-License-Identifier: LicenseRef-OpAiGenerated -->

# Spotify now playing for Irssi

[spotify.pl](./spotify.pl) reads your own Spotify playback directly from
`GET https://api.spotify.com/v1/me/player/currently-playing`.
It uses OAuth Authorization Code with PKCE and requests only
`user-read-currently-playing`. No client secret is needed.

Announcements retain the old `/me np: artist - track` format, ASCII lowercase,
and removal of `#-%&$*+<>()`. JSON Unicode is preserved and IRC control
characters are replaced with spaces. Multiple artists are comma-separated.
Paused playback, HTTP 204 (no playback), ads, episodes, and unavailable items
produce only a local notice, never an announcement. There is no history fallback.

## Dependencies and installation

Use the Perl runtime linked to your Irssi installation. It needs
`LWP::UserAgent`, `LWP::Protocol::https`, `JSON::PP`, `URI`, `Digest::SHA`,
and `MIME::Base64`, plus standard Perl modules.

On Debian/Ubuntu, the non-core dependencies can be installed with:

```sh
sudo apt install libwww-perl liblwp-protocol-https-perl liburi-perl
```

Alternatively, install missing modules with that runtime's CPAN:

```sh
cpan LWP::UserAgent LWP::Protocol::https JSON::PP URI Digest::SHA MIME::Base64
```

Copy [spotify.pl](./spotify.pl) into `~/.irssi/scripts/spotify.pl`.
Unload any other script providing `/np` before loading this one:

```text
/script unload listenb
/script unload lastfm
/load perl
/script load spotify.pl
```

Use `/script load`, not `/load spotify`: the latter tries to load a compiled
Irssi module. If either old script is not loaded, skip its unload command.
The ListenBrainz repository and script are not modified by this version.

## Authorize your Spotify account

1. Create an app in the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard).
   Select Web API and register this **exact** redirect URI:
   `http://127.0.0.1:8888/callback`.
2. Copy the app's **Client ID**, not its client secret. For development-mode
   apps, ensure your Spotify account is allowed to use the app. Spotify's
   current access rules and account requirements still apply; a valid token
   alone does not bypass them.
3. In Irssi, run `/spotify auth <client_id>`.
4. Open the printed authorization URL in your browser and approve access.
5. Spotify redirects to the loopback address. This script intentionally runs
   **no HTTP listener**, so a browser connection error is expected. Copy the
   full URL from the address bar, including `code` and `state`.
6. Within ten minutes, in the same loaded Irssi script, run
   `/spotify callback <full_url>`. Do not put quotes around the URL.
7. Start music in Spotify, then use `/np`, or `/nplink` to include the song's Spotify link.

The browser can be on a different computer from Irssi: only the copied redirect
URL is needed. Do not share that URL or paste it into an IRC message. It contains
a short-lived authorization code. Use an Irssi status window for setup and be
aware that commands can remain in input history or logs; protect those too.
The verifier and state stay in memory, so unloading/restarting during setup
requires a new `/spotify auth` invocation. A callback is consumed once.

### `redirect_uri: Unsafe`

If the browser URL contains `redirect_uri=httpAFF127...` instead of
`redirect_uri=http%3A%2F%2F127...`, Irssi consumed the URL's percent escapes
as color codes. Version 1.0.1 escapes literal percent signs when printing.
Copy the updated script into your Irssi scripts directory, then run:

```text
/script unload spotify
/script load spotify.pl
/spotify auth <client_id>
```

Use the newly printed URL, not the old one. Keep the registered redirect URI
as `http://127.0.0.1:8888/callback`; no HTTPS callback server is needed.

Tokens are stored in `spotify/tokens.json` under Irssi's configuration directory
(normally `~/.irssi/spotify/tokens.json`), **not in this repository**.
The directory must be owner-only (0700), and the token file is saved atomically
with owner-only permissions (0600). Symlinked token files/directories are refused
when loading. Tokens are never printed. Keep this directory out of source
control and protect backups.

Access tokens refresh automatically 30 seconds before expiry, or once after
an HTTP 401. Rotated refresh tokens are saved; when Spotify omits a new refresh
token, the previous one is retained. Revoked/expired refresh tokens require
reauthorization. Temporary HTTP failures keep saved credentials. If saving a
rotated token fails, an error is printed; reauthorize before restarting Irssi.

`/spotify logout` stops polling and deletes local credentials. To invalidate
credentials already copied elsewhere, remove the app from your
[Spotify account's app access](https://www.spotify.com/account/apps/).

## Automatic announcements

```text
/spotify channel add #music
/spotify start
/spotify timeout 120
/spotify channel list
/spotify channel del #music
/spotify stop
```

The first poll occurs after the interval; `/np` announces immediately.
Polling suppresses duplicate formatted songs and resets its cache on a new
session or when playback pauses/stops, so a resumed song can be announced again.
Without configured channels, it uses the active window. Otherwise it announces
to each matching joined channel (including matches on multiple networks).
It never falls back to the active window when configured channels are unjoined.

Changing the timeout replaces an active timer. `/spotify timeout 0` disables
the timer; `/spotify start` needs no username because OAuth identifies you.
`/spotify stop` retains authorization.

Optional HTTP proxy, used for both HTTPS OAuth and playback requests:

```text
/spotify proxy proxy.example.org 8080
/spotify proxy off
```

Channels, interval and proxy are Irssi settings (`spotify_channels`,
`spotify_interval`, `spotify_proxy`), so `/set` changes them too. Run `/save`
to keep them after a restart. An invalid `spotify_proxy` blocks requests
instead of connecting directly.

Use `/spotify help` for commands. Requests are synchronous, like the original
script; each request can pause Irssi for up to its 15-second timeout.
HTTP 429 honors Spotify's `Retry-After` header without sleeping in Irssi.
HTTP and malformed-response errors are printed locally. For HTTP 403, check
app access, the account's eligibility, and granted scopes.

## Tests

With the dependencies installed:

```sh
prove -v t/spotify.t
```

The tests mock Irssi and Spotify and store only fake tokens in a temporary
directory. No Spotify account, network access, or Irssi installation is needed.

## API references

- [Currently playing](https://developer.spotify.com/documentation/web-api/reference/get-the-users-currently-playing-track)
- [OAuth PKCE](https://developer.spotify.com/documentation/web-api/tutorials/code-pkce-flow)
- [Token refresh](https://developer.spotify.com/documentation/web-api/tutorials/refreshing-tokens)
- [Redirect URIs](https://developer.spotify.com/documentation/web-api/concepts/redirect_uri)
