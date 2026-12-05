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
        b = call("GET", "/v1/appStoreVersions/%s/build" % v["id"], ok404=True)
        entry["build"] = (b or {}).get("data") and b["data"]["attributes"].get("version")
        out["versions"].append(entry)
    out["builds"] = [{"version": b["attributes"]["version"],
                      "processingState": b["attributes"]["processingState"],
                      "uploaded": b["attributes"]["uploadedDate"]}
                     for b in call("GET", "/v1/builds?filter[app]=%s&sort=-uploadedDate&limit=5" % aid)["data"]]
    for v in out["versions"]:
        rd = call("GET", "/v1/appStoreVersions/%s/appStoreReviewDetail" % v["id"], ok404=True)
        if rd and rd.get("data"):
            v["reviewDetail"] = rd["data"]["attributes"]
    ROOT.mkdir(exist_ok=True)
    (ROOT / "dump.json").write_text(json.dumps(out, ensure_ascii=False, indent=2))
    # Logs are the only channel we can read back: print everything, one line per chunk.
    for line in json.dumps(out, ensure_ascii=False, indent=1).splitlines():
        print(line)


# ---------------------------------------------------------------- apply

LOCALES = {"ar": "ar-SA", "en": "en-US"}
SHOT_TYPE = "APP_IPHONE_67"
PREVIEW_TYPE = "IPHONE_67"
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED",
            "INVALID_BINARY", "WAITING_FOR_REVIEW", "READY_FOR_REVIEW"}


def text(locale_dir, name):
    f = locale_dir / (name + ".txt")
    return f.read_text().strip() if f.exists() else None


