"""A stand-in for the PC at home, for the UI tests and for trying the app in the simulator: the DJ service's API
(port 8095) and the few Navidrome calls the app makes (port 4533). Everything is made up: artists, songs, covers and the
music itself. Only Python's standard library; macOS's afconvert turns the generated sound into AAC.

    python3 mock/server.py            user "listener", password "secret", token "mock-token"
"""
import array
import hashlib
import json
import math
import os
import random
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import wave
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

TOKEN, USER, PASSWORD = "mock-token", "listener", "secret"
WORK = os.path.join(tempfile.gettempdir(), "cardj-mock")

ALBUMS = [  # title, artist, year, songs
    ("Harbour Lights", "Neon Harbour", 2019, ["Slow Tide", "Harbour Lights", "Copper Sky", "Paper Boats", "Night Ferry"]),
    ("Low Orbit", "Kilo Tango", 2004, ["Low Orbit", "Signal Lost", "Sunday Satellite", "Weightless"]),
    ("Velvet Arcade", "Mira Solvang", 1998, ["Velvet Arcade", "Coin-Op Heart", "After Closing", "Glass Elevator"]),
    ("Northbound", "The Paper Lanterns", 1987, ["Northbound", "Postcards from Nowhere", "Last Exit", "Motel Radio"]),
    ("Desert Radio", "Osei & the Meridian", 1974, ["Desert Radio", "Brass in the Rain", "Saturday's Child", "Long Way Down"]),
    ("Blue Hours", "Ilse Marlowe Trio", 1962, ["Blue Hours", "Rainy Window", "One More Coffee", "Stairwell"]),
    ("Pulse Theory", "Vector Nine", 2011, ["Pulse Theory", "Overdrive", "Red Shift", "Terminal Velocity"]),
    ("Quiet Machines", "Halcyon Drift", 2016, ["Quiet Machines", "Moss", "Thin Air", "Lantern Room"]),
]
MIXES = [("Midnight Express 12", "DJ Corvo", 4380), ("Trance Continental", "DJ Corvo", 5100), ("Sunset Terrace, Volume 3", "Lena Vox", 3720),
         ("Warehouse Sessions 07", "Tomo K", 6540), ("Rainy Sunday Mix", "Lena Vox", 3300), ("Coastline Drive", "Nils Arden", 4020)]
BOOKS = [("The Cartographer's Daughter", "Read by Edwin Hale", 9), ("A Short History of Lighthouses", "M. T. Ashdown", 6),
         ("Letters to a Young Engineer", "Rosa Whitlock", 5), ("Talks on Patience", "Anselm Grey", 12)]
STATIONS = ["Chilled Valley", "Late Lounge", "Forest Psy", "Prank Call Hour"]
PLAYLISTS = [("Road Trip", 42), ("Sunday Morning", 18), ("Workout", 31)]
GENRES = ["Trance", "Rock", "House", "Hip Hop", "Trip Hop", "Reggae", "Jazz", "Ambient", "Drum & Bass", "Synth-pop", "Soul", "Funk", "Downtempo",
          "Classical", "Folk", "Techno", "Dub", "Blues"]

SONGS, ITEMS, IN = {}, {}, {}
MORE = {}               # albums for a list as long as a real one, see MODE


def sid(*parts):
    return hashlib.md5("|".join(map(str, parts)).encode()).hexdigest()[:20]


def add(kind, title, subtitle, tracks, cover=None, to=ITEMS, **more):
    key = sid(kind, title)
    to[kind, key] = {"kind": kind, "key": key, "title": title, "subtitle": subtitle, "cover": cover or (tracks[0] if tracks else None),
                        "count": len(tracks), "duration": sum(SONGS[t]["duration"] for t in tracks), **more}
    IN[kind, key] = tracks
    return key


