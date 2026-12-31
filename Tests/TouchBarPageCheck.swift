import AppKit
import Foundation
import FanControlCore
import SystemMonitoring

@MainActor final class PageFanTransport: FanControlTransport {
    var onDisconnect: (() -> Void)?
    var requests: [FanControlRequest] = []
    let fans = [FanDeviceReading(id:0,actualRPM:2400,minimumRPM:1800,maximumRPM:5600,targetRPM:2400,automatic:true),FanDeviceReading(id:1,actualRPM:2300,minimumRPM:1700,maximumRPM:5200,targetRPM:2300,automatic:true)]
    var controlling = false
    func send(_ data:Data,completion:@escaping (Result<Data,Error>)->Void) {
        let request = try! JSONDecoder().decode(FanControlRequest.self,from:data); requests.append(request)
        if request.action == .fixed { controlling = true }
        if request.action == .automatic { controlling = false }
        let status = FanControlStatus(phase:controlling ? .controlling : .automatic,leaseID:controlling ? "fixture-lease" : nil,targets:controlling ? [0:2500,1:2400] : [:],fans:fans,cpuTemperature:60,gpuTemperature:50)
        completion(.success(try! JSONEncoder().encode(FanControlReply(ok:true,code:"ok",status:status,requestID:request.requestID))))
    }
    func invalidate() {}
}

@main @MainActor struct TouchBarPageCheck {
    static func main() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        var count = 0
        func check(_ value:Bool,_ message:String) { precondition(value,message); count += 1; print("PASS: \(message)") }
        // Transient views can use a shared source without permanently enabling it.
        let empty = PluginActivityPlan(activeKeys: [], mainWindow: false, details: false, sleeping: false)
        check(!empty.codex && !empty.quota && !empty.tokens && !empty.devin && !empty.speed && empty.metrics.isEmpty,
              "no selected plugins leave no background readers")
        let details = PluginActivityPlan(activeKeys: [], mainWindow: false, details: true, sleeping: false)
        check(details.quota && !details.codex && !details.tokens && !details.devin && !details.speed,
              "transient details request quota without launching other tools")
        let main = PluginActivityPlan(activeKeys: [], mainWindow: true, details: false, sleeping: false)
        check(main.codex && main.quota && !main.speed, "main window requests its data while open")
        let selected = [TouchBarPluginKey.gptUsage7d, TouchBarPluginKey.devinUsage7d,
                        TouchBarPluginKey.agentSpeed, TouchBarPluginKey.todayTokens,
                        MetricID.cpu.rawValue, MetricID.cpu.rawValue]
        let active = PluginActivityPlan(activeKeys: selected, mainWindow: false, details: false, sleeping: false)
        check(active.quota && active.tokens && active.devin && active.speed && !active.codex
              && active.metrics == [MetricID.cpu.rawValue], "selected sources and unique metrics only")
        check(PluginActivityPlan(activeKeys: selected, mainWindow: true, details: true, sleeping: true) == empty,
              "sleep overrides all polling demands including open windows")
        check(SmartMenu.timerText("🍅 25:00", idle: true, smart: true) == "🍅"
              && SmartMenu.timerText("🍅 24:01", idle: false, smart: true) == "🍅 24:01"
              && SmartMenu.timerText("🍅 25:00", idle: true, smart: false) == "🍅 25:00",
              "only a fresh, idle timer collapses in smart mode")
        check(SmartMenu.quotaText("20%", remaining: 20, stale: false) == "🟠20%"
              && SmartMenu.quotaText("10%", remaining: 10, stale: false) == "🔴10%"
              && SmartMenu.quotaText("21%", remaining: 21, stale: false) == "21%"
              && SmartMenu.quotaText("--", remaining: nil, stale: false) == "--"
              && SmartMenu.quotaText("5%·旧", remaining: 5, stale: true) == "5%·旧",
              "quota warning thresholds exclude stale and missing windows")
        var readings = MetricsSnapshot()
        let temp = MetricID.cpuTemperature.rawValue
        let sampleKeys = [TouchBarPluginKey.todayTokens, temp, MetricID.cpu.rawValue]
        check(SmartMenu.visibleKeys(sampleKeys, metrics: readings, thresholds: [:]) == sampleKeys,
              "missing temperatures remain visible")
        readings.readings[temp] = MetricReading(70, unit: "°C", source: "fixture")
        check(SmartMenu.visibleKeys(sampleKeys, metrics: readings, thresholds: [:]) ==
              [TouchBarPluginKey.todayTokens, MetricID.cpu.rawValue], "normal temperature collapses without changing order")
        check(SmartMenu.visibleKeys(sampleKeys, metrics: readings, thresholds: [temp:[70,90]]) == sampleKeys,
              "the user's warning threshold brings the sensor back")
        readings.readings[temp] = MetricReading(60, unit: "°C", source: "fixture", sampledAt: Date().addingTimeInterval(-90))
        check(SmartMenu.visibleKeys(sampleKeys, metrics: readings, thresholds: [:]) == sampleKeys,
              "stale temperatures are not hidden as healthy")

