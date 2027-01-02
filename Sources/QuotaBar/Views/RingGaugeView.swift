import QuotaBarCore
import SwiftUI

// MARK: - Palette

enum Theme {
    /// A flat color with a light and a dark value; it follows the appearance of the view that draws it.
    static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    static let panelBackground = adaptive(0xF1F1EF, 0x25272C)
    static let cardBackground = adaptive(0xFFFFFF, 0x303238)
    static let sidebarBackground = adaptive(0xE7E7E4, 0x1D1E22)
    /// Text and neutral fills. Text needs an opacity of at least 0.6 to keep a 4.5:1 contrast on every surface.
    static let ink = adaptive(0x000000, 0xFFFFFF)
    static let cardBorder = ink.opacity(0.09)
    static let cardHoverBorder = ink.opacity(0.20)

    // Status colors: calm on light surfaces, vivid on dark ones.
    static let positive = adaptive(0x1C6B41, 0x4DE08F)
    static let warning = adaptive(0x80520A, 0xFAC238)
    static let toggleOff = adaptive(0xB9B9B9, 0x4D4F54)
    /// Money amounts.
    static let cost = adaptive(0x1C6B41, 0x59E09E)
    /// Error messages.
    static let alert = adaptive(0x80520A, 0xFF9F0A)
    static let critical = adaptive(0xA8322B, 0xFA4D5C)
    static let info = adaptive(0x2A5F9E, 0x66BFFF)
    /// Solid fills behind white text or a white knob.
    static let positiveFill = adaptive(0x2E7A4E, 0x33C77A)
    static let infoFill = adaptive(0x2F5F9E, 0x2E85F2)

    /// Official logo colors; only for the logos themselves.
    static func brandColor(_ id: ProviderID) -> Color {
        switch id {
        case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)      // Anthropic Terracotta
        case .codex: Color(red: 0.16, green: 0.80, blue: 0.62)       // OpenAI Emerald
        case .antigravity: Color(red: 0.36, green: 0.56, blue: 0.98) // Antigravity Blue
        case .opencode: adaptive(0x4A505C, 0xDCE0EB)                 // OpenCode mark, dark on light surfaces
        }
    }

    /// Brand color for text, rings, bars and charts: darker on light surfaces, the logo color on dark ones.
    static func accent(_ id: ProviderID) -> Color {
        switch id {
        case .claude: adaptive(0x9A4526, 0xD97857)
        case .codex: adaptive(0x0F6B52, 0x29CC9E)
        case .antigravity: adaptive(0x2F5AB8, 0x5C8FFA)
        case .opencode: adaptive(0x4A505C, 0xDCE0EB)
        }
    }

    static let antigravitySecondary = adaptive(0x6B45A8, 0xAD7AF5) // Claude/GPT Pool
    static let argon = adaptive(0x665A2E, 0xF2B847)

    /// Overrides the brand accent with Amber (>80%) or Crimson (>95%) when quota runs hot.
    static func ringColor(for id: ProviderID, usedPercent: Double, secondaryPool: Bool = false) -> Color {
        if usedPercent >= 95 { return Theme.critical }
        if usedPercent >= 80 { return Theme.warning }
        if id == .antigravity && secondaryPool { return antigravitySecondary }
        return accent(id)
    }

    /// Menu bar text/label color rule:
    /// 1. Quota almost exhausted (used >= 95% -> Red; used >= 80% -> Yellow)
    /// 2. Reset time remaining <= 1 hour -> AI Brand Color (only when `highlightReset`)
    /// 3. Otherwise (normal state) -> plain text color
    static func menuBarWindowColor(
        for id: ProviderID,
        snap: ProviderSnapshot,
        kind: WindowKind,
        normalOpacity: Double = 1.0,
        highlightReset: Bool = true,
        now: Date = Date()
    ) -> Color {
        let used = (kind == .session ? snap.sessionPercent : snap.weeklyPercent) ?? 0
        if used >= 95 { return Theme.critical }
        if used >= 80 { return Theme.warning }
        if highlightReset && snap.isResettingWithinOneHour(kind: kind, now: now) {
            return accent(id)
        }
        return Theme.ink.opacity(normalOpacity)
    }

    static func formattedPercent(_ used: Double, showRemaining: Bool) -> String {
        let val = showRemaining ? max(0, 100 - used) : used
        return "\(Int(val.rounded()))%"
    }

    static func updatedText(_ date: Date) -> String {
        let secs = max(0, Int(Date().timeIntervalSince(date)))
        if secs < 60 { return L("剛剛更新", "Updated just now") }
        if secs < 3600 { return L("更新於 \(secs / 60) 分鐘前", "Updated \(secs / 60)m ago") }
        return L("更新於 \(secs < 48 * 3600 ? "\(secs / 3600) 小時" : "\(secs / 86400) 天")前", "Updated \(secs < 48 * 3600 ? "\(secs / 3600)h" : "\(secs / 86400)d") ago")
    }
}

