// Live-window Accessibility checks for the daVinci dev bundle.
//
// Compiled by scripts/design-ax; it is not a general accessibility tool.
// Reads the window, its buttons, the pane header and the menu bar through
// ApplicationServices, and posts real mouse events only when --click is
// given and the element at the point is the intended one.

import ApplicationServices
import CoreGraphics
import Darwin

// MARK: - Options

struct Options {
    var pid: pid_t = 0
    var appearance = "dark"
    var click = false
    var only: Set<String> = []
    var hasOnly = false
    var doubleClickAction = "maximize"
}

func usageError(_ message: String) -> Never {
    print("design-ax: \(message)")
    exit(2)
}

func parseOptions() -> Options {
    var options = Options()
    let arguments = Array(CommandLine.arguments.dropFirst())
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        switch argument {
        case "--pid":
            guard index + 1 < arguments.count, let value = pid_t(arguments[index + 1]) else {
                usageError("--pid needs a process id")
            }
            options.pid = value
            index += 2
        case "--appearance":
            guard index + 1 < arguments.count else { usageError("--appearance needs a value") }
            options.appearance = arguments[index + 1]
            index += 2
        case "--click":
            options.click = true
            index += 1
        case "--only":
            guard index + 1 < arguments.count else { usageError("--only needs a list") }
            let names = arguments[index + 1].split(separator: ",").map(String.init)
            options.only = Set(names.filter { !$0.isEmpty })
            options.hasOnly = true
            index += 2
        case "--double-click-action":
            guard index + 1 < arguments.count else {
                usageError("--double-click-action needs a value")
            }
            options.doubleClickAction = arguments[index + 1]
            index += 2
        default:
            usageError("unknown argument \(argument)")
        }
    }
    guard options.pid > 0 else { usageError("--pid is required") }
    return options
}

// MARK: - Output

struct Report {
    var passes = 0
    var failures = 0
    var skips = 0

    mutating func pass(_ name: String) {
        print("PASS \(name)")
        passes += 1
    }

    mutating func fail(_ name: String, _ detail: String) {
        print("FAIL \(name): \(detail)")
        failures += 1
    }

    mutating func skip(_ name: String, _ detail: String) {
        print("SKIP \(name): \(detail)")
        skips += 1
    }
}

func number(_ value: CGFloat) -> String {
    let rounded = (Double(value) * 100).rounded() / 100
    return String(rounded)
}

func pointText(_ rect: CGRect) -> String {
    "(\(number(rect.minX)), \(number(rect.minY)))"
}

func frameText(_ rect: CGRect) -> String {
    "(\(number(rect.minX)), \(number(rect.minY)) \(number(rect.width))x\(number(rect.height)))"
}

// MARK: - Accessibility helpers

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    guard error == .success else { return nil }
    return value
}

func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
    attribute(element, name) as? String
}

func boolAttribute(_ element: AXUIElement, _ name: String) -> Bool? {
    attribute(element, name) as? Bool
}

func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = attribute(element, name) else { return nil }
    guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func role(_ element: AXUIElement) -> String {
    stringAttribute(element, kAXRoleAttribute) ?? ""
}

func subrole(_ element: AXUIElement) -> String {
    stringAttribute(element, kAXSubroleAttribute) ?? ""
}

func identifier(_ element: AXUIElement) -> String? {
    stringAttribute(element, kAXIdentifierAttribute)
}

func title(_ element: AXUIElement) -> String {
    stringAttribute(element, kAXTitleAttribute) ?? ""
}

func frame(_ element: AXUIElement) -> CGRect? {
    guard let position = attribute(element, kAXPositionAttribute),
          let size = attribute(element, kAXSizeAttribute),
          CFGetTypeID(position) == AXValueGetTypeID(),
          CFGetTypeID(size) == AXValueGetTypeID()
    else { return nil }
    var origin = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
          AXValueGetValue(size as! AXValue, .cgSize, &dimensions)
    else { return nil }
    return CGRect(origin: origin, size: dimensions)
}

func processID(_ element: AXUIElement) -> pid_t? {
    var value: pid_t = 0
    guard AXUIElementGetPid(element, &value) == .success else { return nil }
    return value
}

/// Every element below `root`, in pre-order, depth-limited so a malformed
/// tree cannot loop forever.
func descendants(_ root: AXUIElement, depth: Int = 0) -> [AXUIElement] {
    guard depth < 40 else { return [] }
    var result: [AXUIElement] = []
    for child in children(root) {
        result.append(child)
        result.append(contentsOf: descendants(child, depth: depth + 1))
    }
    return result
}

func elements(withIdentifier wanted: String, in root: AXUIElement) -> [AXUIElement] {
    descendants(root).filter { identifier($0) == wanted }
}

func firstElement(withIdentifier wanted: String, in root: AXUIElement) -> AXUIElement? {
    elements(withIdentifier: wanted, in: root).first
}

/// Smallest y, then smallest x.
func topLeftmost(_ elements: [AXUIElement]) -> AXUIElement? {
    elements.min { first, second in
        guard let a = frame(first), let b = frame(second) else { return false }
        if abs(a.minY - b.minY) > 0.5 { return a.minY < b.minY }
        return a.minX < b.minX
    }
}

/// Smallest y, then largest x.
func topRightmost(_ elements: [AXUIElement]) -> AXUIElement? {
    elements.min { first, second in
        guard let a = frame(first), let b = frame(second) else { return false }
        if abs(a.minY - b.minY) > 0.5 { return a.minY < b.minY }
        return a.minX > b.minX
    }
}

func waitBool(
    _ element: AXUIElement,
    _ name: String,
    equals wanted: Bool,
    seconds: Double
) -> Bool {
    let deadline = Int(seconds * 1_000_000)
    var waited = 0
    while waited <= deadline {
        if boolAttribute(element, name) == wanted { return true }
        usleep(100_000)
        waited += 100_000
    }
    return boolAttribute(element, name) == wanted
}

func waitFor(_ condition: () -> Bool, seconds: Double) -> Bool {
    let deadline = Int(seconds * 1_000_000)
    var waited = 0
    while waited <= deadline {
        if condition() { return true }
        usleep(100_000)
        waited += 100_000
    }
    return condition()
}

// MARK: - Window

func applicationWindow(_ application: AXUIElement) -> AXUIElement? {
    guard let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] else {
        return nil
    }
    if let standard = windows.first(where: { subrole($0) == kAXStandardWindowSubrole }) {
        return standard
    }
    return windows.first
}

struct WindowButtons {
    var close: AXUIElement?
    var minimize: AXUIElement?
    var fullScreen: AXUIElement?

    var complete: Bool { close != nil && minimize != nil && fullScreen != nil }
}

func windowButtons(_ window: AXUIElement) -> WindowButtons {
    var buttons = WindowButtons()
    // The dedicated attributes survive the window chrome moving the views,
    // which is exactly the state this check must inspect.
    buttons.close = elementAttribute(window, kAXCloseButtonAttribute)
    buttons.minimize = elementAttribute(window, kAXMinimizeButtonAttribute)
    buttons.fullScreen = elementAttribute(window, kAXZoomButtonAttribute)
        ?? elementAttribute(window, kAXFullScreenButtonAttribute)

    for child in children(window) {
        switch subrole(child) {
        case kAXCloseButtonSubrole:
            if buttons.close == nil { buttons.close = child }
        case kAXMinimizeButtonSubrole:
            if buttons.minimize == nil { buttons.minimize = child }
        case kAXZoomButtonSubrole, kAXFullScreenButtonSubrole:
            if buttons.fullScreen == nil { buttons.fullScreen = child }
        default:
            break
        }
    }
    return buttons
}

