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
                Task { @MainActor in store.requestExampleImport() }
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
        let runtime = SettingsItem(id: id + "-runtime", page: id, title: "启用扩展运行", keywords: "扩展总开关 商店 后台 运行环境")
        var items = [anchor, runtime]
        #if KEYLANE_LOCAL_STORE_TEST
        items.append(prebuiltItem)
        #endif
        let settings = LauncherSettingsPage(id: id, title: "开发者", symbol: symbol,
            subtitle: "导入、运行和管理扩展开发样例。", order: 125, items: items, titlebar: mode,
            centeredHeader: true, guideURL: guide, sidebarGroup: .builtInExtension, content: { [weak model] in
                guard let model else { return AnyView(EmptyView()) }
                return AnyView(ExtensionDeveloperPreferences(model: model, store: store, commands: commands, runtime: runtime).settingsAnchor(anchor))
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
    let runtime: SettingsItem
    @State private var confirmRemoval = false
    #if KEYLANE_LOCAL_STORE_TEST
    @State private var confirmNetwork = false
    @State private var networkEnabled = TrialFetch.enabled
    @State private var confirmProcesses = false
    @State private var processesEnabled = TrialProcesses.enabled
    #endif
    @State private var confirmsSetup = false
    @State private var importExamples = false
    private let source = MacOSReviewedDeveloperExamples.source

    var body: some View {
        SettingsPageSections {
            SettingsGroup {
                SettingsRow("启用扩展运行", detail: "关闭后停止商店扩展、快捷键和后台任务，保留安装数据和设置。") {
                    Toggle("", isOn: Binding(get: { store.backendReady }, set: { enabled in
                        if enabled && store.runtimePreference.shouldConnect && !store.canReplaceIncompatibleProfile {
                            (NSApp.delegate as? Delegate)?.connectInstalledMacOSExtensions()
                        } else if enabled { importExamples = false; confirmsSetup = true }
                        else { Task { @MainActor in await store.pauseRuntime() } }
                    })).labelsHidden().toggleStyle(.switch)
                        .disabled(store.backendReady ? !store.canPauseRuntime : !store.canConfigure)
                }.settingsAnchor(runtime)
            }
            #if KEYLANE_LOCAL_STORE_TEST
            SettingsGroup {
                SettingsRow("允许扩展联网", detail: "允许试用扩展在前台和后台读写公网 HTTPS 服务。更改后请重新运行命令。") {
                    Toggle("", isOn: Binding(get: { networkEnabled }, set: { enabled in
                        if enabled { confirmNetwork = true }
                        else { TrialFetch.enabled = false; networkEnabled = false }
                    })).labelsHidden().toggleStyle(.switch)
                    .disabled(!store.developerMode)
                    .onChange(of: store.developerMode) { _, _ in networkEnabled = TrialFetch.enabled }
                    .alert("允许所有扩展联网？", isPresented: $confirmNetwork) {
                        Button("取消", role: .cancel) {}
                        Button("允许", role: .destructive) {
                            TrialFetch.enabled = true
                            networkEnabled = true
                        }
                    } message: {
                        Text("当前和今后安装的试用扩展都能在前台和后台发送数据、使用自带的认证头并修改远端内容，无需逐次确认。此设置不授权系统命令，也不限制已授权的 Shell 联网。")
                    }
                }
                SettingsRow("允许扩展运行系统命令", detail: "适用于所有试用扩展，包括后续安装的扩展。更改后请重新运行命令。") {
                    Toggle("", isOn: Binding(get: { processesEnabled }, set: { enabled in
                        if enabled { confirmProcesses = true }
                        else { TrialProcesses.enabled = false; processesEnabled = false }
                    })).labelsHidden().toggleStyle(.switch)
                    .disabled(!store.developerMode)
                    .onChange(of: store.developerMode) { _, _ in processesEnabled = TrialProcesses.enabled }
                    .alert("允许所有扩展运行系统命令？", isPresented: $confirmProcesses) {
                        Button("取消", role: .cancel) {}
                        Button("允许", role: .destructive) {
                            TrialProcesses.enabled = true
                            processesEnabled = true
                        }
                    } message: {
                        Text("当前和今后安装的扩展都可以通过 Shell 以你的身份运行程序、读写文件、访问网络，以及向其他应用和进程组发送信号（包括终止进程）。前台和后台均无需逐次确认。仅在信任全部扩展时开启。")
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
                    } else if store.backendReady || store.canConfigure {
                        Button("导入") { store.requestExampleImport() }
                            .disabled(!store.developerMode || store.canReplaceIncompatibleProfile)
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
            if store.backendReady {
                PrebuiltExtensionPreferences(controller: store.prebuiltInbox, store: store)
                    .settingsAnchor(ExtensionDeveloperModule.prebuiltItem)
            }
            #endif

            SettingsTitle("命令")
            ExtensionCommandPreferences(model: model, commands: commands)
                .disabled(!store.developerMode)
        }
        .onChange(of: store.requestedExampleImport, initial: true) { _, requested in
            guard requested else { return }
            store.requestedExampleImport = false
            guard store.developerMode, store.canConfigure, !store.canReplaceIncompatibleProfile else { return }
            importExamples = true
            confirmsSetup = true
        }
        .extensionRuntimeSetupConfirmation(store: store, isPresented: $confirmsSetup, importExamples: importExamples)
        .confirmationDialog("移除 API Examples？", isPresented: $confirmRemoval) {
            Button("移除", role: .destructive) { Task { @MainActor in await store.removeDeveloperExamples() } }
            Button("取消", role: .cancel) {}
        }
    }
}
