#!/usr/bin/env python3
"""Turns a checkout of mustafanabilios/Merula into the module Packages/Merula.

Called by scripts/sync_merula.sh:  port.py <merula checkout> <commit> <commit date>

It starts from Merula's untouched files, builds the result in a temporary folder and only swaps it in
when every step worked. When Merula changes a line that Tanzeel adapts, it stops and names the line;
Tanzeel's copy stays as it was. Merula is a module of its own, so none of its names can clash with Tanzeel's.
"""
import json
import pathlib
import re
import shutil
import sys
import tempfile

MERULA = pathlib.Path(sys.argv[1]).resolve()
COMMIT, DATE = sys.argv[2], sys.argv[3]
REPO = pathlib.Path(__file__).resolve().parents[2]
PACKAGE = REPO / "Packages/Merula"
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(REPO / "scripts"))
import vendored_strings  # noqa: E402

# Files Tanzeel does without.
SKIPPED = {
    "Screens/Welcome/WelcomeScreen.swift",  # Merula's introduction: Tanzeel has its own pages
}
# Anything of Barq inside Merula stays out: Tanzeel already has Barq.
SKIPPED_FOLDERS = ("Barq", "BarqVendor", "BarqIntegration")

# Texts with a word App Review objects to in Tanzeel: English → its replacement, with every translation.
REWORDED = json.loads((HERE / "reworded.json").read_text(encoding="utf-8"))
FORBIDDEN = re.compile(r"download|airdrop|تنزيل|تحميل|حمّل|télécharg|herunter\w*lad|descarg|baixa[rd]|unduh|\bindir", re.I)

problems = []


def read(path):
    return path.read_text(encoding="utf-8")