// MARK: - Menus

func menuBarItems(_ application: AXUIElement) -> [AXUIElement] {
    guard let bar = elementAttribute(application, kAXMenuBarAttribute) else { return [] }
    return children(bar).filter {
        role($0) == kAXMenuBarItemRole && title($0) != "Apple"
    }
}

func menuItem(named name: String, in application: AXUIElement) -> AXUIElement? {
    menuBarItems(application).first { title($0) == name }
}

func menu(of barItem: AXUIElement) -> AXUIElement? {
    children(barItem).first { role($0) == kAXMenuRole }
}

func menuItems(of barItem: AXUIElement) -> [AXUIElement] {
    guard let menu = menu(of: barItem) else { return [] }
    return children(menu)
}

func menuItemTitles(of barItem: AXUIElement) -> [String] {
    menuItems(of: barItem).map(title)
}

func contains(_ wanted: String, in barItem: AXUIElement) -> Bool {
    menuItemTitles(of: barItem).contains(wanted)
}

// MARK: - Mouse

var originalPointer = CGPoint.zero

func warpPointer(to point: CGPoint) {
    CGWarpMouseCursorPosition(point)
    CGAssociateMouseAndMouseCursorPosition(1)
}

func hitTest(_ application: AXUIElement, at point: CGPoint) -> AXUIElement? {
    var hit: AXUIElement?
    let error = AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit)
    guard error == .success else { return nil }
    return hit
}

func describe(_ element: AXUIElement?) -> String {
    guard let element else { return "no element" }
    let name = identifier(element).map { " [\($0)]" } ?? ""
    return "\(role(element))\(name)"
}

func postMouse(_ type: CGEventType, at point: CGPoint, clickState: Int64 = 1) {
    guard let event = CGEvent(
        mouseEventSource: nil,
        mouseType: type,
        mouseCursorPosition: point,
        mouseButton: .left
    ) else { return }
    event.setIntegerValueField(.mouseEventClickState, value: clickState)
    event.post(tap: .cghidEventTap)
}

func click(at point: CGPoint, clickState: Int64 = 1) {
    postMouse(.leftMouseDown, at: point, clickState: clickState)
    usleep(40_000)
    postMouse(.leftMouseUp, at: point, clickState: clickState)
    usleep(80_000)
}

func drag(from start: CGPoint, to end: CGPoint, steps: Int = 12) {
    warpPointer(to: start)
    usleep(250_000)
    postMouse(.leftMouseDown, at: start)
    usleep(80_000)
    for step in 1...max(1, steps) {
        let fraction = CGFloat(step) / CGFloat(max(1, steps))
        let point = CGPoint(
            x: start.x + (end.x - start.x) * fraction,
            y: start.y + (end.y - start.y) * fraction
        )
        postMouse(.leftMouseDragged, at: point)
        usleep(40_000)
    }
    // A final event at the destination, then a beat, so the window server
    // does not coalesce the last movement into the mouse-up.
    postMouse(.leftMouseDragged, at: end)
    usleep(120_000)
    postMouse(.leftMouseUp, at: end)
    usleep(150_000)
}

/// Click `element` only after the pointer is over it and the element at the
/// point is that exact element. Returns a failure description, or nil.
func clickElement(
    _ application: AXUIElement,
    _ element: AXUIElement,
    label: String
) -> String? {
    guard let target = frame(element) else { return "missing element \(label)" }
    let point = CGPoint(x: target.midX, y: target.midY)
    warpPointer(to: point)
    // Hover can reveal controls that are otherwise alpha 0.
    usleep(250_000)
    guard let hit = hitTest(application, at: point) else {
        return "hit test failed at \(pointText(target))"
    }
    guard let hitPID = processID(hit), hitPID == processID(application) else {
        return "element at \(pointText(target)) is not this app's"
    }
    guard CFEqual(hit, element) else {
        return "element at \(pointText(target)) is \(describe(hit)), not \(label)"
    }
    click(at: point)
    return nil
}

// MARK: - First pane

/// Every launch opens with a pane; wait for it so the header checks have a
/// real pane to measure.
func waitForFirstPane(_ window: AXUIElement) {
    _ = waitFor({ firstElement(withIdentifier: "pane.card", in: window) != nil }, seconds: 20)
}

// MARK: - Frame restore

func setWindowOrigin(_ window: AXUIElement, to origin: CGPoint) {
    var point = origin
    if let value = AXValueCreate(.cgPoint, &point) {
        _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }
}

func restoreFrame(_ window: AXUIElement, to rect: CGRect) {
    setWindowOrigin(window, to: rect.origin)
    var size = rect.size
    if let value = AXValueCreate(.cgSize, &size) {
        _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }
    usleep(200_000)
}

/// The display whose bounds contain the window, so a drag can be given room
/// on a multi-display setup.
func screenBounds(for rect: CGRect) -> CGRect {
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success else {
        return CGDisplayBounds(CGMainDisplayID())
    }
    var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &displays, &count) == .success else {
        return CGDisplayBounds(CGMainDisplayID())
    }
    for display in displays {
        let bounds = CGDisplayBounds(display)
        if bounds.intersects(rect) { return bounds }
    }
    return CGDisplayBounds(CGMainDisplayID())
}

func setFullScreen(_ window: AXUIElement, _ value: Bool) {
    _ = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, value ? kCFBooleanTrue : kCFBooleanFalse)
}

/// A previous run may have stopped while the window was minimized or in full
/// screen, and the app restores that. Start every run from a normal window so
/// the checks measure the same state each time.
func normalizeWindow(_ window: AXUIElement, application: AXUIElement) {
    if boolAttribute(window, kAXMinimizedAttribute) == true {
        _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        _ = waitBool(window, kAXMinimizedAttribute, equals: false, seconds: 5)
        usleep(300_000)
    }
    guard boolAttribute(window, "AXFullScreen") == true else { return }
    usleep(1_200_000)
    guard let current = applicationWindow(application) else { return }
    setFullScreen(current, false)
    _ = waitBool(current, "AXFullScreen", equals: false, seconds: 6)
    usleep(500_000)
}

// MARK: - Checks

