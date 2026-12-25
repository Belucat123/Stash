import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaError: LocalizedError {
    case unreadable, export(String), encode

    var errorDescription: String? {
        switch self {
        case .unreadable: "The downloaded file can’t be read."
        case .export(let reason): "The video couldn’t be saved. \(reason)"
        case .encode: "The audio couldn’t be converted to MP3."
        }
    }
}

/// The work ffmpeg would normally do, using what iOS provides plus the LAME encoder.
enum MediaTools {
    /// Puts separate video and audio tracks into one MP4, without re-encoding.
    static func merge(video: URL, audio: URL, to output: URL) async throws {
        let videoAsset = AVURLAsset(url: video), audioAsset = AVURLAsset(url: audio)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
              let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first
        else { throw MediaError.unreadable }

        let composition = AVMutableComposition()
        guard let videoOut = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioOut = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MediaError.unreadable }
        async let measuredVideo = measuredRange(of: videoTrack, in: videoAsset)
        async let measuredAudio = measuredRange(of: audioTrack, in: audioAsset)
        let (videoRange, audioRange) = try await (measuredVideo, measuredAudio)
        try videoOut.insertTimeRange(videoRange, of: videoTrack, at: .zero)
        try audioOut.insertTimeRange(audioRange, of: audioTrack, at: .zero)
        videoOut.preferredTransform = try await videoTrack.load(.preferredTransform)

        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw MediaError.export("") }
        try? FileManager.default.removeItem(at: output)
        export.outputURL = output
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        guard export.status == .completed else {
            throw MediaError.export(export.error?.localizedDescription ?? "")
        }
    }

    /// The track's real extent, read from its samples (no decoding).
    ///
    /// YouTube's fragmented files make AVFoundation report twice the real length, which would
    /// leave the merged video with a frozen second half.
    private static func measuredRange(of track: AVAssetTrack, in asset: AVAsset) async throws -> CMTimeRange {
        let reported = try await track.load(.timeRange)
        return try await Task.detached(priority: .userInitiated) {
            let reader = try AVAssetReader(asset: asset)
            let samples = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            samples.alwaysCopiesSampleData = false
            reader.add(samples)
            guard reader.startReading() else { throw reader.error ?? MediaError.unreadable }
            var end = CMTime.zero
            while let buffer = samples.copyNextSampleBuffer() {
                guard CMSampleBufferGetNumSamples(buffer) > 0 else { continue }
                let start = CMSampleBufferGetPresentationTimeStamp(buffer)
                let duration = CMSampleBufferGetDuration(buffer)
                end = max(end, duration.isNumeric ? start + duration : start)
            }
            guard reader.status == .completed, end > reported.start else { throw reader.error ?? MediaError.unreadable }
            return CMTimeRange(start: reported.start, end: min(end, reported.end))
        }.value
    }

    /// Converts any audio iOS can decode to a tagged 192 kbps stereo MP3.
    static func makeMP3(
        from source: URL, to output: URL, title: String, artist: String, artwork: Data?, duration knownDuration: Double,
        progress: @escaping (Double) -> Void, isCancelled: @escaping () -> Bool
    ) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw MediaError.unreadable }
        let reported = try await asset.load(.duration).seconds
        let duration = knownDuration > 0 ? knownDuration : reported
        try await Task.detached(priority: .userInitiated) {
            try encode(asset, track, duration, output, title, artist, artwork, progress, isCancelled)
        }.value
    }

    private static func encode(
        _ asset: AVAsset, _ track: AVAssetTrack, _ duration: Double, _ output: URL,
        _ title: String, _ artist: String, _ artwork: Data?,
        _ progress: (Double) -> Void, _ isCancelled: () -> Bool
    ) throws {
        let sampleRate = 44_100
        let reader = try AVAssetReader(asset: asset)
        let samples = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        samples.alwaysCopiesSampleData = false
        reader.add(samples)

        guard let lame = lame_init() else { throw MediaError.encode }
        defer { lame_close(lame) }
        lame_set_in_samplerate(lame, Int32(sampleRate))
        lame_set_num_channels(lame, 2)
        lame_set_brate(lame, 192)
        lame_set_quality(lame, 5)
        lame_set_bWriteVbrTag(lame, 0)
        // Written by hand below: the automatic path can't hold large artwork.
        lame_set_write_id3tag_automatic(lame, 0)
        id3tag_init(lame)
        id3tag_v2_only(lame)
        setTag("TIT2", title, lame)
        setTag("TPE1", artist, lame)
        artwork?.withUnsafeBytes { bytes in
            _ = id3tag_set_albumart(lame, bytes.bindMemory(to: CChar.self).baseAddress, bytes.count)
        }
        guard lame_init_params(lame) >= 0 else { throw MediaError.encode }

        FileManager.default.createFile(atPath: output.path(percentEncoded: false), contents: nil)
        let file = try FileHandle(forWritingTo: output)
        defer { try? file.close() }

        var tag = [UInt8](repeating: 0, count: lame_get_id3v2_tag(lame, nil, 0))
        if !tag.isEmpty {
            let size = lame_get_id3v2_tag(lame, &tag, tag.count)
            try file.write(contentsOf: tag.prefix(size))
        }

        guard reader.startReading() else { throw reader.error ?? MediaError.unreadable }
        var mp3 = [UInt8]()
        while let buffer = samples.copyNextSampleBuffer() {
            if isCancelled() {
                reader.cancelReading()
                throw CancellationError()
            }
            try autoreleasepool {
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { return }
                let length = CMBlockBufferGetDataLength(block)
                var pcm = [Int16](repeating: 0, count: length / 2)
                guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &pcm) == noErr
                else { throw MediaError.unreadable }
                let frames = length / 4
                let needed = frames * 5 / 4 + 7200
                if mp3.count < needed { mp3 = [UInt8](repeating: 0, count: needed) }
                let written = lame_encode_buffer_interleaved(lame, &pcm, Int32(frames), &mp3, Int32(mp3.count))
                guard written >= 0 else { throw MediaError.encode }
                try file.write(contentsOf: mp3.prefix(Int(written)))
            }
            if duration > 0 { progress(min(CMSampleBufferGetPresentationTimeStamp(buffer).seconds / duration, 1)) }
        }
        guard reader.status == .completed else { throw reader.error ?? MediaError.unreadable }
        if mp3.count < 7200 { mp3 = [UInt8](repeating: 0, count: 7200) }
        let rest = lame_encode_flush(lame, &mp3, Int32(mp3.count))
        if rest > 0 { try file.write(contentsOf: mp3.prefix(Int(rest))) }
    }

    private static func setTag(_ id: String, _ value: String, _ lame: lame_t) {
        guard !value.isEmpty else { return }
        let utf16 = [0xFEFF] + Array(value.utf16) + [0]
        _ = id3tag_set_textinfo_utf16(lame, id, utf16)
    }

    /// Sites serve WebP artwork. MP3 players and list rows want a modest JPEG.
    static func jpegArtwork(from file: URL, maxPixels: Int = 800) -> Data? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary)
        else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
