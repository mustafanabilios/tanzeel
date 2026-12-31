# Merula inside Tanzeel

`Sources/Merula/Vendor`, `Sources/SahraCore`, `Sources/Merula/Resources` and `Engine.version` come from
https://github.com/mustafanabilios/Merula and are written by `scripts/sync_merula.sh`. Don't edit them here:
the next sync replaces them. Tanzeel's own part is `Sources/Merula/Bridge` and `Tanzeel/MerulaIntegration`.

- Version: 1.0
- Commit: `3b25be5db8cefd78ed131fe712a3f2cd518eb9d2`
- Commit date: 2026-12-30
- Engine: AetherEngine 7.87.0

To bring in a newer Merula: `scripts/sync_merula.sh` (or `scripts/sync_merula.sh <branch, tag or commit>`),
then run the `Merula` workflow.

What the sync changes in Merula's files is listed step by step in `scripts/merula/port.py` (`adapt`):
no app of its own, no introduction and no short film, no "Open a Link", a close button, Pro asked before a title plays,
its own settings file and library file, texts in the language chosen inside Tanzeel, no words App Review objects to,
and nothing of Barq if Merula carries it.