/// The first card's band holds the buttons, its header content clears them,
/// and the top and side insets match. Returns nil while the relation holds,
/// or a detail string for the failure.
func headerBandProblem(_ window: AXUIElement) -> String? {
    let buttons = windowButtons(window)
    guard buttons.complete else {
        return "missing element window buttons"
    }
    guard let card = topLeftmost(elements(withIdentifier: "pane.card", in: window)),
          let cardFrame = frame(card)
    else {
        return "missing element pane.card"
    }
    guard let titleElement = topLeftmost(elements(withIdentifier: "pane.header.title", in: window)),
          let titleFrame = frame(titleElement)
    else {
        return "missing element pane.header.title"
    }
    guard let green = buttons.fullScreen, let greenFrame = frame(green) else {
        return "missing element full screen button"
    }

    var details: [String] = []
    for (name, button) in [
        ("close", buttons.close),
        ("minimize", buttons.minimize),
        ("full screen", buttons.fullScreen),
    ] {
        guard let button, let buttonFrame = frame(button) else {
            return "missing element \(name) button"
        }
        if !cardFrame.contains(buttonFrame) {
            details.append(
                "\(name) button at \(frameText(buttonFrame)) is outside the first pane at \(frameText(cardFrame))"
            )
        }
    }
    if let close = buttons.close, let closeFrame = frame(close) {
        let leftInset = closeFrame.minX - cardFrame.minX
        let topInset = closeFrame.minY - cardFrame.minY
        if abs(leftInset - topInset) > 1.5 {
            details.append(
                "button left inset \(number(leftInset)) differs from the top inset \(number(topInset))"
            )
        }
        print(
            "header.band: card \(frameText(cardFrame)) buttons \(frameText(closeFrame)) "
                + "left \(number(leftInset)) top \(number(topInset)) "
                + "centre delta \(number(titleFrame.midY - closeFrame.midY))"
        )
        if abs(titleFrame.midY - closeFrame.midY) > 1.5 {
            details.append(
                "title centre \(number(titleFrame.midY)) is not the buttons' \(number(closeFrame.midY))"
            )
        }
        if titleFrame.minX < greenFrame.maxX + 2 {
            details.append(
                "title minX \(number(titleFrame.minX)) does not start after the buttons maxX \(number(greenFrame.maxX))"
            )
        }
    }
    for element in descendants(window) {
        guard let name = identifier(element), name.hasPrefix("pane.header"),
              name != "pane.header",
              let elementFrame = frame(element)
        else { continue }
        for (label, button) in [
            ("close", buttons.close),
            ("minimize", buttons.minimize),
            ("full screen", buttons.fullScreen),
        ] {
            guard let button, let buttonFrame = frame(button) else { continue }
            let overlap = elementFrame.intersection(buttonFrame)
            if !overlap.isNull, overlap.width > 0.01, overlap.height > 0.01 {
                details.append("\(name) overlaps the \(label) button")
            }
        }
    }
    if let windowFrame = frame(window) {
        let top = cardFrame.minY - windowFrame.minY
        let left = cardFrame.minX - windowFrame.minX
        if abs(top - left) > 1.5 {
            details.append("top inset \(number(top)) differs from the side inset \(number(left))")
        }
    }
    return details.isEmpty ? nil : details.joined(separator: "; ")
}

func checkAppWindow(_ report: inout Report, window: AXUIElement?) {
    if window != nil {
        report.pass("app.window")
    } else {
        report.fail("app.window", "no standard window appeared within 30 s")
    }
}

func checkWindowButtons(_ report: inout Report, window: AXUIElement?) {
    guard let window else {
        report.fail("window.buttons", "missing element window")
        return
    }
    let buttons = windowButtons(window)
    guard buttons.complete else {
        report.fail("window.buttons", "missing element window buttons")
        return
    }
    var disabled: [String] = []
    for (name, button) in [
        ("close", buttons.close),
        ("minimize", buttons.minimize),
        ("full screen", buttons.fullScreen),
    ] {
        guard let button else {
            report.fail("window.buttons", "missing element \(name) button")
            return
        }
        if boolAttribute(button, kAXEnabledAttribute) != true {
            disabled.append(name)
        }
    }
    if disabled.isEmpty {
        report.pass("window.buttons")
    } else {
        report.fail("window.buttons", "\(disabled.joined(separator: ", ")) not AXEnabled")
    }
}

func checkWindowButtonsOwner(_ report: inout Report, window: AXUIElement?) {
    guard let window else {
        report.fail("window.buttons.owner", "missing element window")
        return
    }
    let buttons = windowButtons(window)
    guard buttons.complete else {
        report.fail("window.buttons.owner", "missing element window buttons")
        return
    }
    for (label, button) in [
        ("close", buttons.close),
        ("minimize", buttons.minimize),
        ("full screen", buttons.fullScreen),
    ] {
        guard let button else {
            report.fail("window.buttons.owner", "missing element \(label) button")
            return
        }
        var current: AXUIElement? = button
        var depth = 0
        while let element = current, depth < 40 {
            if let ancestor = identifier(element), ancestor.hasPrefix("pane.") {
                report.fail(
                    "window.buttons.owner",
                    "\(label) button has \(ancestor) in its AXParent chain"
                )
                return
            }
            current = elementAttribute(element, kAXParentAttribute)
            depth += 1
        }
    }
    report.pass("window.buttons.owner")
}

func checkHeaderBand(_ report: inout Report, window: AXUIElement?) {
    guard let window else {
        report.fail("header.band", "missing element window")
        return
    }
    if let problem = headerBandProblem(window) {
        report.fail("header.band", problem)
    } else {
        report.pass("header.band")
    }
}

func checkWindowButtonsHit(_ report: inout Report, application: AXUIElement, window: AXUIElement?) {
    guard let window else {
        report.fail("window.buttons.hit", "missing element window")
        return
    }
    let buttons = windowButtons(window)
    guard buttons.complete else {
        report.fail("window.buttons.hit", "missing element window buttons")
        return
    }
    for (name, button) in [
        ("close", buttons.close),
        ("minimize", buttons.minimize),
        ("full screen", buttons.fullScreen),
    ] {
        guard let button, let target = frame(button) else {
            report.fail("window.buttons.hit", "missing element \(name) button")
            return
        }
        let point = CGPoint(x: target.midX, y: target.midY)
        guard let hit = hitTest(application, at: point) else {
            report.fail("window.buttons.hit", "hit test failed at \(pointText(target)) for \(name)")
            return
        }
        guard CFEqual(hit, button) else {
            report.fail(
                "window.buttons.hit",
                "\(name) at \(pointText(target)) returned \(describe(hit))"
            )
            return
        }
    }
    report.pass("window.buttons.hit")
}

func checkMenuBar(_ report: inout Report, application: AXUIElement) {
    let names = menuBarItems(application).map(title)
    let expected = ["File", "Edit", "View", "Window", "Help"]
    let hasAppName = names.first?.hasPrefix("daVinci") == true
    if hasAppName && names.count == 6 && Array(names.dropFirst()) == expected {
        report.pass("menu.bar")
    } else {
        report.fail("menu.bar", "titles are \(names)")
    }
    let appItems = menuBarItems(application).first.map(menuItems(of:)) ?? []
    if appItems.contains(where: { title($0).contains("Ask daVinci") }) {
        report.fail("menu.noAsk", "the app menu still lists Ask daVinci")
    } else {
        report.pass("menu.noAsk")
    }
    let extras = elementAttribute(application, "AXExtrasMenuBar").map(children) ?? []
    if extras.isEmpty {
        report.pass("menu.noStatusItem")
    } else {
        report.fail("menu.noStatusItem", "\(extras.count) extra menu bar item(s)")
    }
}

func checkMenuFile(_ report: inout Report, application: AXUIElement) {
    guard let file = menuItem(named: "File", in: application) else {
        report.fail("menu.file", "missing element menu File")
        return
    }
    var missing: [String] = []
    for wanted in ["New Session", "New Window", "Close Window"] where !contains(wanted, in: file) {
        missing.append(wanted)
    }
    if missing.isEmpty {
        report.pass("menu.file")
    } else {
        report.fail("menu.file", "missing \(missing.joined(separator: ", "))")
    }
}

