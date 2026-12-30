"""Motore di download di TessyDownloader: gira dentro l'app iOS (Python incorporato).

Swift chiama queste funzioni passando una stringa JSON e riceve una stringa JSON.
"""

import json
import os
import re
import shutil
import sys
import threading
import traceback
import urllib.error
import urllib.parse
import urllib.request
import uuid

STATE_LOCK = threading.Lock()
STATE = {"text": "", "percent": None}
WARNINGS = []
PAIRS = {}  # video_path -> (audio_path, merged_path)
DATA_DIR = None
UPDATES_DIR = None

MEDIA_EXT = {
    ".mp4", ".mov", ".m4v", ".webm", ".mkv",
    ".jpg", ".jpeg", ".png", ".webp", ".heic", ".gif",
    ".mp3", ".m4a",
}
VIDEO_EXT = {".mp4", ".mov", ".m4v", ".webm", ".mkv"}
IMAGE_EXT = {".jpg", ".jpeg", ".png", ".webp", ".heic", ".gif"}


def _ok(**kw):
    kw["ok"] = True
    return json.dumps(kw)


def _err(msg):
    return json.dumps({"ok": False, "error": str(msg)})


def _set_state(text=None, percent=None):
    with STATE_LOCK:
        if text is not None:
            STATE["text"] = text
        STATE["percent"] = percent


# --------------------------------------------------------------------------- setup

def setup(arg):
    global DATA_DIR, UPDATES_DIR
    try:
        a = json.loads(arg)
        DATA_DIR = a["data"]
        UPDATES_DIR = os.path.join(DATA_DIR, "py_updates")
        os.makedirs(UPDATES_DIR, exist_ok=True)
        cache = a.get("cache") or os.path.join(DATA_DIR, "cache")
        os.makedirs(cache, exist_ok=True)
        os.environ["XDG_CACHE_HOME"] = cache
        os.environ["XDG_CONFIG_HOME"] = os.path.join(DATA_DIR, "config")

        # versioni aggiornate scaricate dall'app hanno la precedenza su quelle incluse
        for name in ("gallery_dl.whl", "yt_dlp.whl"):
            p = os.path.join(UPDATES_DIR, name)
            if os.path.exists(p):
                sys.path.insert(0, p)

        try:
            import certifi

            os.environ["SSL_CERT_FILE"] = certifi.where()
        except Exception:  # noqa: BLE001
            pass
        return _ok(versions=_versions())
    except Exception as e:  # noqa: BLE001
        traceback.print_exc()
        return _err(f"Avvio motore fallito: {e}")


def _versions():
    out = {"python": sys.version.split()[0]}
    try:
        from yt_dlp.version import __version__ as v

        out["yt-dlp"] = v
    except Exception as e:  # noqa: BLE001
        out["yt-dlp"] = f"errore: {e}"
    try:
        from gallery_dl.version import __version__ as v

        out["gallery-dl"] = v
    except Exception as e:  # noqa: BLE001
        out["gallery-dl"] = f"errore: {e}"
    return out


def versions(_arg=""):
    return _ok(versions=_versions())


def progress(_arg=""):
    with STATE_LOCK:
        return json.dumps(dict(STATE))


# --------------------------------------------------------------------------- download

def _extract_url(text):
    m = re.search(r"https?://\S+", text or "")
    return m.group(0).rstrip(").,;!?\"'") if m else None