// MARK: - Vector Provider Logos (Claude / Codex / Antigravity)

struct ProviderLogoView: View {
    let provider: ProviderID
    var size: CGFloat = 14
    var tinted: Bool = true

    var body: some View {
        SVGPathShape(d: Self.svgPath(for: provider))
            .fill(tinted ? Theme.brandColor(provider) : Theme.ink.opacity(0.88))
            .frame(width: size, height: size)
    }

    fileprivate static func svgPath(for id: ProviderID) -> String {
        switch id {
        case .claude:
            return "M25.7146 63.2153L41.4393 54.3917L41.7025 53.6226L41.4393 53.1976H40.6705L38.0394 53.0359L29.054 52.7929L21.2624 52.4691L13.7134 52.0644L11.8111 51.6594L10.0303 49.3118L10.2123 48.138L11.8111 47.0657L14.0981 47.2681L19.1574 47.6119L26.7467 48.138L32.2516 48.4618L40.4073 49.3118H41.7025L41.8846 48.7857L41.4393 48.4618L41.0955 48.138L33.243 42.8155L24.7432 37.1894L20.2909 33.9513L17.8824 32.3119L16.6684 30.774L16.1422 27.4147L18.328 25.0062L21.2624 25.2088L22.0112 25.4112L24.9861 27.6979L31.3407 32.616L39.6381 38.7273L40.8525 39.7391L41.3381 39.395L41.399 39.1523L40.8525 38.2415L36.3394 30.0858L31.5227 21.7883L29.3775 18.3478L28.811 16.2837C28.6087 15.4334 28.4669 14.7252 28.4669 13.8549L30.9563 10.4753L32.3321 10.0303L35.6515 10.4756L37.0479 11.6897L39.112 16.4052L42.4513 23.8327L47.6321 33.9313L49.15 36.9265L49.9594 39.6991L50.2632 40.5491H50.7894V40.0632L51.2141 34.3766L52.0035 27.3944L52.7726 18.4087L53.0358 15.8793L54.2905 12.8435L56.7795 11.2041L58.7224 12.135L60.3212 14.422L60.0986 15.899L59.1474 22.0718L57.2857 31.7458L56.0713 38.2218H56.7795L57.5892 37.4121L60.8677 33.061L66.3723 26.18L68.801 23.448L71.6342 20.4325L73.4556 18.9957H76.8962L79.4255 22.7601L78.2926 26.6456L74.7509 31.1384L71.8163 34.943L67.607 40.6097L64.9758 45.1431L65.2188 45.5072L65.8464 45.4466L75.358 43.4228L80.4984 42.4917L86.6304 41.4393L89.4033 42.7346L89.7065 44.0502L88.6135 46.7419L82.0566 48.3607L74.3662 49.8989L62.9118 52.6109L62.77 52.7121L62.9321 52.9144L68.0925 53.4L70.2987 53.5214H75.7021L85.7601 54.2702L88.3912 56.0108L89.9697 58.1358L89.7065 59.7545L85.6589 61.8189L80.1949 60.5236L67.4452 57.4881L63.0735 56.3952H62.4665V56.7596L66.1093 60.3213L72.7877 66.3523L81.1461 74.1236L81.5707 76.0462L80.4984 77.5638L79.3649 77.4021L72.0186 71.8772L69.1854 69.3879L62.77 63.9844H62.3453V64.5509L63.8223 66.7164L71.6342 78.4544L72.0389 82.0567L71.4725 83.2308L69.4487 83.939L67.2222 83.534L62.6485 77.1189L57.9333 69.8937L54.1284 63.4177L53.6631 63.6809L51.4167 87.8651L50.3644 89.0995L47.9356 90.0303L45.9121 88.4924L44.8392 86.0031L45.9118 81.0852L47.2071 74.6701L48.2594 69.5699L49.2106 63.2356L49.7773 61.131L49.7367 60.9892L49.2715 61.0498L44.4954 67.607L37.23 77.4224L31.4825 83.5746L30.1063 84.1211L27.7181 82.8864L27.9408 80.6805L29.2763 78.7177L37.2297 68.5988L42.026 62.3248L45.1227 58.7025L45.1024 58.176H44.9204L23.7917 71.8975L20.0274 72.3831L18.4083 70.8655L18.6106 68.3761L19.3798 67.5664L25.7343 63.195L25.7146 63.2153Z"
        case .codex:
            return "M83.7733 42.8087C84.6678 40.1149 84.9771 37.2613 84.6807 34.4385C84.3843 31.6156 83.489 28.8885 82.0544 26.4394C77.6908 18.8436 68.9203 14.9365 60.3548 16.7725C57.9831 14.1344 54.9591 12.1668 51.5864 11.0673C48.2137 9.96772 44.611 9.77498 41.1402 10.5084C37.6694 11.2418 34.4527 12.8755 31.8132 15.2455C29.1736 17.6155 27.204 20.6383 26.1024 24.0103C23.3212 24.5806 20.6938 25.738 18.3958 27.405C16.0977 29.0721 14.1819 31.2104 12.7765 33.6772C8.36538 41.2609 9.3669 50.8267 15.2527 57.3327C14.3549 60.0251 14.0424 62.8782 14.3361 65.7012C14.6298 68.5241 15.523 71.2518 16.9558 73.7017C21.325 81.3002 30.1011 85.207 38.6712 83.3686C40.5554 85.4904 42.8707 87.1858 45.4623 88.3416C48.0539 89.4975 50.8622 90.0871 53.6999 90.0713C62.4793 90.079 70.2575 84.4114 72.9393 76.0515C75.7201 75.4802 78.347 74.3225 80.6449 72.6555C82.9427 70.9886 84.8587 68.8507 86.2649 66.3846C90.6227 58.8145 89.6172 49.3005 83.7733 42.8087ZM53.6999 84.8356C50.1955 84.8411 46.801 83.6129 44.1116 81.3661L44.5848 81.098L60.5123 71.9043C60.9087 71.6718 61.2379 71.3402 61.4674 70.942C61.6969 70.5439 61.8189 70.0929 61.8215 69.6333V47.1769L68.5553 51.072C68.6225 51.1063 68.6694 51.1707 68.6814 51.2456V69.854C68.6641 78.1208 61.9667 84.8183 53.6999 84.8356ZM21.4977 71.0843C19.7402 68.0497 19.1092 64.4925 19.7156 61.0386L20.1885 61.3225L36.1321 70.5165C36.5266 70.748 36.9757 70.87 37.4331 70.87C37.8905 70.87 38.3396 70.748 38.7341 70.5165L58.21 59.2883V67.0628C58.2081 67.1031 58.1973 67.1424 58.1782 67.1779C58.1591 67.2134 58.1322 67.2441 58.0996 67.2678L41.9671 76.5722C34.798 80.7022 25.6388 78.2463 21.4977 71.0843ZM17.3026 36.3898C19.0723 33.3357 21.8655 31.0062 25.1878 29.8138V48.7376C25.1818 49.1949 25.2986 49.6453 25.5261 50.042C25.7535 50.4387 26.0833 50.7671 26.4809 50.9928L45.8622 62.1739L39.1283 66.069C39.0919 66.0883 39.0513 66.0984 39.0101 66.0984C38.9689 66.0984 38.9283 66.0883 38.8919 66.069L22.7908 56.7809C15.6359 52.6337 13.1822 43.4816 17.3026 36.3112V36.3898ZM72.624 49.2426L53.1792 37.9512L59.8976 34.0718C59.9341 34.0524 59.9747 34.0423 60.016 34.0423C60.0573 34.0423 60.0979 34.0524 60.1344 34.0718L76.2355 43.3761C78.6973 44.7966 80.7043 46.8882 82.0221 49.4065C83.3398 51.9249 83.914 54.7661 83.6775 57.5985C83.4411 60.431 82.4038 63.1377 80.6867 65.4027C78.9696 67.6677 76.6436 69.3975 73.9803 70.3901V51.466C73.9663 51.0096 73.834 50.5647 73.5962 50.1749C73.3584 49.7851 73.0234 49.4638 72.624 49.2426ZM79.3261 39.1657L78.8529 38.8815L62.9411 29.6089C62.5442 29.376 62.0924 29.2532 61.6322 29.2532C61.172 29.2532 60.7202 29.376 60.3233 29.6089L40.8629 40.8374V33.0628C40.8587 33.0233 40.8654 32.9834 40.882 32.9473C40.8987 32.9113 40.9248 32.8803 40.9575 32.8579L57.0586 23.5692C59.5263 22.1476 62.3478 21.458 65.193 21.5811C68.0382 21.7042 70.7896 22.6348 73.1253 24.2642C75.461 25.8936 77.2845 28.1543 78.3825 30.782C79.4806 33.4097 79.8077 36.2957 79.3257 39.1025V39.1657H79.3261ZM37.1888 52.9484L30.455 49.069C30.4213 49.0487 30.3925 49.0212 30.3707 48.9884C30.3488 48.9557 30.3345 48.9186 30.3286 48.8797V30.3188C30.3323 27.4714 31.1466 24.6839 32.6761 22.2822C34.2057 19.8805 36.3874 17.9639 38.9661 16.7564C41.5448 15.549 44.4139 15.1005 47.2381 15.4636C50.0622 15.8267 52.7247 16.9862 54.9141 18.8067L54.4409 19.0748L38.5134 28.2686C38.117 28.5011 37.7879 28.8327 37.5584 29.2308C37.329 29.629 37.207 30.0799 37.2045 30.5395L37.1888 52.9487V52.9484ZM40.8472 45.0632L49.5209 40.0643L58.21 45.0635V55.0615L49.5523 60.0608L40.8632 55.0615L40.8472 45.0632Z"
        case .opencode:
            // Square mark with a counter-wound inner cut-out (nonzero fill leaves a hole).
            return "M20 10 H80 V90 H20 Z M38 30 V70 H62 V30 Z"
        case .antigravity:
            return "M85.2843 88.0301C90.1329 91.6664 97.4057 89.2422 90.7389 82.5755C70.7389 63.1816 74.9813 9.84827 50.1329 9.84827C25.2843 9.84827 29.5267 63.1816 9.52673 82.5755C2.25402 89.8483 10.1328 91.6664 14.9813 88.0301C33.7692 75.3028 32.5571 52.8786 50.1329 52.8786C67.7086 52.8786 66.4965 75.3028 85.2843 88.0301Z"
        }
    }
}

