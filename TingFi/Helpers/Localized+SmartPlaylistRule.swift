//
//  Localized+SmartPlaylistRule.swift
//  TingFi
//
//  用户自定义智能歌单（P1-B6）的本地化入口。
//  单独成文件：LocalizationHelper.swift 已在结构预算 600 行上限附近。
//

import Foundation

extension Localized {
    // MARK: - 智能歌单规则（P1-B6）

    static var smartRuleSectionTitle: String { "smart_rule_section_title".localized }
    static var smartRuleNew: String { "smart_rule_new".localized }
    static var smartRuleEdit: String { "smart_rule_edit".localized }
    static var smartRuleDelete: String { "smart_rule_delete".localized }
    static var smartRuleDeleteConfirmTitle: String { "smart_rule_delete_confirm_title".localized }
    static var smartRuleMissing: String { "smart_rule_missing".localized }
    static var smartRuleNamePlaceholder: String { "smart_rule_name_placeholder".localized }
    static var smartRuleUntitled: String { "smart_rule_untitled".localized }
    static var smartRuleAddCondition: String { "smart_rule_add_condition".localized }
    static var smartRuleRemoveCondition: String { "smart_rule_remove_condition".localized }
    static var smartRuleSave: String { "smart_rule_save".localized }
    static var smartRuleCancel: String { "smart_rule_cancel".localized }
    static var smartRuleEmptyConditionsHint: String { "smart_rule_empty_conditions_hint".localized }
    static var smartRuleNameRequired: String { "smart_rule_name_required".localized }
    static var smartRuleEmpty: String { "smart_rule_empty".localized }
    static var smartRuleValuePlaceholder: String { "smart_rule_value_placeholder".localized }
    static var smartRuleLowerPlaceholder: String { "smart_rule_lower_placeholder".localized }
    static var smartRuleUpperPlaceholder: String { "smart_rule_upper_placeholder".localized }
    static var smartRuleEditorTitle: String { "smart_rule_editor_title".localized }

    // MARK: - 歌单页分区（智能歌单 / 我的歌单）

    static var playlistsSectionSmart: String { "playlists_section_smart".localized }
    static var playlistsSectionMine: String { "playlists_section_mine".localized }
}
