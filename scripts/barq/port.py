#!/usr/bin/env python3
"""Turns a checkout of mustafanabilios/Barq into Tanzeel/BarqVendor.

Called by scripts/sync_barq.sh:  port.py <barq checkout> <commit> <commit date>

It always starts from Barq's untouched files, builds the result in a temporary folder and only
swaps it in when every step worked, so running it twice gives the same files. When Barq changes a
line that Tanzeel adapts, it stops and names the line; Tanzeel's copy stays as it was.
The protocol (WireProtocol.swift, ports, Bonjour type, Android code) is never touched.
"""
import json
import pathlib
import re
import shutil
import sys
import tempfile

BARQ = pathlib.Path(sys.argv[1]).resolve()
COMMIT, DATE = sys.argv[2], sys.argv[3]
REPO = pathlib.Path(__file__).resolve().parents[2]
APP = REPO / "Tanzeel"
DEST = APP / "BarqVendor"
HERE = pathlib.Path(__file__).resolve().parent

# Tanzeel's in-app languages and the .lproj folder of each.
LANGUAGES = ["ar", "en", "es", "pt-BR", "fr", "de", "tr", "id"]

# Names that exist in both apps.
RENAMES = {
    "RootView": "BarqRootView",
    "SettingsView": "BarqSettingsView",
    "AppSettings": "BarqSettings",
    "SpeedMeter": "BarqSpeedMeter",
    "ProgressRing": "BarqProgressRing",
}

SENDABLE = [
    ("Core/NetworkKit.swift", "final class OnceFlag {", "final class OnceFlag: @unchecked Sendable {"),
    ("Engine/ReceiveSession.swift", "final class ReceiveSession {", "final class ReceiveSession: @unchecked Sendable {"),
]

# Files of Barq that Tanzeel does without. Their texts aren't copied either.
SKIPPED = {
    "UI/OnboardingView.swift",  # Barq's own first pages: Tanzeel has its three-page tour (BarqIntegration)
}

# Texts Tanzeel leaves out (the lines that show them are removed in `adapt`).
DROPPED_TEXTS = {"AirDrop and Bluetooth can stay off", "Barq doesn’t need them."}

# What Barq does when it starts. BarqHost does the same when Barq is opened inside Tanzeel, so a new
# line here needs a look at BarqHost.startFlow and Tanzeel's AppDelegate.
AT_LAUNCH = ["FileStore.cleanCaches()", "BackgroundActivity.registerHandlers()", "AndroidLink.forgetOldNetworks()",
             "DotPipeline.prepare()"]

# Words that must never reach the screen (App Review), in the languages Tanzeel ships.
FORBIDDEN = re.compile(r"download|airdrop|تنزيل|تحميل|حمّل|télécharg|herunterlad|descarg|baixar|unduh|\bindir", re.I)

problems = []


def read(path):
    return path.read_text(encoding="utf-8")


def swap(root, name, old, new, why):
    """Replaces one exact piece of a Barq file; complains if Barq no longer has it."""
    path = root / name
    text = read(path) if path.exists() else ""
    if text.count(old) != 1:
        problems.append(f"{name}: {why}\n    looked for: {old.strip().splitlines()[0]}")
        return
    path.write_text(text.replace(old, new), encoding="utf-8")


def cut_block(root, name, start, why):
    """Removes a top-level declaration, from the line `start` to its closing brace."""
    path = root / name
    text = read(path)
    at = text.find(start)
    if at < 0:
        problems.append(f"{name}: {why}\n    looked for: {start}")
        return
    depth, i = 0, text.index("{", at)
    while True:
        depth += {"{": 1, "}": -1}.get(text[i], 0)
        i += 1
        if depth == 0:
            break
    path.write_text(text[:at].rstrip("\n") + "\n\n" + text[i:].lstrip("\n"), encoding="utf-8")


def copy(root):
    for part in ("Core", "Engine", "Web", "UI"):
        (root / part).mkdir(parents=True)
        for file in sorted((BARQ / "Barq" / part).glob("*.swift")):
            if f"{part}/{file.name}" in SKIPPED:
                continue
            shutil.copyfile(file, root / part / file.name)
    (root / "App").mkdir()
    for name in ("SendSelection.swift", "BarqApp.swift", "Demo.swift", "AutoTest.swift"):
        shutil.copyfile(BARQ / "Barq/App" / name, root / "App" / name)
    known = {"SendSelection.swift", "BarqApp.swift", "Demo.swift", "AutoTest.swift"}
    for file in sorted((BARQ / "Barq/App").glob("*.swift")):
        if file.name not in known:
            problems.append(f"App/{file.name}: new file in Barq/App. Decide whether Tanzeel needs it (port.py, copy).")
    (root / "Resources").mkdir()
    shutil.copyfile(BARQ / "Barq/Resources/index.html", root / "Resources/index.html")


