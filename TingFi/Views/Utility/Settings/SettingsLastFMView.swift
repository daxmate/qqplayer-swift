// target: ios-only
//
//  SettingsLastFMView.swift
//  TingFi
//
//  iOS 设置 → Last.fm：凭据 / 授权 / scrobbling 开关 / 最近状态。
//  视图层只持有 LastFMSettingsModel，不直连网络或单例。
//

#if os(iOS)
    import SwiftUI

    struct SettingsLastFMView: View {
        @State private var model = LastFMSettingsModel()

        var body: some View {
            Form {
                Section {
                    Toggle("lastfm_scrobble_enable".localized, isOn: $model.scrobblingEnabled)
                        .disabled(!model.isConnected)
                    Toggle("lastfm_nowplaying_enable".localized, isOn: $model.nowPlayingEnabled)
                        .disabled(!model.isConnected)
                    if model.isConnected {
                        LabeledContent("lastfm_settings_title".localized) {
                            Text(
                                model.username.map { "lastfm_connected_as".localized(with: $0) }
                                    ?? "lastfm_not_connected".localized
                            )
                        }
                        Button("lastfm_disconnect".localized, role: .destructive) {
                            model.disconnect()
                        }
                    } else {
                        Text("lastfm_requires_connection".localized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("lastfm_scrobble_section_title".localized)
                }

                Section {
                    SecureField("lastfm_api_key_placeholder".localized, text: $model.apiKeyDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("lastfm_api_secret_placeholder".localized, text: $model.apiSecretDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Button("lastfm_save".localized) {
                            model.saveCredentials()
                        }
                        Spacer()
                        Button("lastfm_clear".localized, role: .destructive) {
                            model.clearCredentials()
                        }
                    }
                } footer: {
                    Text("lastfm_credentials_footer".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !model.isConnected {
                    Section {
                        Button("lastfm_connect".localized) {
                            Task { await model.beginAuthorization() }
                        }
                        .disabled(!model.hasAPIKey || !model.hasAPISecret || model.isBusy)
                        if model.pendingToken != nil {
                            Text("lastfm_authorize_hint".localized)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("lastfm_authorized".localized) {
                                Task { await model.completeAuthorization() }
                            }
                            .disabled(model.isBusy)
                        }
                    }
                }

                if let status = model.statusMessage
                    ?? model.lastStatusKey.map({ $0.localized }) {
                    Section {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("lastfm_settings_title".localized)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                model.refresh()
            }
        }
    }
#endif
