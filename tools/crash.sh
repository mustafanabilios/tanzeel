#!/bin/bash
# After a self-test that didn't finish: did the app itself crash, and where? Names the other processes that did, too.
DIR=~/Library/Logs/DiagnosticReports
echo "crash reports: $(ls -t $DIR 2>/dev/null | sed 's/-20.*//' | sort | uniq -c | tr -s ' ' | tr '\n' ',')"
for F in $(ls -t $DIR/Tanzeel*.ips 2>/dev/null | head -2); do python3 -I - "$F" <<'P'
import json, sys
text = open(sys.argv[1], errors="replace").read(); body = json.loads(text[text.index("\n"):])
print("CRASH", sys.argv[1].split("/")[-1], body.get("captureTime"), body.get("exception"), body.get("termination"))
print("  said:", body.get("asi"))
images = body.get("usedImages", [])
for t in [t for t in body.get("threads", []) if t.get("triggered")][:1]:
    for f in t.get("frames", [])[:18]:
        print("  ", images[f["imageIndex"]].get("name"), f.get("symbol"), f.get("sourceFile", ""), f.get("sourceLine", ""))
P
done
