//  ⚠️ 2026-12-04 起更新入口由 Sparkle 接管（见 SparkleUpdater.swift），本文件保留待真机验证后移除。
//
//  MacUpdateDownloader.swift
//  TingFi
//  TingFiMac target only.
//
//  单次更新包下载：URLSessionDownloadTask + delegate 进度 + 速度采样 + 一次切源。
//  回调统一在主线程送出（session 的 delegateQueue = main），控制器按快照更新 UI。
//

import Foundation

enum MacUpdateDownloadFailure: Error, Equatable {
    case cancelled
    case httpStatus(Int)
    case transport(String)
    case filesystem(String)
}

/// 下载成功的产物与**实际使用的源**（校验必须用该源的 sha256）。
struct MacUpdateDownloadResult: Equatable {
    let fileURL: URL
    let asset: UpdateAsset
}

/// 全部可变状态只在主线程读写：「URLSession」的 delegateQueue 固定 .main，
/// 计时器挂在 main RunLoop，控制器（MacUpdateController）本身是 @MainActor。
/// Swift 6 下 URLSessionDelegate 要求 Sendable —— 用「类整体 @MainActor +
/// 协议回调 nonisolated + assumeIsolated」表达这一事实，而不是把类标成 unchecked Sendable 来逃逸检查。
@MainActor
final class MacUpdateDownloader: NSObject {
    typealias ProgressHandler = @MainActor (UpdateDownloadProgress) -> Void
    typealias CompletionHandler = @MainActor (Result<MacUpdateDownloadResult, MacUpdateDownloadFailure>) -> Void

    private let policy: UpdateDownloadPolicy
    private let destination: URL
    private let primaryAsset: UpdateAsset
    private let mirrorAsset: UpdateAsset?
    /// 当前使用的源。镜像切换是**单向一次**的（`hasSwitched` 只从 false 置 true），
    /// 用计算属性表达，Sendable 类里就不再留「可变的非 Sendable 存储属性」。
    private var currentAsset: UpdateAsset {
        hasSwitched ? (mirrorAsset ?? primaryAsset) : primaryAsset
    }
    private var expectedTotal: Int64
    private let progressHandler: ProgressHandler
    private let completionHandler: CompletionHandler

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var timer: Timer?
    private var segmentStartedAt = Date()
    private var lastDataAt = Date()
    private var bytesWritten: Int64 = 0
    private var hasSwitched = false
    private var finished = false

    init(
        primary: UpdateAsset,
        mirror: UpdateAsset?,
        destination: URL,
        policy: UpdateDownloadPolicy = UpdateDownloadPolicy(),
        progress: @escaping ProgressHandler,
        completion: @escaping CompletionHandler
    ) {
        self.primaryAsset = primary
        self.mirrorAsset = mirror == nil || mirror?.url == primary.url ? nil : mirror
        self.destination = destination
        self.expectedTotal = primary.byteCount ?? 0
        self.policy = policy
        self.progressHandler = progress
        self.completionHandler = completion
        super.init()
    }

    deinit {
        // deinit 是 nonisolated；Timer 只在主线程创建 / 失效，dealloc 也在主线程。
        MainActor.assumeIsolated { timer?.invalidate() }
    }

    func start() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        self.session = session
        startTask(primaryAsset)

        let timer = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        finish(.failure(.cancelled))
    }

    // MARK: - 内部

    private func startTask(_ asset: UpdateAsset) {
        // currentAsset 由 hasSwitched 推导（切换点已先置位），这里不再重复写入。
        if let byteCount = asset.byteCount { expectedTotal = byteCount }
        segmentStartedAt = Date()
        lastDataAt = Date()
        bytesWritten = 0
        var request = URLRequest(url: asset.url)
        request.timeoutInterval = 30
        let task = session?.downloadTask(with: request)
        self.task = task
        task?.resume()
    }

    @objc private func tick() {
        guard !finished, let task, task.state == .running else { return }
        let now = Date()
        let elapsed = max(now.timeIntervalSince(segmentStartedAt), 0.001)
        let speed = Double(bytesWritten) / elapsed
        let sample = UpdateDownloadPolicy.Sample(
            elapsed: now.timeIntervalSince(segmentStartedAt),
            averageBytesPerSecond: speed,
            secondsSinceLastData: now.timeIntervalSince(lastDataAt)
        )
        progressHandler(UpdateDownloadProgress(bytes: bytesWritten, total: expectedTotal, bytesPerSecond: speed))
        if policy.action(for: sample, hasSwitched: hasSwitched, hasMirror: mirrorAsset != nil) == .switchToMirror {
            switchToMirror(reason: "slow-start")
        }
    }

    /// 连接失败 / HTTP 非 2xx / 无数据 / 太慢 → 有镜像就切一次，否则按失败收尾。
    private func switchToMirror(reason: String) {
        guard let mirrorAsset, !hasSwitched, !finished else { return }
        hasSwitched = true
        AppLog.warn(.general, "⚠️ update download switch to mirror reason=\(reason)")
        task?.cancel()
        startTask(mirrorAsset)
    }

    private func handleTransferFailure(_ failure: MacUpdateDownloadFailure) {
        guard !hasSwitched, mirrorAsset != nil else {
            finish(.failure(failure))
            return
        }
        switchToMirror(reason: "transfer-failure")
    }

    private func finish(_ result: Result<MacUpdateDownloadResult, MacUpdateDownloadFailure>) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        let currentTask = task
        task = nil
        currentTask?.cancel()
        session?.invalidateAndCancel()
        session = nil
        completionHandler(result)
    }
}

// MARK: - URLSessionDownloadDelegate

// 协议回调在 URLSession 的 delegateQueue（构造时固定 .main）上派发；
// 类整体是 @MainActor，因此这些 nonisolated 入口显式 assumeIsolated 回到主隔离域。
extension MacUpdateDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        MainActor.assumeIsolated {
            guard downloadTask === task, !finished else { return }
            self.bytesWritten = totalBytesWritten
            lastDataAt = Date()
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedTotal
            let elapsed = max(Date().timeIntervalSince(segmentStartedAt), 0.001)
            let speed = Double(totalBytesWritten) / elapsed
            progressHandler(UpdateDownloadProgress(bytes: totalBytesWritten, total: total, bytesPerSecond: speed))
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        MainActor.assumeIsolated {
            guard downloadTask === task, !finished else { return }
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(status) else {
                handleTransferFailure(.httpStatus(status))
                return
            }
            let fileManager = FileManager.default
            do {
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.moveItem(at: location, to: destination)
                finish(.success(MacUpdateDownloadResult(fileURL: destination, asset: currentAsset)))
            } catch {
                finish(.failure(.filesystem(error.localizedDescription)))
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            guard task === self.task, !finished else { return }
            guard let error else { return }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                finish(.failure(.cancelled))
            } else {
                handleTransferFailure(.transport(error.localizedDescription))
            }
        }
    }
}