def swap(root, name, old, new, why):
    """Replaces one exact piece of a Merula file; complains if Merula no longer has it."""
    path = root / name
    text = read(path) if path.exists() else ""
    if text.count(old) != 1:
        problems.append(f"{name}: {why} (found {text.count(old)} times)\n    looked for: {old.strip().splitlines()[0]}")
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
    source = MERULA / "Sahra"
    for file in sorted(source.rglob("*.swift")):
        name = file.relative_to(source)
        if str(name) in SKIPPED or any(part in SKIPPED_FOLDERS for part in name.parts):
            continue
        (root / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(file, root / name)


def adapt(root):
    # 1. Tanzeel is the app: Merula brings its screens and its model.
    cut_block(root, "App/SahraApp.swift", "@main\nstruct SahraApp: App", "the @main app to remove")
    cut_block(root, "App/SahraApp.swift", "final class AppDelegate", "the app delegate to remove (Bridge/Orientation.swift stands in)")
    swap(root, "App/SahraApp.swift", "ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)",
         'ModelConfiguration("Merula", schema: schema, isStoredInMemoryOnly: inMemory)', "the library's file")
    swap(root, "App/SahraApp.swift", "Self.setAside(ModelConfiguration(schema: schema).url)",
         'Self.setAside(ModelConfiguration("Merula", schema: schema).url)', "the damaged library's file")
    swap(root, "App/SahraApp.swift", "configurations: [ModelConfiguration(schema: schema)])",
         'configurations: [ModelConfiguration("Merula", schema: schema)])', "the library's file after damage")
    swap(root, "App/SahraApp.swift", "var showsWelcome: Bool { !LaunchOptions.skipsIntroduction && preferences.welcomeVersion < WelcomeScreen.version }",
         "var showsWelcome: Bool { false } // Tanzeel introduces Merula", "whether the introduction is due")
    swap(root, "App/SahraApp.swift", "var showsSplash = !LaunchOptions.skipsIntroduction", "var showsSplash = Merula.shared.playsSplash", "when the bird is shown")

    # 2. The introduction stays out, and behind a film opened from My Files there is no library.
    text = read(root / "App/RootView.swift")
    cut = re.subn(r"            if model\.showsWelcome \{\n                WelcomeScreen \{.*?\n                \.zIndex\(1\)\n            \}\n", "", text, flags=re.S)
    if cut[1] != 1:
        problems.append("App/RootView.swift: the introduction to remove")
    (root / "App/RootView.swift").write_text(cut[0], encoding="utf-8")
    swap(root, "App/RootView.swift", "            MainTabs()\n", "            Group { if Merula.shared.isLibraryShown { MainTabs() } else { Color.black.ignoresSafeArea() } }\n", "the tabs")
    swap(root, "App/RootView.swift", '            Button { model.sheet = .addLink } label: { SwiftUI.Label("Open a Link", systemImage: "link") }\n', "",
         "opening links (Tanzeel's browser does that)")
    swap(root, "Screens/Home/HomeScreen.swift", """                Button("Watch a Short Film") { Task { await model.playSample() } }
                    .font(.body.weight(.medium)).foregroundStyle(Theme.Colors.accent)
                    .frame(minHeight: 44).contentShape(Rectangle())
                    .accessibilityIdentifier("first.sample")
""", "", "the short film (not part of Tanzeel)")
    cut_block(root, "App/SahraApp.swift", "    /// The short film that comes with the app", "the short film (not part of Tanzeel)")
    swap(root, "Screens/Settings/SettingsScreen.swift",
         '            Section { Button("Show the Introduction Again") { preferences.welcomeVersion = 0; dismissAll() } }\n', "", "the introduction again")

    # 3. A way back to Tanzeel.
    swap(root, "Screens/Home/HomeScreen.swift", "                ToolbarItem(placement: .topBarLeading) {\n",
         "                ToolbarItem(placement: .topBarLeading) {\n"
         '                    Button { Merula.shared.close() } label: { Label("Close", systemImage: "xmark") }.accessibilityIdentifier("merula.close")\n'
         "                }\n                ToolbarItem(placement: .topBarLeading) {\n", "the left of the home bar")

    # 4. Pro is asked before a title plays (Bridge/MerulaPlayer.swift).
    swap(root, "Playback/PlaybackCenter.swift", "    private func start(_ item: MediaItem, fromStart: Bool = false, at chosen: Double? = nil) {\n",
         "    private func start(_ item: MediaItem, fromStart: Bool = false, at chosen: Double? = nil) {\n"
         "        guard Merula.shared.mayPlay(item) else { return refused(item) }\n", "where a title starts")
    swap(root, "Playback/PlaybackCenter.swift", "        guard let item, let engine else { return }\n        if phase == .ended",
         "        guard let item, let engine else { return }\n        guard Merula.shared.mayPlay(item) else { return Merula.shared.trialEnded() }\n        if phase == .ended", "where a title goes on")
    swap(root, "Playback/PlaybackCenter.swift", "    func stop() {\n        savePosition()\n",
         "    /// The free minutes of this title are over.\n    private func refused(_ item: MediaItem) {\n        stop()\n        Merula.shared.trialEnded()\n    }\n\n"
         "    func stop() {\n        savePosition()\n", "where playback ends")

    # 5. Files of its own: settings and the note about the last position don't mix with Tanzeel's.
    for file in sorted(root.rglob("*.swift")):
        text = read(file)
        text = text.replace("UserDefaults.standard", "UserDefaults.merula").replace("UserDefaults = .standard", "UserDefaults = .merula")
        # 6. Texts follow the language chosen inside Tanzeel.
        text = text.replace("String(localized: ", "String(here: ").replace("LocalizedStringResource", "LocalizedStringKey")
        for old, new in REWORDED.items():
            text = text.replace(f'"{old}"', f'"{new["en"]}"')
        file.write_text(text, encoding="utf-8")
    swap(root, "Library/LibraryStore.swift", "            if MediaExtensions.isMedia(url),", '            if !url.path.contains("/Documents/Inbox/"), Merula.plays(url),',
         "the look through the folder (Documents/Inbox is Tanzeel's, and a disc image is rarely a film)")

    # 7. Settings › About.
    swap(root, "Screens/Settings/SettingsScreen.swift", 'Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""',
         "MerulaInfo.version", "the version on the About page")
    swap(root, "Screens/Settings/SettingsScreen.swift", 'Bundle.main.url(forResource: "Acknowledgements"', 'Bundle.module.url(forResource: "Acknowledgements"',
         "where the licences are")
    for name, old, page in (("site", 'static let site = URL(string: "https://mustafanabilios.github.io/Merula/")!', "merula"),
                            ("privacy", 'static let privacy = site.appending(path: "privacy/")', "merula/privacy"),
                            ("help", 'static let support = site.appending(path: "support/")', "tanzeel/support")):
        swap(root, "Screens/Settings/SettingsScreen.swift", old, f'static var {old.split()[2]}: URL {{ MerulaText.page("{page}") }}', f"the {name} link")


def strings(root):
    catalog = json.loads(read(MERULA / "Sahra/Resources/Localizable.xcstrings"))["strings"]
    ours = json.loads((HERE / "tr-id.json").read_text(encoding="utf-8"))
    code = "".join(read(file) for file in root.rglob("*.swift"))
    # A key is used if its first plain words appear in the code.
    def used(key):
        plain = max(re.split(r"%(?:\d\$)?(?:lld|@)", key), key=len)
        return plain.strip() == "" or plain.replace('"', '\\"') in code
    tables = {lang: {} for lang in vendored_strings.LANGUAGES}
    for key, entry in catalog.items():
        name = REWORDED[key]["en"] if key in REWORDED else key
        if not used(name):
            continue
        for lang in vendored_strings.LANGUAGES:
            if key in REWORDED:
                tables[lang][name] = REWORDED[key][lang]
                continue
            if lang in ours:
                value = ours[lang].get(key)
                if value is None:
                    print(f"  ! {lang}: no translation yet for {key!r} (add it to scripts/merula/tr-id.json)")
                    value = key
                tables[lang][name] = value
                continue
            local = entry.get("localizations", {}).get(lang, {})
            if "variations" in local:
                forms = {form: unit["stringUnit"]["value"] for form, unit in local["variations"]["plural"].items()}
                tables[lang][name] = forms
            else:
                value = local.get("stringUnit", {}).get("value")
                if value is None:
                    if lang != "en":
                        print(f"  ! {lang}: Merula has no translation for {key!r}")
                    value = key
                tables[lang][name] = value
    tables["ar"].update({k: v for k, v in json.loads((HERE / "arabic.json").read_text(encoding="utf-8")).items() if k in tables["ar"]})
    return tables


def check(root, tables):
    for file in sorted(root.rglob("*.swift")):
        text = read(file)
        if "@main" in text:
            problems.append(f"{file.name}: still has @main")
        if "String(localized:" in text:
            problems.append(f"{file.name}: a String(localized:) in a new form (port.py, step 6)")
        for word in ("WelcomeScreen", "import AetherEngineSMB"):
            if word in text:
                problems.append(f"{file.name}: uses {word}, which Tanzeel leaves out")
    for lang, table in tables.items():
        for key, value in table.items():
            for text in [value] if isinstance(value, str) else value.values():
                if FORBIDDEN.search(text):
                    problems.append(f"{lang}: a word App Review objects to: {text!r} (add {key!r} to reworded.json)")


def engine_version():
    text = read(MERULA / "Sahra.xcodeproj/project.pbxproj")
    found = re.search(r'XCRemoteSwiftPackageReference "AetherEngine" \*/ = \{.*?version = ([\d.]+);', text, re.S)
    if not found:
        problems.append("project.pbxproj: the exact version of AetherEngine")
        return "0"
    others = set(re.findall(r'XCRemoteSwiftPackageReference "(\w+)"', text)) - {"AetherEngine"}
    if others:
        problems.append(f"project.pbxproj: Merula uses new packages: {', '.join(sorted(others))}. Add them to Packages/Merula/Package.swift.")
    return found[1]


NOTE = """# Merula inside Tanzeel

`Sources/Merula/Vendor`, `Sources/SahraCore`, `Sources/Merula/Resources` and `Engine.version` come from
https://github.com/mustafanabilios/Merula and are written by `scripts/sync_merula.sh`. Don't edit them here:
the next sync replaces them. Tanzeel's own part is `Sources/Merula/Bridge` and `Tanzeel/MerulaIntegration`.

- Version: {version}
- Commit: `{commit}`
- Commit date: {date}
- Engine: AetherEngine {engine}

To bring in a newer Merula: `scripts/sync_merula.sh` (or `scripts/sync_merula.sh <branch, tag or commit>`),
then run the `Merula` workflow.

What the sync changes in Merula's files is listed step by step in `scripts/merula/port.py` (`adapt`):
no app of its own, no introduction and no short film, no "Open a Link", a close button, Pro asked before a title plays,
its own settings file and library file, texts in the language chosen inside Tanzeel, no words App Review objects to,
and nothing of Barq if Merula carries it.
"""


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp) / "Vendor"
        root.mkdir()
        copy(root)
        adapt(root)
        tables = strings(root)
        check(root, tables)
        engine = engine_version()
        version = json.loads(read(MERULA / "store/listing.json")).get("version", "?")
        if problems:
            print("\nMerula changed in a way this script doesn't know yet. Nothing in Tanzeel was changed.\n")
            for problem in problems:
                print("  ✗ " + problem)
            sys.exit(1)
        sources = PACKAGE / "Sources"
        for target in (sources / "Merula/Vendor", sources / "SahraCore", sources / "Merula/Resources"):
            if target.exists():
                shutil.rmtree(target)
        shutil.copytree(root, sources / "Merula/Vendor")
        shutil.copytree(MERULA / "Packages/SahraCore/Sources/SahraCore", sources / "SahraCore")
        (sources / "Merula/Resources").mkdir(parents=True)
        shutil.copyfile(MERULA / "Sahra/Resources/Acknowledgements.txt", sources / "Merula/Resources/Acknowledgements.txt")
        (sources / "Merula/Vendor/MerulaInfo.swift").write_text(
            f'/// Written by scripts/sync_merula.sh.\nenum MerulaInfo {{\n    nonisolated static let version = "{version}"\n    nonisolated static let commit = "{COMMIT[:7]}"\n}}\n', encoding="utf-8")
        (PACKAGE / "Engine.version").write_text(engine + "\n", encoding="utf-8")
        manifest = PACKAGE / "Package.swift"
        text = read(manifest)
        manifest.write_text(re.sub(r'(AetherEngine", exact: ")[\d.]+"', rf'\g<1>{engine}"', text), encoding="utf-8")
        (PACKAGE / "VENDORED.md").write_text(NOTE.format(version=version, commit=COMMIT, date=DATE, engine=engine), encoding="utf-8")
        vendored_strings.save("merula", tables)
    print(f"Merula {version} {COMMIT[:7]} ({DATE}) is in Packages/Merula.")


main()
