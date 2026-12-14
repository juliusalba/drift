import SwiftUI
import AppKit
import ImageIO

// The Drift Session window's parts, redesigned (#10, approved 15 Dec 2026 on the design canvas
// https://claude.ai/artifact/DUTAHQE9cAQvnM9QVWB1wN, second pass). A light grey window holds white
// cards with soft layered shadows; the middle is a solid dark stage with the app in a device frame.
// The steps card follows affectUI's Agent Trail. These views take plain data and actions;
// DriftSessionView maps the session onto them.

enum W2 {
    static let tray = Color(hex: 0xF2F2F4)
    static let card = Color.white
    static let ink = Color(hex: 0x16171A)
    static let text = Color(hex: 0x4B5160)
    static let muted = Color(hex: 0x6E7482)
    static let faint = Color(hex: 0x9EA3AD)
    static let line = Color(hex: 0xE6E7EB)
    static let divider = Color(hex: 0xEEEFF2)
    static let accent = Color(hex: 0x1677F2)
    static let wash = Color(hex: 0xE4F0FF)
    static let amber = Color(hex: 0xB45F06)
    static let amberFill = Color(hex: 0xF5A524)
    static let amberWash = Color(hex: 0xFFF1DE)
    static let red = Color(hex: 0xD93B30)
    static let redWash = Color(hex: 0xFDECEA)
    static let green = Color(hex: 0x16A34A)
    static let stage = Color(hex: 0x15161A)
    static let stageText = Color(hex: 0xA2A6B0)
    static let selected = Color(hex: 0xF6F9FF)
    static let soft = Color(hex: 0xF7F8FA)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

// MARK: - Surfaces

/// A white card with a hairline edge and a soft lift, on the grey tray.
struct W2Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W2.card)
                .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.08), radius: 16, y: 10))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.black.opacity(0.06), lineWidth: 1))
    }
}

struct W2CardHeader: View {
    let title: String
    var trailing: String?
    var badge: String?
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(W2.ink)
            Spacer(minLength: 8)
            if let badge {
                HStack(spacing: 5) {
                    Image(systemName: "sparkle").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(hex: 0xD97757))
                    Text(badge).font(.system(size: 11.5)).foregroundStyle(W2.text)
                }
                .padding(.horizontal, 7).frame(height: 22)
                .background(W2.tray, in: RoundedRectangle(cornerRadius: 6))
            }
            if let trailing {
                Text(trailing).font(.system(size: 13)).monospacedDigit().foregroundStyle(W2.faint)
            }
        }
        .padding(.horizontal, 16).frame(height: 44)
        .overlay(alignment: .bottom) { Rectangle().fill(W2.divider).frame(height: 1) }
    }
}

/// White button with an edge, or the dark main action.
struct W2ButtonStyle: ButtonStyle {
    var dark = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(dark ? .white : W2.ink)
            .padding(.horizontal, 12).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(dark ? W2.ink : W2.card)
                .shadow(color: .black.opacity(dark ? 0.18 : 0.05), radius: 1, y: 1))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.black.opacity(dark ? 0 : 0.08), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

struct W2Pill: View {
    enum Kind { case running, done, warn, fail, idle }
    let kind: Kind
    let text: String
    var body: some View {
        HStack(spacing: 7) {
            switch kind {
            case .running: ProgressView().controlSize(.mini)
            default: Circle().fill(dot).frame(width: 7, height: 7)
            }
            Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
        }
        .padding(.leading, 9).padding(.trailing, 11).frame(height: 28)
        .background(Capsule().fill(W2.card))
        .overlay(Capsule().strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
    }
    private var color: Color {
        switch kind { case .running: W2.accent; case .done: W2.green; case .warn: W2.amber; case .fail: W2.red; case .idle: W2.muted }
    }
    private var dot: Color {
        switch kind { case .warn: W2.amberFill; default: color }
    }
}

struct W2Chip: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(W2.faint)
            Text(text).font(.system(size: 12)).foregroundStyle(W2.text).lineLimit(1)
        }
        .padding(.horizontal, 9).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7).fill(W2.card))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.black.opacity(0.07), lineWidth: 1))
    }
}

// MARK: - Steps (after affectUI's Agent Trail)

struct TrailStep: Identifiable {
    enum State { case done, running, todo, failed, warn }
    let id: String
    let title: String
    let state: State
    var time: String?
    var status: String?
    var subs: [TrailSub] = []
}

