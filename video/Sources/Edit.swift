import Foundation

/// A typing performance is shared between the picture and the sound edit.
/// Punctuation, spaces and repeated letters break up the rhythm.
struct Typing {
    let line: String
    let strokes: [Double]
    let initial: Int

    init(_ line: String, from start: Double, to end: Double, initial: Int = 0) {
        self.line = line
        self.initial = initial
        let keys = Array(line.dropFirst(initial))
        let feel = [1.12, 0.73, 0.78, 1.25, 1.09, 0.71, 1.22, 0.63, 0.96, 1.31, 0.78]
        var gaps = [0.0]
        for (i, pair) in zip(keys, keys.dropFirst()).enumerated() {
            let (key, next) = pair
            let pause = key == "." ? 4.7 : key == " " ? 1.41 : key == next ? 1.49 : 1.0
            let weight = pause * feel[i % feel.count]
            gaps.append(gaps.last! + weight)
        }
        let length = gaps.last!
        strokes = keys.isEmpty ? [] : length == 0 ? [start] : gaps.map { mix(start, end, $0 / length) }
    }

    func text(at time: Double) -> String {
        String(line.prefix(initial + strokes.prefix { $0 <= time }.count))
    }
}

@MainActor
enum Edit {
    static let name = Typing(Orbit.title, from: 0.17, to: 1.55, initial: 4)
    static let next = 3.5
    static let choose = 6.25
    static let promptStep = 8.0
    static let prompt = Typing(Orbit.prompt, from: 9.54, to: 12.16)
    static let create = 13.72
}

extension Edit {
    static let browse = 16.0
    static let planets = 17.25
    static let chart = 20.25
    static let slideDuration = 0.47
    static let ask = 23.50
    static let resume = 24.25
    static let watch = 25.11
    static let open = 26.75
    static let history = 29.25
    static let timeline = 31.50
    static let close = 34.75
    static let focus = 35.21
    static let down = [36.58, 37.04]
    static let send = 38.0
}

extension Edit {
    static let add = 45.50
    static let signal = 46.25
    static let reviews = Typing(Review.rule.name, from: 47.07, to: 48.11)
    static let trigger = 48.63
    static let filter = Typing(Review.rule.start.description, from: 49.26, to: 50.03,
                               initial: Review.rule.start.description.prefix { $0 != "," }.count)
    static let write = 50.38
    static let match = 50.96
    static let agents = 53.46
    static let instructions = 54.68
    static let done = 56.17
    static let save = 58.50
    static let waiting = 60.75
    static let inspect = 62.50
    static let approve = 66.75
    static let answer = 68.25
    static let test = 69.72
    static let rotate = 70.22
    static let finish = 71.50
    static let logo = 73.0
}

/// A cut list and the sounds made by the performance. Time is exported on
/// the first frame that displays each action. At 48 kHz one frame is exactly
/// 800 audio samples. No second list of key presses in the synthesizer.
struct Timeline: Encodable {
    let fps: Int
    let frames: Int
    let cover = Cover()
    let acts: [Act]
    let cues: [Cue]
    let detail: [Detail]

    struct Act: Encodable {
        let title: String
        let first: Int
        let stills: [Int]
    }

    struct Cue: Encodable {
        let kind: String
        let frame: Int
        let pan: Double
        let weight: Double
    }

    /// Ask the compact encoder to spend extra bits on these moving details.
    struct Detail: Encodable {
        let first: Int
        let end: Int
        let factor: Double
    }
}