def adapt(root):
    # 1. Tanzeel is the app: Barq brings only its screens.
    launch = re.search(r"didFinishLaunchingWithOptions[^{]*\{\n(.*?)\n\s*return true", read(root / "App/BarqApp.swift"), re.S)
    if not launch or [line.strip() for line in launch[1].splitlines()] != AT_LAUNCH:
        problems.append("App/BarqApp.swift: Barq does something else when it starts. Look at BarqHost.startFlow, then update AT_LAUNCH.")
    cut_block(root, "App/BarqApp.swift", "@main\nstruct BarqApp: App", "the @main app to remove")
    cut_block(root, "App/BarqApp.swift", "final class AppDelegate", "the app delegate to remove")
    swap(root, "App/BarqApp.swift", "    @StateObject private var flow = Flow()\n", "    @ObservedObject var flow: Flow\n",
         "the root screen's own Flow (Tanzeel passes one in)")
    swap(root, "App/BarqApp.swift", "        .onOpenURL(perform: open)\n", "",
         "opening files from other apps (Tanzeel's own job)")
    swap(root, "App/BarqApp.swift", """            if !settings.onboarded, !settings.sawIntro {
                OnboardingView { settings.sawIntro = true }.transition(.opacity)
            } else if !settings.onboarded {
""", "            if !settings.onboarded {\n", "Barq's own first pages (Tanzeel has its tour)")
    swap(root, "Core/AppSettings.swift", "sawIntro = defaults.bool(forKey: Key.sawIntro)", "sawIntro = true // Tanzeel's tour comes first",
         "whether Barq's own first pages were seen")
    swap(root, "App/BarqApp.swift", "        return true\n    }\n\n    private func open(_ url: URL) {",
         "        return BarqHost.shared.playsSplash\n    }\n\n    private func open(_ url: URL) {", "when the lightning is shown")
    swap(root, "App/BarqApp.swift", "static let help = URL(string: \"https://mustafanabilios.github.io/Barq/support.html\")!", "static var help: URL { AppSite.support }",
         "the help link")
    swap(root, "App/BarqApp.swift", "static let privacy = URL(string: \"https://mustafanabilios.github.io/Barq/privacy.html\")!", "static var privacy: URL { AppSite.privacy }",
         "the privacy link")

    # 2. Settings keys and the history file get names of their own.
    for key in ("deviceName", "deviceID", "saveMediaToPhotos", "onboarded", "sawIntro"):
        swap(root, "Core/AppSettings.swift", f'"{key}"', f'"barq.{key}"', f"the settings key {key}")
    swap(root, "Engine/TransferCenter.swift", '"history.json"', '"barq-history.json"', "the history file")

    # 3. Received files stay in My Files unless the person chooses Photos.
    swap(root, "Core/AppSettings.swift", "defaults.register(defaults: [Key.saveMedia: true])",
         "defaults.register(defaults: [Key.saveMedia: false])", "the default for saving to Photos")
    swap(root, "UI/Theme.swift", """    let path = FileStore.receivedFolder.path
    if let url = URL(string: "shareddocuments://" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)) {
        UIApplication.shared.open(url)
    }
""", "    BarqHost.shared.showReceivedFiles()\n", "opening the received files")

    # 4. Documents/Inbox belongs to Tanzeel, and My Files shouldn't get an empty Received folder.
    swap(root, "Core/FileStore.swift", """        // Files opened into the app from other apps land in Documents/Inbox.
        try? fm.removeItem(at: documents.appendingPathComponent("Inbox", isDirectory: true))
""", "        // Documents/Inbox is Tanzeel's: files opened from other apps wait there.\n", "the Inbox cleanup")
    swap(root, "Core/FileStore.swift", "for dir in [receivedFolder, incomingRoot, outgoingRoot]", "for dir in [incomingRoot, outgoingRoot]",
         "the folders made at the start")

    # 5. Nothing of Barq runs while it is closed.
    swap(root, "Engine/BackgroundActivity.swift", """    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)

    private init() {
        monitor.pathUpdateHandler""", """    private var monitor: NWPathMonitor?

    private init() { start() }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        self.monitor = monitor
        monitor.pathUpdateHandler""", "the Wi-Fi monitor")

    # 6. A way back to Tanzeel, and the tour again.
    swap(root, "UI/HomeView.swift", '                RoundButton(symbol: "clock", label: "History") { sheet = .history }\n',
         '                RoundButton(symbol: "xmark", label: "Close") { BarqHost.shared.close() }\n'
         '                RoundButton(symbol: "clock", label: "History") { sheet = .history }\n', "the left of the home header")
    swap(root, "UI/HomeView.swift", '                RoundButton(symbol: "gearshape", label: "Settings") { sheet = .settings }\n',
         '                RoundButton(symbol: "questionmark", label: "Help") { BarqHost.shared.replayTour() }\n'
         '                RoundButton(symbol: "gearshape", label: "Settings") { sheet = .settings }\n', "the right of the home header")

    # On the iPad the two big buttons stand side by side, and the camera's picture turns with the screen.
    swap(root, "UI/HomeView.swift", '''            BigTile(title: "Send", symbol: "arrow.up", filled: true) { flow.go(.sendWhat) }
            BigTile(title: "Receive", symbol: "arrow.down") { flow.go(.receive) }
''', '''            BarqTiles {
                BigTile(title: "Send", symbol: "arrow.up", filled: true) { flow.go(.sendWhat) }
                BigTile(title: "Receive", symbol: "arrow.down") { flow.go(.receive) }
            }
''', "the two big buttons")
    swap(root, "UI/CodeScanner.swift", "        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }\n",
         "        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }\n\n"
         "        override func layoutSubviews() {\n            super.layoutSubviews()\n            BarqHost.turnCamera(self)\n        }\n",
         "the camera's picture")

    # Barq is itself something shown over Tanzeel, so "nothing covers the app" has to mean "no picker does".
    swap(root, "UI/Pickers.swift", """            let covered = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\\.windows)
                .contains { $0.rootViewController?.presentedViewController != nil }
            if !covered { return }
""", "            if !BarqHost.isPickerOpen { return }\n", "waiting until a picker has gone")
    # The connection log is part of Tanzeel's Settings › Share diagnostics, not a gesture nobody knows about.
    swap(root, "UI/HomeView.swift", """                        .contentShape(Rectangle())
                        // For finding out why something didn't arrive.
                        .onLongPressGesture(minimumDuration: 1) {
                            UIPasteboard.general.string = "Barq \\(Self.version), iOS \\(UIDevice.current.systemVersion)\\n" + ConnectionLog.text
                            Haptics.success()
                        }
""", "", "copying the connection log")
    # A word App Review objects to.
    swap(root, "UI/TipsView.swift", """        Tip("checkmark.seal", "AirDrop and Bluetooth can stay off", "Barq doesn’t need them.")
""", "", "the tip that names another way to send")

    # 7. Compiler warnings under iOS 26. Both classes guard their state with a lock.
    for name, old, new in SENDABLE:
        swap(root, name, old, new, "a class to mark as Sendable")
    swap(root, "UI/Pickers.swift", "        await withCheckedContinuation { (cont: CheckedContinuation<OutgoingFile?, Never>) in\n",
         "        let suggestedName = provider.suggestedName\n"
         "        return await withCheckedContinuation { (cont: CheckedContinuation<OutgoingFile?, Never>) in\n",
         "the name of a picked photo")
    swap(root, "UI/Pickers.swift", "var name = provider.suggestedName ?? url", "var name = suggestedName ?? url", "the name of a picked photo")
    swap(root, "UI/Theme.swift", "static let isSmall = UIScreen.main.bounds.height < 700",
         "static let isSmall = ((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.height ?? 800) < 700",
         "the screen height")

    # 8. Everywhere: names that clash, and text in the language chosen inside Tanzeel.
    for file in sorted(root.rglob("*.swift")):
        text = read(file)
        for old, new in RENAMES.items():
            text = re.sub(rf"\b{old}\b", new, text)
        text = re.sub(r'String\(localized: ("(?:[^"\\]|\\.)*")\)', r"BarqL10n.text(\1)", text)
        if "String(localized:" in text:
            problems.append(f"{file.name}: a String(localized:) in a new form (port.py, step 8)")
        file.write_text(text, encoding="utf-8")


