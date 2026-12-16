import AVFoundation
import UIKit
import Photos

/// Burns subtitles into the video (they become part of the picture).
enum SubtitleBurner {

    static func burn(videoURL: URL, cues: [SubtitleCue]) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first else {
            throw SubtitleError.noVideoTrack
        }
        let duration = try await asset.load(.duration)
        let (naturalSize, transform, fps) = try await sourceVideo.load(
            .naturalSize, .preferredTransform, .nominalFrameRate
        )

        // Composition: the video plus all audio tracks.
        let composition = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: duration)
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw SubtitleError.noVideoTrack }
        try videoTrack.insertTimeRange(range, of: sourceVideo, at: .zero)

        for audio in try await asset.loadTracks(withMediaType: .audio) {
            let track = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
            )
            try track?.insertTimeRange(range, of: audio, at: .zero)
        }

        // Respect orientation (iPhone portrait videos are stored landscape plus a rotation).
        let rotated = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let renderSize = CGSize(width: abs(rotated.width), height: abs(rotated.height))
        let fixedTransform = transform.concatenating(
            CGAffineTransform(translationX: -rotated.minX, y: -rotated.minY)
        )

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layerInstruction.setTransform(fixedTransform, at: .zero)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = range
        instruction.layerInstructions = [layerInstruction]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        let frameRate = fps > 0 ? Int32(fps.rounded()) : 30
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate)
        videoComposition.instructions = [instruction]

        // Layers: video at the bottom, subtitles on top.
        let parentLayer = CALayer()
        parentLayer.frame = CGRect(origin: .zero, size: renderSize)
        let videoLayer = CALayer()
        videoLayer.frame = parentLayer.frame
        parentLayer.addSublayer(videoLayer)

        for cue in cues {
            parentLayer.addSublayer(makeCueLayer(cue, renderSize: renderSize))
        }

        videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer, in: parentLayer
        )

        guard let export = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetHighestQuality
        ) else { throw SubtitleError.videoExportFailed }
        export.videoComposition = videoComposition

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariko-\(UUID().uuidString)")
            .appendingPathExtension("mp4")
        try await export.export(to: outputURL, as: .mp4)
        return outputURL
    }

    /// A text box that is visible only during its cue.
    /// In AVVideoCompositionCoreAnimationTool the origin is the BOTTOM-left corner.
    private static func makeCueLayer(_ cue: SubtitleCue, renderSize: CGSize) -> CALayer {
        let minSide = min(renderSize.width, renderSize.height)
        let fontSize = minSide * 0.05
        let padding = fontSize * 0.4
        let maxTextWidth = renderSize.width * 0.85 - padding * 2

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributed = NSAttributedString(string: cue.text, attributes: [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph
        ])
        let textRect = attributed.boundingRect(
            with: CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).integral

        let textWidth = textRect.width + 2
        let boxWidth = textWidth + padding * 2
        let boxHeight = textRect.height + padding * 2

        let box = CALayer()
        box.frame = CGRect(
            x: (renderSize.width - boxWidth) / 2,
            y: renderSize.height * 0.08,          // margin from the bottom edge
            width: boxWidth,
            height: boxHeight
        )
        box.backgroundColor = UIColor.black.withAlphaComponent(0.6).cgColor
        box.cornerRadius = fontSize * 0.3

        let text = CATextLayer()
        text.string = attributed
        text.isWrapped = true
        text.alignmentMode = .center
        text.contentsScale = 2
        text.frame = CGRect(x: padding, y: padding, width: textWidth, height: textRect.height)
        box.addSublayer(text)

        // Hidden by default, visible only while its line is spoken.
        box.opacity = 0
        let show = CABasicAnimation(keyPath: "opacity")
        show.fromValue = 1
        show.toValue = 1
        show.beginTime = cue.start <= 0 ? AVCoreAnimationBeginTimeAtZero : cue.start
        show.duration = max(cue.end - cue.start, 0.1)
        show.isRemovedOnCompletion = false
        box.add(show, forKey: "show")

        return box
    }
}

enum PhotoSaver {
    static func save(videoAt url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SubtitleError.photosNotAuthorized
        }
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
