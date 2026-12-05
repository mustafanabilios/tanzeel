#!/usr/bin/env python3
"""App Store Connect helper used by .github/workflows/appstore.yml.

  python tools/asc.py dump                 -> appstore/dump.json (current metadata)
  python tools/asc.py apply  VERSION BUILD -> create/update the version, text, media, build
  python tools/asc.py submit VERSION       -> submit that version for review

Text comes from appstore/metadata/<locale>/*.txt, media from
appstore/screenshots/<locale>/*.png and appstore/previews/<locale>/*.mp4.
"""
import base64, hashlib, json, os, pathlib, re, sys, time, urllib.error, urllib.request
import jwt

API = "https://api.appstoreconnect.apple.com"
BUNDLE = "com.mustafanabil.tanzeel"
ROOT = pathlib.Path(__file__).resolve().parent.parent / "appstore"
_token = {"v": None, "t": 0}


def token():
    if _token["v"] and time.time() - _token["t"] < 900:
        return _token["v"]
    k = os.environ["ASC_PRIVATE_KEY"].replace("\r\n", "\n").replace("\r", "\n").replace("\\n", "\n").strip()
    m = re.search(r"-----BEGIN ([A-Z ]*PRIVATE KEY)-----(.*)-----END \1-----", k, re.S)
    if not m:
        raise SystemExit("ASC_PRIVATE_KEY is not a PEM private key")
    body = re.sub(r"\s+", "", m.group(2))
    pem = "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (
        m.group(1), "\n".join(body[i:i + 64] for i in range(0, len(body), 64)), m.group(1))
    now = int(time.time())
    _token["v"] = jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 1100,
                              "aud": "appstoreconnect-v1"}, pem, algorithm="ES256",
                             headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})
    _token["t"] = now
    return _token["v"]


def call(method, path, payload=None, ok404=False):
    url = path if path.startswith("http") else API + path
    for attempt in range(4):
        req = urllib.request.Request(url, method=method,
                                     data=json.dumps(payload).encode() if payload is not None else None,
                                     headers={"Authorization": "Bearer " + token(),
                                              "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            body = e.read().decode()
            if e.code == 404 and ok404:
                return None
            if e.code in (429, 500, 502, 503) and attempt < 3:
                time.sleep(5 * (attempt + 1))
                continue
            raise SystemExit("%s %s -> %s\n%s" % (method, path, e.code, body))


def get_all(path):
    out, nxt = [], path
    while nxt:
        r = call("GET", nxt)
        out += r.get("data", [])
        nxt = r.get("links", {}).get("next")
    return out


def app():
    apps = call("GET", "/v1/apps?filter[bundleId]=%s" % BUNDLE)["data"]
    if not apps:
        raise SystemExit("app not found")
    return apps[0]


def dump():
    a = app()
    aid = a["id"]
    out = {"app": a["attributes"], "appInfos": [], "versions": []}
    for info in get_all("/v1/apps/%s/appInfos" % aid):
        locs = get_all("/v1/appInfos/%s/appInfoLocalizations" % info["id"])
        cats = {}
        for rel in ("primaryCategory", "secondaryCategory"):
            r = call("GET", "/v1/appInfos/%s/%s" % (info["id"], rel), ok404=True)
            cats[rel] = (r or {}).get("data", {}) and r["data"]["id"]
        out["appInfos"].append({"id": info["id"], "attributes": info["attributes"], "categories": cats,
                                "localizations": [l["attributes"] for l in locs]})
    for v in get_all("/v1/apps/%s/appStoreVersions?filter[platform]=IOS&limit=10" % aid):
        entry = {"id": v["id"], "attributes": v["attributes"], "localizations": []}
        for l in get_all("/v1/appStoreVersions/%s/appStoreVersionLocalizations" % v["id"]):
            loc = {"attributes": l["attributes"], "screenshotSets": {}, "previewSets": {}}
            for s in get_all("/v1/appStoreVersionLocalizations/%s/appScreenshotSets" % l["id"]):
                shots = get_all("/v1/appScreenshotSets/%s/appScreenshots" % s["id"])
                loc["screenshotSets"][s["attributes"]["screenshotDisplayType"]] = [
                    {k: x["attributes"].get(k) for k in ("fileName", "imageAsset")} for x in shots]
            for s in get_all("/v1/appStoreVersionLocalizations/%s/appPreviewSets" % l["id"]):
                loc["previewSets"][s["attributes"]["previewType"]] = len(
                    get_all("/v1/appPreviewSets/%s/appPreviews" % s["id"]))
            entry["localizations"].append(loc)
        rd = call("GET", "/v1/appStoreVersions/%s/appStoreReviewDetail" % v["id"], ok404=True)
        if rd and rd.get("data"):
            entry["reviewDetail"] = {k: rd["data"]["attributes"].get(k) for k in
                                     ("demoAccountRequired", "notes")}
        b = call("GET", "/v1/appStoreVersions/%s/build" % v["id"], ok404=True)
        entry["build"] = (b or {}).get("data") and b["data"]["attributes"].get("version")
        out["versions"].append(entry)
    out["builds"] = [{"version": b["attributes"]["version"],
                      "processingState": b["attributes"]["processingState"],
                      "uploaded": b["attributes"]["uploadedDate"]}
                     for b in call("GET", "/v1/builds?filter[app]=%s&sort=-uploadedDate&limit=5" % aid)["data"]]
    ROOT.mkdir(exist_ok=True)
    (ROOT / "dump.json").write_text(json.dumps(out, ensure_ascii=False, indent=2))
    print(json.dumps(out, ensure_ascii=False, indent=2)[:6000])


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "dump"
    {"dump": dump}[cmd](*sys.argv[2:])
