import CoreTelephony
import Network
import SwiftUI

/// What the status indicators show: the battery, Low Power Mode and the network the phone is on, kept current from
/// the system's own notifications. One instance for the app, so the bar and the pill never disagree.
@Observable
final class DeviceStatus {
    static let shared = DeviceStatus()

    enum Network: Equatable {
        case offline
        case wifi
        case cellular
        case other
    }

    /// 0...1, or nil while iOS doesn't report it (the simulator).
    private(set) var batteryLevel: Float?
    private(set) var batteryState = UIDevice.BatteryState.unknown
    private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private(set) var network = Network.other
    /// The cellular data technology ("5G", "LTE", …), or nil without cellular service.
    private(set) var radio: String?

    private let telephony = CTTelephonyNetworkInfo()

    private init() {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        readBattery()
        readRadio()
        let center = NotificationCenter.default
        Task { for await _ in center.notifications(named: UIDevice.batteryLevelDidChangeNotification) { readBattery() } }
        Task { for await _ in center.notifications(named: UIDevice.batteryStateDidChangeNotification) { readBattery() } }
        Task {
            for await _ in center.notifications(named: .NSProcessInfoPowerStateDidChange) {
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
        Task { for await _ in center.notifications(named: .CTServiceRadioAccessTechnologyDidChange) { readRadio() } }
        Task {
            for await path in NWPathMonitor() {
                network = if path.status != .satisfied { .offline }
                    else if path.usesInterfaceType(.wifi) { .wifi }
                    else if path.usesInterfaceType(.cellular) { .cellular }
                    else { .other }
                readRadio()
            }
        }
    }

    private func readBattery() {
        let device = UIDevice.current
        batteryLevel = device.batteryLevel >= 0 ? device.batteryLevel : nil
        batteryState = device.batteryState
    }

    private func readRadio() {
        let technologies = telephony.serviceCurrentRadioAccessTechnology ?? [:]
        let current = telephony.dataServiceIdentifier.flatMap { technologies[$0] } ?? technologies.values.first
        radio = current.map(Self.name)
    }

    nonisolated private static func name(_ technology: String) -> String {
        switch technology {
        case CTRadioAccessTechnologyNR, CTRadioAccessTechnologyNRNSA: "5G"
        case CTRadioAccessTechnologyLTE: "LTE"
        case CTRadioAccessTechnologyEdge: "E"
        case CTRadioAccessTechnologyGPRS: "G"
        default: "3G"
        }
    }
}

/// The unfolded inner screen held upright: the system squeezes its status into a ring in the top corner there, so
/// Boaz draws the bar other iPhones have across the top, in the page's top edge color: the time on the left; signal,
/// network and battery on the right. Sizes and gaps are measured from an iPhone 17's status bar (iOS 27.3).
struct PortraitStatusBar: View {
    let site: SiteColor?
    /// Without a site color.
    var fill = Color(uiColor: .systemBackground)

    var body: some View {
        HStack(spacing: 7) {
            // Centered where other iPhones center it, so the time's width never moves it.
            StatusClock().frame(width: 60)
            Spacer(minLength: 8)
            NetworkIndicator()
            BatteryIndicator()
        }
        .font(.system(size: 17, weight: .semibold))
        .padding(.leading, 44)
        .padding(.trailing, 35)
        .frame(height: 33)
        .padding(.top, 16)
        .frame(maxWidth: .infinity)
        .background(site?.color ?? fill)
        .chromeScheme(site)
    }
}

struct StatusClock: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(context.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
        }
    }
}

/// Cellular service and the network in use: the bars while there's a carrier, then Wi-Fi, or the cellular
/// technology while on cellular data. iOS exposes no signal strength, so the bars and the Wi-Fi fan stay full.
struct NetworkIndicator: View {
    private let status = DeviceStatus.shared

    var body: some View {
        HStack(spacing: 6) {
            if status.radio != nil { CellularBars() }
            switch status.network {
            case .wifi: Image(systemName: "wifi").resizable().scaledToFit().frame(width: 18.5)
            case .cellular: if let radio = status.radio { Text(radio).font(.system(size: 13, weight: .semibold)) }
            case .offline: if status.radio == nil { Image(systemName: "wifi.slash").foregroundStyle(.secondary) }
            case .other: EmptyView()
            }
        }
        .animation(.smooth(duration: 0.2), value: status.network)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: Text {
        switch status.network {
        case .wifi: Text("Wi-Fi")
        case .cellular: Text("Cellular \(status.radio ?? "")")
        case .offline: Text("No Connection")
        case .other: Text("Connected")
        }
    }
}

/// The signal bars as the status bar draws them, taller and wider set than the `cellularbars` symbol.
private struct CellularBars: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach([19.0, 25, 32, 39], id: \.self) { height in
                RoundedRectangle(cornerRadius: 1.3, style: .continuous).frame(width: 10 / 3, height: height / 3)
            }
        }
    }
}

/// The battery as iOS draws it: a body filled to the charge with the percentage inside, green while charging, yellow in
/// Low Power Mode, red when low, with a bolt after the number while plugged in.
struct BatteryIndicator: View {
    @Environment(\.colorScheme) private var colorScheme
    private let status = DeviceStatus.shared

    var body: some View {
        let level = status.batteryLevel ?? 1
        let plugged = status.batteryState == .charging || status.batteryState == .full
        HStack(spacing: 1) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(.primary.opacity(0.35))
                .overlay(alignment: .leading) {
                    Rectangle().fill(fill(level: level, plugged: plugged)).frame(width: 25 * CGFloat(level))
                }
                .clipShape(.rect(cornerRadius: 4, style: .continuous))
                .overlay {
                    HStack(spacing: 0) {
                        if let percent = status.batteryLevel {
                            Text(Int((percent * 100).rounded()), format: .number.grouping(.never))
                                .font(.system(size: 11, weight: .bold))
                        }
                        if plugged { Image(systemName: "bolt.fill").font(.system(size: 7, weight: .bold)) }
                    }
                    .foregroundStyle(numberColor(plugged: plugged, level: level))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                }
                .frame(width: 25, height: 13)
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 2,
                                   topTrailingRadius: 2)
                .fill(.primary.opacity(0.35))
                .frame(width: 2, height: 13 / 3)
        }
        .animation(.smooth(duration: 0.3), value: level)
        .animation(.smooth(duration: 0.2), value: plugged)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(plugged: plugged))
    }

    /// Legible on the fill: white on green and red, black on yellow, and the page's own color cut out of the plain fill.
    private func numberColor(plugged: Bool, level: Float) -> Color {
        if plugged { return .white }
        if status.lowPower { return .black }
        if level <= 0.2 { return .white }
        return colorScheme == .dark ? .black : .white
    }

    private func fill(level: Float, plugged: Bool) -> AnyShapeStyle {
        if plugged { return AnyShapeStyle(Color.green) }
        if status.lowPower { return AnyShapeStyle(Color.yellow) }
        if level <= 0.2 { return AnyShapeStyle(Color.red) }
        return AnyShapeStyle(.primary)
    }

    private func accessibilityText(plugged: Bool) -> Text {
        guard let level = status.batteryLevel else { return Text("Battery") }
        let percent = Text(Double(level), format: .percent.precision(.fractionLength(0)))
        return plugged ? Text("Battery \(percent), charging") : Text("Battery \(percent)")
    }
}
