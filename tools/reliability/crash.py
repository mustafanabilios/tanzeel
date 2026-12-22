import json, sys
t = open(sys.argv[1]).read(); body = json.loads(t[t.index("\n") + 1:])
print(body.get("captureTime"), body.get("exception"), body.get("termination"), body.get("asi"))
images = body.get("usedImages", [])
for thread in body.get("threads", []):
    if thread.get("triggered"):
        for f in thread["frames"][:22]:
            print("  ", images[f["imageIndex"]].get("name"), f.get("symbol", "?"), f.get("sourceFile", ""), f.get("sourceLine", ""))