        func pluginManager(_ filename:String, version:Int? = 2, menuKeys:[String]) throws -> TouchBarPluginManager {
            var configuration:[String:Any] = [
                "order":TouchBarPluginKey.defaultOrder,
                "scripts":[],
                "coreTemperatureDisplayVersion":1,
                "agentSpeedVersion":2,
                "quotaSplitVersion":1,
                "workbuddyMonitorRemovalVersion":1,
            ]
            if let version {
                configuration["version"] = version
                configuration["menuOrder"] = menuKeys
            }
            let url = dir.appendingPathComponent(filename)
            try JSONSerialization.data(withJSONObject:configuration).write(to:url)
            return TouchBarPluginManager(configurationURL:url)
        }
        let selectedMenuKeys = [TouchBarPluginKey.gptUsage,TouchBarPluginKey.todayTokens,TouchBarPluginKey.pomodoro]
        let manager = try pluginManager("plugins-v2.json",menuKeys:selectedMenuKeys)
        let transport = PageFanTransport()
        let fan = FanControlClient(transport:transport,runningControllers:{[]},eventLog:MonitorEventLog(url:dir.appendingPathComponent("fan.jsonl")),capabilities:GoodBarDeviceCapabilities(modelIdentifier:"MacBookPro16,2",processArchitecture:"x86_64",hostSupportsArm64:false,processTranslated:false))
        let controller = MainWindowController(healthMonitor:HealthMonitor(),pluginManager:manager,fanClient:fan,model:PomodoroModel(stateFileURL:dir.appendingPathComponent("pomodoro.json")),startMonitoring:false,touchBarEnabled:true)
        func items() -> [NSButtonTouchBarItem] {
            let bar = controller.makeTouchBar()!
            return bar.defaultItemIdentifiers.compactMap { bar.item(forIdentifier:$0) as? NSButtonTouchBarItem }
        }
        check(items().contains { $0.title.hasPrefix("🍅") },"v2 Touch Bar layout retains the Pomodoro item")
        check(controller.shouldShowPomodoroStatusBarItem(),"v2 Touch Bar mode exposes the selected standalone Pomodoro status item")
        check(!controller.statusBarSummaryPresentation().visibleKeys.contains(TouchBarPluginKey.pomodoro),"status summary omits Pomodoro when its independent status item is used")
        func press(_ item:NSButtonTouchBarItem) { check(NSApp.sendAction(item.action!,to:item.target,from:item),"Touch Bar action dispatch") }
        check(items().last?.title == "更多","home always has More")
        press(items().last!)
        check(items().count == 6,"performance page has six controls")
        check(items().map(\.title) == ["返回","CPU --","内存 --","CPU --","风扇 -- RPM","自动→固定"],"More switches to requested metrics and control")
        check(fan.quickControlsVisible,"performance page requests fresh fan status")
        let total = items().reduce(CGFloat(40)) { sum,item in sum + (item.view?.constraints.first { $0.firstAttribute == .width }?.constant ?? 0) }
        check(total <= 650 && total > 600,"performance controls fit conservative Touch Bar budget")
        let global = controller.touchBarForGlobalPresentation()!
        let container = global.item(forIdentifier:global.defaultItemIdentifiers[0]) as! NSCustomTouchBarItem
        let globalViews = (container.view as! NSStackView).arrangedSubviews
        check(globalViews.count == 6,"global container retains all six controls")
        check(zip(globalViews,items()).allSatisfy { $0.0 !== $0.1.view },"window and global use independent views")
        fan.applyFixed(targets:[0:2500,1:2400]); fan.restoreAutomatic()
        press(items().first!); check(items().last?.title == "更多" && !fan.quickControlsVisible,"Back restores home and idle polling")
        press(items().last!); check(items().last?.title == "自动→固定","confirmed preset can be enabled")
        press(items().last!); check(transport.requests.last?.action == .fixed && transport.requests.last?.targets == [0:2500,1:2400],"toggle sends exact saved speeds")
        press(items().last!); check(transport.requests.last?.action == .automatic,"toggle off restores automatic")
        press(items().first!); press(items().last!)
        check(items().count == 6,"repeated navigation preserves full page")
        try controller.applyPreset(GoodBarLayoutPreset(name:"controls",layout:[TouchBarPluginKey.systemControls],thresholds:[:]))
        let controlsItem = items().first!
        check(controlsItem.title == "系统控制", "system controls are a configurable Touch Bar item")
        check((controlsItem.view as? NSButton)?.gestureRecognizers.contains { $0 is NSPressGestureRecognizer } == true, "Touch Bar item wires the documented long-press mute gesture")

