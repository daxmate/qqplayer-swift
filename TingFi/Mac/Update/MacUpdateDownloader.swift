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

final class MacUpdateDownloader: NSObject {
    typealias ProgressHandler = @MainActor (UpdateDownloadProgress) -> Void
    typealias CompletionHandler = @MainActor (Result<MacUpdateDownloadResult, MacUpdateDownloadFailure>) -> Void

    private let policy: UpdateDownloadPolicy
    private let destination: URL
    private let primaryAsset: UpdateAsset
    private let mirrorAsset: UpdateAsset?
    private var currentAsset: UpdateAsset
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
        self.currentAsset = primary
        self.expectedTotal = primary.byteCount ?? 0
        self.policy = policy
        self.progressHandler = progress
        self.completionHandler = completion
        super.init()
    }

    deinit {
        timer?.invalidate()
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
        currentAsset = asset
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
        MainActor.assumeIsolated {
            progressHandler(UpdateDownloadProgress(bytes: bytesWritten, total: expectedTotal, bytesPerSecond: speed))
        }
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
        MainActor.assumeIsolated {
            completionHandler(result)
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension MacUpdateDownloader: URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard downloadTask === task, !finished else { return }
        self.bytesWritten = totalBytesWritten
        lastDataAt = Date()
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedTotal
        let elapsed = max(Date().timeIntervalSince(segmentStartedAt), 0.001)
        let speed = Double(totalBytesWritten) / elapsed
        MainActor.assumeIsolated {
            progressHandler(UpdateDownloadProgress(bytes: totalBytesWritten, total: total, bytesPerSecond: speed))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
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

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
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
