import SwiftUI

/// Réglage rapide du minuteur de veille, depuis le lecteur.
/// (Le même minuteur est aussi réglable depuis les Réglages.)
struct SleepTimerSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var timer = SleepTimerService.shared
    @State private var customMinutes = ""
    /// Champ de la durée au choix ouvert (« Personnalisé… »).
    @State private var showCustom = false
    @FocusState private var customFocused: Bool

    private let columns = [GridItem(.adaptive(minimum: 90), spacing: 10)]

    /// Durée personnalisée valide (1 min → 10 h).
    private var customValue: Int? {
        guard let m = Int(customMinutes.filter(\.isNumber)), (1...SleepTimerService.maxMinutes).contains(m) else { return nil }
        return m
    }

    /// Chiffres tapés hors des limites : dit sous le champ.
    private var customOutOfRange: Bool {
        !customMinutes.filter(\.isNumber).isEmpty && customValue == nil
    }

    /// Durée au choix en cours (pas une des durées proposées).
    private var customRunning: Bool {
        guard timer.isActive, let m = timer.chosenMinutes else { return false }
        return !SleepTimerService.presets.contains(m)
    }

    /// Une des durées proposées en cours.
    private var presetRunning: Bool { timer.isActive && !customRunning }

    var body: some View {
        VStack(spacing: 0) {

            // ── En-tête ─────────────────────────────────────────────
            HStack(spacing: 8) {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 15)).foregroundColor(.tPurple)
                Text(store.t("sleep_timer"))
                    .font(.system(size: 16, weight: .bold)).foregroundColor(.tText)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                        .foregroundColor(.tMuted).frame(width: 30, height: 30)
                        .background(Color.tSurface).clipShape(Circle())
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color.tCard)
            Divider().background(Color.tBorder)

            // Scrollable : au détent « medium », le clavier numérique de la durée
            // personnalisée recouvrirait sinon le bouton Démarrer.
            ScrollView {
            VStack(spacing: 16) {
                if timer.isActive {
                    VStack(spacing: 4) {
                        Text(store.t("sleep_remaining"))
                            .font(.system(size: 12)).foregroundColor(.tMuted)
                        Text(timer.label)
                            .font(.system(size: 40, weight: .heavy).monospacedDigit())
                            .foregroundColor(.tPurple)
                    }
                    .padding(.top, 8)
                } else {
                    Text(store.t("sleep_timer_sub"))
                        .font(.system(size: 13)).foregroundColor(.tMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                }

                // Durée en cours repérée (celle qui tourne reste visible) ;
                // « Personnalisé… » ouvre le champ de la durée au choix.
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(SleepTimerService.presets, id: \.self) { m in
                        Button {
                            showCustom = false
                            customFocused = false
                            customMinutes = ""
                            timer.start(minutes: m)
                        } label: {
                            choiceLabel(presetLabel(m), on: timer.isActive && timer.chosenMinutes == m)
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        showCustom = true
                        // Le champ n'existe qu'après ce toucher : le clavier
                        // s'ouvre une fois qu'il est là.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { customFocused = true }
                    } label: {
                        choiceLabel(store.t("sleep_custom"), on: customRunning || (showCustom && !presetRunning))
                    }
                    .buttonStyle(.plain)
                }

                // ── Durée personnalisée ─────────────────────────────
                // Gardée dans le champ tant qu'elle tourne. Le pavé numérique
                // de l'iPhone n'a pas de touche Entrée : le bouton lance ; un
                // clavier physique (iPad, Mac) valide aussi par Entrée.
                if showCustom || customRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            TextField(store.t("sleep_custom_ph"), text: $customMinutes)
                                .keyboardType(.numberPad)
                                .focused($customFocused)
                                .submitLabel(.go)
                                .onSubmit { startCustom() }
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.tText)
                                .padding(.horizontal, 12).padding(.vertical, 11)
                                .background(Color.tSurface)
                                .cornerRadius(10)
                                .overlay(RoundedRectangle(cornerRadius: 10)
                                    .stroke(customOutOfRange ? Color.tDanger
                                            : customFocused ? Color.tPrimary : Color.tBorder, lineWidth: 1))

                            Text(store.t("sleep_minutes"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.tMuted)

                            Button(action: startCustom) {
                                Text(store.t("sleep_start"))
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 16).padding(.vertical, 11)
                                    .background(customValue == nil ? Color.tMuted.opacity(0.35) : Color.tPrimary)
                                    .cornerRadius(10)
                            }
                            .disabled(customValue == nil)
                        }
                        if customOutOfRange {
                            Text(store.t("sleep_custom_range")
                                    .replacingOccurrences(of: "{n}", with: "\(SleepTimerService.maxMinutes)"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.tDanger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if timer.isActive {
                    HStack(spacing: 10) {
                        Button { timer.add(minutes: 15) } label: {
                            Text(store.t("sleep_add"))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.tPrimary)
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(Color.tPrimary.opacity(0.15))
                                .cornerRadius(10)
                                .overlay(RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.tPrimary, lineWidth: 1))
                        }
                        Button {
                            timer.cancel()
                            dismiss()
                        } label: {
                            Text(store.t("sleep_cancel"))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.tDanger)
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(Color.tDanger.opacity(0.15))
                                .cornerRadius(10)
                                .overlay(RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.tDanger, lineWidth: 1))
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color.tDark)
        // Rouverte pendant une durée au choix : elle est dans le champ.
        .onAppear { syncCustom(timer.chosenMinutes) }
        // Rallongée (+15 min), finie ou annulée : le champ suit.
        .onChange(of: timer.chosenMinutes) { syncCustom($0) }
    }

    private func startCustom() {
        guard let m = customValue else { return }
        customFocused = false
        customMinutes = "\(m)"
        timer.start(minutes: m)
    }

    /// Champ rempli avec la durée au choix en cours ; vidé pour une durée
    /// proposée (repérée dans la grille). Rien pendant la frappe.
    private func syncCustom(_ minutes: Int?) {
        guard !customFocused, let m = minutes, timer.isActive else { return }
        if SleepTimerService.presets.contains(m) {
            showCustom = false
            customMinutes = ""
        } else {
            showCustom = true
            customMinutes = "\(m)"
        }
    }

    /// Case de la grille, repérée (couleur principale) quand c'est la durée
    /// en cours.
    private func choiceLabel(_ text: String, on: Bool) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .bold))
            .foregroundColor(on ? .tPrimary : .tText)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(on ? Color.tPrimary.opacity(0.15) : Color.tSurface)
            .cornerRadius(10)
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(on ? Color.tPrimary : Color.tBorder, lineWidth: 1))
    }

    private func presetLabel(_ minutes: Int) -> String {
        switch minutes {
        case 60:  return store.t("sleep_hour")
        case 120: return store.t("sleep_2hours")
        default:  return "\(minutes) \(store.t("sleep_minutes"))"
        }
    }
}
