import XCTest
import AppKit
@testable import GrindIsland

final class BatteryRingsTests: XCTestCase {
    typealias B = VolumeMonitor.BudBattery

    func testMacThenPairedEarbudsThenCase() {
        let r = BatteryStatus.rings(mac: .init(percent: 72, onAC: true, charging: true), buds: B(left: 85, right: 90, case_: 40, productID: 0x2013))
        XCTAssertEqual(r.map(\.icon), ["laptopcomputer", "airpods.gen3", "airpods.gen3.chargingcase.wireless.fill"])
        XCTAssertEqual(r.map(\.level), [72, 85, 40])
        XCTAssertTrue(r[0].charging)
    }

    func testSidesApartWhenLevelsDiffer() {
        let r = BatteryStatus.rings(mac: nil, buds: B(left: 30, right: 95, productID: 0x2013))
        XCTAssertEqual(r.map(\.icon), ["airpod.gen3.left", "airpod.gen3.right"])
        XCTAssertEqual(BatteryStatus.rings(mac: nil, buds: B(right: 60)).map(\.icon), ["airpod.right"])
    }

    func testNothingConnected() {
        XCTAssertTrue(BatteryStatus.rings(mac: nil, buds: nil).isEmpty)
        XCTAssertEqual(BatteryStatus.rings(mac: .init(percent: 100, onAC: true), buds: nil).first?.charging, false, "full on AC: no bolt")
    }
}

final class ControlsTests: XCTestCase {
    func testOnlyUnpluggableDisksAreEjected() {
        XCTAssertTrue(ControlsView.ejectable(path: "/Volumes/DEMO", ejectable: true, removable: true, isInternal: false))
        XCTAssertTrue(ControlsView.ejectable(path: "/Volumes/Demo Image", ejectable: true, removable: false, isInternal: nil))
        XCTAssertFalse(ControlsView.ejectable(path: "/", ejectable: true, removable: true, isInternal: false), "startup disk")
        XCTAssertFalse(ControlsView.ejectable(path: "/Volumes/Data", ejectable: false, removable: false, isInternal: true))
        XCTAssertTrue(ControlsView.ejectable(path: "/Volumes/CARD", ejectable: true, removable: true, isInternal: true), "built-in SD slot")
        XCTAssertFalse(ControlsView.ejectable(path: "/Volumes/Odd", ejectable: true, removable: false, isInternal: true), "fixed internal")
        XCTAssertFalse(ControlsView.ejectable(path: "/System/Volumes/Data", ejectable: true, removable: true, isInternal: false))
        XCTAssertTrue(ControlsView.ejectable(path: "/Volumes/Photos", ejectable: false, removable: false, isInternal: false),
                      "USB drive reporting fixed media")
        XCTAssertFalse(ControlsView.ejectable(path: "/Volumes/Share", ejectable: false, removable: false, isInternal: nil),
                       "network share: nothing says it is a disk to eject")
        XCTAssertFalse(ControlsView.ejectable(path: "/Volumes/Team", ejectable: false, removable: false, isInternal: false, isLocal: false),
                       "network share that reports itself as not internal")
    }

    func testSliderSnapsOnlyNearADetent() {
        let d = [0, 0.25, 0.5, 0.75, 1.0]
        XCTAssertEqual(IslandSlider.snapped(0.52, to: d, within: 0.03), 0.5)
        XCTAssertEqual(IslandSlider.snapped(0.73, to: d, within: 0.03), 0.75)
        XCTAssertEqual(IslandSlider.snapped(0.6, to: d, within: 0.03), 0.6, "between detents: free")
        XCTAssertEqual(IslandSlider.snapped(0.6, to: [], within: 0.03), 0.6)
    }
}

final class EjectableDiskKindTests: XCTestCase {
    func testKinds() {
        XCTAssertEqual(EjectableDisk.kind(protocol: "Secure Digital", model: "Built In SDXC Reader"), .sdCard)
        XCTAssertEqual(EjectableDisk.kind(protocol: "USB", model: "USB3.0 SD Card Reader"), .sdCard)
        XCTAssertEqual(EjectableDisk.kind(protocol: "Virtual Interface", model: "Disk Image"), .diskImage)
        XCTAssertEqual(EjectableDisk.kind(protocol: "USB", model: "Demo Portable SSD"), .external)
        XCTAssertEqual(EjectableDisk.kind(protocol: "Thunderbolt", model: nil), .external)
        XCTAssertEqual(EjectableDisk.kind(protocol: "USB", model: "Demo SDXC Adapter"), .sdCard)
        XCTAssertEqual(EjectableDisk.kind(protocol: "USB", model: "Demo NVMe SSD"), .external, "SSD is not SD")
        XCTAssertEqual(EjectableDisk.kind(protocol: nil, model: nil), .external)
        XCTAssertEqual(EjectableDisk.kind(protocol: "USB", model: "MassStorageClass", vendor: "Generic", removable: true), .sdCard,
                       "card reader in a hub")
        XCTAssertEqual(EjectableDisk.kind(protocol: "USB", model: "MassStorageClass", vendor: "Generic", removable: false), .external)
        XCTAssertEqual(EjectableDisk.kind(protocol: "USB", model: "Demo Flash Drive", vendor: "Demo", removable: true), .external,
                       "USB stick with its own name")
    }
}
