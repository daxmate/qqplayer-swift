//
//  MacRecommendationSettingsView.swift
//  TingFi
//
//  推荐 v3：macOS「设置 → 推荐」分类。
//
//  - 口味画像权重（曲库 / 播放 / 收藏 / 新鲜度；写入时归一到和 1）。
//  - 三通道配额（种子艺人 / 相似艺人 / 风格探索；写入时归一到和 1）。
//  - Last.fm API key（钥匙串存储；界面只显示是否已保存，不回显明文）。
//  - 指令上下文轮数 / 相似艺人比例 / MusicBrainz 关系扩展（沿用 v2 设置）。
//
//  视图层不直连任何单例（数据读写全走 DeleteSettings / Keychain 封装）。
//

import SwiftUI

struct MacRecommendationSettingsView: View {
    @State private var settings = DeleteSettings.load()
    @State private var lastFMKeySaved = KeychainLastFMKeyStore().apiKey() != nil
    @State private var lastFMKeyDraft = ""
    @State private var lastFMKeyStatus: String?
    @State private var lastFMModel = LastFMSettingsModel()

    var body: some View {
        Form {
            profileWeightsSection
            lastFMSection
            lastFMScrobbleSection
            iTunesSection
            artistRelationSection
        }
        .formStyle(.grouped)
        .macSettingsGlassListBackground()
        .onAppear {
            settings = DeleteSettings.load()
            lastFMKeySaved = KeychainLastFMKeyStore().apiKey() != nil
            lastFMModel.refresh()
        }
    }

    // MARK: - 口味画像