/// Company mark for an OpenCode `providerID`: a brand logo when we have one, otherwise nothing (callers show the name).
struct VendorLogoView: View {
    let vendor: String
    var size: CGFloat = 11

    var body: some View {
        if let p = OpenCodeVendor.logoProvider(vendor) {
            ProviderLogoView(provider: p, size: size, tinted: true)
        } else {
            Image(systemName: "building.2.fill")
                .font(.system(size: size * 0.85))
                .foregroundStyle(Theme.ink.opacity(0.6))
                .frame(width: size, height: size)
        }
    }
}

/// Minimal SVG path `d` renderer for 100×100 provider marks.
private struct SVGPathShape: Shape {
    let d: String

    func path(in rect: CGRect) -> Path {
        let raw = Self.parse(d)
        let b = raw.boundingRect
        guard b.width > 0, b.height > 0 else { return raw }
        let scale = min(rect.width / b.width, rect.height / b.height)
        let dx = rect.midX - b.midX * scale
        let dy = rect.midY - b.midY * scale
        return raw.applying(CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: dx, y: dy)))
    }

    private static func parse(_ d: String) -> Path {
        var path = Path()
        let chars = Array(d)
        let n = chars.count
        var i = 0
        var cur = CGPoint.zero
        var start = CGPoint.zero
        var cmd: Character = " "

        func skip() {
            while i < n, chars[i] == " " || chars[i] == "," || chars[i] == "\n" || chars[i] == "\t" { i += 1 }
        }
        func num() -> CGFloat? {
            skip()
            var s = ""
            if i < n, chars[i] == "+" || chars[i] == "-" { s.append(chars[i]); i += 1 }
            var dot = false
            while i < n {
                let c = chars[i]
                if c.isNumber { s.append(c); i += 1 }
                else if c == "." && !dot { dot = true; s.append(c); i += 1 }
                else { break }
            }
            return Double(s).map { CGFloat($0) }
        }
        func pt(_ rel: Bool) -> CGPoint? {
            guard let x = num(), let y = num() else { return nil }
            return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
        }

        while i < n {
            skip()
            if i >= n { break }
            if chars[i].isLetter { cmd = chars[i]; i += 1 }
            switch cmd {
            case "M", "m":
                guard let p = pt(cmd == "m") else { return path }
                path.move(to: p); cur = p; start = p; cmd = (cmd == "m") ? "l" : "L"
            case "L", "l":
                guard let p = pt(cmd == "l") else { return path }
                path.addLine(to: p); cur = p
            case "H", "h":
                guard let x = num() else { return path }
                cur = CGPoint(x: cmd == "h" ? cur.x + x : x, y: cur.y); path.addLine(to: cur)
            case "V", "v":
                guard let y = num() else { return path }
                cur = CGPoint(x: cur.x, y: cmd == "v" ? cur.y + y : y); path.addLine(to: cur)
            case "C", "c":
                guard let c1 = pt(cmd == "c"), let c2 = pt(cmd == "c"), let e = pt(cmd == "c") else { return path }
                path.addCurve(to: e, control1: c1, control2: c2); cur = e
            case "Z", "z":
                path.closeSubpath(); cur = start
            default:
                return path
            }
        }
        return path
    }
}

