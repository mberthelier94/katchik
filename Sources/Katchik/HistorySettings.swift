import AppKit
import SwiftUI

@MainActor struct HistorySettingsView: View {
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
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Historique", symbol: "clock.arrow.circlepath",
                                  detail: quantity(history.entries.count, "capture", "captures"))
            HStack {
                Text("Conservation des captures")
                Spacer()
                Picker("Conservation des captures", selection: $unlimited) {
                    Text("Avec limite").tag(false)
                    Text("Illimité").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 172)
            }
            if !unlimited {
                HStack {
                    Text("Nombre maximum de captures")
                    Spacer()
                    TextField("Nombre maximum de captures", text: $number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 94)
                        .onSubmit(requestChange)
                }
            }
            HStack(alignment: .center, spacing: 14) {
                if !unlimited, proposedMaximum == nil {
                    Text("Saisissez un nombre entier supérieur à zéro.")
                        .font(.caption).foregroundStyle(Color(nsColor: .systemRed))
                } else {
                    Text(unlimited ? "L’historique conserve toutes les captures." :
                            "Au-delà de la limite, les photos et vidéos les plus anciennes vont à la corbeille. Les épingles comptent dans le total.")
                        .font(.caption).foregroundStyle(Color(nsColor: AppPalette.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Appliquer la limite", action: requestChange)
                    .disabled(!canApply)
            }
            if let notice = problem ?? history.limitNotice {
                Text(notice).font(.caption).foregroundStyle(Color(nsColor: .systemRed))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle("Demander confirmation quand je supprime une capture", isOn: $history.confirmsManualDeletion)
                .toggleStyle(.checkbox)
        }
        .onAppear {
            do { try history.load() }
            catch { problem = error.localizedDescription }
        }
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
                problem = "L’historique a changé. Cliquez à nouveau sur « Appliquer la limite » pour vérifier les captures concernées."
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