_SHARE_RE = re.compile(r"https?://(?:www\.)?(?:instagram\.com/share/|vm\.tiktok\.com/|vt\.tiktok\.com/|pin\.it/)", re.I)
_UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 "
       "(KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def _resolve_share(url):
    """I link "Condividi" (instagram.com/share/…, vm.tiktok.com/…) sono redirect: li risolvo
    nel link vero (es. instagram.com/p/CODICE/) così yt-dlp/gallery-dl li riconoscono."""
    if not _SHARE_RE.match(url):
        return url
    current = url
    opener = urllib.request.build_opener(_NoRedirect)
    for _ in range(5):
        req = urllib.request.Request(current, headers={"User-Agent": _UA})
        try:
            opener.open(req, timeout=20).close()
            break
        except urllib.error.HTTPError as e:
            loc = e.headers.get("Location")
            if e.code in (301, 302, 303, 307, 308) and loc:
                current = urllib.parse.urljoin(current, loc)
                if not _SHARE_RE.match(current):
                    break
            else:
                break
        except Exception:  # noqa: BLE001
            return url
    if "instagram.com/" in current:
        current = current.split("?")[0]  # tolgo i parametri di tracciamento
    if "/accounts/login" in current:
        return url
    return current


def _collect(folder):
    found = []
    for root, _dirs, files in os.walk(folder):
        for f in files:
            if os.path.splitext(f)[1].lower() in MEDIA_EXT and not f.endswith(".part"):
                found.append(os.path.join(root, f))
    return sorted(found)


def _kind(path):
    ext = os.path.splitext(path)[1].lower()
    if ext in VIDEO_EXT:
        return "video"
    if ext in IMAGE_EXT:
        return "image"
    return "other"


class _YtLog:
    """Raccoglie gli errori di yt-dlp (con ignoreerrors non vengono sollevati)."""

    def __init__(self):
        self.errors = []

    def debug(self, msg):
        pass

    info = debug

    def warning(self, msg):
        pass

    def error(self, msg):
        msg = re.sub(r"^ERROR:\s*(\[[^\]]+\]\s*[\w-]+:\s*)?", "", str(msg))
        msg = re.split(r";\s*please report|\s*See\s+https?://|\.\s*Use --cookies", msg)[0]
        self.errors.append(msg.strip())


_H264_FIRST = (
    "bv*[vcodec^=avc][protocol^=http][protocol!*=dash]+ba[ext=m4a][protocol^=http][protocol!*=dash]"
    "/b[vcodec^=avc][protocol^=http][protocol!*=dash]"
    "/bv*[vcodec^=avc][protocol^=http][protocol!*=dash]/"
)


def _ytdlp(url, out, cookies):
    """Scarica con yt-dlp; se il file ha un codec che iPhone non apre, riprova chiedendo l'H.264."""
    _ytdlp_run(url, out, cookies)
    if not _bad_codecs(_collect(out)):
        return
    first, pairs, warns = out + ".primo", dict(PAIRS), list(WARNINGS)
    os.rename(out, first)
    os.makedirs(out)
    PAIRS.clear()
    WARNINGS.clear()
    try:
        _ytdlp_run(url, out, cookies, _H264_FIRST)
    except Exception:  # noqa: BLE001
        traceback.print_exc()
    if _collect(out):
        shutil.rmtree(first, ignore_errors=True)
        return
    shutil.rmtree(out, ignore_errors=True)
    os.rename(first, out)
    PAIRS.clear()
    PAIRS.update(pairs)
    WARNINGS[:] = warns


