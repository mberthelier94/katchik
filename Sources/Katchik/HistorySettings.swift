import AppKit
import SwiftUI

@MainActor private struct HistorySettingsView: View {
    @ObservedObject var history: CaptureHistory
    let showHome: () -> Void
    @State private var unlimited: Bool
    @State private var number: String
    @State private var review: HistoryLimitChange?
    @State private var confirming = false
    @State private var problem: String?

    init(history: CaptureHistory, showHome: @escaping () -> Void) {
        self.history = history
        self.showHome = showHome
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
            if !unlimited {
                LabeledContent("Nombre maximum de captures") {
                    TextField("Nombre maximum de captures", text: $number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 94)
                }
            }
            if !unlimited, proposedMaximum == nil {
                Text("Saisissez un nombre entier supérieur à zéro.")
                    .font(.caption).foregroundStyle(Color(nsColor: .systemRed))
            } else {
                Text(unlimited ? "L’historique conserve toutes les captures." :
                        "Au-delà de la limite, les photos et vidéos les plus anciennes vont à la corbeille. Les épingles comptent dans le total.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = problem ?? history.limitNotice {
                Text(notice).font(.caption).foregroundStyle(Color(nsColor: .systemRed))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                HomeButton(action: showHome)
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
        .alert("Placer \(quantity(review?.removals.count ?? 0, "capture", "captures")) dans la corbeille ?",
               isPresented: $confirming, presenting: review) { change in
            Button("Annuler", role: .cancel) { review = nil }
                .keyboardShortcut(.defaultAction)
            Button("Placer dans la corbeille", role: .destructive) {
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
                problem = "L’historique a changé. Cliquez à nouveau sur Appliquer pour vérifier les captures concernées."
                return
            }
            if let maximum = change.maximum { number = String(maximum) }
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func confirmation(for change: HistoryLimitChange) -> String {
        var media: [String] = []
        if change.photoCount > 0 { media.append(quantity(change.photoCount, "photo", "photos")) }
        if change.videoCount > 0 { media.append(quantity(change.videoCount, "vidéo", "vidéos")) }
        var details = "Katchik placera \(media.joined(separator: " et ")) dans la corbeille du Mac, en commençant par les plus anciennes."
        if change.videoCount > 0 {
            details += change.videoCount == 1 ? " Le fichier vidéo lui-même sera déplacé." : " Les fichiers vidéo eux-mêmes seront déplacés."
        }
        if change.pinnedCount > 0 {
            details += "\n\nCela inclut \(quantity(change.pinnedCount, "capture épinglée", "captures épinglées"))."
        }
        return details
    }

    private func quantity(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(count.formatted(.number.locale(Locale(identifier: "fr_FR")))) \(count > 1 ? plural : singular)"
    }
}

@MainActor final class HistorySettingsWindow: NSWindowController {
    init(history: CaptureHistory, showHome: @escaping () -> Void) {
        let host = NSHostingController(rootView: HistorySettingsView(history: history, showHome: showHome))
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