def rename_files(root):
    """Two files with one name can't be built into the same app, so Barq's gets a prefix."""
    taken = {f.name for folder in ("Tanzeel", "Localization", "Shared", "SharedGroup") for f in (REPO / folder).rglob("*.swift")
             if DEST not in f.parents}
    for file in sorted(root.rglob("*.swift")):
        if file.name in taken:
            file.rename(file.with_name("Barq" + file.name))


def web_page(root):
    """The page for the other phone's browser: no link to Android software, plus Indonesian."""
    name = "Resources/index.html"
    path = root / name
    text = read(path)
    text, a = re.subn(r'\n[^\n]*id="getApp"[^\n]*', "", text)
    text, b = re.subn(r'\n[^\n]*\$\("getApp"\)[^\n]*', "", text)
    text, c = re.subn(r',\s*"?getApp"?\s*:\s*"[^"]*"', "", text)
    if not (a == 1 and b == 1 and c > 1) or "getApp" in text or re.search(r"github\.io|\.apk|android\.html", text):
        problems.append(f"{name}: the link to Barq for Android to remove")
    indonesian = json.dumps(json.loads(read(HERE / "web-id.json")), ensure_ascii=False)
    text, d = re.subn(r"\n    es: \{", lambda m: "\n    id: " + indonesian + "," + m.group(0), text, count=1)
    if d != 1:
        problems.append(f"{name}: the place for Indonesian")
    path.write_text(text, encoding="utf-8")


