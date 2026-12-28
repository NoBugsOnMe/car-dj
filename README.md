# Car DJ

An iPhone app (SwiftUI, iOS 16.4+) for a self-hosted "AI DJ" in the car. Say what you want to hear; a DJ service on your
own computer picks it from your own library, and the app streams it from your own
[Navidrome](https://www.navidrome.org/) server, over the LAN or a VPN.

No addresses, logins or tokens are in this repository; they are entered on the phone.

## What it does

* **Talk.** One tap on the microphone. It stops by itself when you stop talking; tap again to send at once, swipe down to
  cancel, or hold the button while you talk. Requests are recorded with the phone's own microphone, so the music stays on
  Bluetooth A2DP; it is silent while you speak.
* **Quick answers.** What you have said goes to the DJ at the first short pause, while the microphone stays open. If nothing
  more follows, the answer is usually there a moment after your last word; if you go on, it is taken back.
* **Now playing** with large controls, colours taken from the cover, a live visualizer (bars or a wave, tap it), and the
  DJ's answer. Misheard? Tap what you meant, or go back to what was playing.
* **Mixes and audiobooks** go on where you stopped, with 15 / 30 second jumps and playback speed for spoken word.
* **Library**: albums, artists, DJ mixes, spoken word, stations, playlists, styles; search; quick picks, your last requests,
  and your own buttons.
* **Queue**: reorder, remove, play next, save as a playlist.
* **Sound**: even loudness with a peak limiter (it never distorts), silence between songs skipped. The audio session is only in
  recording mode while the microphone is open, because in that mode a car with CarPlay plays music over its phone channel.
  Settings, About shows what the car really gets ("CarPlay, 48 kHz, stereo").
* **Dead zones**: the next songs are loaded ahead, a broken stream goes on where it stopped, and everything you have heard
  stays on the phone up to a limit you choose. When home can't be reached the app says so and offers those songs.
* **Car and lock screen**: title, artist and cover, seeking, 15 / 30 second skips for long items, heart and "never again".
  Optional: two quick presses of Previous on the steering wheel open the microphone; play when the car connects.
* **CarPlay**: the app on the car's own screen. "For you" has Talk, what you left unfinished, your buttons, quick picks and your last
  requests; "Library" has albums, DJ mixes, spoken word, stations and playlists, long lists with letters at the side. Now Playing
  has a microphone, the heart and "Up next". Requests are recorded with the phone's own microphone there, too. If you like, a greeting
  is shown when the app opens in the car (Settings, In the car).
* **Siri and Shortcuts**: "Ask Car DJ for music", "Talk to Car DJ", "Resume", "Next song", "What's playing",
  "Like this song", "Continue my book in Car DJ". Links for automations: `cardj://listen`, `cardj://ask?text=…`,
  `cardj://play`, `cardj://pause`.

## How it is built

There is no Xcode project in the repository and no Mac needed: GitHub Actions (`.github/workflows/build.yml`) generates the
project from `project.yml` with XcodeGen, builds it unsigned for iOS 16.4, checks that the binary's minimum OS is 16.4
and that no newer API is used, and fake-signs it with `ldid` (`entitlements.plist`) for TrollStore.

At the same time the tests run on three simulated phones with iOS 16.4, from the smallest to the largest:

* `Tests/Unit`: reading the service's answers, the queue, the end-of-speech rule and the head start at a pause (with a
  scripted microphone, and with the real recorders), playing real sound through the loudness control, offline songs, colours.
* `Tests/UI`: a walk through every screen, upright, sideways and with very large text, against `mock/server.py`: a stand-in
  for the computer at home with invented artists, generated covers and generated music. The pictures are the artifacts
  `screenshots …` of each run.
* `mock/drive.swift` does the same on a simulated car's display, in a job of its own (`CarPlay …`). It reads the display and clicks on
  it; Xcode's tests don't run while one is connected. Only the Simulator's menu can switch it on (`mock/carplay.sh`), so a hiccup there
  doesn't fail the build.

Changes go to the branch `next` first. It builds and tests everything and publishes nothing; its app is the artifact
`CarDJ-ipa`. A push to `main` runs the same and publishes the build as the release **latest**.

`CarDJ-widget-ipa` is the same app with a microphone for the lock screen and home screen (`Widget/`). It is a package of its
own because it is untested whether every TrollStore version installs apps with extensions; the normal package has none.

iOS shows an app in the car because of the entitlement `com.apple.developer.carplay-audio` in `entitlements.plist` (TrollStore keeps
it; from the App Store or with a developer account Apple has to grant it) and opens the scene named in `Info.plist`. What an app may
show there is made of Apple's templates. For an audio app on iOS 16 those are lists, grids, tab bars, Now Playing, alerts and the voice
screen; any other one, an action sheet for example, ends the app, so the build looks for them. The app also ends with more than five
screens in a row, and when anything but a list covers Now Playing. `CarOverlay` takes care of that: Now Playing goes away while somebody
talks or a message is shown, and comes back afterwards.

To try the app in a simulator against the mock server, start `python3 mock/server.py` and enter
`http://127.0.0.1:8095`, token `mock-token`, and `http://127.0.0.1:4533`, user `listener`, password `secret`.
`POST /mock {"ahead": "wait"}` changes what the mock DJ does with a request that comes at the first pause, and
`GET /log` lists what the app has sent.

| Folder | What is in it |
|---|---|
| `CarDJ/App` | the app, requests and answers (`AppModel`), the library's start page |
| `CarDJ/Talk` | microphone, end-of-speech detection, the DJ's voice, sounds |
| `CarDJ/Audio` | player, queue, streams, loudness and spectrum, songs kept on the phone, audio session |
| `CarDJ/Net` | the DJ service, Navidrome (Subsonic API), connection state, covers |
| `CarDJ/UI`, `CarDJ/Siri` | screens; Siri and Shortcuts |
| `CarDJ/Car` | the screens in the car (CarPlay) |

## The DJ service

The app talks to it over HTTP with a bearer token. Requests (`POST /v1/command?stream=1`, words or a recording) are
answered line by line: what was understood, a first song to play at once, then the whole queue. The other calls play, browse
and search the library, correct a misheard request, go back to the previous queue, remember positions, and speak. The full
description is `API.md` next to the service. The app also works with version 1 of the service, without the library.

## Install

On the iPhone open `https://github.com/NoBugsOnMe/car-dj/releases/latest/download/CarDJ.ipa` in Safari and share the file to
TrollStore (or paste that address into TrollStore's "Install from URL"). Open Car DJ and fill in the two addresses, the
login and the token; "Connect" says what is wrong if something is.
