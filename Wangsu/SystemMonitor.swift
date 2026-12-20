import Foundation
import UIKit
import Darwin
import CoreMotion
import CoreBluetooth
import AVFoundation
import Combine

/// 系统数据读取：能读的读真实值，读不到的保持 nil，界面显示 --，不造假。
@MainActor
final class SystemMonitor: NSObject, ObservableObject {
    @Published var cpuCores: [Double] = []          // 每核心占用 %
    @Published var cpuTotal: Double? = nil
    @Published var memActive: Double? = nil         // 字节
    @Published var memInactive: Double? = nil
    @Published var memWired: Double? = nil          // 联动（wired）
    @Published var memCompressed: Double? = nil
    @Published var memFree: Double? = nil
    @Published var batteryLevel: Double? = nil      // 0...1
    @Published var batteryStateText: String = "--"
    @Published var volume: Double? = nil            // 0...1
    @Published var bluetoothText: String = "--"
    @Published var accelHistory: [Double] = []      // 加速度幅度 g
    @Published var gyroHistory: [Double] = []       // 角速度幅度 rad/s
    @Published var accelText: String = "--"
    @Published var gyroText: String = "--"
    @Published var publicIP: String = "--"
    @Published var localIP: String = "--"
    @Published var now: Date = Date()

    private var timer: Timer?
    private var prevCPUTicks: [[UInt32]] = []
    private let motion = CMMotionManager()
    private var bluetooth: CBCentralManager?
    private var publicIPFetched = false

