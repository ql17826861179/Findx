import AppKit
import Combine

extension NSTouchBar.CustomizationIdentifier {
    static let findxWorkspace = NSTouchBar.CustomizationIdentifier("com.levyqian.Findx.touchBar")
}

extension NSTouchBarItem.Identifier {
    static let findxNav = NSTouchBarItem.Identifier("com.levyqian.Findx.touchbar.nav")
    static let findxViews = NSTouchBarItem.Identifier("com.levyqian.Findx.touchbar.views")
    static let findxQuickLook = NSTouchBarItem.Identifier("com.levyqian.Findx.touchbar.quicklook")
    static let findxNewFolder = NSTouchBarItem.Identifier("com.levyqian.Findx.touchbar.newfolder")
    static let findxStash = NSTouchBarItem.Identifier("com.levyqian.Findx.touchbar.stash")
    static let findxRename = NSTouchBarItem.Identifier("com.levyqian.Findx.touchbar.rename")
    static let findxSpotlight = NSTouchBarItem.Identifier("com.levyqian.Findx.touchbar.spotlight")
    static let findxOpposite = NSTouchBarItem.Identifier("com.levyqian.Findx.touchbar.opposite")
}

@MainActor
final class FindxTouchBarController: NSObject, NSTouchBarDelegate {
    weak var model: AppModel?
    private var subscriptions: Set<AnyCancellable> = []
    private weak var navControl: NSSegmentedControl?
    private weak var viewControl: NSSegmentedControl?
    private weak var quickLookButton: NSButton?
    private weak var stashButton: NSButton?
    private weak var renameButton: NSButton?
    private weak var oppositeButton: NSButton?

    init(model: AppModel) {
        self.model = model
        super.init()
        model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshState() }
        }.store(in: &subscriptions)
    }

    func makeTouchBar() -> NSTouchBar {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.customizationIdentifier = .findxWorkspace
        bar.defaultItemIdentifiers = [
            .findxNav,
            .findxViews,
            .flexibleSpace,
            .findxQuickLook,
            .findxNewFolder,
            .findxStash,
            .findxRename,
            .findxOpposite,
            .findxSpotlight
        ]
        bar.customizationAllowedItemIdentifiers = bar.defaultItemIdentifiers + [.flexibleSpace, .fixedSpaceSmall]
        return bar
    }

    func refreshState() {
        guard let model else { return }
        let pane = model.activePane
        let hasSelection = !pane.selection.isEmpty
        navControl?.setEnabled(!pane.back.isEmpty, forSegment: 0)
        navControl?.setEnabled(!pane.forward.isEmpty, forSegment: 1)
        if let idx = ViewMode.allCases.firstIndex(of: pane.tab.view) {
            viewControl?.selectedSegment = idx
        }
        quickLookButton?.isEnabled = hasSelection && !pane.isRemote
        stashButton?.isEnabled = hasSelection && !pane.isRemote
        renameButton?.isEnabled = hasSelection
        oppositeButton?.isEnabled = hasSelection && model.panes.count > 1
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        switch identifier {
        case .findxNav:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "前进与返回"
            let images = [
                NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "返回") ?? NSImage(),
                NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "前进") ?? NSImage()
            ]
            let seg = NSSegmentedControl(images: images, trackingMode: .momentary, target: self, action: #selector(handleNav(_:)))
            navControl = seg
            item.view = seg
            refreshState()
            return item

        case .findxViews:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "视图模式"
            let images = ViewMode.allCases.map {
                NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title) ?? NSImage()
            }
            let seg = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(handleView(_:)))
            viewControl = seg
            item.view = seg
            refreshState()
            return item

        case .findxQuickLook:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "快速查看"
            let btn = NSButton(image: NSImage(systemSymbolName: "eye", accessibilityDescription: "快速查看") ?? NSImage(), target: self, action: #selector(handleQuickLook))
            quickLookButton = btn
            item.view = btn
            refreshState()
            return item

        case .findxNewFolder:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "新建文件夹"
            item.view = NSButton(image: NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: "新建文件夹") ?? NSImage(), target: self, action: #selector(handleNewFolder))
            return item

        case .findxStash:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "添加到暂存架"
            let btn = NSButton(image: NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: "暂存") ?? NSImage(), target: self, action: #selector(handleStash))
            stashButton = btn
            item.view = btn
            refreshState()
            return item

        case .findxRename:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "重命名"
            let btn = NSButton(image: NSImage(systemSymbolName: "character.cursor.ibeam", accessibilityDescription: "重命名") ?? NSImage(), target: self, action: #selector(handleRename))
            renameButton = btn
            item.view = btn
            refreshState()
            return item

        case .findxOpposite:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "复制到另一窗格"
            let btn = NSButton(image: NSImage(systemSymbolName: "rectangle.2.swap", accessibilityDescription: "复制到另一窗格") ?? NSImage(), target: self, action: #selector(handleOpposite))
            oppositeButton = btn
            item.view = btn
            refreshState()
            return item

        case .findxSpotlight:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "Spotlight 搜索"
            item.view = NSButton(image: NSImage(systemSymbolName: "sparkle.magnifyingglass", accessibilityDescription: "搜索") ?? NSImage(), target: self, action: #selector(handleSpotlight))
            return item

        default:
            return nil
        }
    }

    @objc private func handleNav(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { model?.activePane.goBack() }
        else { model?.activePane.goForward() }
    }

    @objc private func handleView(_ sender: NSSegmentedControl) {
        let modes = ViewMode.allCases
        guard modes.indices.contains(sender.selectedSegment) else { return }
        model?.activePane.setView(modes[sender.selectedSegment])
    }

    @objc private func handleQuickLook() {
        guard let model else { return }
        PreviewController.shared.show(model.activePane.selected.map(\.url))
    }

    @objc private func handleNewFolder() {
        model?.create(directory: true)
    }

    @objc private func handleStash() {
        guard let model else { return }
        model.stash(model.activePane.selected.map(\.url))
    }

    @objc private func handleRename() {
        guard let model else { return }
        if model.activePane.isRemote { model.renameRemoteSelection() }
        else { model.sheet = .rename }
    }

    @objc private func handleOpposite() {
        model?.opposite(move: false)
    }

    @objc private func handleSpotlight() {
        model?.openSpotlight()
    }
}
