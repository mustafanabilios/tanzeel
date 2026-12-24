#if DEBUG
import SwiftUI

/// Puts the app in a given state for screenshots: launch with `-demo <screen>`.
@MainActor
enum Demo {
    static var name: String? { UserDefaults.standard.string(forKey: "demo") }
    static var isOn: Bool { name != nil }

    /// The phone's owner, then the people around.
    private static var names: [String] {
        switch Locale.current.language.languageCode?.identifier {
        case "ar": return ["مصطفى", "أحمد", "سارة", "يوسف", "ليلى"]
        case "es": return ["Lucía", "Mateo", "Sofía", "Diego", "Elena"]
        case "fr": return ["Emma", "Louis", "Chloé", "Hugo", "Inès"]
        case "de": return ["Emma", "Lukas", "Mia", "Jonas", "Lena"]
        case "pt": return ["Ana", "Pedro", "Júlia", "Lucas", "Beatriz"]
        case "tr": return ["Elif", "Mehmet", "Zeynep", "Kerem", "Ayşe"]
        case "ru": return ["Анна", "Иван", "Мария", "Дима", "Соня"]
        case "ja": return ["さくら", "はると", "ゆい", "そうた", "あおい"]
        case "ko": return ["지우", "민준", "서연", "도윤", "하은"]
        case "zh": return ["小雨", "小明", "思思", "浩然", "佳佳"]
        case "hi": return ["आरव", "प्रिया", "रोहन", "अनन्या", "कबीर"]
        default: return ["Emma", "Jack", "Mia", "Leo", "Zoe"]
        }
    }

    static func apply(to flow: Flow) {
        guard let name else { return }
        let settings = BarqSettings.shared
        let names = names
        settings.deviceName = names[0]
        settings.onboarded = name != "welcome"
        let friend = names[1]
        let files = (1...12).map { OutgoingFile(demo: "IMG_\($0).HEIC", size: 200_000_000) }
        let peer = PeerDevice(id: "1", name: friend, endpoint: NWEndpointBox(endpoint: .hostPort(host: "127.0.0.1", port: 9)))
        var transfer = ActiveTransfer(direction: .sent, peerName: friend, isAndroid: false, fileCount: 12, totalBytes: 2_400_000_000, phase: .waiting)

        switch name {
        case "what": flow.go(.sendWhat)
        case "looking": flow.selection.showDemo(files); flow.go(.sendWho)
        case "who":
            flow.selection.showDemo(files)
            PeerService.shared.showDemo(names.dropFirst().enumerated().map { PeerDevice(id: "\($0.offset + 1)", name: $0.element, endpoint: peer.endpoint) })
            flow.go(.sendWho)
        case "receive": PeerService.shared.showDemo([]); flow.go(.receive)
        case "incoming":
            flow.go(.receive)
            TransferCenter.shared.incoming = IncomingRequest(id: "1", senderName: friend, files: files.map { OfferFile(name: $0.name, size: $0.size) }, totalBytes: 2_400_000_000)
        case "scan": flow.go(.android)
        case "joining": flow.go(.android); AndroidLink.shared.showDemo(.joining, name: names[2])
        case "web": WebShareCenter.shared.showDemo(); flow.go(.web)
        case "linked": flow.go(.linked); AndroidLink.shared.showDemo(.linked, name: names[2])
        case "waiting": transfer.delivered = true; TransferCenter.shared.active = transfer
        case "progress", "hint", "reconnecting":
            transfer.phase = .transferring
            transfer.startedAt = Date()
            transfer.transferred = 1_512_000_000
            transfer.speed = 4_200_000
            if name != "hint" { transfer.speed = 24_600_000 }
            transfer.suggestLeavingWiFi = name == "hint"
            transfer.reconnecting = name == "reconnecting"
            TransferCenter.shared.active = transfer
        case "done":
            transfer.direction = .received
            transfer.phase = .done
            transfer.startedAt = Date().addingTimeInterval(-97.6)
            transfer.finishedAt = Date()
            transfer.savedToPhotos = 12
            TransferCenter.shared.active = transfer
        case "failed":
            transfer.phase = .failed(BarqError.connectionClosed.errorDescription ?? "")
            TransferCenter.shared.active = transfer
        default: break
        }
    }
}
#endif
