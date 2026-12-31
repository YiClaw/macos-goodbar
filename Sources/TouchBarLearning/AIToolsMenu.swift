import AppKit

enum AIToolsMenu {
    static let quotaItemTitle = "额度…"
    static let quotaRepresentedObject = "quota"

    @discardableResult
    static func addQuotaItem(to menu: NSMenu, target: AnyObject, action: Selector) -> NSMenuItem {
        let item = menu.addItem(withTitle: quotaItemTitle, action: action, keyEquivalent: "")
        item.representedObject = quotaRepresentedObject
        item.target = target
        return item
    }
}
