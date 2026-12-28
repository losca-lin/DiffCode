import Combine
import SwiftUI

/// Where the buttons are that a bubble can point at (`FeatureTip`).
private struct TipButtons: PreferenceKey {
    static let defaultValue: [FeatureTip: Anchor<CGRect>] = [:]
    static func reduce(value: inout [FeatureTip: Anchor<CGRect>], nextValue: () -> [FeatureTip: Anchor<CGRect>]) {
        value.merge(nextValue()) { first, _ in first }
    }
}

extension View {
    /// This is the button of a feature that is pointed out once.
    func pointedOut(as tip: FeatureTip) -> some View {
        anchorPreference(key: TipButtons.self, value: .bounds) { [tip: $0] }
    }

    /// The window its bubbles open in, over all of it but the popups.
    func pointsOutFeatures() -> some View {
        overlayPreferenceValue(TipButtons.self) { TipLayer(buttons: $0) }
    }
}

private struct TipLayer: View {
    let buttons: [FeatureTip: Anchor<CGRect>]
    @Environment(AppStore.self) private var store
    /// The window has the keyboard. By its own word: SwiftUI's `controlActiveState` cannot be tried out in a test.
    @State private var isKey = false

    var body: some View {
        let due = isKey ? store.tipDue(among: buttons.keys) : nil
        let used = FeatureTip.allCases.filter { $0.isUsed(in: store) }
        GeometryReader { proxy in
            if let tip = store.tips.shown, let button = buttons[tip], store.popup == nil, !store.terminals.isMaximized {
                TipBubble(tip: tip, button: proxy[button], room: proxy.size)
                    .id(tip)
                    .transition(.opacity.animation(.easeOut(duration: 0.15)))
            }
        }
        .task(id: due) {
            guard let due else { return }
            let start = ProcessInfo.processInfo.systemUptime
            while true {
                let now = ProcessInfo.processInfo.systemUptime
                let left = FeatureTips.wait(launched: now - store.tips.launch, typed: store.tips.sinceTyping(), there: now - start)
                guard left > 0 else { break }
                do { try await Task.sleep(for: .seconds(left)) } catch { return }
            }
            store.pointOut(due)
        }
        .onChange(of: used, initial: true) { _, used in store.noteUsedTips(used) }
        .onAppear { isKey = store.window?.isKeyWindow == true }
        .onReceive(Self.keyWindowChanges) { _ in isKey = store.window?.isKeyWindow == true }
    }

    private static var keyWindowChanges: some Publisher<Notification, Never> {
        let center = NotificationCenter.default
        return center.publisher(for: NSWindow.didBecomeKeyNotification).merge(with: center.publisher(for: NSWindow.didResignKeyNotification))
    }
}

/// Where a bubble goes: under its button, or over it with no room there, and within the window.
struct TipPlace: Equatable {
    var x: CGFloat
    var isUnder: Bool
    /// The point's place along the bubble.
    var point: CGFloat

    init(button: CGRect, width: CGFloat, height: CGFloat, in room: CGSize, corner: CGFloat) {
        x = min(max(button.midX - width / 2, 8), max(8, room.width - width - 8))
        isUnder = button.maxY + height <= room.height || button.minY < height
        point = min(max(button.midX - x, corner), width - corner)
    }
}

private struct TipBubble: View {
    let tip: FeatureTip
    let button: CGRect
    let room: CGSize
    @Environment(AppStore.self) private var store

    var body: some View {
        let width = UI.s(268), point = UI.s(7)
        let place = TipPlace(button: button, width: width, height: UI.s(150), in: room, corner: UI.s(20))
        let shape = BubbleShape(point: place.point, height: point, isUnder: place.isUnder)
        VStack(alignment: .leading, spacing: UI.s(5)) {
            Text(tip.title).font(.ui(size: 13, weight: .semibold)).foregroundStyle(Color.difText)
            Text(tip.text).font(.ui(size: 12)).foregroundStyle(Color.difText2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: UI.s(8)) {
                Spacer(minLength: 0)
                TipButton(title: L("Got It", "知道了"), isPrimary: false) { store.answerTip(using: false) }
                TipButton(title: L("Try It", "试试"), isPrimary: true) { store.answerTip(using: true) }
            }
            .padding(.top, UI.s(5))
        }
        .padding(.horizontal, UI.s(14))
        .padding(.vertical, UI.s(12))
        .padding(place.isUnder ? .top : .bottom, point)
        .frame(width: width)
        .background(shape.fill(Color.difElevated).shadow(color: .black.opacity(0.28), radius: 12, y: 4))
        .overlay(shape.stroke(Color.difAccent.opacity(0.55), lineWidth: 1))
        .contentShape(shape)
        // What is under it takes no click through it.
        .onTapGesture {}
        .frame(width: room.width, height: room.height, alignment: place.isUnder ? .topLeading : .bottomLeading)
        .offset(x: place.x, y: place.isUnder ? button.maxY + 2 : button.minY - 2 - room.height)
        .accessibilityElement(children: .contain)
    }
}

private struct TipButton: View {
    let title: String
    let isPrimary: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.ui(size: 12, weight: .semibold))
                .foregroundStyle(isPrimary ? Color.difOnAccent : Color.difText)
                .padding(.horizontal, UI.s(12))
                .frame(height: UI.s(24))
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isPrimary ? Color.difAccent.opacity(hovering ? 0.85 : 1) : hovering ? Color.difText.opacity(0.14) : Color.difChip))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A rounded box with a point `height` high at one side, `point` along it.
private struct BubbleShape: Shape {
    var point: CGFloat
    var height: CGFloat
    var isUnder: Bool

    func path(in rect: CGRect) -> Path {
        let box = CGRect(x: rect.minX, y: rect.minY + (isUnder ? height : 0), width: rect.width, height: rect.height - height)
        let edge = isUnder ? box.minY : box.maxY, tip = isUnder ? rect.minY : rect.maxY
        var triangle = Path()
        triangle.move(to: CGPoint(x: rect.minX + point - height * 1.15, y: edge))
        triangle.addLine(to: CGPoint(x: rect.minX + point, y: tip))
        triangle.addLine(to: CGPoint(x: rect.minX + point + height * 1.15, y: edge))
        triangle.closeSubpath()
        return Path(roundedRect: box, cornerRadius: 10, style: .continuous).union(triangle)
    }
}