STRING = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M)


def strings(root):
    """Localizable.strings for each of Tanzeel's languages."""
    tables = {}
    for lang in LANGUAGES:
        if lang == "en":
            continue
        source = HERE / "id.strings" if lang == "id" else BARQ / f"Barq/Resources/{lang}.lproj/Localizable.strings"
        tables[lang] = dict(STRING.findall(read(source)))
    # Texts that only a skipped file shows stay behind with it.
    kept = "".join(read(file) for file in root.rglob("*.swift"))
    skipped = "".join(read(BARQ / "Barq" / name) for name in SKIPPED)
    keys = [key for key in sorted(set().union(*(t for lang, t in tables.items() if lang != "id")))
            if key not in DROPPED_TEXTS and not (f'"{key}"' in skipped and f'"{key}"' not in kept)]
    # English is written out too, so a phone in Arabic shows English when Tanzeel is set to English.
    tables["en"] = {key: key for key in keys}
    out = {}
    for lang in LANGUAGES:
        missing = [key for key in keys if key not in tables[lang]]
        for key in missing:
            print(f"  ! {lang}: no translation yet for {key!r}" + (" (add it to scripts/barq/id.strings)" if lang == "id" else ""))
        body = "".join(f'"{key}" = "{tables[lang].get(key, key)}";\n' for key in keys)
        out[APP / f"{lang}.lproj/Localizable.strings"] = "/* Barq's screens. Written by scripts/sync_barq.sh; don't edit here. */\n" + body
    return out


def check(root, tables):
    declared = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:final |public |nonisolated |indirect )*(?:class|struct|enum|actor|protocol|typealias|func)\s+(\w+)", re.M)
    ours = {}
    for folder in ("Tanzeel", "Localization", "Shared", "SharedGroup"):
        for file in (REPO / folder).rglob("*.swift"):
            if DEST in file.parents:
                continue
            for name in declared.findall(read(file)):
                ours[name] = file.name
    for file in sorted(root.rglob("*.swift")):
        text = read(file)
        for name in declared.findall(text):
            if name in ours:
                problems.append(f"{file.name}: {name} also exists in Tanzeel ({ours[name]}). Add it to RENAMES in port.py.")
        if "@main" in text:
            problems.append(f"{file.name}: still has @main")
        if '"Inbox"' in text:
            problems.append(f"{file.name}: touches Documents/Inbox, which is Tanzeel's")
    # Words on screen: every string, and the visible part of the web page.
    for path, body in tables.items():
        for key, value in STRING.findall(body):
            if FORBIDDEN.search(value):
                problems.append(f"{path.parent.name}: a word App Review objects to: {value!r}")
    page = read(root / "Resources/index.html").replace('setAttribute("download"', "")
    for hit in FORBIDDEN.finditer(page):
        problems.append(f"index.html: a word App Review objects to: {page[max(0, hit.start() - 40):hit.end() + 20]!r}")
    for file in sorted((root / "UI").glob("*.swift")):
        for literal in re.findall(r'"((?:[^"\\]|\\.)*)"', read(file)):
            if FORBIDDEN.search(literal):
                problems.append(f"{file.name}: a word App Review objects to: {literal!r}")


