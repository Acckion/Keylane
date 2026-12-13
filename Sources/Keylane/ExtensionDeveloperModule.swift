import AppKit
import Combine
import KeylaneCore
import SwiftUI

enum ExtensionDeveloperModule {
    static let id = "extension-developer"
    static let symbol = "hammer"
    #if KEYLANE_LOCAL_STORE_TEST
    static let prebuiltItem = SettingsItem(id: id + "-prebuilt", page: id, title: "本地扩展",
                                           keywords: "预构建 从 Raycast 导入 文件夹 预构建包 Import Folder")
    #endif
    static let guide = MacOSReviewedDeveloperExamples.repository

    static func make(model: Model) -> LauncherModule {
        let store = model.extensionStore
        let anchor = SettingsItem(id: id, page: id, title: "开发者", keywords: "Developer API Examples 导入扩展 扩展诊断 管理扩展")
        let mode = SettingsTitlebarContribution(title: "启用扩展开发者工具",
            enabled: Binding(get: { store.developerMode }, set: { enabled in
                Task { @MainActor in await store.setDeveloperMode(enabled) }
            }), updates: store.$developerMode.eraseToAnyPublisher(), searchItem: anchor)
        func command(_ key: String, _ title: String, _ english: String, _ symbol: String,
                     execute: @escaping () -> Void) -> LauncherModule.Command {
            .init(declaration: .init(id: .init(rawValue: id + "-" + key), title: title,
                      detail: "开发者 · " + english, symbol: symbol, keywords: ["Developer", "API Examples", english],
                      destination: .action, settingsPage: id),
                  available: { store.developerMode }, execute: { _ in execute() })
        }
        let commands = [
            command("import", "导入 API Examples", "Import Extension", "square.and.arrow.down") { [weak model] in
                model?.openSettings(page: id)
                Task { @MainActor in await store.importDeveloperExamples() }
            },
            command("diagnostics", "扩展诊断", "Extension Diagnostics", "waveform.path.ecg") { [weak model] in
                model?.openSettings(page: id)
                Task { @MainActor in await store.inspectDeveloperExamples() }
            },
            command("manage", "管理开发扩展", "Manage Extensions", "puzzlepiece.extension") { [weak model] in
                if let receipt = store.developerExamples { model?.openSettings(page: ExtensionStoreController.settingsID(receipt.id)) }
                else { model?.openSettings(page: id) }
            },
        ]
        var items = [anchor]
        #if KEYLANE_LOCAL_STORE_TEST
        items.append(prebuiltItem)
        #endif
        let settings = LauncherSettingsPage(id: id, title: "开发者", symbol: symbol,
            subtitle: "导入、运行和管理扩展开发样例。", order: 125, items: items, titlebar: mode,
            centeredHeader: true, guideURL: guide, sidebarGroup: .builtInExtension, content: { [weak model] in
                guard let model else { return AnyView(EmptyView()) }
                return AnyView(ExtensionDeveloperPreferences(model: model, store: store, commands: commands).settingsAnchor(anchor))
            })
        return LauncherModule(id: .init(rawValue: id), origin: .application, title: "开发者", symbol: symbol,
            commands: commands, settings: [settings],
            searchUpdates: [store.$developerMode.dropFirst().map { _ in () }.eraseToAnyPublisher()])
    }
}

private struct ExtensionDeveloperPreferences: View {
    let model: Model
    @ObservedObject var store: ExtensionStoreController
    let commands: [LauncherModule.Command]
    @State private var confirmRemoval = false
    @State private var confirmsSetup = false
    private let source = MacOSReviewedDeveloperExamples.source