    // MARK: 静态设备信息
    var modelIdentifier: String {
        var sys = utsname()
        uname(&sys)
        return withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
    var kernelRelease: String {
        var sys = utsname()
        uname(&sys)
        return withUnsafePointer(to: &sys.release) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
    var kernelVersion: String {
        var sys = utsname()
        uname(&sys)
        return withUnsafePointer(to: &sys.version) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
    var chipName: String {
        switch modelIdentifier {
        case "iPhone15,2", "iPhone15,3": return "A16 Bionic"
        case "iPhone15,4", "iPhone15,5": return "A16 Bionic"
        case "iPhone16,1", "iPhone16,2": return "A17 Pro"
        case "iPhone17,1", "iPhone17,2": return "A18 Pro"
        case "iPhone17,3", "iPhone17,4": return "A18"
        case "iPhone14,7", "iPhone14,8": return "A15 Bionic"
        case "iPhone14,2", "iPhone14,3", "iPhone14,4", "iPhone14,5": return "A15 Bionic"
        case "iPhone13,1", "iPhone13,2", "iPhone13,3", "iPhone13,4": return "A14 Bionic"
        default: return "--"
        }
    }
    var deviceModelName: String {
        switch modelIdentifier {
        case "iPhone15,2": return "iPhone 14 Pro"
        case "iPhone15,3": return "iPhone 14 Pro Max"
        case "iPhone15,4": return "iPhone 15"
        case "iPhone15,5": return "iPhone 15 Plus"
        case "iPhone16,1": return "iPhone 15 Pro"
        case "iPhone16,2": return "iPhone 15 Pro Max"
        case "iPhone17,1": return "iPhone 16 Pro"
        case "iPhone17,2": return "iPhone 16 Pro Max"
        case "iPhone17,3": return "iPhone 16"
        case "iPhone17,4": return "iPhone 16 Plus"
        default: return modelIdentifier
        }
    }
    var iosVersion: String { UIDevice.current.systemVersion }
    var hostName: String { ProcessInfo.processInfo.hostName }
    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var physicalMemory: Double { Double(ProcessInfo.processInfo.physicalMemory) }
    var thermalText: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "正常"
        case .fair: return "轻微发热"
        case .serious: return "发热明显"
        case .critical: return "过热"
        @unknown default: return "--"
        }
    }
    var diskTotal: Double? {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
              let v = attrs[.systemSize] as? NSNumber else { return nil }
        return v.doubleValue
    }
    var diskFree: Double? {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
              let v = attrs[.systemFreeSize] as? NSNumber else { return nil }
        return v.doubleValue
    }

    func start() {
        guard timer == nil else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        if bluetooth == nil {
            bluetooth = CBCentralManager(delegate: self, queue: nil,
                options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        if motion.isAccelerometerAvailable {
            motion.accelerometerUpdateInterval = 0.1
            motion.startAccelerometerUpdates()
        }
        if motion.isGyroAvailable {
            motion.gyroUpdateInterval = 0.1
            motion.startGyroUpdates()
        }
        tick()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        fetchPublicIP()
    }

    func fetchPublicIP() {
        guard let url = URL(string: "https://api.ipify.org") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            let ip = data.flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                if let ip, !ip.isEmpty { self?.publicIP = ip }
                self?.publicIPFetched = true
            }
        }.resume()
    }

    private func tick() {
        now = Date()
        readCPU()
        readMemory()
        let level = UIDevice.current.batteryLevel
        batteryLevel = level >= 0 ? Double(level) : nil
        switch UIDevice.current.batteryState {
        case .charging: batteryStateText = "充电中"
        case .full: batteryStateText = "已充满"
        case .unplugged: batteryStateText = "未充电"
        default: batteryStateText = "--"
        }
        volume = Double(AVAudioSession.sharedInstance().outputVolume)
        localIP = Self.localIPAddress() ?? "--"
        if let a = motion.accelerometerData {
            let m = sqrt(a.acceleration.x * a.acceleration.x +
                         a.acceleration.y * a.acceleration.y +
                         a.acceleration.z * a.acceleration.z)
            accelHistory.append(m)
            if accelHistory.count > 60 { accelHistory.removeFirst(accelHistory.count - 60) }
            accelText = String(format: "X %.2f  Y %.2f  Z %.2f g",
                               a.acceleration.x, a.acceleration.y, a.acceleration.z)
        }
        if let g = motion.gyroData {
            let m = sqrt(g.rotationRate.x * g.rotationRate.x +
                         g.rotationRate.y * g.rotationRate.y +
                         g.rotationRate.z * g.rotationRate.z)
            gyroHistory.append(m)
            if gyroHistory.count > 60 { gyroHistory.removeFirst(gyroHistory.count - 60) }
            gyroText = String(format: "X %.2f  Y %.2f  Z %.2f rad/s",
                              g.rotationRate.x, g.rotationRate.y, g.rotationRate.z)
        }
        if !publicIPFetched && publicIP == "--" { fetchPublicIP() }
    }

    // MARK: CPU 每核心
    private func readCPU() {
        var cpuCount: natural_t = 0
        var infoArray: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
                                     &cpuCount, &infoArray, &infoCount)
        guard kr == KERN_SUCCESS, let info = infoArray else { return }
        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(bitPattern: info),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size))
        }
        let states = Int(CPU_STATE_MAX)
        var ticks: [[UInt32]] = []
        for i in 0..<Int(cpuCount) {
            var core: [UInt32] = []
            for s in 0..<states {
                core.append(UInt32(bitPattern: info[i * states + s]))
            }
            ticks.append(core)
        }
        if prevCPUTicks.count == ticks.count {
            var usages: [Double] = []
            for i in 0..<ticks.count {
                var total: Double = 0
                var idle: Double = 0
                for s in 0..<states {
                    let d = Double(ticks[i][s] &- prevCPUTicks[i][s])
                    total += d
                    if s == Int(CPU_STATE_IDLE) { idle = d }
                }
                usages.append(total > 0 ? max(0, min(100, (total - idle) / total * 100)) : 0)
            }
            cpuCores = usages
            cpuTotal = usages.isEmpty ? nil : usages.reduce(0, +) / Double(usages.count)
        }
        prevCPUTicks = ticks
    }

    // MARK: 内存
    private func readMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return }
        let page = Double(vm_kernel_page_size)
        memActive = Double(stats.active_count) * page
        memInactive = Double(stats.inactive_count) * page
        memWired = Double(stats.wire_count) * page
        memCompressed = Double(stats.compressor_page_count) * page
        memFree = Double(stats.free_count) * page
    }

    static func localIPAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var wifi: String?
        var cell: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let name = String(cString: p.pointee.ifa_name)
            if let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                               &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if name == "en0" { wifi = ip }
                    if name.hasPrefix("pdp_ip") { cell = ip }
                }
            }
            ptr = p.pointee.ifa_next
        }
        return wifi ?? cell
    }
}

extension SystemMonitor: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let text: String
        switch central.state {
        case .poweredOn: text = "已开启"
        case .poweredOff: text = "已关闭"
        case .unauthorized: text = "未授权"
        case .unsupported: text = "不支持"
        case .resetting: text = "重置中"
        default: text = "--"
        }
        Task { @MainActor in self.bluetoothText = text }
    }
}