def _ytdlp_run(url, out, cookies, prefer=""):
    import yt_dlp

    log = _YtLog()

    def hook(d):
        if d.get("status") == "downloading":
            total = d.get("total_bytes") or d.get("total_bytes_estimate")
            done = d.get("downloaded_bytes") or 0
            pct = (done / total) if total else None
            _set_state("Scarico il video…", pct)
        elif d.get("status") == "finished":
            _set_state("Quasi fatto…", 1.0)

    opts = {
        "outtmpl": os.path.join(out, "%(extractor_key)s_%(id)s.%(ext)s"),
        # Non c'è ffmpeg: se esiste un file unico audio+video H.264 lo prendo, altrimenti
        # scarico video (H.264 mp4) e audio (m4a) separati e l'app li unisce con AVFoundation.
        # Evito HLS/DASH a frammenti (m3u8): senza ffmpeg diventano file .mp4 "finti" (MPEG-TS)
        # che iOS non apre. "b" = miglior file unico con audio+video (anche con codec sconosciuti).
        "format": prefer + (
            "b[protocol^=http][protocol!*=dash]"
            "/bv*[protocol^=http][protocol!*=dash]+ba[protocol^=http][protocol!*=dash]"
            "/b[protocol!*=m3u8]"
            "/bv*[protocol!*=m3u8]+ba[protocol!*=m3u8]"
            "/b/bv*+ba"
        ),
        # H.264 + AAC in MP4 (compatibili con Foto), al massimo 1080p
        "format_sort": ["vcodec:h264", "acodec:aac", "ext:mp4:m4a", "res:1080", "proto"],
        "allow_multiple_audio_streams": False,
        # permette di scaricare video e audio separati anche senza ffmpeg
        "ignoreerrors": "only_download",
        # su iOS ffmpeg non esiste: lo dico esplicitamente così yt-dlp non prova a cercarlo
        "ffmpeg_location": os.path.join(DATA_DIR or out, "no-ffmpeg"),
        "noplaylist": False,
        "playlistend": 30,
        "quiet": True,
        "no_warnings": True,
        "noprogress": True,
        "no_color": True,
        "restrictfilenames": True,
        "fixup": "never",
        "socket_timeout": 30,
        "retries": 3,
        "progress_hooks": [hook],
        "logger": log,
    }
    if cookies:
        opts["cookiefile"] = cookies
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(url, download=True)
    if not _collect(out) and log.errors:
        raise RuntimeError(log.errors[-1])
    if info:
        _record_pairs(info)
        for e in [e for e in (info.get("entries") or [info]) if e]:
            vc = next((f.get("vcodec") or "" for f in (e.get("requested_formats") or [e])
                       if f.get("vcodec") not in (None, "none")), "")
            if vc.startswith(("vp09", "vp9", "av01", "vp8")):
                WARNINGS.append(f"Il sito offre solo video in formato {vc.split('.')[0].upper()}, che Foto non accetta.")
    if info and _without_audio(info):
        site = (info.get("extractor_key") or info.get("extractor") or "").lower()
        if "instagram" in site:
            WARNINGS.append("Su Instagram questo video risulta senza audio.")
        else:
            WARNINGS.append("Il sito ha fornito questo video senza audio.")


def _record_pairs(info):
    """Ricorda quali file sono video-senza-audio + audio da unire (yt-dlp li scarica separati senza ffmpeg)."""
    for e in [e for e in (info.get("entries") or [info]) if e]:
        req = e.get("requested_formats") or []
        if len(req) < 2:
            continue
        video = next((f for f in req if f.get("vcodec") not in (None, "none") and f.get("filepath")), None)
        audio = next((f for f in req if f.get("vcodec") == "none" and f.get("filepath")), None)
        if video and audio:
            base = os.path.splitext(video["filepath"])[0]
            base = re.sub(r"\.f[^.]+$", "", base)
            PAIRS[os.path.abspath(video["filepath"])] = (os.path.abspath(audio["filepath"]), base + ".mp4")


def _without_audio(info):
    """True se nessuno dei formati scelti contiene audio."""
    entries = [e for e in (info.get("entries") or [info]) if e]
    for e in entries:
        chosen = e.get("requested_formats") or [e]
        if all(f.get("acodec") == "none" for f in chosen) and e.get("vcodec") != "none":
            return True
    return False


def _is_mpegts(path):
    """Un .mp4 che in realtà è MPEG-TS (da HLS senza ffmpeg): iOS non lo apre."""
    try:
        with open(path, "rb") as f:
            head = f.read(377)
        return len(head) > 376 and head[0] == 0x47 and head[188] == 0x47 and head[376] == 0x47
    except OSError:
        return False