// MARK: - Concentric Dual-Ring Gauge

struct DualRingGauge: View {
    let provider: ProviderID
    let lines: [MetricLine]
    let showRemaining: Bool
    var size: CGFloat = 62
    var lineWidth: CGFloat = 4.8
    var showWeekly = true
    @Environment(\.gaugeReveal) private var reveal
    @State private var refills = 0

    /// nil when there is no such window, so a missing value is never drawn as 0% used (100% left).
    private var sessionUsed: Double? {
        if provider == .antigravity,
           let gemini = lines.first(where: { $0.kind == .session && $0.pool == "gemini" }) {
            return gemini.usedPercent
        }
        return lines.filter { $0.kind == .session }.map(\.usedPercent).max()
    }

    private var weeklyUsed: Double? {
        if provider == .antigravity,
           let gemini = lines.first(where: { $0.id == "gemini-weekly" })
               ?? lines.first(where: { $0.kind == .weekly && $0.pool == "gemini" }) {
            return gemini.usedPercent
        }
        return lines.filter { $0.kind == .weekly }.map(\.usedPercent).max()
    }

    /// The number in the middle.
    private var headlineUsed: Double? { sessionUsed ?? weeklyUsed }

    private var innerInset: CGFloat {
        size < 24 ? (lineWidth + 1.2) : (lineWidth + 2.5)
    }