struct TrailSub: Identifiable {
    enum State { case done, current, next }
    let id: String
    let title: String
    var detail: String?
    var state: State = .done
}

struct TrailCard: View {
    let steps: [TrailStep]
    let model: String
    let footer: String

    private var doneCount: Int { steps.filter { $0.state == .done || $0.state == .warn }.count }

    var body: some View {
        W2Card {
            W2CardHeader(title: "Design check", trailing: "\(doneCount)/\(max(steps.count, 1))", badge: model)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if steps.isEmpty {
                        Text("Steps appear here as Drift works.")
                            .font(.system(size: 12.5)).foregroundStyle(W2.muted).padding(16)
                    }
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                        row(step, first: i == 0, last: i == steps.count - 1, next: i + 1 < steps.count ? steps[i + 1] : nil)
                        if step.state == .running, !step.subs.isEmpty { subs(step.subs, hasNext: i + 1 < steps.count) }
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 8)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Image(systemName: "clock").font(.system(size: 11)).foregroundStyle(W2.faint)
                Text(footer).font(.system(size: 12)).foregroundStyle(W2.muted).lineLimit(2)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(W2.divider).frame(height: 1) }
        }
    }

    private func row(_ s: TrailStep, first: Bool, last: Bool, next: TrailStep?) -> some View {
        let walked = s.state == .done || s.state == .warn
        return HStack(spacing: 12) {
            marker(s.state)
            Text(s.title)
                .font(.system(size: 13, weight: s.state == .running || s.state == .failed ? .semibold : .regular))
                .foregroundStyle(s.state == .todo ? W2.faint : (s.state == .running || s.state == .failed ? W2.ink : W2.text))
                .lineLimit(1)
            Spacer(minLength: 6)
            if let status = s.status {
                Text(status).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(s.state == .failed ? W2.red : (s.state == .warn ? W2.amber : W2.accent)).lineLimit(1)
            }
            if let t = s.time {
                Text(t).font(.system(size: 12)).monospacedDigit().foregroundStyle(W2.faint)
            }
        }
        .padding(.horizontal, 8).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8).fill(s.state == .running || s.state == .failed ? W2.soft : .clear))
        .background(alignment: .leading) {
            // The trail through the marker: half above, half below, blue where Drift has walked.
            VStack(spacing: 0) {
                Rectangle().fill(first ? .clear : (walked || s.state == .running ? W2.accent : W2.line)).frame(width: 1.5)
                Spacer().frame(height: 16)
                Rectangle().fill(last || (s.state == .running && !s.subs.isEmpty) ? .clear : (walked && next.map { $0.state != .todo } == true ? W2.accent : W2.line)).frame(width: 1.5)
            }
            .padding(.leading, 16.25)
        }
    }

    private func subs(_ subs: [TrailSub], hasNext: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(subs) { sub in
                HStack(spacing: 10) {
                    Circle()
                        .fill(sub.state == .next ? W2.card : (sub.state == .current ? W2.accent : W2.faint))
                        .overlay(Circle().strokeBorder(sub.state == .next ? W2.faint : .clear, lineWidth: 1))
                        .frame(width: 5, height: 5)
                        .background(Circle().fill(sub.state == .current ? W2.wash : .clear).frame(width: 11, height: 11))
                        .frame(width: 11)
                    Text(sub.title).font(.system(size: 12.5))
                        .foregroundStyle(sub.state == .current ? W2.ink : (sub.state == .next ? W2.faint : W2.muted))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let d = sub.detail {
                        Text(d).font(.system(size: 11, design: .monospaced)).foregroundStyle(W2.faint).lineLimit(1)
                    }
                }
                .frame(height: 25)
            }
        }
        .padding(.leading, 16).padding(.trailing, 8)
        .overlay(alignment: .leading) { Rectangle().fill(W2.line).frame(width: 1.5).padding(.vertical, 6) }
        .padding(.leading, 30).padding(.vertical, 2)
        .background(alignment: .leading) {
            Rectangle().fill(hasNext ? W2.line : .clear).frame(width: 1.5).padding(.leading, 24.25)
        }
    }

    @ViewBuilder private func marker(_ state: TrailStep.State) -> some View {
        ZStack {
            switch state {
            case .done:
                Circle().fill(W2.wash)
                Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(W2.accent)
            case .warn:
                Circle().fill(W2.amberWash)
                Image(systemName: "exclamationmark").font(.system(size: 8, weight: .bold)).foregroundStyle(W2.amber)
            case .failed:
                Circle().fill(W2.redWash)
                Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(W2.red)
            case .running:
                Circle().fill(W2.card)
                ProgressView().controlSize(.mini).scaleEffect(0.8)
            case .todo:
                Circle().fill(W2.card)
                Circle().strokeBorder(W2.line, lineWidth: 1.5)
            }
        }
        .frame(width: 16, height: 16)
    }
}

