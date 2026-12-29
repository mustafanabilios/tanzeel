# UnRAR in Tanzeel

`Sources/UnRAR/src` is UnRAR 7.21 (27 April 2026), taken from the source package `unrar2-cffi 0.5.0` on PyPI
and compared line by line with the independent copy github.com/aawc/unrar (7.20.1): the differences are
the author's own fixes. Only line endings were changed, and files Tanzeel doesn't need were left out.

`tanzeel_rar.cpp` / `include/tanzeel_rar.h` are Tanzeel's: list an archive, read chosen files as bytes.
The library never writes to disk here. `Tanzeel/Files/RarArchive.swift` is the only user.

To update: replace `src`, run `archive-tests.yml`.