        let menuDelegate = AppDelegate()
        let pomodoroMenu = NSMenu()
        check(menuDelegate.addPomodoroMenuItems(to:pomodoroMenu)
              && ["番茄钟","重置番茄钟","开始短休息","开始长休息","番茄钟结束声音","番茄钟结束弹窗","打开系统通知设置…"].allSatisfy { title in pomodoroMenu.items.contains { $0.title == title } },
              "Pomodoro controls and reminder settings are available independent of Touch Bar mode")
        check(PomodoroStatusBarClickAction.resolve(for:.leftMouseUp) == .toggleTimer
              && PomodoroStatusBarClickAction.resolve(for:.rightMouseUp) == .showFullMenu,
              "standalone Pomodoro status item toggles on left click and opens the full menu on right click")

        let noTouchBar = GoodBarDeviceCapabilities(modelIdentifier:"MacBookPro18,1",processArchitecture:"arm64",hostSupportsArm64:true,processTranslated:false)
        let persistedRunningState:[String:Any] = [
            "phase":"focus", "remainingSeconds":1499, "isRunning":true,
            "endDate":ISO8601DateFormatter().string(from:Date().addingTimeInterval(1200)),
            "completedToday":0, "totalCompleted":0,
            "statsDayStart":Calendar.current.startOfDay(for:Date()).timeIntervalSince1970,
        ]
        let pomodoroStateURL = dir.appendingPathComponent("menu-only-pomodoro.json")
        try JSONSerialization.data(withJSONObject:persistedRunningState).write(to:pomodoroStateURL)
        let menuOnlyFan = FanControlClient(transport:PageFanTransport(),runningControllers:{[]},eventLog:MonitorEventLog(url:dir.appendingPathComponent("menu-only-fan.jsonl")),capabilities:noTouchBar)
        let menuOnlyPlugins = try pluginManager("plugins-menu-only.json",menuKeys:selectedMenuKeys)
        let menuOnlyController = MainWindowController(
            healthMonitor:HealthMonitor(),pluginManager:menuOnlyPlugins,
            fanClient:menuOnlyFan,startMonitoring:false,touchBarEnabled:false,deviceCapabilities:noTouchBar,
            pomodoroStateFileURL:pomodoroStateURL
        )
        check(menuOnlyController.healthProbe(globalTouchBar:.disabled).pomodoroRunning,
              "menu-only startup restores a previously running Pomodoro timer")
        check(menuOnlyController.shouldShowPomodoroStatusBarItem()
              && !menuOnlyController.statusBarSummaryPresentation().visibleKeys.contains(TouchBarPluginKey.pomodoro),
              "menu-only v2 selection shows exactly one standalone Pomodoro item")
        func allViews(_ root:NSView) -> [NSView] { [root] + root.subviews.flatMap(allViews) }
        let pomodoroButtons = allViews(menuOnlyController.window!.contentView!).compactMap { $0 as? NSButton }.filter { ["开始","短休息","长休息","重置"].contains($0.title) }
        check(pomodoroButtons.count == 4 && pomodoroButtons.allSatisfy { !$0.isHidden },
              "menu-only main window exposes Pomodoro actions")

