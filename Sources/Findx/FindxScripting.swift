import AppKit
import Foundation

extension FindxDelegate {
    func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
        ["currentFolder", "selectedPaths", "stashItems", "workspaceName"].contains(key)
    }

    @objc var currentFolder: String {
        windows?.activeModel.activePane.tab.path ?? ""
    }

    @objc var selectedPaths: [String] {
        windows?.activeModel.activePane.selected.map { $0.isRemote ? $0.url.absoluteString : $0.url.path } ?? []
    }

    @objc var stashItems: [String] {
        windows?.hub.state.stash ?? []
    }

    @objc var workspaceName: String {
        windows?.activeModel.workspace.name ?? ""
    }
}

@MainActor
enum FindxScriptBridge {
    static weak var coordinator: WorkspaceWindows?

    static func openLocation(_ raw: String, newTab: Bool) -> Bool {
        guard let coordinator else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let url: URL
        if let remote = RemoteLocation.parse(trimmed) {
            url = remote.url
        } else {
            url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        }
        coordinator.reopen()
        let pane = coordinator.activeModel.activePane
        if newTab { pane.newTab(url) } else { pane.navigate(url) }
        return true
    }

    static func addToStash(_ paths: [String]) -> Int {
        guard let coordinator else { return 0 }
        let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        coordinator.activeModel.stash(urls)
        return urls.count
    }

    static func compareHashes(_ paths: [String]) -> Bool {
        guard let coordinator else { return false }
        let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return false }
        coordinator.reopen()
        coordinator.activeModel.hashes(urls)
        return true
    }

    static func toggleShelf() -> Bool {
        guard let coordinator else { return false }
        coordinator.floatingShelf.toggle(coordinator.activeModel)
        return true
    }

    static func searchSpotlight(_ query: String?) -> Bool {
        guard let coordinator else { return false }
        let model = coordinator.activeModel
        model.openSpotlight()
        if let query, !query.isEmpty, let panel = coordinator.hub.searchPanel {
            panel.model.request.name = query
            panel.model.run(model)
        }
        return true
    }

    static func refreshPanes() -> Bool {
        guard let coordinator else { return false }
        coordinator.activeModel.refresh()
        return true
    }
}

@objc(OpenLocationScriptCommand)
final class OpenLocationScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        guard let path = directParameter as? String else {
            scriptErrorNumber = errAEParamMissed
            scriptErrorString = "请提供要打开的文件夹路径。"
            return nil
        }
        let newTab = (evaluatedArguments?["newTab"] as? Bool) ?? false
        return MainActor.assumeIsolated {
            if !FindxScriptBridge.openLocation(path, newTab: newTab) {
                scriptErrorNumber = errAEEventFailed
                scriptErrorString = "无法打开指定位置。"
                return false
            }
            return true
        }
    }
}

@objc(AddToStashScriptCommand)
final class AddToStashScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let paths: [String]
        if let list = directParameter as? [String] { paths = list }
        else if let single = directParameter as? String { paths = [single] }
        else { paths = [] }
        return MainActor.assumeIsolated {
            FindxScriptBridge.addToStash(paths)
        }
    }
}

@objc(CompareHashesScriptCommand)
final class CompareHashesScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let paths: [String]
        if let list = directParameter as? [String] { paths = list }
        else if let single = directParameter as? String { paths = [single] }
        else { paths = [] }
        return MainActor.assumeIsolated {
            FindxScriptBridge.compareHashes(paths)
        }
    }
}

@objc(ToggleShelfScriptCommand)
final class ToggleShelfScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            FindxScriptBridge.toggleShelf()
        }
    }
}

@objc(SearchSpotlightScriptCommand)
final class SearchSpotlightScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let query = directParameter as? String
        return MainActor.assumeIsolated {
            FindxScriptBridge.searchSpotlight(query)
        }
    }
}

@objc(RefreshPanesScriptCommand)
final class RefreshPanesScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            FindxScriptBridge.refreshPanes()
        }
    }
}
