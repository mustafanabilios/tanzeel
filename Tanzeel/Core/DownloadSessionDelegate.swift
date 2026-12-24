import Foundation

/// Result of a finished URLSession task, translated into something the manager can act on.
struct CompletionInfo {
    var succeeded: Bool
    var isCancelled: Bool
    var resumeData: Data?
    var isTransient: Bool
    var message: String?
    var code: URLError.Code?
    /// Bytes this task received before it ended (set by the delegate).
    var receivedBytes: Int64 = 0

    /// A connection the server turned away before sending anything — the pattern of a server
    /// that limits parallel connections. A weak or dropped network looks different (timeouts,
    /// "offline", or a connection that dies mid-transfer), and must never reduce connections.
    var looksLikeServerRefusal: Bool {
        guard !succeeded, !isCancelled, receivedBytes == 0, let code else { return false }
        return [.networkConnectionLost, .cannotConnectToHost, .badServerResponse, .cannotParseResponse].contains(code)
    }

    /// No room left, or the file can't be written: trying again won't help.
    var isStorageProblem = false
    /// Something only the person or the site can fix. Everything else is worth trying again.
    var isPermanent = false

    init(error: Error?) {
        guard let error else {
            succeeded = true
            isCancelled = false
            resumeData = nil
            isTransient = false
            message = nil
            return
        }
        succeeded = false
        let urlError = error as? URLError
        code = urlError?.code
        resumeData = urlError?.downloadTaskResumeData
        isCancelled = urlError?.code == .cancelled
        isTransient = CompletionInfo.transientCodes.contains(urlError?.code ?? .unknown)
        isStorageProblem = [.cannotWriteToFile, .cannotCreateFile, .cannotMoveFile].contains(urlError?.code ?? .unknown)
            || CompletionInfo.isFullDisk(error)
        isPermanent = isStorageProblem || CompletionInfo.permanentCodes.contains(urlError?.code ?? .unknown)
        message = CompletionInfo.arabicMessage(for: urlError) ?? error.localizedDescription
    }

    static func isFullDisk(_ error: Error) -> Bool {
        let raw = error as NSError
        return [raw, raw.userInfo[NSUnderlyingErrorKey] as? NSError].contains {
            ($0?.domain == NSPOSIXErrorDomain && $0?.code == Int(ENOSPC))
                || ($0?.domain == NSCocoaErrorDomain && $0?.code == NSFileWriteOutOfSpaceError)
        }
    }

    private static let transientCodes: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
        .dnsLookupFailed, .cannotFindHost, .secureConnectionFailed, .internationalRoamingOff,
        .dataNotAllowed, .callIsActive, .backgroundSessionWasDisconnected, .cannotLoadFromNetwork
    ]

    private static let permanentCodes: Set<URLError.Code> = [
        .badURL, .unsupportedURL, .userAuthenticationRequired, .userCancelledAuthentication,
        .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
        .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired,
        .appTransportSecurityRequiresSecureConnection
    ]

    static func arabicMessage(for error: URLError?) -> String? {
        guard let error else { return nil }
        switch error.code {
        case .notConnectedToInternet: return tr("لا يوجد اتصال بالإنترنت", "No internet connection")
        case .timedOut: return tr("انتهت مهلة الاتصال بالخادم", "The server took too long to respond")
        case .networkConnectionLost: return tr("انقطع الاتصال أثناء النقل", "The connection was lost during the transfer")
        case .cannotFindHost, .dnsLookupFailed: return tr("تعذّر العثور على الخادم", "Couldn't find the server")
        case .cannotConnectToHost: return tr("تعذّر الاتصال بالخادم", "Couldn't connect to the server")
        case .badURL, .unsupportedURL: return tr("الرابط غير صالح", "Invalid link")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return tr("فشل الاتصال الآمن بالخادم", "Secure connection to the server failed")
        case .fileDoesNotExist, .resourceUnavailable: return tr("الملف غير موجود على الخادم", "File not found on the server")
        case .userAuthenticationRequired, .userCancelledAuthentication: return tr("الخادم يطلب تسجيل الدخول", "The server requires signing in")
        case .cannotWriteToFile, .cannotCreateFile, .cannotMoveFile: return tr("تعذّر حفظ الملف — تحقق من المساحة المتاحة", "Couldn't save the file — check available storage")
        case .dataNotAllowed: return tr("بيانات الجوال غير مسموحة لهذا النقل", "Cellular data isn't allowed for this transfer")
        case .cancelled: return tr("تم الإيقاف", "Stopped")
        default: return nil
        }
    }
}

/// Facts about a finished piece, collected on the delegate queue.
struct PieceArrival {
    var statusCode: Int
    var contentRange: ContentRange?
    /// ETag or date of the version these bytes came from.
    var tag: String?
    var fileSize: Int64
    /// Where the bytes were parked until they are checked.
    var incoming: URL
}

