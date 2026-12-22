# Car DJ

An iPhone app (SwiftUI, iOS 16.4+) for a self-hosted "AI DJ": ask for music by voice, by Siri
("DJ in Car DJ") or by typing; a DJ service on your own computer picks a mix from your own library and the
app streams it from your own [Navidrome](https://www.navidrome.org/) server, over the LAN or a VPN.

* Streams 256 kbps AAC from Navidrome (Subsonic API) with AVQueuePlayer, in the background.
* Now-playing info and remote commands, so a car's screen shows the song and steering-wheel buttons work.
* Mic button: records with the phone's own mic while the music keeps playing over Bluetooth (A2DP),
  lowered while you speak.
* Siri App Shortcut "DJ in Car DJ" asks "What do you want to hear?" and sends the answer to the DJ.
* Downloads the next few songs ahead for dead zones.
* Server addresses and login in Settings; the password and the DJ token are kept in the Keychain.

No addresses, logins or tokens are in this repository; they are entered on the phone.

## Build

There is no Xcode project in the repository: GitHub Actions (`.github/workflows/build.yml`, macOS runner)
generates it from `project.yml` with XcodeGen, builds unsigned for iOS 16.4, checks that the binary's
minimum OS is 16.4 and that no newer API is used, fake-signs it with `ldid` (`entitlements.plist`), and
uploads **CarDJ.ipa** as a build artifact for TrollStore.

## DJ service API

`POST /v1/command?stream=1` (JSON `text` or multipart `audio`, plus `session`, `now_playing`) streams
NDJSON: `{"event":"first","id"}` then `{"event":"result","ids","replace","summary"}`. Also `/v1/played`,
`/v1/more`, `/v1/warm`, `/v1/health`. Bearer token auth.

## Install

Every push to `main` publishes the build as the release **latest**: on the iPhone, open
`https://github.com/NoBugsOnMe/car-dj/releases/latest/download/CarDJ.ipa` in Safari, then share the file to
TrollStore (or paste that URL into TrollStore's "Install from URL"). Open Car DJ, fill in Settings, tap
"Test connection".
