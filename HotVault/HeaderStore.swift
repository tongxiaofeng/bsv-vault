import Foundation

/// The app's own validated header chain (PRD H5). An actor so that PoW
/// validation of large batches stays off the main thread.
actor HeaderStore {
    static let headerSize = 80
    /// "BSVH1" + network byte + 4-byte big-endian base height.
    private static let prefixSize = 10

    private let chain: HeaderChain?
    private let fileURL: URL
    private let loadError: String?
    /// Height of the first stored header; fixed by the checkpoint.
    let baseHeight: Int
    /// Lowest height whose merkle root this device knows (0 with the bundled history).
    let earliestHeight: Int

    init(network: BSVNetwork, directory: URL) {
        fileURL = directory.appendingPathComponent("headers.bin")
        var chain: HeaderChain?
        var failure: String?
        if let data = try? Data(contentsOf: fileURL) {
            // A file from a build with another checkpoint is rejected here; start over from ours.
            chain = try? HeaderChain(serialized: data)
        }
        if chain == nil {
            do { chain = try HeaderChain(network: network) } catch { failure = error.localizedDescription }
        }
        self.chain = chain
        loadError = failure
        let prefix = chain?.serialize().prefix(HeaderStore.prefixSize) ?? Data()
        baseHeight = prefix.count == HeaderStore.prefixSize ? prefix.suffix(4).reduce(0) { $0 << 8 | Int($1) } : 0
        earliestHeight = chain?.earliestHeight ?? baseHeight
    }

    private func requireChain() throws -> HeaderChain {
        guard let chain else { throw AppError(String(localized: "区块头链无法初始化：\(loadError ?? "")")) }
        return chain
    }

    var tipHeight: Int { chain?.tipHeight ?? 0 }
    var checkpointHeight: Int { chain?.checkpointHeight ?? 0 }

    func merkleRoot(height: Int) throws -> String { try requireChain().merkleRoot(height: height) }

    @discardableResult
    func add(startHeight: Int, raw: Data) throws -> HeaderAddResult {
        // Re-base the slice: the kernel bridge expects a standalone buffer.
        try requireChain().addHeaders(startHeight: startHeight, raw: Data(raw))
    }

    func persist() throws {
        try Disk.write(try requireChain().serialize(), to: fileURL)
    }

    /// Raw headers for heights `from ... from+count-1`, cut from the serialized chain.
    func rawHeaders(from: Int, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        let all = try requireChain().serialize()
        let start = HeaderStore.prefixSize + (from - baseHeight) * HeaderStore.headerSize
        let end = start + count * HeaderStore.headerSize
        guard from >= baseHeight, end <= all.count else { throw AppError(String(localized: "本机没有高度 \(String(from)) 起的 \(String(count)) 个区块头。")) }
        return all.subdata(in: start..<end)
    }

    /// Extends the chain to the data source's tip. Every header is validated
    /// by the kernel; the source only supplies candidates.
    func sync(source: ChainDataSource, progress: @Sendable (Int, Int) async -> Void) async throws {
        let chain = try requireChain()
        let apiTip = try await source.tipHeight()
        guard apiTip > chain.tipHeight else { return }
        let files = (try? await source.headerFiles()) ?? HeaderFileIndex()
        var next = chain.tipHeight + 1
        var latestTried = false
        var steppedBack = false
        while next <= apiTip {
            try Task.checkCancellation()
            await progress(chain.tipHeight, apiTip)
            let before = chain.tipHeight
            do {
                if let file = files.ranges.first(where: { $0.from <= next && next <= $0.to }) {
                    let data = try await source.download(file.url)
                    guard data.count == (file.to - file.from + 1) * HeaderStore.headerSize else {
                        throw DataSourceError.badResponse("header file")
                    }
                    try add(startHeight: next, raw: data.dropFirst((next - file.from) * HeaderStore.headerSize))
                } else if !latestTried, let latest = files.latest, let lastTo = files.ranges.last?.to, next > lastTo {
                    latestTried = true
                    // The file's start height is only implied; if it is not what we assume the kernel refuses it.
                    let data = try await source.download(latest)
                    let skip = (next - lastTo - 1) * HeaderStore.headerSize
                    guard data.count % HeaderStore.headerSize == 0, data.count > skip,
                          (try? add(startHeight: next, raw: data.dropFirst(skip))) != nil,
                          chain.tipHeight > before else { continue }
                } else {
                    var raw = Data()
                    // After stepping back the whole branch must arrive in one batch to be compared by work.
                    for height in next...min(next + (steppedBack ? 299 : 19), apiTip) {
                        try Task.checkCancellation()
                        raw.append(try await source.header(height: height))
                    }
                    try add(startHeight: next, raw: raw)
                }
            } catch let error as KernelError {
                // Our tip may be on a branch the source has left: offer the source's
                // recent headers once and let the kernel choose by accumulated work.
                guard !steppedBack else { throw error }
                steppedBack = true
                latestTried = true
                next = max(chain.checkpointHeight + 1, chain.tipHeight - 100)
                continue
            }
            try persist()
            if chain.tipHeight == before, next <= before {
                // The source's branch matched ours or carried less work; continue from our tip.
                next = before + 1
                continue
            }
            guard chain.tipHeight > before else { throw AppError(String(localized: "区块头同步没有进展，数据源可能落后或不一致。")) }
            next = chain.tipHeight + 1
        }
        await progress(chain.tipHeight, apiTip)
    }
}
