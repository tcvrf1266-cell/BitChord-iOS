#!/usr/bin/env python3
"""Asks the outside services BitChord uses whether they still answer the way the apps need.

    scripts/check-services.py

One small request each, with the address and the name the app sends, twice before a service counts
as down. Prints a table (also in the run's summary on GitHub) and exits with 1 when something that
worked has stopped. Run once a day by .github/workflows/services.yml. Only the standard library.
"""
import concurrent.futures
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

REPO = "tcvrf1266-cell/BitChord-iOS"
AGENT = "BitChord (https://github.com/bitchord)"  # LyricsHTTP.agent
BROWSER = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"
RAW = "https://raw.githubusercontent.com/ZemerTeam/zemer-cipher/master/library/src/main/assets/player_configs.json"
TITLE, ARTIST, SECONDS, VIDEO = "Bohemian Rhapsody", "Queen", 354, "fJ9rUzIMcZQ"
PLAYED = "dQw4w9WgXcQ"  # a video YouTube gives data centres too, unlike most songs

PC_CLIENTS = ("VISIONOS", "YTMUSIC", "WEB", "MWEB")  # CLIENT_ORDER in BitChord-PC's resolver.ts

# What was already down when it was last looked at, and why: told, but no alarm. Take the line away
# when the service is back or the app stops asking it.
KNOWN = {
    "Ascolto insieme (server predefinito)": "sospeso dal proprietario, 27 dicembre 2026",
    "Testi: BetterLyrics": "rifiuta le richieste che si presentano come BitChord, 27 dicembre 2026",
    "Testi: PaxSenix": "rifiuta le richieste che si presentano come BitChord, 27 dicembre 2026",
    "Testi: SimpMusic": "risponde solo all'app SimpMusic, 27 dicembre 2026",
}


class Down(Exception):
    """The service doesn't do what the app needs."""


class Unsure(Exception):
    """It can't be told from this machine: YouTube often refuses data centres, not listeners."""


