@preconcurrency import AVFoundation
import Core
import CoreImage
import DesignSystem
import ImageIO
import os
import Persistence
import Synchronization
import UIKit
import UniformTypeIdentifiers

/// A movie plan as one playable, exportable asset (11.7): clips back to back on one timeline, every frame drawn
/// by `MovieCompositor` - the picture fitted to the movie's shape, the selfie window placed on the movie's frame,
/// the caption and title, fades. Clip sound, voice notes and music at the project's levels.
enum MovieComposer {
    enum Failure: Error {
        case empty
        case compositionFailed
    }

    struct Composed: @unchecked Sendable {
        let asset: AVComposition
        let videoComposition: AVVideoComposition
        let audioMix: AVAudioMix

        @MainActor func playerItem() -> AVPlayerItem {
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = videoComposition
            item.audioMix = audioMix
            return item
        }
    }

    /// A fade dips through black: this long out of one clip, this long into the next.
    static let fadeSeconds = 0.4
    /// The title shows this long, then fades.
    static let titleSeconds = 2.5
    static let musicFadeSeconds = 1.5
    /// The caption's bottom edge above the frame's, in phone points.
    static let captionBottom: CGFloat = 24
    /// U53: the picture fades in over this share of the lead, once the lead is over.
    static let atmosphereFade = 0.6
    /// U52: a clip's sound dips to this while a voice comment plays over it.
    static let voiceDip = 0.3
    /// Volume changes glide this long, so they don't click.
    static let volumeGlide = 0.15
    /// N29: music or a voice-over changing level from one clip to the next, slow enough to hear as a fade.
    static let trackGlide = 0.8
    private static let timescale: CMTimeScale = 600

    static func compose(_ plan: MoviePlan, renderSize: CGSize) async throws -> Composed {
        // One movie, one set of faces: the ones in use when it starts, even if Settings change while it renders.
        let typefaces = Typefaces.current
        guard !plan.clips.isEmpty else { throw Failure.empty }
        let composition = AVMutableComposition()
        guard let mainTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let selfieTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let soundTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let voiceTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.compositionFailed }

        // Photos run on a blank clip stretched to their length: a track that is only empty edits doesn't export,
        // and an empty stretch at the end doesn't count towards the movie's length.
        let fillerAsset = AVURLAsset(url: try await filler())
        guard let filler = try await fillerAsset.loadTracks(withMediaType: .video).first else { throw Failure.compositionFailed }
        let fillerRange = try await filler.load(.timeRange)