/// URLSession delegate. Runs on URLSession's private serial queue;
/// everything that touches app state hops to the main actor in FIFO order.
final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var lastForward: [Int: TimeInterval] = [:]

    private func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { work() }
        }
    }

    // MARK: Progress

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let tag = TaskTag(downloadTask.taskDescription) else { return }
        let taskID = downloadTask.laneKey
        let now = ProcessInfo.processInfo.systemUptime

        // Throttle to ~4 updates/second per task to keep the UI light.
        lock.lock()
        let last = lastForward[taskID]
        let isLastChunk = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        let forward = last == nil || isLastChunk || now - (last ?? 0) >= 0.25
        if forward { lastForward[taskID] = now }
        lock.unlock()
        guard forward else { return }

        onMain {
            DownloadManager.shared.handleProgress(tag: tag,
                                                  taskIdentifier: taskID,
                                                  written: totalBytesWritten,
                                                  expected: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didResumeAtOffset fileOffset: Int64,
                    expectedTotalBytes: Int64) {
        guard let tag = TaskTag(downloadTask.taskDescription) else { return }
        let taskID = downloadTask.laneKey
        onMain {
            DownloadManager.shared.handleProgress(tag: tag,
                                                  taskIdentifier: taskID,
                                                  written: fileOffset,
                                                  expected: expectedTotalBytes)
        }
    }

    // MARK: Finished file

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let tag = TaskTag(downloadTask.taskDescription) else {
            try? FileManager.default.removeItem(at: location)
            return
        }
        let taskID = downloadTask.laneKey
        let response = downloadTask.response as? HTTPURLResponse
        let status = response?.statusCode ?? 200
        let retryAfter = response?.retryAfter
        let id = tag.id

        if let index = tag.piece {
            // The temp file is deleted when this method returns: park it now, verify on main.
            // The fast lane parks its copy elsewhere: both copies can finish at the same moment.
            let parked = DownloadPaths.incomingPieceURL(for: id, index: index)
            let incoming = tag.lane >= FastPool.firstLane ? parked.appendingPathExtension("fast") : parked
            let arrival = PieceArrival(statusCode: status,
                                       contentRange: ContentRange(response?.value(forHTTPHeaderField: "Content-Range")),
                                       tag: response.flatMap(RangeProbe.tag),
                                       fileSize: DownloadPaths.fileSize(location) ?? -1,
                                       incoming: incoming)
            guard (200..<300).contains(status) else {
                try? FileManager.default.removeItem(at: location)
                onMain {
                    DownloadManager.shared.handlePieceHTTPError(id: id, index: index, taskIdentifier: taskID, statusCode: status,
                                                                retryAfter: retryAfter)
                }
                return
            }
            do {
                if FileManager.default.fileExists(atPath: incoming.path) {
                    try FileManager.default.removeItem(at: incoming)
                }
                arrival.stamp(location)
                try FileManager.default.moveItem(at: location, to: incoming)
                onMain {
                    DownloadManager.shared.handlePieceArrival(id: id, index: index, taskIdentifier: taskID, arrival: arrival)
                }
            } catch {
                let message = tr("تعذّر حفظ الملف: \(error.localizedDescription)", "Couldn't save the file: \(error.localizedDescription)")
                onMain {
                    DownloadManager.shared.handleLocalFailure(id: id, taskIdentifier: taskID, message: message)
                }
            }
            return
        }

        let suggested = response?.suggestedFilename
        let mimeType = response?.mimeType

        guard (200..<300).contains(status) else {
            try? FileManager.default.removeItem(at: location)
            onMain {
                DownloadManager.shared.handleServerError(id: id, taskIdentifier: taskID, statusCode: status, retryAfter: retryAfter)
            }
            return
        }

        let staged = DownloadPaths.stagedURL(for: id)
        do {
            if FileManager.default.fileExists(atPath: staged.path) {
                try FileManager.default.removeItem(at: staged)
            }
            try FileManager.default.moveItem(at: location, to: staged)
            onMain {
                DownloadManager.shared.finalizeStagedFile(id: id, suggestedName: suggested, mimeType: mimeType)
            }
        } catch {
            let message = tr("تعذّر حفظ الملف: \(error.localizedDescription)", "Couldn't save the file: \(error.localizedDescription)")
            onMain {
                DownloadManager.shared.handleLocalFailure(id: id, taskIdentifier: taskID, message: message)
            }
        }
    }

    // MARK: Completion

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.laneKey
        lock.lock()
        lastForward[taskID] = nil
        lock.unlock()

        guard let tag = TaskTag(task.taskDescription) else { return }
        var info = CompletionInfo(error: error)
        info.receivedBytes = task.countOfBytesReceived
        onMain {
            DownloadManager.shared.handleCompletion(tag: tag, taskIdentifier: taskID, info: info)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier
        onMain {
            DownloadManager.shared.backgroundEventsFinished(identifier: identifier)
        }
    }
}
