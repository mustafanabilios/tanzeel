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

LOCALES = {"ar": "ar-SA", "en": "en-US", "es": "es-ES", "mx": "es-MX", "pt": "pt-BR", "fr": "fr-FR",
           "de": "de-DE", "tr": "tr", "id": "id"}
SITE = "https://mnapp.pages.dev/"  # his site for all his apps (since 2026-12-31)


def page(locale, name=""):
    """Tanzeel's page there, in Arabic for the Arabic listing: "privacy", "support" or the app itself."""
    return SITE + ("ar/" if locale.startswith("ar") else "") + "tanzeel" + ("/" + name if name else "")


SHOT_TYPE = "APP_IPHONE_67"
PAD_TYPE = "APP_IPAD_PRO_3GEN_129"  # 13-inch, 2064x2752 or 2752x2064: appstore/screenshots-ipad/<locale>
PREVIEW_TYPE = "IPHONE_67"
# Only versions nobody is reviewing may be renamed to the new version number.
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}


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


def replace_screenshots(loc_id, files, kind=None):
    kind = kind or SHOT_TYPE
    sets = get_all("/v1/appStoreVersionLocalizations/%s/appScreenshotSets" % loc_id)
    target = next((x for x in sets if x["attributes"]["screenshotDisplayType"] == kind), None)
    if not target:
        target = call("POST", "/v1/appScreenshotSets", {"data": {"type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": kind},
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
        fields.setdefault("supportUrl", page(locale, "support"))
        fields.setdefault("marketingUrl", page(locale))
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
            info_locs = get_all("/v1/appInfos/%s/appInfoLocalizations" % info["id"])
            if not any(il["attributes"]["locale"] == locale for il in info_locs):
                ia = {"locale": locale, "privacyPolicyUrl": page(locale, "privacy"),
                      "name": text(d, "name") or "Tanzeel Files", "subtitle": text(d, "subtitle")}
                call("POST", "/v1/appInfoLocalizations", {"data": {"type": "appInfoLocalizations",
                     "attributes": {k: v for k, v in ia.items() if v},
                     "relationships": {"appInfo": {"data": {"type": "appInfos", "id": info["id"]}}}}})
                print("app info localization created", locale)
            for il in info_locs:
                if il["attributes"]["locale"] == locale:
                    ia = {k: text(d, f) for k, f in (("name", "name"), ("subtitle", "subtitle"))}
                    ia = {k: val for k, val in ia.items() if val} | {"privacyPolicyUrl": page(locale, "privacy")}
                    if ia:
                        call("PATCH", "/v1/appInfoLocalizations/" + il["id"], {"data": {
                            "type": "appInfoLocalizations", "id": il["id"], "attributes": ia}})
                        print("name/subtitle updated", locale)

        shots = sorted((ROOT / "screenshots" / short).glob("*.png"))
        if shots:
            replace_screenshots(lid, shots)
        pads = sorted((ROOT / "screenshots-ipad" / short).glob("*.png"))
        if pads:
            replace_screenshots(lid, pads, PAD_TYPE)
        previews = sorted((ROOT / "previews" / short).glob("*.mp4"))
        if previews:
            replace_previews(lid, previews)
        else:
            # No preview for this language: search results then open on the first screenshots.
            for ps in get_all("/v1/appStoreVersionLocalizations/%s/appPreviewSets" % lid):
                for old in get_all("/v1/appPreviewSets/%s/appPreviews" % ps["id"]):
                    call("DELETE", "/v1/appPreviews/" + old["id"])
                    print("preview removed", locale)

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


def precheck(version):
    """Fail loudly before submitting if anything Apple needs for Pro is missing."""
    a = app(); aid = a["id"]; bad = []
    v = next(x for x in get_all("/v1/apps/%s/appStoreVersions?filter[platform]=IOS&limit=20" % aid)
             if x["attributes"]["versionString"] == version)
    print("version", version, v["attributes"]["appStoreState"])
    b = call("GET", "/v1/appStoreVersions/%s/build" % v["id"], ok404=True)
    if not b or not b.get("data"): bad.append("no build attached")
    else:
        ba = b["data"]["attributes"]; print("build", ba.get("version"), ba.get("processingState"))
        if ba.get("processingState") != "VALID": bad.append("build not VALID")
    for loc in get_all("/v1/appStoreVersions/%s/appStoreVersionLocalizations" % v["id"]):
        d = loc["attributes"].get("description") or ""
        if "stdeula" not in d and loc["attributes"]["locale"] in ("en-US", "ar-SA"):
            bad.append("no Terms of Use link in description " + loc["attributes"]["locale"])
        if loc["attributes"]["locale"] in ("en-US", "ar-SA"):
            # Since 2.1 the app runs on the iPad, and Apple wants pictures of it there.
            kinds = [x["attributes"]["screenshotDisplayType"] for x in get_all("/v1/appStoreVersionLocalizations/%s/appScreenshotSets" % loc["id"])
                     if get_all("/v1/appScreenshotSets/%s/appScreenshots" % x["id"])]
            print("pictures", loc["attributes"]["locale"], kinds)
            if PAD_TYPE not in kinds: bad.append("no iPad pictures " + loc["attributes"]["locale"])
    for url in (page("en", "privacy"), page("ar", "privacy"), page("en", "support"), page("ar", "support"), "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"):
        try:
            code = urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"}), timeout=20).status
        except Exception as e:
            code = str(e)
        print("url", url, code)
        if code != 200: bad.append("link not reachable " + url)
    groups = get_all("/v1/apps/%s/subscriptionGroups" % aid)
    items = []
    for g in groups:
        gl = [l["attributes"]["locale"] for l in get_all("/v1/subscriptionGroups/%s/subscriptionGroupLocalizations" % g["id"])]
        print("group", g["attributes"]["referenceName"], "localizations", gl)
        if "en-US" not in gl: bad.append("subscription group has no en-US display name")
        for sb in get_all("/v1/subscriptionGroups/%s/subscriptions" % g["id"]):
            at = sb["attributes"]; sid = sb["id"]
            locs = get_all("/v1/subscriptions/%s/subscriptionLocalizations" % sid)
            shot = call("GET", "/v1/subscriptions/%s/appStoreReviewScreenshot" % sid, ok404=True)
            prices = call("GET", "/v1/subscriptions/%s/prices?limit=1" % sid, ok404=True)
            print("sub", at["productId"], at["state"], "locs", len(locs), "shot", bool(shot and shot.get("data")), "prices", bool(prices and prices.get("data")))
            if not locs: bad.append("no localization " + at["productId"])
            if not (shot and shot.get("data")): bad.append("no review screenshot " + at["productId"])
            if not (prices and prices.get("data")): bad.append("no price " + at["productId"])
            if at["state"] == "MISSING_METADATA": bad.append("missing metadata " + at["productId"])
            items.append(("sub", sid, at["productId"], at["state"]))
    for i in get_all("/v1/apps/%s/inAppPurchasesV2?limit=200" % aid):
        at = i["attributes"]; iid = i["id"]
        locs = get_all("/v2/inAppPurchases/%s/inAppPurchaseLocalizations" % iid)
        shot = call("GET", "/v2/inAppPurchases/%s/appStoreReviewScreenshot" % iid, ok404=True)
        print("iap", at["productId"], at["state"], "locs", len(locs), "shot", bool(shot and shot.get("data")))
        if not locs: bad.append("no localization " + at["productId"])
        if not (shot and shot.get("data")): bad.append("no review screenshot " + at["productId"])
        if at["state"] == "MISSING_METADATA": bad.append("missing metadata " + at["productId"])
        items.append(("iap", iid, at["productId"], at["state"]))
    if bad:
        print("BLOCKERS:"); [print(" -", x) for x in bad]
        raise SystemExit(1)
    print("precheck OK")
    return items


def submit(version):
    items_pro = precheck(version)
    for kind, pid, product, state in items_pro:
        if state != "READY_TO_SUBMIT":
            print("skip", product, state); continue
        if kind == "sub":
            r = call("POST", "/v1/subscriptionSubmissions", {"data": {"type": "subscriptionSubmissions",
                     "relationships": {"subscription": {"data": {"type": "subscriptions", "id": pid}}}}}, ok404=True)
        else:
            r = call("POST", "/v1/inAppPurchaseSubmissions", {"data": {"type": "inAppPurchaseSubmissions",
                     "relationships": {"inAppPurchaseV2": {"data": {"type": "inAppPurchases", "id": pid}}}}}, ok404=True)
        print("queued with version:", product, "ok" if r else "not accepted")
    _submit_version(version)


def _submit_version(version):
    a = app()
    aid = a["id"]
    v = next(x for x in get_all("/v1/apps/%s/appStoreVersions?filter[platform]=IOS&limit=20" % aid)
             if x["attributes"]["versionString"] == version)
    # Rejected: answer in the same submission, so Apple's message and our reply stay together.
    for sub in get_all("/v1/reviewSubmissions?filter[app]=%s&filter[platform]=IOS&filter[state]=UNRESOLVED_ISSUES" % aid):
        for it in get_all("/v1/reviewSubmissions/%s/items" % sub["id"]):
            print("item", it["id"], it["attributes"].get("state"))
            if it["attributes"].get("state") == "REJECTED":
                call("PATCH", "/v1/reviewSubmissionItems/" + it["id"], {"data": {"type": "reviewSubmissionItems",
                     "id": it["id"], "attributes": {"resolved": True}}})
        r = call("PATCH", "/v1/reviewSubmissions/" + sub["id"], {"data": {"type": "reviewSubmissions",
                 "id": sub["id"], "attributes": {"submitted": True}}})
        print("resubmitted for review:", r["data"]["attributes"].get("state"))
        return
    subs = get_all("/v1/reviewSubmissions?filter[app]=%s&filter[platform]=IOS&filter[state]=READY_FOR_REVIEW" % aid)
    sub = subs[0] if subs else call("POST", "/v1/reviewSubmissions", {"data": {"type": "reviewSubmissions",
        "attributes": {"platform": "IOS"},
        "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}})["data"]
    for e in get_all("/v1/apps/%s/appEvents?limit=50" % aid):
        if e["attributes"].get("eventState") in ("DRAFT", "READY_FOR_REVIEW"):
            call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems",
                "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
                                  "appEvent": {"data": {"type": "appEvents", "id": e["id"]}}}}})
            print("event added to submission", e["attributes"]["referenceName"])
    items = [x for x in get_all("/v1/reviewSubmissions/%s/items" % sub["id"]) if x.get("relationships", {}).get("appStoreVersion")]
    if not items:
        call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems",
            "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
                              "appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
    r = call("PATCH", "/v1/reviewSubmissions/" + sub["id"], {"data": {"type": "reviewSubmissions",
             "id": sub["id"], "attributes": {"submitted": True}}})
    print("submitted for review:", r["data"]["attributes"].get("state"))




def unsubmit(version):
    """Pulls a version back from App Review so a new build can be attached."""
    import time
    a = app()
    aid = a["id"]
    v = next(x for x in get_all("/v1/apps/%s/appStoreVersions?filter[platform]=IOS&limit=20" % aid)
             if x["attributes"]["versionString"] == version)
    print("version state:", v["attributes"]["appStoreState"])
    for state in ("WAITING_FOR_REVIEW", "IN_REVIEW", "UNRESOLVED_ISSUES"):
        for sub in get_all("/v1/reviewSubmissions?filter[app]=%s&filter[platform]=IOS&filter[state]=%s" % (aid, state)):
            r = call("PATCH", "/v1/reviewSubmissions/" + sub["id"], {"data": {"type": "reviewSubmissions",
                     "id": sub["id"], "attributes": {"canceled": True}}})
            print("canceled submission", sub["id"], "->", r["data"]["attributes"].get("state") if r else "?")
    for _ in range(40):
        st = call("GET", "/v1/appStoreVersions/" + v["id"])["data"]["attributes"]["appStoreState"]
        print("version state:", st)
        if st in ("DEVELOPER_REJECTED", "PREPARE_FOR_SUBMISSION", "REJECTED", "METADATA_REJECTED"):
            return
        time.sleep(15)
    raise SystemExit("version did not leave review in time")


# ---------------------------------------------------------------- in-app event (Pro launch)
EVENT = {
    "ref": "Tanzeel Pro launch",
    "publish": "2026-12-12T08:00:00Z", "start": "2026-12-14T08:00:00Z", "end": "2027-01-12T20:00:00Z",
    "locs": {
        "en-US": ("Tanzeel Pro Is Here", "16 lanes per file, plus overnight scheduling",
                  "Up to 16 connections per file, Wi-Fi-only scheduling, auto-sort, one-tap unzip and a Face ID folder."),
        "ar-SA": ("وصل Tanzeel Pro", "حتى 16 اتصال للملف، وجدولة ليلية",
                  "حتى 16 اتصال للملف، جدولة على الواي فاي، ترتيب تلقائي، فك ZIP بلمسة، ومجلد خاص بـ Face ID."),
    },
}


def upload_event_asset(loc_id, path, kind):
    data = path.read_bytes()
    res = call("POST", "/v1/appEventScreenshots", {"data": {"type": "appEventScreenshots",
        "attributes": {"fileName": path.name, "fileSize": len(data), "appEventAssetType": kind},
        "relationships": {"appEventLocalization": rel("appEventLocalizations", loc_id)}}})["data"]
    for op in res["attributes"]["uploadOperations"]:
        req = urllib.request.Request(op["url"], method=op["method"], data=data[op["offset"]:op["offset"] + op["length"]],
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        with urllib.request.urlopen(req, timeout=300) as r:
            r.read()
    call("PATCH", "/v1/appEventScreenshots/" + res["id"], {"data": {"type": "appEventScreenshots",
         "id": res["id"], "attributes": {"uploaded": True}}})
    print("event asset", kind, loc_id)


def event():
    a = app(); aid = a["id"]
    for loc, (n, sd, ld) in EVENT["locs"].items():
        assert len(n) <= 30 and len(sd) <= 50 and len(ld) <= 120, (loc, len(n), len(sd), len(ld))
    found = [e for e in get_all("/v1/apps/%s/appEvents?limit=50" % aid) if e["attributes"]["referenceName"] == EVENT["ref"]]
    if found:
        eid = found[0]["id"]; print("event exists", found[0]["attributes"].get("eventState"))
        call("PATCH", "/v1/appEvents/" + eid, {"data": {"type": "appEvents", "id": eid, "attributes": {"deepLink": "tanzeel://pro"}}})
    else:
        terr = [t["id"] for t in get_all("/v1/territories?limit=200")]
        eid = call("POST", "/v1/appEvents", {"data": {"type": "appEvents", "attributes": {
            "referenceName": EVENT["ref"], "badge": "MAJOR_UPDATE", "deepLink": "tanzeel://pro", "primaryLocale": "en-US",
            "priority": "HIGH", "purpose": "APPROPRIATE_FOR_ALL_USERS",
            "purchaseRequirement": "IN_APP_PURCHASE",
            "territorySchedules": [{"territories": terr, "publishStart": EVENT["publish"],
                                    "eventStart": EVENT["start"], "eventEnd": EVENT["end"]}]},
            "relationships": {"app": rel("apps", aid)}}})["data"]["id"]
        print("event created", eid)
    have = {l["attributes"]["locale"]: l["id"] for l in get_all("/v1/appEvents/%s/localizations" % eid)}
    base = pathlib.Path(__file__).resolve().parent.parent / "appstore" / "event"
    for loc, (n, sd, ld) in EVENT["locs"].items():
        attrs = {"name": n, "shortDescription": sd, "longDescription": ld}
        if loc in have:
            lid = have[loc]
            call("PATCH", "/v1/appEventLocalizations/" + lid, {"data": {"type": "appEventLocalizations", "id": lid, "attributes": attrs}})
        else:
            attrs["locale"] = loc
            lid = call("POST", "/v1/appEventLocalizations", {"data": {"type": "appEventLocalizations", "attributes": attrs,
                       "relationships": {"appEvent": rel("appEvents", eid)}}})["data"]["id"]
        shots = get_all("/v1/appEventLocalizations/%s/appEventScreenshots" % lid)
        kinds = {x["attributes"].get("appEventAssetType") for x in shots}
        if "EVENT_CARD" not in kinds: upload_event_asset(lid, base / "event-card.png", "EVENT_CARD")
        if "EVENT_DETAILS_PAGE" not in kinds: upload_event_asset(lid, base / "event-details.png", "EVENT_DETAILS_PAGE")
        print("event localization ready", loc)
    print("event state", call("GET", "/v1/appEvents/" + eid)["data"]["attributes"].get("eventState"))



# ---------------------------------------------------------------- in-app purchases (Pro 1.2)

PRO = {
    "group": "Tanzeel Pro",
    "subs": [
        {"id": "com.mustafanabil.tanzeel.pro.annual", "name": "Pro Yearly", "period": "ONE_YEAR", "level": 1,
         "usd": "14.99", "trial": "ONE_WEEK",
         "loc": {"en-US": ("Tanzeel Pro Yearly", "Faster transfers and every Pro feature."),
                 "ar-SA": ("Tanzeel Pro سنوي", "نقل أسرع وكل ميزات Pro.")}},
        {"id": "com.mustafanabil.tanzeel.pro.monthly", "name": "Pro Monthly", "period": "ONE_MONTH", "level": 2,
         "usd": "2.99", "trial": None,
         "loc": {"en-US": ("Tanzeel Pro Monthly", "Faster transfers and every Pro feature."),
                 "ar-SA": ("Tanzeel Pro شهري", "نقل أسرع وكل ميزات Pro.")}},
    ],
    "iaps": [
        {"id": "com.mustafanabil.tanzeel.pro.lifetime", "name": "Pro Lifetime A", "usd": "29.99",
         "loc": {"en-US": ("Tanzeel Pro Lifetime", "Every Pro feature, one payment."),
                 "ar-SA": ("Tanzeel Pro مدى الحياة", "كل ميزات Pro بدفعة واحدة.")}},
        {"id": "com.mustafanabil.tanzeel.pro.lifetime.b", "name": "Pro Lifetime B", "usd": "9.99",
         "loc": {"en-US": ("Tanzeel Pro Lifetime", "Every Pro feature, one payment."),
                 "ar-SA": ("Tanzeel Pro مدى الحياة", "كل ميزات Pro بدفعة واحدة.")}},
    ],
}


def rel(t, i):
    return {"data": {"type": t, "id": i}}


def all_territories():
    return [t["id"] for t in get_all("/v1/territories?limit=200")]


def review_shot_path():
    for p in sorted((ROOT / "iap").glob("*.png")) + sorted((ROOT / "screenshots" / "en").glob("*.png")):
        return p
    return None


def upload_review_shot(kind, rel_name, rel_type, parent_id, existing, product_id=None):
    dedicated = (ROOT / "iap" / ("%s.png" % product_id)) if product_id else None
    if existing and dedicated and dedicated.exists():
        call("DELETE", "/v1/%s/%s" % (kind, existing["id"]))
        print("  old review screenshot removed")
    elif existing:
        return
    path = dedicated if dedicated and dedicated.exists() else review_shot_path()
    if not path:
        print("no review screenshot available")
        return
    data = path.read_bytes()
    res = call("POST", "/v1/" + kind, {"data": {"type": kind, "attributes": {"fileName": path.name, "fileSize": len(data)},
                                                "relationships": {rel_name: rel(rel_type, parent_id)}}})["data"]
    for op in res["attributes"]["uploadOperations"]:
        req = urllib.request.Request(op["url"], method=op["method"], data=data[op["offset"]:op["offset"] + op["length"]],
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        urllib.request.urlopen(req, timeout=300).read()
    call("PATCH", "/v1/%s/%s" % (kind, res["id"]), {"data": {"type": kind, "id": res["id"], "attributes": {
        "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
    print("  review screenshot uploaded")


def iap():
    aid = app()["id"]
    territories = all_territories()
    print("territories:", len(territories))

    # Subscription group
    groups = get_all("/v1/apps/%s/subscriptionGroups" % aid)
    group = next((g for g in groups if g["attributes"]["referenceName"] == PRO["group"]), None)
    if not group:
        group = call("POST", "/v1/subscriptionGroups", {"data": {"type": "subscriptionGroups",
            "attributes": {"referenceName": PRO["group"]}, "relationships": {"app": rel("apps", aid)}}})["data"]
        print("group created")
    gid = group["id"]
    have = {l["attributes"]["locale"] for l in get_all("/v1/subscriptionGroups/%s/subscriptionGroupLocalizations" % gid)}
    for locale in ("en-US", "ar-SA"):
        if locale not in have:
            call("POST", "/v1/subscriptionGroupLocalizations", {"data": {"type": "subscriptionGroupLocalizations",
                "attributes": {"name": "Tanzeel Pro", "locale": locale},
                "relationships": {"subscriptionGroup": rel("subscriptionGroups", gid)}}})

    existing = {s["attributes"]["productId"]: s for s in get_all("/v1/subscriptionGroups/%s/subscriptions" % gid)}
    for spec in PRO["subs"]:
        sub = existing.get(spec["id"])
        if not sub:
            sub = call("POST", "/v1/subscriptions", {"data": {"type": "subscriptions", "attributes": {
                "name": spec["name"], "productId": spec["id"], "subscriptionPeriod": spec["period"],
                "groupLevel": spec["level"], "familySharable": False},
                "relationships": {"group": rel("subscriptionGroups", gid)}}})["data"]
            print("subscription created", spec["id"])
        sid = sub["id"]
        have = {l["attributes"]["locale"] for l in get_all("/v1/subscriptions/%s/subscriptionLocalizations" % sid)}
        for locale, (name, desc) in spec["loc"].items():
            if locale not in have:
                call("POST", "/v1/subscriptionLocalizations", {"data": {"type": "subscriptionLocalizations",
                    "attributes": {"name": name, "description": desc, "locale": locale},
                    "relationships": {"subscription": rel("subscriptions", sid)}}})

        # Availability everywhere
        if not call("GET", "/v1/subscriptions/%s/subscriptionAvailability" % sid, ok404=True) or True:
            try:
                call("POST", "/v1/subscriptionAvailabilities", {"data": {"type": "subscriptionAvailabilities",
                    "attributes": {"availableInNewTerritories": True},
                    "relationships": {"subscription": rel("subscriptions", sid),
                                      "availableTerritories": {"data": [{"type": "territories", "id": t} for t in territories]}}}})
            except SystemExit as e:
                print("  availability:", str(e)[:200])

        # Prices: USA price point + Apple's equalized points for every other territory
        prices = get_all("/v1/subscriptions/%s/prices?limit=200&include=territory" % sid)
        if len(prices) < len(territories) // 2:
            usa = next(p for p in get_all("/v1/subscriptions/%s/pricePoints?filter[territory]=USA&limit=200" % sid)
                       if p["attributes"]["customerPrice"] == spec["usd"])
            points = [usa] + get_all("/v1/subscriptionPricePoints/%s/equalizations?limit=200" % usa["id"])
            done = 0
            for p in points:
                terr = (p.get("relationships", {}).get("territory", {}).get("data") or {}).get("id")
                body = {"data": {"type": "subscriptionPrices", "attributes": {"preserveCurrentPrice": False},
                                 "relationships": {"subscription": rel("subscriptions", sid),
                                                   "subscriptionPricePoint": rel("subscriptionPricePoints", p["id"])}}}
                if terr:
                    body["data"]["relationships"]["territory"] = rel("territories", terr)
                try:
                    call("POST", "/v1/subscriptionPrices", body)
                    done += 1
                except SystemExit as e:
                    if "409" not in str(e)[:80]:
                        print("  price:", str(e)[:160])
            print("  prices set:", done)

        # Free trial (annual): one week, every territory
        if spec["trial"]:
            offers = get_all("/v1/subscriptions/%s/introductoryOffers?limit=200" % sid)
            if len(offers) < len(territories) // 2:
                done = 0
                for t in territories:
                    try:
                        call("POST", "/v1/subscriptionIntroductoryOffers", {"data": {"type": "subscriptionIntroductoryOffers",
                            "attributes": {"duration": spec["trial"], "offerMode": "FREE_TRIAL", "numberOfPeriods": 1},
                            "relationships": {"subscription": rel("subscriptions", sid), "territory": rel("territories", t)}}})
                        done += 1
                    except SystemExit as e:
                        if "409" not in str(e)[:80]:
                            print("  trial:", t, str(e)[:160])
                print("  free trials set:", done)

        shot = call("GET", "/v1/subscriptions/%s/appStoreReviewScreenshot" % sid, ok404=True)
        upload_review_shot("subscriptionAppStoreReviewScreenshots", "subscription", "subscriptions", sid,
                           shot and shot.get("data"), spec["id"])

    # Non-consumables (lifetime A / B)
    current = {i["attributes"]["productId"]: i for i in get_all("/v1/apps/%s/inAppPurchasesV2?limit=200" % aid)}
    for spec in PRO["iaps"]:
        item = current.get(spec["id"])
        if not item:
            item = call("POST", "/v2/inAppPurchases", {"data": {"type": "inAppPurchases", "attributes": {
                "name": spec["name"], "productId": spec["id"], "inAppPurchaseType": "NON_CONSUMABLE",
                "familySharable": False}, "relationships": {"app": rel("apps", aid)}}})["data"]
            print("iap created", spec["id"])
        iid = item["id"]
        have = {l["attributes"]["locale"] for l in get_all("/v2/inAppPurchases/%s/inAppPurchaseLocalizations" % iid)}
        for locale, (name, desc) in spec["loc"].items():
            if locale not in have:
                call("POST", "/v1/inAppPurchaseLocalizations", {"data": {"type": "inAppPurchaseLocalizations",
                    "attributes": {"name": name, "description": desc, "locale": locale},
                    "relationships": {"inAppPurchaseV2": rel("inAppPurchases", iid)}}})
        try:
            call("POST", "/v1/inAppPurchaseAvailabilities", {"data": {"type": "inAppPurchaseAvailabilities",
                "attributes": {"availableInNewTerritories": True},
                "relationships": {"inAppPurchase": rel("inAppPurchases", iid),
                                  "availableTerritories": {"data": [{"type": "territories", "id": t} for t in territories]}}}})
        except SystemExit as e:
            print("  availability:", str(e)[:200])
        sched = call("GET", "/v2/inAppPurchases/%s/iapPriceSchedule" % iid, ok404=True)
        manual = []
        if sched and sched.get("data"):
            manual = get_all("/v1/inAppPurchasePriceSchedules/%s/manualPrices?limit=50" % sched["data"]["id"]) \
                if call("GET", "/v1/inAppPurchasePriceSchedules/%s/manualPrices?limit=1" % sched["data"]["id"], ok404=True) else []
        print("  manual prices:", len(manual))
        if not manual:
            point = next(p for p in get_all("/v2/inAppPurchases/%s/pricePoints?filter[territory]=USA&limit=200" % iid)
                         if p["attributes"]["customerPrice"] == spec["usd"])
            call("POST", "/v1/inAppPurchasePriceSchedules", {
                "data": {"type": "inAppPurchasePriceSchedules",
                         "relationships": {"inAppPurchase": rel("inAppPurchases", iid),
                                           "baseTerritory": rel("territories", "USA"),
                                           "manualPrices": {"data": [{"type": "inAppPurchasePrices", "id": "${p0}"}]}}},
                "included": [{"type": "inAppPurchasePrices", "id": "${p0}",
                              "attributes": {"startDate": None},
                              "relationships": {"inAppPurchasePricePoint": rel("inAppPurchasePricePoints", point["id"])}}]})
            print("  price schedule set", spec["usd"])
        shot = call("GET", "/v2/inAppPurchases/%s/appStoreReviewScreenshot" % iid, ok404=True)
        upload_review_shot("inAppPurchaseAppStoreReviewScreenshots", "inAppPurchaseV2", "inAppPurchases", iid,
                           shot and shot.get("data"), spec["id"])

    # Report states
    for s in get_all("/v1/subscriptionGroups/%s/subscriptions" % gid):
        print("SUB", s["attributes"]["productId"], s["attributes"].get("state"))
    for i in get_all("/v1/apps/%s/inAppPurchasesV2?limit=200" % aid):
        print("IAP", i["attributes"]["productId"], i["attributes"].get("state"))


def builds():
    """Latest builds with processing and TestFlight state, plus the App Store versions."""
    aid = app()["id"]
    r = call("GET", "/v1/builds?filter[app]=%s&sort=-uploadedDate&limit=6"
                    "&include=preReleaseVersion,buildBetaDetail" % aid)
    inc = {(x["type"], x["id"]): x["attributes"] for x in r.get("included", [])}
    for b in r["data"]:
        a = b["attributes"]
        pre = b["relationships"]["preReleaseVersion"]["data"]
        det = b["relationships"]["buildBetaDetail"]["data"]
        ver = inc.get((pre["type"], pre["id"]), {}).get("version", "?") if pre else "?"
        d = inc.get((det["type"], det["id"]), {}) if det else {}
        if not d:
            d = call("GET", "/v1/builds/%s/buildBetaDetail" % b["id"], ok404=True).get("data", {}).get("attributes", {}) or {}
            print("  detail for %s: %s | encryption=%s | state attrs=%s" % (a.get("version"), d,
                  a.get("usesNonExemptEncryption"), {k: a.get(k) for k in ("buildAudienceType", "computedMinMacOsVersion")}))
        groups = "-"
        print("BUILD %s (%s) uploaded=%s processing=%s expired=%s internal=%s external=%s groups=%s" % (
            a.get("version"), ver, a.get("uploadedDate"), a.get("processingState"), a.get("expired"),
            d.get("internalBuildState"), d.get("externalBuildState"), groups))
    for g in get_all("/v1/apps/%s/betaGroups" % aid):
        ga = g["attributes"]
        ids = [x["id"] for x in get_all("/v1/betaGroups/%s/builds?limit=50" % g["id"])]
        print("GROUP %s internal=%s hasAccessToAllBuilds=%s builds_in_group=%d latest_build_ids=%s" % (
            ga.get("name"), ga.get("isInternalGroup"), ga.get("hasAccessToAllBuilds"), len(ids), ids[:3]))
    for b in r["data"]:
        print("BUILD_ID %s = %s" % (b["attributes"].get("version"), b["id"]))
    for v in call("GET", "/v1/apps/%s/appStoreVersions?limit=4" % aid)["data"]:
        print("VERSION %s state=%s" % (v["attributes"]["versionString"], v["attributes"].get("appStoreState")))


def notes(build):
    """TestFlight's "What to Test" for a build, from appstore/testflight/<locale>.txt. Waits until Apple has processed it."""
    aid = app()["id"]
    texts = {p.stem: p.read_text(encoding="utf-8").strip() for p in sorted((ROOT / "testflight").glob("*.txt"))}
    texts = {k: v for k, v in texts.items() if v}
    if not texts:
        raise SystemExit("no texts in appstore/testflight")
    long = [k for k, v in texts.items() if len(v) > 4000]
    if long:
        raise SystemExit("over 4000 characters: %s" % long)
    for _ in range(60):
        found = call("GET", "/v1/builds?filter[app]=%s&filter[version]=%s&limit=5" % (aid, build))["data"]
        state = found[0]["attributes"].get("processingState") if found else "not there yet"
        print("build %s: %s" % (build, state))
        if state == "VALID":
            break
        if state in ("FAILED", "INVALID"):
            raise SystemExit("Apple refused the build")
        time.sleep(30)
    else:
        raise SystemExit("the build is not ready")
    bid = found[0]["id"]
    have = {x["attributes"]["locale"]: x["id"] for x in get_all("/v1/builds/%s/betaBuildLocalizations" % bid)}
    for locale, words in texts.items():
        if locale in have:
            call("PATCH", "/v1/betaBuildLocalizations/%s" % have[locale],
                 {"data": {"type": "betaBuildLocalizations", "id": have[locale], "attributes": {"whatsNew": words}}})
        else:
            call("POST", "/v1/betaBuildLocalizations",
                 {"data": {"type": "betaBuildLocalizations", "attributes": {"locale": locale, "whatsNew": words},
                           "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}})
        print("What to Test, %s: %d characters" % (locale, len(words)))
    for x in get_all("/v1/builds/%s/betaBuildLocalizations" % bid):
        print("NOW %s: %s" % (x["attributes"]["locale"], (x["attributes"].get("whatsNew") or "").replace("\n", " / ")[:160]))


def promo():
    """Promotional text can change on the live version without review."""
    aid = app()["id"]
    live = next(v for v in get_all("/v1/apps/%s/appStoreVersions?filter[platform]=IOS&limit=10" % aid)
                if v["attributes"].get("appStoreState") == "READY_FOR_SALE")
    by_locale = {l["attributes"]["locale"]: l for l in get_all("/v1/appStoreVersions/%s/appStoreVersionLocalizations" % live["id"])}
    for short, locale in LOCALES.items():
        value = text(ROOT / "metadata" / short, "promotional_text")
        if not value or locale not in by_locale:
            continue
        lid = by_locale[locale]["id"]
        call("PATCH", "/v1/appStoreVersionLocalizations/" + lid, {"data": {
            "type": "appStoreVersionLocalizations", "id": lid, "attributes": {"promotionalText": value}}})
        print("PROMO", locale, value)


def storefacts():
    """What a shopper sees: price, availability, ratings, subtitle/name per locale."""
    aid = app()["id"]
    r = call("GET", "/v1/apps/%s/appPriceSchedule?include=manualPrices,baseTerritory" % aid, ok404=True) or {}
    print("PRICE_SCHEDULE", json.dumps(r.get("included", [])[:4], ensure_ascii=False)[:1500])
    av = call("GET", "/v2/appAvailabilities/%s" % aid, ok404=True) or {}
    print("AVAILABILITY", json.dumps((av.get("data") or {}).get("attributes", {}), ensure_ascii=False))
    terr = call("GET", "/v2/appAvailabilities/%s/territoryAvailabilities?limit=200" % aid, ok404=True) or {}
    avail = [t for t in terr.get("data", []) if t["attributes"].get("available")]
    print("TERRITORIES_AVAILABLE", len(avail), "of", len(terr.get("data", [])))
    rv = call("GET", "/v1/apps/%s/customerReviews?limit=20" % aid, ok404=True) or {}
    print("REVIEWS", len(rv.get("data", [])), [ (x["attributes"].get("rating"), x["attributes"].get("territory")) for x in rv.get("data", [])])
    for info in get_all("/v1/apps/%s/appInfos" % aid):
        print("APPINFO", info["attributes"].get("appStoreState") or info["attributes"].get("state"), info["attributes"].get("appStoreAgeRating"))
        for l in get_all("/v1/appInfos/%s/appInfoLocalizations" % info["id"]):
            a = l["attributes"]
            print("  NAME", a.get("locale"), "|", a.get("name"), "|", a.get("subtitle"))
    for v in get_all("/v1/apps/%s/appStoreVersions?filter[platform]=IOS&limit=3" % aid):
        print("VERSION", v["attributes"].get("versionString"), v["attributes"].get("appStoreState"))
        for l in get_all("/v1/appStoreVersions/%s/appStoreVersionLocalizations" % v["id"]):
            a = l["attributes"]
            print("  LOC", a.get("locale"), "| kw:", a.get("keywords"), "| promo:", a.get("promotionalText"))
            print("  DESC", a.get("locale"), (a.get("description") or "")[:600].replace("\n", " / "))
            for s in get_all("/v1/appStoreVersionLocalizations/%s/appScreenshotSets" % l["id"]):
                n = len(get_all("/v1/appScreenshotSets/%s/appScreenshots" % s["id"]))
                print("  SHOTS", a.get("locale"), s["attributes"]["screenshotDisplayType"], n)
        break
    subs = get_all("/v1/apps/%s/subscriptionGroups" % aid)
    for g in subs:
        for sub in get_all("/v1/subscriptionGroups/%s/subscriptions" % g["id"]):
            sa = sub["attributes"]
            print("SUB", sa.get("productId"), sa.get("state"), sa.get("subscriptionPeriod"))
            offers = call("GET", "/v1/subscriptions/%s/introductoryOffers?limit=5" % sub["id"], ok404=True) or {}
            print("   intro offers:", [(o["attributes"].get("offerMode"), o["attributes"].get("duration")) for o in offers.get("data", [])])
    for iap in get_all("/v1/apps/%s/inAppPurchasesV2" % aid):
        print("IAP", iap["attributes"].get("productId"), iap["attributes"].get("state"), iap["attributes"].get("inAppPurchaseType"))


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "dump"
    {"dump": dump, "apply": apply, "submit": submit, "iap": iap, "event": event, "builds": builds, "notes": notes, "storefacts": storefacts, "promo": promo, "unsubmit": unsubmit}[cmd](*sys.argv[2:])