def build():
    rng = random.Random(7)
    by_artist = {}
    for album, artist, year, names in ALBUMS:
        cover, ids = sid("cover", album), []
        for n in names:
            i = sid(artist, n)
            SONGS[i] = {"id": i, "title": n, "artist": artist, "album": album, "duration": rng.randint(172, 412), "year": year, "cover": cover,
                        "kind": "song", "gain": round(rng.uniform(-7, 2), 1), "start": 4.2 if n == "Overdrive" else 0.3, "end": None, "liked": rng.random() < 0.2}
            ids.append(i)
        by_artist[artist] = ids
        add("album", album, f"{artist} · {year} · {len(ids)} songs", ids, cover)
    for artist, ids in by_artist.items():
        add("artist", artist, f"{len(ids)} songs", ids, sid("face", artist))
    for title, dj, seconds in MIXES:
        i = sid("mix", title)
        SONGS[i] = {"id": i, "title": title, "artist": dj, "album": "DJ mixes", "duration": seconds, "year": 2005, "cover": i, "kind": "mix",
                    "gain": -3.0, "liked": False}
        add("mix", title, f"{dj} · {seconds // 60} min", [i], i, progress=0.38 if title == "Sunset Terrace, Volume 3" else None)
    for title, who, parts in BOOKS:
        cover, ids = sid("book", title), []
        for p in range(parts):
            i = sid("book", title, p)
            SONGS[i] = {"id": i, "title": f"Chapter {p + 1}", "artist": who, "album": title, "duration": rng.randint(1100, 2700), "year": None,
                        "cover": cover, "kind": "spoken", "gain": 2.0, "liked": False, "part": f"Part {p + 1} of {parts}"}
            ids.append(i)
        add("spoken", title, f"{who} · {parts} parts", ids, cover, progress=0.27 if parts == 9 else None)
    songs = [i for i, s in SONGS.items() if s["kind"] == "song"]
    for s in STATIONS:
        add("station", s, "Recorded radio · 120 songs", rng.sample(songs, 12), sid("station", s))
    for p, n in PLAYLISTS:
        add("playlist", p, f"{n} songs", rng.sample(songs, 10))
    add("recording", "Voice memo from the pier", "1 min", [songs[0]], sid("memo"))
    for n, g in enumerate(GENRES):
        add("genre", g, f"{2310 // (n + 2)} songs", rng.sample(songs, 9))
        ITEMS["genre", sid("genre", g)]["cover"] = None
    for a in ("Amber Broken Crystal Distant Electric Falling Golden Hollow Ivory Jade Kindred Lonely Midnight Neon Open Paper Quiet Restless Silver "
              "Tender Under Velvet Winter Xenon Yellow Zero").split():
        for b in "Arcade Bridges Coast Dreams Engines Fields Gardens Horizon Islands Journeys Letters Mirrors Nights Oceans Parade Rivers Signals".split():
            add("album", f"{a} {b}", f"{rng.choice(ALBUMS)[1]} · {rng.randint(1965, 2024)} · 10 songs", rng.sample(songs, 10), sid(a, b), to=MORE)
    return songs


# -- pictures and sound ---------------------------------------------------------------------------------------------

def colour(h, s, v):
    i = int(h * 6) % 6
    f, p = h * 6 - int(h * 6), v * (1 - s)
    q, t = v * (1 - f * s), v * (1 - (1 - f) * s)
    return [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][i]


def cover(seed, size):
    """A poster of discs and bands on a gradient, drawn row by row."""
    rng = random.Random(seed)
    h = rng.random()
    a, b = colour(h, rng.uniform(.55, .85), rng.uniform(.5, .85)), colour((h + rng.uniform(.08, .2)) % 1, rng.uniform(.6, .9), rng.uniform(.15, .35))
    c, d = colour((h + rng.uniform(.4, .6)) % 1, rng.uniform(.5, .8), .95), colour((h + .08) % 1, .25, .97)
    discs = [(rng.uniform(.3, .7), rng.uniform(.35, .7), rng.uniform(.2, .34), c), (rng.uniform(.2, .8), rng.uniform(.15, .45), rng.uniform(.06, .13), d)]
    bands = [(rng.uniform(.62, .9), rng.uniform(.012, .03)) for _ in range(rng.randint(2, 4))]
    px = lambda col: bytes(int(max(0, min(1, v)) * 255) for v in col)  # noqa: E731
    rows = []
    for y in range(size):
        t = y / size
        base = tuple(a[k] + (b[k] - a[k]) * t for k in range(3))
        row = bytearray(px(base) * size)
        for cx, cy, r, col in discs:
            dy = t - cy
            if abs(dy) < r:
                w = math.sqrt(r * r - dy * dy)
                x0, x1 = max(0, int((cx - w) * size)), min(size, int((cx + w) * size))
                shade = 1 - .35 * (dy / r + 1) / 2
                if x1 > x0:
                    row[x0 * 3:x1 * 3] = px(tuple(v * shade for v in col)) * (x1 - x0)
        if any(by <= t < by + bh for by, bh in bands):
            row = bytearray(px(tuple(v * .75 + .22 for v in base)) * size)
        rows.append(b"\0" + bytes(row))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)) + \
        chunk(b"IDAT", zlib.compress(b"".join(rows), 6)) + chunk(b"IEND", b"")


