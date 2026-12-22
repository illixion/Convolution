/*
 Hypnos - Jellyfin server settings (all platforms)

 Server address, username/password sign-in, and an API-key fallback for
 anyone who'd rather paste a key than sign in. Shared by every platform's
 Settings screen (`SettingsTabView` on visionOS/iOS/macOS, `TVSettingsView`)
 — the same Jellyfin server config file/keychain entries
 back both the Library tab and the older Film Player tuning controls
 (`FilmPlayerSection`), via `FilmSession.shared`.

 Sign-in matters beyond convenience: watch-progress reporting
 (`JellyfinLibrary.reportPlaybackProgress` etc., `/Sessions/Playing*`) has
 been confirmed to silently no-op against a plain API key — Jellyfin's
 session manager needs a real signed-in session to attribute the report to
 (see `scripts/dev-jellyfin.sh`'s `session_token`/Hypnos/CLAUDE.md's
 "Library feature dev data" section for how that was found). API-key mode
 still works for browsing; it just won't sync watch state reliably.
 */

import SwiftUI


import RAVEUI
struct JellyfinServerSection: View {
    @Bindable private var session = FilmSession.shared
    @Bindable private var auth = JellyfinAuth.shared
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        Section {
            TextField("Server (https://host/jellyfin)", text: $session.server)
                .textFieldTapTarget()
                .textContentType(.URL)
                #if !os(macOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()

            if let user = auth.session {
                #if os(tvOS)
                // Its own row: a trailing button is off the focus engine's
                // path when moving down the list.
                Label("Signed in as \(user.userName)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button("Sign Out") { auth.signOut(revokingOn: URL(string: session.server)) }
                #else
                HStack {
                    Label("Signed in as \(user.userName)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Sign Out") { auth.signOut(revokingOn: URL(string: session.server)) }
                }
                #endif
            } else {
                TextField("Username", text: $username)
                    .textFieldTapTarget()
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField("Password", text: $password)
                    .textFieldTapTarget()
                Button("Sign In") {
                    Task { await signIn() }
                }
                .disabled(auth.isAuthenticating || session.server.isEmpty || username.isEmpty || password.isEmpty)

                if auth.isAuthenticating {
                    Text("Signing in…").font(.caption).foregroundStyle(.secondary)
                }
                if let error = auth.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }

                platformDisclosureGroup("Use an API key instead") {
                    SecureField("API key", text: $session.apiKey)
                        .textFieldTapTarget()
                    Text("Browsing works with just a key. Watch-progress sync (resume points, played/unplayed) needs a signed-in user, so it won't update reliably in this mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Jellyfin Server")
        } footer: {
            Text("Powers the Library tab and Film Player. Needs the Convolution Object Audio plugin on the server for a film's object audio; other items play through direct/transcoded streaming.")
        }

        LibrarySoundSection()
        SkipMarkersSection()
        LibraryFilePlaybackSection()
    }

    private func signIn() async {
        guard let url = URL(string: session.server) else { return }
        await auth.signIn(serverURL: url, username: username, password: password)
        if auth.session != nil {
            password = ""
        }
    }
}

/// The sound Library titles play in (`LibraryAudioPreference`), apart from
/// the Quality level, which is the picture's bitrate alone.
struct LibrarySoundSection: View {
    @AppStorage(LibraryAudioPreference.defaultsKey, store: HypnosDefaults.store) private var stored = LibraryAudioPreference.automatic.rawValue

    var body: some View {
        if LibraryService.isAvailable {
            Section {
                Picker(String(localized: "Sound", comment: "Heading over the sound format choices"), selection: $stored) {
                    ForEach(LibraryAudioPreference.allCases, id: \.self) { preference in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preference.localizedTitle)
                            Text(preference.localizedDetail).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(preference.rawValue)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .accessibilityIdentifier("settings.librarySound")
            } header: {
                Text("Sound")
            } footer: {
                Text("How Library titles sound. A Quality level sets only the picture's bitrate. On a very slow connection, or with the 4 and 1.5 Mbps levels, the sound is lowered to 5.1, then stereo, and the player says so.")
            }
        }
    }
}

/// How a title's MKV file plays: through Jellyfin's remux, or read and
/// repackaged on the device (`JellyfinLibrary.remuxesOnDevice`).
struct LibraryFilePlaybackSection: View {
    @AppStorage(JellyfinLibrary.remuxesOnDeviceKey, store: HypnosDefaults.store) private var remuxesOnDevice = true

    var body: some View {
        if LibraryService.isAvailable {
            Section {
                Toggle("Play MKV Files on This Device", isOn: $remuxesOnDevice)
            } footer: {
                Text("Reads a title's MKV file from the server in pieces and repackages it here, losslessly, keeping its original timing through pauses and interruptions. Includes every audio track and the original sound. A file this device can't repackage still plays through the server.")
            }
        }
    }
}
