import CoreAudio
import XCTest
@testable import GrindIsland

final class SystemEventsTests: XCTestCase {
    typealias Net = SystemEvents.Net

    func testNetworkOnlyAnnouncesDropAndReturn() {
        let wifi = Net(online: true, kind: "Wi-Fi"), off = Net(online: false, kind: "其他網路")
        XCTAssertNil(SystemEvents.netNotice(from: nil, to: wifi), "nothing at launch")
        XCTAssertEqual(SystemEvents.netNotice(from: wifi, to: off)?.trailing, "離線")
        XCTAssertEqual(SystemEvents.netNotice(from: off, to: wifi)?.icon, "wifi")
        XCTAssertNil(SystemEvents.netNotice(from: wifi, to: Net(online: true, kind: "其他網路")), "VPN / interface switch")
    }

    func testDisplays() {
        XCTAssertEqual(SystemEvents.displayNotice(old: ["Built-in"], new: ["Built-in", "Studio Display"])?.title, "已連接螢幕")
        XCTAssertEqual(SystemEvents.displayNotice(old: ["Built-in", "Studio Display"], new: ["Built-in"])?.detail, "Studio Display")
        XCTAssertNil(SystemEvents.displayNotice(old: ["Built-in"], new: ["Built-in"]))
        // Two of one model: the names change with the number of them.
        let two = ["Built-in", "Demo 27 (1)", "Demo 27 (2)"], one = ["Built-in", "Demo 27"]
        XCTAssertEqual(SystemEvents.displayNotice(old: two, new: one)?.title, "已中斷螢幕")
        XCTAssertEqual(SystemEvents.displayNotice(old: one, new: two)?.title, "已連接螢幕")
        XCTAssertEqual(SystemEvents.displayNotice(old: ["Demo"], new: ["Demo", "Demo"])?.title, "已連接螢幕")
    }

