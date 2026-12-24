import AppKit
import DiskArbitration
import SwiftUI

/// A disk the 退出磁碟 button can eject, with what the picker shows for it.
struct EjectableDisk: Identifiable, Equatable {
    enum Kind: Equatable { case sdCard, diskImage, external }
    let url: URL
    let name: String
    let kind: Kind
    let bytes: Int64?
    var id: URL { url }

    var icon: String {
        switch kind {
        case .sdCard: return "sdcard.fill"
        case .diskImage: return "opticaldiscdrive.fill"
        case .external: return "externaldrive.fill"
        }
    }

    /// From DiskArbitration's device protocol and model ("Secure Digital" / "Built In SDXC Reader", "Virtual Interface" /
    /// "Disk Image", "USB" / …). A USB card reader reports USB, so its model is checked for "SD" too; a reader in a hub
    /// often has only a generic name ("Generic" / "MassStorageClass") but removable media, which a USB drive rarely has
    /// together with such a name.
    static func kind(protocol proto: String?, model: String?, vendor: String? = nil, removable: Bool = false) -> Kind {
        let p = proto ?? "", m = model ?? "", v = vendor ?? ""
        if p == "Virtual Interface" || m == "Disk Image" { return .diskImage }
        // "SD" as its own word (SD, SDXC, SDHC), not inside "SSD".
        if p == "Secure Digital" || m.range(of: #"(^|[^A-Za-z])SD(XC|HC)?([^A-Za-z]|$)"#, options: .regularExpression) != nil
            || m.localizedCaseInsensitiveContains("card reader") {
            return .sdCard
        }
        let generic = m.localizedCaseInsensitiveContains("MassStorageClass") || m.localizedCaseInsensitiveContains("reader")
            || m.localizedCaseInsensitiveContains("card") || v.caseInsensitiveCompare("Generic") == .orderedSame
        if removable && generic { return .sdCard }
        return .external
    }

    /// Reads the details of each volume (one DiskArbitration session for all of them).
    static func describe(_ urls: [URL]) -> [EjectableDisk] {
        let session = DASessionCreate(kCFAllocatorDefault)
        return urls.map { url in
            var proto: String?, model: String?, vendor: String?, removable = false
            if let s = session, let d = DADiskCreateFromVolumePath(kCFAllocatorDefault, s, url as CFURL),
               let desc = DADiskCopyDescription(d) as? [String: Any] {
                proto = desc[kDADiskDescriptionDeviceProtocolKey as String] as? String
                model = desc[kDADiskDescriptionDeviceModelKey as String] as? String
                vendor = desc[kDADiskDescriptionDeviceVendorKey as String] as? String
                removable = desc[kDADiskDescriptionMediaRemovableKey as String] as? Bool ?? false
            }
            let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey])
            return EjectableDisk(url: url, name: ControlsView.volumeName(url), kind: kind(protocol: proto, model: model, vendor: vendor, removable: removable),
                                 bytes: v?.volumeTotalCapacity.map(Int64.init))
        }
    }
}

/// Takes the place of the control buttons while choosing which disk to eject: one row per disk, "全部退出", and back.
struct DiskPickerView: View {
    let disks: [EjectableDisk]
    let eject: ([URL]) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button(action: close) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundColor(.white.opacity(0.7)).named("返回")
                Text("退出哪一個？").font(.system(size: 10.5, weight: .semibold)).foregroundColor(.white.opacity(0.75))
                Spacer(minLength: 4)
                Button(action: { eject(disks.map(\.url)) }) {
                    Text("全部退出").font(.system(size: 10, weight: .semibold)).foregroundColor(.flatBlue)
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Capsule().fill(Color.flatBlue.opacity(0.16)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            // Rows sized so three fit the page; more than three scroll.
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 5) { ForEach(disks) { row($0) } }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.bottom, 6)   // clear of the island's rounded lower corner
        }
    }

    private func row(_ d: EjectableDisk) -> some View {
        Button(action: { eject([d.url]) }) {
            HStack(spacing: 8) {
                Image(systemName: d.icon).font(.system(size: 13.5, weight: .semibold)).foregroundColor(.flatBlue).frame(width: 20)
                Text(d.name).font(.system(size: 12, weight: .semibold)).foregroundColor(.white).lineLimit(1).truncationMode(.middle)
                if let b = d.bytes {
                    Text(ByteCountFormatter.string(fromByteCount: b, countStyle: .file))
                        .font(.system(size: 10.5)).monospacedDigit().foregroundColor(.white.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "eject.fill").font(.system(size: 11, weight: .bold)).foregroundColor(.white.opacity(0.8))
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("退出「\(d.name)」")
    }
}