// MARK: - Stage

struct ShotItem: Identifiable {
    enum Result { case ok, issue, fail, pending }
    let id: String
    let path: String
    let label: String
    var result: Result = .ok
    var current = false
}

/// Thumbnails decoded small and cached: capture PNGs are 1206×2622, and the strip is redrawn often.
enum ShotCache {
    private static var cache: [String: NSImage] = [:]
    static func thumb(_ path: String, maxPixel: Int = 220) -> NSImage? {
        if let hit = cache[path] { return hit }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        if cache.count > 200 { cache.removeAll() }
        cache[path] = img
        return img
    }
}

struct StageCard<Content: View>: View {
    let title: String
    var trailing: String?
    var live = false
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 6) {
                    if live {
                        Circle().fill(Color(hex: 0x3DDC84)).frame(width: 7, height: 7)
                            .background(Circle().fill(Color(hex: 0x3DDC84).opacity(0.18)).frame(width: 13, height: 13))
                    }
                    Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(hex: 0xF1F2F4))
                }
                Spacer()
                if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(W2.stageText).lineLimit(1) }
            }
            .padding(.horizontal, 16).padding(.top, 13)
            content
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        // The shadow sits on the shape: on the container SwiftUI shadows every view on the stage.
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W2.stage)
            .shadow(color: .black.opacity(0.25), radius: 16, y: 10))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }
}

/// A capture in Apple's iPhone frame when it is phone-shaped, else in a plain rounded frame.
struct DeviceShot: View {
    let image: NSImage
    var height: CGFloat = 440

    var body: some View {
        let s = image.size
        let phone = s.width > 0 && s.height / s.width > 1.8
        if phone, let frame = NSImage(named: "IPhoneFrame") {
            // The frame is 1350×2760 with the screen at x 72, y 69, 1206×2622.
            let scale = height / 2760
            let w = 1350 * scale
            ZStack(alignment: .topLeading) {
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: 1206 * scale, height: 2622 * scale)
                    .clipShape(RoundedRectangle(cornerRadius: 170 * scale, style: .continuous))
                    .offset(x: 72 * scale, y: 69 * scale)
                Image(nsImage: frame).resizable().frame(width: w, height: height)
            }
            .frame(width: w, height: height)
            .compositingGroup()
            .shadow(color: .black.opacity(0.55), radius: 22, y: 18)
        } else {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                .frame(maxWidth: 600, maxHeight: height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 22, y: 16)
        }
    }
}

struct ShotStrip: View {
    let items: [ShotItem]
    var body: some View {
        // Scrolls inside the stage: wide web captures made the strip wider than the stage and
        // pushed the whole row past the window edges.
        ScrollView(.horizontal, showsIndicators: false) { strip }
            .frame(minWidth: 0, maxWidth: .infinity)
            .defaultScrollAnchor(.trailing)
    }

    private var strip: some View {
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(items) { item in
                VStack(spacing: 5) {
                    ZStack(alignment: .topTrailing) {
                        let img = ShotCache.thumb(item.path)
                        let wide = (img?.size.width ?? 0) > (img?.size.height ?? 1)
                        Group {
                            if let img {
                                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                            } else {
                                Color.white.opacity(0.06)
                            }
                        }
                        .frame(width: wide ? 96 : 46, height: wide ? 60 : 100, alignment: .top)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(item.current ? Color(hex: 0xF1F2F4) : Color.white.opacity(0.08), lineWidth: item.current ? 2 : 1))
                        .opacity(item.result == .pending ? 0.35 : 1)
                        badge(item.result).offset(x: 5, y: -5)
                    }
                    Text(item.label).font(.system(size: 10.5))
                        .foregroundStyle(item.current ? Color(hex: 0xF1F2F4) : Color(hex: 0x8E93A0))
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 96)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
    }