def tune(path, seed, seconds=75, rate=22050):
    """A chord loop with a bass, a beat and an arpeggio, so the visualizer has something to show."""
    rng = random.Random(seed)
    root = 110 * 2 ** (rng.randint(0, 7) / 12)
    chords = [[0, 3, 7], [-4, 0, 3], [3, 7, 10], [-2, 2, 5]]
    beat = 60 / rng.randint(96, 126)
    table = [math.sin(2 * math.pi * i / 2048) for i in range(2048)]
    noise = [rng.uniform(-1, 1) for _ in range(4096)]
    loop = int(beat * 16 * rate)
    out = array.array("h", bytes(2 * loop))
    for i in range(loop):
        t = i / rate
        b = t / beat
        ch = chords[int(b // 4) % 4]
        x = sum(table[int(root * 2 * 2 ** (n / 12) * t * 2048) & 2047] for n in ch) * .10
        x += table[int(root / 2 * 2 ** (ch[0] / 12) * t * 2048) & 2047] * .26 * (1 - (b % 1) * .6)
        arp = ch[int(b * 2) % 3] + 12
        x += table[int(root * 2 * 2 ** (arp / 12) * t * 2048) & 2047] * .13 * max(0, 1 - (b * 2 % 1) * 1.6)
        k = b % 1
        if k < .18:
            x += table[int((52 + 70 * math.exp(-k * 30)) * k * beat * 2048) & 2047] * .5 * (1 - k / .18)
        s = (b + .5) % 1
        if s < .1:
            x += noise[i & 4095] * .16 * (1 - s / .1)
        out[i] = int(max(-1, min(1, x)) * 30000)
    data = out.tobytes()
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        n = seconds * rate * 2
        w.writeframes((data * (n // len(data) + 1))[:n])


TUNES = []


def make_music():
    os.makedirs(WORK, exist_ok=True)
    for n in range(4):
        wav, aac = os.path.join(WORK, f"{n}.wav"), os.path.join(WORK, f"{n}.aac")
        if not os.path.exists(aac):
            tune(wav, n)
            if shutil.which("afconvert"):
                subprocess.run(["afconvert", "-f", "adts", "-d", "aac@44100", "-b", "64000", wav, aac], check=True)
            elif shutil.which("ffmpeg"):
                subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", wav, "-c:a", "aac", "-b:a", "64k", "-f", "adts", aac], check=True)
            else:
                print("no AAC encoder: streams will be empty", file=sys.stderr)
                open(aac, "wb").close()
        TUNES.append(open(aac, "rb").read())


def stream(song, offset):
    """Its tune over and over, as long as the song is, from `offset` on."""
    data = TUNES[int(hashlib.md5(song.encode()).hexdigest(), 16) % len(TUNES)]
    if not data:
        return data
    at = int(len(data) * ((offset % 60) / 75))
    if at:
        at = min(x for x in (data.find(b"\xff\xf1", at), data.find(b"\xff\xf9", at), len(data)) if x >= 0)
    seconds = SONGS.get(song, {"duration": 420})["duration"] - offset + 1
    if song.startswith("short"):        # breaks off after six seconds
        seconds = 6
    size = int(max(1, seconds) * len(data) / 75)
    return (data[at:] + data * (size // len(data) + 1))[:size]

# -- the DJ ---------------------------------------------------------------------------------------------------------

STATE = {"queue": [], "before": None, "n": 0, "log": []}
# What happens to a request sent at the first pause (`ahead`): "answer", "wait", "slow" (no answer for 5 s) or "fail".
# "many": hundreds of albums more in the list of all albums, from A to Z. "off": as if the PC were switched off.
# Set with POST /mock {"ahead": "wait"}, which also empties the log.
MODE = {"ahead": "answer", "many": False, "off": False}
HEARD = set()           # (ticket, parts): the same recording is only listened to once
EARLY = {}              # ticket -> how things were before the request was carried out at a pause


def track(i, **more):
    return {**SONGS[i], **more}


def answer(ids, title, summary, **more):
    STATE["n"] += 1
    if more.get("replace", "now") == "now" and ids:
        STATE["before"], STATE["queue"] = STATE["queue"], ids
    return {"request": STATE["n"], "intent": "play", "replace": "now", "ids": ids, "tracks": [track(i) for i in ids], "start_at": None, "long": False,
            "title": title, "kind": "songs", "cover": ids[0] if ids else None, "summary": summary, "say": summary, "heard": None, "choices": [],
            "undo": STATE["n"] > 1, "action": None, "seconds": 0.31, **more}


def play_item(kind, key, start=None, shuffle=False, restart=False):
    item, ids = ITEMS.get((kind, key)) or MORE[kind, key], list(IN[kind, key])
    if kind == "song":
        ids = [key]
    if shuffle:
        random.shuffle(ids)
    long = kind in ("mix", "spoken")
    at, index = None, 0
    if start in ids:
        index = ids.index(start)
    elif long and item.get("progress") and not restart:
        index, at = 2 if kind == "spoken" else 0, 754.0
    return answer(ids, item["title"], f"{item['title']}" + (", where you left off" if at else ""), long=long, kind=kind, start_at=at, start_index=index)


def songs_for(text, n=14):
    rng = random.Random(text)
    return rng.sample(MUSIC, min(n, len(MUSIC)))


def understand(text):
    low = text.lower()
    act = lambda a, s, intent: answer([], "", s, replace="none", intent=intent, action=a, undo=False)  # noqa: E731
    if "book" in low:
        return play_item("spoken", sid("spoken", BOOKS[0][0]))
    if "mix" in low and "save" not in low:
        return play_item("mix", sid("mix", MIXES[0][0]))
    if "save" in low:
        return answer([], "", "Saved this mix as a playlist", replace="none", intent="save", undo=False)
    if low.startswith(("skip", "next")):
        return act({"type": "next"}, "Skipping", "skip")
    if "minutes" in low and "stop" in low:
        return act({"type": "sleep", "minutes": 30}, "I'll stop in 30 minutes", "sleep")
    if "what" in low and ("playing" in low or "song" in low):
        return answer([], "", "This is Slow Tide by Neon Harbour, from 2019", replace="none", intent="now_playing", undo=False)
    if any(w in low for w in ("upbeat", "calmer", "more like", "different")):
        return answer(songs_for(text), "Night Drive", "Picking up the pace", replace="after_current", intent="refine")
    choices = [ITEMS["artist", sid("artist", "Neon Harbour")], ITEMS["album", sid("album", "Harbour Lights")], ITEMS["mix", sid("mix", "Coastline Drive")]]
    return answer(songs_for(text), "Night Drive", "Warm synths and slow beats for the road home", heard=text, choices=choices if "night" in low else [])


def home():
    shelf = lambda kind, title, n=8: {"id": kind, "title": title, "items": [v for (k, _), v in ITEMS.items() if k == kind][:n],  # noqa: E731
                                      "total": sum(k == kind for k, _ in ITEMS) * 37}
    return {"greeting": "Good evening", "continue": [v for v in ITEMS.values() if v.get("progress")],
            "picks": [{"title": "Night drive", "subtitle": "Slow and warm", "symbol": "moon.stars.fill", "text": "play some night drive music"},
                      {"title": "Trance for the highway", "subtitle": "", "symbol": "car.fill", "text": "play trance for the highway"},
                      {"title": "Eighties, loud", "subtitle": "Sing along", "symbol": "bolt.fill", "text": "play loud eighties pop"},
                      {"title": "A DJ mix", "subtitle": "Over an hour", "symbol": "record.circle", "text": "play a dj mix"},
                      {"title": "Continue the book", "subtitle": "Part 3 of 9", "symbol": "book.fill", "text": "continue my book"},
                      {"title": "Surprise me", "subtitle": "", "symbol": "sparkles", "text": "surprise me"}],
            "recent": [{"text": "play some trip hop", "title": "Trip Hop", "ago": "yesterday"}, {"text": "play something like Neon Harbour",
                       "title": "Like Neon Harbour", "ago": "2 days ago"}, {"text": "play the album Low Orbit", "title": "Low Orbit", "ago": "last week"}],
            "shelves": [shelf("album", "Albums"), shelf("mix", "DJ Mixes"), shelf("spoken", "Spoken Word"), shelf("station", "Stations"),
                        shelf("playlist", "Playlists"), shelf("artist", "Artists")]}


def speech(text):
    """A soft murmur as long as the sentence, instead of a voice."""
    rate, n = 24000, int(24000 * min(4, .35 + len(text) * .045))
    a = array.array("h", (int(2600 * math.sin(i * .055) * (1 + math.sin(i / 1900)) * min(1, i / 900, (n - i) / 900)) for i in range(n)))
    path = os.path.join(WORK, f"say-{threading.get_ident()}.wav")
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(a.tobytes())
    return open(path, "rb").read()


class Base(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def send(self, body, kind="application/json", code=200):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except OSError:
            pass


class DJ(Base):
    def off(self):
        if MODE["off"]:
            self.close_connection = True
            self.connection.shutdown(socket.SHUT_RDWR)
        return MODE["off"]

    def allowed(self):
        if self.headers.get("X-Client", "").startswith("cardj/2") and self.headers.get("Authorization") == f"Bearer {TOKEN}":
            return True
        self.send({"detail": "bad token"}, code=401)
        return False

    def do_GET(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path != "/log" and self.off():
            return None
        if u.path == "/v1/health":
            return self.send({"ok": True, "tracks": 15301, "planner": "mock", "version": "2.0", "counts": {k: sum(x == k for x, _ in ITEMS) for k, _ in ITEMS}})
        if u.path == "/log":                                   # what the app told us, for the tests
            return self.send(STATE["log"])
        if not self.allowed():
            return None
        if u.path == "/v1/home":
            return self.send(home())
        if u.path == "/v1/voices":
            return self.send({"default": "af_nicole", "voices": [{"id": "af_nicole", "name": "Nicole (American, whispery)"}, {"id": "bf_emma", "name": "Emma (British)"}]})
        if u.path == "/v1/browse":
            text = q.get("q", "").lower()
            everything = {**ITEMS, **MORE} if MODE["many"] else ITEMS
            found = [v for (k, _), v in everything.items() if k == q.get("kind") and text in (v["title"] + v["subtitle"]).lower()]
            if q.get("sort") == "name" and q.get("kind") != "genre":
                found.sort(key=lambda v: v["title"])
            o, n = int(q.get("offset", 0)), int(q.get("limit", 60))
            return self.send({"items": found[o:o + n], "total": len(found)})
        if u.path == "/v1/search":
            text = q.get("q", "").lower()
            names = {"artist": "Artists", "album": "Albums", "mix": "DJ Mixes", "spoken": "Spoken Word"}
            out = [{"kind": k, "title": t, "items": [v for (x, _), v in ITEMS.items() if x == k and text in (v["title"] + v["subtitle"]).lower()][:5]} for k, t in names.items()]
            hits = [s for s in SONGS.values() if s["kind"] == "song" and text in (s["title"] + s["artist"]).lower()][:8]
            return self.send({"sections": [s for s in out if s["items"]] + ([{"kind": "song", "title": "Songs", "tracks": hits}] if hits else [])})
        if u.path == "/v1/item":
            at = q.get("kind"), q.get("key")
            if at not in ITEMS:
                return self.send({"detail": "unknown"}, code=400)
            out = {"item": ITEMS[at], "tracks": [track(i) for i in IN[at]]}
            if at[0] == "artist":
                out["albums"] = [v for (k, _), v in ITEMS.items() if k == "album" and v["subtitle"].startswith(ITEMS[at]["title"])]
            return self.send(out)
        if u.path.startswith("/v1/session/"):
            return self.send({"title": "", "summary": "", "long": False, "pos": 0, "start_index": 0, "queue": [], "undo": False})
        return self.send({"detail": "not found"}, code=404)

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        u = urlparse(self.path)
        if u.path == "/mock":
            MODE.update(json.loads(raw))
            STATE["log"].clear()
            return self.send({"ok": True})
        if self.off() or not self.allowed():
            return None
        audio = raw.count(b'name="audio"') if self.headers.get("Content-Type", "").startswith("multipart/") else 0
        if audio:
            b = {m[0].decode(): m[1].decode() for m in re.findall(rb'name="(\w+)"\r\n\r\n(.*?)\r\n--', raw, re.S)}
            b["text"] = "play some night drive music"
        else:
            b = json.loads(raw or b"{}")
        STATE["log"].append({"path": u.path, "body": {k: v for k, v in b.items() if k != "ids"}, "audio": audio, "bytes": len(raw)})
        if u.path == "/v1/command":
            return self.answer_words(b, audio, "stream" in u.query)
        if u.path == "/v1/play":
            if b.get("kind") == "song":
                return self.send(answer([b["key"]] + songs_for(b["key"], 8), SONGS[b["key"]]["title"], f"{SONGS[b['key']]['title']}, then more like it"))
            return self.send(play_item(b["kind"], b["key"], b.get("track"), b.get("shuffle"), b.get("restart")))
        if u.path == "/v1/correct":
            return self.send(play_item(b["kind"], b["key"]))
        if u.path == "/v1/undo":
            ids = STATE["before"] or songs_for("undo")
            return self.send(answer(ids, "Low Orbit", "Back to where you were", start_at=42.0, intent="undo"))
        if u.path == "/v1/more":
            return self.send(answer(random.sample(MUSIC, 8), "", "", replace="append", intent="more", say=""))
        if u.path == "/v1/dislike":
            return self.send(answer(songs_for("other"), "", "", replace="after_current", intent="dislike", say=""))
        if u.path == "/v1/like":
            SONGS[b["id"]]["liked"] = b["liked"]
            return self.send({"ok": True, "liked": b["liked"]})
        if u.path == "/v1/say":
            return self.send(speech(b.get("text", "")), "audio/wav")
        if u.path == "/v1/forget":
            return self.send({"ok": True, "undone": self.take_back(b.get("ticket"))})
        return self.send({"ok": True})

    def take_back(self, ticket):
        if ticket not in EARLY:
            return False
        STATE.update(EARLY.pop(ticket))
        return True

    def answer_words(self, b, audio, streamed):
        ticket, mode = b.get("ticket"), MODE["ahead"] if str(b.get("ahead")) == "1" else None
        self.take_back(ticket)
        if mode == "fail":
            return self.send({"detail": "mock"}, code=500)
        before = {k: STATE[k] for k in ("queue", "before", "n")}
        a = understand(b["text"]) if mode != "wait" else None
        if not streamed:
            return self.send(a)
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson")
        self.send_header("Connection", "close")
        self.end_headers()

        def line(o):
            self.wfile.write(json.dumps(o).encode() + b"\n")
            self.wfile.flush()

        try:
            if audio:
                time.sleep(.02 if (ticket, audio) in HEARD else .2 if mode else .9)
                HEARD.add((ticket, audio))
                line({"event": "heard", "text": b["text"]})
            if mode == "wait":
                return line({"event": "wait", "pause": MODE.get("pause", 1.3)})
            if audio:
                a["heard"] = b["text"]
            if mode:
                time.sleep(5 if mode == "slow" else .1)
                EARLY[ticket] = before
                return line({"event": "result", **a})
            slow = a["replace"] == "now" and not a["long"]
            if slow:
                time.sleep(1.4 if audio else .3)
                line({"event": "first", "id": a["ids"][0], "tracks": a["tracks"][:1], "title": a["title"]})
                time.sleep(1.2)
            line({"event": "result", **a})
        except OSError:
            pass
        return None


class Navidrome(Base):
    def do_GET(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        ok = q.get("u") == USER and q.get("t") == hashlib.md5((PASSWORD + q.get("s", "")).encode()).hexdigest()
        call = u.path.rsplit("/", 1)[-1]
        if not ok:
            return self.send({"subsonic-response": {"status": "failed", "error": {"code": 40, "message": "Wrong username or password"}}})
        if call == "stream":
            # like Navidrome's converted streams: no length, no jumping around in it
            self.send_response(200)
            self.send_header("Content-Type", "audio/aac")
            self.send_header("Accept-Ranges", "none")
            self.end_headers()
            try:
                self.wfile.write(stream(q["id"], int(q.get("timeOffset", 0))))
            except OSError:
                pass
            return None
        if call == "getCoverArt":
            size = min(1000, int(q.get("size", 300)))
            f = os.path.join(WORK, f"{sid(q['id'])}-{size}.png")
            if not os.path.exists(f):
                with open(f + ".tmp" + str(threading.get_ident()), "wb") as h:
                    h.write(cover(q["id"], size))
                os.replace(h.name, f)
            return self.send(open(f, "rb").read(), "image/png")
        body = {"status": "ok", "version": "1.16.1"}
        if call == "getSong" and q.get("id") in SONGS:
            s = SONGS[q["id"]]
            body["song"] = {"id": s["id"], "title": s["title"], "artist": s["artist"], "album": s["album"], "duration": s["duration"], "coverArt": s["cover"]}
        return self.send({"subsonic-response": body})


MUSIC = build()

if __name__ == "__main__":
    make_music()
    ThreadingHTTPServer.daemon_threads = True
    dj_port, nd_port = int(os.environ.get("MOCK_DJ_PORT", 8095)), int(os.environ.get("MOCK_ND_PORT", 4533))
    nd = ThreadingHTTPServer(("127.0.0.1", nd_port), Navidrome)
    threading.Thread(target=nd.serve_forever, daemon=True).start()
    print(f"mock DJ on {dj_port}, mock Navidrome on {nd_port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", dj_port), DJ).serve_forever()