    func testShortDropsInARowAreNotAnnounced() {
        let center = NoticeCenter.shared, settings = AppSettings.shared, before = settings.systemNotices
        settings.systemNotices = true   // off, nothing is announced anyway
        defer { settings.systemNotices = before }
        center.dismiss()
        let events = SystemEvents()
        let on = Net(online: true, kind: "Wi-Fi"), off = Net(online: false, kind: "Wi-Fi")
        func wait(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        events.netChanged(on)
        events.netChanged(off)
        wait(1)
        events.netChanged(on)
        wait(1)
        events.netChanged(off)
        wait(1.5)   // 3.5 s after the first drop, 1.5 s into the second
        XCTAssertNil(center.current)
        events.netChanged(on)
    }

    func testThermalOnlyWhenGettingWorse() {
        XCTAssertNotNil(SystemEvents.thermalNotice(from: .fair, to: .serious))
        XCTAssertEqual(SystemEvents.thermalNotice(from: .serious, to: .critical)?.tint, .red)
        XCTAssertNil(SystemEvents.thermalNotice(from: .nominal, to: .fair))
        XCTAssertNil(SystemEvents.thermalNotice(from: .critical, to: .serious))
    }

    func testAudioDeviceNotice() {
        let pods = VolumeMonitor.deviceNotice(name: "Example AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth)
        XCTAssertEqual(pods.icon, "airpods.pro")
        XCTAssertEqual(pods.title, "已連線")
        XCTAssertEqual(VolumeMonitor.deviceNotice(name: "USB Headset", transport: kAudioDeviceTransportTypeUSB).icon, "headphones")
        XCTAssertEqual(VolumeMonitor.deviceNotice(name: "Speakers", transport: kAudioDeviceTransportTypeBuiltIn).trailing, "喇叭")
        XCTAssertEqual(VolumeMonitor.deviceNotice(name: String(repeating: "x", count: 99) + "\nmore", transport: 0).detail.count, 40)
    }

    func testEarbudBatteryFromBluetoothReport() throws {
        let json = """
        {"SPBluetoothDataType":[{"device_connected":[
          {"Example Speaker":{"device_minorType":"Speaker"}},
          {"Example AirPods":{"device_batteryLevelLeft":"98%","device_batteryLevelRight":"91%","device_batteryLevelCase":"84%"}}
        ]}]}
        """.data(using: .utf8)!
        let b = try XCTUnwrap(VolumeMonitor.budBattery(json: json, name: "Example AirPods"))
        XCTAssertEqual(b.buds, 91, "the lower earbud")
        XCTAssertEqual(b.case_, 84)
        XCTAssertEqual(VolumeMonitor.budBattery(json: json, name: "Renamed Pods")?.buds, 91, "only one device has levels")
        XCTAssertNil(VolumeMonitor.budBattery(json: Data("not json".utf8), name: "x"))
        let n = VolumeMonitor.deviceNotice(name: "Example AirPods", transport: kAudioDeviceTransportTypeBluetooth, battery: b)
        XCTAssertEqual(n.trailing, "91%")
        XCTAssertEqual(n.detail, "Example AirPods · 耳機 91% · 盒 84%")
        XCTAssertEqual(n.earbuds?.buds, 91)
        XCTAssertEqual(n.earbuds?.caseLevel, 84)
        let bad = #"{"SPBluetoothDataType":[{"device_connected":[{"P":{"device_batteryLevelLeft":"250%"}}]}]}"#
        XCTAssertNil(VolumeMonitor.budBattery(json: Data(bad.utf8), name: "P"), "out of range")
        let keyboard = #"{"SPBluetoothDataType":[{"device_connected":[{"Example Keyboard":{"device_batteryLevelMain":"55%"}}]}]}"#
        XCTAssertNil(VolumeMonitor.budBattery(json: Data(keyboard.utf8), name: "Other Pods"), "never a keyboard's battery")
        let curly = #"{"SPBluetoothDataType":[{"device_connected":[{"Demo’s AirPods":{"device_batteryLevelLeft":"70%"}},{"Demo2":{"device_batteryLevelLeft":"10%"}}]}]}"#
        XCTAssertEqual(VolumeMonitor.budBattery(json: Data(curly.utf8), name: "Demo's AirPods")?.buds, 70, "quote styles match")
    }

    func testBrightnessOnlyForUserChanges() {
        XCTAssertTrue(BrightnessMonitor.isUserChange(old: 0.5, new: 0.5625, secondsSinceInput: 0.1), "a key step")
        XCTAssertFalse(BrightnessMonitor.isUserChange(old: 0.5, new: 0.505, secondsSinceInput: 0.1), "auto-brightness drift")
        XCTAssertFalse(BrightnessMonitor.isUserChange(old: 1, new: 0, secondsSinceInput: 30), "backlight idle fade")
        XCTAssertEqual(BrightnessMonitor.interval(sinceChange: 0.3), 0.2, "follows the key while it is held")
        XCTAssertEqual(BrightnessMonitor.interval(sinceChange: 60), 0.5)
        XCTAssertTrue(BrightnessMonitor.isAnnounced(change: 0.0625, interval: 0.5), "a key step from rest")
        XCTAssertFalse(BrightnessMonitor.isAnnounced(change: 0.03, interval: 0.5), "may be auto-brightness: look closer first")
        XCTAssertTrue(BrightnessMonitor.isAnnounced(change: 0.03, interval: 0.2))
        let n = BrightnessMonitor.notice(level: 0.625, keyboard: false)
        XCTAssertEqual(n.trailing, "63")
        XCTAssertEqual(n.meter, 0.63)
        XCTAssertEqual(BrightnessMonitor.notice(level: 1, keyboard: true).title, "鍵盤亮度")
    }

    func testGPUStatistics() {
        let g = SystemMonitor.gpu(from: ["Device Utilization %": 37, "In use system memory": 600_000_000])
        XCTAssertEqual(g?.utilization ?? 0, 0.37, accuracy: 0.0001)
        XCTAssertEqual(g?.memory, 600_000_000)
        XCTAssertNil(SystemMonitor.gpu(from: ["Renderer Utilization %": 5]))
        XCTAssertNil(SystemMonitor.gpu(from: ["Device Utilization %": 250]))
    }

    func testEarbudModelFromProductID() {
        let json = #"{"SPBluetoothDataType":[{"device_connected":[{"Demo Buds":{"device_productID":"0x2013","device_batteryLevelLeft":"80%","device_batteryLevelRight":"90%","device_batteryLevelCase":"50%"}}]}]}"#
        let b = VolumeMonitor.budBattery(json: Data(json.utf8), name: "Demo Buds")
        XCTAssertEqual(b?.productID, 0x2013)
        let n = VolumeMonitor.deviceNotice(name: "Demo Buds", transport: kAudioDeviceTransportTypeBluetooth, battery: b)
        XCTAssertEqual(n.icon, "airpods.gen3", "the model, though the name says nothing")
        XCTAssertEqual(n.earbuds?.caseIcon, "airpods.gen3.chargingcase.wireless.fill")
        XCTAssertNil(VolumeMonitor.model(productID: 0x1234))
        let noCharge = #"{"SPBluetoothDataType":[{"device_connected":[{"Demo’s Buds":{"device_productID":"0x2013"}}]}]}"#
        XCTAssertEqual(VolumeMonitor.productID(json: Data(noCharge.utf8), name: "Demo's Buds"), 0x2013, "model before any charge is reported")
        XCTAssertNil(VolumeMonitor.productID(json: Data(noCharge.utf8), name: "Other"))
        XCTAssertEqual(VolumeMonitor.symbol("no.such.symbol.x", else: "headphones"), "headphones")
    }

    func testEarbudSymbolsFromSystemTypes() {
        let types: [[String: Any]] = [
            ["UTTypeIdentifier": "demo.buds", "UTTypeTagSpecification": ["public.bluetooth-vendor-product-id": "76:1"],
             "UTTypeIcons": ["UTTypeSymbolName": "demo", "UTTypeSymbolVariantNames": ["left": "demo.l", "right": "demo.r", "chargingcase": "demo.case"]]],
            ["UTTypeIdentifier": "demo.buds-2", "UTTypeConformsTo": ["demo.none", "demo.buds"],
             "UTTypeTagSpecification": ["public.bluetooth-vendor-product-id": ["76:2", "76:3", "99:4", "76:x"]]],
            ["UTTypeIdentifier": "demo.loop", "UTTypeConformsTo": "demo.loop", "UTTypeTagSpecification": ["public.bluetooth-vendor-product-id": "76:5"]],
        ]
        let m = VolumeMonitor.models(types: types)
        XCTAssertEqual(m[1], .init(icon: "demo", left: "demo.l", right: "demo.r", caseIcon: "demo.case"))
        XCTAssertEqual(m[2], m[1], "symbols of the type it conforms to")
        XCTAssertEqual(m.keys.sorted(), [1, 2, 3], "other makers, bad numbers and types without symbols are left out")
    }

    func testSymbolsMissingFromTheSystemComeFromTheList() {
        let system = VolumeMonitor.EarbudModel(icon: "new", left: "new.l", right: "gone.r")
        let listed = VolumeMonitor.EarbudModel(icon: "old", left: "old.l", right: "old.r", caseIcon: "old.case")
        func merged(_ s: VolumeMonitor.EarbudModel?, _ l: VolumeMonitor.EarbudModel?) -> VolumeMonitor.EarbudModel? {
            VolumeMonitor.merged(system: s, listed: l) { !$0.hasPrefix("gone") }
        }
        XCTAssertEqual(merged(system, listed), .init(icon: "new", left: "new.l", right: "old.r", caseIcon: "old.case"))
        XCTAssertEqual(merged(system, nil), .init(icon: "new", left: "new.l", right: "new"), "no such side: the pair")
        XCTAssertEqual(merged(nil, listed), listed)
        XCTAssertNil(merged(.init(icon: "gone"), nil))
    }

    func testOtherMakersProductIDIsNotAnAppleModel() {
        func json(_ vendor: String) -> Data {
            Data(#"{"SPBluetoothDataType":[{"device_connected":[{"Demo Buds":{"device_vendorID":"\#(vendor)","device_productID":"0x2013","device_batteryLevelLeft":"80%"}}]}]}"#.utf8)
        }
        XCTAssertEqual(VolumeMonitor.productID(json: json("0x004C"), name: "Demo Buds"), 0x2013)
        XCTAssertNil(VolumeMonitor.productID(json: json("0x1234"), name: "Demo Buds"))
        XCTAssertNil(VolumeMonitor.budBattery(json: json("0x1234"), name: "Demo Buds")?.productID)
    }
}

final class SingleEarbudTests: XCTestCase {
    func testOneEarbudOutSaysWhichSide() {
        let b = VolumeMonitor.BudBattery(left: 80, right: nil, case_: 60, productID: 0x2013)
        let n = VolumeMonitor.deviceNotice(name: "Demo Buds", transport: kAudioDeviceTransportTypeBluetooth, battery: b)
        XCTAssertEqual(n.detail, "Demo Buds · 左耳 80% · 盒 60%")
        XCTAssertEqual(n.icon, "airpod.gen3.left")
        XCTAssertEqual(VolumeMonitor.singleIcon("airpods.pro", side: "right"), "airpodpro.right")
        XCTAssertEqual(VolumeMonitor.singleIcon("airpods", side: "left"), "airpod.left")
        let both = VolumeMonitor.deviceNotice(name: "Demo Buds", transport: kAudioDeviceTransportTypeBluetooth,
                                              battery: .init(left: 80, right: 70, productID: 0x2013))
        XCTAssertEqual(both.icon, "airpods.gen3")
        XCTAssertTrue(both.detail.contains("耳機 70%"))
    }
}

final class NoticeDurationTests: XCTestCase {
    private func notice(_ detail: String, meter: Double? = nil, isPreview: Bool = false) -> IslandNotice {
        IslandNotice(icon: "bell", tint: .white, title: "Title", detail: detail, trailing: "", meter: meter, isPreview: isPreview)
    }

    func testStaysUntilTheEndHasScrolledIntoView() {
        XCTAssertEqual(NoticeCenter.duration(notice("Short"), seconds: 2.5), 2.5)
        let long = notice(String(repeating: "word ", count: 14))
        let overflow = NoticeCenter.textWidth(long) - NoticeCenter.rowWidth
        XCTAssertGreaterThan(overflow, 0)
        let scrolled = FlowingKaraokeView.marqueeDelay + Double(overflow) / FlowingKaraokeView.marqueeSpeed
        XCTAssertGreaterThan(NoticeCenter.duration(long, seconds: 2.5), scrolled)
        XCTAssertLessThan(NoticeCenter.duration(long, seconds: 2.5), scrolled + 3)
    }

    func testOnlyTextToBeReadStaysLonger() {
        let endless = String(repeating: "word ", count: 500)
        XCTAssertEqual(NoticeCenter.duration(notice(endless), seconds: 2.5), 12, "never stays for minutes")
        XCTAssertEqual(NoticeCenter.duration(notice(endless, meter: 0.5), seconds: 2.5), 2.5)
        XCTAssertEqual(NoticeCenter.duration(notice(endless, isPreview: true), seconds: 1.4), 1.4)
    }

    func testLineBreaksBecomeSpaces() {
        XCTAssertEqual(NoticeCenter.oneLine("Team sync\r\nRoom 3\n\nLaptop"), "Team sync Room 3 Laptop")
    }

    private func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    func testFailureWaitsForTheIslandToClose() {
        let center = NoticeCenter()
        var open = true
        center.islandOpen = { open }
        var failure = notice("Not saved")
        failure.trailing = "!"
        center.post(failure, seconds: 0.2)
        wait(0.5)
        XCTAssertNotNil(center.current, "nobody could see it yet")
        open = false
        center.islandClosed()
        wait(0.5)
        XCTAssertNil(center.current)

        open = true
        center.post(notice("Done"), seconds: 0.2)
        wait(0.5)
        XCTAssertNil(center.current, "other notices do not pop up late")
    }

    func testFailureWaitingToBeSeenIsNotReplaced() {
        let center = NoticeCenter()
        var open = true
        center.islandOpen = { open }
        var failure = notice("Not saved")
        failure.trailing = "!"
        center.post(failure, seconds: 0.4)
        center.post(notice("Done"), seconds: 0.1)
        wait(0.2)
        XCTAssertEqual(center.current?.trailing, "!")
        failure.detail = "Too hot"
        failure.trailing = "!!"
        center.post(failure, seconds: 0.4)
        wait(0.1)
        XCTAssertEqual(center.current?.trailing, "!!", "a newer failure does replace it")
        wait(0.5)

        // The island closed but `islandClosed` never came (its display was unplugged): still shown for its time.
        open = false
        wait(1.0)
        XCTAssertNotNil(center.current)
        wait(0.6)
        XCTAssertNil(center.current)

        center.post(failure, seconds: 0.4)
        center.post(notice("Done"), seconds: 0.4)
        wait(0.1)
        XCTAssertEqual(center.current?.trailing, notice("Done").trailing, "on a closed island the newest shows")
    }
}