        var instructions: [MovieClipInstruction] = []
        /// The clips' sound level over time: (when, volume), in order.
        var soundLevels: [Level] = []
        // N29: the voice comments' and the track's levels clip by clip.
        var voiceLevels: [Level] = []
        var trackLevels: [Level] = []
        var cards: [Int: CardRaster] = [:]
        let pool = CardRaster.Pool()
        var cursor = CMTime.zero
        // The title opens the first clip; a text card before it speaks for itself.
        let titled = plan.clips.firstIndex { !$0.isCard }
        // N20/N26: every piece on the movie's time, a moment's own where its clip plays.
        let placed = plan.placedOverlays
        for (index, clip) in plan.clips.enumerated() {
            // A newer edit cancels this build: stop before reading the rest of the timeline (rev-library).
            try Task.checkCancellation()
            let length = time(clip.duration)
            let range = CMTimeRange(start: cursor, duration: length)
            let lead = clip.lead.map(time)
            var video: MovieClipInstruction.Video?
            var voiceAt = cursor
            switch clip.media {
            case .photo, .card:
                // The compositor draws the still or the card; the blank clip's frames are never read.
                try mainTrack.insertTimeRange(fillerRange, of: filler, at: cursor)
                mainTrack.scaleTimeRange(CMTimeRange(start: cursor, duration: fillerRange.duration), toDuration: length)
                if case let .card(text, look, mood) = clip.media {
                    // Kept compressed until the card is drawn: a decoded 4K frame per card would add up.
                    let still = look == .overClip ? await firstFrame(after: index, in: plan, canvas: renderSize).flatMap(Self.compressed) : nil
                    let canvas = renderSize
                    cards[index] = CardRaster(pool: pool) {
                        cardImage(text, look: look, mood: mood, still: still.flatMap(Self.decoded), canvas: canvas, typefaces: typefaces)
                    }
                }
            case let .video(start, selfieOffset, hasAudio):
                guard let mainURL = clip.mainURL else { throw Failure.compositionFailed }
                let asset = AVURLAsset(url: mainURL)
                guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.compositionFailed }
                // N11: a trimmed or short day of "One second per day" plays its trim, sound too, then holds.
                let sourceRange = CMTimeRange(start: time(start), duration: time(clip.sourceLength))
                let picture = sourceRange.intersection(try await source.load(.timeRange))
                guard picture.duration > .zero else { throw Failure.compositionFailed }
                try mainTrack.insertTimeRange(picture, of: source, at: cursor)
                // N23: the slow part stretched on every track the clip has, in the movie's time.
                // Only over frames the main track has: a file can run a frame past its video.
                let slowRange = clip.slow
                    .map { CMTimeRange(start: cursor + time($0.start) - picture.start, duration: time($0.duration)).intersection(CMTimeRange(start: cursor, duration: picture.duration)) }
                    .flatMap { $0.duration > .zero ? $0 : nil }
                let stretched = slowRange.map { CMTimeMultiplyByFloat64($0.duration, multiplier: clip.slowFactor) } ?? .zero
                let stretch = slowRange.map { stretched - $0.duration } ?? .zero
                if let slowRange { mainTrack.scaleTimeRange(slowRange, toDuration: stretched) }
                // Video shorter than the clip's time (a short one in "One second per day", or a file whose length runs
                // a frame past its video) plays at its speed, then its last frame holds for the rest, not black.
                try Self.holdLastFrame(of: picture, from: source, in: mainTrack, at: cursor + picture.duration + stretch, until: cursor + length)
                var selfieOrientation = CGImagePropertyOrientation.up
                var selfieTrackID: CMPersistentTrackID?
                // Each asset stays in a local: a track holds its asset weakly, and inserting from a track whose
                // asset has gone fails (-12780).
                // The main camera alone: the selfie's frames aren't even decoded.
                let selfieAsset = clip.layout == .mainOnly ? nil : clip.selfieURL.map { AVURLAsset(url: $0) }
                // rev-library: a selfie, voice or music file that can't be read is left out, the clip plays on without
                // it, in the preview and the export alike.
                if let selfieAsset, let selfie = (try? await selfieAsset.loadTracks(withMediaType: .video))?.first,
                   let selfieRange = try? await selfie.load(.timeRange),
                   let (part, at) = selfiePart(
                       mainStart: start, length: clip.sourceLength, offset: selfieOffset, selfieLength: selfieRange.duration.seconds,
                       span: clip.selfieSpan
                   ),
                   (try? selfieTrack.insertTimeRange(part, of: selfie, at: cursor + at)) != nil {
                    selfieOrientation = .init((try? await selfie.load(.preferredTransform)) ?? .identity)
                    selfieTrackID = selfieTrack.trackID
                    // The selfie slows with the picture over the whole slow part, blank or not, so what follows stays in
                    // step with it.
                    if let slowRange {
                        Self.reach(selfieTrack, to: slowRange.end)
                        selfieTrack.scaleTimeRange(slowRange, toDuration: stretched)
                    }
                    // N11: in a trimmed or short day the selfie holds with the main picture when it ran to the trim's end
                    // (within a frame); elsewhere it plays as recorded.
                    if let shown = clip.shown, at + part.duration >= time(shown - 1.0 / 30) {
                        try? Self.holdLastFrame(of: part, from: selfie, in: selfieTrack, at: cursor + at + part.duration, until: cursor + length)
                    }
                }
                if hasAudio, clip.soundOn, let audio = try await asset.loadTracks(withMediaType: .audio).first {
                    let available = try await audio.load(.timeRange)
                    let part = sourceRange.intersection(available)
                    if part.duration > .zero { try soundTrack.insertTimeRange(part, of: audio, at: cursor + (part.start - sourceRange.start)) }
                    // Silent while it plays slowly (SM02), then in step again.
                    if let slowRange {
                        Self.reach(soundTrack, to: slowRange.end)
                        soundTrack.removeTimeRange(slowRange)
                        soundTrack.insertEmptyTimeRange(CMTimeRange(start: slowRange.start, duration: stretched))
                    }
                }
                // U52/U53: the clip's own level; silent while a voice comment leads, dipped while one plays.
                let level = plan.clipSoundLevel * clip.volume
                let voiceLeads = lead != nil && clip.atmosphere?.leadsWith == .voiceComment && clip.voiceURL != nil
                if let lead, !voiceLeads, hasAudio, clip.soundOn { voiceAt = cursor + lead }
                let audibleFrom = voiceLeads ? cursor + (lead ?? .zero) : cursor
                var voiceRange: CMTimeRange?
                if let voiceURL = clip.voiceURL, let seconds = try? await AVURLAsset(url: voiceURL).load(.duration).seconds {
                    voiceRange = CMTimeRange(start: voiceAt, end: CMTimeMinimum(voiceAt + time(seconds), cursor + length))
                }
                let edges = Set([cursor, audibleFrom, voiceRange?.start, voiceRange?.end].compactMap(\.self).filter { $0 < cursor + length })
                for edge in edges.sorted() {
                    // A comment turned all the way down dips nothing.
                    let dips = clip.voiceVolume > 0 && voiceRange.map { $0.containsTime(edge) } == true
                    let volume = edge < audibleFrom ? 0 : dips ? level * voiceDip : level
                    soundLevels.append(Level(at: edge, volume: volume))
                }
                video = .init(
                    mainTrackID: mainTrack.trackID, selfieTrackID: selfieTrackID,
                    mainOrientation: .init(try await source.load(.preferredTransform)), selfieOrientation: selfieOrientation
                )
            }
            trackLevels.append(Level(at: cursor, volume: clip.trackVolume, glide: trackGlide))
            if clip.voiceURL != nil { voiceLevels.append(Level(at: voiceAt, volume: plan.voiceNoteLevel * clip.voiceVolume, glide: 0)) }
            let voiceAsset = clip.voiceURL.map { AVURLAsset(url: $0) }
            if let voiceAsset, let voice = (try? await voiceAsset.loadTracks(withMediaType: .audio))?.first,
               let available = try? await voice.load(.timeRange) {
                // A note longer than its clip stops with it.
                let room = cursor + length - voiceAt
                if room > .zero {
                    try? voiceTrack.insertTimeRange(CMTimeRange(start: available.start, duration: CMTimeMinimum(available.duration, room)), of: voice, at: voiceAt)
                }
            }
            let next = plan.clips.indices.contains(index + 1) ? plan.clips[index + 1] : nil
            instructions.append(MovieClipInstruction(
                timeRange: range, clip: clip, index: index, video: video, canvas: renderSize, fit: plan.fit,
                fadeIn: index > 0 && clip.transition == .fade, fadeOut: next?.transition == .fade, title: index == titled ? plan.title : nil,
                card: cards[index], lead: clip.lead, backdrop: lead == nil ? nil : cards[index - 1], typefaces: typefaces,
                overlays: placed.filter { $0.start < (range.start + range.duration).seconds && $0.end > range.start.seconds }
            ))
            cursor = cursor + length
        }
        // F09's music and voices (N29: every piece, each on a track of its own): from where it starts, as long as the
        // movie or the file, music fading in and out.
        var musicRamps: [CMPersistentTrackID: (ramp: CMTimeRange, music: MoviePlan.Music)] = [:]
        // Each file's asset lives as long as the composition is made from it.
        let musicAssets = plan.music.map { AVURLAsset(url: $0.url) }
        for (music, asset) in zip(plan.music, musicAssets) {
            guard let song = (try? await asset.loadTracks(withMediaType: .audio))?.first,
                  let available = try? await song.load(.timeRange),
                  let musicTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            let start = CMTimeMinimum(time(music.start), cursor)
            let played = CMTimeRange(start: available.start, duration: CMTimeMinimum(available.duration, cursor - start))
            if played.duration > .zero, (try? musicTrack.insertTimeRange(played, of: song, at: start)) != nil {
                musicRamps[musicTrack.trackID] = (CMTimeRange(start: start, duration: played.duration), music)
            }
            if musicTrack.segments.allSatisfy(\.isEmpty) { composition.removeTrack(musicTrack) }
        }
        // Tracks nothing was put in would make players and exporters stumble.
        for track in [selfieTrack, soundTrack, voiceTrack] where track.segments.allSatisfy(\.isEmpty) {
            composition.removeTrack(track)
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = MovieCompositor.self
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = instructions

        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = composition.tracks(withMediaType: .audio).map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            switch track.trackID {
            case soundTrack.trackID: glide(parameters, through: soundLevels)
            case voiceTrack.trackID: glide(parameters, through: voiceLevels)
            default:
                guard let (ramp, music) = musicRamps[track.trackID] else { break }
                glide(parameters, through: Self.trackLevels(trackLevels, gain: music.gain, fades: music.fades, over: ramp))
            }
            return parameters
        }
        return Composed(asset: composition, videoComposition: videoComposition, audioMix: audioMix)
    }

    /// A volume from a time on, reached in `glide` seconds.
    struct Level {
        var at: CMTime
        var volume: Double
        var glide = volumeGlide
    }

    /// N29: the track at its gain times each clip's level, gliding from clip to clip; music fades in from silence and
    /// out to it, a voice starts and stops at its level.
    static func trackLevels(_ clips: [Level], gain: Double, fades: Bool, over ramp: CMTimeRange) -> [Level] {
        let fade = fades ? CMTimeMinimum(time(musicFadeSeconds), CMTimeMultiplyByFloat64(ramp.duration, multiplier: 0.5)) : .zero
        let fadeOut = ramp.end - fade
        // The clip playing when the track starts sets its first level.
        let first = clips.last { $0.at <= ramp.start }?.volume ?? clips.first?.volume ?? 1
        var levels = fades ? [Level(at: ramp.start, volume: 0)] : []
        levels.append(Level(at: ramp.start, volume: gain * first, glide: fade.seconds))
        // A clip starting inside the fade-out is heard at its own level first: the fade starts a glide after it, from
        // there (a muted clip before it no longer silences it).
        var fadeStart = fadeOut
        if fades, let last = clips.map(\.at).filter({ $0 > ramp.start && $0 < ramp.end }).max(), last >= fadeOut {
            fadeStart = CMTimeMinimum(last + time(volumeGlide), ramp.end)
        }
        for clip in clips where clip.at > ramp.start && clip.at < (fades ? fadeStart : ramp.end) {
            levels.append(Level(at: clip.at, volume: gain * clip.volume, glide: clip.glide))
        }
        if fades { levels.append(Level(at: fadeStart, volume: 0, glide: (ramp.end - fadeStart).seconds)) }
        return levels
    }

    /// Volume steps as glides; one closer than its glide to the next gets there by then.
    private static func glide(_ parameters: AVMutableAudioMixInputParameters, through levels: [Level]) {
        var volume: Double?
        for (index, step) in levels.enumerated() {
            let (at, level) = (step.at, step.volume)
            defer { volume = level }
            guard let from = volume else {
                parameters.setVolume(Float(level), at: at)
                continue
            }
            guard from != level else { continue }
            // The next step that changes it: one at the same level leaves this glide alone.
            let next = levels[(index + 1)...].first { $0.volume != level }?.at ?? .positiveInfinity
            let length = CMTimeMinimum(time(step.glide), next - at)
            if length > .zero {
                parameters.setVolumeRamp(fromStartVolume: Float(from), toEndVolume: Float(level), timeRange: CMTimeRange(start: at, duration: length))
            } else {
                parameters.setVolume(Float(level), at: at)
            }
        }
    }

    // MARK: Text cards (U51)

    /// The first picture of the first clip after `index`, filling the movie's frame: an "Over clip" card's ground.
    private static func compressed(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        // PNG for a picture with see-through parts: JPEG would turn them white.
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let type = opaque ? UTType.jpeg : UTType.png
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func decoded(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private static func firstFrame(after index: Int, in plan: MoviePlan, canvas: CGSize) async -> CGImage? {
        guard let clip = plan.clips.dropFirst(index + 1).first(where: { !$0.isCard }), let url = clip.mainURL else { return nil }
        let pixels = Int(max(canvas.width, canvas.height))
        let frame: CGImage?
        switch clip.media {
        case let .video(start, _, _):
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: pixels, height: pixels)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = time(0.1)
            frame = try? await generator.image(at: time(start)).image
        case .photo, .card:
            frame = ImageDecoding.thumbnailNow(url, maxPixelSize: pixels)
        }
        // N25: in the next clip's look, as it plays right after.
        return frame.map { LookFilter.image($0, look: clip.look) }
    }

    /// `Editor / Text card`: the words in the heading face, centred, on paper, on plum, or on the next clip's first frame
    /// under a soft shade. Drawn once per composition at the movie's size.
    static func cardImage(
        _ text: String, look: TextCardLook, mood: MoviePlan.Clip.MoodCard? = nil, still: CGImage?, canvas: CGSize, typefaces: Typefaces = .current
    ) -> CIImage? {
        let unit = min(canvas.width, canvas.height) / 402
        if let mood { return moodCardImage(text, mood: mood, canvas: canvas, unit: unit, typefaces: typefaces) }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        var attributes: [NSAttributedString.Key: Any] = [
            .font: TextStyle.displayTitle.ctFont(pointSize: 44 * unit, typefaces: typefaces) as UIFont, .paragraphStyle: paragraph,
            .foregroundColor: look == .paper ? plum : cream,
        ]
        if look == .overClip {
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.5)
            shadow.shadowBlurRadius = 12 * unit
            attributes[.shadow] = shadow
        }
        let words = NSAttributedString(string: text, attributes: attributes)
        let width = canvas.width - 64 * unit
        let bounds = words.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil)
        let image = renderer(canvas).image { context in
            let frame = CGRect(origin: .zero, size: canvas)
            switch look {
            case .paper: paper.setFill()
            case .plum: plum.setFill()
            case .overClip: UIColor.black.setFill()
            }
            context.fill(frame)
            if look == .overClip, let still {
                let rect = pictureRect(source: CGSize(width: still.width, height: still.height), canvas: canvas, fit: .fill)
                UIImage(cgImage: still).draw(in: rect)
                UIColor.black.withAlphaComponent(0.25).setFill()
                context.fill(frame, blendMode: .normal)
            }
            words.draw(
                with: CGRect(x: (canvas.width - width) / 2, y: (canvas.height - bounds.height) / 2, width: width, height: bounds.height),
                options: [.usesLineFragmentOrigin], context: nil
            )
        }
        return image.cgImage.map { CIImage(cgImage: $0) }
    }

    /// P3c: a mood alone, MD04 as a frame: the face, its name and its few words, centred on paper of its colour.
    private static func moodCardImage(_ words: String, mood: MoviePlan.Clip.MoodCard, canvas: CGSize, unit: CGFloat, typefaces: Typefaces) -> CIImage? {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let ink = MoodFace.inkUIColor
        let name = NSAttributedString(string: mood.name, attributes: [
            .font: TextStyle.displayTitle.ctFont(pointSize: 44 * unit, typefaces: typefaces) as UIFont, .paragraphStyle: paragraph, .foregroundColor: ink,
        ])
        let line = words.isEmpty ? nil : NSAttributedString(string: words, attributes: [
            .font: TextStyle.paperExcerpt.ctFont(pointSize: 30 * unit, typefaces: typefaces) as UIFont, .paragraphStyle: paragraph, .foregroundColor: ink,
        ])
        let width = canvas.width - 64 * unit
        func height(_ text: NSAttributedString?) -> CGFloat {
            text?.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil).height ?? 0
        }
        let face = 170 * unit
        let gap = 22 * unit
        let total = face + gap + height(name) + (line == nil ? 0 : 10 * unit + height(line))
        let image = renderer(canvas).image { context in
            mood.face.paperUIColor.setFill()
            context.fill(CGRect(origin: .zero, size: canvas))
            var y = (canvas.height - total) / 2
            MoodFace.draw(mood.face, in: context.cgContext, rect: CGRect(x: (canvas.width - face) / 2, y: y, width: face, height: face))
            y += face + gap
            name.draw(with: CGRect(x: (canvas.width - width) / 2, y: y, width: width, height: height(name)), options: [.usesLineFragmentOrigin], context: nil)
            y += height(name) + 10 * unit
            line?.draw(with: CGRect(x: (canvas.width - width) / 2, y: y, width: width, height: height(line)), options: [.usesLineFragmentOrigin], context: nil)
        }
        return image.cgImage.map { CIImage(cgImage: $0) }
    }

    private static let cream = UIColor(red: 0xFB / 255, green: 0xF6 / 255, blue: 0xEF / 255, alpha: 1)
    private static let paper = UIColor(red: 0xF3 / 255, green: 0xE8 / 255, blue: 0xDE / 255, alpha: 1)
    private static let plum = UIColor(red: 0x4B / 255, green: 0x29 / 255, blue: 0x38 / 255, alpha: 1)

    private static func renderer(_ size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    /// A one-second black 16x16 clip, written once per launch.
    private static func filler() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "MovieFiller-1.mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let scratch = FileManager.default.temporaryDirectory.appending(path: "MovieFiller-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: scratch, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 16, AVVideoHeightKey: 16])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 16, kCVPixelBufferHeightKey as String: 16,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.compositionFailed }
        writer.startSession(atSourceTime: .zero)
        for second in 0..<2 {
            guard let pool = adaptor.pixelBufferPool else { throw Failure.compositionFailed }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw Failure.compositionFailed }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), 0, CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 2))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.compositionFailed }
        // Another movie may have written it meanwhile; either copy is the same.
        if (try? FileManager.default.moveItem(at: scratch, to: url)) == nil { try? FileManager.default.removeItem(at: scratch) }
        return url
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: timescale)
    }

    /// N23: a track that ends before `time` runs blank up to it, so a slow part can be stretched or silenced whole.
    private static func reach(_ track: AVMutableCompositionTrack, to time: CMTime) {
        let end = track.timeRange.end
        if end < time { track.insertEmptyTimeRange(CMTimeRange(start: end, end: time)) }
    }

    /// The part of the selfie stream that plays with `length` seconds of the main stream from `mainStart`, and
    /// how far into the clip it begins. Selfie second s is main second s + offset.
    /// The frame on screen at `range`'s end, stretched from `at` to `until`; nothing when there's no gap. A millisecond
    /// slice before the end holds that one frame whatever the source's frame rate (variable too).
    static func holdLastFrame(
        of range: CMTimeRange, from source: AVAssetTrack, in track: AVMutableCompositionTrack, at: CMTime, until: CMTime
    ) throws {
        guard until > at, range.duration > .zero else { return }
        let held = CMTimeRange(start: CMTimeMaximum(range.end - heldSlice, range.start), end: range.end)
        try track.insertTimeRange(held, of: source, at: at)
        track.scaleTimeRange(CMTimeRange(start: at, duration: held.duration), toDuration: until - at)
    }

    static let heldSlice = CMTime(value: 1, timescale: 1000)

    /// `span` (N13): only the selfie's own seconds, in the main video's.
    static func selfiePart(mainStart: Double, length: Double, offset: Double, selfieLength: Double, span: TimeSpan? = nil) -> (CMTimeRange, CMTime)? {
        let from = max(max(mainStart, span?.start ?? mainStart) - offset, 0)
        let to = min(min(mainStart + length, span?.end ?? mainStart + length) - offset, selfieLength)
        guard to > from else { return nil }
        return (CMTimeRange(start: time(from), end: time(to)), time(from + offset - mainStart))
    }

    // MARK: Layout

    /// Where the picture goes on the movie frame (top-left origin): Fill covers it and crops, Show all fits inside.
    static func pictureRect(source: CGSize, canvas: CGSize, fit: MovieFit) -> CGRect {
        guard source.width > 0, source.height > 0 else { return CGRect(origin: .zero, size: canvas) }
        let scale = fit == .fill
            ? max(canvas.width / source.width, canvas.height / source.height)
            : min(canvas.width / source.width, canvas.height / source.height)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        return CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// The camera's window: 112 pt on a 402 pt wide screen.
    static let defaultWindowScale = SelfieWindowLayout.frame.width / 402
    /// Space between the window or the caption and the frame's edge, as a share of its short side.
    static let marginScale = 20.0 / 402

    /// The selfie window on the movie frame (top-left origin), the same share of the short side as on the camera.
    /// Recorded: where it was on the picture, kept inside the frame. Nil when hidden.
    static func windowRect(window: PiPLayout?, placement: MovieSelfiePlacement?, picture: CGRect, canvas: CGSize) -> CGRect? {
        if placement == .hidden { return nil }
        let short = min(canvas.width, canvas.height)
        let width = CGFloat(window?.scale ?? defaultWindowScale) * short
        let size = CGSize(width: width, height: width * SelfieWindowLayout.frame.height / SelfieWindowLayout.frame.width)
        let margin = short * marginScale
        let maxX = canvas.width - margin - size.width
        let maxY = canvas.height - margin - size.height
        let origin: CGPoint = switch placement {
        case .topRight: CGPoint(x: maxX, y: margin)
        case .topLeft: CGPoint(x: margin, y: margin)
        // F07 offers one bottom spot; bottom left is the caption's.
        case .bottom: CGPoint(x: maxX, y: maxY)
        case .hidden, nil:
            CGPoint(
                x: min(max(picture.minX + CGFloat(window?.centerX ?? 1) * picture.width - size.width / 2, margin), maxX),
                y: min(max(picture.minY + CGFloat(window?.centerY ?? 0) * picture.height - size.height / 2, margin), maxY)
            )
        }
        return CGRect(origin: origin, size: size)
    }
}

