import SwiftUI

/// Hook settings: a listener toggle per tool, plus installing and uninstalling the hooks themselves.
/// The toggles are a soft mute (a compromise approach) and do not touch the hook files. When off, EventRouter silently drops events,
/// and SceneRouter immediately clears that tool's bubbles that have no pending decision; bubbles still holding
/// permission/askUser stay until the user decides. See preferences.md §3 / §6.1 / §11.6.
struct HooksTab: View {
    @ObservedObject var setup: HookSetup
    @ObservedObject var configStore: ConfigStore
    @State private var doctorReport: String = ""

    var body: some View {
        PreferencesPaneScaffold("Hooks") {
            ForEach(AITool.recognized, id: \.self) { tool in
                HookToggleRow(
                    tool: tool,
                    isOn: Binding(
                        get: { configStore.current.listeners[tool] },
                        set: { v in configStore.update { $0.listeners[tool] = v } }
                    )
                )
            }

            HookSetupBlock(setup: setup, isEnabled: configStore.current.hooksEnabled)

            if let failure = setup.failure {
                HookFailureBlock(failure: failure)
            }

            DoctorBlock(installer: setup.installer, report: $doctorReport)
        }
    }
}

private struct HookToggleRow: View {
    let tool: AITool
    @Binding var isOn: Bool

    var body: some View {
        PixelCard(tool.displayName.uppercased(), accent: PixelPalette.sky, titleTint: PixelPalette.sky) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isOn ? "Listening on" : "Listening off")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOn ? PixelPalette.mint : .secondary)
                    Text(isOn
                         ? "Hopet reacts to this terminal's hooks."
                         : "Events are ignored; idle bubbles cleared, pending ones drain.")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                PixelToggle(isOn: $isOn, tint: PixelPalette.mint)
            }
        }
    }
}

private struct HookSetupBlock: View {
    let setup: HookSetup
    let isEnabled: Bool
    @State private var confirmsUninstall = false

    var body: some View {
        PixelCard("CLAUDE HOOKS", titleTint: PixelPalette.lemon) {
            HStack(alignment: .center, spacing: 12) {
                Text(isEnabled
                     ? "Hopet keeps its hooks in the Claude settings file up to date at launch."
                     : "Uninstalled. Hopet leaves the Claude settings file alone until you install the hooks again.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                if isEnabled {
                    Button("Uninstall…") { confirmsUninstall = true }
                        .buttonStyle(PixelButtonStyle(tint: PixelPalette.candyPink, prominent: false))
                } else {
                    Button("Install") { setup.install() }
                        .buttonStyle(PixelButtonStyle(tint: PixelPalette.mint, prominent: true))
                }
            }
        }
        .alert(isPresented: $confirmsUninstall) {
            Alert(
                title: Text("Uninstall Hopet's hooks?"),
                message: Text("Only Hopet's hooks are removed from \(setup.installer.settingsPath), "
                              + "after a backup. Claude sessions already running may need a restart "
                              + "to pick up the change."),
                primaryButton: .destructive(Text("Uninstall")) { setup.uninstall() },
                secondaryButton: .cancel()
            )
        }
    }
}

private struct HookFailureBlock: View {
    let failure: HookSetup.Failure

    private var title: String {
        switch failure.action {
        case .install:   return "HOOKS NOT INSTALLED"
        case .uninstall: return "HOOKS NOT UNINSTALLED"
        }
    }

    var body: some View {
        PixelCard(title, accent: PixelPalette.candyPink, titleTint: PixelPalette.candyPink) {
            Text(failure.reason)
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }
}

private struct DoctorBlock: View {
    let installer: HookInstaller
    @Binding var report: String

    var body: some View {
        PixelCard("HOOK DOCTOR", titleTint: PixelPalette.lemon) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("socket, settings, and emit binary checks")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Run") {
                        report = HookDoctor.run(installer: installer)
                    }
                    .buttonStyle(PixelButtonStyle(tint: PixelPalette.sky, prominent: false))
                }

                ScrollView {
                    Text(report.isEmpty ? "Doctor output will appear here." : report)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 180)
            }
        }
    }
}
