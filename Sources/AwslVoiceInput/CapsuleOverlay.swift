import AppKit
import SwiftUI

enum CapsulePhase: Equatable {
    case idle
    case listening
    case refining
    case message
}

@MainActor
final class CapsuleViewModel: ObservableObject {
    @Published var text: String = ""
    @Published var phase: CapsulePhase = .idle
    @Published var levels: [CGFloat] = Array(repeating: 0, count: 5)

    static let barWeights: [CGFloat] = [0.5, 0.8, 1.0, 0.75, 0.55]
    private static let attack: CGFloat = 0.40
    private static let release: CGFloat = 0.15

    func ingest(rms: Float) {
        let clamped = min(1.0, max(0.0, CGFloat(rms) * 6.5))
        var next = levels
        for index in 0..<next.count {
            let weight = Self.barWeights[index]
            let jitter = CGFloat.random(in: -0.04...0.04)
            let target = max(0.05, min(1.0, clamped * weight + jitter))
            let coefficient: CGFloat = target > next[index] ? Self.attack : Self.release
            next[index] = next[index] + (target - next[index]) * coefficient
        }
        levels = next
    }

    func reset() {
        levels = Array(repeating: 0, count: 5)
        text = ""
        phase = .idle
    }
}

struct CapsuleView: View {
    @ObservedObject var viewModel: CapsuleViewModel

    var body: some View {
        HStack(spacing: 12) {
            WaveformView(levels: viewModel.levels)
                .frame(width: 44, height: 32)

            textLabel
                .padding(.trailing, 4)
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .frame(minWidth: 220, maxWidth: 620)
        .fixedSize(horizontal: true, vertical: false)
        .background(
            VisualEffectBackground()
                .clipShape(Capsule(style: .continuous))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
        .animation(.spring(response: 0.35, dampingFraction: 0.78), value: viewModel.phase)
        .animation(.easeOut(duration: 0.25), value: viewModel.text)
    }

    @ViewBuilder
    private var textLabel: some View {
        switch viewModel.phase {
        case .idle:
            EmptyView()
        case .listening:
            Text(viewModel.text.isEmpty ? "聆听中…" : previewText)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(viewModel.text.isEmpty ? Color.white.opacity(0.55) : Color.white)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(minWidth: 140, idealWidth: 200, maxWidth: 540, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
        case .refining:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .progressViewStyle(.circular)
                    .tint(.white)
                Text("润色中…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white)
            }
            .frame(minWidth: 140, alignment: .leading)
        case .message:
            Text(viewModel.text)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .frame(minWidth: 140, idealWidth: 220, maxWidth: 540, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var previewText: String {
        let text = viewModel.text
        let limit = 42
        if text.count <= limit { return text }
        return "..." + text.suffix(limit)
    }
}

private struct WaveformView: View {
    let levels: [CGFloat]

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 4) {
                ForEach(0..<levels.count, id: \.self) { index in
                    Capsule(style: .continuous)
                        .fill(barGradient)
                        .frame(width: 4, height: max(3, levels[index] * geo.size.height))
                        .animation(.easeOut(duration: 0.08), value: levels[index])
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    private var barGradient: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.95), Color.white.opacity(0.6)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class CapsuleOverlay {
    let viewModel = CapsuleViewModel()
    private lazy var panel: PassivePanel = makePanel()

    func showListening() {
        viewModel.phase = .listening
        viewModel.text = ""
        position()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 1
        }
    }

    func updateText(_ text: String) {
        viewModel.text = text
    }

    func showRefining() {
        viewModel.phase = .refining
    }

    func showMessage(_ text: String) {
        viewModel.phase = .message
        viewModel.text = text
        position()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func showMessage(_ text: String, dismissAfter delay: TimeInterval) {
        showMessage(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.dismiss()
        }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panel.orderOut(nil)
                self.viewModel.reset()
                self.panel.alphaValue = 1
            }
        }
    }

    private func makePanel() -> PassivePanel {
        let panel = PassivePanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 56),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false

        let host = NSHostingView(rootView: CapsuleView(viewModel: viewModel))
        host.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = host
        panel.setAccessibilityElement(false)
        return panel
    }

    private func position() {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame

        if let host = panel.contentView {
            let fitting = host.fittingSize
            let width = max(260, min(640, fitting.width))
            panel.setContentSize(NSSize(width: width, height: 56))
        }

        let frame = panel.frame
        panel.setFrameOrigin(
            NSPoint(
                x: visible.midX - frame.width / 2,
                y: visible.minY + 32
            )
        )
    }
}
