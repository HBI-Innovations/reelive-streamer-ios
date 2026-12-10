import SwiftUI

// REELIVE: abgespeckte Einstellungen der Gratisversion.
// Ziele, Plattformen, Chat, Szenen und Einblendung sind nicht erreichbar – das regelt der Server.

struct ReLiveSettingsView: View {
    @EnvironmentObject var model: Model
    @ObservedObject var database: Database
    @ObservedObject var auth = ReLiveAuthManager.shared

    var body: some View {
        Form {
            if model.isLive {
                InfoBannerView(text: "Settings that would stop the stream are disabled when live.")
            }
            Section {
                HStack {
                    Text("Tisch")
                    Spacer()
                    Text(auth.selectedTable?.name ?? "–")
                        .foregroundStyle(.gray)
                }
                Button("Tisch wechseln") {
                    _ = model.stopStream()
                    auth.selectedTable = nil
                }
                .disabled(model.isLive)
            } header: {
                Text("REELIVE")
            } footer: {
                Text("Das Bild geht immer an REELIVE. Weiterleitungen zu YouTube, Facebook usw. macht der Server.")
            }
            Section {
                NavigationLink {
                    StreamVideoSettingsView(database: database, stream: model.stream)
                } label: {
                    Label("Video", systemImage: "dot.radiowaves.left.and.right")
                }
                NavigationLink {
                    CameraSettingsView(database: database, stream: model.stream, color: database.color)
                } label: {
                    Label("Camera", systemImage: "camera")
                }
                NavigationLink {
                    AudioSettingsView(database: database,
                                      stream: model.stream,
                                      mic: model.mic,
                                      debug: database.debug,
                                      audio: database.audio)
                } label: {
                    Label("Audio", systemImage: "waveform")
                }
                NavigationLink {
                    StreamReplaySettingsView(database: database,
                                             stream: model.stream,
                                             replay: model.stream.replay)
                } label: {
                    Label("Replay und Buzzer-Taste", systemImage: "play.rectangle")
                }
            }
            Section {
                ExternalUrlButtonView(url: "https://buzzershot.reelive.de") {
                    Label("Hilfe und Kontakt", systemImage: "questionmark.circle")
                }
                NavigationLink {
                    ReLiveAboutView()
                } label: {
                    Label("About", systemImage: "info.circle")
                }
            }
            Section {
                Button("Abmelden", role: .destructive) {
                    _ = model.stopStream()
                    auth.logout()
                }
                .disabled(model.isLive)
            }
        }
        .navigationTitle("Settings")
    }
}

struct ReLiveAboutView: View {
    var body: some View {
        Form {
            Section {
                TextItemLocalizedView(name: "Version", value: appVersion())
            }
            Section {
                ExternalUrlButtonView(url: "https://buzzershot.reelive.de/datenschutz") {
                    Text("Datenschutz")
                }
                ExternalUrlButtonView(url: "https://buzzershot.reelive.de/nutzungsbedingungen") {
                    Text("Nutzungsbedingungen")
                }
                ExternalUrlButtonView(url: "https://buzzershot.reelive.de/impressum") {
                    Text("Impressum")
                }
            }
            Section {
                NavigationLink {
                    ReLiveLicensesView()
                } label: {
                    Text("Lizenzen")
                }
            }
        }
        .navigationTitle("About")
    }
}

struct ReLiveLicensesView: View {
    var body: some View {
        Form {
            Section {
                Text(reLiveMitLicense)
                    .font(.footnote)
            } header: {
                Text("Streaming-Grundlage (MIT-Lizenz)")
            }
            Section {
                NavigationLink {
                    AboutAttributionsSettingsView()
                } label: {
                    Text("Weitere Bibliotheken")
                }
            }
        }
        .navigationTitle("Lizenzen")
    }
}

private let reLiveMitLicense = """
MIT License

Copyright (c) 2023 Erik Moqvist

Permission is hereby granted, free of charge, to any person obtaining a copy \
of this software and associated documentation files (the "Software"), to deal \
in the Software without restriction, including without limitation the rights \
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
copies of the Software, and to permit persons to whom the Software is \
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all \
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR \
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, \
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE \
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER \
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, \
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE \
SOFTWARE.
"""