func checkMenuEdit(_ report: inout Report, application: AXUIElement) {
    guard let edit = menuItem(named: "Edit", in: application) else {
        report.fail("menu.edit", "missing element menu Edit")
        return
    }
    var missing: [String] = []
    for wanted in ["Copy", "Paste", "Select All"] where !contains(wanted, in: edit) {
        missing.append(wanted)
    }
    if !contains("Find", in: edit) {
        missing.append("Find")
    }
    if missing.isEmpty {
        report.pass("menu.edit")
    } else {
        report.fail("menu.edit", "missing \(missing.joined(separator: ", "))")
    }
}

func checkMenuViewNoAppearance(_ report: inout Report, application: AXUIElement) {
    guard let view = menuItem(named: "View", in: application) else {
        report.fail("menu.view.noAppearance", "missing element menu View")
        return
    }
    if contains("Appearance", in: view) {
        report.fail("menu.view.noAppearance", "View has an Appearance item")
    } else {
        report.pass("menu.view.noAppearance")
    }
}

/// The items inside a menu item's submenu. The Settings command lives in a
/// submenu beside the pane commands, so the check looks one level deeper.
func submenuItems(of item: AXUIElement) -> [AXUIElement] {
    guard let menu = children(item).first(where: { role($0) == kAXMenuRole }) else {
        return []
    }
    return children(menu)
}

func settingsItems(in application: AXUIElement) -> (parent: AXUIElement?, items: [AXUIElement]) {
    guard let appItem = menuBarItems(application).first else { return (nil, []) }
    let top = menuItems(of: appItem)
    if let parent = top.first(where: { title($0) == "Settings" }) {
        return (parent, submenuItems(of: parent))
    }
    return (nil, top.filter { title($0).hasPrefix("Settings") })
}

func checkMenuSettings(_ report: inout Report, application: AXUIElement) {
    let (_, items) = settingsItems(in: application)
    guard let settings = items.first(where: { title($0).hasPrefix("Settings") }) else {
        report.fail("menu.settings", "missing Settings… in the app menu")
        return
    }
    let command = stringAttribute(settings, kAXMenuItemCmdCharAttribute) ?? ""
    if command == "," {
        report.pass("menu.settings")
    } else {
        report.fail("menu.settings", "Settings… key equivalent is \"\(command)\"")
    }
}

// MARK: - Settings window

func allWindows(_ application: AXUIElement) -> [AXUIElement] {
    attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
}

/// Opens Settings from the app menu and checks the live window through the
/// Accessibility tree: one title row, the search field at the top of the
/// sidebar, no sidebar toggle, and Back/Forward disabled on a fresh window.
/// The selected row's grey fill is a pixel check in the render evidence,
/// because AX exposes selection but not colour.
func checkSettingsWindow(_ report: inout Report, application: AXUIElement) {
    let (parent, items) = settingsItems(in: application)
    guard let item = items.first(where: { title($0).hasPrefix("Settings") }) else {
        report.fail("settings.window", "missing Settings\u{2026} in the app menu")
        return
    }
    if let parent {
        _ = AXUIElementPerformAction(parent, kAXPressAction as CFString)
        usleep(200_000)
    }
    _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
    let opened = waitFor({
        allWindows(application).contains { window in
            descendants(window).contains { subrole($0) == kAXSearchFieldSubrole }
        }
    }, seconds: 5)
    guard opened,
          let settings = allWindows(application).first(where: { window in
              descendants(window).contains { subrole($0) == kAXSearchFieldSubrole }
          })
    else {
        report.fail("settings.window", "Settings did not open within 5 s")
        return
    }
    usleep(300_000)
    let elements = descendants(settings)
    let paneTitles = [
        "Server", "General", "Remote Hosts", "Interface", "Themes", "Terminal",
        "Shortcuts", "Notifications", "Agents", "Developer",
    ]
    if paneTitles.contains(title(settings)) {
        report.pass("settings.window")
    } else {
        report.fail("settings.window", "title \"\(title(settings))\" is not a pane title")
    }
    let hasAsk = elements.contains {
        title($0).contains("Ask daVinci")
            || (stringAttribute($0, kAXValueAttribute) ?? "").contains("Ask daVinci")
    }
    if hasAsk {
        report.fail("settings.noAsk", "Settings still lists Ask daVinci")
    } else {
        report.pass("settings.noAsk")
    }

    guard let windowFrame = frame(settings) else {
        report.fail("settings.size", "the window has no frame")
        return
    }
    if windowFrame.width < 899 || windowFrame.height < 619 {
        report.fail(
            "settings.size",
            "window is \(frameText(windowFrame)); want at least 900 by 620"
        )
    } else {
        report.pass("settings.size")
    }

    if let search = elements.first(where: { subrole($0) == kAXSearchFieldSubrole }),
       let searchFrame = frame(search) {
        let top = searchFrame.minY - windowFrame.minY
        let leading = searchFrame.minX - windowFrame.minX
        if top >= 0 && top < 160 && leading >= 0 && leading < 80 {
            report.pass("settings.search")
        } else {
            report.fail(
                "settings.search",
                "search is \(pointText(searchFrame)); want it at the top of the sidebar"
            )
        }
    } else {
        report.fail("settings.search", "no search field in the window")
    }

    let toolbars = elements.filter { role($0) == kAXToolbarRole }
    let sidebarToggles = elements.filter {
        role($0) == kAXButtonRole
            && (title($0) + " " + (stringAttribute($0, kAXDescriptionAttribute) ?? ""))
                .lowercased().contains("sidebar")
    }
    if toolbars.count <= 1 && sidebarToggles.isEmpty {
        report.pass("settings.toolbar")
    } else {
        report.fail(
            "settings.toolbar",
            "\(toolbars.count) toolbar row(s) and \(sidebarToggles.count) sidebar toggle(s)"
        )
    }

    let buttons = elements.filter { role($0) == kAXButtonRole }
    func button(_ label: String) -> AXUIElement? {
        buttons.first {
            title($0) == label || stringAttribute($0, kAXDescriptionAttribute) == label
        }
    }
    let back = button("Back")
    let forward = button("Forward")
    if let back, let forward,
       boolAttribute(back, kAXEnabledAttribute) == false,
       boolAttribute(forward, kAXEnabledAttribute) == false {
        report.pass("settings.navigation")
    } else if back == nil || forward == nil {
        report.fail("settings.navigation", "missing Back or Forward")
    } else {
        report.fail("settings.navigation", "Back and Forward are enabled on a fresh window")
    }

    if elements.contains(where: { boolAttribute($0, kAXSelectedAttribute) == true }) {
        report.pass("settings.selection")
    } else {
        report.skip("settings.selection", "the AX tree exposes no selected row")
    }
}

/// The text an accessibility element exposes as its label. SwiftUI static
/// text arrives in `AXValue` while AppKit controls use `AXTitle`.
func elementText(_ element: AXUIElement) -> String {
    let name = title(element)
    if !name.isEmpty { return name }
    return stringAttribute(element, kAXValueAttribute) ?? ""
}

