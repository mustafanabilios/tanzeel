"""Archives of every kind for the ZIP reader's tests. usage: make.py <folder>"""
import os, random, struct, sys, zipfile
out = sys.argv[1]; os.makedirs(out, exist_ok=True); random.seed(5)
noise = random.randbytes(3_000_001); text = ("سطر من النص 1234567890\n" * 90_000).encode()
def at(n): return os.path.join(out, n)
with zipfile.ZipFile(at("mixed.zip"), "w") as z:
    z.writestr("كتاب/الفصل الأول.txt", text, zipfile.ZIP_DEFLATED)
    z.writestr("photos/2026/a.bin", noise, zipfile.ZIP_STORED)
    z.writestr("photos/2026/b.bin", noise, zipfile.ZIP_DEFLATED)
    z.writestr("photos/empty/", b""); z.writestr("zero.txt", b"")
    z.writestr("__MACOSX/photos/._a.bin", b"x"); z.writestr("photos/.DS_Store", b"x")
    z.comment = b"PK\x05\x06 a comment that looks like the end " * 20
class Endless:  # makes zipfile write ZIP64 records
    pass
with zipfile.ZipFile(at("zip64.zip"), "w", zipfile.ZIP_DEFLATED) as z:
    with z.open(zipfile.ZipInfo("big/text.txt"), "w", force_zip64=True) as f: f.write(text)
    for i in range(70_000): z.writestr(f"many/{i // 1000}/{i}.txt", str(i))
with zipfile.ZipFile(at("evil.zip"), "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("../../outside.txt", b"no"); z.writestr("/abs/inside.txt", b"yes"); z.writestr("win\\dir\\file.txt", b"win"); z.writestr("م" * 300 + ".pdf", b"long")
def patched(name, change):
    raw = bytearray(open(at("mixed.zip"), "rb").read()); change(raw); open(at(name), "wb").write(raw)
def central(raw, wanted):
    p = raw.index(b"PK\x01\x02")
    while raw[p:p+4] == b"PK\x01\x02":
        n, e, c = struct.unpack_from("<HHH", raw, p + 28)
        if raw[p+46:p+46+n].decode() == wanted: return p
        p += 46 + n + e + c
def damage(raw): raw[raw.index(noise[1000:1040]) + 5] ^= 1
patched("damaged.zip", damage)
def lie(raw): struct.pack_into("<I", raw, central(raw, "photos/2026/b.bin") + 24, 1000)
patched("bomb.zip", lie)
def lock(raw): p = central(raw, "photos/2026/b.bin"); struct.pack_into("<H", raw, p + 8, struct.unpack_from("<H", raw, p + 8)[0] | 1)
patched("locked.zip", lock)
def odd(raw): struct.pack_into("<H", raw, central(raw, "photos/2026/b.bin") + 10, 9)
patched("deflate64.zip", odd)
raw = open(at("mixed.zip"), "rb").read()
open(at("cut.zip"), "wb").write(raw[:len(raw) // 2]); open(at("text.zip"), "wb").write(b"not a zip at all, but long enough to look at")
open(at("a.bin"), "wb").write(noise); open(at("chapter.txt"), "wb").write(text)
for i in range(300):  # rubbish anywhere: an error is fine, a crash isn't
    r = bytearray(raw[-3000:] if i % 2 else raw[:200] + raw[-2600:])
    for _ in range(random.randint(1, 30)): r[random.randrange(len(r))] = random.randrange(256)
    open(at(f"fuzz{i}.zip"), "wb").write(r)