def fetch(url, body=None, headers=None, limit=4_000_000, ok=(200, 206)):
    request = urllib.request.Request(
        url, data=json.dumps(body).encode() if body is not None else None,
        headers={"User-Agent": AGENT, "Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(request, timeout=20) as answer:
            status, data = answer.status, answer.read(limit)
    except urllib.error.HTTPError as error:
        status, data = error.code, error.read(limit)
    except (OSError, ValueError) as error:
        raise Down(f"nessuna risposta ({getattr(error, 'reason', error)})") from None
    if status not in ok:
        raise Down(f"HTTP {status}")
    return data


def text(*args, **kwargs):
    return fetch(*args, **kwargs).decode("utf-8", "replace")


def query(base, **values):
    return base + "?" + urllib.parse.urlencode(values)


def holds(url, *words, **kwargs):
    """A check that [url] answers with all of [words] in it."""
    def check():
        found = text(url, **kwargs)
        missing = [word for word in words if word not in found]
        if missing:
            raise Down(f"risponde, ma senza {missing[0]!r}")
    return check


def visitor():
    found = re.search(r'"(Cg[A-Za-z0-9_%-]{20,})"', text("https://www.youtube.com/sw.js_data", headers={"User-Agent": BROWSER}))
    if not found:
        raise Down("nessun identificativo di visitatore")
    return urllib.parse.unquote(found.group(1))


def remote_values():
    """remote/youtube.json, which every installed app reads, is one they all can (RemoteValues.swift)."""
    root = os.path.join(os.path.dirname(__file__), "..")
    with open(os.path.join(root, "remote", "youtube.json"), encoding="utf-8") as file:
        raw = file.read()
    values = json.loads(raw)
    if values["format"] != 1 or len(raw.encode()) > 16 * 1024:
        raise Down("le app installate non leggono questa forma di remote/youtube.json")
    with open(os.path.join(root, "BitChordKit/Sources/StreamResolution/StreamClientProfile.swift"), encoding="utf-8") as file:
        known = re.findall(r'^ +id: "(\w+)"', file.read(), re.M)
    wrong = [params for params in values["moods"].values() if not re.fullmatch(r"[A-Za-z0-9_=%-]{8,80}", params)]
    wrong += [str(client) for client in values.get("streamClients", [])
              if client["id"] not in known or not re.fullmatch(r"[0-9]+(\.[0-9]+){1,4}", client.get("version", "1.0"))]
    wrong += [name for name in values.get("pcClients", []) if name not in PC_CLIENTS]
    if wrong:
        raise Down(f"in remote/youtube.json le app non accettano {', '.join(wrong)}")
    return values


def moods():
    """The mood ids the apps carry are still YouTube Music's."""
    ours = remote_values()["moods"]
    page = json.loads(text(
        "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false",
        {"context": {"client": {"clientName": "WEB_REMIX", "clientVersion": "1.20260922.09.00", "hl": "en", "gl": "US"}},
         "browseId": "FEmusic_moods_and_genres"},
        {"User-Agent": BROWSER, "Origin": "https://music.youtube.com"}))
    theirs = {}

    def walk(node):
        if isinstance(node, dict):
            button = node.get("musicNavigationButtonRenderer")
            if button:
                params = button.get("clickCommand", {}).get("browseEndpoint", {}).get("params")
                theirs["".join(run["text"] for run in button["buttonText"]["runs"])] = params
            node = list(node.values())
        if isinstance(node, list):
            for item in node:
                walk(item)

    walk(page)
    if not theirs:
        raise Down("la pagina degli umori non ha più la forma di prima")
    changed = [f"{name}: {theirs.get(name)}" for name, params in ours.items() if theirs.get(name) != params]
    if changed:
        raise Down("da cambiare in remote/youtube.json: " + ", ".join(changed))


def player_script():
    """The table that solves YouTube's addresses knows the player YouTube serves today."""
    found = re.search(r"player\\?/([0-9a-f]{8})", text("https://www.youtube.com/iframe_api", headers={"User-Agent": BROWSER}))
    if not found:
        raise Down("versione del lettore di YouTube non trovata")
    if f'"{found.group(1)}"' not in text(RAW):
        # The apps then read the script by themselves, so songs can still play.
        raise Down(f"la tabella non conosce ancora il lettore {found.group(1)}")


def stream(name, version, number, agent, host, **client):
    """[name], one of the identities the apps ask songs as, gives a file that opens past its first megabyte."""
    def check():
        who = visitor()
        answer = json.loads(text(
            f"https://{host}/youtubei/v1/player?prettyPrint=false",
            {"context": {"client": {"clientName": name, "clientVersion": version, "hl": "en", "gl": "US",
                                    "userAgent": agent, "visitorData": who, **client}},
             "videoId": PLAYED, "contentCheckOk": True, "racyCheckOk": True},
            {"User-Agent": agent, "X-YouTube-Client-Name": number, "X-YouTube-Client-Version": version,
             "X-Goog-Visitor-Id": who, "X-Goog-Api-Format-Version": "2"}))
        state = answer.get("playabilityStatus", {})
        if state.get("status") == "LOGIN_REQUIRED":
            raise Unsure("YouTube chiede di non essere un robot a questo computer")
        if state.get("status") != "OK":
            raise Down(f"{state.get('status')}: {state.get('reason')}")
        files = [f for f in answer.get("streamingData", {}).get("adaptiveFormats", [])
                 if f.get("url") and f.get("mimeType", "").startswith("audio/")]
        if not files:
            raise Down("nessun file audio con un indirizzo")
        try:
            fetch(files[0]["url"], headers={"User-Agent": agent, "Range": "bytes=1100000-1100999"})
        except Down as error:
            raise Unsure(f"file rifiutato a questo computer ({error})") from None
    return check


def lyrics_plus():
    mirrors = ["lyricsplus.prjktla.my.id", "lyricsplus.atomix.one", "lyricsplus.binimum.org",
               "lyricsplus.prjktla.workers.dev", "lyricsplus-seven.vercel.app", "lyrics-plus-backend.vercel.app"]

    def up(host):
        try:
            holds(query(f"https://{host}/v2/lyrics/get", title=TITLE, artist=ARTIST, duration=SECONDS), '"lyrics"')()
            return True
        except Down:
            return False

    with concurrent.futures.ThreadPoolExecutor() as pool:
        good = sum(pool.map(up, mirrors))
    if not good:
        raise Down("nessuna delle 6 copie risponde")
    return f"{good} copie su {len(mirrors)}"


def our_files():
    """The addresses Feather and the installed apps update from."""
    paths = ["test-build/source.json", "test-build/BitChord-full.ipa"]
    token = os.environ.get("GITHUB_TOKEN")
    for tag, start in (("tv", "BitChordTV-"), ("pc", "BitChordPC-"), ("mac", "BitChordMac-")):
        # The file's name holds the version, and is what the installed app looks for.
        release = json.loads(fetch(f"https://api.github.com/repos/{REPO}/releases/tags/{tag}",
                                   headers={"Authorization": f"Bearer {token}"} if token else None))
        name = next((file["name"] for file in release["assets"] if file["name"].startswith(start)), None)
        if not name:
            raise Down(f"{tag}: nessun file {start}…")
        paths.append(f"{tag}/{name}")
    for path in paths:
        try:
            fetch(f"https://github.com/{REPO}/releases/download/{path}", headers={"Range": "bytes=0-99"}, limit=100)
        except Down as error:
            raise Down(f"{path}: {error}") from None


def listenbrainz():
    fetch("https://api.listenbrainz.org/1/validate-token", ok=(400, 401))  # asked without a token


CHECKS = {
    "I nostri file da scaricare": our_files,
    "I valori letti dalle app (remote/youtube.json)": remote_values,
    "YouTube: identificativo di visitatore": visitor,
    "YouTube Music: umori": moods,
    "YouTube: tabella del lettore": player_script,
    "YouTube: brani come VISIONOS": stream(
        "VISIONOS", "1.02", "101", "com.google.visionos.youtube/1.02(RealityDevice14,1; U; CPU visionOS 25_6_0 like Mac OS X; US)",
        "youtubei.googleapis.com", clientScreen="WATCH", platform="MOBILE", deviceMake="Apple",
        deviceModel="RealityDevice14,1", osName="visionOS", osVersion="25.6.0.23O471"),
    "YouTube: brani come IOS_PRODUCER": stream(
        "IOS_PRODUCER", "0.147.945", "92", "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
        "www.youtube.com", deviceMake="Apple", deviceModel="iPhone16,2", osName="iPhone", osVersion="18.3.2.22D82"),
    "Testi: LRCLIB": holds(query("https://lrclib.net/api/search", track_name=TITLE, artist_name=ARTIST), "syncedLyrics"),
    "Testi: BetterLyrics": holds(query("https://lyrics-api.boidu.dev/getLyrics", s=TITLE, a=ARTIST, d=SECONDS), "ttml"),
    "Testi: Unison": holds(query("https://unison.boidu.dev/lyrics", song=TITLE, artist=ARTIST, duration=SECONDS), '"lyrics"'),
    "Testi: BiniLyrics": holds(query("https://lyrics-api.binimum.org/", track=TITLE, artist=ARTIST), "lyricsUrl"),
    "Testi: LyricsPlus": lyrics_plus,
    "Testi: SimpMusic": holds(f"https://api-lyrics.simpmusic.org/v1/{VIDEO}", '"data"'),
    "Testi: PaxSenix": holds("https://lyrics.paxsenix.org/"),
    "Testi: KuGou": holds(query("https://mobileservice.kugou.com/api/v3/search/song", format="json", keyword=f"{ARTIST} {TITLE}",
                                page=1, pagesize=2), '"hash"'),
    "Copertine animate": holds("https://vivimusicanvas.mkmdevilmi.workers.dev/canvas.json", ".m3u8"),
    "Audio: JioSaavn": holds(query("https://www.jiosaavn.com/api.php", __call="search.getResults", _format="json", _marker=0,
                                   api_version=4, ctx="web6dot0", n=2, p=1, q=ARTIST), "encrypted_media_url"),
    "Ascolti: ListenBrainz": listenbrainz,
    "Ascolto insieme (server predefinito)": holds("https://bitchord-listen-together.onrender.com/"),
}


def ask(name):
    for wait in (0, 45):
        time.sleep(wait)
        try:
            detail = CHECKS[name]()
            return "ok", detail if name.startswith("Testi: LyricsPlus") else ""
        except Unsure as error:
            return "unsure", str(error)
        except Down as error:
            last = str(error)
            if name in KNOWN:
                break
        except (ValueError, KeyError, TypeError, AttributeError) as error:
            last = f"risposta di un'altra forma ({type(error).__name__}: {error})"
    return ("known", f"{last}; {KNOWN[name]}") if name in KNOWN else ("down", last)


def main():
    with concurrent.futures.ThreadPoolExecutor(len(CHECKS)) as pool:
        results = dict(zip(CHECKS, pool.map(ask, CHECKS)))
    words = {"ok": "✅ risponde", "unsure": "❔ da qui non si può dire", "known": "⚪️ già spento", "down": "❌ si è guastato"}
    rows = ["| Servizio | Stato | Dettaglio |", "| --- | --- | --- |"]
    for name, (state, detail) in results.items():
        if state == "ok" and name in KNOWN:
            detail = "è tornato: toglilo da KNOWN"
        rows.append(f"| {name} | {words[state]} | {detail.replace('|', '/')} |")
    print("\n".join(rows))
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as file:
            file.write("\n".join(rows) + "\n")
    down = [f"{name}: {detail}" for name, (state, detail) in results.items() if state == "down"]
    for line in down:
        print(f"::error title=Servizio guasto::{line}")
    return 1 if down else 0


if __name__ == "__main__":
    sys.exit(main())