extension Edit {
    nonisolated static let fps = 60
    nonisolated static let frames = 80 * fps
    // On holds the camera is steady, the mouse and native marks still move.
    static let holds: [ClosedRange<Double>] = [
        1.07...1.82, 3.23...3.49, 5.94...6.31, 7.72...8.00, 10.11...12.37,
        15.64...16.0, 17.04...17.25, 19.72...20.23, 21.57...22.16, 24.03...24.25,
        27.3...27.77, 29.0...29.2, 29.92...30.68, 32.38...32.75, 33.74...34.31,
        36.28...38.0, 38.31...38.58, 41.65...42.41, 45.4...45.71, 47.77...48.58, 50.15...50.77,
        52.23...52.85, 53.99...54.64, 55.26...56.08, 56.77...57.1, 58.12...58.47,
        59.79...60.61, 64.23...65.27, 67.65...68.03, 71.95...73.08, 78.29...80.0
    ]
    static let racks = [14.69...15.61, 16.15...18.48, 34.95...36.10, 68.29...68.98]
    static let closeUps = [0...2.46, 6.75...8.80, signal...56.99, inspect...66.2]
    static let swishes: [ClosedRange<Double>] = [
        2.02...2.88, 3.94...4.86, 6.71...7.53, 8.08...9.26, 9.40...10.08,
        12.47...13.26, 13.82...14.21, 14.51...15.5, 16.14...16.98, 17.33...19.63,
        20.25...21.44, 22.40...23.79, 24.34...26.43, 26.78...27.25, 29.29...29.71,
        31.55...32.22, 32.79...33.06, 34.81...36.2, 38.01...38.30, 38.8...40.8, 42.53...44.22,
        44.46...45.34, 46.32...47.11, 48.67...50.06, 51.68...52.19, 52.92...53.86,
        54.68...55.10, 56.14...56.62, 57.27...57.95, 58.55...59.34, 62.59...63.96,
        65.56...66.26, 66.87...67.64, 68.14...69.04, 69.29...70.94, 73.17...74.66
    ]
    static let reel: Timeline = {
        func frame(_ t: Double) -> Int { Int(ceil(t * Double(fps) - 0.00001)) }

        func act(_ title: String, _ at: Double, _ stills: Double...) -> Timeline.Act {
            Timeline.Act(title: title, first: frame(at), stills: stills.map(frame))
        }
        let acts = [
            act("New task", 0, 0, 1.75, 3.25),
            act("Choose an agent", next, 5.33, 6.45, 7.79, 8.44, 12.22, 13.42),
            act("Worktree", create, 14.72, 15.92),
            act("Tasks and tabs", browse, 17.14, 17.9, 18.72, 20.1, 21.76, 24.12, 26.52),
            act("Live activity", open, 27.87, 30.35, 33.31, 34.1, 37.45),
            act("Waxing gibbous", send, 40.12, 41.44, 42.52, 44.35, 46.05),
            act("Review requests", signal, 48.12, 49.02, 51.44, 52.6, 53.92, 55.55, 56.74, 58.07),
            act("Operator", save, 60.15, 62.07, 64.9, 67.52, 69.14, 71.04, 72.65),
            act("AiTerm", logo, 73.85, 74.29, 75.35, 76.93, 78.99)
        ]

        var sounds: [Timeline.Cue] = []
        func sound(_ kind: String, _ at: Double, _ pan: Double = 0, _ weight: Double = 1) {
            sounds.append(.init(kind: kind, frame: frame(at), pan: pan, weight: weight))
        }
        func typing(_ sequence: Typing, _ from: Double, _ to: Double) {
            let count = Double(sequence.strokes.count)
            var word = 0
            for (i, pair) in zip(sequence.strokes, sequence.line.dropFirst(sequence.initial)).enumerated() {
                let (t, key) = pair
                let gap = i == 0 ? 1 : t - sequence.strokes[i - 1]
                let touch = word == 0 ? 1.0 : word.isMultiple(of: 2) ? 0.66 : 0.32
                let accent = mix(touch, 1, ease(gap, 0.044, 0.118))
                sound(key == " " ? "space" : "letter", t, mix(from, to, Double(i) / count), accent)
                word = key == " " ? 0 : word + 1
            }
        }
        typing(name, -0.26, 0.03)
        typing(prompt, -0.55, 0.43)
        typing(reviews, 0.11, 0.31)
        typing(filter, 0.14, 0.39)
        for (t, p) in [(next, 0.55), (choose, -0.57), (create, 0.58), (planets, -0.46),
                       (chart, 0.59), (resume, -0.51), (open, 0.53),
                       (history, -0.16), (timeline, 0.08), (close, 0.53), (focus, -0.13),
                       (add, 0.21), (signal, 0.37),
                       (write, 0.39), (save, 0.51), (inspect, -0.01), (approve, 0.51)] {
            sound("click", t, p)
        }
        for t in down { sound("key", t, -0.2, 1.17) }
        sound("enter", send, -0.14)
        for t in [promptStep, trigger, agents, instructions, done] { sound("key", t, 0.08, 1.28) }
        for (t, pan) in [(0.01, 0.5), (next, 0.47), (4.38, -0.62), (4.47, -0.22),
                         (4.56, 0.22), (4.65, 0.62), (promptStep, 0.13), (signal, -0.56),
                         (trigger, -0.55), (agents, 0.49), (instructions, 0.37), (done, 0.28),
                         (59.0, 0.5), (59.35, 0.51), (inspect + 0.25, 0.53), (74.24, 0.08)] {
            sound("glass", t, pan, t >= 4 && t <= 5 ? 0.54 : 1)
        }
        sound("glass", 19.35, -0.46, 0.63)
        sound("glass", 19.53, 0.46, 0.49)
        // The middle number is the signed travel across the stereo field.
        for (t, direction, weight) in [
            (2.6, 0.58, 0.42), (4.39, -0.43, 0.62), (7.14, -0.31, 0.83), (8.85, 0.66, 0.66),
            (14.03, -0.32, 1.19), (17.90, 0.39, 0.87), (18.94, 0.74, 0.58), (20.36, -0.77, 0.34),
            (24.68, 0.25, 0.86),
            (25.84, 0.72, 0.75), (35.55, -0.83, 0.91), (39.22, -0.03, 1.27), (43.23, 0.31, 0.9),
            (45.01, 0.52, 0.62), (46.61, 0.73, 0.98), (52.02, -0.60, 0.72), (58.85, -0.41, 0.93),
            (62.85, 0.40, 0.85), (68.38, 0.61, 0.89), (70.82, 0.42, 0.73), (73.64, -0.32, 1.1),
            (75.31, 0.29, 1.22), (77.49, -0.45, 0.91)
        ] {
            sound("air", t, direction, weight)
        }
        sound("alert", ask, -0.42)
        sound("alert", waiting, -0.21)
        sound("lock", match, 0.44)
        sound("lock", approve + 0.09, -0.33)
        sound("lock", finish, -0.54)
        sound("orbit", 38.75)
        sound("orbit", rotate, 0.46, 0.45)

        func detail(_ a: Double, _ b: Double, _ factor: Double) -> Timeline.Detail {
            Timeline.Detail(first: frame(a), end: frame(b), factor: factor)
        }
        // Give the compact movie more bits when reflections, small text
        // or entire fields of letters move through the frame at once.
        let detailShots = [
            detail(7.68, 9.43, 1.27), // glass returning to the header
            detail(17.52, 18.55, 1.12),
            detail(21.22, 21.68, 1.17), detail(21.68, 22.72, 1.14), // the planets
            detail(24.36, 25.00, 1.09),
            detail(35.40, 35.86, 1.18),
            // Rising Moon, the surface coming into focus, then the pullback.
            detail(39.00, 41.23, 1.96), detail(41.23, 42.72, 1.84),
            detail(42.72, 43.80, 1.67), detail(43.80, 44.50, 1.86), detail(44.50, 45.05, 1.46),
            // Signal setup and the passing cards.
            detail(46.28, 47.50, 1.21), detail(47.60, 49.46, 1.39),
            detail(52.77, 53.90, 1.30), detail(54.68, 55.19, 1.16), detail(56.17, 56.65, 1.18),
            detail(58.50, 59.22, 1.15), detail(62.30, 63.72, 1.22),
            // The approved answer, two hemispheres and the fold into the icon.
            detail(68.00, 68.79, 1.35), detail(69.87, 70.28, 1.38), detail(70.28, 71.45, 1.92),
            detail(71.45, 71.86, 1.23), detail(73.23, 74.13, 1.58), detail(74.88, 76.92, 1.21)
        ]
        return Timeline(fps: fps, frames: frames, acts: acts, cues: sounds.sorted { $0.frame < $1.frame },
                        detail: detailShots)
    }()
}