def editable_version(aid, version):
    versions = get_all("/v1/apps/%s/appStoreVersions?filter[platform]=IOS&limit=20" % aid)
    for v in versions:
        if v["attributes"]["versionString"] == version:
            return v
    for v in versions:
        if v["attributes"]["appStoreState"] in EDITABLE:
            call("PATCH", "/v1/appStoreVersions/" + v["id"], {"data": {
                "type": "appStoreVersions", "id": v["id"], "attributes": {"versionString": version}}})
            print("renamed editable version to", version)
            return v
    v = call("POST", "/v1/appStoreVersions", {"data": {"type": "appStoreVersions",
        "attributes": {"platform": "IOS", "versionString": version, "releaseType": "AFTER_APPROVAL"},
        "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}})["data"]
    print("created version", version)
    return v


def upload_asset(kind, parent_rel, parent_type, parent_id, path, extra=None):
    """kind = appScreenshots | appPreviews"""
    data = path.read_bytes()
    attrs = {"fileName": path.name, "fileSize": len(data)}
    attrs.update(extra or {})
    res = call("POST", "/v1/" + kind, {"data": {"type": kind, "attributes": attrs,
        "relationships": {parent_rel: {"data": {"type": parent_type, "id": parent_id}}}}})["data"]
    for op in res["attributes"]["uploadOperations"]:
        chunk = data[op["offset"]:op["offset"] + op["length"]]
        req = urllib.request.Request(op["url"], method=op["method"], data=chunk,
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        with urllib.request.urlopen(req, timeout=300) as r:
            r.read()
    call("PATCH", "/v1/%s/%s" % (kind, res["id"]), {"data": {"type": kind, "id": res["id"], "attributes": {
        "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
    print("uploaded", kind, path.name)
    return res["id"]


def replace_screenshots(loc_id, files):
    sets = get_all("/v1/appStoreVersionLocalizations/%s/appScreenshotSets" % loc_id)
    target = next((x for x in sets if x["attributes"]["screenshotDisplayType"] == SHOT_TYPE), None)
    if not target:
        target = call("POST", "/v1/appScreenshotSets", {"data": {"type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": SHOT_TYPE},
            "relationships": {"appStoreVersionLocalization": {"data": {
                "type": "appStoreVersionLocalizations", "id": loc_id}}}}})["data"]
    for old in get_all("/v1/appScreenshotSets/%s/appScreenshots" % target["id"]):
        call("DELETE", "/v1/appScreenshots/" + old["id"])
    ids = [upload_asset("appScreenshots", "appScreenshotSet", "appScreenshotSets", target["id"], f) for f in files]
    call("PATCH", "/v1/appScreenshotSets/%s/relationships/appScreenshots" % target["id"],
         {"data": [{"type": "appScreenshots", "id": i} for i in ids]})


def replace_previews(loc_id, files):
    sets = get_all("/v1/appStoreVersionLocalizations/%s/appPreviewSets" % loc_id)
    target = next((x for x in sets if x["attributes"]["previewType"] == PREVIEW_TYPE), None)
    if not target:
        target = call("POST", "/v1/appPreviewSets", {"data": {"type": "appPreviewSets",
            "attributes": {"previewType": PREVIEW_TYPE},
            "relationships": {"appStoreVersionLocalization": {"data": {
                "type": "appStoreVersionLocalizations", "id": loc_id}}}}})["data"]
    for old in get_all("/v1/appPreviewSets/%s/appPreviews" % target["id"]):
        call("DELETE", "/v1/appPreviews/" + old["id"])
    for f in files:
        upload_asset("appPreviews", "appPreviewSet", "appPreviewSets", target["id"], f,
                     {"mimeType": "video/mp4", "previewFrameTimeCode": "00:00:03:00"})


def wait_media(loc_ids):
    """Fail loudly if Apple rejects an image or video after upload."""
    for _ in range(60):
        pending, failed = 0, []
        for loc_id in loc_ids:
            for s in get_all("/v1/appStoreVersionLocalizations/%s/appScreenshotSets" % loc_id):
                for x in get_all("/v1/appScreenshotSets/%s/appScreenshots" % s["id"]):
                    st = (x["attributes"].get("assetDeliveryState") or {})
                    if st.get("state") in ("UPLOAD_COMPLETE", "AWAITING_UPLOAD"): pending += 1
                    if st.get("state") == "FAILED": failed.append((x["attributes"]["fileName"], st.get("errors")))
            for s in get_all("/v1/appStoreVersionLocalizations/%s/appPreviewSets" % loc_id):
                for x in get_all("/v1/appPreviewSets/%s/appPreviews" % s["id"]):
                    st = (x["attributes"].get("assetDeliveryState") or {})
                    if st.get("state") in ("UPLOAD_COMPLETE", "AWAITING_UPLOAD"): pending += 1
                    if st.get("state") == "FAILED": failed.append((x["attributes"]["fileName"], st.get("errors")))
        if failed:
            raise SystemExit("media rejected: %s" % failed)
        if not pending:
            print("all media processed")
            return
        print("waiting for media processing:", pending)
        time.sleep(20)
    print("media still processing (continuing)")


def attach_build(aid, vid, version, build):
    for _ in range(40):
        builds = call("GET", "/v1/builds?filter[app]=%s&filter[version]=%s&filter[preReleaseVersion.version]=%s"
                      % (aid, build, version))["data"]
        if builds and builds[0]["attributes"]["processingState"] == "VALID":
            b = builds[0]
            if b["attributes"].get("usesNonExemptEncryption") is None:
                call("PATCH", "/v1/builds/" + b["id"], {"data": {"type": "builds", "id": b["id"],
                     "attributes": {"usesNonExemptEncryption": False}}})
            call("PATCH", "/v1/appStoreVersions/%s/relationships/build" % vid,
                 {"data": {"type": "builds", "id": b["id"]}})
            print("attached build", version, build)
            return
        print("build not ready yet:", builds and builds[0]["attributes"]["processingState"])
        time.sleep(30)
    raise SystemExit("build %s (%s) not found / not valid" % (build, version))


def apply(version, build):
    a = app()
    aid = a["id"]
    v = editable_version(aid, version)
    vid = v["id"]
    meta = ROOT / "metadata"

    copyright_ = (meta / "copyright.txt")
    attrs = {"releaseType": "AFTER_APPROVAL"}
    if copyright_.exists():
        attrs["copyright"] = copyright_.read_text().strip()
    call("PATCH", "/v1/appStoreVersions/" + vid, {"data": {"type": "appStoreVersions", "id": vid,
                                                            "attributes": attrs}})

    # App-level name/subtitle live on the editable appInfo.
    infos = get_all("/v1/apps/%s/appInfos" % aid)
    info = next((i for i in infos if i["attributes"]["state"] != "READY_FOR_DISTRIBUTION"), None)
    existing = {l["attributes"]["locale"]: l for l in get_all("/v1/appStoreVersions/%s/appStoreVersionLocalizations" % vid)}
    loc_ids = []
    for short, locale in LOCALES.items():
        d = meta / short
        if not d.exists():
            continue
        fields = {k: text(d, f) for k, f in (("description", "description"), ("keywords", "keywords"),
                                             ("promotionalText", "promotional_text"), ("whatsNew", "whats_new"),
                                             ("supportUrl", "support_url"), ("marketingUrl", "marketing_url"))}
        fields = {k: val for k, val in fields.items() if val}
        if locale in existing:
            lid = existing[locale]["id"]
            call("PATCH", "/v1/appStoreVersionLocalizations/" + lid, {"data": {
                "type": "appStoreVersionLocalizations", "id": lid, "attributes": fields}})
        else:
            fields["locale"] = locale
            lid = call("POST", "/v1/appStoreVersionLocalizations", {"data": {
                "type": "appStoreVersionLocalizations", "attributes": fields,
                "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})["data"]["id"]
        loc_ids.append(lid)
        print("text updated", locale)

        if info:
            for il in get_all("/v1/appInfos/%s/appInfoLocalizations" % info["id"]):
                if il["attributes"]["locale"] == locale:
                    ia = {k: text(d, f) for k, f in (("name", "name"), ("subtitle", "subtitle"))}
                    ia = {k: val for k, val in ia.items() if val}
                    if ia:
                        call("PATCH", "/v1/appInfoLocalizations/" + il["id"], {"data": {
                            "type": "appInfoLocalizations", "id": il["id"], "attributes": ia}})
                        print("name/subtitle updated", locale)

        shots = sorted((ROOT / "screenshots" / short).glob("*.png"))
        if shots:
            replace_screenshots(lid, shots)
        previews = sorted((ROOT / "previews" / short).glob("*.mp4"))
        if previews:
            replace_previews(lid, previews)

    notes = meta / "review_notes.txt"
    if notes.exists():
        rd = call("GET", "/v1/appStoreVersions/%s/appStoreReviewDetail" % vid, ok404=True)
        if rd and rd.get("data"):
            call("PATCH", "/v1/appStoreReviewDetails/" + rd["data"]["id"], {"data": {
                "type": "appStoreReviewDetails", "id": rd["data"]["id"],
                "attributes": {"notes": notes.read_text().strip()}}})
        print("review notes updated")

    attach_build(aid, vid, version, build)
    wait_media(loc_ids)


def submit(version):
    a = app()
    aid = a["id"]
    v = next(x for x in get_all("/v1/apps/%s/appStoreVersions?filter[platform]=IOS&limit=20" % aid)
             if x["attributes"]["versionString"] == version)
    subs = get_all("/v1/reviewSubmissions?filter[app]=%s&filter[platform]=IOS&filter[state]=READY_FOR_REVIEW" % aid)
    sub = subs[0] if subs else call("POST", "/v1/reviewSubmissions", {"data": {"type": "reviewSubmissions",
        "attributes": {"platform": "IOS"},
        "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}})["data"]
    items = get_all("/v1/reviewSubmissions/%s/items" % sub["id"])
    if not items:
        call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems",
            "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
                              "appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
    r = call("PATCH", "/v1/reviewSubmissions/" + sub["id"], {"data": {"type": "reviewSubmissions",
             "id": sub["id"], "attributes": {"submitted": True}}})
    print("submitted for review:", r["data"]["attributes"].get("state"))


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "dump"
    {"dump": dump, "apply": apply, "submit": submit}[cmd](*sys.argv[2:])
