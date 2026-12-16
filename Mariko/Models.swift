import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// A single subtitle line.
struct SubtitleCue: Identifiable, Hashable {
    let id = UUID()
    var start: Double   // seconds
    var end: Double     // seconds
    var text: String
}

/// A word with timestamps, as returned by the speech recognizer.
struct TimedWord {
    let text: String
    let start: Double
    let end: Double
}

enum SubtitleError: LocalizedError {
    case speechNotAuthorized
    case recognizerUnavailable
    case noAudioTrack
    case noVideoTrack
    case audioExportFailed
    case videoExportFailed
    case photosNotAuthorized
    case nothingRecognized

    var errorDescription: String? {
        switch self {
        case .speechNotAuthorized:   return String(localized: "Speech recognition access is denied. Allow it in Settings.")
        case .recognizerUnavailable: return String(localized: "Speech recognition is not available for this language right now.")
        case .noAudioTrack:          return String(localized: "The video has no audio track.")
        case .noVideoTrack:          return String(localized: "Could not open the video.")
        case .audioExportFailed:     return String(localized: "Could not export the audio.")
        case .videoExportFailed:     return String(localized: "Could not export the video.")
        case .photosNotAuthorized:   return String(localized: "Photos access is denied. Allow it in Settings.")
        case .nothingRecognized:     return String(localized: "No speech was recognized.")
        }
    }
}

/// A video picked in PhotosPicker, copied to the temporary directory.
struct PickedVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in
            SentTransferredFile(video.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(ext)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedVideo(url: dest)
        }
    }
}

extension Double {
    /// 00:00.0
    var timecode: String {
        let total = Int(self)
        let tenths = Int((self - Double(total)) * 10)
        return String(format: "%02d:%02d.%d", total / 60, total % 60, tenths)
    }
}
