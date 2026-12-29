// swift-tools-version: 5.9
import PackageDescription

// UnRAR 7.21 by Alexander Roshal, unchanged (see LICENSE-UnRAR.txt), behind the small bridge in
// tanzeel_rar.cpp. Only for reading RAR archives: its license forbids using it to make them.
let package = Package(
    name: "UnRAR",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "UnRAR", type: .static, targets: ["UnRAR"])],
    targets: [
        .target(
            name: "UnRAR",
            // These are included by other files, not compiled by themselves.
            exclude: [
                "src/arccmt.cpp",
                "src/blake2s_sse.cpp",
                "src/blake2sp.cpp",
                "src/cmdfilter.cpp",
                "src/cmdmix.cpp",
                "src/coder.cpp",
                "src/crypt1.cpp",
                "src/crypt2.cpp",
                "src/crypt3.cpp",
                "src/crypt5.cpp",
                "src/hardlinks.cpp",
                "src/log.cpp",
                "src/model.cpp",
                "src/suballoc.cpp",
                "src/threadmisc.cpp",
                "src/uicommon.cpp",
                "src/uiconsole.cpp",
                "src/uisilent.cpp",
                "src/ulinks.cpp",
                "src/unpack15.cpp",
                "src/unpack20.cpp",
                "src/unpack30.cpp",
                "src/unpack50.cpp",
                "src/unpack50frag.cpp",
                "src/unpack50mt.cpp",
                "src/unpackinline.cpp",
                "src/uowners.cpp",
                "src/win32acl.cpp",
                "src/win32lnk.cpp",
                "src/win32stm.cpp",
            ],
            publicHeadersPath: "include",
            cxxSettings: [.define("RARDLL"), .define("SILENT"), .define("_FILE_OFFSET_BITS", to: "64"), .unsafeFlags(["-w"])]
        )
    ],
    cxxLanguageStandard: .cxx17
)
