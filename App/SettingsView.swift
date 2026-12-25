import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Preference.quality) private var quality = 1080
    @AppStorage(Preference.audioOnly) private var audioOnly = false
    @State private var signedIn = InstagramAccount.isSignedIn
    @State private var signingIn = false
    @State private var version: String?
    @State private var updating = false
    @State private var updateMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Picker(selection: $quality) {
                            ForEach([1080, 720, 480], id: \.self) { Text("\(String($0))p").tag($0) }
                        } label: { Label("Best quality", systemImage: "sparkles.tv") }
                            .disabled(audioOnly)
                        Toggle(isOn: $audioOnly) { Label("Audio only (MP3)", systemImage: "music.note") }
                    } header: {
                        Text("Downloads")
                    } footer: {
                        Text("Videos also save to your gallery. Photos doesn’t take audio, so MP3s go to the Files app, in the Stash folder, when you download something else.")
                    }
                    Section {
                        if signedIn {
                            Button("Sign out of Instagram", role: .destructive) {
                                Task {
                                    await InstagramAccount.signOut()
                                    signedIn = false
                                }
                            }
                        } else {
                            Button { signingIn = true } label: {
                                Label("Sign in to Instagram", systemImage: "person.crop.circle.badge.plus")
                            }
                        }
                    } header: {
                        Text("Instagram")
                    } footer: {
                        Text("Only needed for posts Instagram hides from visitors. Your session stays on this device. Instagram may limit accounts that download a lot.")
                    }
                    Section {
                        LabeledContent { Text(version ?? "Checking…") } label: { Label("Version", systemImage: "shippingbox") }
                        Button { update() } label: {
                            HStack {
                                Label(updating ? "Updating…" : "Update engine", systemImage: "arrow.triangle.2.circlepath")
                                Spacer()
                                if updating { ProgressView() }
                            }
                        }
                        .disabled(updating)
                    } header: {
                        Text("Download engine")
                    } footer: {
                        Text(updateMessage ?? "Sites change often. If downloads start failing, update the engine first.")
                    }
                    Section {
                        Text("Only download videos you own or have permission to save.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $signingIn) { InstagramSignInView { signedIn = true } }
            .task {
                let info = await Engine.shared.info()
                version = info.version ?? "Unavailable"
            }
        }
        .fontDesign(.rounded)
    }

    private func update() {
        updating = true
        Task {
            let result = await Engine.shared.update()
            updating = false
            if result.ok {
                version = result.version
                updateMessage = result.updated == true ? "Updated." : "You have the latest version."
            } else {
                updateMessage = "The update didn’t work. Check your connection and try again."
            }
        }
    }
}