/// One clip's stretch of the timeline and everything the compositor needs to draw it.
final class MovieClipInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    struct Video {
        let mainTrackID: CMPersistentTrackID
        /// Nil when this clip's selfie isn't on the timeline.
        let selfieTrackID: CMPersistentTrackID?
        let mainOrientation: CGImagePropertyOrientation
        let selfieOrientation: CGImagePropertyOrientation
    }

    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let clip: MoviePlan.Clip
    let index: Int
    let video: Video?
    let canvas: CGSize
    let fit: MovieFit
    let fadeIn: Bool
    let fadeOut: Bool
    /// The movie's title, on the first clip only.
    let title: String?
    /// U51: the whole frame of a text card.
    var card: CIImage? { cardRaster?.image }
    private let cardRaster: CardRaster?
    /// U53: seconds of sound before the picture fades in.
    let lead: Double?
    /// U53: what shows during the lead: the card before, or black.
    var backdrop: CIImage? { backdropRaster?.image }
    private let backdropRaster: CardRaster?
    /// The faces for the title and captions, fixed when the movie starts.
    let typefaces: Typefaces
    /// N20/N26: the pieces over the picture at some time in this clip.
    let overlays: [MoviePlan.Overlay]

    init(
        timeRange: CMTimeRange, clip: MoviePlan.Clip, index: Int, video: Video?, canvas: CGSize, fit: MovieFit,
        fadeIn: Bool, fadeOut: Bool, title: String? = nil, card: CardRaster? = nil, lead: Double? = nil, backdrop: CardRaster? = nil,
        typefaces: Typefaces = .latin, overlays: [MoviePlan.Overlay] = []
    ) {
        self.typefaces = typefaces
        self.overlays = overlays
        self.title = title
        cardRaster = card
        self.lead = lead
        backdropRaster = backdrop
        self.timeRange = timeRange
        self.clip = clip
        self.index = index
        self.video = video
        self.canvas = canvas
        self.fit = fit
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        requiredSourceTrackIDs = video.map { video in [video.mainTrackID, video.selfieTrackID].compactMap { $0 }.map { NSNumber(value: $0) } }
    }

    /// 0 (black) to 1 at `seconds` into the clip.
    func opacity(at seconds: Double) -> Double {
        let length = timeRange.duration.seconds
        var value = 1.0
        if fadeIn { value = min(value, seconds / MovieComposer.fadeSeconds) }
        if fadeOut { value = min(value, (length - seconds) / MovieComposer.fadeSeconds) }
        return min(max(value, 0), 1)
    }

    /// U53: how much of the picture shows over the backdrop: none during the lead, then fading in.
    func emergence(at seconds: Double) -> Double {
        guard let lead else { return 1 }
        let fade = max(lead * MovieComposer.atmosphereFade, 0.01)
        return min(max((seconds - lead) / fade, 0), 1)
    }
}