def _stsd_entries(f, start, end):
    """Posizione e sigla (avc1, hvc1, vp09, mp4a…) delle tracce dichiarate in un MP4."""
    pos = start
    while pos + 8 <= end:
        f.seek(pos)
        head = f.read(16)
        if len(head) < 8:
            return
        size, kind, skip = int.from_bytes(head[:4], "big"), head[4:8], 8
        if size == 1 and len(head) == 16:
            size, skip = int.from_bytes(head[8:16], "big"), 16
        elif size == 0:
            size = end - pos
        if size < skip:
            return
        if kind in (b"moov", b"trak", b"mdia", b"minf", b"stbl"):
            yield from _stsd_entries(f, pos + skip, min(pos + size, end))
        elif kind == b"stsd":
            f.seek(pos + skip + 12)  # versione, numero di voci, dimensione della prima voce
            yield pos + skip + 12, f.read(4).decode("latin-1")
        pos += size


_BAD_CODECS = {"vp08": "VP8", "vp09": "VP9", "av01": "AV1"}


def _bad_codecs(files):
    """Codec che iPhone non apre, letti dai file veri: spesso il sito non li dichiara.
    I video HEVC marcati "hev1" li correggo in "hvc1", l'unica sigla che iOS accetta."""
    bad = set()
    for p in files:
        if _kind(p) != "video":
            continue
        try:
            with open(p, "r+b") as f:
                for pos, codec in list(_stsd_entries(f, 0, os.path.getsize(p))):
                    if codec == "hev1":
                        f.seek(pos)
                        f.write(b"hvc1")
                    elif codec in _BAD_CODECS:
                        bad.add(_BAD_CODECS[codec])
        except OSError:
            pass
    return sorted(bad)


def _img_score(u):
    """Le immagini Instagram arrivano in più misure: preferisco l'originale, poi la più grande non ritagliata."""
    m = re.search(r"stp=([^&]+)", u)
    if not m:
        return 5000
    stp = m.group(1)
    size = re.search(r"_([ps])(\d+)x(\d+)", stp)
    if not size:
        return 10000  # nessun limite di misura = originale
    score = int(size.group(2))
    if size.group(1) == "s" or re.match(r"c\d", stp):
        score -= 500  # versione quadrata/ritagliata
    return score


def _ytdlp_images(url, out, cookies):
    """Post con foto (anche caroselli): yt-dlp vede le immagini ma non le scarica; le prendo io."""
    import yt_dlp

    _set_state("Scarico le foto…", None)
    opts = {"quiet": True, "no_warnings": True, "no_color": True}
    if cookies:
        opts["cookiefile"] = cookies
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(url, download=False, process=False)
        headers = dict(ydl.params.get("http_headers") or {})
    entries = list(info.get("entries") or [info]) if info else []
    have = {os.path.basename(p).split(".")[0] for p in _collect(out)}
    n = 0
    for i, e in enumerate(entries, 1):
        if not e or e.get("formats"):
            continue  # è un video: lo scarica già yt-dlp
        thumbs = [t.get("url") for t in (e.get("thumbnails") or []) if t.get("url")]
        if not thumbs:
            continue
        best = max(thumbs, key=_img_score)
        name = f"{info.get('extractor_key') or 'img'}_{e.get('id') or i}"
        if name in have:
            continue
        ext = ".png" if ".png" in best.split("?")[0] else ".webp" if ".webp" in best.split("?")[0] else ".jpg"
        req = urllib.request.Request(best, headers={**headers, "User-Agent": _UA})
        with urllib.request.urlopen(req, timeout=60) as r, open(os.path.join(out, f"{i:02d}_{name}{ext}"), "wb") as f:
            shutil.copyfileobj(r, f)
        n += 1
        _set_state(f"Scarico le foto… ({n})", None)
    if not n and not _collect(out):
        raise RuntimeError("nessuna foto trovata")