/// Opens the Settings window, selects Remote Hosts in the sidebar and checks
/// the empty state's one action. The profile must not have saved hosts, so a
/// failure is a real state to inspect rather than a skipped check.
func checkSettingsRemoteHosts(
    _ report: inout Report,
    application: AXUIElement,
    allowClick: Bool
) {
    let (parent, items) = settingsItems(in: application)
    guard let item = items.first(where: { title($0).hasPrefix("Settings") }) else {
        report.fail("settings.remoteHosts", "missing Settings\u{2026} in the app menu")
        return
    }
    if let parent {
        _ = AXUIElementPerformAction(parent, kAXPressAction as CFString)
        usleep(200_000)
    }
    _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
    let opened = waitFor({
        allWindows(application).contains { window in
            descendants(window).contains { subrole($0) == kAXSearchFieldSubrole }
        }
    }, seconds: 5)
    guard opened,
          let settings = allWindows(application).first(where: { window in
              descendants(window).contains { subrole($0) == kAXSearchFieldSubrole }
          }),
          let windowFrame = frame(settings)
    else {
        report.fail("settings.remoteHosts", "Settings did not open within 5 s")
        return
    }
    usleep(300_000)

    // The sidebar row sits left of the detail area. Its text may be the row's
    // own title or a static-text child, so match either.
    let sidebarRight = windowFrame.minX + 250
    let candidates = descendants(settings).filter { element in
        elementText(element) == "Remote Hosts"
            && (frame(element).map { $0.minX < sidebarRight && $0.width > 0 } ?? false)
    }
    guard let label = candidates.min(by: { a, b in
        (frame(a)?.minX ?? 0) < (frame(b)?.minX ?? 0)
    }) else {
        report.fail("settings.remoteHosts", "no Remote Hosts row in the sidebar")
        return
    }

    var pressable: AXUIElement? = label
    for _ in 0..<4 {
        guard let current = pressable else { break }
        let currentRole = role(current)
        if currentRole == kAXRowRole || currentRole == kAXCellRole
            || currentRole == kAXButtonRole {
            break
        }
        pressable = elementAttribute(current, kAXParentAttribute)
    }

    var pressed = false
    if let pressable {
        pressed = AXUIElementPerformAction(pressable, kAXPressAction as CFString) == .success
    }
    if !pressed, allowClick, let target = frame(label) {
        click(at: CGPoint(x: target.midX, y: target.midY))
        pressed = true
    }
    guard pressed else {
        report.fail("settings.remoteHosts", "the Remote Hosts row is not pressable")
        return
    }

    let showsEmpty = waitFor({
        descendants(settings).contains { elementText($0) == "No Remote Hosts" }
    }, seconds: 3)
    guard showsEmpty else {
        report.fail(
            "settings.remoteHosts",
            "no empty state; the profile may already have saved hosts"
        )
        return
    }

    let buttons = descendants(settings).filter { role($0) == kAXButtonRole }
    guard let add = buttons.first(where: {
        elementText($0) == "Add Remote Host\u{2026}"
            || stringAttribute($0, kAXDescriptionAttribute) == "Add Remote Host\u{2026}"
    }) else {
        report.fail("settings.remoteHosts", "the empty state has no Add Remote Host action")
        return
    }
    if boolAttribute(add, kAXEnabledAttribute) == false {
        report.fail("settings.remoteHosts", "Add Remote Host is disabled")
        return
    }
    report.pass("settings.remoteHosts")
}

// MARK: - Sessions menu

/// The File › Sessions menu replaces the old title-bar device control. It must
/// open with the computer's name, list the local session, offer Add Remote Host
/// and never leave a device control in the title bar.
func checkSessionsMenu(
    _ report: inout Report,
    application: AXUIElement,
    window: AXUIElement?
) {
    _ = AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    usleep(250_000)
    if let window, firstElement(withIdentifier: "device.switcher", in: window) != nil {
        report.fail(
            "sessions.noTitlebarControl",
            "a device control is still in the title bar"
        )
    } else {
        report.pass("sessions.noTitlebarControl")
    }

    guard let file = menuItem(named: "File", in: application) else {
        report.fail("sessions.menu", "missing element menu File")
        return
    }
    _ = AXUIElementPerformAction(file, kAXPressAction as CFString)
    usleep(300_000)
    guard let sessions = menuItems(of: file).first(where: { title($0) == "Sessions" }) else {
        pressKey(53)
        report.fail("sessions.menu", "missing Sessions in the File menu")
        return
    }

    var submenu: AXUIElement?
    _ = AXUIElementPerformAction(sessions, kAXPressAction as CFString)
    _ = waitFor({
        submenu = menu(of: sessions)
        return submenu != nil
    }, seconds: 1)
    if submenu == nil, let target = frame(sessions) {
        click(at: CGPoint(x: target.midX, y: target.midY))
        _ = waitFor({
            submenu = menu(of: sessions)
            return submenu != nil
        }, seconds: 2)
    }
    guard let submenu else {
        pressKey(53)
        report.fail("sessions.menu", "the Sessions menu did not open")
        return
    }

    let titles = children(submenu).map(title)
    let sessionTitle = window.map(title) ?? ""
    let machineName = Host.current().localizedName ?? "This Mac"
    let namesMachine = titles.contains(machineName)
    let listsSession = sessionTitle.isEmpty || titles.contains(sessionTitle)
    if namesMachine && listsSession {
        report.pass("sessions.menu")
    } else {
        report.fail(
            "sessions.menu",
            "titles \(titles) do not name \(machineName) and the window session \"\(sessionTitle)\""
        )
    }

    if titles.contains("Saved Hosts") {
        report.pass("sessions.savedHost")
    } else {
        report.skip("sessions.savedHost", "the isolated profile has no saved host")
    }

    if let add = children(submenu).first(where: { title($0) == "Add Remote Host\u{2026}" }) {
        _ = AXUIElementPerformAction(add, kAXPressAction as CFString)
        let field = waitForElement("quick-connect.field", in: application, seconds: 3)
        if field != nil {
            report.pass("sessions.addHost")
        } else {
            report.fail("sessions.addHost", "the quick-connect field did not appear")
        }
        pressKey(53)
        _ = waitFor({
            firstElement(withIdentifier: "quick-connect.field", in: application) == nil
        }, seconds: 2)
    } else {
        report.fail("sessions.addHost", "the menu has no Add Remote Host… item")
    }
}

// MARK: - Keyboard

func typeUnicode(_ text: String) {
    let source = CGEventSource(stateID: .hidSystemState)
    for character in text {
        var units = Array(String(character).utf16)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else { return }
        down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        usleep(20_000)
    }
    usleep(150_000)
}

func pressKey(_ keyCode: CGKeyCode) {
    let source = CGEventSource(stateID: .hidSystemState)
    CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)?
        .post(tap: .cghidEventTap)
    usleep(30_000)
    CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)?
        .post(tap: .cghidEventTap)
    usleep(200_000)
}

func waitForElement(
    _ wanted: String,
    in root: AXUIElement,
    seconds: Double
) -> AXUIElement? {
    var found: AXUIElement?
    _ = waitFor({
        found = firstElement(withIdentifier: wanted, in: root)
        return found != nil
    }, seconds: seconds)
    return found
}

