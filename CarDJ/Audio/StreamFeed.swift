import AVFoundation

/// Hands a converted stream to AVPlayer as if it were a file, while it is still arriving.
///
/// Navidrome converts a song while it sends it, so there is no length, and nobody can ask for a part of it. AVFoundation plays
/// that like a radio station: without the audio tap, so without even loudness and without the visualizer. Here the app receives
/// the stream itself, as fast as it comes, and passes it on piece by piece. That helps on the road, too: when the
/// connection breaks, the feed goes on from the same place and AVPlayer doesn't notice, and a song that was heard is on the phone.
final class StreamFeed: NSObject, @unchecked Sendable {
    let asset: AVURLAsset
    /// Everything has arrived: a copy of the file to keep, and how many seconds are in it. Not called on the main thread.
    private let onComplete: (URL, Double) -> Void

    // Everything below belongs to this queue.
    private let queue = DispatchQueue(label: "cardj.stream", qos: .userInitiated)
    private let base: URL
    private let offset: Int
    private let seconds: Double
    private let bytesPerSecond: Double
    /// For long items: seconds to be received ahead of what is heard. An hour of music nobody may listen to costs data.
    private let ahead: Double?

    /// The length AVPlayer is told: more than will come. What is missing at the end is filled with silence, which nobody hears,
    /// because the player stops where the song ends.
    private let announced: Int
    private static let margin = 256 * 1024

    private let file: URL
    private let writer: FileHandle
    private let reader: FileHandle
    private var frames = ADTSFrames()
    private var stored = 0
    private var firstData: Date?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var requests: [AVAssetResourceLoadingRequest] = []
    private var complete = false
    private var closed = false
    private var retries = 0
    /// Seconds received when the current connection was made.
    private var startedAt = 0.0
    private var position = 0.0
    private var suspended = false

    /// `url`: the stream of the whole song. `offset`: whole seconds to leave out at the beginning.
    init?(url: URL, offset: Int, duration: Double, kbps: Int, ahead: Double?, onComplete: @escaping (URL, Double) -> Void) {
        guard duration - Double(offset) > 1 else { return nil }
        self.onComplete = onComplete
        base = url
        self.offset = offset
        self.ahead = ahead
        seconds = duration - Double(offset)
        bytesPerSecond = Double(kbps) * 125
        announced = Int(seconds * bytesPerSecond * 1.15) + 2 * Self.margin
        file = FileManager.default.temporaryDirectory.appendingPathComponent("stream-\(UUID().uuidString).aac")
        guard FileManager.default.createFile(atPath: file.path, contents: nil),
              let w = try? FileHandle(forWritingTo: file), let r = try? FileHandle(forReadingFrom: file),
              let own = URL(string: "cardj-stream://song/\(UUID().uuidString).aac") else { return nil }
        writer = w
        reader = r
        asset = AVURLAsset(url: own)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.timeoutIntervalForRequest = 15
        let q = OperationQueue()
        q.underlyingQueue = queue
        q.maxConcurrentOperationCount = 1
        session = URLSession(configuration: c, delegate: self, delegateQueue: q)
        queue.async { self.connect() }
    }

    deinit { try? FileManager.default.removeItem(at: file) }

    /// Not needed any more. Has to be called: the connection keeps the feed alive.
    func close() {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            self.task = nil
            self.session?.invalidateAndCancel()
            self.session = nil
            self.requests.forEach { $0.finishLoading(with: URLError(.cancelled)) }
            self.requests = []
        }
    }

    /// Bytes that have arrived.
    var received: Int { queue.sync { stored } }
    /// When the first of them came.
    var began: Date? { queue.sync { firstData } }

    /// Where the listener is, in seconds since the beginning of the stream.
    func heard(_ p: Double) {
        guard ahead != nil else { return }
        queue.async {
            self.position = p
            self.serve()
            self.regulate()
        }
    }

    // MARK: receiving

    /// The stream from here on: what has arrived already is left out.
    private func connect() {
        guard !closed, !complete, let session else { return }
        startedAt = frames.seconds
        let at = Int(startedAt)
        frames.continueStream(droppingSeconds: startedAt - Double(at))
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)
        if offset + at > 0 { c?.queryItems?.append(URLQueryItem(name: "timeOffset", value: String(offset + at))) }
        guard let url = c?.url else { return fail(URLError(.badURL)) }
        suspended = false
        task = session.dataTask(with: url)
        task?.resume()
    }

    private func take(_ data: Data) {
        let whole = frames.take(data)
        guard !whole.isEmpty else { return }
        do {
            try writer.write(contentsOf: whole)
        } catch {
            return fail(error)          // the phone is full
        }
        if firstData == nil { firstData = Date() }
        stored += whole.count
        retries = 0
        serve()
        regulate()
    }

    private func ended(_ error: Error?) {
        let got = frames.seconds
        // a clean end is only believed when the song is really over, or when asking for more brings nothing
        if error == nil && stored > 0 && (got > seconds - max(3, seconds * 0.02) || got - startedAt < 1) { return finish() }
        guard retries < (stored == 0 ? 1 : 60) else { return fail(error ?? URLError(.networkConnectionLost)) }
        retries += 1
        queue.asyncAfter(deadline: .now() + min(5, 0.3 * pow(1.6, Double(retries)))) { [weak self] in self?.connect() }
    }

    private func finish() {
        complete = true
        task = nil
        session?.finishTasksAndInvalidate()         // it holds on to the feed
        session = nil
        serve()
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("song-\(UUID().uuidString).aac")
        guard (try? FileManager.default.linkItem(at: file, to: copy)) != nil || (try? FileManager.default.copyItem(at: file, to: copy)) != nil else { return }
        onComplete(copy, frames.seconds)
    }

    private func fail(_ error: Error) {
        requests.forEach { $0.finishLoading(with: error) }
        requests = []
        close()
    }

    /// Long items: pause the connection while there is enough for the next minutes.
    private func regulate() {
        guard let ahead, let task else { return }
        let waiting = frames.seconds - position
        if !suspended && waiting > ahead {
            suspended = true
            task.suspend()
        } else if suspended && waiting < ahead * 0.7 {
            suspended = false
            task.resume()
        }
    }

    // MARK: passing on

    private func serve() {
        requests.removeAll { r in
            if r.isCancelled || r.isFinished { return true }
            if let info = r.contentInformationRequest, info.contentType == nil {
                guard stored > 0 else { return false }
                info.contentType = "public.aac-audio"
                info.contentLength = Int64(announced)
                info.isByteRangeAccessSupported = true
            }
            guard let d = r.dataRequest else {
                r.finishLoading()
                return true
            }
            let end = d.requestsAllDataToEndOfResource ? announced : min(announced, Int(d.requestedOffset) + d.requestedLength)
            while Int(d.currentOffset) < end {
                let at = Int(d.currentOffset), piece = bytes(from: at, to: min(end, at + 128 * 1024))
                if piece.isEmpty { return false }       // hasn't arrived yet
                d.respond(with: piece)
            }
            r.finishLoading()
            return true
        }
    }

    private func bytes(from: Int, to: Int) -> Data {
        // some look at the end of a file first: there will only be silence
        if from >= announced - Self.margin { return frames.silence(from: from - (announced - Self.margin), count: to - from) }
        if from < stored {
            // AVPlayer keeps what it gets in memory: of a long mix only the next minutes
            let allowed = ahead == nil ? stored : min(stored, Int((position + 300) * bytesPerSecond * 1.15) + Self.margin)
            guard from < allowed, (try? reader.seek(toOffset: UInt64(from))) != nil else { return Data() }
            return (try? reader.read(upToCount: min(to, allowed) - from)) ?? Data()
        }
        return complete ? frames.silence(from: from - stored, count: to - from) : Data()
    }
}