def _instagram_public(url, out, cookies):
    """Senza login: video con yt-dlp + foto dai dati che yt-dlp vede."""
    try:
        _ytdlp(url, out, cookies)
    except BaseException:  # noqa: BLE001
        traceback.print_exc()
    _ytdlp_images(url, out, cookies)


def _tiktok_direct(url, out, cookies):
    """TikTok: la pagina mobile contiene già i link al video (H.264+AAC) o alle foto.
    yt-dlp si presenta come browser desktop e TikTok gli risponde con il muro del login."""
    import http.cookiejar

    _set_state("Apro TikTok…", None)
    jar = http.cookiejar.MozillaCookieJar()
    if cookies:
        try:
            jar.load(cookies, ignore_discard=True, ignore_expires=True)
        except Exception:  # noqa: BLE001
            pass
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
    page = opener.open(urllib.request.Request(url, headers={"User-Agent": _UA}), timeout=30)
    html = page.read().decode("utf-8", "replace")
    m = re.search(r'<script[^>]+id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>(.*?)</script>', html, re.S)
    if not m:
        raise RuntimeError("TikTok non ha restituito i dati del video")
    scope = json.loads(m.group(1)).get("__DEFAULT_SCOPE__", {})
    detail = scope.get("webapp.reflow.video.detail") or scope.get("webapp.video-detail") or {}
    item = (detail.get("itemInfo") or {}).get("itemStruct")
    if not item:
        code = detail.get("statusCode")
        raise RuntimeError(f"TikTok: video non disponibile (codice {code})" if code else "TikTok: video non trovato")

    vid = item.get("id") or uuid.uuid4().hex[:8]
    headers = {"User-Agent": _UA, "Referer": "https://www.tiktok.com/"}

    def fetch(link, path, label):
        req = urllib.request.Request(link, headers=headers)
        with opener.open(req, timeout=60) as r, open(path, "wb") as f:
            total = int(r.headers.get("Content-Length") or 0)
            done = 0
            while True:
                chunk = r.read(256 * 1024)
                if not chunk:
                    break
                f.write(chunk)
                done += len(chunk)
                _set_state(label, (done / total) if total else None)

    images = ((item.get("imagePost") or {}).get("images")) or []
    if images:
        for i, img in enumerate(images, 1):
            urls = ((img.get("imageURL") or {}).get("urlList")) or []
            # preferisco jpeg (le altre sono spesso webp/heic)
            urls = sorted(urls, key=lambda x: 0 if "jpeg" in x or ".jpg" in x else 1)
            if urls:
                ext = ".jpg" if ("jpeg" in urls[0] or ".jpg" in urls[0]) else ".webp" if "webp" in urls[0] else ".jpg"
                fetch(urls[0], os.path.join(out, f"{i:02d}_TikTok_{vid}{ext}"), f"Scarico le foto… ({i}/{len(images)})")
        return

    video = item.get("video") or {}
    candidates = []
    # varianti di qualità: preferisco H.264 (Foto non accetta bytevc1/H.265 su tutti i dispositivi)
    for b in video.get("bitrateInfo") or []:
        codec = (b.get("CodecType") or "").lower()
        links = ((b.get("PlayAddr") or {}).get("UrlList")) or []
        if links and "h264" in codec:
            candidates.append((b.get("Bitrate") or 0, links[0]))
    candidates.sort(reverse=True)
    links = [c[1] for c in candidates] + [video.get("playAddr"), video.get("downloadAddr")]
    links = [u for u in links if u]
    if not links:
        raise RuntimeError("TikTok non ha fornito il link del video")
    path = os.path.join(out, f"TikTok_{vid}.mp4")
    last = None
    for link in links:
        try:
            fetch(link, path, "Scarico il video…")
            if os.path.getsize(path) > 10_000:
                return
        except Exception as e:  # noqa: BLE001
            last = e
    raise RuntimeError(f"download TikTok fallito: {last}")