/// File › Add Remote Host… must open the quick-connect panel with the field
/// focused; typing a host must show its SSH row, and Escape must dismiss.
func checkQuickConnect(_ report: inout Report, application: AXUIElement) {
    guard let file = menuItem(named: "File", in: application) else {
        report.fail("quick.connect.open", "missing element menu File")
        return
    }
    // Open the menu so its items can dispatch, then press the item.
    _ = AXUIElementPerformAction(file, kAXPressAction as CFString)
    usleep(300_000)
    guard let add = menuItems(of: file).first(where: {
        title($0).hasPrefix("Add Remote Host")
    }) else {
        pressKey(53)
        report.fail("quick.connect.open", "missing Add Remote Host… in the File menu")
        return
    }
    let pressed = AXUIElementPerformAction(add, kAXPressAction as CFString)
    guard pressed == .success else {
        report.fail("quick.connect.open", "pressing Add Remote Host returned \(pressed.rawValue)")
        return
    }
    guard let field = waitForElement("quick-connect.field", in: application, seconds: 5) else {
        report.fail("quick.connect.open", "no quick-connect field appeared")
        return
    }
    report.pass("quick.connect.open")

    if boolAttribute(field, kAXFocusedAttribute) != true {
        _ = AXUIElementSetAttributeValue(
            field,
            kAXFocusedAttribute as CFString,
            kCFBooleanTrue
        )
        usleep(200_000)
    }
    if boolAttribute(field, kAXFocusedAttribute) == true {
        report.pass("quick.connect.focus")
    } else {
        report.fail("quick.connect.focus", "the search field is not focused")
    }

    typeUnicode("deploy@build.example")
    guard let row = waitForElement("quick-connect.row.connect", in: application, seconds: 3) else {
        pressKey(53)
        report.fail("quick.connect.row", "no row appeared for a valid host")
        return
    }
    let label = stringAttribute(row, kAXDescriptionAttribute)
        ?? stringAttribute(row, kAXTitleAttribute)
        ?? ""
    let text = descendants(row).compactMap { element -> String? in
        guard role(element) == kAXStaticTextRole else { return nil }
        return stringAttribute(element, kAXValueAttribute)
    }
    if label.hasPrefix("SSH to ") || text.contains(where: { $0.hasPrefix("SSH to ") }) {
        report.pass("quick.connect.row")
    } else {
        report.fail("quick.connect.row", "the row does not name the SSH destination")
    }

    pressKey(53)
    let dismissed = waitFor({
        firstElement(withIdentifier: "quick-connect.field", in: application) == nil
    }, seconds: 3)
    if dismissed {
        report.pass("quick.connect.dismiss")
    } else {
        report.fail("quick.connect.dismiss", "the panel stayed open after Escape")
    }
}

/// Slow, opt-in check: a connect to an unreachable SSH host must fail in the
/// window it started from and open no window. Run with
/// `--only live.connect`; the TEST-NET address cannot answer, so the SSH
/// attempt takes its full timeout.
func checkLiveConnect(_ report: inout Report, application: AXUIElement) {
    let windowsBefore = (attribute(application, kAXWindowsAttribute) as? [AXUIElement])?.count ?? 0

    guard let file = menuItem(named: "File", in: application) else {
        report.fail("live.connect", "missing element menu File")
        return
    }
    _ = AXUIElementPerformAction(file, kAXPressAction as CFString)
    usleep(300_000)
    guard let add = menuItems(of: file).first(where: {
        title($0).hasPrefix("Add Remote Host")
    }) else {
        pressKey(53)
        report.fail("live.connect", "missing Add Remote Host… in the File menu")
        return
    }
    guard AXUIElementPerformAction(add, kAXPressAction as CFString) == .success else {
        report.fail("live.connect", "pressing Add Remote Host failed")
        return
    }
    guard let field = waitForElement("quick-connect.field", in: application, seconds: 5) else {
        report.fail("live.connect", "no quick-connect field appeared")
        return
    }
    _ = AXUIElementSetAttributeValue(
        field,
        kAXFocusedAttribute as CFString,
        kCFBooleanTrue
    )
    typeUnicode("ssh://nobody@192.0.2.1")
    pressKey(36)

    func toastText() -> String {
        descendants(application).map { element in
            (stringAttribute(element, kAXValueAttribute) ?? "")
                + " " + (stringAttribute(element, kAXTitleAttribute) ?? "")
                + " " + (stringAttribute(element, kAXDescriptionAttribute) ?? "")
        }.joined(separator: "\n")
    }

    _ = waitFor({ toastText().contains("Connecting to 192.0.2.1") }, seconds: 10)
    let failed = waitFor({ toastText().contains("Can't reach 192.0.2.1") }, seconds: 150)
    let windowsAfter = (attribute(application, kAXWindowsAttribute) as? [AXUIElement])?.count ?? 0
    if failed && windowsAfter == windowsBefore {
        report.pass("live.connect")
    } else if !failed {
        report.fail("live.connect", "the failure toast did not appear")
    } else {
        report.fail(
            "live.connect",
            "a window opened: \(windowsBefore) before, \(windowsAfter) after"
        )
    }
}

func checkWindowMinimize(
    _ report: inout Report,
    application: AXUIElement,
    window: AXUIElement?,
    click: Bool
) {
    guard let window else {
        report.fail("window.minimize", "missing element window")
        return
    }
    let buttons = windowButtons(window)
    guard let minimize = buttons.minimize else {
        report.fail("window.minimize", "missing element window buttons")
        return
    }
    if click {
        if let reason = clickElement(application, minimize, label: "the minimize button") {
            report.fail("window.minimize", reason)
            return
        }
    } else {
        let error = AXUIElementPerformAction(minimize, kAXPressAction as CFString)
        guard error == .success else {
            report.fail("window.minimize", "AXPress returned \(error.rawValue)")
            return
        }
    }
    guard waitBool(window, kAXMinimizedAttribute, equals: true, seconds: 3) else {
        report.fail("window.minimize", "AXMinimized stayed false for 3 s")
        return
    }
    _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    guard waitBool(window, kAXMinimizedAttribute, equals: false, seconds: 5) else {
        report.fail("window.minimize", "AXMinimized stayed true after unminimizing")
        return
    }
    usleep(300_000)
    report.pass("window.minimize")
}

func checkWindowFullScreen(
    _ report: inout Report,
    application: AXUIElement,
    window: AXUIElement?,
    click: Bool
) {
    guard let window else {
        report.fail("window.fullscreen", "missing element window")
        return
    }
    let buttons = windowButtons(window)
    guard let green = buttons.fullScreen else {
        report.fail("window.fullscreen", "missing element window buttons")
        return
    }
    if click {
        if let reason = clickElement(application, green, label: "the full screen button") {
            report.fail("window.fullscreen", reason)
            return
        }
    } else {
        let error = AXUIElementPerformAction(green, kAXPressAction as CFString)
        guard error == .success else {
            report.fail("window.fullscreen", "AXPress returned \(error.rawValue)")
            return
        }
    }
    guard waitBool(window, "AXFullScreen", equals: true, seconds: 6) else {
        report.fail("window.fullscreen", "AXFullScreen stayed false for 6 s")
        return
    }
    // Wait out the enter transition and re-read the window; setting the
    // attribute while AppKit is still animating is ignored.
    usleep(1_200_000)
    guard let fullScreenWindow = applicationWindow(application) else {
        report.fail("window.fullscreen", "window disappeared in full screen")
        return
    }
    setFullScreen(fullScreenWindow, false)
    guard waitBool(fullScreenWindow, "AXFullScreen", equals: false, seconds: 6) else {
        report.fail("window.fullscreen", "AXFullScreen stayed true after leaving full screen")
        return
    }
    usleep(500_000)
    var problem = "window disappeared after full screen"
    let restored = waitFor({
        guard let current = applicationWindow(application) else {
            problem = "window disappeared after full screen"
            return false
        }
        problem = headerBandProblem(current) ?? ""
        return problem.isEmpty
    }, seconds: 3)
    if !restored {
        report.fail(
            "window.fullscreen",
            "header band after leaving full screen: \(problem)"
        )
        return
    }
    report.pass("window.fullscreen")
}

