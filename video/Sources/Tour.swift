import SwiftUI
import Metal
import AiTermUI
@testable import AiTerm

@main @MainActor enum Tour {
    static func main() {
        do {
            if CommandLine.arguments.dropFirst() == ["--timeline"] {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(Edit.reel))
                return
            }
            Appearance.drawTextUnthickened()
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Appearance.apply()
            NSApp.finishLaunching()
            var result: Result<Void, Error>!
            NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
                result = Result { try render() }
            }
            try result.get()
        } catch {
            FileHandle.standardError.write(Data("Tour: \(error)\n".utf8))
            exit(1)
        }
    }

    /// The shell always launches from the repository root. Frame ranges are
    /// half-open. Keep stdout binary so the encoder sees exactly width*h*4 bytes.
    static func render() throws {
        let args = CommandLine.arguments
        guard args.count >= 3, let width = Int(args[1]), width > 0, width <= 8192, width % 16 == 0 else {
            throw RenderError("usage: Tour width --stills [frame…] | --stream first end [samples] | --loop [first end [samples]]")
        }
        let root = URL(filePath: FileManager.default.currentDirectoryPath)
        let out = root.appending(path: "build/video/stills")
        let loop = args[2] == "--loop"
        let stream = args[2] == "--stream" || loop
        let frames: [Int]
        let samples: Int? = stream && args.count == 6 ? Int(args[5]) ?? 0 : nil
        if loop && args.count == 3 {
            frames = Array(0..<Cover.frames)
        } else if stream, (5...6).contains(args.count), (1...128).contains(samples ?? 1),
           let start = Int(args[3]), let end = Int(args[4]), start >= 0, end > start, end <= (loop ? Cover.frames : Edit.frames) {
            frames = Array(start..<end)
        } else if args[2] == "--stills" {
            if args.count == 3 {
                frames = Edit.reel.acts.flatMap(\.stills)
            } else {
                frames = args.dropFirst(3).compactMap(Int.init)
                guard frames.count == args.count - 3, frames.allSatisfy((0..<Edit.frames).contains)
                else { throw RenderError("Invalid frame number") }
            }
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        } else { throw RenderError("Invalid mode or frame range") }

        let stage = try Stage(width: width, root: root, samples: stream ? samples : (width > 1920 ? 49 : 25))
        try stage.render(frames, loop: loop, still: !stream) { frame, data in
            if stream {
                try FileHandle.standardOutput.write(contentsOf: data)
            } else {
                try stage.png(data, to: out.appending(path: String(format: "%04d.png", frame)))
            }
        }
    }
}