    private var profileWeightsSection: some View {
        Section {
            weightRow("recommendation_weight_library", value: $settings.recommendationV3.weightLibrary)
                .settingsAnchor(MacSettingsCatalog.recommendationWeightLibrary)
            weightRow("recommendation_weight_play", value: $settings.recommendationV3.weightPlay)
                .settingsAnchor(MacSettingsCatalog.recommendationWeightPlay)
            weightRow("recommendation_weight_favorite", value: $settings.recommendationV3.weightFavorite)
                .settingsAnchor(MacSettingsCatalog.recommendationWeightFavorite)
            weightRow("recommendation_weight_recency", value: $settings.recommendationV3.weightRecency)
                .settingsAnchor(MacSettingsCatalog.recommendationWeightRecency)
        } header: {
            Text("recommendation_weights_title".localized)
        } footer: {
            Text("recommendation_weights_footer".localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func weightRow(_ titleKey: String, value: Binding<Double>) -> some View {
        HStack {
            Text(titleKey.localized)
            Slider(value: value, in: 0 ... 1, step: RecommendationProfileWeights.valueStep) { editing in
                guard !editing else { return }
                settings.recommendationV3.normalizeWeights()
                settings.save()
            }
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }

    // MARK: - Last.fm scrobbling

    private var lastFMScrobbleSection: some View {
        Section {
            Toggle(isOn: $lastFMModel.scrobblingEnabled) {
                Text("lastfm_scrobble_enable".localized)
            }
            .settingsAnchor(MacSettingsCatalog.recommendationLastFMScrobbleToggle)
            .disabled(!lastFMModel.isConnected)

            Toggle(isOn: $lastFMModel.nowPlayingEnabled) {
                Text("lastfm_nowplaying_enable".localized)
            }
            .settingsAnchor(MacSettingsCatalog.recommendationLastFMNowPlayingToggle)
            .disabled(!lastFMModel.isConnected)

            if lastFMModel.isConnected {
                LabeledContent("lastfm_settings_title".localized) {
                    Text(
                        lastFMModel.username.map { "lastfm_connected_as".localized(with: $0) }
                            ?? "lastfm_not_connected".localized
                    )
                }
                Button("lastfm_disconnect".localized) {
                    lastFMModel.disconnect()
                }
                .buttonStyle(.borderless)
            } else {
                Text("lastfm_requires_connection".localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !lastFMModel.isConnected {
                HStack {
                    SecureField(
                        "lastfm_api_secret_placeholder".localized,
                        text: $lastFMModel.apiSecretDraft
                    )
                    .macSettingsGlassField()
                    Button("lastfm_save".localized) {
                        lastFMModel.saveSecret()
                    }
                    .buttonStyle(.bordered)
                    .disabled(
                        lastFMModel.apiSecretDraft
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .isEmpty
                    )
                }
                if lastFMModel.pendingToken != nil {
                    Text("lastfm_authorize_hint".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("lastfm_connect".localized) {
                            Task { await lastFMModel.beginAuthorization() }
                        }
                        .disabled(!lastFMModel.hasAPIKey || !lastFMModel.hasAPISecret || lastFMModel.isBusy)
                        Button("lastfm_authorized".localized) {
                            Task { await lastFMModel.completeAuthorization() }
                        }
                        .disabled(lastFMModel.isBusy)
                    }
                } else {
                    Button("lastfm_connect".localized) {
                        Task { await lastFMModel.beginAuthorization() }
                    }
                    .settingsAnchor(MacSettingsCatalog.recommendationLastFMConnect)
                    .disabled(!lastFMModel.hasAPIKey || !lastFMModel.hasAPISecret || lastFMModel.isBusy)
                }
            }

            if let status = lastFMModel.statusMessage
                ?? lastFMModel.lastStatusKey.map({ $0.localized }) {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("lastfm_scrobble_section_title".localized)
        } footer: {
            Text("lastfm_credentials_footer".localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Last.fm 推荐增强

    private var lastFMSection: some View {
        Section {
            Toggle(isOn: $settings.recommendationV3.lastFMEnabled) {
                Text("recommendation_lastfm_enable".localized)
            }
            .settingsAnchor(MacSettingsCatalog.recommendationLastFMToggle)
            .onChange(of: settings.recommendationV3.lastFMEnabled) { _, _ in
                settings.save()
            }
            HStack {
                SecureField("recommendation_lastfm_placeholder".localized, text: $lastFMKeyDraft)
                    .macSettingsGlassField()
                Button("recommendation_lastfm_save".localized) {
                    saveLastFMKey()
                }
                .buttonStyle(.bordered)
                .disabled(lastFMKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if lastFMKeySaved {
                    Text("recommendation_lastfm_saved".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .settingsAnchor(MacSettingsCatalog.recommendationLastFMKey)
            if lastFMKeySaved {
                Button("recommendation_lastfm_clear".localized, role: .destructive) {
                    clearLastFMKey()
                }
                .buttonStyle(.borderless)
            }
            if let lastFMKeyStatus {
                Text(lastFMKeyStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("recommendation_lastfm_title".localized)
        } footer: {
            Text("recommendation_lastfm_footer".localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func saveLastFMKey() {
        let key = lastFMKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try KeychainLastFMKeyStore().save(key)
            lastFMKeySaved = true
            lastFMKeyDraft = ""
            lastFMKeyStatus = "recommendation_lastfm_saved_hint".localized
        } catch {
            lastFMKeyStatus = "recommendation_lastfm_save_failed".localized
        }
    }

    private func clearLastFMKey() {
        do {
            try KeychainLastFMKeyStore().save("")
            lastFMKeySaved = false
            lastFMKeyStatus = "recommendation_lastfm_cleared".localized
        } catch {
            lastFMKeyStatus = "recommendation_lastfm_save_failed".localized
        }
    }

    // MARK: - iTunes 元数据标准化

    private var iTunesSection: some View {
        Section {
            Stepper(
                value: $settings.recommendationV3.itunesLookupLimit,
                in: RecommendationV3Settings.itunesLookupLimitRange
            ) {
                HStack {
                    Text("recommendation_itunes_lookup_title".localized)
                    Spacer()
                    Text("\(settings.recommendationV3.itunesLookupLimit)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .settingsAnchor(MacSettingsCatalog.recommendationITunesLookup)
            .onChange(of: settings.recommendationV3.itunesLookupLimit) { _, newValue in
                settings.recommendationV3.itunesLookupLimit = RecommendationV3Settings.clampITunesLookupLimit(newValue)
                settings.save()
            }
        } footer: {
            Text("recommendation_itunes_lookup_footer".localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 相似艺人比例

    // MARK: - MusicBrainz 关系扩展

    private var artistRelationSection: some View {
        Section {
            Toggle(
                "recommendation_artist_relation_title".localized,
                isOn: $settings.recommendationArtistRelationExpansion
            )
            .settingsAnchor(MacSettingsCatalog.recommendationArtistRelation)
            .onChange(of: settings.recommendationArtistRelationExpansion) { _, _ in
                settings.save()
            }
        } footer: {
            Text("recommendation_artist_relation_footer".localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