extension StreamFeed: AVAssetResourceLoaderDelegate {
    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource r: AVAssetResourceLoadingRequest) -> Bool {
        guard !closed else { return false }
        requests.append(r)
        queue.async { self.serve() }
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel r: AVAssetResourceLoadingRequest) { requests.removeAll { $0 === r } }
}

extension StreamFeed: URLSessionDataDelegate {
    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        // Navidrome reports its errors with status 200 and a page of text
        let good = (response as? HTTPURLResponse)?.statusCode ?? 200 < 300 && response.mimeType?.hasPrefix("audio") == true
        completionHandler(good ? .allow : .cancel)
        if !good && t === task {
            task = nil
            ended(URLError(.badServerResponse))
        }
    }

    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive data: Data) {
        if t === task && !closed { take(data) }
    }

    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard t === task, !closed else { return }
        task = nil
        ended(error)
    }
}

/// Takes an AAC stream (ADTS) apart into its frames, each 1024 samples long, so that it can be counted, cut and continued.
struct ADTSFrames {
    private static let rates = [96000.0, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    private(set) var count = 0
    private var rate = 44100.0
    /// The beginning of a frame that hasn't arrived completely.
    private var rest = Data()
    private var drop = 0
    private var header: [UInt8] = []

    var seconds: Double { Double(count) * 1024 / rate }

    /// A new connection begins; its first moments are there already.
    mutating func continueStream(droppingSeconds s: Double) {
        rest = Data()
        drop = Int((s * rate / 1024).rounded())
    }

    /// Returns the whole frames in what has arrived so far.
    mutating func take(_ data: Data) -> Data {
        let all = rest + data
        var out = Data(), at = 0
        all.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            while b.count - at >= 7 {
                let size = Int(b[at + 3] & 3) << 11 | Int(b[at + 4]) << 3 | Int(b[at + 5]) >> 5
                guard b[at] == 0xFF, b[at + 1] & 0xF6 == 0xF0, size >= 7 else {
                    at += 1         // lost: look for the next frame
                    continue
                }
                guard b.count - at >= size else { break }
                if header.isEmpty {
                    header = Array(b[at..<at + 7])
                    let i = Int(b[at + 2] >> 2 & 15)
                    if i < Self.rates.count { rate = Self.rates[i] }
                }
                let blocks = Int(b[at + 6] & 3) + 1
                if drop > 0 {
                    drop -= blocks
                } else {
                    out.append(contentsOf: b[at..<at + size])
                    count += blocks
                }
                at += size
            }
        }
        rest = Data(all.dropFirst(at))
        return out
    }

    /// A stretch of an endless row of silent frames like the others.
    func silence(from: Int, count: Int) -> Data {
        guard header.count == 7, count > 0 else { return Data(count: max(0, count)) }
        let stereo = Int(header[2] & 1) << 2 | Int(header[3] >> 6) != 1
        let sound: [UInt8] = stereo ? [0x21, 0x00, 0x49, 0x90, 0x02, 0x19, 0x00, 0x23, 0x80] : [0x00, 0xC8, 0x00, 0x80, 0x23, 0x80]
        let size = 7 + sound.count
        var h = header
        h[1] |= 1                                                       // no checksum
        h[3] = h[3] & 0xFC | UInt8(size >> 11 & 3)
        h[4] = UInt8(size >> 3 & 0xFF)
        h[5] = UInt8(size & 7) << 5 | h[5] & 0x1F
        h[6] &= 0xFC                                                    // one block
        // doubled until it is long enough: there can be megabytes of it, and the sound waits
        var row = Data(h + sound)
        let at = from % size
        while row.count < at + count { row.append(row) }
        return row.subdata(in: at..<at + count)
    }
}
