import AppKit
import SwiftUI

@MainActor private struct HistorySettingsView: View {
    @ObservedObject var history: CaptureHistory
    @State private var unlimited: Bool
    @State private var number: String
    @State private var review: HistoryLimitChange?
    @State private var confirming = false
    @State private var problem: String?

    init(history: CaptureHistory) {
        self.history = history
        _unlimited = State(initialValue: history.maximum == nil)
        _number = State(initialValue: String(history.maximum ?? CaptureHistory.defaultMaximum))
    }

    private var proposedMaximum: Int? {
        guard !unlimited, let value = Int(number.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 else {
            return nil
        }
        return value
    }

    private var canApply: Bool {
        if unlimited { return history.maximum != nil }
        guard let proposedMaximum else { return false }
        return proposedMaximum != history.maximum || history.entries.count > proposedMaximum
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color(nsColor: AppPalette.accent))
                    .frame(width: 46, height: 46)
                    .background(Color(nsColor: AppPalette.accentWash), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Réglages de l’historique")
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                    Text("\(quantity(history.entries.count, "capture", "captures")) dans l’historique")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Picker("Conservation des captures", selection: $unlimited) {
                Text("Avec limite").tag(false)
                Text("Illimité").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            LabeledContent("Nombre maximum de captures") {
                TextField("Nombre maximum de captures", text: $number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 94)
                    .disabled(unlimited)
            }
            if !unlimited, proposedMaximum == nil {
                Text("Saisissez un nombre entier supérieur à zéro.")
                    .font(.caption).foregroundStyle(Color(nsColor: .systemRed))
            } else {
                Text(unlimited ? "L’historique conserve toutes les captures." :
                        "Les captures les plus anciennes sont retirées quand la limite est dépassée. Les épingles comptent dans le total.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = problem ?? history.limitNotice {
                Text(notice).font(.caption).foregroundStyle(Color(nsColor: .systemRed))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button("Appliquer", action: requestChange)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: AppPalette.accent))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canApply)
            }
        }
        .padding(22)
        .frame(width: 460)
        .foregroundStyle(Color(nsColor: AppPalette.text))
        .background(Color(nsColor: AppPalette.paper))
        .environment(\.locale, Locale(identifier: "fr_FR"))
        .onChange(of: number) { _, _ in problem = nil }
        .onChange(of: unlimited) { _, _ in problem = nil }
        .alert("Retirer \(quantity(review?.removals.count ?? 0, "capture", "captures")) de l’historique ?",
               isPresented: $confirming, presenting: review) { change in
            Button("Annuler", role: .cancel) { review = nil }
                .keyboardShortcut(.defaultAction)
            Button("Appliquer et retirer", role: .destructive) {
                apply(change)
                review = nil
            }
        } message: { change in
            Text(confirmation(for: change))
        }
    }

    private func requestChange() {
        guard canApply else { return }
        problem = nil
        do {
            let change = try history.planLimit(proposedMaximum)
            if change.removals.isEmpty { apply(change) }
            else {
                review = change
                confirming = true
            }
        } catch { problem = error.localizedDescription }
    }

    private func apply(_ change: HistoryLimitChange) {
        do {
            guard try history.applyLimit(change) else {
                problem = "L’historique a changé. Cliquez à nouveau sur Appliquer pour vérifier le nouveau nombre de retraits."
                return
            }
            if let maximum = change.maximum { number = String(maximum) }
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func confirmation(for change: HistoryLimitChange) -> String {
        let photos = quantity(change.photoCount, "photo", "photos")
        let videos = quantity(change.videoCount, "vidéo", "vidéos")
        var details = "Les captures les plus anciennes seront retirées. Cela concerne \(photos) et \(videos)."
        if change.pinnedCount > 0 {
            details += " Parmi elles, \(quantity(change.pinnedCount, "capture épinglée", "captures épinglées"))."
        }
        details += "\n\nLes photos archivées iront à la corbeille. Les fichiers vidéo seront conservés."
        return details
    }

    private func quantity(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(count.formatted(.number.locale(Locale(identifier: "fr_FR")))) \(count > 1 ? plural : singular)"
    }
}

@MainActor final class HistorySettingsWindow: NSWindowController {
    init(history: CaptureHistory) {
        let host = NSHostingController(rootView: HistorySettingsView(history: history))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "Réglages de l’historique · Katchik"
        window.titleVisibility = .hidden
        window.backgroundColor = AppPalette.paper
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