/// Draws every movie frame. What a clip needs beyond its video frames - its photos, window art, caption - is made
/// on its first frame and kept only while it plays, so a long movie never holds them all.
final class MovieCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private struct Look {
        let index: Int
        var picture: CIImage?
        var selfie: CIImage?
        var window: (art: SelfieWindowArt, box: CGRect)??
        let caption: CIImage?
        var title: CIImage?
    }

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let current = OSAllocatedUnfairLock<Look?>(initialState: nil)
    /// N20: each word and sticker drawn once at the frame's size, kept while the movie plays.
    private let pieces = PieceRenderer()

    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]

    func renderContextChanged(_: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? MovieClipInstruction,
              let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: MovieComposer.Failure.compositionFailed)
            return
        }
        let canvas = instruction.canvas
        let bounds = CGRect(origin: .zero, size: canvas)
        var look = look(for: instruction)
        let seconds = (request.compositionTime - instruction.timeRange.start).seconds

        var picture: CIImage?
        var selfie: CIImage?
        if let video = instruction.video {
            picture = request.sourceFrame(byTrackID: video.mainTrackID).map { Self.upright($0, video.mainOrientation) }
            selfie = video.selfieTrackID.flatMap { request.sourceFrame(byTrackID: $0) }.map { Self.upright($0, video.selfieOrientation) }
        } else {
            picture = look.picture
            selfie = look.selfie
        }

        // N25: the look on the cameras; captions, stickers and effects keep their colours.
        if let filter = instruction.clip.look {
            picture = picture.map { LookFilter.apply(filter, to: $0, at: seconds) }
            selfie = selfie.map { LookFilter.apply(filter, to: $0, at: seconds) }
        }

        // U52: which camera is the picture and which goes in the window.
        switch instruction.clip.layout {
        case .swapped:
            if let main = picture, let other = selfie { (picture, selfie) = (other, main) }
        case .selfieOnly:
            if let other = selfie { picture = other }
            selfie = nil
        case .mainOnly: selfie = nil
        case .sideBySide, .window, nil: break
        }

        var frame = CIImage(color: .black).cropped(to: bounds)
        if let card = instruction.card {
            frame = card.composited(over: frame)
        } else if instruction.clip.layout == .sideBySide, let picture, let selfie {
            frame = Self.sideBySide(picture, selfie, canvas: canvas).composited(over: frame)
        } else if let picture {
            let rect = MovieComposer.pictureRect(source: picture.extent.size, canvas: canvas, fit: instruction.fit)
            // Photos drift in a little over their seconds, so a still doesn't sit dead (doc 01). Not with Show all,
            // which promises the whole picture.
            let drifts = instruction.video == nil && instruction.fit == .fill
            let zoom = drifts ? 1 + 0.04 * seconds / max(instruction.timeRange.duration.seconds, 0.1) : 1
            let placed = picture
                .transformed(by: CGAffineTransform(scaleX: rect.width / picture.extent.width * zoom, y: rect.height / picture.extent.height * zoom))
            let x = rect.midX - placed.extent.width / 2
            let y = canvas.height - rect.midY - placed.extent.height / 2
            frame = placed.transformed(by: CGAffineTransform(translationX: x - placed.extent.minX, y: y - placed.extent.minY))
                .composited(over: frame)
                .cropped(to: bounds)
            if look.window == nil {
                look.window = Self.window(for: instruction, picture: rect)
                current.withLock { [look] in $0 = look }
            }
            if let selfie, let window = look.window ?? nil {
                frame = Self.place(window.art, box: window.box, selfie: selfie, over: frame, canvas: canvas)
            }
        }
        if let caption = look.caption { frame = caption.composited(over: frame) }
        if let title = look.title {
            let shown = min(MovieComposer.titleSeconds, instruction.timeRange.duration.seconds)
            let alpha = min(max((shown - seconds) / MovieComposer.fadeSeconds, 0), 1)
            if alpha > 0 {
                frame = title.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)]).composited(over: frame)
            }
        }
        let now = request.compositionTime.seconds
        for overlay in instruction.overlays where overlay.isShown(at: now) {
            frame = draw(overlay, at: now, over: frame, canvas: canvas, typefaces: instruction.typefaces)
        }
        let emergence = instruction.emergence(at: seconds)
        if emergence < 1 {
            let backdrop = (instruction.backdrop ?? CIImage(color: .black)).cropped(to: bounds)
            frame = frame.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: emergence)])
                .composited(over: backdrop)
        }
        let opacity = instruction.opacity(at: seconds)
        if opacity < 1 {
            let o = CGFloat(opacity)
            frame = frame.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: o, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: o, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: o, w: 0),
            ])
        }
        context.render(frame.cropped(to: bounds), to: output, bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        request.finish(withComposedVideoFrame: output)
    }

    private func draw(_ overlay: MoviePlan.Overlay, at now: Double, over frame: CIImage, canvas: CGSize, typefaces: Typefaces) -> CIImage {
        pieces.draw(overlay, at: now, over: frame, canvas: canvas, typefaces: typefaces)
    }

    /// U52 "Side by side": the two cameras each filling half the frame, top and bottom (side by side when wide).
    private static func sideBySide(_ main: CIImage, _ selfie: CIImage, canvas: CGSize) -> CIImage {
        let wide = canvas.width > canvas.height
        let half = wide ? CGSize(width: canvas.width / 2, height: canvas.height) : CGSize(width: canvas.width, height: canvas.height / 2)
        // Core Image counts from the bottom: the main camera takes the top (or the left) half.
        let slots = wide ? [CGPoint.zero, CGPoint(x: half.width, y: 0)] : [CGPoint(x: 0, y: half.height), .zero]
        var result = CIImage.empty()
        for (image, slot) in zip([main, selfie], slots) {
            let rect = MovieComposer.pictureRect(source: image.extent.size, canvas: half, fit: .fill)
            let scaled = image.transformed(by: CGAffineTransform(scaleX: rect.width / image.extent.width, y: rect.height / image.extent.height))
            let placed = scaled
                .transformed(by: CGAffineTransform(translationX: slot.x + rect.minX - scaled.extent.minX, y: slot.y + (half.height - rect.maxY) - scaled.extent.minY))
                .cropped(to: CGRect(origin: slot, size: half))
            result = placed.composited(over: result)
        }
        return result
    }

    /// The clip's look, made on its first frame.
    private func look(for instruction: MovieClipInstruction) -> Look {
        if let look = current.withLock({ $0 }), look.index == instruction.index { return look }
        let clip = instruction.clip
        let canvas = instruction.canvas
        let typefaces = instruction.typefaces
        var look = Look(index: instruction.index, caption: clip.caption.flatMap { Self.caption($0, canvas: canvas, typefaces: typefaces) })
        look.title = instruction.title.flatMap { Self.title($0, canvas: canvas, typefaces: typefaces) }
        if instruction.video == nil {
            // Enough pixels for Fill on any shape and the drift.
            let pixels = Int(max(canvas.width, canvas.height) * 1.5)
            look.picture = clip.mainURL.flatMap { ImageDecoding.thumbnailNow($0, maxPixelSize: pixels) }.map { CIImage(cgImage: $0) }
            // The selfie fills the frame when it's the picture (U52), else it's only the window.
            let selfiePixels = [ClipCameraLayout.window, nil].contains(clip.layout) || clip.layout == .mainOnly ? 800 : pixels
            look.selfie = clip.selfieURL.flatMap { ImageDecoding.thumbnailNow($0, maxPixelSize: selfiePixels) }.map { CIImage(cgImage: $0) }
        }
        current.withLock { [look] in $0 = look }
        return look
    }

    /// The signature window drawn in a box around it, not over the whole frame.
    private static func window(for instruction: MovieClipInstruction, picture: CGRect) -> (art: SelfieWindowArt, box: CGRect)? {
        guard instruction.clip.selfieURL != nil,
              let rect = MovieComposer.windowRect(
                  window: instruction.clip.window, placement: instruction.clip.placement, picture: picture, canvas: instruction.canvas
              ) else { return nil }
        let pad = max(rect.width, rect.height) * 0.4
        let box = rect.insetBy(dx: -pad, dy: -pad).intersection(CGRect(origin: .zero, size: instruction.canvas)).integral
        let art = SelfieWindowArt(window: SelfieWindowFrame(frame: rect.offsetBy(dx: -box.minX, dy: -box.minY), preview: box.size), canvas: box.size)
        return (art, box)
    }

    private static func place(_ art: SelfieWindowArt, box: CGRect, selfie: CIImage, over frame: CIImage, canvas: CGSize) -> CIImage {
        // Core Image counts from the bottom.
        let flipped = CGRect(x: box.minX, y: canvas.height - box.maxY, width: box.width, height: box.height)
        let local = frame.cropped(to: flipped).transformed(by: CGAffineTransform(translationX: -flipped.minX, y: -flipped.minY))
        return art.compose(main: local, selfie: selfie)
            .transformed(by: CGAffineTransform(translationX: flipped.minX, y: flipped.minY))
            .composited(over: frame)
    }

    /// F08/F10 `Editor / Caption`: the handwriting face at 16 in cream on a plum pill at 55%, bottom left - drawn at the
    /// phone's scale (402 pt across the short side).
    private static func caption(_ text: String, canvas: CGSize, typefaces: Typefaces) -> CIImage? {
        let unit = min(canvas.width, canvas.height) / 402
        let font = TextStyle.dayCaption.ctFont(pointSize: 16 * unit, typefaces: typefaces) as UIFont
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: cream])
        let margin = 16 * unit
        let padding = 14 * unit
        let height = 30 * unit
        let textSize = attributed.boundingRect(
            with: CGSize(width: canvas.width - margin * 2 - padding * 2, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil
        ).size
        let size = CGSize(width: ceil(textSize.width + padding * 2), height: ceil(height))
        let image = renderer(size).image { _ in
            plum.withAlphaComponent(0.55).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2).fill()
            attributed.draw(
                with: CGRect(x: padding, y: (size.height - textSize.height) / 2, width: size.width - padding * 2, height: textSize.height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil
            )
        }
        guard let cgImage = image.cgImage else { return nil }
        return CIImage(cgImage: cgImage).transformed(by: CGAffineTransform(translationX: margin, y: MovieComposer.captionBottom * unit))
    }

    /// F08 "Title at the start": the movie's name in the heading face over the first clip, centred, with a soft shadow.
    private static func title(_ text: String, canvas: CGSize, typefaces: Typefaces) -> CIImage? {
        let unit = min(canvas.width, canvas.height) / 402
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 12 * unit
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributed = NSAttributedString(string: text, attributes: [
            .font: TextStyle.displayTitle.ctFont(pointSize: 40 * unit, typefaces: typefaces) as UIFont, .foregroundColor: cream, .shadow: shadow, .paragraphStyle: paragraph,
        ])
        let width = canvas.width - 48 * unit
        let bounds = attributed.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil)
        let pad = shadow.shadowBlurRadius * 2
        let size = CGSize(width: ceil(width + pad * 2), height: ceil(bounds.height + pad * 2))
        let image = renderer(size).image { _ in
            attributed.draw(with: CGRect(x: pad, y: pad, width: width, height: bounds.height), options: [.usesLineFragmentOrigin], context: nil)
        }
        guard let cgImage = image.cgImage else { return nil }
        return CIImage(cgImage: cgImage)
            .transformed(by: CGAffineTransform(translationX: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2))
    }

    private static let cream = UIColor(red: 0xFB / 255, green: 0xF6 / 255, blue: 0xEF / 255, alpha: 1)
    private static let plum = UIColor(red: 0x2A / 255, green: 0x1B / 255, blue: 0x21 / 255, alpha: 1)

    private static func renderer(_ size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    private static func upright(_ buffer: CVPixelBuffer, _ orientation: CGImagePropertyOrientation) -> CIImage {
        let image = CIImage(cvPixelBuffer: buffer).oriented(orientation)
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }
}