        let hiddenPlugins = try pluginManager("plugins-v2-hidden.json",menuKeys:[TouchBarPluginKey.gptUsage])
        let hiddenFan = FanControlClient(transport:PageFanTransport(),runningControllers:{[]},eventLog:MonitorEventLog(url:dir.appendingPathComponent("hidden-fan.jsonl")),capabilities:noTouchBar)
        let hiddenController = MainWindowController(healthMonitor:HealthMonitor(),pluginManager:hiddenPlugins,fanClient:hiddenFan,startMonitoring:false,touchBarEnabled:false,deviceCapabilities:noTouchBar,pomodoroStateFileURL:dir.appendingPathComponent("hidden-pomodoro.json"))
        check(!hiddenController.shouldShowPomodoroStatusBarItem(),"v2 menu-bar deselection keeps the standalone Pomodoro item hidden")

        let legacyPlugins = try pluginManager("plugins-legacy.json",version:nil,menuKeys:[])
        let legacyFan = FanControlClient(transport:PageFanTransport(),runningControllers:{[]},eventLog:MonitorEventLog(url:dir.appendingPathComponent("legacy-fan.jsonl")),capabilities:noTouchBar)
        let legacyController = MainWindowController(healthMonitor:HealthMonitor(),pluginManager:legacyPlugins,fanClient:legacyFan,startMonitoring:false,touchBarEnabled:false,deviceCapabilities:noTouchBar,pomodoroStateFileURL:dir.appendingPathComponent("legacy-pomodoro.json"))
        check(legacyPlugins.configuration.version == nil && legacyController.shouldShowPomodoroStatusBarItem(),
              "legacy configurations retain the default selected Pomodoro status item")

        let refreshPlugins = try pluginManager("plugins-refresh.json",menuKeys:selectedMenuKeys)
        let refreshFan = FanControlClient(transport:PageFanTransport(),runningControllers:{[]},eventLog:MonitorEventLog(url:dir.appendingPathComponent("refresh-fan.jsonl")),capabilities:noTouchBar)
        let refreshModel = PomodoroModel(stateFileURL:dir.appendingPathComponent("refresh-pomodoro.json"),restoreState:false)
        let refreshController = MainWindowController(healthMonitor:HealthMonitor(),pluginManager:refreshPlugins,fanClient:refreshFan,model:refreshModel,startMonitoring:false,touchBarEnabled:false,deviceCapabilities:noTouchBar)
        let initialRenderCount = refreshController.healthProbe(globalTouchBar:.disabled).renderCount
        refreshModel.start()
        let runningRenderCount = refreshController.healthProbe(globalTouchBar:.disabled).renderCount
        let initialStatusText = refreshController.pomodoroStatusBarAttributedText().string
        RunLoop.main.run(until:Date().addingTimeInterval(1.2))
        check(runningRenderCount > initialRenderCount
              && refreshController.healthProbe(globalTouchBar:.disabled).renderCount > runningRenderCount
              && refreshController.pomodoroStatusBarAttributedText().string != initialStatusText,
              "non-Touch-Bar timer ticks refresh the status item and app rendering")
        refreshModel.pause()
        menuOnlyController.resetPomodoro()
        menuOnlyController.window?.close()
        hiddenController.window?.close(); legacyController.window?.close(); refreshController.window?.close()
        fan.stop(release:false); controller.window?.close()
        print("\(count) native Touch Bar page checks passed; no hardware writes or real transport")
    }
}