def _gallerydl(url, out, cookies):
    from gallery_dl import config, job

    _set_state("Scarico le immagini…", None)
    config.clear()
    config.set((), "base-directory", out)
    config.set((), "directory", [])
    config.set(("output",), "mode", "null")
    config.set(("output",), "progress", False)
    config.set(("extractor",), "image-range", "1-50")
    if cookies:
        config.set(("extractor",), "cookies", cookies)
    status = job.DownloadJob(url).run()
    if status and not _collect(out):
        raise RuntimeError(f"gallery-dl non ha trovato contenuti (codice {status})")


_SPLIT = re.compile(r"^(?P<base>.+)\.f[^.]+\.(?P<ext>[^.]+)$")


def _describe(files):
    """Raggruppa le coppie video+audio separate (nome.fXXX.mp4 + nome.fYYY.m4a) da unire nell'app."""
    groups = {}
    result = []
    used = set()
    for v, (a, merged) in PAIRS.items():
        if v in files and a in files:
            result.append({"path": v, "audio": a, "merged": merged, "kind": "video"})
            used.update((v, a))
    for p in files:
        if p in used:
            continue
        m = _SPLIT.match(p)
        if m:
            groups.setdefault(m.group("base"), []).append(p)
        else:
            result.append({"path": p, "kind": _kind(p)})
    for base, parts in groups.items():
        audio = [p for p in parts if p.lower().endswith((".m4a", ".mp3", ".aac"))]
        video = [p for p in parts if _kind(p) == "video"]
        if video and audio:
            result.append({"path": video[0], "audio": audio[0], "merged": base + ".mp4", "kind": "video"})
        else:
            result.extend({"path": p, "kind": _kind(p)} for p in parts)
    return sorted(result, key=lambda d: d["path"])


_IG_RE = re.compile(r"https?://(?:[\w-]+\.)*(?:instagram\.com|instagr\.am)/", re.I)
_IG_STORY_RE = re.compile(r"instagram\.com/(?:stories|s)/", re.I)


def _order(url, use_account=False):
    """Per i post con foto/caroselli gallery-dl è migliore; per i video yt-dlp."""
    u = url.lower()
    gallery_first = (
        ("instagram.com/p/" in u)
        or ("tiktok.com" in u and "/photo/" in u)
        or ("pinterest." in u)
        or ("pin.it/" in u)
        or ("imgur.com" in u)
        or ("flickr.com" in u)
    )
    a, b = ("yt-dlp", _ytdlp), ("gallery-dl", _gallerydl)
    if "tiktok.com/" in u:
        return (("tiktok", _tiktok_direct), a, b)
    if _IG_RE.match(u) and not use_account:
        # senza account gallery-dl viene sempre respinto: non lo provo, per fare meno richieste
        if "/p/" in u:
            return (("instagram", _instagram_public),)
        return (a, ("instagram foto", _ytdlp_images))
    if "instagram.com/p/" in u:
        # gallery-dl è il migliore per i caroselli ma vuole il login; altrimenti foto + video "pubblici"
        return (b, ("instagram", _instagram_public))
    if "instagram.com/" in u:
        return (a, b, ("instagram foto", _ytdlp_images))
    return (b, a) if gallery_first else (a, b)


def _has_ig_session(path):
    """True se il file dei cookie contiene la sessione di Instagram."""
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                c = line.rstrip("\r\n").split("\t")
                if len(c) >= 7 and c[0].lower().endswith("instagram.com") and c[5] == "sessionid" and c[6]:
                    return True
    except OSError:
        pass
    return False


def _copy_cookies(src, dst, with_instagram):
    """Copia i cookie; quelli di Instagram solo se l'utente ha accettato di usare il suo account."""
    with open(src, encoding="utf-8") as f, open(dst, "w", encoding="utf-8") as g:
        for line in f:
            domain = line.split("\t")[0].lower().replace("#httponly_", "")
            if with_instagram or not domain.endswith("instagram.com"):
                g.write(line)