/// A text card's frame, drawn the first time the compositor needs it. At 4K one is about 32 MB, so only the two drawn
/// last in a movie stay in memory (a card and the one leading into it); an older one is drawn again if needed again.
final class CardRaster: @unchecked Sendable {
    /// One movie's cards.
    /// Weakly: the cards hold their pool, so the pool holding them back would keep two frames per movie alive.
    final class Pool: Sendable {
        fileprivate let recent = Mutex<[Entry]>([])
    }

    fileprivate struct Entry: @unchecked Sendable {
        weak var raster: CardRaster?
    }

    private let pool: Pool
    private let draw: @Sendable () -> CIImage?
    private let drawn = Mutex<CIImage?>(nil)
    static let kept = 2

    init(pool: Pool, draw: @escaping @Sendable () -> CIImage?) {
        self.pool = pool
        self.draw = draw
    }

    var image: CIImage? {
        if let image = drawn.withLock({ $0 }) { return image }
        let image = draw()
        drawn.withLock { $0 = image }
        let evicted = pool.recent.withLock { recent -> [CardRaster] in
            recent.removeAll { $0.raster == nil || $0.raster === self }
            recent.append(Entry(raster: self))
            let over = max(recent.count - Self.kept, 0)
            defer { recent.removeFirst(over) }
            return recent.prefix(over).compactMap(\.raster)
        }
        evicted.forEach { $0.drawn.withLock { $0 = nil } }
        return image
    }

    /// Whether the frame is in memory now (tests).
    var isDrawn: Bool { drawn.withLock { $0 != nil } }
}