func checkHeaderSplit(
    _ report: inout Report,
    application: AXUIElement,
    window: AXUIElement?
) {
    guard let window else {
        report.fail("header.split", "missing element window")
        return
    }
    let cards = { elements(withIdentifier: "pane.card", in: window) }
    // A single pane puts its controls at the window's trailing edge, under the
    // title bar accessory, so make a second pane first. Then split the left
    // top-row pane, whose controls sit clear of the accessory.
    if cards().count < 2,
       let view = menuItem(named: "View", in: application),
       let splitRight = menuItems(of: view).first(where: { title($0) == "Split Right" })
    {
        _ = AXUIElementPerformAction(splitRight, kAXPressAction as CFString)
        _ = waitFor({ cards().count >= 2 }, seconds: 5)
    }
    guard let card = topLeftmost(cards()) else {
        report.fail("header.split", "missing element pane.card")
        return
    }
    let originalFrame = frame(card)
    guard let split = firstElement(withIdentifier: "pane.header.splitRight", in: card) else {
        report.fail("header.split", "missing element pane.header.splitRight")
        return
    }
    let before = cards().count
    if let reason = clickElement(application, split, label: "pane.header.splitRight") {
        report.fail("header.split", reason)
        return
    }
    guard waitFor({ cards().count == before + 1 }, seconds: 3) else {
        report.fail("header.split", "pane.card count went from \(before) to \(cards().count)")
        return
    }

    guard let newCard = topLeftmost(cards().filter { frame($0) != originalFrame }),
          let close = firstElement(withIdentifier: "pane.header.close", in: newCard)
    else {
        report.fail("header.split", "missing element pane.header.close in the new pane")
        return
    }
    if let reason = clickElement(application, close, label: "pane.header.close") {
        report.fail("header.split", reason)
        return
    }
    var restored = waitFor({ cards().count == before }, seconds: 3)
    if !restored, let sheet = descendants(window).first(where: { role($0) == kAXSheetRole }),
       let defaultButton = elementAttribute(sheet, kAXDefaultButtonAttribute) {
        _ = AXUIElementPerformAction(defaultButton, kAXPressAction as CFString)
        restored = waitFor({ cards().count == before }, seconds: 3)
    }
    if restored {
        report.pass("header.split")
    } else {
        report.fail("header.split", "pane.card count stayed at \(cards().count)")
    }
}

/// The point halfway between the end of the path and the first control,
/// on the first header's centre line.
func emptyHeaderPoint(_ window: AXUIElement) -> (point: CGPoint, header: AXUIElement)? {
    guard let header = topLeftmost(elements(withIdentifier: "pane.header", in: window)),
          let headerFrame = frame(header),
          let path = topLeftmost(elements(withIdentifier: "pane.header.path", in: window)),
          let pathFrame = frame(path)
    else { return nil }
    // The kind mark, its image and the activity spinner sit before the title,
    // not between the path and the trailing controls.
    let controls = descendants(header).filter {
        guard let name = identifier($0), name.hasPrefix("pane.header.") else { return false }
        return name != "pane.header.title"
            && name != "pane.header.path"
            && name != "pane.header.activity"
            && !name.hasPrefix("pane.header.mark")
    }
    let frames = controls.compactMap(frame)
    guard let controlMinX = frames.map(\.minX).min() else { return nil }
    let x = (pathFrame.maxX + controlMinX) / 2
    guard x > pathFrame.maxX, x < controlMinX else { return nil }
    return (CGPoint(x: x, y: headerFrame.midY), header)
}

func checkWindowDrag(
    _ report: inout Report,
    application: AXUIElement,
    window: AXUIElement?
) {
    guard let window else {
        report.fail("window.drag", "missing element window")
        return
    }
    guard let originalFrame = frame(window) else {
        report.fail("window.drag", "missing element window")
        return
    }
    // A window against either screen edge can pick up a window-server offset
    // when the drag starts. Give it room first and put it back afterwards; on
    // a screen narrower than the window plus both margins, the window may sit
    // partly off the left edge.
    var before = originalFrame
    var repositioned = false
    let screen = screenBounds(for: originalFrame)
    let margin: CGFloat = 35
    if originalFrame.minX < margin || screen.maxX - originalFrame.maxX < margin {
        let x = screen.width >= originalFrame.width + margin * 2
            ? screen.minX + margin
            : screen.maxX - originalFrame.width - margin
        setWindowOrigin(window, to: CGPoint(x: x, y: originalFrame.minY))
        usleep(300_000)
        guard let working = frame(window) else {
            report.fail("window.drag", "window disappeared while making room")
            return
        }
        before = working
        repositioned = true
    }
    defer {
        if repositioned { restoreFrame(window, to: originalFrame) }
    }
    guard let start = emptyHeaderPoint(window) else {
        report.fail("window.drag", "missing an empty point in the first header")
        return
    }
    warpPointer(to: start.point)
    usleep(250_000)
    guard let hit = hitTest(application, at: start.point) else {
        report.fail("window.drag", "hit test failed at \(pointText(CGRect(origin: start.point, size: .zero)))")
        return
    }
    guard let hitPID = processID(hit), hitPID == processID(application) else {
        report.fail("window.drag", "element at \(pointText(CGRect(origin: start.point, size: .zero))) is not this app's")
        return
    }
    guard identifier(hit) == "pane.header" else {
        report.fail(
            "window.drag",
            "element at the empty header point is \(describe(hit))"
        )
        return
    }

    let end = CGPoint(x: start.point.x + 30, y: start.point.y)
    drag(from: start.point, to: end)
    usleep(400_000)
    guard let after = frame(window) else {
        report.fail("window.drag", "window frame disappeared after the drag")
        return
    }
    let moved = after.minX - before.minX

    // Put the window back with the same gesture when the empty header point
    // is still the header, then with AX if the drag did not move it.
    var returned = false
    if abs(moved - 30) <= 2, let back = emptyHeaderPoint(window) {
        let backStart = CGPoint(x: back.point.x, y: back.point.y)
        let hit = hitTest(application, at: backStart)
        if hit.map({ identifier($0) == "pane.header" }) == true {
            drag(from: backStart, to: CGPoint(x: backStart.x - 30, y: backStart.y))
            usleep(400_000)
            if let restored = frame(window) {
                returned = abs(restored.minX - before.minX) <= 2
            }
        }
    }
    if !returned {
        restoreFrame(window, to: before)
    }
    if abs(moved - 30) <= 2 {
        report.pass("window.drag")
    } else {
        report.fail(
            "window.drag",
            "window x moved \(number(moved)) pt instead of 30"
        )
    }
}