NOTE = """# Barq inside Tanzeel

These files come from https://github.com/mustafanabilios/Barq and are written by `scripts/sync_barq.sh`.
Don't edit them here: the next sync replaces the whole folder. Tanzeel's own Barq code (My Files card,
tour, Pro gate, the bridge) is in `Tanzeel/BarqIntegration` and is never touched by a sync.

- Commit: `{commit}`
- Commit date: {date}

To bring in a newer Barq: `scripts/sync_barq.sh` (or `scripts/sync_barq.sh <branch, tag or commit>`),
then build and run the `Barq interop` workflow.

## What the sync changes in Barq's files (all in `scripts/barq/port.py`)

- `App/BarqApp.swift`: `@main BarqApp` and `AppDelegate` removed; the root screen takes its `Flow` from
  Tanzeel; files opened from other apps go to Tanzeel; help and privacy links are Tanzeel's.
- Barq's own first pages (`UI/OnboardingView.swift`) stay out: Tanzeel has its three-page tour. The lightning
  plays the first time Barq is opened after Tanzeel starts, never on the way to sending a picked file.
- The tip that names another way of sending is left out.
- The connection log isn't behind a long press: it is part of Tanzeel's Settings › Share diagnostics.
- After picking, Barq waits for the picker to go, not for everything that covers Tanzeel (Barq itself does).
- Renamed because Tanzeel has the same names: {renames}. A file whose name Tanzeel also uses gets the
  prefix `Barq` (`BarqAppSettings.swift`).
- Settings keys start with `barq.`; the history file is `barq-history.json`.
- Received photos and videos go to files (My Files › Received) unless the person turns on saving to Photos.
- "See the files" and "Open received files" open My Files at the Received folder.
- The cleanup never touches `Documents/Inbox`, and no empty Received folder is made at the start.
- The Wi-Fi monitor can be stopped, so nothing runs while Barq is closed.
- The home header has two more buttons: close, and the tour again.
- On the iPad the two big buttons stand side by side (`BarqTiles`) and the camera's picture turns with the screen.
- `String(localized:)` became `BarqL10n.text`, which follows the language chosen inside Tanzeel.
- Four compiler warnings fixed (`@unchecked Sendable` on two lock-guarded classes, the picked photo's
  name, the screen height). Nothing changes in what they do.
- `Resources/index.html`: the link to Barq for Android is removed; Indonesian added.
- Barq's strings are written to `Tanzeel/<language>.lproj/Localizable.strings` (Indonesian comes from
  `scripts/barq/id.strings`).
- Not copied: the asset catalog, the privacy manifest, `Config`, `android`, `docs`, `store`, `interop`.

Unchanged on purpose, so Tanzeel talks to Barq on iPhone and Android: `_barq._tcp`, protocol version 2,
port 47810, `WireProtocol.swift` and the `barq://l?…` code.
"""


def protocol(root):
    """The parts other phones depend on must be exactly Barq's."""
    for name in ("Core/WireProtocol.swift", "Core/NetworkKit.swift", "Engine/SendSession.swift", "Engine/ReceiveSession.swift", "Web/HTTP.swift"):
        ours, theirs = read(root / name), read(BARQ / "Barq" / name)
        for _, old, new in SENDABLE:
            ours = ours.replace(new, old)
        for old, new in RENAMES.items():
            ours = re.sub(rf"\b{new}\b", old, ours)
        ours = re.sub(r"BarqL10n\.text\((\"(?:[^\"\\]|\\.)*\")\)", r"String(localized: \1)", ours)
        if ours != theirs:
            problems.append(f"{name}: differs from Barq beyond names and Sendable")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp) / "BarqVendor"
        root.mkdir()
        copy(root)
        adapt(root)
        web_page(root)
        tables = strings(root)
        check(root, tables)
        protocol(root)
        rename_files(root)
        if problems:
            print("\nBarq changed in a way this script doesn't know yet. Nothing in Tanzeel was changed.\n")
            for problem in problems:
                print("  ✗ " + problem)
            sys.exit(1)
        renames = ", ".join(f"`{a}` → `{b}`" for a, b in RENAMES.items())
        (root / "VENDORED.md").write_text(NOTE.format(commit=COMMIT, date=DATE, renames=renames), encoding="utf-8")
        if DEST.exists():
            shutil.rmtree(DEST)
        shutil.copytree(root, DEST)
        # Merula's texts share the same table: scripts/vendored_strings.py puts the two together.
        sys.path.insert(0, str(REPO / "scripts"))
        import vendored_strings
        unescape = lambda text: text.replace('\\"', '"').replace("\\n", "\n").replace("\\\\", "\\")
        vendored_strings.save("barq", {path.parent.name.removesuffix(".lproj"): {unescape(k): unescape(v) for k, v in STRING.findall(body)}
                                       for path, body in tables.items()})
    print(f"Barq {COMMIT[:7]} ({DATE}) is in Tanzeel/BarqVendor.")


main()
