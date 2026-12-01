import Foundation

/// Result of a finished URLSession task, translated into something the manager can act on.
struct CompletionInfo {
    var succeeded: Bool
    var isCancelled: Bool
    var resumeData: Data?
    var isTransient: Bool
    var message: String?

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
        resumeData = urlError?.downloadTaskResumeData
        isCancelled = urlError?.code == .cancelled
        isTransient = CompletionInfo.transientCodes.contains(urlError?.code ?? .unknown)
        message = CompletionInfo.arabicMessage(for: urlError) ?? error.localizedDescription
    }

    private static let transientCodes: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
        .dnsLookupFailed, .cannotFindHost, .secureConnectionFailed, .internationalRoamingOff,
        .dataNotAllowed, .callIsActive, .backgroundSessionWasDisconnected, .cannotLoadFromNetwork
    ]

    static func arabicMessage(for error: URLError?) -> String? {
        guard let error else { return nil }
        switch error.code {
        case .notConnectedToInternet: return tr("لا يوجد اتصال بالإنترنت", "No internet connection")
        case .timedOut: return tr("انتهت مهلة الاتصال بالخادم", "The server took too long to respond")
        case .networkConnectionLost: return tr("انقطع الاتصال أثناء التحميل", "The connection was lost during the download")
        case .cannotFindHost, .dnsLookupFailed: return tr("تعذّر العثور على الخادم", "Couldn't find the server")
        case .cannotConnectToHost: return tr("تعذّر الاتصال بالخادم", "Couldn't connect to the server")
        case .badURL, .unsupportedURL: return tr("الرابط غير صالح", "Invalid link")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return tr("فشل الاتصال الآمن بالخادم", "Secure connection to the server failed")
        case .fileDoesNotExist, .resourceUnavailable: return tr("الملف غير موجود على الخادم", "File not found on the server")
        case .userAuthenticationRequired, .userCancelledAuthentication: return tr("الخادم يطلب تسجيل الدخول", "The server requires signing in")
        case .cannotWriteToFile, .cannotCreateFile, .cannotMoveFile: return tr("تعذّر حفظ الملف — تحقق من المساحة المتاحة", "Couldn't save the file — check available storage")
        case .dataNotAllowed: return tr("بيانات الجوال غير مسموحة لهذا التحميل", "Cellular data isn't allowed for this download")
        case .cancelled: return tr("تم الإيقاف", "Stopped")
        default: return nil
        }
    }
}

/// URLSession delegate. Runs on URLSession's private serial queue;
/// everything that touches app state hops to the main actor in FIFO order.
final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var lastForward: [Int: TimeInterval] = [:]

    private static func itemID(of task: URLSessionTask) -> UUID? {
        guard let description = task.taskDescription else { return nil }
        return UUID(uuidString: description)
    }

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
        guard let id = Self.itemID(of: downloadTask) else { return }
        let taskID = downloadTask.taskIdentifier
        let now = ProcessInfo.processInfo.systemUptime

        // Throttle to ~4 updates/second per task to keep the UI light.
        lock.lock()
        let last = lastForward[taskID] ?? 0
        let isLastChunk = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        let forward = isLastChunk || now - last >= 0.25
        if forward { lastForward[taskID] = now }
        lock.unlock()
        guard forward else { return }

        onMain {
            DownloadManager.shared.handleProgress(id: id,
                                                  taskIdentifier: taskID,
                                                  written: totalBytesWritten,
                                                  expected: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didResumeAtOffset fileOffset: Int64,
                    expectedTotalBytes: Int64) {
        guard let id = Self.itemID(of: downloadTask) else { return }
        let taskID = downloadTask.taskIdentifier
        onMain {
            DownloadManager.shared.handleProgress(id: id,
                                                  taskIdentifier: taskID,
                                                  written: fileOffset,
                                                  expected: expectedTotalBytes)
        }
    }

    // MARK: Finished file

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let id = Self.itemID(of: downloadTask) else {
            try? FileManager.default.removeItem(at: location)
            return
        }
        let taskID = downloadTask.taskIdentifier
        let response = downloadTask.response
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        let suggested = response?.suggestedFilename
        let mimeType = response?.mimeType

        guard (200..<300).contains(status) else {
            try? FileManager.default.removeItem(at: location)
            onMain {
                DownloadManager.shared.handleServerError(id: id, taskIdentifier: taskID, statusCode: status)
            }
            return
        }

        // The temp file is deleted as soon as this method returns,
        // so move it synchronously into our private staging folder.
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
        let taskID = task.taskIdentifier
        lock.lock()
        lastForward[taskID] = nil
        lock.unlock()

        guard let id = Self.itemID(of: task) else { return }
        let info = CompletionInfo(error: error)
        onMain {
            DownloadManager.shared.handleCompletion(id: id, taskIdentifier: taskID, info: info)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onMain {
            DownloadManager.shared.backgroundEventsFinished()
        }
    }
}
