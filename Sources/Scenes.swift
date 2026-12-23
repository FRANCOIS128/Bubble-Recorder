import Foundation

enum CameraScene: String, CaseIterable, Identifiable {
    case ppt, demo, intro, screenOnly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ppt: return "PPT"
        case .demo: return L("Demo", "演示")
        case .intro: return L("Introduction", "开场介绍")
        case .screenOnly: return L("Screen only", "仅屏幕")
        }
    }
    var symbol: String {
        switch self {
        case .ppt: return "rectangle.on.rectangle"
        case .demo: return "cursorarrow.click"
        case .intro: return "person.crop.circle"
        case .screenOnly: return "display"
        }
    }

    var standard: SceneLayout {
        switch self {
        case .ppt: return SceneLayout(diameter: 176, corner: 1)
        case .demo: return SceneLayout(diameter: 120, corner: 2)
        case .intro: return SceneLayout(diameter: 240)
        case .screenOnly: return SceneLayout(diameter: 176, corner: 1, visible: false)
        }
    }

    private var key: String { "Bubble.scene.v1." + rawValue }

    func layout(in defaults: UserDefaults) -> SceneLayout {
        guard let data = defaults.data(forKey: key),
              let layout = try? PropertyListDecoder().decode(SceneLayout.self, from: data),
              layout.valid else { return standard }
        return layout
    }

    func save(_ layout: SceneLayout, in defaults: UserDefaults) {
        guard layout.valid, let data = try? PropertyListEncoder().encode(layout) else { return }
        defaults.set(data, forKey: key)
    }
}

/// A free position is a fraction of available travel, not screen pixels.
/// A pinned corner always keeps its fixed inset on the destination display.
struct SceneLayout: Codable, Equatable {
    var diameter: CGFloat
    var corner: Int?
    var visible = true
    var position = CGPoint(x: 0.5, y: 0.5)

    var valid: Bool {
        (80...400).contains(diameter) && (0...1).contains(position.x) &&
        (0...1).contains(position.y) && (corner.map { (0...3).contains($0) } ?? true)
    }
}

/// The camera collapses into its own center when hidden, then grows out of
/// the new center when shown. No layer-only animation can drift from the movie.
struct SceneTransition {
    let from: CGRect
    let to: CGRect
    let start: Double
    let duration: Double

    init?(from: CGRect, visible: Bool, to: CGRect, show: Bool, start: Double) {
        guard !from.isEmpty, !to.isEmpty, visible || show, from != to || visible != show else { return nil }
        func seed(_ rect: CGRect) -> CGRect {
            let side = min(8, rect.width)
            return CGRect(x: (rect.midX - side / 2).rounded(), y: (rect.midY - side / 2).rounded(),
                          width: side, height: side)
        }
        self.from = visible ? from : seed(to)
        self.to = show ? to : seed(from)
        self.start = start
        duration = visible == show ? 0.38 : 0.24
    }

    func frame(at time: Double, reduceMotion: Bool) -> CGRect? {
        let t = max(0, (time - start) / duration)
        guard !reduceMotion, t < 1 else { return nil }
        let k = t * t * (3 - 2 * t)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * k).rounded() }
        let side = mix(from.width, to.width)
        return CGRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY), width: side, height: side)
    }
}