    var body: some View {
        SettingsPageSections {
            #if KEYLANE_LOCAL_STORE_TEST
            if store.developerMode {
                ForEach(store.trialNetworkItems.keys.sorted(), id: \.self) { slug in
                    if let item = store.trialNetworkItems[slug], item.enabled {
                        TrialNetworkSettings(title: item.manifest.title + " (" + slug + ")",
                            installation: .init(id: item.id.uuidString, generation: item.generation))
                            .id(item.id.uuidString + "-" + String(item.generation))
                    }
                }
            }
            #endif
            SettingsGroup {
                SettingsRow("API Examples", detail: "导入 Raycast 固定版本的 \(MacOSReviewedDeveloperExamples.commandCount) 条示例，使用 Keylane 的隔离运行环境。") {
                    if store.developerBusy || store.configuring {
                        ProgressView().controlSize(.small)
                    } else if store.developerExamples != nil {
                        Button("管理") {
                            if let receipt = store.developerExamples {
                                model.openSettings(page: ExtensionStoreController.settingsID(receipt.id))
                            }
                        }.disabled(!store.developerMode)
                    } else if store.backendReady {
                        Button("导入") {
                            Task { @MainActor in await store.importDeveloperExamples() }
                        }.disabled(!store.developerMode)
                    } else if store.canConfigure {
                        Button(store.canReplaceIncompatibleProfile ? "重新配置扩展运行" : "配置扩展运行") {
                            confirmsSetup = true
                        }.disabled(!store.developerMode)
                    } else {
                        SettingsDescription("当前构建未配置运行助手")
                    }
                }
                SettingsRow("官方示例源码") {
                    Link("在浏览器打开", destination: ExtensionDeveloperModule.guide)
                }
                if let receipt = store.developerExamples {
                    SettingsRow("扩展诊断", detail: store.developerDiagnostic ?? "检查示例的安装状态和命令就绪情况。") {
                        Button("检查") { Task { @MainActor in await store.inspectDeveloperExamples() } }
                            .disabled(store.developerBusy)
                    }
                    SettingsRow("移除样例", detail: "只移除 API Examples，不影响其他扩展。") {
                        Button("移除…", role: .destructive) { confirmRemoval = true }
                            .disabled(store.developerBusy || receipt.pendingOperation != nil)
                    }
                }
                if let status = store.operationMessage(source.slug) ?? store.configurationError {
                    SettingsRow("状态", detail: status) { EmptyView() }
                }
            }

            if let receipt = store.developerExamples, store.developerMode, receipt.enabled {
                SettingsGroup("运行示例") {
                    ForEach(receipt.manifest.commands, id: \.id) { command in
                        SettingsRow(command.title) {
                            Button("运行") {
                                (NSApp.delegate as? Delegate)?.revealLauncherDestination()
                                model.runCommand(.init(rawValue: command.id), origin: .menu)
                            }.disabled(model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: command.id)) != true)
                        }
                    }
                }
            }

            #if KEYLANE_LOCAL_STORE_TEST
            PrebuiltExtensionPreferences(controller: store.prebuiltInbox, store: store)
                .settingsAnchor(ExtensionDeveloperModule.prebuiltItem)
            #endif

            SettingsTitle("命令")
            ExtensionCommandPreferences(model: model, commands: commands)
                .disabled(!store.developerMode)
        }
        .extensionRuntimeSetupConfirmation(store: store, isPresented: $confirmsSetup)
        .confirmationDialog("移除 API Examples？", isPresented: $confirmRemoval) {
            Button("移除", role: .destructive) { Task { @MainActor in await store.removeDeveloperExamples() } }
            Button("取消", role: .cancel) {}
        }
    }
}

#if KEYLANE_LOCAL_STORE_TEST
private struct TrialNetworkSettings: View {
    let title: String
    let installation: StoreRuntimeBridge.Installation
    @State private var domains = ""
    @State private var confirming = false
    @State private var active: [String] = []

    var body: some View {
        SettingsGroup {
            SettingsRow(title, detail: active.isEmpty ? "前台联网：未授权" : "允许读写 HTTPS（含认证头）：" + active.joined(separator: ", ")) {
                if !active.isEmpty {
                    Button("撤销") {
                        TrialNetworkGrants.shared.set(installation, domains: "")
                        active = []
                    }
                }
            }
            SettingsRow("前台 HTTPS", detail: "用于登录换取令牌或访问 API。仅本次应用运行有效，多个域名用英文逗号分隔。") {
                TextField("api.example.com", text: $domains)
                Button("授权…") { confirming = true }
                    .disabled(TrialNetworkGrants.validated(domains) == nil)
                    .alert("允许此前台扩展联网？", isPresented: $confirming) {
                        Button("取消", role: .cancel) {}
                        Button("允许", role: .destructive) {
                            TrialNetworkGrants.shared.set(installation, domains: domains)
                            active = TrialNetworkGrants.shared.domains(installation)
                            domains = ""
                        }
                    } message: {
                        Text(title + "\n仅限以下域名的 HTTPS 443 端口，可发送数据和认证头、读取或修改远端内容。新授权替换原范围，重新运行命令生效。\n" + domains)
                    }
            }
        }.onAppear { active = TrialNetworkGrants.shared.domains(installation) }
    }
}
#endif