def _run_with_cookies(fn, url, out, cookies, use_account=False):
    """Ogni estrattore lavora su una copia dei cookie: yt-dlp riscrive il file alla fine e, se il sito
    annulla la sessione, quelli dopo partirebbero senza login.
    Ritorna True se Instagram ha annullato la sessione che gli abbiamo passato."""
    if not cookies:
        fn(url, out, None)
        return False
    tmp = f"{cookies}.{uuid.uuid4().hex[:8]}.tmp"
    _copy_cookies(cookies, tmp, use_account)
    had = _has_ig_session(tmp)
    try:
        fn(url, out, tmp)
    except BaseException as e:  # noqa: BLE001
        e.ig_session_lost = had and not _has_ig_session(tmp)
        raise
    finally:
        lost = had and not _has_ig_session(tmp)
        try:
            os.remove(tmp)
        except OSError:
            pass
    return lost


_IG_RATE_LIMIT = "exceeded the rate-limit"


def _friendly(errors, url="", session_lost=False, use_account=False, has_account=False):
    text = " | ".join(errors)
    low = text.lower()
    is_ig = bool(_IG_RE.match(url))
    if is_ig and not use_account:
        if _IG_RATE_LIMIT in low:
            return ("Instagram ha bloccato per un po' i download senza account: ne hai fatti troppi di fila. "
                    "Riprova più tardi.\n\nDettagli: " + text[:400])
        msg = "Instagram non mostra questo contenuto a chi non è collegato"
        msg += "." if _IG_STORY_RE.search(url) else ", oppure il post non esiste più."
        if not has_account:
            msg += (" Per scaricarlo serve l'accesso in Impostazioni, ma Instagram può limitare gli account "
                    "usati così: meglio un account secondario.")
        return msg + ("\n\nDettagli: " + text[:400] if text else "")
    if is_ig and session_lost:
        return ("Instagram ha rifiutato l'accesso salvato: la sessione è scaduta o è stata annullata, anche se "
                "l'app ti mostra ancora collegato. Vai in Impostazioni, scorri a sinistra su Instagram › Esci, "
                "poi accedi di nuovo e riprova.\n\nDettagli: " + text[:400])
    if is_ig and ("codice 4" in low or "empty media" in low or "nessun" in low):
        return ("Instagram non ha mostrato questo contenuto nemmeno con il tuo account: potrebbe essere privato, "
                "scaduto o eliminato.\n\nDettagli: " + text[:400])
    if "login" in low or "log in" in low or "cookies" in low or "private" in low or "401" in low:
        return ("Questo contenuto richiede l'accesso. Vai in Impostazioni › Accedi "
                "e fai il login al sito, poi riprova.\n\nDettagli: " + text[:400])
    if "unsupported url" in low:
        return "Questo sito non è supportato.\n\nDettagli: " + text[:400]
    return text[:800] or "Nessun file trovato a questo link."