    var body: some View {
        ZStack {
            if provider == .antigravity, hasSplitPools {
                splitRing(kind: .session, inset: 0)
                if size >= 24, showWeekly {
                    splitRing(kind: .weekly, inset: innerInset)
                }
            } else {
                singleRing(used: sessionUsed, inset: 0)
                if size >= 24, showWeekly {
                    singleRing(used: weeklyUsed, inset: innerInset)
                }
            }

            if size >= 44 {
                VStack(spacing: 0) {
                    Text(headlineUsed.map { Theme.formattedPercent($0, showRemaining: showRemaining) } ?? "—")
                        .font(.system(size: size * 0.22, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                        .monospacedDigit()
                        .rolling(headlineUsed.map { showRemaining ? 100 - $0 : $0 } ?? 0)
                    if headlineUsed != nil {
                        Text(showRemaining ? L("剩餘", "left") : L("已用", "used"))
                            .font(.system(size: size * 0.13, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.ink.opacity(0.65))
                    }
                }
            }
        }
        .frame(width: size, height: size)
        // One pulse of light when the quota refills.
        .phaseAnimator([0.0, 1.0, 0.0], trigger: refills) { ring, pulse in
            ring.shadow(color: Theme.brandColor(provider).opacity(0.9 * pulse), radius: 9 * pulse)
                .scaleEffect(1 + 0.05 * pulse)
        } animation: { _ in .easeInOut(duration: 0.45) }
        .onChange(of: sessionUsed) { old, new in
            if size >= 44, let old, let new, old - new >= 15, !Motion.isReduced { refills += 1 }
        }
        .animation(Motion.value, value: sessionUsed)
        .animation(Motion.value, value: weeklyUsed)
        .animation(Motion.allow(.spring(response: 0.45, dampingFraction: 0.82)), value: showRemaining)
    }

    private var hasSplitPools: Bool {
        lines.contains { $0.pool == "gemini" } && lines.contains { $0.pool == "3p" }
    }

    private func displayedFraction(used: Double?, minFloor: Double) -> Double {
        guard let used else { return 0 }
        let value = showRemaining ? max(0, 100 - used) : used
        return min(max(value / 100, minFloor), 1) * reveal
    }

    @ViewBuilder
    private func singleRing(used: Double?, inset: CGFloat) -> some View {
        let color = Theme.ringColor(for: provider, usedPercent: used ?? 0)
        let progress = displayedFraction(used: used, minFloor: 0.005)
        ZStack {
            Circle()
                .inset(by: inset + lineWidth / 2)
                .stroke(Theme.ink.opacity(0.10), lineWidth: lineWidth)
            Circle()
                .inset(by: inset + lineWidth / 2)
                .trim(from: 0, to: progress)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }

    @ViewBuilder
    private func splitRing(kind: WindowKind, inset: CGFloat) -> some View {
        let geminiUsed = lines.first { $0.kind == kind && $0.pool == "gemini" }?.usedPercent
        let thirdPartyUsed = lines.first { $0.kind == kind && $0.pool == "3p" }?.usedPercent
        let c1 = Theme.ringColor(for: .antigravity, usedPercent: geminiUsed ?? 0, secondaryPool: false)
        let c2 = Theme.ringColor(for: .antigravity, usedPercent: thirdPartyUsed ?? 0, secondaryPool: true)

        ZStack {
            Circle()
                .inset(by: inset + lineWidth / 2)
                .trim(from: 0.03, to: 0.47)
                .stroke(Theme.ink.opacity(0.10), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .inset(by: inset + lineWidth / 2)
                .trim(from: 0.03, to: 0.03 + 0.44 * displayedFraction(used: geminiUsed, minFloor: 0.01))
                .stroke(c1, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))

            Circle()
                .inset(by: inset + lineWidth / 2)
                .trim(from: 0.53, to: 0.97)
                .stroke(Theme.ink.opacity(0.10), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .inset(by: inset + lineWidth / 2)
                .trim(from: 0.53, to: 0.53 + 0.44 * displayedFraction(used: thirdPartyUsed, minFloor: 0.01))
                .stroke(c2, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

// MARK: - Menu Bar Strip

/// High-contrast progress ring for the macOS menu bar when `.ring` icon style is selected.
private struct MenuBarCircleGauge: View {
    let sessionUsed: Double?
    let showRemaining: Bool
    let color: Color
    var size: CGFloat = 14

    var body: some View {
        StripRing(used: sessionUsed, showRemaining: showRemaining, color: color, size: size, lineWidth: 2.6)
            .overlay { Circle().fill(color).frame(width: 3.6, height: 3.6) }
    }
}

/// The floating pill's ring: the 5-hour quota outside, the weekly quota inside it.
struct PillRingGauge: View {
    static let size: CGFloat = 24
    let sessionUsed: Double?
    let weeklyUsed: Double?
    let showWeekly: Bool
    let showRemaining: Bool
    let color: Color

    var body: some View {
        StripRing(used: sessionUsed, showRemaining: showRemaining, color: color, size: Self.size, lineWidth: 3)
            .overlay {
                if showWeekly {
                    StripRing(used: weeklyUsed, showRemaining: showRemaining, color: color, size: Self.size - 9, lineWidth: 3)
                }
            }
    }
}

private struct StripRing: View {
    let used: Double?
    let showRemaining: Bool
    let color: Color
    let size: CGFloat
    let lineWidth: CGFloat

    private var fraction: Double {
        guard let used else { return 0 }
        let value = showRemaining ? max(0, 100 - used) : used
        return min(max(value / 100, 0.05), 1.0)
    }

    var body: some View {
        ZStack {
            // High-visibility track so the full circle is always clear against any wallpaper
            Circle()
                .inset(by: lineWidth / 2)
                .stroke(Theme.ink.opacity(0.28), lineWidth: lineWidth)
            Circle()
                .inset(by: lineWidth / 2)
                .trim(from: 0, to: fraction)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

struct MenuBarStripView: View {
    @ObservedObject var store: SnapshotStore
    @ObservedObject var settings: SettingsStore
    var target: StripTarget = .menuBar

    private var config: StripSettings { settings.strip(target) }
    private var rowHeight: CGFloat { target == .floatingBall && config.iconStyle == .ring ? PillRingGauge.size : 22 }
    private var activeItems: [(ProviderID, ProviderSnapshot)] { Self.items(store: store, settings: settings, target: target) }

    /// The providers a surface shows right now under its display mode (all / single / carousel).
    @MainActor
    static func items(store: SnapshotStore, settings: SettingsStore, target: StripTarget) -> [(ProviderID, ProviderSnapshot)] {
        let config = settings.strip(target)
        let candidates = store.providers(on: target).compactMap { id -> (ProviderID, ProviderSnapshot)? in
            guard let snap = store.states[id]?.snapshot else { return nil }
            guard !snap.lines.isEmpty || snap.localSpend?.hasAnyUsage == true else { return nil }
            return (id, snap)
        }
        guard !candidates.isEmpty else { return [] }

        switch config.displayMode {
        case .all:
            return candidates
        case .single:
            if let match = candidates.first(where: { $0.0 == config.singleProvider }) {
                return [match]
            }
            return candidates.max { ($0.1.sessionPercent ?? 0) < ($1.1.sessionPercent ?? 0) }.map { [$0] } ?? []
        case .carousel:
            let idx = abs(store.carouselTick) % candidates.count
            return [candidates[idx]]
        }
    }

    /// At most 5 characters ("$5.11", "$12.3", "$123", "$1.2K") so it fits the width reserved by the other providers.
    static func spendText(_ cost: Double) -> String {
        switch cost {
        case ..<10: String(format: "$%.2f", cost)
        case ..<100: String(format: "$%.1f", cost)
        case ..<1000: String(format: "$%.0f", cost)
        default: String(format: "$%.1fK", cost / 1000)
        }
    }

    private func percentString(_ used: Double?) -> String {
        guard let used else { return "--%" }
        return Theme.formattedPercent(used, showRemaining: settings.showRemaining)
    }

    @ViewBuilder
    private func leadingIndicator(for id: ProviderID, snap: ProviderSnapshot, size: CGFloat) -> some View {
        switch config.iconStyle {
        case .logo:
            ProviderLogoView(provider: id, size: size, tinted: true)
        case .ring where target == .floatingBall && snap.lines.isEmpty:
            // No quota to draw as a ring. As wide as one, so the pill keeps its size while the carousel turns.
            ProviderLogoView(provider: id, size: size, tinted: true).frame(width: PillRingGauge.size)
        case .ring where target == .floatingBall:
            PillRingGauge(
                sessionUsed: snap.sessionPercent,
                weeklyUsed: snap.weeklyPercent,
                showWeekly: config.metricMode == .sessionAndWeekly,
                showRemaining: settings.showRemaining,
                color: Theme.accent(id)
            )
        case .ring:
            MenuBarCircleGauge(
                sessionUsed: snap.sessionPercent,
                showRemaining: settings.showRemaining,
                color: Theme.accent(id),
                size: size
            )
        }
    }

    @ViewBuilder
    private func fixedLabel(_ text: String, font: Font, color: Color) -> some View {
        ZStack(alignment: .leading) {
            Text("5H").font(font).fixedSize().hidden()
            Text("7D").font(font).fixedSize().hidden()
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func fixedPercent(_ used: Double?, font: Font, color: Color) -> some View {
        ZStack(alignment: .trailing) {
            Text("100%")
                .font(font)
                .monospacedDigit()
                .fixedSize()
                .hidden()
            Text(percentString(used))
                .font(font)
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
    }

    var body: some View {
        let singleFont = Font.system(size: 12, weight: .bold, design: .rounded)
        let stackLabelFont = Font.system(size: 9.5, weight: .heavy, design: .rounded)
        let stackValueFont = Font.system(size: 10.5, weight: .bold, design: .rounded)

        HStack(spacing: 6) {
            if activeItems.isEmpty {
                HStack(spacing: 3.5) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    fixedPercent(nil, font: singleFont, color: Theme.ink)
                }
                .padding(.horizontal, 2)
                .frame(height: 22)
            } else {
                ForEach(activeItems, id: \.0) { id, snap in
                    let sessionLabelColor = Theme.menuBarWindowColor(for: id, snap: snap, kind: .session, normalOpacity: 0.82)
                    // Values reflect quota only; the reset-soon hint lives on the 5H/7D label.
                    let sessionValueColor = Theme.menuBarWindowColor(for: id, snap: snap, kind: .session, normalOpacity: 1.0, highlightReset: false)
                    let weeklyLabelColor = Theme.menuBarWindowColor(for: id, snap: snap, kind: .weekly, normalOpacity: 0.72)
                    let weeklyValueColor = Theme.menuBarWindowColor(for: id, snap: snap, kind: .weekly, normalOpacity: 0.92, highlightReset: false)

                    if snap.lines.isEmpty {
                        // Spend-only provider (OpenCode without a budget): a single number, today's local spend.
                        // A hidden copy of the other providers' own layout ("5H 100% / 7D 100%", or the single
                        // "100%" row) reserves exactly their width, so the item is never bigger than theirs.
                        let twoRows = config.metricMode == .sessionAndWeekly
                        HStack(spacing: 3.5) {
                            leadingIndicator(for: id, snap: snap, size: twoRows ? 14 : 13.5)
                            Group {
                                if twoRows {
                                    VStack(alignment: .leading, spacing: -2) {
                                        HStack(spacing: 2) {
                                            fixedLabel("5H", font: stackLabelFont, color: .clear)
                                            fixedPercent(100, font: stackValueFont, color: .clear)
                                        }
                                        HStack(spacing: 2) {
                                            fixedLabel("7D", font: stackLabelFont, color: .clear)
                                            fixedPercent(100, font: stackValueFont, color: .clear)
                                        }
                                    }
                                } else {
                                    fixedPercent(100, font: singleFont, color: .clear)
                                }
                            }
                            .hidden()
                            .overlay {
                                Text(Self.spendText(snap.localSpend?.todayCostUSD ?? 0))
                                    .font(singleFont)
                                    .foregroundStyle(Theme.ink)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        .padding(.horizontal, 2)
                        .frame(height: rowHeight)
                    } else if config.metricMode == .sessionAndWeekly {
                        // Two stacked rows (5h + 7d). ZStack hidden "100%" template guarantees
                        // zero truncation ("...") and 100% identical width for 0%..100%.
                        HStack(spacing: 3.5) {
                            leadingIndicator(for: id, snap: snap, size: 14)
                            VStack(alignment: .leading, spacing: -2) {
                                HStack(spacing: 2) {
                                    fixedLabel("5H", font: stackLabelFont, color: sessionLabelColor)
                                    fixedPercent(snap.sessionPercent, font: stackValueFont, color: sessionValueColor)
                                }
                                HStack(spacing: 2) {
                                    fixedLabel("7D", font: stackLabelFont, color: weeklyLabelColor)
                                    fixedPercent(snap.weeklyPercent, font: stackValueFont, color: weeklyValueColor)
                                }
                            }
                        }
                        .padding(.horizontal, 2)
                        .frame(height: rowHeight)
                    } else {
                        // Single 5h row. ZStack hidden "100%" template guarantees
                        // zero truncation ("72...") and 100% identical width for 0%..100%.
                        HStack(spacing: 3.5) {
                            leadingIndicator(for: id, snap: snap, size: 13.5)
                            // No label in single mode, so the number also carries the reset-soon hint.
                            fixedPercent(snap.sessionPercent, font: singleFont, color: Theme.menuBarWindowColor(for: id, snap: snap, kind: .session))
                        }
                        .padding(.horizontal, 2)
                        .frame(height: rowHeight)
                    }
                }
            }
        }
        .fixedSize()
    }
}