    @ViewBuilder private func badge(_ r: ShotItem.Result) -> some View {
        switch r {
        case .ok: dot(W2.green, "checkmark")
        case .issue: dot(W2.amberFill, "exclamationmark")
        case .fail: dot(W2.red, "exclamationmark")
        case .pending: EmptyView()
        }
    }
    private func dot(_ c: Color, _ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 7, weight: .heavy)).foregroundStyle(.white)
            .frame(width: 16, height: 16).background(Circle().fill(c))
            .overlay(Circle().strokeBorder(W2.stage, lineWidth: 2))
    }
}

/// A white note over the stage that says what is wrong with the element on screen.
struct StageCallout: View {
    let kind: String
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 11, weight: .semibold))
                Text(kind).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(W2.amber)
            Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(W2.ink).lineLimit(2)
            Text(detail).font(.system(size: 12)).foregroundStyle(W2.text).lineLimit(3)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 210, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(W2.card).shadow(color: .black.opacity(0.45), radius: 14, y: 10))
    }
}

// MARK: - Findings

struct Finding: Identifiable {
    enum Severity { case high, medium }
    let id: String
    let severity: Severity
    let title: String
    let detail: String
    var location: String?
}

struct FindingsCard<Footer: View>: View {
    let title: String
    let findings: [Finding]
    let emptyText: String
    @Binding var selected: String?
    @ViewBuilder var footer: Footer

    var body: some View {
        W2Card {
            W2CardHeader(title: title, trailing: "\(findings.count)")
            ScrollView {
                VStack(spacing: 0) {
                    if findings.isEmpty {
                        Text(emptyText).font(.system(size: 12.5)).foregroundStyle(W2.muted)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    }
                    ForEach(findings) { f in
                        Button { selected = f.id } label: { row(f) }
                            .buttonStyle(.plain)
                    }
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) { footer }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(W2.divider).frame(height: 1) }
        }
    }

    private func row(_ f: Finding) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: f.severity == .high ? "exclamationmark" : "minus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(f.severity == .high ? W2.red : W2.amber)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7).fill(f.severity == .high ? W2.redWash : W2.amberWash))
            VStack(alignment: .leading, spacing: 2) {
                Text(f.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(W2.ink).lineLimit(2)
                if !f.detail.isEmpty {
                    Text(f.detail).font(.system(size: 12.5)).foregroundStyle(W2.text).lineLimit(3)
                }
                if let loc = f.location {
                    HStack(spacing: 5) {
                        Image(systemName: "doc").font(.system(size: 9)).foregroundStyle(W2.faint)
                        Text(loc).font(.system(size: 11, design: .monospaced)).foregroundStyle(W2.text).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 7).frame(height: 21)
                    .background(RoundedRectangle(cornerRadius: 6).fill(W2.tray))
                    .padding(.top, 5)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected == f.id ? W2.selected : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(W2.divider).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

// MARK: - Failure and setup cards on the stage

struct StageNoticeCard<Actions: View>: View {
    let title: String
    let message: String
    var raw: String?
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 11, weight: .semibold))
                Text("Needs you").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color(hex: 0x2B1A00))
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(W2.amberFill).shadow(color: W2.amberFill.opacity(0.35), radius: 8, y: 4))
            .zIndex(1)
            .padding(.bottom, -14)
            VStack(spacing: 8) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(W2.ink)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Text(.init(message)).font(.system(size: 13)).foregroundStyle(W2.text)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) { actions }.padding(.top, 10)
                if let raw, !raw.isEmpty {
                    Text(raw).font(.system(size: 11, design: .monospaced)).foregroundStyle(W2.text)
                        .lineLimit(4).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(W2.soft))
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 28).padding(.top, 30).padding(.bottom, 22)
            // Shadow on the shape only: on the container SwiftUI shadows every row inside it.
            .background(RoundedRectangle(cornerRadius: 16).fill(W2.card).shadow(color: .black.opacity(0.5), radius: 24, y: 16))
        }
        .frame(maxWidth: 500)
    }
}

/// One choice in a notice card: a dark row for the main way forward, a white row for the other.
struct NoticeChoice: View {
    let title: String
    var detail: String?
    var icon = "arrow.right"
    var primary = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(primary ? .white : W2.muted)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(primary ? Color(hex: 0x2A2C33) : W2.tray))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(primary ? Color(hex: 0xA2A6B0) : W2.muted) }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(primary ? .white : W2.faint)
            }
            .foregroundStyle(primary ? .white : W2.ink)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 12).fill(primary ? W2.ink : W2.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(primary ? 0 : 0.09), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