def download(arg):
    try:
        a = json.loads(arg)
        url = _extract_url(a.get("url", ""))
        if not url:
            return _err("Non ho trovato nessun link nel testo incollato.")
        _set_state("Apro il link…", None)
        url = _resolve_share(url)
        cookies = a.get("cookies") or None
        if cookies and not os.path.exists(cookies):
            cookies = None

        # Instagram: di base senza account (può limitarlo); lo uso solo se l'utente lo conferma nell'app.
        use_account = bool(a.get("use_account"))
        has_account = bool(cookies) and _has_ig_session(cookies)
        use_account = use_account and has_account

        def fail(errors, session_lost=False):
            text = _friendly(errors, url, session_lost, use_account, has_account)
            ask = (bool(_IG_RE.match(url)) and has_account and not use_account
                   and _IG_RATE_LIMIT not in " ".join(errors).lower())
            return json.dumps({"ok": False, "error": text, "needs_account": ask})

        if _IG_STORY_RE.search(url) and not use_account:
            _set_state("", None)
            return fail([])  # le storie richiedono sempre l'accesso: inutile provare

        out = os.path.join(a["out"], uuid.uuid4().hex[:10])
        os.makedirs(out, exist_ok=True)
        errors = []
        session_lost = False
        unplayable = None  # file scaricati ma con un codec che iPhone non apre: li tengo come ultima scelta
        WARNINGS.clear()
        PAIRS.clear()
        for name, fn in _order(url, use_account):
            _set_state("Analizzo il link…", None)
            try:
                session_lost |= _run_with_cookies(fn, url, out, cookies, use_account)
                if not _collect(out):
                    errors.append(f"{name}: nessun file scaricato")
            except BaseException as e:  # noqa: BLE001  (anche SystemExit)
                traceback.print_exc()
                session_lost |= getattr(e, "ig_session_lost", False)
                text = str(e)
                if not text or text == "None":
                    text = "link non riconosciuto" if type(e).__name__ == "NoExtractorError" else type(e).__name__
                errors.append(f"{name}: {text}")
            files = _collect(out)
            if any(_is_mpegts(p) for p in files if _kind(p) == "video"):
                errors.append(f"{name}: il sito fornisce solo un flusso HLS che senza ffmpeg non è convertibile")
                files = []
            bad = _bad_codecs(files)
            if files and not bad:
                if unplayable:
                    shutil.rmtree(out + ".riserva", ignore_errors=True)
                _set_state("", None)
                return _ok(files=_describe(files), warning=" ".join(WARNINGS))
            if bad and not unplayable:
                os.rename(out, out + ".riserva")
                unplayable = (bad, dict(PAIRS))
            PAIRS.clear()
            WARNINGS.clear()
            shutil.rmtree(out, ignore_errors=True)
            os.makedirs(out, exist_ok=True)

        shutil.rmtree(out, ignore_errors=True)
        if unplayable:
            os.rename(out + ".riserva", out)
            PAIRS.update(unplayable[1])
            _set_state("", None)
            return _ok(files=_describe(_collect(out)), convertible=True,
                       warning=f"Il sito offre questo video solo in formato {', '.join(unplayable[0])}.")
        _set_state("", None)
        return fail(errors, session_lost)
    except BaseException as e:  # noqa: BLE001
        traceback.print_exc()
        _set_state("", None)
        return _err(f"Errore interno: {e}")


# --------------------------------------------------------------------------- aggiornamento

def _latest_wheel(pkg):
    with urllib.request.urlopen(f"https://pypi.org/pypi/{pkg}/json", timeout=30) as r:
        data = json.load(r)
    for f in data["urls"]:
        if f["packagetype"] == "bdist_wheel" and f["filename"].endswith("-py3-none-any.whl"):
            return data["info"]["version"], f["url"]
    raise RuntimeError(f"Nessun pacchetto compatibile per {pkg}")


def update(_arg=""):
    """Scarica le ultime versioni di yt-dlp e gallery-dl (attive al prossimo avvio)."""
    try:
        got = {}
        for pkg, fname in (("yt-dlp", "yt_dlp.whl"), ("gallery-dl", "gallery_dl.whl")):
            ver, url = _latest_wheel(pkg)
            tmp = os.path.join(UPDATES_DIR, fname + ".tmp")
            with urllib.request.urlopen(url, timeout=120) as r, open(tmp, "wb") as f:
                shutil.copyfileobj(r, f)
            os.replace(tmp, os.path.join(UPDATES_DIR, fname))
            got[pkg] = ver
        return _ok(updated=got)
    except Exception as e:  # noqa: BLE001
        traceback.print_exc()
        return _err(f"Aggiornamento fallito: {e}")


def reset_updates(_arg=""):
    shutil.rmtree(UPDATES_DIR, ignore_errors=True)
    os.makedirs(UPDATES_DIR, exist_ok=True)
    return _ok()
