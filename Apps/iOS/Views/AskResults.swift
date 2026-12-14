import BoazKit
import SwiftUI

/// Ask's part of the search panel, under the field (`SearchPanel`): the answer in a line, then the tabs and pages it
/// found as cards, open tabs first. A card switches to its tab, or opens its page in a new tab. No chat: asking again
/// replaces both.
///
/// The glyph slot sits in one row for the whole question (CK-246): dots while it works, converging into the sparkles
/// glyph once the answer is in, or the warning triangle after a failure. The answer text is never held back for it.
struct AskResults: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = AskCapsuleClock()

    var body: some View {
        let ask = model.ask
        VStack(alignment: .leading, spacing: 0) {
            if let message = ask.unavailableMessage {
                // Apple Intelligence is off or not ready: the note only, never the working state (CK-246).
                note("exclamationmark.circle", message)
            } else if ask.asked == nil && !ask.isAnswering {
                note("sparkles", "Ask about the tabs and pages on all your devices.")
            } else {
                resultRow(ask)
                ForEach(ask.cards) { card in
                    Button { ask.open(card) } label: { cardRow(card) }
                        .buttonStyle(.plain)
                        .accessibilityValue(card.isTab && card.place == nil ? "Switch to Tab" : "Open Tab")
                }
            }
        }
        .onChange(of: ask.isAnswering) { _, answering in
            if answering {
                clock.configure(available: true, reduceMotion: reduceMotion,
                                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                reduceTransparency: false)
                clock.submit(at: AskCapsuleClock.now)
            } else {
                let outcome: AskCapsuleMotion.Outcome
                if ask.asked == nil {
                    // The question was cancelled (edited, cleared or left) rather than answered.
                    outcome = .cancelled
                } else if ask.error != nil {
                    outcome = .failed
                } else {
                    outcome = ask.answer != nil || !ask.cards.isEmpty ? .answered : .nothing
                }
                clock.resolve(outcome, at: AskCapsuleClock.now)
            }
        }
        .onDisappear { clock.close() }
    }

    private func resultRow(_ ask: PhoneAsk) -> some View {
        row {
            AskGlyphSlot(clock: clock, tint: Theme.brand, size: 17).frame(width: 24)
            if ask.isAnswering {
                Text("Looking through your tabs…").foregroundStyle(Theme.textSecondary)
            } else if let error = ask.error {
                Text(error).font(.footnote).foregroundStyle(Theme.textSecondary)
            } else if let answer = ask.answer {
                Text(answer)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .transition(.opacity.combined(with: .offset(y: clock.answerRise)))
                    .motion(.standard, value: ask.answer)
            }
            Spacer(minLength: 0)
        }
    }

    private func cardRow(_ card: PhoneAsk.Card) -> some View {
        row {
            Monogram(url: card.url, tint: Theme.brand, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.title).lineLimit(1)
                Text([card.host, card.place].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Text(card.reason).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.right.circle").foregroundStyle(Theme.textSecondary)
        }
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        row {
            Image(systemName: symbol).frame(width: 24)
            Text(text).font(.footnote)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.textSecondary)
        .accessibilityElement(children: .combine)
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(.rect)
    }
}
