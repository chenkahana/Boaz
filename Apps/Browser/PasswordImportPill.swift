import BoazKit
import SwiftUI
import UniformTypeIdentifiers

enum PasswordImportPhase: Equatable {
    case idle
    case reading
    case saving(PasswordImportBatch.Progress)
    case finishing
    case result(PasswordImportBatch.Result)

    var busy: Bool {
        switch self {
        case .reading, .saving, .finishing: true
        case .idle, .result: false
        }
    }

    var canCancel: Bool {
        switch self {
        case .reading, .saving: true
        default: false
        }
    }

    var imported: Bool {
        if case .result(.completed(let progress)) = self { return progress.changed > 0 }
        return false
    }
}

struct PasswordImportPill: View {
    let phase: PasswordImportPhase
    let fileName: String?
    let choose: () -> Void
    let dropFile: (URL) -> Bool
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targeted = false
    @State private var sparksVisible = false
    @State private var sparksDrifted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let fraction, phase.busy {
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 8) {
                dropSurface
                if phase.canCancel {
                    Button("Cancel", action: cancel)
                        .buttonStyle(.plain)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 44)
                        .accessibilityHint("Stops after the current password. Saved changes are kept.")
                }
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .sensoryFeedback(.selection, trigger: targeted) { _, enters in enters }
        .sensoryFeedback(.success, trigger: phase.imported) { _, imported in imported }
        .task(id: phase.imported) {
            sparksVisible = false
            sparksDrifted = false
            guard phase.imported, !reduceMotion else { return }
            sparksVisible = true
            await Task.yield()
            withAnimation(Motion.standard.animation(reduceMotion: false)) { sparksDrifted = true }
            try? await Task.sleep(for: .milliseconds(240))
            sparksVisible = false
        }
    }

    @ViewBuilder private var dropSurface: some View {
        #if os(macOS)
        pill.dropDestination(for: URL.self) { urls, _ in
            guard !phase.busy, urls.count == 1, let url = urls.first, url.isFileURL else { return false }
            return dropFile(url)
        } isTargeted: { targeted = $0 && !phase.busy }
        #else
        pill
        #endif
    }

    private var pill: some View {
        Button(action: choose) {
            HStack(spacing: 0) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .background(phase == .finishing ? .clear : .primary.opacity(0.06))
                if phase != .finishing {
                    HStack(spacing: 6) {
                        Text(title).font(.callout.weight(.medium)).lineLimit(2)
                        if phase.busy {
                            Text("CSV").font(.caption2.weight(.semibold))
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .background(.primary.opacity(0.075), in: .capsule)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.leading, 9).padding(.trailing, 14)
                    .frame(minHeight: 44)
                }
            }
            .frame(maxWidth: reduceMotion ? .infinity : nil, alignment: .leading)
            .contentTransition(.opacity)
            .background {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.regularMaterial)
                    if targeted { Rectangle().fill(.green.opacity(0.13)) }
                    GeometryReader { proxy in
                        Rectangle().fill(Color.green.opacity(phase.imported || phase == .finishing ? 0.32 : 0.17))
                            .frame(width: proxy.size.width * (fraction ?? 0))
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .clipShape(.capsule)
            .overlay {
                Capsule().strokeBorder(targeted ? Color.green : Color.primary.opacity(0.14),
                                       style: StrokeStyle(lineWidth: 1, dash: targeted ? [4, 3] : []))
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.09), radius: 5, y: 2)
            #if os(macOS)
            .overlay(alignment: .trailing) {
                if !reduceMotion && (targeted || phase == .reading) {
                    Image(systemName: "document.fill")
                        .font(.caption.weight(.medium))
                        .frame(width: 24, height: 29)
                        .background(.regularMaterial, in: .rect(cornerRadius: 5))
                        .rotationEffect(.degrees(targeted ? -6 : 0))
                        .scaleEffect(phase == .reading ? 0.3 : 1)
                        .offset(x: targeted ? 15 : -10, y: targeted ? -5 : 0)
                        .transition(.scale(scale: 0.3, anchor: .leading))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            #endif
            .overlay(alignment: .topTrailing) {
                if sparksVisible && !reduceMotion {
                    ForEach(0..<2) { spark in
                        Circle().fill(.green).frame(width: 3, height: 3)
                            .offset(x: sparksDrifted ? CGFloat(5 + spark * 7) : -3,
                                    y: sparksDrifted ? CGFloat(-10 - spark * 4) : 1)
                            .opacity(sparksDrifted ? 0 : 0.8)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(phase.busy)
        .accessibilityLabel(title)
        .accessibilityValue(phase.busy ? (fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Reading file") : "")
        .accessibilityHint(phase.busy ? "" : "Opens the file picker")
        .animation(Motion.standard.animation(reduceMotion: reduceMotion), value: title)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: fraction)
    }

    private var fraction: Double? {
        if phase.imported || phase == .finishing { return 1 }
        if case .saving(let progress) = phase, progress.total > 0 { return progress.fraction }
        return nil
    }

    private var icon: String {
        if phase.imported { return "checkmark" }
        if case .result(.writeFailed) = phase { return "exclamationmark" }
        if case .result(.unreadableFile) = phase { return "exclamationmark" }
        return phase == .finishing ? "tray.and.arrow.down.fill"
            : phase.busy ? "doc.badge.arrow.up" : "tray.and.arrow.down"
    }

    private var title: String {
        if targeted && !phase.busy { return "Release to import" }
        switch phase {
        case .idle:
            #if os(macOS)
            return "Drop a password CSV or choose a file"
            #else
            return "Choose Password CSV"
            #endif
        case .reading: return "Reading password CSV"
        case .saving: return fileName ?? "Importing passwords"
        case .finishing: return "Import complete"
        case .result(.completed(let progress)):
            return progress.changed > 0 ? "Imported" : "No passwords imported"
        case .result(.cancelled): return "Import cancelled"
        case .result(.writeFailed), .result(.unreadableFile): return "Couldn’t import"
        }
    }

    private var detail: String? {
        switch phase {
        case .result(.completed(let p)):
            let skipped = p.skipped == 0 ? ""
                : String(inflecting: " ^[\(p.skipped) row](inflect: true) without a website password skipped.")
            if p.total == 0 { return "The file contains no website passwords." + skipped }
            if p.changed == 0 { return "Boaz already has these passwords." + skipped }
            return String(inflecting: "^[\(p.changed) password](inflect: true) imported.")
                + (p.updated > 0 ? " \(p.updated) updated." : "") + skipped
        case .result(.cancelled(let p)):
            return p.changed == 0 ? nil : String(inflecting: "^[\(p.changed) password](inflect: true) already saved.")
        case .result(.writeFailed(let p)):
            return p.changed == 0 ? "Boaz couldn’t save the passwords to Keychain."
                : String(inflecting: "^[\(p.changed) password](inflect: true) saved before Keychain returned an error.")
        case .result(.unreadableFile): return "Choose a readable CSV exported from a browser or the Passwords app."
        default: return nil
        }
    }
}