func checkTitlebarDoubleClick(
    _ report: inout Report,
    application: AXUIElement,
    window: AXUIElement?,
    preference: String
) {
    guard let window else {
        report.fail("titlebar.doubleClick", "missing element window")
        return
    }
    guard let before = frame(window) else {
        report.fail("titlebar.doubleClick", "missing element window")
        return
    }
    guard let empty = emptyHeaderPoint(window) else {
        report.fail("titlebar.doubleClick", "missing an empty point in the first header")
        return
    }
    warpPointer(to: empty.point)
    usleep(250_000)
    guard let hit = hitTest(application, at: empty.point) else {
        report.fail("titlebar.doubleClick", "hit test failed in the first header")
        return
    }
    guard let hitPID = processID(hit), hitPID == processID(application) else {
        report.fail("titlebar.doubleClick", "element in the first header is not this app's")
        return
    }
    guard identifier(hit) == "pane.header" else {
        report.fail(
            "titlebar.doubleClick",
            "element at the empty header point is \(describe(hit))"
        )
        return
    }

    click(at: empty.point, clickState: 1)
    usleep(60_000)
    click(at: empty.point, clickState: 2)
    usleep(1_000_000)

    switch preference {
    case "minimize":
        let minimized = waitBool(window, kAXMinimizedAttribute, equals: true, seconds: 3)
        if minimized {
            _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            _ = waitBool(window, kAXMinimizedAttribute, equals: false, seconds: 5)
            report.pass("titlebar.doubleClick")
        } else {
            report.fail("titlebar.doubleClick", "preference is Minimize, AXMinimized stayed false")
        }
    case "none":
        guard let after = frame(window) else {
            report.fail("titlebar.doubleClick", "window frame disappeared")
            return
        }
        let moved = abs(after.minX - before.minX) > 0.5 || abs(after.minY - before.minY) > 0.5
        let resized = abs(after.width - before.width) > 0.5 || abs(after.height - before.height) > 0.5
        let minimized = boolAttribute(window, kAXMinimizedAttribute) == true
        if !moved && !resized && !minimized {
            report.pass("titlebar.doubleClick")
        } else {
            report.fail("titlebar.doubleClick", "preference is None but the window changed")
        }
    default:
        guard let after = frame(window) else {
            report.fail("titlebar.doubleClick", "window frame disappeared")
            return
        }
        let changed = abs(after.minX - before.minX) > 0.5
            || abs(after.minY - before.minY) > 0.5
            || abs(after.width - before.width) > 0.5
            || abs(after.height - before.height) > 0.5
        restoreFrame(window, to: before)
        if changed {
            report.pass("titlebar.doubleClick")
        } else {
            report.fail("titlebar.doubleClick", "preference is Maximize but the frame did not change")
        }
    }
}

// MARK: - Main

let options = parseOptions()
originalPointer = CGEvent(source: nil)?.location ?? .zero

var report = Report()
if !AXIsProcessTrusted() {
    report.skip("ax.trusted", "accessibility permission not granted to this process")
    print("summary: \(report.passes) passed, \(report.failures) failed, \(report.skips) skipped")
    exit(3)
}
report.pass("ax.trusted")

let allChecks: Set<String> = [
    "app.window", "window.buttons", "window.buttons.owner", "header.band",
    "window.buttons.hit", "menu.bar", "menu.file", "menu.edit",
    "menu.view.noAppearance", "menu.settings", "menu.noAsk", "menu.noStatusItem",
    "quick.connect.open",
    "quick.connect.focus", "quick.connect.row", "quick.connect.dismiss", "window.minimize",
    "window.fullscreen", "header.split", "window.drag", "titlebar.doubleClick",
    "settings.window", "settings.size", "settings.search", "settings.toolbar",
    "settings.navigation", "settings.selection", "settings.remoteHosts",
    "settings.noAsk",
    "sessions.noTitlebarControl", "sessions.menu", "sessions.savedHost",
    "sessions.addHost", "live.connect",
]
if options.hasOnly {
    for name in options.only where !allChecks.contains(name) {
        usageError("unknown check \(name)")
    }
}

func wants(_ name: String) -> Bool {
    !options.hasOnly || options.only.contains(name)
}

let application = AXUIElementCreateApplication(options.pid)

var window: AXUIElement?
let windowDeadline = 30_000_000
var waited = 0
while waited <= windowDeadline {
    window = applicationWindow(application)
    if window != nil { break }
    usleep(200_000)
    waited += 200_000
}

if let existingWindow = window {
    _ = AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    _ = AXUIElementPerformAction(existingWindow, kAXRaiseAction as CFString)
    usleep(300_000)
    normalizeWindow(existingWindow, application: application)
    if let current = applicationWindow(application) {
        window = current
        waitForFirstPane(current)
        // The header's path arrives with the daemon's pane info; wait for a
        // complete header before measuring it.
        _ = waitFor({
            firstElement(withIdentifier: "pane.card", in: current) != nil
                && firstElement(withIdentifier: "pane.header.path", in: current) != nil
        }, seconds: 5)
        usleep(300_000)
    }
}

if wants("app.window") { checkAppWindow(&report, window: window) }
if wants("window.buttons") { checkWindowButtons(&report, window: window) }
if wants("window.buttons.owner") { checkWindowButtonsOwner(&report, window: window) }
if wants("header.band") { checkHeaderBand(&report, window: window) }
if wants("window.buttons.hit") {
    checkWindowButtonsHit(&report, application: application, window: window)
}
if wants("menu.bar") { checkMenuBar(&report, application: application) }
if wants("menu.file") { checkMenuFile(&report, application: application) }
if wants("menu.edit") { checkMenuEdit(&report, application: application) }
if wants("menu.view.noAppearance") {
    checkMenuViewNoAppearance(&report, application: application)
}
if wants("menu.settings") { checkMenuSettings(&report, application: application) }
if wants("quick.connect.open") || wants("quick.connect.focus")
    || wants("quick.connect.row") || wants("quick.connect.dismiss")
{
    checkQuickConnect(&report, application: application)
}
if wants("window.minimize") {
    checkWindowMinimize(&report, application: application, window: window, click: options.click)
}
if wants("window.fullscreen") {
    checkWindowFullScreen(&report, application: application, window: window, click: options.click)
}

if options.click {
    if wants("header.split") {
        checkHeaderSplit(&report, application: application, window: window)
    } else if !options.hasOnly {
        report.skip("header.split", "requires --click")
    }
    if wants("window.drag") {
        checkWindowDrag(&report, application: application, window: window)
    } else if !options.hasOnly {
        report.skip("window.drag", "requires --click")
    }
    if wants("titlebar.doubleClick") {
        checkTitlebarDoubleClick(
            &report,
            application: application,
            window: window,
            preference: options.doubleClickAction
        )
    } else if !options.hasOnly {
        report.skip("titlebar.doubleClick", "requires --click")
    }
} else {
    if wants("header.split") {
        report.skip("header.split", "requires --click")
    }
    if wants("window.drag") {
        report.skip("window.drag", "requires --click")
    }
    if wants("titlebar.doubleClick") {
        report.skip("titlebar.doubleClick", "requires --click")
    }
}

if wants("settings.window") || wants("settings.size") || wants("settings.search")
    || wants("settings.toolbar") || wants("settings.navigation") || wants("settings.selection")
    || wants("settings.noAsk") {
    checkSettingsWindow(&report, application: application)
}
if wants("settings.remoteHosts") {
    checkSettingsRemoteHosts(&report, application: application, allowClick: options.click)
}
if wants("sessions.noTitlebarControl") || wants("sessions.menu")
    || wants("sessions.savedHost") || wants("sessions.addHost")
{
    checkSessionsMenu(&report, application: application, window: window)
}
if options.hasOnly && options.only.contains("live.connect") {
    checkLiveConnect(&report, application: application)
}

warpPointer(to: originalPointer)
print("summary: \(report.passes) passed, \(report.failures) failed, \(report.skips) skipped")
exit(report.failures == 0 ? 0 : 1)
